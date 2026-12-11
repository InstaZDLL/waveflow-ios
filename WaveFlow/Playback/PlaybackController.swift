import AVFoundation
import MediaPlayer
import UIKit

/// Façade de la lecture audio.
///
/// Android délègue à un `MediaSessionService` Media3, qui apporte la lecture
/// en arrière-plan et les contrôles d'écran verrouillé. iOS n'a pas de service
/// équivalent : c'est le mode d'arrière-plan `audio` qui maintient l'app en vie,
/// et il faut alimenter `MPNowPlayingInfoCenter` et `MPRemoteCommandCenter` à
/// la main — ce que cette classe centralise.
///
/// L'ordre de traversée n'est pas confié à un `AVQueuePlayer`, qui ne l'expose
/// pas : il vit dans [PlaybackQueue], du domaine pur, et cette classe se limite
/// à exécuter les intentions qu'elle rend.
@Observable
@MainActor
final class PlaybackController {

    // MARK: - État observable

    /// Le morceau joue, ou se charge pour jouer ([showsPlaying(_:)]) — ce que
    /// l'interface montre, et ce que le bouton de lecture met en pause.
    private(set) var isPlaying = false

    /// La file est allée au bout d'elle-même : le dernier morceau a fini de
    /// jouer sans répétition. Les règles vivent dans [QueueEnd], où elles se
    /// testent sans lecteur ; ce contrôleur ne fait que la nourrir.
    var reachedEnd: Bool { end.reached }

    private var end = QueueEnd()

    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0

    /// Toute la décision de file — ordre, aléatoire, répétition — est déléguée
    /// ici. Les propriétés ci-dessous ne font que la relayer aux vues, qui
    /// n'ont pas à connaître ce type.
    private var playbackQueue = PlaybackQueue()

    var queue: [Song] { playbackQueue.songs }
    var shuffleEnabled: Bool { playbackQueue.shuffleEnabled }
    var repeatMode: RepeatMode { playbackQueue.repeatMode }
    var currentSong: Song? { playbackQueue.current }

    // L'ordre de traversée, aléatoire et répétition compris : ce que le
    // lecteur annonce (« Piste 2 sur 7 », « Ensuite · titre ») et ce que la
    // feuille de la file liste. Relayé tel quel, voir [PlaybackQueue].
    var currentPosition: Int? { playbackQueue.currentPosition }
    var nextUp: Song? { playbackQueue.nextUp }
    var upcoming: [Song] { playbackQueue.upcoming }
    var upcomingCount: Int { playbackQueue.upcomingCount }
    var previousInOrder: [Song] { playbackQueue.previousInOrder }

    /// Avancement dans le morceau, entre 0 et 1 (0 si la durée est inconnue).
    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    // MARK: - Interne

    private let player = AVPlayer()

    /// L'item que joue le lecteur. Lu par les tests de la fin de morceau
    /// (`PlaybackEndTests`), qui ont à signaler la fin de l'item courant
    /// comme `AVPlayer` le fait ; l'interface n'en a pas besoin.
    var currentItem: AVPlayerItem? { player.currentItem }

    /// Où vont les écoutes : le lecteur est le seul à savoir qu'un morceau a
    /// été écouté, et non seulement lancé.
    ///
    /// Compté ici et non dans un écran, pour la raison qui fait compter
    /// Android dans son service : la lecture continue écran verrouillé, et un
    /// historique qui manquerait ces écoutes-là dirait mal ce qu'on écoute.
    @ObservationIgnored private let history: PlayHistoryStore

    /// Ce qui distingue une écoute d'un survol, nourri par les tics de
    /// position et prévenu de chaque saut.
    @ObservationIgnored private var listening = ListeningTally()

    // Plomberie, pas de l'état d'affichage : `@ObservationIgnored` leur évite
    // d'invalider les vues, et les laisse stockées — `@Observable` transforme
    // sinon toute propriété mutable en propriété calculée, à laquelle
    // `nonisolated` ne peut pas s'appliquer.
    //
    // `nonisolated(unsafe)` parce que `deinit` n'est pas isolé au main actor et
    // doit pouvoir les défaire. Elles ne sont touchées qu'à la construction et
    // à la destruction, donc jamais en concurrence.
    @ObservationIgnored private nonisolated(unsafe) var timeObserver: Any?
    @ObservationIgnored private nonisolated(unsafe) var statusObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private nonisolated(unsafe) var endObserver: NSObjectProtocol?

    init(history: PlayHistoryStore) {
        self.history = history
        configureAudioSession()
        observePlayer()
        configureRemoteCommands()
    }

    deinit {
        // `deinit` n'est pas isolé : on ne touche qu'à des objets qui tolèrent
        // d'être défaits depuis n'importe quel thread.
        statusObservations.forEach { $0.invalidate() }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    // MARK: - Commandes

    /// Charge [songs] comme file d'attente et démarre à [startIndex].
    func play(_ songs: [Song], startIndex: Int) {
        guard playbackQueue.load(songs, startingAt: startIndex) else { return }
        loadCurrent(autoplay: true)
    }

    /// Démarre [song] avec [songs] comme file — la bibliothèque entière depuis
    /// l'onglet Titres, l'album ou l'artiste depuis leur écran.
    func play(_ song: Song, in songs: [Song]) {
        guard playbackQueue.load(songs, startingAt: song) else { return }
        loadCurrent(autoplay: true)
    }

    /// Démarre [songs] par son premier morceau. Sans effet si la file est vide.
    func playFirst(_ songs: [Song]) {
        play(songs, startIndex: 0)
    }

    /// Charge [songs] en activant l'aléatoire et démarre sur un morceau au hasard.
    ///
    /// Le tirage est fait ici : la file reste déterministe, donc testable, et
    /// le hasard ne vit qu'au bord.
    func playShuffled(_ songs: [Song]) {
        guard !songs.isEmpty,
              playbackQueue.loadShuffled(songs, startingAt: Int.random(in: songs.indices))
        else { return }

        loadCurrent(autoplay: true)
    }

    func togglePlayPause() {
        guard currentSong != nil else { return }
        // Même règle que l'affichage : un appui pendant un chargement met en
        // pause, au lieu de redemander une lecture déjà demandée.
        if playerShowsPlaying {
            player.pause()
        } else {
            activateSession()
            player.play()
        }
        updateNowPlayingPlaybackState()
    }

    func skipNext() { apply(playbackQueue.next(userInitiated: true), from: .gesture) }

    func skipPrevious() { apply(playbackQueue.previous(elapsed: position), from: .gesture) }

    /// Joue le morceau placé à [position] dans l'ordre de traversée (à partir
    /// de 1) — un appui dans la feuille de la file.
    func jump(toPosition position: Int) {
        apply(playbackQueue.jump(toPosition: position), from: .gesture)
    }

    /// Le seul chemin des sauts — barre de progression, « précédent » qui
    /// rembobine, fin de file, écran verrouillé — : c'est ici que le compte
    /// d'écoute en est prévenu, une fois pour tous.
    ///
    /// Un saut quitte la fin de file, comme il fait quitter `STATE_ENDED` à
    /// Media3.
    func seek(to seconds: TimeInterval) { seek(to: seconds, keepingEnd: false) }

    /// [seek(to:)], avec [keepingEnd] pour le retour au début que fait `.stop`
    /// lui-même : il fait partie de l'arrêt, et non d'un geste. Une surcharge
    /// plutôt qu'un paramètre par défaut, que la référence `seek(to:)` de
    /// l'écran du lecteur ne désignerait plus.
    private func seek(to seconds: TimeInterval, keepingEnd: Bool) {
        if !keepingEnd { end.seeked() }
        let clamped = duration > 0 ? min(max(seconds, 0), duration) : max(seconds, 0)
        let jump = listening.seekRequested(to: clamped)
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated { self?.didSeek(jump, to: clamped) }
        }
    }

    /// Appelé que le saut ait abouti ou qu'un autre l'ait interrompu : le
    /// compte d'écoute repart de la position réelle, que [ListeningTally]
    /// ne retient que pour le dernier saut demandé.
    ///
    /// La cible d'un saut interrompu ou abandonné n'est plus une position :
    /// un saut à 60 s suivi aussitôt de « suivant » s'achève après le
    /// chargement du morceau suivant (relevé au simulateur), et l'affichait
    /// à 60 s, écran verrouillé compris, jusqu'au tic d'après.
    private func didSeek(_ jump: ListeningTally.Seek, to seconds: TimeInterval) {
        let reached = player.currentTime().seconds
        guard listening.seekFinished(jump, at: reached.isFinite ? reached : seconds) else { return }
        position = seconds
        updateNowPlayingPlaybackState()
    }

    func toggleShuffle() { playbackQueue.toggleShuffle() }

    func cycleRepeatMode() { playbackQueue.cycleRepeatMode() }

    // MARK: - File d'attente

    /// Exécute l'intention rendue par la file.
    ///
    /// C'est le seul endroit qui traduit une décision de file en commandes
    /// `AVPlayer` — la file, elle, ne connaît pas le lecteur.
    private func apply(_ step: PlaybackStep?, from origin: QueueEnd.Origin) {
        // Nouvelle écoute ou simple saut, file au bout ou non : les décisions
        // sont dans [ListeningTally] et [QueueEnd], où elles se testent sans
        // lecteur.
        if let step {
            listening.follow(step, songID: currentSong?.id)
            end.follow(step, from: origin)
        }

        switch step {
        case .play:
            loadCurrent(autoplay: true)

        case .restart:
            seek(to: 0)
            player.play()

        case .rewind:
            seek(to: 0)

        case .stop:
            // Le retour au début fait partie de l'arrêt : il garde ce que
            // [QueueEnd] vient de décider.
            player.pause()
            seek(to: 0, keepingEnd: true)

        case nil:
            break
        }
    }

    private func loadCurrent(autoplay: Bool) {
        guard let song = currentSong else { return }

        player.replaceCurrentItem(with: AVPlayerItem(url: song.url))
        end.loaded()
        position = 0
        duration = song.duration
        // Un item neuf est une nouvelle écoute, même s'il porte le morceau
        // d'avant. Un fichier illisible ne fait jamais avancer la position :
        // il ne compte pas.
        listening.start(songID: song.id)

        if autoplay {
            activateSession()
            player.play()
        }
        updateNowPlayingInfo(for: song)
    }

    // MARK: - Session audio et observation

    private func configureAudioSession() {
        // `.playback` : le son continue quand l'écran se verrouille et ignore
        // l'interrupteur silencieux — c'est ce qu'on attend d'un lecteur.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
    }

    private func activateSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// Le morceau joue, ou se charge parce qu'on a demandé qu'il joue.
    ///
    /// Au changement de morceau, `AVPlayer` passe de `.playing` à
    /// `.waitingToPlayAtSpecifiedRate` le temps de charger le suivant, puis
    /// revient à `.playing`. Lire seulement `.playing` montrait tout l'état
    /// « pause » entre les deux : la pochette qui recule, « En pause »,
    /// le disque sur « Lecture ». L'attente compte donc comme une lecture —
    /// l'intention, comme le `playingOrStarting` d'Android.
    ///
    /// Sauf une attente qui ne finira pas : un fichier illisible (supprimé,
    /// corrompu) laisse l'item en `.failed` et le lecteur attend sans fin,
    /// avec `noItemToPlay` pour raison (relevé au simulateur). Compter cette
    /// attente comme une lecture laissait « En lecture » à l'écran, compteur
    /// figé à 0:00.
    nonisolated static func showsPlaying(
        _ status: AVPlayer.TimeControlStatus,
        waitingReason: AVPlayer.WaitingReason?,
        itemFailed: Bool,
    ) -> Bool {
        switch status {
        case .playing: true
        case .waitingToPlayAtSpecifiedRate: !itemFailed && waitingReason != .noItemToPlay
        case .paused: false
        @unknown default: false
        }
    }

    /// [showsPlaying(_:waitingReason:itemFailed:)] appliqué à l'état réel du
    /// lecteur.
    private var playerShowsPlaying: Bool {
        Self.showsPlaying(
            player.timeControlStatus,
            waitingReason: player.reasonForWaitingToPlay,
            itemFailed: player.currentItem?.status == .failed,
        )
    }

    /// Le taux annoncé à `MPNowPlayingInfoCenter` : celui du lecteur quand il
    /// avance vraiment, nul sinon.
    ///
    /// Le système extrapole le temps écoulé à partir de ce taux. Pendant une
    /// attente, `rate` garde le taux voulu (1) alors que rien n'avance : le
    /// compteur de l'écran verrouillé filerait pendant un chargement, et sur
    /// un morceau illisible sans fin. L'écran de l'app, lui, montre
    /// l'intention ([showsPlaying(_:waitingReason:itemFailed:)]) ; l'écran
    /// verrouillé suit l'état réel, corrigé dès que la lecture reprend.
    nonisolated static func announcedRate(_ status: AVPlayer.TimeControlStatus, rate: Float) -> Float {
        status == .playing ? rate : 0
    }

    private var nowPlayingRate: Float { Self.announcedRate(player.timeControlStatus, rate: player.rate) }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.5, preferredTimescale: 600),
            queue: .main,
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(at: time) }
        }

        // Trois sources pour un seul état : l'échec d'un item ou la raison de
        // l'attente peuvent changer sans que `timeControlStatus` bouge. Chaque
        // notification relit l'état entier sur le main actor, où il est lu.
        let refresh: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.refreshPlayingState() }
        }
        statusObservations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { _, _ in refresh() },
            player.observe(\.reasonForWaitingToPlay, options: [.new]) { _, _ in refresh() },
            player.observe(\.currentItem?.status, options: [.new]) { _, _ in refresh() },
        ]

        // `object: nil` : l'item change à chaque morceau, et l'observateur est
        // posé une fois. La notification vient donc de **tout** item qui
        // finit, d'où le filtre sur l'item courant : une fin livrée en retard,
        // après le chargement d'un autre morceau, ferait sinon avancer la file
        // depuis le nouveau, et pourrait poser « Écoute terminée » à tort.
        // La comparaison se fait sur le main actor, où l'item est remplacé.
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification,
            object: nil,
            queue: .main,
        ) { [weak self] notification in
            // Ni l'item ni la notification ne sont `Sendable` : seule leur
            // identité passe au main actor.
            let finished = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            // Fin naturelle du morceau : `userInitiated: false` laisse le mode
            // « répéter le morceau » s'appliquer, contrairement au bouton.
            MainActor.assumeIsolated {
                guard let self, let current = self.player.currentItem,
                      finished == ObjectIdentifier(current)
                else { return }
                self.apply(self.playbackQueue.next(userInitiated: false), from: .naturalEnd)
            }
        }
    }

    private func tick(at time: CMTime) {
        position = time.seconds.isFinite ? time.seconds : 0

        if let listened = listening.observe(position: position) {
            history.record(songID: listened)
        }

        // La durée du tag peut manquer ou mentir : dès que l'item connaît la
        // sienne, elle fait foi.
        if let itemDuration = player.currentItem?.duration.seconds,
           itemDuration.isFinite, itemDuration > 0 {
            duration = itemDuration
        }
    }

    // MARK: - Écran verrouillé et centre de contrôle

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remote { $0.resume() } ?? .commandFailed }
        }

        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remote { $0.player.pause() } ?? .commandFailed }
        }

        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remote { $0.togglePlayPause() } ?? .commandFailed }
        }

        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remote { $0.skipNext() } ?? .commandFailed }
        }

        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remote { $0.skipPrevious() } ?? .commandFailed }
        }

        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let event = event as? MPChangePlaybackPositionCommandEvent else {
                    return .commandFailed
                }
                return self.remote { $0.seek(to: event.positionTime) }
            }
        }
    }

    /// Exécute une commande venue de l'écran verrouillé, sauf si la file est
    /// vide — auquel cas iOS doit savoir qu'il n'y a rien à commander.
    private func remote(_ action: (PlaybackController) -> Void) -> MPRemoteCommandHandlerStatus {
        guard currentSong != nil else { return .noSuchContent }
        action(self)
        return .success
    }

    /// Recalcule l'état affiché à partir du lecteur, à chaque notification KVO.
    private func refreshPlayingState() {
        isPlaying = playerShowsPlaying
        // Relancé — disque, écran verrouillé, casque —, le dernier morceau
        // rejoue : la file n'est plus au bout.
        if isPlaying { end.resumed() }
        updateNowPlayingPlaybackState()
    }

    /// Reprise depuis un contrôle distant : la session peut avoir été
    /// désactivée par une interruption (appel, autre app).
    private func resume() {
        activateSession()
        player.play()
    }

    private func updateNowPlayingInfo(for song: Song) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: song.title,
            MPMediaItemPropertyArtist: song.displayArtist,
            MPMediaItemPropertyAlbumTitle: song.displayAlbum,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: nowPlayingRate,
        ]

        if let artworkURL = song.artworkURL,
           let data = try? Data(contentsOf: artworkURL),
           let image = UIImage(data: data) {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Met à jour la position et le taux sans reconstruire la pochette — c'est
    /// appelé à chaque lecture/pause et à chaque déplacement du curseur.
    private func updateNowPlayingPlaybackState() {
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        info[MPNowPlayingInfoPropertyPlaybackRate] = nowPlayingRate
        info[MPMediaItemPropertyPlaybackDuration] = duration
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
