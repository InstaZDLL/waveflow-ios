import Foundation
import Testing
@testable import WaveFlow

/// Ce que le lecteur envoie de sa file, et quand (PL24 à PL26), sans lecteur.
@MainActor
struct PlayerQueueReportsTests {

    private let ana = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "ana")
    private let repository = InMemoryPersonalDataRepository()

    private static let first = "6f1c1d2e-0000-4000-8000-000000000001"
    private static let second = "6f1c1d2e-0000-4000-8000-000000000002"

    /// Hors ligne : ce qui part reste en file, où le test le lit.
    private func makeStore() -> PersonalDataStore {
        let source = InMemoryPersonalDataSource(holder: ana)
        source.failure = URLError(.notConnectedToInternet)
        let store = PersonalDataStore(source: source, repository: repository) { _ in
            try await Task.sleep(for: .seconds(1_000_000))
        }
        store.update(account: ana)
        return store
    }

    private func remote(_ id: String) -> QueueTrack {
        .remote(RemoteTrack(song: RemoteCatalogFixture.song(id), account: ana))
    }

    private var tracks: [QueueTrack] { [remote(Self.first), remote(Self.second)] }

    private func sent() -> PlayQueueWrite? {
        repository.stored(ana.storageKey)?.writes.items.last?.write.playQueue
    }

    private func saves() -> Int { repository.saveCount }

    @Test func startingATrackSendsTheWholeQueue() {
        let reports = PlayerQueueReports(store: makeStore(), client: "iPhone")

        reports.trackStarted(tracks[1], in: tracks, at: 65.4)

        #expect(sent() == PlayQueueWrite(
            trackIDs: [Self.first, Self.second],
            currentID: Self.second,
            positionMs: 65_400,
            client: "iPhone",
        ))
    }

    /// Restée en pause, la file d'ici ne reprend pas la place de celle qu'un
    /// autre appareil a laissée depuis ; un nouveau lancement, si.
    @Test func nothingLeavesAgainUntilSomethingMoves() {
        let reports = PlayerQueueReports(store: makeStore(), client: nil)
        reports.trackStarted(tracks[0], in: tracks, at: 0)
        reports.playbackLeft(tracks[0], in: tracks, at: 12)
        let after = saves()

        reports.playbackLeft(tracks[0], in: tracks, at: 12)
        // Le dernier tic du lecteur, arrivé après la pause, n'est pas un
        // mouvement.
        reports.playbackLeft(tracks[0], in: tracks, at: 12.25)
        #expect(saves() == after)

        reports.playbackLeft(tracks[0], in: tracks, at: 13)
        #expect(saves() == after + 1)
        #expect(sent()?.positionMs == 13_000)

        reports.trackStarted(tracks[0], in: tracks, at: 13)
        #expect(saves() == after + 2)
    }

    /// Une file refusée n'est pas partie : la même se représente.
    @Test func refusedQueueIsOfferedAgain() {
        let reports = PlayerQueueReports(store: makeStore(), client: nil)
        repository.keepsWrites = false
        reports.trackStarted(tracks[0], in: tracks, at: 0)
        #expect(sent() == nil)

        repository.keepsWrites = true
        reports.playbackLeft(tracks[0], in: tracks, at: 0)

        #expect(sent() != nil)
    }

    /// Un morceau de l'appareil n'a pas d'identifiant au serveur : rien ne
    /// part, ni à son début, ni quand on le laisse.
    @Test func deviceQueueNeverLeaves() {
        let song = Song(
            id: "Musique/a.m4a", url: URL(fileURLWithPath: "/nulle-part/a.m4a"), title: "A", artist: nil,
            artistId: "artist:", album: nil, albumId: "album:|", collectionArtist: nil, duration: 100,
            artworkURL: nil, addedAt: nil,
        )
        let reports = PlayerQueueReports(store: makeStore(), client: nil)
        reports.trackStarted(tracks[0], in: tracks, at: 0)
        let before = sent()

        reports.trackStarted(.local(song), in: [.local(song)], at: 0)
        reports.playbackLeft(.local(song), in: [.local(song)], at: 5)

        #expect(sent() == before)
    }

    /// PL26, D8 bis : l'époque est celle du début de la piste.
    @Test func queueFromBeforeAnErasureIsNotRecreated() {
        let store = makeStore()
        let reports = PlayerQueueReports(store: store, client: nil)
        reports.trackStarted(tracks[0], in: tracks, at: 0)
        store.update(account: nil)
        #expect(store.eraseData(of: ana, openings: store.openings(of: ana)) == .erased)

        reports.playbackLeft(tracks[0], in: tracks, at: 30)

        #expect(sent() == nil)
    }
}
