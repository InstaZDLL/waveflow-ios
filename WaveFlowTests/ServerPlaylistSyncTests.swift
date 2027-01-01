import Foundation
import Testing
@testable import WaveFlow

/// Les playlists du serveur dans la relève (PL3 à PL7 d'Android) : gardées
/// avec leurs titres, relues quand le journal les dit changées, et reprises
/// d'un instantané par un compte synchronisé avant elles.
@MainActor
struct ServerPlaylistSyncTests {

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private let summer = "6f1c1d2e-0000-4000-8000-0000000000a1"
    private let winter = "6f1c1d2e-0000-4000-8000-0000000000a2"
    private let track = ServerEntity(.track, id: "6f1c1d2e-0000-4000-8000-000000000001")

    /// L'heure du serveur, avancée à la main : l'ordre des playlists en
    /// dépend.
    private final class Clock {
        var seconds: TimeInterval = 1_000
    }

    private let clock = Clock()

    private func source() -> InMemoryPersonalDataSource {
        InMemoryPersonalDataSource(holder: first, now: { [clock] in Date(timeIntervalSince1970: clock.seconds) })
    }

    private func store(
        _ source: InMemoryPersonalDataSource,
        _ repository: InMemoryPersonalDataRepository? = nil,
    ) -> PersonalDataStore {
        PersonalDataStore(source: source, repository: repository ?? InMemoryPersonalDataRepository(), retryPause: { _ in
            try await Task.sleep(for: .seconds(1_000_000))
        })
    }

    private func settle(_ store: PersonalDataStore) async {
        while store.refreshTask != nil || store.flushTask != nil {
            await store.refreshTask?.value
            await store.flushTask?.value
        }
    }

    private func songs(_ ids: String...) -> [RemoteSong] {
        ids.map { RemoteCatalogFixture.song($0) }
    }

    private func playlistReads(_ source: InMemoryPersonalDataSource) -> [String] {
        source.calls.compactMap { if case .playlist(let id) = $0 { id } else { nil } }
    }

    // MARK: - L'instantané

    /// PL3, PL4 : les playlists de l'instantané, la plus récente d'abord, avec
    /// leurs titres dans l'ordre, doublons compris.
    @Test func snapshotBringsPlaylistsWithTheirSongs() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", comment: "Plage", isPublic: true, songs: songs("a", "b", "a"), by: first)
        clock.seconds += 10
        source.setPlaylist(id: winter, name: "Hiver", songs: [], by: first)
        source.setPlaylist(id: "6f1c1d2e-0000-4000-8000-0000000000a3", name: "D'un autre", songs: songs("a"), by: second)
        let store = store(source)
        store.update(account: first)
        #expect(store.state.view != nil)
        #expect(store.state.view?.playlists == nil)

        await settle(store)

        let playlists = try #require(store.state.view?.playlists)
        try #require(playlists.map(\.name) == ["Hiver", "Été"])
        #expect(playlists[1] == ServerPlaylist(
            id: summer,
            name: "Été",
            comment: "Plage",
            isPublic: true,
            updatedAt: Date(timeIntervalSince1970: 1_000),
            songCount: 3,
            duration: 540,
            coverVersion: nil,
            artworkHash: nil,
        ))
        #expect(try store.songs(ofPlaylist: summer, under: first)?.map(\.id) == ["a", "b", "a"])
        #expect(try store.songs(ofPlaylist: winter, under: first) == [])
        // L'instantané suffit : rien n'est redemandé.
        #expect(playlistReads(source) == [])
    }

    /// PL4 : un instantané remplace toutes les playlists, titres compris.
    @Test func snapshotReplacesEveryPlaylist() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        source.deletePlaylist(id: summer, by: first)
        source.setPlaylist(id: winter, name: "Hiver", songs: songs("b"), by: first)
        source.journalFloor = 100
        store.refresh()
        await settle(store)

        #expect(store.state.view?.playlists?.map(\.name) == ["Hiver"])
        #expect(try store.songs(ofPlaylist: summer, under: first) == nil)
        #expect(try store.songs(ofPlaylist: winter, under: first)?.map(\.id) == ["b"])
    }

    // MARK: - Le rattrapage

    /// PL6 : un compte synchronisé avant les playlists a un curseur qui a
    /// passé leurs changements. Il reprend un instantané, une fois, et garde
    /// ses favoris et sa file en attendant.
    @Test func accountSyncedBeforePlaylistsTakesOneSnapshot() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        source.setFavorite(track, true, by: first)
        var old = PersonalAccountData(cursor: 2)
        old.projection.apply(.favoriteSet(track, at: Date(timeIntervalSince1970: 1)))
        old.writes.enqueue(.setRating(track, stars: 3))
        try #require(old.projection.playlists == nil)
        let repository = InMemoryPersonalDataRepository(records: [first.storageKey: old])
        let store = store(source, repository)

        source.fail(.snapshot, with: URLError(.notConnectedToInternet))
        source.fail(.deliver, with: URLError(.notConnectedToInternet))
        store.update(account: first)
        await settle(store)
        #expect(store.state.view?.isFavorite(track) == true)
        #expect(store.state.view?.playlists == nil)
        #expect(repository.stored(first.storageKey)?.writes.items.count == 1)

        store.refresh()
        await settle(store)
        #expect(store.state.view?.playlists?.map(\.name) == ["Été"])
        #expect(repository.stored(first.storageKey)?.writes.items.count == 1)

        store.refresh()
        await settle(store)
        #expect(source.calls.filter { $0 == .snapshot }.count == 2)
    }

    /// PL6 : un compte sans aucune playlist n'en reprend pas un à chaque
    /// relève — « aucune » n'est pas « pas encore lues ».
    @Test func accountWithoutPlaylistsDoesNotSnapshotAgain() async {
        let source = source()
        let store = store(source)
        store.update(account: first)
        await settle(store)
        #expect(store.state.view?.playlists == [])

        store.refresh()
        await settle(store)

        #expect(source.calls.filter { $0 == .snapshot }.count == 1)
    }

    /// Une projection de K1 tenait les playlists sans la pochette de leur
    /// premier titre : elles se reprennent par un instantané, et les favoris
    /// restent.
    @Test func projectionFromBeforeCoversKeepsTheRest() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: [RemoteCatalogFixture.song("a", artworkHash: "cover")], by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        #expect(store.state.view?.playlists?.map(\.artworkHash) == ["cover"])

        var projection = PersonalProjection()
        projection.apply(.favoriteSet(track, at: Date(timeIntervalSince1970: 1)))
        let encoded = try JSONEncoder().encode(projection)
        var fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        fields["playlists"] = [["id": summer, "name": "Été", "isPublic": false, "updatedAt": 0, "songCount": 1, "duration": 180]]
        let old = try JSONDecoder().decode(PersonalProjection.self, from: JSONSerialization.data(withJSONObject: fields))

        #expect(old.playlists == nil)
        #expect(old.favorites.map(\.entity) == [track])
    }

    // MARK: - Relire les titres

    /// Des titres rangés qui ne se lisent plus ne reviendraient pas par le
    /// journal, la playlist n'ayant pas changé : « Réessayer » reprend un
    /// instantané, une fois.
    @Test func rereadingTakesASnapshotAndRepairsTheSongs() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)
        repository.playlistSongsFailure = CocoaError(.coderReadCorrupt)
        #expect(throws: CocoaError.self) { try store.songs(ofPlaylist: summer, under: first) }

        store.refresh()
        await settle(store)
        #expect(throws: CocoaError.self) { try store.songs(ofPlaylist: summer, under: first) }

        let revision = store.playlistSongsRevision
        source.fail(.snapshot, with: URLError(.notConnectedToInternet))
        store.rereadPlaylists()
        await settle(store)
        #expect(store.state.view?.playlists?.map(\.name) == ["Été"])

        // Ce qu'une relève n'a pas pu reprendre reste dû à la suivante.
        store.refresh()
        await settle(store)
        #expect(try store.songs(ofPlaylist: summer, under: first)?.map(\.id) == ["a"])
        #expect(store.playlistSongsRevision > revision)
        let snapshots = source.calls.filter { $0 == .snapshot }.count

        store.refresh()
        await settle(store)
        #expect(source.calls.filter { $0 == .snapshot }.count == snapshots)
    }

    /// La demande tombée pendant une relève ne se perd pas avec le curseur
    /// que celle-ci récrit.
    @Test func rereadingDuringARefreshStillTakesASnapshot() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        source.setFavorite(track, true, by: first)
        let snapshots = source.calls.filter { $0 == .snapshot }.count

        // La relève a lu son curseur, et attend la page qui le fera avancer.
        let calls = source.calls.count
        source.hold()
        store.refresh()
        #expect(store.isRefreshing)
        await source.callsReceived(calls + 1)
        store.rereadPlaylists()
        source.releaseHeld()
        await settle(store)

        #expect(source.calls.filter { $0 == .snapshot }.count == snapshots + 1)
        #expect(!store.isRefreshing)
    }

    /// La page relit ses titres quand ils ont changé, et seulement alors : un
    /// cœur touché ne les fait pas décoder de nouveau.
    @Test func revisionFollowsTheSongsOnly() async {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        let before = store.playlistSongsRevision

        store.setFavorite(track, true, as: first)
        await settle(store)
        store.refresh()
        await settle(store)
        #expect(store.playlistSongsRevision == before)

        source.setPlaylist(id: summer, name: "Été", songs: songs("a", "b"), by: first)
        store.refresh()
        await settle(store)
        #expect(store.playlistSongsRevision > before)
    }

    // MARK: - Le journal

    /// PL5 : une playlist changée est relue, une fois par page, et prend les
    /// titres que le serveur montre — pas la liste gardée du journal, qui
    /// compte aussi ceux qu'il cache.
    @Test func changedPlaylistIsReadAgainOncePerPage() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        clock.seconds += 10
        source.setPlaylist(id: winter, name: "Hiver", songs: [], by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        clock.seconds += 10
        source.hiddenTrackIDs = ["cachée"]
        source.setPlaylist(id: summer, name: "Été", songs: songs("cachée", "b"), by: first)
        source.setPlaylist(id: summer, name: "Été 2027", songs: songs("cachée", "b", "c"), by: first)
        store.refresh()
        await settle(store)

        #expect(playlistReads(source) == [summer])
        let playlists = try #require(store.state.view?.playlists)
        try #require(playlists.map(\.name) == ["Été 2027", "Hiver"])
        #expect(playlists[0].songCount == 2)
        #expect(try store.songs(ofPlaylist: summer, under: first)?.map(\.id) == ["b", "c"])
        #expect(source.calls.filter { $0 == .snapshot }.count == 1)
    }

    /// PL5 : une suppression retire la playlist et ses titres, sans la
    /// redemander — même changée dans la même page.
    @Test func deletedPlaylistLeavesWithoutBeingRead() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        source.setPlaylist(id: summer, name: "Été", songs: songs("a", "b"), by: first)
        source.deletePlaylist(id: summer, by: first)
        store.refresh()
        await settle(store)

        #expect(playlistReads(source) == [])
        #expect(store.state.view?.playlists == [])
        #expect(try store.songs(ofPlaylist: summer, under: first) == nil)
    }

    /// PL5 : absente à la relecture — supprimée depuis l'événement —, elle
    /// sort, et la page s'écrit.
    @Test func playlistGoneWhenReadAgainLeaves() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        source.setPlaylist(id: summer, name: "Été", songs: songs("a", "b"), by: first)
        source.fail(.playlist, with: ServerError.notFound)
        store.refresh()
        await settle(store)

        #expect(store.state.view?.playlists == [])
        #expect(try store.songs(ofPlaylist: summer, under: first) == nil)
        #expect(repository.stored(first.storageKey)?.cursor == 2)
    }

    /// PL5 : toute autre erreur laisse la page entière de côté, favori
    /// compris, et la relève suivante la reprend.
    @Test func failedReadWritesNothingOfThePage() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        source.setFavorite(track, true, by: first)
        source.setPlaylist(id: summer, name: "Été 2027", songs: songs("b"), by: first)
        source.fail(.playlist, with: ServerError.unavailable)
        store.refresh()
        await settle(store)
        #expect(repository.stored(first.storageKey)?.cursor == 1)
        #expect(store.state.view?.isFavorite(track) == false)
        #expect(store.state.view?.playlists?.map(\.name) == ["Été"])
        #expect(try store.songs(ofPlaylist: summer, under: first)?.map(\.id) == ["a"])
        #expect(source.acknowledgements[first] == [1])

        store.refresh()
        await settle(store)
        #expect(repository.stored(first.storageKey)?.cursor == 3)
        #expect(store.state.view?.isFavorite(track) == true)
        #expect(store.state.view?.playlists?.map(\.name) == ["Été 2027"])
    }

    /// D6, D8 bis : effacé pendant la relecture de la playlist — la page du
    /// journal déjà reçue —, le compte ne regagne ni elle ni ses titres.
    @Test func accountErasedDuringTheReadKeepsNothing() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)
        source.setPlaylist(id: summer, name: "Été 2027", songs: songs("b"), by: first)
        let received = source.calls.count
        source.hold()
        store.refresh()
        await source.callsReceived(received + 1)
        source.releaseHeld()
        source.hold()
        await source.callsReceived(received + 2)
        try #require(source.calls.last == .playlist(id: summer))

        let openings = store.openings(of: first)
        store.update(account: nil)
        #expect(store.eraseData(of: first, openings: openings) == .erased)
        source.releaseHeld()
        await settle(store)

        #expect(repository.stored(first.storageKey) == nil)
        #expect(try repository.playlistSongs(summer, for: first.storageKey) == nil)
    }

    // MARK: - Les titres gardés

    /// D1 : les titres d'une playlist ne se lisent que sous son compte.
    @Test func songsAreReadOnlyUnderTheirAccount() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        #expect(try store.songs(ofPlaylist: summer, under: second) == nil)
        store.update(account: second)
        #expect(try store.songs(ofPlaylist: summer, under: first) == nil)
        #expect(try store.songs(ofPlaylist: summer, under: second) == nil)
    }

    /// Une écriture ne touche pas aux titres rangés.
    @Test func aWriteKeepsThePlaylistSongs() async throws {
        let source = source()
        source.setPlaylist(id: summer, name: "Été", songs: songs("a"), by: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        #expect(store.setFavorite(track, true, as: first))
        await settle(store)

        #expect(try store.songs(ofPlaylist: summer, under: first)?.map(\.id) == ["a"])
    }
}
