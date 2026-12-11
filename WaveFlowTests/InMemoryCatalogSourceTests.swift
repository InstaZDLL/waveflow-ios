import Foundation
import Testing
@testable import WaveFlow

/// Le faux catalogue doit se comporter comme le serveur : mêmes tris, mêmes
/// bornes, mêmes refus. Plus permissif, il rendrait verts les tests d'un écran
/// qui n'existe pas.
struct InMemoryCatalogSourceTests {

    private typealias Fixture = RemoteCatalogFixture

    @Test func pagesAlbumsByOffsetAndLimit() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(5))

        let first = try await source.albums(offset: 0, limit: 2)
        let last = try await source.albums(offset: 4, limit: 2)
        let beyond = try await source.albums(offset: 9, limit: 2)

        #expect(first.map(\.id) == ["album-000", "album-001"])
        #expect(last.map(\.id) == ["album-004"])
        #expect(beyond.isEmpty)
    }

    /// Le `ORDER BY title COLLATE NOCASE, id` du serveur. `NOCASE` ne replie
    /// que l'ASCII : « Éz » (C3 89) passe avant « éa » (C3 A9), et tous deux
    /// après les titres ASCII.
    @Test func sortsAlbumsByTitleIgnoringCaseThenById() async throws {
        let source = InMemoryCatalogSource(albums: [
            Fixture.detail(Fixture.album("e", title: "éa")),
            Fixture.detail(Fixture.album("c", title: "beta")),
            Fixture.detail(Fixture.album("d", title: "Éz")),
            Fixture.detail(Fixture.album("b", title: "Alpha")),
            Fixture.detail(Fixture.album("a", title: "beta")),
        ])

        let albums = try await source.albums(offset: 0, limit: 10)

        #expect(albums.map(\.id) == ["b", "a", "c", "d", "e"])
    }

    @Test func sortsArtistsByNameIgnoringCase() async throws {
        let source = InMemoryCatalogSource(artists: [
            Fixture.detail(Fixture.artist("1", name: "Zola")),
            Fixture.detail(Fixture.artist("2", name: "air")),
        ])

        let artists = try await source.artists(offset: 0, limit: 10)

        // Sensible à la casse, « Zola » passerait avant « air ».
        #expect(artists.map(\.name) == ["air", "Zola"])
    }

    /// Le 422 du serveur : au-delà de 500, une limite nulle, un offset
    /// négatif.
    @Test(arguments: [(0, 501), (0, 0), (-1, 10)])
    func refusesAPageOutOfBounds(offset: Int, limit: Int) async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))

        await #expect(throws: ServerError.validation(message: "The request is invalid")) {
            try await source.albums(offset: offset, limit: limit)
        }
    }

    @Test func acceptsTheLargestPage() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))

        #expect(try await source.albums(offset: 0, limit: CatalogPage.maxSize).count == 1)
    }

    @Test func answersAnUnknownAlbumOrArtistWithNotFound() async {
        let source = InMemoryCatalogSource()

        await #expect(throws: ServerError.notFound) { try await source.album(id: "inconnu") }
        await #expect(throws: ServerError.notFound) { try await source.artist(id: "inconnu") }
    }

    @Test func returnsAnAlbumWithItsSongs() async throws {
        let detail = Fixture.detail(Fixture.album("a"), songs: 3)
        let source = InMemoryCatalogSource(albums: [detail])

        #expect(try await source.album(id: "a") == detail)
    }

    @Test func returnsAnArtistWithItsAlbumsAndAppearances() async throws {
        let detail = Fixture.detail(
            Fixture.artist("x"),
            albums: [Fixture.album("a")],
            appearsOn: [Fixture.album("b", releaseGroup: .single)],
        )
        let source = InMemoryCatalogSource(artists: [detail])

        #expect(try await source.artist(id: "x") == detail)
    }

    /// Sans casse ni accents, dans les trois sortes — et la page vaut pour
    /// chacune. Les albums restent dans l'ordre de la liste : « Echo II »
    /// avant « Écho », comme le `COLLATE NOCASE` du serveur, qui ne replie
    /// que l'ASCII.
    @Test func searchesTheThreeKindsWithOnePagePerKind() async throws {
        let source = InMemoryCatalogSource(
            albums: [
                Fixture.detail(Fixture.album("a1", title: "Écho"), songs: 2),
                Fixture.detail(Fixture.album("a2", title: "Echo II"), songs: 0),
                Fixture.detail(Fixture.album("a3", title: "Silence"), songs: 0),
            ],
            artists: [Fixture.detail(Fixture.artist("x", name: "Les Échos"))],
        )

        let results = try await source.search("echo", offset: 0, limit: 1)
        let next = try await source.search("ECHO", offset: 1, limit: 1)

        #expect(results.artists.map(\.id) == ["x"])
        #expect(results.albums.map(\.id) == ["a2"])
        #expect(results.songs.map(\.id) == ["a1-1"])
        #expect(next.artists.isEmpty)
        #expect(next.albums.map(\.id) == ["a1"])
        #expect(next.songs.map(\.id) == ["a1-2"])
    }

    /// La recherche du serveur rend des artistes nus, sans le nombre
    /// d'albums de la liste : un écran qui le montrerait là ne montrerait rien
    /// contre le vrai serveur.
    @Test func searchesArtistsWithoutTheirAlbumCount() async throws {
        let source = InMemoryCatalogSource(artists: [Fixture.detail(Fixture.artist("x", name: "Björk", albumCount: 3))])

        let listed = try await source.artists(offset: 0, limit: 50)
        let found = try await source.search("bjork", offset: 0, limit: 50)

        #expect(listed.map(\.albumCount) == [3])
        #expect(found.artists.map(\.id) == ["x"])
        #expect(found.artists.map(\.albumCount) == [nil])
    }

    /// Le serveur rendrait trois listes vides : l'appel ne part pas.
    @Test func answersABlankSearchWithNothingAndNoCall() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))

        let results = try await source.search("  ", offset: 0, limit: 10)

        #expect(results.isEmpty)
        #expect(source.calls.isEmpty)
    }

    @Test func recordsEveryCallEvenRefusedOnes() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))
        source.failure = ServerError.unavailable

        _ = try? await source.albums(offset: 0, limit: 50)
        _ = try? await source.artist(id: "x")

        #expect(source.calls == [.albums(offset: 0, limit: 50), .artist(id: "x")])
    }

    @Test func throwsTheFailureItIsGiven() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))
        source.failure = ServerError.unavailable

        await #expect(throws: ServerError.unavailable) { try await source.albums(offset: 0, limit: 50) }
    }

    /// La recherche du serveur trie chaque sorte par titre, sans pertinence :
    /// l'ordre de création ne compte pas.
    @Test func ordersSearchResultsByTitleLikeTheServer() async throws {
        let source = InMemoryCatalogSource(albums: [
            Fixture.detail(Fixture.album("z", title: "Zeta echo")),
            Fixture.detail(Fixture.album("a", title: "Alpha echo")),
        ])

        let results = try await source.search("echo", offset: 0, limit: 1)

        #expect(results.albums.map(\.title) == ["Alpha echo"])
    }

    /// Les morceaux aussi, toutes pochettes confondues : par titre, puis par
    /// identifiant.
    @Test func ordersSongsByTitleThenIdLikeTheServer() async throws {
        let source = InMemoryCatalogSource(albums: [
            RemoteAlbumDetail(album: Fixture.album("z"), songs: [
                Fixture.song("s3", title: "Zéro"),
                Fixture.song("s2", title: "aria"),
            ]),
            RemoteAlbumDetail(album: Fixture.album("a"), songs: [
                Fixture.song("s1", title: "Aria"),
            ]),
        ])

        let results = try await source.search("r", offset: 0, limit: 10)

        #expect(results.songs.map(\.id) == ["s1", "s2", "s3"])
    }

    /// Ce qu'il faut pour agir pendant un chargement : l'appel est arrivé, sa
    /// réponse attend, et un échec posé entre-temps est celui qu'il rend.
    @Test func holdsAnswersUntilReleased() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))
        source.hold()

        let page = Task { try await source.albums(offset: 0, limit: 50) }
        await source.callReceived()
        source.failure = ServerError.unavailable
        source.releaseHeld()

        await #expect(throws: ServerError.unavailable) { try await page.value }
    }

    @Test func answersNormallyOnceReleased() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(2))
        source.hold()

        let page = Task { try await source.albums(offset: 0, limit: 50) }
        await source.callReceived()
        source.releaseHeld()

        #expect(try await page.value.count == 2)
    }

    /// Un appel retenu dont la tâche est annulée repart seul, comme une
    /// requête annulée n'attend pas la réponse : sans quoi l'écran quitté
    /// pendant un chargement laisserait le test pendu.
    ///
    /// L'attente est bornée, puis l'appel relâché quoi qu'il arrive : un
    /// appel qui ne repartirait pas fait échouer le test au lieu de le figer —
    /// `.timeLimit` n'y suffit pas, il ne reprend pas une continuation.
    @Test func letsAHeldCallGoWhenItsTaskIsCancelled() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))
        source.hold()
        let finished = Flag()

        let page = Task {
            defer { finished.isSet = true }
            return try await source.albums(offset: 0, limit: 50)
        }
        await source.callReceived()
        page.cancel()
        for _ in 0..<200 where !finished.isSet {
            try? await Task.sleep(for: .milliseconds(10))
        }
        let wentAlone = finished.isSet
        source.releaseHeld()

        #expect(wentAlone)
        await #expect(throws: CancellationError.self) { try await page.value }
    }

    /// Annulé juste après avoir été relâché : l'appel n'est repris qu'une
    /// fois — une seconde reprise ferait tomber le processus.
    @Test func resumesAReleasedCallOnlyOnceWhenItIsThenCancelled() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))
        source.hold()

        let page = Task { try await source.albums(offset: 0, limit: 50) }
        await source.callReceived()
        source.releaseHeld()
        page.cancel()

        await #expect(throws: CancellationError.self) { try await page.value }
    }
}

/// Une marque posée par une tâche et lue par le test, sur le main actor.
private final class Flag {
    var isSet = false
}
