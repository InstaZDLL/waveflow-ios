import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce que `PlaybackController` envoie au serveur d'un morceau du serveur :
/// le signal « en cours d'écoute » au début réel du son et à chaque reprise,
/// et l'écoute au serveur seul, jamais à l'historique de l'appareil.
///
/// Mac seulement (AVFoundation) : exclu du harnais Linux. Les tickets
/// viennent d'`InMemoryCatalogSource`, chaque ticket ouvre un item qui ne
/// charge jamais ([NeverLoading]), et le lecteur est un [ScriptedPlayer] :
/// le test dit quand le son commence et quelles positions passent. Du vrai
/// son fabriqué par le test jouait seul, mais restait sans se charger plus
/// d'une minute dans la suite entière (mesuré), à côté des items des autres
/// suites qui ne chargent jamais.
///
/// En série, comme `RemotePlaybackTests` : la notification de fin de morceau
/// est commune à tous les lecteurs.
@Suite(.serialized, .timeLimit(.minutes(1)))
final class RemoteScrobbleTests {

    /// Les demandes des items du test, lâchées à sa fin ([NeverLoading]).
    private let loading = NeverLoading()

    deinit { loading.release() }

    private typealias Fixture = RemoteCatalogFixture

    private static let account = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")
    private static let other = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "bea")

    /// Des identifiants du serveur : un autre ne part jamais (N2).
    private static let trackIDs = [
        "11111111-2222-4333-8444-555555555555",
        "66666666-7777-4888-9999-000000000000",
    ]

    private let songs = RemoteScrobbleTests.trackIDs.map { Fixture.song($0, album: "A") }
    private let destination = InMemoryScrobbleDestination(holder: RemoteScrobbleTests.account)
    private let history = InMemoryPlayHistoryRepository()
    private let sound = ScriptedPlayer()
    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))

    private func makePlayer() -> (PlaybackController, ScrobbleStore) {
        let scrobbles = ScrobbleStore(destination: destination, storage: InMemoryScrobbleStorage())
        scrobbles.update(account: Self.account)
        let player = PlaybackController(
            history: PlayHistoryStore(repository: history),
            streams: StreamResolver(
                source: InMemoryCatalogSource(
                    albums: [RemoteAlbumDetail(album: Fixture.album("A"), songs: songs)],
                    holder: Self.account,
                    now: clock.read,
                ),
                now: clock.read,
            ),
            scrobbles: scrobbles,
            player: sound,
            makeItem: { [loading] in loading.item(for: $0) },
        )
        player.serverAccountChanged(to: Self.account)
        return (player, scrobbles)
    }

    /// Laisse passer les notifications du lecteur — relues sur le main actor
    /// par une tâche — et les signaux qu'elles font partir.
    private func settle(_ scrobbles: ScrobbleStore) async {
        await drain()
        await scrobbles.waitForAnnouncements()
    }

    /// Laisse passer les notifications du lecteur sans attendre les signaux :
    /// pour un signal que le faux retient.
    private func drain() async {
        for _ in 0..<5 { await Task.yield() }
    }

    /// Cède la main jusqu'à ce que `condition` tienne, en écoutant
    /// l'annulation : la limite de temps en fait un échec.
    private func waitUntil(_ condition: () -> Bool) async throws {
        while !condition() {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    /// Lance `songs` depuis `startIndex` et attend leur ticket : le lecteur a
    /// reçu l'ordre de jouer, le son n'a pas commencé.
    private func start(
        _ player: PlaybackController,
        _ scrobbles: ScrobbleStore,
        at startIndex: Int = 0,
    ) async {
        player.play(songs, startIndex: startIndex, account: Self.account)
        await player.resolving?.value
        await settle(scrobbles)
    }

    // MARK: - En cours d'écoute

    /// N14 : au début réel du son, pas au chargement ni à l'ordre de jouer,
    /// et sous le compte de la file.
    @Test func announcesWhenTheSoundStartsNotBefore() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        #expect(player.currentItem != nil)
        #expect(sound.timeControlStatus == .waitingToPlayAtSpecifiedRate)
        #expect(destination.announced.isEmpty)

        sound.soundStarts()
        await settle(scrobbles)

        #expect(destination.announced.map(\.trackID) == [Self.trackIDs[0]])
        #expect(destination.announced.first?.account == Self.account)
    }

    /// N17 remplacée : la pause n'envoie rien, la reprise renvoie. Un tampon
    /// qui se vide en pleine lecture n'est pas une pause : le son qui revient
    /// ne renvoie rien.
    @Test func announcesAgainOnResumeButNotOnPauseNorAfterAStall() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        sound.stalls()
        await settle(scrobbles)
        sound.soundStarts()
        await settle(scrobbles)
        #expect(destination.announced.count == 1)

        player.togglePlayPause()
        await settle(scrobbles)
        #expect(destination.announced.count == 1)

        player.togglePlayPause()
        await settle(scrobbles)
        #expect(destination.announced.count == 1)
        sound.soundStarts()
        await settle(scrobbles)
        #expect(destination.announced.map(\.trackID) == [Self.trackIDs[0], Self.trackIDs[0]])
    }

    /// Une répétition du même morceau est une nouvelle occurrence, et un
    /// nouveau signal — sans pause demandée entre les deux.
    @Test func announcesARepeatAgain() async {
        let (player, scrobbles) = makePlayer()
        while player.repeatMode != .one { player.cycleRepeatMode() }
        await start(player, scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        sound.reachesTheEnd()
        await settle(scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        #expect(destination.announced.map(\.trackID) == [Self.trackIDs[0], Self.trackIDs[0]])
    }

    /// Le morceau suivant est une nouvelle occurrence, au début de son son.
    @Test func announcesTheNextTrack() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        player.skipNext()
        await player.resolving?.value
        await settle(scrobbles)
        #expect(destination.announced.count == 1)
        sound.soundStarts()
        await settle(scrobbles)

        #expect(destination.announced.map(\.trackID) == Self.trackIDs)
    }

    /// Mis en pause juste avant que sa fin n'arrive, le morceau laisse la
    /// place au suivant sans le lancer : aucun signal avant le son de la
    /// reprise.
    @Test func announcesNothingForATrackLoadedInPause() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        sound.reachesTheEndWithItsSignalQueued()
        player.togglePlayPause()
        await withCheckedContinuation { done in OperationQueue.main.addOperation { done.resume() } }
        await player.resolving?.value
        await settle(scrobbles)
        #expect(player.currentTrack?.remoteTrack?.song.id == Self.trackIDs[1])
        #expect(sound.timeControlStatus == .paused)
        #expect(destination.announced.count == 1)

        player.togglePlayPause()
        sound.soundStarts()
        await settle(scrobbles)
        #expect(destination.announced.map(\.trackID) == Self.trackIDs)
    }

    // MARK: - Retour en arrière

    /// Un saut en arrière renvoie le signal : l'état posé au début expire à
    /// sa réception plus la durée du morceau, avant la fin de la réécoute.
    @Test func announcesAgainAfterAJumpBack() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        sound.plays(through: 30)
        await settle(scrobbles)

        player.seek(to: 10)
        await settle(scrobbles)

        #expect(destination.announced.map(\.trackID) == [Self.trackIDs[0], Self.trackIDs[0]])
    }

    /// « Précédent » passé les premières secondes rembobine le morceau : un
    /// retour en arrière, qui renvoie le signal.
    @Test func announcesAgainWhenPreviousRewinds() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        sound.plays(through: 10)
        await settle(scrobbles)

        player.skipPrevious()
        await settle(scrobbles)

        #expect(destination.announced.map(\.trackID) == [Self.trackIDs[0], Self.trackIDs[0]])
    }

    /// Un saut en avant ne renvoie rien : l'état posé expire après ce qui
    /// reste à jouer.
    @Test func announcesNothingAfterAJumpForward() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        sound.plays(through: 10)
        await settle(scrobbles)

        player.seek(to: 120)
        await settle(scrobbles)

        #expect(destination.announced.count == 1)
    }

    /// En pause, un saut en arrière n'envoie rien : le signal part à la
    /// reprise, une seule fois.
    @Test func announcesAJumpBackInPauseOnlyOnResume() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        sound.plays(through: 30)
        await settle(scrobbles)
        player.togglePlayPause()
        await settle(scrobbles)

        player.seek(to: 10)
        await settle(scrobbles)
        #expect(destination.announced.count == 1)

        player.togglePlayPause()
        await settle(scrobbles)
        sound.soundStarts()
        await settle(scrobbles)
        #expect(destination.announced.count == 2)
    }

    /// Un retour en arrière qui demande un ticket neuf : le signal attend le
    /// son du nouvel item, pas l'ancien, que le renouvellement fait taire.
    @Test func announcesAJumpBackWithAFreshTicketWhenTheNewSoundStarts() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        sound.plays(through: 30)
        await settle(scrobbles)

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 10)
        await player.resolving?.value
        await settle(scrobbles)
        #expect(player.currentItem != nil)
        #expect(destination.announced.count == 1)

        sound.soundStarts()
        await settle(scrobbles)
        #expect(destination.announced.count == 2)
    }

    /// Une file orpheline n'envoie rien non plus après un retour en arrière,
    /// même revenue au compte de la file.
    @Test func announcesNothingWhenAnOrphanedQueueJumpsBack() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        sound.plays(through: 30)
        await settle(scrobbles)

        player.serverAccountChanged(to: nil)
        player.serverAccountChanged(to: Self.account)
        player.seek(to: 10)
        await settle(scrobbles)

        #expect(player.currentItem != nil)
        #expect(destination.announced.count == 1)
    }

    /// Un signal qui attend la fin du précédent quand la file devient
    /// orpheline ne part pas, même si son compte revient avant (N15).
    @Test func withdrawsAWaitingAnnouncementWhenTheQueueLeavesItsAccount() async throws {
        destination.holdsAnnouncements = true
        destination.announcementsOutliveCancellation = true
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        try await waitUntil { destination.announcementsInFlight == 1 }

        player.togglePlayPause()
        player.togglePlayPause()
        sound.soundStarts()
        // Le second attend le premier, retenu malgré son annulation.
        try await waitUntil { scrobbles.announcementsInProgress == 2 }
        #expect(destination.announced.count == 1)
        player.serverAccountChanged(to: nil)
        player.serverAccountChanged(to: Self.account)
        destination.releaseAnnouncements()
        await settle(scrobbles)

        #expect(player.currentItem != nil)
        #expect(destination.announced.count == 1)
    }

    /// Une file orpheline n'envoie aucun signal, même revenue au compte de
    /// la file : la session est de nouveau celle de ce compte, et le client
    /// laisserait passer — seul le lecteur sait que la file a quitté son
    /// compte entre-temps (`queueLeftItsAccount`).
    @Test func announcesNothingForAnOrphanedQueueEvenBackUnderItsAccount() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        player.serverAccountChanged(to: nil)
        scrobbles.update(account: nil)
        player.serverAccountChanged(to: Self.account)
        scrobbles.update(account: Self.account)
        player.togglePlayPause()
        await settle(scrobbles)
        player.togglePlayPause()
        await settle(scrobbles)
        sound.soundStarts()
        await settle(scrobbles)

        #expect(player.currentItem != nil)
        #expect(destination.announced.count == 1)
    }

    // MARK: - L'écoute

    /// N1 : vingt secondes jouées font une écoute, qui part au serveur sous
    /// le compte de la file, et n'entre pas dans l'historique de l'appareil.
    @Test func sendsARemoteListenToTheServerOnly() async throws {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()

        sound.plays(through: 19.5)
        await settle(scrobbles)
        #expect(destination.submitted.isEmpty)
        sound.plays(through: 20.5, from: 20)
        while let flush = scrobbles.flushTask { await flush.value }

        #expect(destination.submitted.map(\.trackID) == [Self.trackIDs[0]])
        #expect(destination.submitted.first?.account == Self.account)
        var recorded: [PlayHistoryEntry] = []
        for try await entries in history.recent(limit: 10) {
            recorded = entries
            break
        }
        #expect(recorded.isEmpty)
    }

    /// N3 : l'écoute d'une file orpheline est celle du compte de la file, pas
    /// de la session qui l'a remplacé ; elle attend le retour de ce compte,
    /// et rien ne part sous l'autre.
    @Test func keepsTheListenOfAnOrphanedQueueForItsAccount() async {
        let (player, scrobbles) = makePlayer()
        await start(player, scrobbles)
        sound.soundStarts()

        player.serverAccountChanged(to: Self.other)
        scrobbles.update(account: Self.other)
        sound.plays(through: 20.5)
        while let flush = scrobbles.flushTask { await flush.value }

        #expect(player.currentItem != nil)
        #expect(scrobbles.pending.map(\.account) == [Self.account])
        #expect(scrobbles.pending.map(\.trackID) == [Self.trackIDs[0]])
        #expect(destination.calls.filter { !$0.isNowPlaying }.isEmpty)
    }
}

/// Un `AVPlayer` dont le test tient l'état du son et les positions, comme
/// le vrai les donne : jouer met en attente du son, qui commence quand le
/// test le dit ; la pause, la fin d'un morceau et un tampon vide sont des
/// états que le lecteur relit par KVO ; une position passe par l'observateur
/// périodique que le lecteur a posé.
///
/// L'item reste celui du lecteur réel (un [NeverLoading]) : seul l'état du
/// son est tenu à la main. `PlaybackEndTests` s'en sert aussi.
nonisolated final class ScriptedPlayer: AVPlayer {

    private var sound = AVPlayer.TimeControlStatus.paused
    /// Les lectures demandées : une lecture lancée puis coupée aussitôt ne se
    /// voit pas dans l'état qui reste.
    private(set) var launches = 0
    private var tick: ((CMTime) -> Void)?

    override var timeControlStatus: AVPlayer.TimeControlStatus { sound }

    /// Le taux demandé : `play()` le lève, une pause ou un arrêt le ramène à 0.
    private var asked: Float = 0
    override var rate: Float {
        get { asked }
        set { ask(newValue) }
    }

    override func play() {
        launches += 1
        ask(1)
        set(.waitingToPlayAtSpecifiedRate)
    }

    override func pause() { stops() }

    override func addPeriodicTimeObserver(
        forInterval interval: CMTime,
        queue: dispatch_queue_t?,
        using block: @escaping @Sendable (CMTime) -> Void,
    ) -> Any {
        tick = block
        return super.addPeriodicTimeObserver(forInterval: interval, queue: queue, using: block)
    }

    /// Le son commence, ou revient.
    func soundStarts() { set(.playing) }

    /// Le tampon se vide en pleine lecture : le lecteur attend, sans pause.
    func stalls() { set(.waitingToPlayAtSpecifiedRate) }

    /// Le lecteur s'arrête de lui-même, sans un mot : l'écran l'apprend avant
    /// toute fin de morceau.
    func stops() {
        ask(0)
        set(.paused)
    }

    /// Le creux d'une répétition : l'état repasse par l'arrêt un instant, le
    /// taux demandé reste (mesuré sur le vrai lecteur).
    func dips() { set(.paused) }

    /// L'item courant va au bout : `AVPlayer` s'arrête (`actionAtItemEnd`
    /// vaut `.pause`) et le signale.
    func reachesTheEnd() {
        stops()
        signalsTheEnd()
    }

    /// La fin de l'item courant, seule.
    func signalsTheEnd() {
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: currentItem)
    }

    /// Comme [reachesTheEnd()], mais la fin attend son tour sur la file
    /// principale : ce que le test fait ensuite, sans rendre la main, passe
    /// avant elle.
    func reachesTheEndWithItsSignalQueued() {
        stops()
        let item = currentItem
        OperationQueue.main.addOperation {
            NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        }
    }

    /// Les positions de `start` à `end`, toutes les demi-secondes, comme
    /// l'observateur périodique les livre en lecture.
    func plays(through end: Double, from start: Double = 0) {
        for position in stride(from: start, through: end, by: 0.5) {
            tick?(CMTime(seconds: position, preferredTimescale: 600))
        }
    }

    private func ask(_ next: Float) {
        guard next != asked else { return }
        willChangeValue(forKey: "rate")
        asked = next
        didChangeValue(forKey: "rate")
    }

    private func set(_ next: AVPlayer.TimeControlStatus) {
        guard next != sound else { return }
        willChangeValue(forKey: "timeControlStatus")
        sound = next
        didChangeValue(forKey: "timeControlStatus")
    }
}

/// Un item dont le test tient l'état : prêt ou en échec, sans attendre de
/// chargement. Son asset est celui d'un fichier absent, ou d'un [NeverLoading]
/// pour un morceau du serveur : `AVPlayer` le demande tout de même.
nonisolated final class ScriptedItem: AVPlayerItem {

    private var scripted = AVPlayerItem.Status.readyToPlay

    override var status: AVPlayerItem.Status { scripted }

    convenience init(at url: URL, status: AVPlayerItem.Status) {
        self.init(asset: AVURLAsset(url: url), status: status)
    }

    convenience init(asset: AVAsset, status: AVPlayerItem.Status) {
        self.init(asset: asset, automaticallyLoadedAssetKeys: nil)
        scripted = status
    }

    /// L'item échoue en route, et le dit par KVO comme le vrai.
    func fails() {
        willChangeValue(forKey: "status")
        scripted = .failed
        didChangeValue(forKey: "status")
    }
}
