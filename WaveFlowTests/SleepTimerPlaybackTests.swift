import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce que `PlaybackController` fait de la minuterie de veille : la pause à
/// l'échéance, une échéance que rien ne dérègle, une reprise qui consomme
/// l'échéance passée, un morceau enchaîné qu'elle arrête même en retard, et
/// aucune reprise après une interruption.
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
/// ([systemPauses]) : postées sur celui du système, elles atteindraient les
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
    private let systemPauses = NotificationCenter()

    private func makeSource() -> InMemoryCatalogSource {
        InMemoryCatalogSource(albums: [album], holder: Self.account, now: clock.read)
    }

    /// Un lecteur qui joue le premier morceau de l'album.
    private func playing() async -> PlaybackController { await playing(from: makeSource()) }

    private func playing(from source: InMemoryCatalogSource) async -> PlaybackController {
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
            sleepTimer: time.sleepTimer(),
            makeItem: { [loading] in loading.item(for: $0) },
            systemPauses: systemPauses,
        )
        player.serverAccountChanged(to: Self.account)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await player.resolving?.value
        return player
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

    /// « Suivant » après l'échéance relance la lecture : il la consomme
    /// aussi, comme la reprise.
    @Test func skippingAfterTheDeadlineKeepsPlaying() async throws {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        player.togglePlayPause()
        time.now = .seconds(905)

        player.skipNext()
        await player.resolving?.value
        time.advance(to: .seconds(905))
        await waiting?.value

        #expect(player.isPlaying)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.sleepTimer.endsAt == nil)
    }

    /// Le morceau finit, le suivant attend son ticket sans aucun son, et iOS
    /// suspend l'application jusque bien après l'échéance. Au retour, le
    /// ticket arrive avant ou après elle : dans les deux cas, rien ne joue
    /// sans un geste.
    @Test(arguments: [false, true])
    func lateDeadlineStopsTheChainedTrack(ticketArrivesFirst: Bool) async throws {
        let source = makeSource()
        let player = await playing(from: source)
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        source.hold()
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        while player.currentTrack?.remoteTrack?.song.id != "a-2" {
            try Task.checkCancellation()
            await Task.yield()
        }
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

    /// L'échéance tombe pendant une interruption audio — un appel, une
    /// alarme — : elle met la lecture en pause, et la fin de l'interruption,
    /// même avec « reprendre », ne la relance pas.
    ///
    /// Le début de l'interruption ne fait que garder le signet : `AVPlayer`
    /// s'arrête de lui-même sur un appareil, mais l'item de [NeverLoading]
    /// reste en lecture demandée, et c'est l'échéance qui le met en pause.
    @Test func pausesDuringAnInterruptionAndStaysPausedAfterIt() async throws {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting

        postInterruption(.began)
        #expect(player.isPlaying)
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
        systemPauses.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: info,
        )
    }
}
