import AVFoundation
import Foundation
import Testing
import UIKit
@testable import WaveFlow

/// Quand `PlaybackController` envoie sa file au serveur, et comment il reprend
/// celle d'un autre appareil (PL22 à PL26).
///
/// Mac seulement (AVFoundation) : ce qui part et ce qu'en fait le store
/// s'éprouvent au harnais (`PlayerQueueReportsTests`, `PlayQueueSyncTests`).
/// Les mêmes précautions que `RemoteBookmarkTests` : aucun réseau, des items qui
/// ne se chargent jamais, un centre de notifications propre au test. Le ticket
/// reste retenu : une position se pose sans attendre `AVPlayer`.
@Suite(.serialized, .timeLimit(.minutes(1)))
final class RemoteQueueTests {

    private let loading = NeverLoading()
    private let systemEvents = NotificationCenter()

    deinit { loading.release() }

    private static let ana = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")
    private static let ids = (1...3).map { "6f1c1d2e-0000-4000-8000-00000000000\($0)" }

    private let album = RemoteAlbumDetail(
        album: RemoteCatalogFixture.album("mixes", songCount: 3),
        songs: ids.map { RemoteCatalogFixture.song($0, durationMs: 5_400_000) },
    )

    private let repository = InMemoryPersonalDataRepository()

    private func makeStore() -> PersonalDataStore {
        let source = InMemoryPersonalDataSource(holder: Self.ana)
        source.failure = URLError(.notConnectedToInternet)
        let store = PersonalDataStore(source: source, repository: repository) { _ in
            try await Task.sleep(for: .seconds(1_000_000))
        }
        store.update(account: Self.ana)
        return store
    }

    private func makePlayer(_ store: PersonalDataStore) -> PlaybackController {
        let source = InMemoryCatalogSource(albums: [album], holder: Self.ana)
        source.hold()
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source),
            personalData: store,
            makeItem: { [loading] in loading.item(for: $0) },
            systemEvents: systemEvents,
        )
        player.serverAccountChanged(to: Self.ana)
        return player
    }

    /// La dernière file mise en file d'écritures.
    private func sent() -> PlayQueueWrite? {
        repository.stored(Self.ana.storageKey)?.writes.items.last { $0.write.playQueue != nil }?.write.playQueue
    }

    private func leftQueue(at positionMs: Int64) throws -> LeftQueue {
        try #require(LeftQueue(songs: album.songs, currentID: Self.ids[1], positionMs: positionMs, client: "Pixel 8"))
    }

    // MARK: - L'envoi

    @Test func trackChangesAndPausesSendTheQueue() {
        let player = makePlayer(makeStore())

        player.play(album.songs, startIndex: 1, account: Self.ana)
        #expect(sent()?.trackIDs == Self.ids)
        #expect(sent()?.currentID == Self.ids[1])
        #expect(sent()?.positionMs == 0)
        #expect(sent()?.client == UIDevice.current.name)

        // Un saut n'envoie rien ; la pause qui le suit, si.
        player.seek(to: 1_800)
        #expect(sent()?.positionMs == 0)
        player.togglePlayPause()
        #expect(sent()?.positionMs == 1_800_000)

        player.skipNext()
        #expect(sent()?.currentID == Self.ids[2])
        #expect(sent()?.positionMs == 0)
    }

    /// L'ordre du chargement, pas celui de l'aléatoire (PL25).
    @Test func shuffledQueueLeavesInItsOwnOrder() {
        let player = makePlayer(makeStore())

        player.playShuffled(album.songs, account: Self.ana)

        #expect(sent()?.trackIDs == Self.ids)
        #expect(sent()?.currentID == player.currentTrack?.remoteTrack?.song.id)
    }

    /// Une piste reprise à son signet part avec la position où elle commence.
    @Test func bookmarkedTrackIsSentWhereItResumes() {
        let store = makeStore()
        store.setBookmark(trackID: Self.ids[0], at: .seconds(600), as: Self.ana, epoch: 0)
        let player = makePlayer(store)

        player.play(album.songs, startIndex: 0, account: Self.ana)

        #expect(sent()?.positionMs == 600_000)
    }

    @Test(arguments: [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification])
    func leavingTheApplicationSendsTheQueue(_ name: Notification.Name) {
        let player = makePlayer(makeStore())
        player.play(album.songs, startIndex: 0, account: Self.ana)
        player.seek(to: 1_200)

        systemEvents.post(name: name, object: nil)

        #expect(sent()?.positionMs == 1_200_000)
    }

    /// Au bout, la file se garde au début de son dernier titre, comme l'écran,
    /// pas à sa dernière seconde.
    @Test func finishedQueueIsSentAtTheStartOfItsLastTrack() async {
        let source = InMemoryCatalogSource(albums: [album], holder: Self.ana)
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source),
            personalData: makeStore(),
            makeItem: { [loading] in loading.item(for: $0) },
            systemEvents: systemEvents,
        )
        player.serverAccountChanged(to: Self.ana)
        player.play(album.songs, startIndex: 2, account: Self.ana)
        await player.resolving?.value
        player.seek(to: 5_399)

        NotificationCenter.default.post(
            name: AVPlayerItem.didPlayToEndTimeNotification,
            object: player.currentItem,
        )

        #expect(player.reachedEnd)
        #expect(sent()?.currentID == Self.ids[2])
        #expect(sent()?.positionMs == 0)
    }

    /// La file d'un compte quitté se vide ici, et reste au serveur : rien ne
    /// l'y efface.
    @Test func leavingTheAccountKeepsItsQueueOnTheServer() {
        let player = makePlayer(makeStore())
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let before = sent()

        player.serverAccountChanged(to: nil)

        #expect(player.currentTrack == nil)
        #expect(sent() == before)
    }

    // MARK: - La reprise

    /// PL23 : la position passe par le saut, et un signet plus ancien ne
    /// l'emporte pas au-delà de 5 s.
    @Test func leftQueueResumesAtItsPosition() throws {
        let store = makeStore()
        store.setBookmark(trackID: Self.ids[1], at: .seconds(600), as: Self.ana, epoch: 0)
        let player = makePlayer(store)

        player.resume(try leftQueue(at: 65_000), account: Self.ana)

        #expect(player.queue.count == 3)
        #expect(player.currentTrack?.remoteTrack?.song.id == Self.ids[1])
        #expect(player.position == 65)
        #expect(player.resumeNotice == nil)
        #expect(sent()?.positionMs == 65_000)
    }

    /// PL23 : à 5 s ou moins, c'est un début de piste : le signet l'emporte.
    @Test func bookmarkWinsAtTheStartOfTheTrack() throws {
        let store = makeStore()
        store.setBookmark(trackID: Self.ids[1], at: .seconds(600), as: Self.ana, epoch: 0)
        let player = makePlayer(store)

        player.resume(try leftQueue(at: 5_000), account: Self.ana)

        #expect(player.position == 600)
        #expect(player.resumeNotice?.positionMs == 600_000)
    }

    /// Une file lue sous un compte quitté depuis ne lance rien, et laisse celle
    /// qui joue.
    @Test func leftQueueOfAnotherAccountIsIgnored() throws {
        let player = makePlayer(makeStore())
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let other = CatalogAccount(server: Self.ana.server, username: "bea")

        player.resume(try leftQueue(at: 0), account: other)

        #expect(player.currentTrack?.remoteTrack?.song.id == Self.ids[0])
    }
}
