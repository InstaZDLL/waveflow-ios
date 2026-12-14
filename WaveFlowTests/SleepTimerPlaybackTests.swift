import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce que `PlaybackController` fait de la minuterie de veille : la pause à
/// l'échéance, une échéance que rien ne dérègle, une reprise qui consomme
/// l'échéance passée, et aucune reprise après une interruption.
///
/// Mac seulement (AVFoundation) : exclue du harnais Linux, où l'échéance
/// s'éprouve sans lecteur (`SleepTimerTests`). Comme `RemotePlaybackTests`,
/// aucun réseau : les tickets viennent d'`InMemoryCatalogSource`, et chaque
/// item est servi par [NeverLoading], qui le laisse en chargement — le
/// lecteur montre la lecture demandée. L'horloge de la minuterie est
/// [ManualTime].
///
/// En série : la notification d'interruption est commune à tous les
/// lecteurs.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SleepTimerPlaybackTests {

    private static let account = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")

    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
    private let album = RemoteCatalogFixture.detail(RemoteCatalogFixture.album("a"), songs: 3)
    private let time = ManualTime()

    /// Un lecteur qui joue le premier morceau de l'album.
    private func playing() async -> PlaybackController {
        let source = InMemoryCatalogSource(albums: [album], holder: Self.account, now: clock.read)
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
            sleepTimer: time.sleepTimer(),
            makeItem: { NeverLoading.item(for: $0) },
        )
        player.serverAccountChanged(to: Self.account)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await player.resolving?.value
        return player
    }

    /// À l'échéance, une pause — pas un arrêt : le morceau reste.
    @Test func pausesPlaybackAtTheDeadline() async {
        let player = await playing()
        #expect(player.isPlaying)
        player.sleepTimer.start(minutes: 15)
        await time.sleepRequested(1)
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
    @Test func resumingAfterTheDeadlineKeepsPlaying() async {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        await time.sleepRequested(1)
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
    @Test func skippingAfterTheDeadlineKeepsPlaying() async {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        await time.sleepRequested(1)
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

    /// L'échéance tombe sur une lecture déjà arrêtée — une interruption
    /// audio, un appel — : elle la laisse en pause, et la fin de
    /// l'interruption, même avec « reprendre », ne la relance pas.
    @Test func leavesPlaybackPausedWhenTheInterruptionEnds() async {
        let player = await playing()
        player.sleepTimer.start(minutes: 15)
        await time.sleepRequested(1)
        let waiting = player.sleepTimer.waiting
        // `AVPlayer` s'arrête de lui-même pendant une interruption ; le
        // simulateur ne sait pas en provoquer : la pause en tient lieu.
        player.togglePlayPause()

        time.advance(to: .seconds(900))
        await waiting?.value
        NotificationCenter.default.post(
            name: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
            ],
        )
        await Task.yield()

        #expect(!player.isPlaying)
        #expect(player.sleepTimer.endsAt == nil)
    }
}
