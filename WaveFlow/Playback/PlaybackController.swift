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
///
/// La file porte des fichiers de l'appareil **ou** des morceaux du serveur
/// ([QueueTrack]), jamais les deux : chaque commande de lecture construit une
/// file d'une seule source et remplace l'autre. Un morceau du serveur se lit
/// par l'URL d'un ticket, demandée à son chargement ([StreamResolver]) ; son
/// écoute et son signal « en cours d'écoute » partent au serveur seul
/// ([ScrobbleStore]), jamais dans l'historique de l'appareil. Long, il reprend
/// à son signet et le tient à jour ([PlayerBookmarks], D29).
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
    private var playbackQueue = PlaybackQueue<QueueTrack>()

    var queue: [QueueTrack] { playbackQueue.songs }
    var shuffleEnabled: Bool { playbackQueue.shuffleEnabled }
    var repeatMode: RepeatMode { playbackQueue.repeatMode }

    /// Ce que joue le lecteur, de l'appareil ou du serveur : ce que montrent
    /// le lecteur, le mini-lecteur et l'écran verrouillé.
    var currentTrack: QueueTrack? { playbackQueue.current }

    /// Le fichier de l'appareil en cours, `nil` pendant un morceau du
    /// serveur : ce que lisent l'accueil, la bibliothèque et l'historique, qui
    /// ne doivent jamais voir un morceau distant.
    var currentSong: Song? { currentTrack?.localSong }

    // L'ordre de traversée, aléatoire et répétition compris : ce que le
    // lecteur annonce (« Piste 2 sur 7 », « Ensuite · titre ») et ce que la
    // feuille de la file liste. Relayé tel quel, voir [PlaybackQueue].
    var currentPosition: Int? { playbackQueue.currentPosition }
    var nextUp: QueueTrack? { playbackQueue.nextUp }
    var upcoming: [QueueTrack] { playbackQueue.upcoming }
    var upcomingCount: Int { playbackQueue.upcomingCount }
    var previousInOrder: [QueueTrack] { playbackQueue.previousInOrder }

    /// Avancement dans le morceau, entre 0 et 1 (0 si la durée est inconnue).
    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(position / duration, 0), 1)
    }

    // MARK: - Interne

    private let player: AVPlayer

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

    /// Où vont les écoutes des morceaux du serveur, et leur signal « en
    /// cours d'écoute » ; `nil` pour un lecteur qui n'envoie rien, celui des
    /// tests qui n'en parlent pas.
    @ObservationIgnored private let scrobbles: ScrobbleStore?

    /// Quand signaler le morceau du serveur en cours : à son début réel, puis
    /// à chaque reprise après une pause.
    @ObservationIgnored private var nowPlaying = NowPlayingCue()

    // MARK: Morceaux du serveur

    /// Les tickets de flux : demandés au chargement d'un morceau du serveur,
    /// et redemandés quand le sien ne vaut plus — périmé, ou refusé par le
    /// serveur.
    @ObservationIgnored private let streams: StreamResolver

    /// Le compte connecté au serveur, tenu à jour par `RootView` comme celui
    /// du catalogue. Une file du serveur lancée sous un autre est orpheline :
    /// voir [isOrphaned].
    @ObservationIgnored private var serverAccount: CatalogAccount?

    /// Le compte de la file a été quitté depuis son lancement. Ne se lève pas
    /// au retour de ce compte : le morceau en cours va au bout, puis la file
    /// se vide, même après une reconnexion au même compte. Seul un nouveau
    /// lancement ([startQueue]) le remet à zéro.
    ///
    /// Observable : les vues du lecteur le lisent (`TrackArtwork`) pour que
    /// le morceau finisse sans sa pochette, comme à l'écran verrouillé.
    private(set) var queueLeftItsAccount = false

    /// Le ticket du morceau courant en route : le lecteur n'a pas encore
    /// d'item. Exposé pour les tests, qui l'attendent comme `AVPlayer`
    /// attendrait sa réponse.
    @ObservationIgnored private(set) var resolving: Task<Void, Never>?

    /// La lecture est-elle voulue ? Le `playWhenReady` d'Android : levée par
    /// chaque lancement, baissée par chaque pause — bouton, écran verrouillé,
    /// minuterie, système — et par l'arrêt en fin de file.
    ///
    /// `AVPlayer` ne peut pas le dire : il s'arrête de lui-même à la fin d'un
    /// morceau, son taux déjà à 0 quand elle arrive ici (mesuré), comme à une
    /// pause. Or cette fin passe par la file principale, où une pause a pu la
    /// devancer : sans cette intention, le morceau suivant se lancerait malgré
    /// elle ([observePlayer()]).
    ///
    /// Pendant [resolving], le lecteur n'a rien à mettre en pause : c'est elle
    /// que le bouton bascule, que l'écran montre et que l'item suit à son
    /// arrivée.
    @ObservationIgnored private var wantsToPlay = false

    /// Où reprendre le morceau quand son ticket arrive : 0 au chargement, la
    /// position du moment après un ticket périmé, la cible d'un saut demandé
    /// pendant l'attente.
    @ObservationIgnored private var resolvedStart: TimeInterval = 0

    /// L'échec de l'item courant a déjà été réessayé avec un ticket neuf : un
    /// original qu'`AVPlayer` ne sait pas lire (Opus dans Ogg) échouerait
    /// encore, et sans borne on redemanderait sans fin.
    @ObservationIgnored private var retriedFailure = false

    /// D'où viennent les pochettes des morceaux du serveur à l'écran
    /// verrouillé : le chargeur des écrans du serveur, pour qu'une même
    /// empreinte ne se télécharge qu'une fois.
    @ObservationIgnored private let artwork: (any ServerArtworkSource)?

    /// Le chargement en cours de la pochette d'un morceau du serveur, annulé
    /// au morceau suivant. Exposé pour les tests, qui l'attendent.
    @ObservationIgnored private(set) var artworkLoad: Task<Void, Never>?

    /// Le fichier de la pochette posée à l'écran verrouillé, `nil` sans
    /// pochette. Exposé pour les tests : `MPNowPlayingInfoCenter` est commun
    /// à tous les lecteurs du processus, et des suites qui tournent ensemble
    /// s'y écraseraient.
    @ObservationIgnored private(set) var nowPlayingArtwork: URL?

    // MARK: Signets

    /// Les signets des pistes longues du serveur : lus quand une piste
    /// commence, écrits quand on la laisse (D29).
    @ObservationIgnored private let bookmarks: PlayerBookmarks

    /// La file envoyée au serveur, pour la reprendre sur un autre appareil
    /// (PL24).
    @ObservationIgnored private let queueReports: PlayerQueueReports

    /// La reprise au signet de la lecture en cours, que l'écran annonce
    /// (« Repris à 1:23:45 ») avec « Depuis le début » ; `nil` quand la
    /// lecture n'a pas repris, ou quand l'avis a été écarté. Toute nouvelle
    /// lecture l'efface : l'avis d'une lecture passée ne vaut plus.
    private(set) var resumeNotice: BookmarkResume?

    /// « Depuis le début » a ramené la piste au début, mais la base a refusé
    /// d'effacer son signet : l'écran le dit, avec « Réessayer ». Effacé, lui
    /// aussi, par toute nouvelle lecture.
    private(set) var bookmarkRemovalFailure: BookmarkResume?

    /// La cible du dernier saut direct demandé à `AVPlayer`, tant qu'il ne
    /// s'est pas achevé. Jusque-là, `position` dit encore l'endroit d'avant —
    /// et un tic de l'ancien endroit peut l'y reposer — : une pause ou un
    /// « suivant » juste après « Depuis le début », ou après un glissement
    /// de la barre, écrirait sinon le signet d'une position quittée.
    ///
    /// Garde non éprouvée : les items des tests ne chargent jamais, et
    /// `AVPlayer` y achève le saut sur-le-champ — un test passerait aussi
    /// sans elle. C'est sur un vrai flux que le saut reste en vol.
    @ObservationIgnored private var pendingSeekTarget: TimeInterval?

    /// Où la piste en est : la cible d'un saut encore en vol, sinon la
    /// position. Ce que garde son signet, et l'endroit où reprend un ticket
    /// renouvelé — l'item qu'il remplace n'a pas toujours fini de sauter.
    private var intendedPosition: TimeInterval { pendingSeekTarget ?? position }

    // MARK: Minuterie de veille

    /// La minuterie de veille, portée ici et non par une vue : elle court
    /// écran fermé, et la pause qu'elle déclenche est celle du lecteur. Son
    /// échéance ne bouge pas quand on change de morceau, qu'on met en pause
    /// ou qu'on reprend ([SleepTimer]).
    let sleepTimer: SleepTimer

    /// Fabrique l'item d'une URL — fichier de l'appareil ou ticket du serveur.
    /// Les tests y mettent un item dont le chargement ne finit jamais, ou qui
    /// échoue : sans quoi l'état de l'item dépendrait du réseau de la machine.
    @ObservationIgnored private let makeItem: (URL) -> AVPlayerItem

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
    @ObservationIgnored private nonisolated(unsafe) var applicationExitObservers: [NSObjectProtocol] = []
    @ObservationIgnored private nonisolated(unsafe) var systemPauseObservers: [NSObjectProtocol] = []
    /// Où écouter le système : ses pauses ([observeSystemPauses()]) et la
    /// sortie de l'application ([observeApplicationExit()]).
    @ObservationIgnored private nonisolated let systemEvents: NotificationCenter

    /// - Parameters:
    ///   - personalData: où lire et écrire les signets, et par où la file part
    ///     au serveur ; `nil` pour un lecteur sans l'un ni l'autre, celui des
    ///     tests qui n'en parlent pas.
    ///   - scrobbles: où envoyer les écoutes des morceaux du serveur.
    ///   - player: le lecteur. Les tests des écoutes y mettent un `AVPlayer`
    ///     dont ils tiennent l'état du son et les positions : dans la suite
    ///     entière, un vrai fichier y restait sans se charger plus d'une
    ///     minute (mesuré), quand il joue aussitôt seul.
    ///   - sleepTimer: la minuterie de veille ; celle des tests a une
    ///     horloge qu'ils avancent eux-mêmes. `nil` pour celle de l'horloge
    ///     du système, construite ici : une valeur par défaut s'évaluerait
    ///     hors du main actor.
    ///   - systemEvents: où arrivent les interruptions audio, les sorties
    ///     perdues, l'arrière-plan et la fin de l'application ; le centre du
    ///     système par défaut, celui de l'app. Un test qui en poste les
    ///     siennes passe son propre centre : postées sur celui du système,
    ///     elles atteindraient les lecteurs des suites qui tournent en
    ///     parallèle, et leurs signets. La fin d'un item reste sur celui du
    ///     système : elle est filtrée par l'item.
    init(
        history: PlayHistoryStore,
        streams: StreamResolver,
        artwork: (any ServerArtworkSource)? = nil,
        personalData: PersonalDataStore? = nil,
        scrobbles: ScrobbleStore? = nil,
        player: AVPlayer = AVPlayer(),
        sleepTimer: SleepTimer? = nil,
        makeItem: @escaping (URL) -> AVPlayerItem = { AVPlayerItem(url: $0) },
        systemEvents: NotificationCenter = .default,
    ) {
        self.player = player
        self.systemEvents = systemEvents
        self.history = history
        self.scrobbles = scrobbles
        self.streams = streams
        self.artwork = artwork
        self.bookmarks = PlayerBookmarks(store: personalData)
        self.queueReports = PlayerQueueReports(store: personalData, client: UIDevice.current.name)
        self.sleepTimer = sleepTimer ?? SleepTimer()
        self.makeItem = makeItem
        self.sleepTimer.onExpire = { [weak self] in self?.sleepTimerExpired() }
        configureAudioSession()
        observePlayer()
        observeApplicationExit()
        observeSystemPauses()
        configureRemoteCommands()
    }

    deinit {
        // `deinit` n'est pas isolé : on ne touche qu'à des objets qui tolèrent
        // d'être défaits depuis n'importe quel thread.
        statusObservations.forEach { $0.invalidate() }
        // Le lecteur peut survivre au contrôleur — celui qu'un test lui
        // passe — : son observateur périodique se retire sur lui. Garde non
        // éprouvée : rien n'observe un jeton libéré sans être retiré.
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        applicationExitObservers.forEach { systemEvents.removeObserver($0) }
        systemPauseObservers.forEach { systemEvents.removeObserver($0) }
    }

    // MARK: - Commandes

    /// Charge [songs] comme file d'attente et démarre à [startIndex].
    func play(_ songs: [Song], startIndex: Int) {
        guard playbackQueue.load(songs.map(QueueTrack.local), startingAt: startIndex) else { return }
        startQueue()
    }

    /// Démarre [song] avec [songs] comme file — la bibliothèque entière depuis
    /// l'onglet Titres, l'album ou l'artiste depuis leur écran.
    func play(_ song: Song, in songs: [Song]) {
        guard playbackQueue.load(songs.map(QueueTrack.local), startingAt: .local(song)) else { return }
        startQueue()
    }

    /// Charge des morceaux du serveur comme file et démarre à [startIndex] —
    /// une page d'album, ou un résultat de recherche seul, comme Android.
    ///
    /// Aucun ticket n'est demandé ici : seul le morceau de départ en demande
    /// un, à son chargement, et chacun des suivants au sien.
    ///
    /// - Parameter account: le compte sous lequel la page a été lue ; sans
    ///   effet s'il n'est plus celui de la connexion — la page se ferme alors.
    func play(_ songs: [RemoteSong], startIndex: Int, account: CatalogAccount) {
        guard account == serverAccount else { return }
        let tracks = songs.map { QueueTrack.remote(RemoteTrack(song: $0, account: account)) }
        guard playbackQueue.load(tracks, startingAt: startIndex) else { return }
        startQueue()
    }

    /// [playShuffled(_:)] pour des morceaux du serveur.
    func playShuffled(_ songs: [RemoteSong], account: CatalogAccount) {
        guard account == serverAccount, !songs.isEmpty else { return }
        let tracks = songs.map { QueueTrack.remote(RemoteTrack(song: $0, account: account)) }
        guard playbackQueue.loadShuffled(tracks, startingAt: Int.random(in: tracks.indices)) else { return }
        startQueue()
    }

    /// Reprend la file laissée sur un autre appareil (PL22, PL23), sous le
    /// compte où elle a été lue : elle remplace celle d'ici, et part de son
    /// titre en cours, à sa position.
    func resume(_ queue: LeftQueue, account: CatalogAccount) {
        guard account == serverAccount else { return }
        let tracks = queue.songs.map { QueueTrack.remote(RemoteTrack(song: $0, account: account)) }
        guard playbackQueue.load(tracks, startingAt: queue.startIndex) else { return }
        startQueue(at: queue.startPosition)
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
              playbackQueue.loadShuffled(songs.map(QueueTrack.local), startingAt: Int.random(in: songs.indices))
        else { return }

        startQueue()
    }

    /// Démarre une file qu'on vient de charger : un nouveau lancement, qui
    /// n'hérite pas du compte quitté par la file d'avant.
    private func startQueue(at start: TimeInterval = 0) {
        queueLeftItsAccount = false
        sleepTimer.settleBeforeExplicitStart()
        loadCurrent(at: start, autoplay: true)
    }

    func togglePlayPause() {
        guard currentTrack != nil else { return }
        // Même règle que l'affichage : un appui pendant un chargement met en
        // pause, au lieu de redemander une lecture déjà demandée. [isPlaying]
        // compte aussi : un morceau qui vient de finir a pu arrêter le lecteur
        // quand l'écran montre encore la lecture et que sa fin attend sur la
        // file principale. L'appui vise ce que l'écran montre.
        if showsPlayingNow || isPlaying {
            pausePlayback()
        } else {
            sleepTimer.settleBeforeExplicitStart()
            startPlayback()
        }
        updateNowPlayingPlaybackState()
    }

    // Une file du serveur devenue orpheline ne passe à aucun autre morceau :
    // « suivant », « précédent » ou un appui dans la file la vident, sans
    // demander de ticket sous un compte qui n'est plus le sien.

    func skipNext() {
        guard !isOrphaned else { return clearQueue() }
        apply(playbackQueue.next(userInitiated: true), from: .gesture)
    }

    func skipPrevious() {
        guard !isOrphaned else { return clearQueue() }
        apply(playbackQueue.previous(elapsed: position), from: .gesture)
    }

    /// Joue le morceau placé à [position] dans l'ordre de traversée (à partir
    /// de 1) — un appui dans la feuille de la file.
    func jump(toPosition position: Int) {
        guard !isOrphaned else { return clearQueue() }
        apply(playbackQueue.jump(toPosition: position), from: .gesture)
    }

    /// Le compte du serveur a changé : connexion, déconnexion, autre compte
    /// ou autre serveur. Appelé par `RootView` au même moment que le
    /// catalogue.
    ///
    /// Une file du serveur lancée sous un autre compte devient orpheline. Son
    /// morceau en cours va au bout — son ticket est déjà scellé, il se lit
    /// sans session —, puis la lecture s'arrête et la file se vide ; aucun
    /// ticket ne part sous le nouveau compte. Sans morceau qui puisse aller
    /// au bout — ticket encore en route, item illisible, file déjà finie —, la
    /// file se vide tout de suite.
    func serverAccountChanged(to account: CatalogAccount?) {
        serverAccount = account
        if let track = currentTrack?.remoteTrack, track.account != account {
            queueLeftItsAccount = true
            // Un signal qui attend encore la fin du précédent partirait sous
            // le compte quitté — même revenu entre-temps (N15). Les écoutes,
            // elles, restent en file pour leur compte.
            scrobbles?.withdrawNowPlaying()
            // Les avis du signet parlent du compte quitté : ils ne restent pas
            // dans la session d'un autre, même si le morceau finit.
            resumeNotice = nil
            bookmarkRemovalFailure = nil
        }
        guard isOrphaned else { return }
        if resolving != nil || player.currentItem == nil || player.currentItem?.status == .failed || end.reached {
            return clearQueue()
        }
        dropNowPlayingArtwork()
    }

    /// Le morceau d'une file orpheline finit sans sa pochette, à l'écran
    /// verrouillé comme dans l'app (`TrackArtwork`) : la pochette publiée est
    /// retirée, le reste — titre, durée, position — gardé, et un chargement
    /// en cours abandonné.
    private func dropNowPlayingArtwork() {
        artworkLoad?.cancel()
        artworkLoad = nil
        guard nowPlayingArtwork != nil else { return }
        nowPlayingArtwork = nil
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPMediaItemPropertyArtwork] = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// La file vient du serveur, sous un compte qui n'est plus connecté — ou
    /// qui l'a été de nouveau après l'avoir quitté ([queueLeftItsAccount]).
    private var isOrphaned: Bool {
        guard let track = currentTrack?.remoteTrack else { return false }
        return queueLeftItsAccount || track.account != serverAccount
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
        // Un retour en arrière renvoie le signal « en cours d'écoute » : le
        // serveur fait expirer l'état à sa réception plus la durée du
        // morceau, et le perdrait en pleine réécoute. Armé ici, il part une
        // fois le saut posé : tout de suite si le son continue, au début réel
        // du son si un ticket neuf recharge le morceau, à la reprise en
        // pause ; jamais pour une file orpheline.
        let rewinding = clamped < intendedPosition
        if rewinding { nowPlaying.rewound() }

        // Un morceau du serveur sans URL valable : son ticket est en route,
        // ou trop près de son échéance pour qu'on lui confie la plage visée —
        // le serveur répondrait 404 et l'item échouerait. Le saut devient
        // l'endroit où reprendre, avec un ticket neuf.
        //
        // Sauf dans une file orpheline, qui ne redemande aucun ticket : le
        // saut se fait dans l'item qu'elle a, que son ticket vaille encore ou
        // non ; s'il ne vaut plus, l'item échoue et la file se vide
        // ([retryFailedRemoteItem]).
        if let remote = currentTrack?.remoteTrack, !isOrphaned,
           resolving != nil || streams.needsTicket(for: remote) {
            position = clamped
            // Un saut direct encore en vol ne dit plus où est le lecteur : son
            // achèvement — abandonné quand l'item est retiré, sans position
            // lisible — reposerait sa cible sur celle-ci, et la reprise
            // repartirait de là.
            listening.abandonPendingSeek()
            pendingSeekTarget = nil
            if resolving != nil {
                resolvedStart = clamped
            } else if wantsToPlay {
                // L'intention, pas l'écran, comme [retryFailedRemoteItem] : un
                // item que son ticket périmé vient d'arrêter montre déjà la
                // pause, et le retirer ici empêcherait aussi sa relance.
                resolve(remote, at: clamped, autoplay: true)
            } else {
                // En pause, rien ne presse : la reprise demandera le ticket
                // (voir [needsFreshStream]), et un saut de plus ne coûtera
                // rien au serveur.
                player.replaceCurrentItem(with: nil)
            }
            updateNowPlayingPlaybackState()
            // Après le renouvellement, qui a fait taire l'ancien son : le
            // signal attend le nouveau.
            if rewinding { announceIfSoundStarted() }
            return
        }

        let jump = listening.seekRequested(to: clamped)
        pendingSeekTarget = clamped
        player.seek(to: CMTime(seconds: clamped, preferredTimescale: 600)) { [weak self] _ in
            MainActor.assumeIsolated { self?.didSeek(jump, to: clamped) }
        }
        if rewinding { announceIfSoundStarted() }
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
        pendingSeekTarget = nil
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
            listening.follow(step, track: currentTrack?.id)
            end.follow(step, from: origin)
        }
        // « Suivant », « précédent », un appui dans la file qui lancent un
        // morceau consomment une échéance passée, comme une reprise. Pas
        // « précédent » qui rembobine : il ne lance rien, et éteindre la
        // minuterie laisserait jouer sans fin le morceau qu'elle allait
        // arrêter. Une fin naturelle, jamais.
        if origin == .gesture, step == .play || step == .restart {
            sleepTimer.settleBeforeExplicitStart()
        }
        // Un geste lance toujours ; une fin n'enchaîne que si la lecture est
        // encore voulue ([wantsToPlay]). Sinon le morceau se charge en pause,
        // son ticket demandé tout de suite comme à tout chargement.
        let launches = origin == .gesture || wantsToPlay

        switch step {
        case .play:
            // Après une fin naturelle, la même piste qui revient — une file
            // d'une piste qui reboucle — est une répétition.
            loadCurrent(autoplay: launches, afterNaturalEnd: origin == .naturalEnd)

        case .restart:
            // Une répétition est une nouvelle lecture, comme la transition
            // `REPEAT` de Media3 : la piste est allée au bout, elle repart du
            // début — même si la base a refusé d'effacer son signet. La
            // lecture commence avant la reprise du lecteur, qui ferait sinon
            // oublier à `PlayerBookmarks` que la piste vient de finir.
            seek(to: 0)
            beginReading(at: 0, afterNaturalEnd: true)
            // Une nouvelle occurrence : un nouveau signal au début du son.
            trackStarted(currentTrack)
            // Mis en pause avant que sa fin n'arrive, il attend à 0:00.
            if launches { startPlayback() }

        case .rewind:
            seek(to: 0)

        case .stop:
            // Le retour au début fait partie de l'arrêt : il garde ce que
            // [QueueEnd] vient de décider.
            pausePlayback()
            seek(to: 0, keepingEnd: true)
            // La file au bout se reprendrait ailleurs à la dernière seconde :
            // elle y garde le début que l'écran montre.
            reportQueue()

        case nil:
            break
        }
    }

    private func loadCurrent(at start: TimeInterval = 0, autoplay: Bool, afterNaturalEnd: Bool = false) {
        guard let track = currentTrack else { return }

        // La piste d'avant est quittée pour celle-ci — fût-ce la même,
        // relancée — : son signet suit la position qu'elle avait atteinte,
        // avant que `position` ne revienne à 0.
        bookmarks.trackLeft(at: intendedPosition)
        pendingSeekTarget = nil
        cancelResolving()
        wantsToPlay = autoplay
        retriedFailure = false
        end.loaded()
        position = 0
        duration = track.duration
        // Un item neuf est une nouvelle écoute, même s'il porte le morceau
        // d'avant. Un fichier illisible ne fait jamais avancer la position :
        // il ne compte pas.
        listening.start(track.id)
        trackStarted(track)

        switch track {
        case .local(let song):
            streams.forget()
            player.replaceCurrentItem(with: makeItem(song.url))
            if autoplay { launchUnlessDue() }
        case .remote(let remote):
            resolve(remote, at: 0, autoplay: autoplay)
        }
        beginReading(at: start, afterNaturalEnd: afterNaturalEnd)
        updateNowPlayingInfo(for: track)
    }

    // MARK: - Signets

    /// Une nouvelle lecture du morceau courant commence à `start` : une
    /// piste longue du serveur y reprend à son signet, si les seuils de D29
    /// le disent, et l'écran l'annonce. Sa file part alors au serveur, à la
    /// position où la piste commence vraiment (PL24).
    ///
    /// Le saut passe par [seek(to:)], le seul chemin des sauts : il prévient
    /// le compte d'écoute, et suit les règles du ticket de flux — juste après
    /// le chargement, le ticket est en route, et le saut devient l'endroit où
    /// le morceau commencera.
    private func beginReading(at start: TimeInterval, afterNaturalEnd: Bool = false) {
        resumeNotice = nil
        bookmarkRemovalFailure = nil
        if let resume = bookmarks.trackStarted(currentTrack, at: start, afterNaturalEnd: afterNaturalEnd) {
            seek(to: resume.position)
            resumeNotice = resume
        } else if start > 0 {
            // Une file reprise à plus de 5 s : son signet ne l'emporte plus
            // (PL23).
            seek(to: start)
        }
        queueReports.trackStarted(currentTrack, in: playbackQueue.songs, at: intendedPosition)
    }

    /// « Depuis le début », touché sur l'avis de `resume` : la piste revient
    /// à 0:00 et son signet s'efface — la prochaine fois, elle part du début.
    ///
    /// Seulement si la lecture reprise est encore en cours : l'avis d'une
    /// autre piste, ou du même titre relancé depuis, ne ramène rien au début
    /// et n'efface rien. Le signet ne s'efface qu'une fois le saut demandé ;
    /// si la base le refuse, [bookmarkRemovalFailure] le dit.
    func restartFromBeginning(_ resume: BookmarkResume) {
        dismissResumeNotice(resume)
        // Un geste de l'écran, pas une écriture de la lecture : il ne vaut
        // que sous le compte ouvert, jamais pour une file orpheline.
        guard bookmarks.isCurrent(resume), resume.account == serverAccount else { return }
        seek(to: 0)
        removeBookmark(of: resume)
    }

    /// « Réessayer » après un effacement refusé ; sans effet, et l'avis
    /// retiré, si la lecture reprise n'est plus en cours. Seulement tant que
    /// l'échec est affiché : un signet écrit depuis, ou le compte quitté, le
    /// retirent, et un toucher en route n'efface plus rien.
    func retryBookmarkRemoval(_ resume: BookmarkResume) {
        guard bookmarkRemovalFailure == resume else { return }
        removeBookmark(of: resume)
    }

    private func removeBookmark(of resume: BookmarkResume) {
        guard bookmarks.isCurrent(resume) else {
            if bookmarkRemovalFailure == resume { bookmarkRemovalFailure = nil }
            return
        }
        bookmarkRemovalFailure = bookmarks.removeBookmark(of: resume) ? nil : resume
    }

    /// L'avis de reprise a fait son temps, ou on l'a écarté.
    func dismissResumeNotice(_ resume: BookmarkResume) {
        if resumeNotice == resume { resumeNotice = nil }
    }

    /// L'avis d'échec de l'effacement a été écarté sans réessayer.
    func dismissBookmarkRemovalFailure(_ resume: BookmarkResume) {
        if bookmarkRemovalFailure == resume { bookmarkRemovalFailure = nil }
    }

    // MARK: - Morceaux du serveur

    /// Demande l'URL de `track` et la charge à `start`, en lecture si
    /// `autoplay`.
    ///
    /// Le lecteur reste sans item pendant l'attente ; l'écran montre
    /// l'intention ([wantsToPlay]), comme il montre un chargement local
    /// en lecture. Une réponse arrivée après un autre chargement — la tâche
    /// est alors annulée — est jetée.
    private func resolve(_ track: RemoteTrack, at start: TimeInterval, autoplay: Bool) {
        // Une file orpheline ne demande plus de ticket, même revenue au compte
        // de la file : son morceau finit sur l'item qu'il a — la reprise et le
        // saut le gardent. Filet si un chemin de plus arrivait ici : sans
        // morceau qui puisse aller au bout, la file se vide.
        guard !isOrphaned else { return clearQueue() }
        cancelResolving()
        // Le morceau d'avant se tait pendant que le ticket arrive — sans quoi
        // « suivant » laisserait jouer l'ancien une seconde de plus —, et
        // l'item au ticket périmé ne demande plus rien au serveur.
        player.pause()
        player.replaceCurrentItem(with: nil)
        wantsToPlay = autoplay
        resolvedStart = start
        let id = QueueTrack.remote(track).id

        resolving = Task { [weak self] in
            guard let self else { return }
            let url: URL
            do {
                url = try await streams.url(for: track)
            } catch {
                guard !Task.isCancelled else { return }
                resolving = nil
                resolutionFailed(error)
                return
            }
            // Garde non éprouvée : un autre chargement annule la tâche avant
            // de changer de morceau, et la vérification ci-dessus suffit
            // donc ; celle-ci ne coûte rien.
            guard !Task.isCancelled, currentTrack?.id == id else { return }
            resolving = nil
            player.replaceCurrentItem(with: makeItem(url))
            // Par `seek(to:)`, le seul chemin des sauts ; le ticket est neuf,
            // il ne fait que poser la position.
            if resolvedStart > 0 { seek(to: resolvedStart) }
            if wantsToPlay { launchUnlessDue() }
            refreshPlayingState()
        }
        refreshPlayingState()
    }

    /// Le ticket du morceau courant n'est pas venu.
    ///
    /// Une annulation qui n'est pas celle de la tâche dit que la connexion
    /// n'est plus au compte de la file — aucune demande n'est partie : la
    /// file, orpheline, se vide. Tout autre échec — morceau retiré, réseau,
    /// réponse illisible — laisse le morceau illisible, comme un fichier
    /// local qui manque : à l'arrêt, la file en place, « suivant » ou la
    /// reprise pour réessayer.
    private func resolutionFailed(_ error: any Error) {
        if error is CancellationError { return clearQueue() }
        wantsToPlay = false
        refreshPlayingState()
    }

    private func cancelResolving() {
        resolving?.cancel()
        resolving = nil
    }

    /// Le morceau du serveur doit-il redemander son URL avant de jouer ? Sans
    /// item — ticket refusé, ou retiré par un saut en pause —, avec un item en
    /// échec, ou avec un ticket près de son échéance.
    private func needsFreshStream(_ track: RemoteTrack) -> Bool {
        player.currentItem == nil || player.currentItem?.status == .failed || streams.needsTicket(for: track)
    }

    /// Jouer, quelle que soit la source : le ticket en route jouera à son
    /// arrivée, un morceau du serveur sans URL valable en redemande une.
    ///
    /// Une file orpheline reprend l'item qu'elle a, sans redemander de
    /// ticket : son ticket, entré dans la marge de renouvellement, peut
    /// encore valoir, et le morceau en cours va au bout. S'il ne vaut plus,
    /// l'item échoue et la file se vide ([retryFailedRemoteItem]).
    private func startPlayback() {
        bookmarks.playbackResumed()
        wantsToPlay = true
        if resolving != nil {
            refreshPlayingState()
            return
        }
        if let remote = currentTrack?.remoteTrack, !isOrphaned, needsFreshStream(remote) {
            // Un item en échec a pu l'être par un ticket révoqué avant son
            // échéance : celui qu'on retient n'ouvrirait rien.
            if player.currentItem?.status == .failed { streams.forget() }
            retriedFailure = false
            // La destination d'un saut encore en vol, pas l'endroit d'avant :
            // garde non éprouvée, les items des tests achèvent tout saut
            // sur-le-champ.
            resolve(remote, at: intendedPosition, autoplay: true)
            return
        }
        launchUnlessDue()
    }

    /// Le seul endroit qui met `AVPlayer` en lecture. Rien ne s'y lance une
    /// fois l'échéance de la minuterie atteinte, même si son attente ne s'est
    /// pas encore réveillée : le morceau que le lecteur enchaîne — ticket
    /// arrivé au retour d'une suspension, fichier local, répétition — ferait
    /// sinon entendre son début avant la pause de [sleepTimerExpired()].
    ///
    /// Un lancement de l'utilisateur a consommé l'échéance avant d'arriver ici
    /// (`settleBeforeExplicitStart`) : il joue toujours.
    private func launchUnlessDue() {
        guard !sleepTimer.isDue else {
            // Un fichier enchaîné prend la place d'un item qui jouait : le
            // lecteur garderait son taux. À la fin réelle d'un morceau, il
            // s'est déjà arrêté.
            player.pause()
            // Rien ne joue ni ne va jouer : l'échéance vaut la pause qu'elle
            // pose à son réveil, et un appui d'ici là est une reprise —
            // aussitôt : l'écran n'attend pas la prochaine notification KVO,
            // comme dans [pausePlayback()].
            wantsToPlay = false
            isPlaying = false
            return
        }
        activateSession()
        player.play()
    }

    /// Toute pause passe ici : bouton, écran verrouillé, minuterie à son
    /// réveil, système, arrêt en fin de file. Une fin de morceau qui attendait
    /// son tour avancera la file sans rien lancer ([wantsToPlay]).
    ///
    /// Un lancement refusé par la minuterie ([launchUnlessDue]) n'y passe pas :
    /// il baisse l'intention lui-même, et le morceau n'a encore rien joué.
    private func pausePlayback() {
        wantsToPlay = false
        // La pause garde la position atteinte d'une piste longue (D29) — pendant
        // un ticket en route, l'endroit où elle reprendra.
        keepBookmarkPosition()
        reportQueue()
        nowPlaying.paused()
        if resolving != nil {
            refreshPlayingState()
            return
        }
        player.pause()
        // La pause est une intention, posée tout de suite : `isPlaying` ne
        // suivrait le lecteur qu'à la prochaine notification KVO, et si
        // celle-ci constatait un item en échec, sa relance
        // (`retryFailedRemoteItem`) reprendrait la lecture malgré la pause.
        // Course non éprouvée par un test.
        isPlaying = false
    }

    /// Vide la file et arrête tout : le lecteur, l'écran verrouillé et le
    /// mini-lecteur n'ont plus rien à montrer. L'aléatoire et la répétition
    /// restent réglés.
    private func clearQueue() {
        // L'arrêt du lecteur : la piste en cours garde sa position, et plus
        // aucun avis de reprise ne vaut.
        bookmarks.stopped(at: intendedPosition)
        pendingSeekTarget = nil
        resumeNotice = nil
        bookmarkRemovalFailure = nil
        cancelResolving()
        wantsToPlay = false
        streams.forget()
        player.pause()
        player.replaceCurrentItem(with: nil)
        playbackQueue.clear()
        end.loaded()
        position = 0
        duration = 0
        listening.start(nil)
        trackStarted(nil)
        artworkLoad?.cancel()
        artworkLoad = nil
        nowPlayingArtwork = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        refreshPlayingState()
    }

    // MARK: - En cours d'écoute

    /// Une nouvelle occurrence commence — morceau chargé, répété, ou file
    /// vidée : le signal du morceau quitté, s'il est encore en vol, est
    /// périmé (N18), et celui-ci partira au début réel de son son (N14).
    private func trackStarted(_ track: QueueTrack?) {
        nowPlaying.trackStarted(track)
        scrobbles?.withdrawNowPlaying()
    }

    /// Le son du morceau du serveur commence, ou reprend après une pause : le
    /// serveur l'apprend. Lu à chaque notification du lecteur sur son état
    /// réel — `.playing`, pas l'intention que l'écran montre : un chargement
    /// ou un ticket en route ne joue encore rien. Un tampon vide en pleine
    /// lecture n'arme rien ([NowPlayingCue]) : seule une pause le fait.
    ///
    /// Rien pour une file orpheline : son compte n'est plus celui de la
    /// session, et l'état qu'elle poserait serait celui d'un compte quitté.
    private func announceIfSoundStarted() {
        guard player.timeControlStatus == .playing, !isOrphaned, let track = nowPlaying.playing() else { return }
        scrobbles?.announceNowPlaying(track)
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

    /// Ce que l'écran montre et que le bouton bascule, lu à l'instant plutôt
    /// que dans [isPlaying], que les notifications KVO mettent à jour un peu
    /// après. Pendant un ticket en route, le lecteur n'a pas d'item :
    /// l'intention fait foi, comme pour un chargement local.
    ///
    /// Le bref arrêt entre deux morceaux ([isBetweenSongs]) y compte comme une
    /// lecture, pour l'écran autant que pour l'appui : le disque annoncerait
    /// sinon « Lecture » pendant qu'un appui met en pause.
    private var showsPlayingNow: Bool {
        resolving != nil ? wantsToPlay : playerShowsPlaying || isBetweenSongs
    }

    /// La lecture est voulue, et `AVPlayer` s'est arrêté de lui-même entre
    /// deux morceaux. L'écran y montre toujours la lecture, et un appui sur le
    /// bouton y vise la musique qui joue : le prendre pour une reprise
    /// lancerait le morceau suivant malgré lui.
    ///
    /// Trois moments, et eux seuls :
    /// - l'item neuf se charge encore. `play()` met le lecteur en attente,
    ///   puis il repasse par `.paused` le temps d'ouvrir le fichier — de 11 à
    ///   510 ms à chaque enchaînement, mesuré au simulateur (iOS 26.5 et
    ///   27.2) ;
    /// - le même morceau repart (« répéter le morceau »). Son item est déjà
    ///   prêt, à 0:00, et le même arrêt dure de 0 à 7 ms (mesuré au
    ///   simulateur, iOS 27.2). Le lecteur y garde son taux, qu'une pause ou
    ///   une fin de morceau ramène à 0 : c'est ce qui l'en distingue ;
    /// - l'item est à son terme, sa fin pas encore traitée. Dans les mêmes
    ///   mesures, l'arrêt du lecteur n'est jamais arrivé ici avant la fin,
    ///   mais rien ne promet cet ordre.
    ///
    /// Ailleurs, l'écran montre l'arrêt et l'appui lance la lecture : un item
    /// illisible garde [wantsToPlay] sans rien jouer, et un arrêt inexpliqué
    /// en plein morceau demanderait sinon deux appuis pour repartir.
    private var isBetweenSongs: Bool {
        guard resolving == nil, wantsToPlay, player.timeControlStatus == .paused else { return false }
        switch player.currentItem?.status {
        case .unknown: return true
        case .readyToPlay:
            if player.rate != 0 { return true }
            return duration > 0 && intendedPosition >= duration - Self.endMargin
        default: return false
        }
    }

    /// À combien du terme un item arrêté passe pour fini : deux tics de
    /// l'observateur périodique (0,5 s), dont `position` peut être en retard.
    private static let endMargin: TimeInterval = 1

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

        // Quatre sources pour un seul état : l'échec d'un item, la raison de
        // l'attente ou le taux, qui distingue une répétition d'un arrêt
        // ([isBetweenSongs]), peuvent changer sans que `timeControlStatus`
        // bouge. Chaque notification relit l'état entier sur le main actor, où
        // il est lu.
        let refresh: @Sendable () -> Void = { [weak self] in
            Task { @MainActor [weak self] in self?.refreshPlayingState() }
        }
        statusObservations = [
            player.observe(\.timeControlStatus, options: [.initial, .new]) { _, _ in refresh() },
            player.observe(\.reasonForWaitingToPlay, options: [.new]) { _, _ in refresh() },
            player.observe(\.rate, options: [.new]) { _, _ in refresh() },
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
                // Allé à son terme, même pour rejouer en boucle : écouté, son
                // signet s'efface (D29) — orphelin compris, sous son compte.
                // L'effacement pris rend caduc l'échec de « Depuis le début »
                // encore affiché : il n'y a plus rien à réessayer.
                if self.bookmarks.trackFinished() { self.bookmarkRemovalFailure = nil }
                // Le morceau d'une file orpheline est allé au bout : c'était
                // le dernier qu'elle pouvait jouer.
                guard !self.isOrphaned else { return self.clearQueue() }
                // Une pause a pu passer avant cette fin, qui attendait sur la
                // file principale : le morceau compte comme fini, mais rien ne
                // se lance ([wantsToPlay]).
                self.apply(self.playbackQueue.next(userInitiated: false), from: .naturalEnd)
            }
        }
    }

    /// L'application passe en arrière-plan, ou va s'arrêter : la piste en
    /// cours garde sa position, et la file part au serveur avec elle, comme à
    /// l'arrêt du service d'Android (D29, PL24).
    ///
    /// iOS ne promet pas `willTerminate` à une application qui tourne en
    /// arrière-plan — en lecture, l'arrière-plan audio la fait tourner —, et
    /// la fermer depuis le sélecteur la tue sans un mot. Le passage en
    /// arrière-plan (écran verrouillé, sélecteur, autre application) écrit
    /// donc aussi : une fermeture forcée ne perd que ce qui a été écouté
    /// depuis. Une application suspendue, en pause, a déjà écrit à sa pause.
    /// Non éprouvé sur appareil.
    private func observeApplicationExit() {
        applicationExitObservers = [
            UIApplication.didEnterBackgroundNotification,
            UIApplication.willTerminateNotification,
        ].map { name in
            systemEvents.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.keepBookmarkPosition()
                    self?.reportQueue()
                }
            }
        }
    }

    /// La position atteinte devient le signet d'une piste longue, sans rien
    /// arrêter. Une écriture que la base prend rend caduc l'échec d'un
    /// effacement : « Réessayer » effacerait sinon la nouvelle progression.
    private func keepBookmarkPosition() {
        if bookmarks.trackLeft(at: intendedPosition) { bookmarkRemovalFailure = nil }
    }

    /// La file part au serveur, à la position atteinte (PL24).
    private func reportQueue() {
        queueReports.playbackLeft(currentTrack, in: playbackQueue.songs, at: intendedPosition)
    }

    /// L'échéance de la minuterie de veille : une pause sèche, sans fondu
    /// ni « fin du morceau », comme Android — la pause du bouton, signet
    /// compris. Déjà en pause, parce qu'une interruption audio (un appel) a
    /// arrêté le lecteur, elle n'y change rien, et la fin de l'interruption
    /// ne relance rien ([observeSystemPauses()]) : la lecture reste en pause.
    ///
    /// En retard aussi, après une suspension : [pausePlayback()] retire
    /// l'intention d'un ticket en route comme il arrête un item lancé avant
    /// l'échéance, qui se chargeait encore. Ce qui arriverait après elle et
    /// avant ce réveil ne s'est pas lancé ([launchUnlessDue()]). Un
    /// lancement de l'utilisateur après l'échéance l'a éteinte
    /// (`settleBeforeExplicitStart`) : elle n'arrive pas ici.
    private func sleepTimerExpired() {
        pausePlayback()
        updateNowPlayingPlaybackState()
    }

    /// Les pauses que le système impose : une interruption (un appel, une
    /// alarme) et la sortie audio qui disparaît (un casque débranché).
    /// `AVPlayer` s'arrête de lui-même ; le reste suit ([systemPaused()]).
    ///
    /// Pour la sortie perdue, Android fait de même : `playWhenReady` tombe
    /// (`setHandleAudioBecomingNoisy`). Pour un appel, non : sa perte
    /// passagère du focus audio suspend la lecture sans baisser
    /// `playWhenReady`, et elle reprend seule ensuite. Baisser l'intention
    /// est ici le choix d'iOS, où l'application ne reprend pas d'elle-même.
    ///
    /// La fin d'une interruption ne relance donc rien, aujourd'hui. La
    /// minuterie de veille compte dessus : une échéance tombée pendant
    /// l'interruption doit laisser la lecture en pause. Une reprise à la fin
    /// de l'interruption devra vérifier qu'aucune échéance n'est passée
    /// entre-temps.
    private func observeSystemPauses() {
        let center = systemEvents
        let interruption = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main,
        ) { [weak self] notification in
            let began = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                == AVAudioSession.InterruptionType.began.rawValue
            guard began else { return }
            MainActor.assumeIsolated { self?.systemPaused() }
        }
        let route = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main,
        ) { [weak self] notification in
            let lost = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
            guard lost else { return }
            MainActor.assumeIsolated { self?.systemPaused() }
        }
        systemPauseObservers = [interruption, route]
    }

    /// Le système a mis la lecture en pause : la pause du bouton, signet
    /// compris. `AVPlayer` s'est déjà arrêté, mais il ne sait rien d'une fin
    /// de morceau en attente ni d'un ticket en route, qui lanceraient la suite
    /// pendant l'appel ou sur le haut-parleur.
    private func systemPaused() {
        pausePlayback()
        updateNowPlayingPlaybackState()
    }

    private func tick(at time: CMTime) {
        // Sans item, le temps livré ne désigne rien : un morceau du serveur
        // attend son ticket, ou en attendra un à la reprise, et sa position —
        // la cible d'un saut comprise — est celle où il reprendra. Un tic à 0
        // l'effacerait. Garde non éprouvée : la documentation d'`AVPlayer`
        // annonce un appel aux changements de temps, mais aucun n'est venu au
        // simulateur après le retrait de l'item, et un test qui ne le
        // provoque pas passerait aussi sans elle.
        guard player.currentItem != nil else { return }
        position = time.seconds.isFinite ? time.seconds : 0

        // Un fichier va à l'historique de l'appareil ; un morceau du serveur
        // au serveur seul, sous le compte de la file — même orpheline : son
        // écoute attend le retour de ce compte (N3).
        switch listening.observe(position: position) {
        case .local(let songID): history.record(songID: songID)
        case .remote(let account, let trackID): scrobbles?.record(trackID: trackID, as: account)
        case nil: break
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
            MainActor.assumeIsolated {
                self?.remote { player -> Void in
                    player.sleepTimer.settleBeforeExplicitStart()
                    player.startPlayback()
                } ?? .commandFailed
            }
        }

        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.remote {
                    $0.pausePlayback()
                    $0.updateNowPlayingPlaybackState()
                } ?? .commandFailed
            }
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
        guard currentTrack != nil else { return .noSuchContent }
        action(self)
        return .success
    }

    /// Recalcule l'état affiché à partir du lecteur, à chaque notification KVO.
    private func refreshPlayingState() {
        retryFailedRemoteItem()
        announceIfSoundStarted()
        isPlaying = showsPlayingNow
        // Relancé — disque, écran verrouillé, casque —, le dernier morceau
        // rejoue : la file n'est plus au bout.
        if isPlaying { end.resumed() }
        updateNowPlayingPlaybackState()
    }

    /// Un item du serveur en échec est réessayé **une** fois avec un ticket
    /// neuf, là où il en était.
    ///
    /// La marge de [StreamTicket.margin] couvre la reprise et le saut, pas la
    /// lecture d'un morceau plus long que le ticket — un mix de deux heures —,
    /// ni un ticket révoqué : le serveur répond alors 404 à la plage suivante.
    /// Un second échec reste affiché, comme un fichier local illisible.
    ///
    /// Orpheline, la file ne réessaie pas — ce serait un ticket sous un compte
    /// quitté — et ne garde pas non plus un morceau qui ne finira jamais : elle
    /// se vide, comme à la fin du morceau.
    private func retryFailedRemoteItem() {
        guard resolving == nil,
              player.currentItem?.status == .failed,
              let remote = currentTrack?.remoteTrack
        else { return }
        if isOrphaned { return clearQueue() }
        guard !retriedFailure else { return }
        retriedFailure = true
        streams.forget()
        // L'intention ([wantsToPlay]), ni le taux ni [isPlaying] : un item en
        // échec a pu arrêter le lecteur, et l'écran le montrer en pause, avant
        // que son échec n'arrive ici. La relance resterait alors en pause sans
        // que personne l'ait demandé. Une vraie pause, elle, a baissé
        // l'intention : le ticket neuf se charge sans rien lancer.
        // La destination d'un saut encore en vol, comme à la reprise après
        // l'échéance : garde non éprouvée.
        resolve(remote, at: intendedPosition, autoplay: wantsToPlay)
    }

    private func updateNowPlayingInfo(for track: QueueTrack) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.displayArtist,
            MPMediaItemPropertyAlbumTitle: track.displayAlbum,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: nowPlayingRate,
        ]

        artworkLoad?.cancel()
        artworkLoad = nil
        nowPlayingArtwork = nil
        if let file = track.artworkURL {
            setArtwork(file, in: &info)
        } else if let hash = track.serverArtworkHash(under: serverAccount, queueLeftItsAccount: queueLeftItsAccount),
                  let artwork {
            // L'empreinte ne part que sous le compte de la file — ici pour
            // `cachedFile(for:)`, lu dans la foulée, sans `await` ; le
            // téléchargement revérifie dans sa tâche. Garde non éprouvée : un
            // morceau du serveur ne se charge que sous ce compte — `play`
            // refuse un autre, une file orpheline se vide au lieu de passer
            // au suivant —, et aucun test n'atteint ce point sous un autre.
            // Elle tient si un chemin de chargement de plus oubliait cette
            // règle.
            // Déjà sur disque : posée avec le reste, sans clignoter. Sinon la
            // pochette de secours — aucune à l'écran verrouillé, comme un
            // morceau local sans pochette — jusqu'à l'arrivée du fichier.
            if let file = artwork.cachedFile(for: hash) {
                setArtwork(file, in: &info)
            } else {
                loadArtwork(hash, from: artwork, for: track)
            }
        }

        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Télécharge la pochette `hash` du morceau `trackID`, puis la pose à
    /// l'écran verrouillé — s'il joue encore. Un « suivant » annule ce
    /// chargement, et le chargeur rend alors `nil` (contrat de
    /// `ServerArtworkSource`) ; la garde sur le morceau courant ne s'en remet
    /// pas à ce contrat : une pochette arrivée en retard ne doit pas couvrir
    /// le morceau d'après. Sans fichier, rien n'est posé.
    private func loadArtwork(_ hash: String, from artwork: any ServerArtworkSource, for track: QueueTrack) {
        artworkLoad = Task { [weak self] in
            // La tâche s'exécute après sa création : une file quittée entre
            // les deux ne demande plus rien. `serverAccount` n'est toutefois
            // que la copie du lecteur, que `RootView` met à jour après la
            // connexion : le titulaire du chargeur peut déjà être un autre.
            // C'est donc le chargeur qui compare le compte de la file à son
            // titulaire, à l'instant où il le lit, avant toute requête.
            guard let self,
                  track.serverArtworkHash(under: self.serverAccount, queueLeftItsAccount: self.queueLeftItsAccount) != nil
            else { return }
            let file = await artwork.file(for: hash, expecting: track.remoteTrack?.account)
            guard let file, self.currentTrack?.id == track.id else { return }
            let shown = MPNowPlayingInfoCenter.default().nowPlayingInfo
            var info = shown ?? [:]
            self.setArtwork(file, in: &info)
            // Rien à compléter si l'écran verrouillé a été vidé entre-temps.
            if shown != nil { MPNowPlayingInfoCenter.default().nowPlayingInfo = info }
        }
    }

    /// Pose dans `info` la pochette lue dans `file`, si c'est une image.
    private func setArtwork(_ file: URL, in info: inout [String: Any]) {
        guard let data = try? Data(contentsOf: file), let image = UIImage(data: data) else { return }
        info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        nowPlayingArtwork = file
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
