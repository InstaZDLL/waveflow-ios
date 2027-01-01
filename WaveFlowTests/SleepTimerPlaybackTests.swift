import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce que `PlaybackController` fait de la minuterie de veille : la pause à
/// l'échéance, une échéance que rien ne dérègle, une reprise qui consomme
/// l'échéance passée, un morceau enchaîné qu'elle arrête même en retard et
/// qui ne se lance pas après elle, et aucune reprise après une interruption.
///
/// Mac seulement (AVFoundation) : exclue du harnais Linux, où l'échéance
/// s'éprouve sans lecteur (`SleepTimerTests`). Comme `RemotePlaybackTests`,
/// aucun réseau : les tickets viennent d'`InMemoryCatalogSource`, et chaque
/// item est servi par [NeverLoading], qui le laisse en chargement — le
/// lecteur montre la lecture demandée. Un chargeur par test, lâché à sa fin
/// comme dans les autres suites du lecteur : une demande gardée bloque un
/// fil d'AVFoundation au-delà du test. L'horloge de la minuterie est
/// [ManualTime].
///
/// Les interruptions passent par un centre propre à chaque test
/// ([systemEvents]) : postées sur celui du système, elles atteindraient les
/// lecteurs des suites qui tournent en parallèle — un signet écrit au
/// milieu de `RemoteBookmarkTests`. En série tout de même : l'écran
/// verrouillé et sa session audio sont communs.
@Suite(.serialized, .timeLimit(.minutes(1)))
final class SleepTimerPlaybackTests {

    /// Les demandes des items du test, lâchées à sa fin ([NeverLoading]).
    private let loading = NeverLoading()

    deinit { loading.release() }

    private static let account = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")

    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
    private let album = RemoteCatalogFixture.detail(RemoteCatalogFixture.album("a"), songs: 3)
    private let time = ManualTime()
    /// Les interruptions du test, qu'aucun lecteur d'une autre suite
    /// n'entend.
    private let systemEvents = NotificationCenter()

    private func makeSource() -> InMemoryCatalogSource {
        InMemoryCatalogSource(albums: [album], holder: Self.account, now: clock.read)
    }

    /// Un lecteur qui joue le premier morceau de l'album.
    private func playing() async -> PlaybackController { await playing(from: makeSource()) }

    private func playing(
        from source: InMemoryCatalogSource,
        on engine: AVPlayer = AVPlayer(),
    ) async -> PlaybackController {
        let player = makePlayer(from: source, on: engine)
        player.serverAccountChanged(to: Self.account)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await player.resolving?.value
        return player
    }

    private func makePlayer(from source: InMemoryCatalogSource, on engine: AVPlayer) -> PlaybackController {
        PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
            player: engine,
            sleepTimer: time.sleepTimer(),
            makeItem: { [loading] in loading.item(for: $0) },
            systemEvents: systemEvents,
        )
    }

    /// Signale la fin du morceau en cours, et attend que le lecteur l'ait
    /// traitée : son observateur passe par la file principale, dans l'ordre,
    /// et l'opération qui suit fait barrière.
    private func finishTrack(_ player: PlaybackController) async {
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        await withCheckedContinuation { done in
            OperationQueue.main.addOperation { done.resume() }
        }
    }

    /// Un `AVPlayer` qui compte les lectures qu'on lui demande : une lecture
    /// lancée puis coupée aussitôt ne se voit pas dans l'état qui reste.
    private nonisolated final class CountingPlayer: AVPlayer {
        /// Sans verrou : le lecteur et les tests ne s'en servent que du main
        /// actor, ce que la classe d'AVFoundation ne peut pas dire.
        private(set) nonisolated(unsafe) var plays = 0

        override func play() {
            plays += 1
            super.play()
        }
    }

    /// À l'échéance, une pause — pas un arrêt : le morceau reste.
    @Test func pausesPlaybackAtTheDeadline() async throws {
        let player = await playing()
        #expect(player.isPlaying)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        time.advance(to: .seconds(900))
        await waiting?.value

        #expect(!player.isPlaying)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-1")
        #expect(player.sleepTimer.endsAt == nil)
    }

    /// Changer de morceau, mettre en pause, reprendre : la même échéance,
    /// la même attente.
    @Test func keepsTheDeadlineAcrossTrackChangesAndPauses() async {
        let player = await playing()
        time.now = .seconds(10)
        player.sleepTimer.start(minutes: 15)
        let waiting = player.sleepTimer.waiting

        player.skipNext()
        await player.resolving?.value
        player.togglePlayPause()
        player.togglePlayPause()
        await player.resolving?.value
        player.skipPrevious()
        await player.resolving?.value

        #expect(player.sleepTimer.endsAt == .seconds(910))
        #expect(player.sleepTimer.waiting == waiting)
    }

    /// Une échéance passée pendant la pause — l'attente retenue par la
    /// suspension de l'application — ne coupe pas la lecture qu'on relance
    /// ensuite : la reprise la consomme, et le réveil qui suit n'arrête rien.
    @Test func resumingAfterTheDeadlineKeepsPlaying() async throws {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        player.togglePlayPause()
        time.now = .seconds(905)

        player.togglePlayPause()
        time.advance(to: .seconds(905))
        await waiting?.value

        #expect(player.isPlaying)
        #expect(player.sleepTimer.endsAt == nil)
    }

    /// « Suivant » ou un appui dans la file après l'échéance relancent la
    /// lecture : ils la consomment aussi, comme la reprise.
    @Test(arguments: [false, true])
    func skippingAfterTheDeadlineKeepsPlaying(fromTheQueue: Bool) async throws {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        player.togglePlayPause()
        time.now = .seconds(905)

        if fromTheQueue { player.jump(toPosition: 2) } else { player.skipNext() }
        await player.resolving?.value
        time.advance(to: .seconds(905))
        await waiting?.value

        #expect(player.isPlaying)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.sleepTimer.endsAt == nil)
    }

    /// « Précédent » après 3 s de morceau rembobine sans rien lancer :
    /// l'échéance passée, dont l'attente n'est pas encore réveillée, reste,
    /// et la pause tombe. La consommer laisserait la musique jouer sans fin.
    @Test func rewindingAfterTheDeadlineStillPauses() async throws {
        let source = makeSource()
        let player = await playing(from: source)
        // Un saut pendant que le ticket est en route pose la position
        // aussitôt : l'item, qui ne se charge jamais, ne la ferait pas avancer.
        source.hold()
        player.skipNext()
        let ticket = player.resolving
        player.seek(to: 10)
        source.releaseHeld()
        await ticket?.value
        try #require(player.position == 10)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        time.now = .seconds(905)
        player.skipPrevious()
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.sleepTimer.endsAt != nil)

        time.advance(to: .seconds(905))
        await waiting?.value
        #expect(!player.isPlaying)
        #expect(player.sleepTimer.endsAt == nil)
    }

    /// Le morceau finit, le suivant attend son ticket sans aucun son, et iOS
    /// suspend l'application jusque bien après l'échéance. Au retour, elle
    /// met en pause : le ticket encore en route ne lancera rien, et un
    /// morceau lancé avant elle (`ticketArrivesFirst`), qui se chargeait
    /// encore, s'arrête.
    @Test(arguments: [false, true])
    func lateDeadlineStopsTheChainedTrack(ticketArrivesFirst: Bool) async throws {
        let source = makeSource()
        let player = await playing(from: source)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        source.hold()
        await finishTrack(player)
        let ticket = player.resolving
        #expect(player.isPlaying)

        if ticketArrivesFirst {
            source.releaseHeld()
            await ticket?.value
            #expect(player.currentItem != nil)
        }
        time.advance(to: .seconds(900 + 3_600))
        await waiting?.value
        source.releaseHeld()
        await ticket?.value

        #expect(!player.isPlaying)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.sleepTimer.endsAt == nil)

        // Un geste relance, et rien ne le coupe.
        player.togglePlayPause()
        #expect(player.currentItem != nil)
        while !player.isPlaying {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    /// Au retour d'une suspension, le ticket du morceau enchaîné peut être
    /// traité avant la minuterie : l'échéance est passée, son attente pas
    /// encore réveillée. Aucune lecture n'est demandée, pas même pour être
    /// coupée aussitôt.
    @Test func ticketDeliveredAfterTheDeadlineNeverPlays() async throws {
        let source = makeSource()
        let engine = CountingPlayer()
        let player = await playing(from: source, on: engine)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        source.hold()
        await finishTrack(player)
        let ticket = player.resolving

        time.now = .seconds(905)
        source.releaseHeld()
        await ticket?.value

        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.currentItem != nil)
        #expect(player.sleepTimer.endsAt != nil)
        #expect(!player.isPlaying)
        #expect(engine.plays == 1)

        time.advance(to: .seconds(905))
        await waiting?.value
        #expect(!player.isPlaying)
        #expect(engine.plays == 1)
    }

    /// Le lancement refusé laisse une vraie pause : avant même le réveil de la
    /// minuterie, un appui reprend la lecture, et elle ne la coupe pas.
    @Test func tapAfterTheRefusedLaunchResumes() async throws {
        let source = makeSource()
        let engine = CountingPlayer()
        let player = await playing(from: source, on: engine)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        source.hold()
        await finishTrack(player)
        let ticket = player.resolving
        time.now = .seconds(905)
        source.releaseHeld()
        await ticket?.value
        #expect(engine.plays == 1)

        player.togglePlayPause()
        #expect(engine.plays == 2)
        #expect(player.sleepTimer.endsAt == nil)

        time.advance(to: .seconds(905))
        await waiting?.value
        #expect(player.isPlaying)
    }

    enum Gesture: CaseIterable { case pauseThenResume, skip, jump }

    /// Au même instant, un geste consomme l'échéance : le morceau joue à
    /// l'arrivée de son ticket, et la minuterie ne le coupe pas.
    @Test(arguments: Gesture.allCases)
    func gestureAfterTheDeadlinePlaysTheTicketInFlight(gesture: Gesture) async throws {
        let source = makeSource()
        let engine = CountingPlayer()
        let player = await playing(from: source, on: engine)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        source.hold()
        await finishTrack(player)

        time.now = .seconds(905)
        switch gesture {
        case .pauseThenResume:
            player.togglePlayPause()
            player.togglePlayPause()
        case .skip:
            player.skipNext()
        case .jump:
            player.jump(toPosition: 3)
        }
        let ticket = player.resolving
        #expect(ticket != nil)
        source.releaseHeld()
        await ticket?.value
        #expect(engine.plays == 2)

        time.advance(to: .seconds(905))
        await waiting?.value
        #expect(player.isPlaying)
        #expect(player.currentTrack?.remoteTrack?.song.id == (gesture == .pauseThenResume ? "a-2" : "a-3"))
    }

    /// Même règle sans ticket : un fichier de l'appareil que le lecteur
    /// enchaîne, ou le même qu'il répète, dans la tolérance de l'attente.
    @Test(arguments: [false, true])
    func nothingChainsWithoutATicketAfterTheDeadline(repeats: Bool) async throws {
        let engine = CountingPlayer()
        let player = makePlayer(from: makeSource(), on: engine)
        player.play([SongFixture.song("a.m4a"), SongFixture.song("b.m4a")], startIndex: 0)
        if repeats {
            while player.repeatMode != .one { player.cycleRepeatMode() }
        }
        #expect(engine.plays == 1)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        time.now = .seconds(900) + .milliseconds(500)
        await finishTrack(player)

        #expect(player.currentSong?.id == (repeats ? "a.m4a" : "b.m4a"))
        #expect(engine.plays == 1)
        #expect(engine.rate == 0)

        time.advance(to: .seconds(901))
        await waiting?.value
        #expect(!player.isPlaying)
        #expect(engine.plays == 1)
    }

    /// L'échéance tombe pendant une interruption audio — un appel, une
    /// alarme —, qui a déjà mis la lecture en pause : elle l'y laisse, et la
    /// fin de l'interruption, même avec « reprendre », ne la relance pas.
    @Test func pausesDuringAnInterruptionAndStaysPausedAfterIt() async throws {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        postInterruption(.began)
        #expect(!player.isPlaying)
        time.advance(to: .seconds(900))
        await waiting?.value
        #expect(!player.isPlaying)

        postInterruption(.ended, options: .shouldResume)
        await Task.yield()
        #expect(!player.isPlaying)
        #expect(player.sleepTimer.endsAt == nil)
    }

    /// Sur le centre du test : l'observateur du lecteur, sur la file
    /// principale, la reçoit avant le retour de `post`.
    private func postInterruption(
        _ type: AVAudioSession.InterruptionType,
        options: AVAudioSession.InterruptionOptions = [],
    ) {
        var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
        if type == .ended { info[AVAudioSessionInterruptionOptionKey] = options.rawValue }
        systemEvents.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: info,
        )
    }
}
