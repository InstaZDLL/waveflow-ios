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

    /// Un partage rejoué sous la même opération rend le même lien ; une autre
    /// en fait un autre, même pour les mêmes titres.
    @Test func replaysAShareUnderItsOperation() async throws {
        let (source, account) = sharing()
        let share = ShareRequest(trackIDs: ["a-1", "a-1"], description: nil)

        let link = try await source.share(share, for: account)
        let again = try await source.share(share, for: account)
        let other = try await source.share(ShareRequest(trackIDs: share.trackIDs, description: nil), for: account)

        #expect(again == link)
        #expect(other != link)
        #expect(source.shares.count == 2)
    }

    /// De 1 à 400 titres, tous lisibles, et une adresse à donner.
    @Test func refusesAShareLikeTheServer() async throws {
        let (source, account) = sharing()
        func share(_ trackIDs: [String]) async throws -> URL {
            try await source.share(ShareRequest(trackIDs: trackIDs, description: nil), for: account)
        }

        _ = try await share(Array(repeating: "a-1", count: 400))
        for count in [0, 401] {
            await #expect(throws: ServerError.validation(message: nil)) {
                try await share(Array(repeating: "a-1", count: count))
            }
        }
        await #expect(throws: ServerError.notFound) { try await share(["a-1", "inconnu"]) }
        source.hasShareAddress = false
        await #expect(throws: ShareError.noPublicAddress) { try await share(["a-1"]) }
    }

    /// Un album « a » d'un titre, « a-1 ».
    private func sharing() -> (InMemoryCatalogSource, CatalogAccount) {
        let account = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
        let album = RemoteAlbumDetail(album: Fixture.album("a"), songs: [Fixture.song("a-1")])
        return (InMemoryCatalogSource(albums: [album], holder: account), account)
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

    /// 500 en clair, la borne du serveur : lue dans `CatalogPage.maxSize`,
    /// une constante qui baisserait par erreur emporterait le test avec elle.
    @Test func acceptsTheLargestPage() async throws {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))

        #expect(try await source.albums(offset: 0, limit: 500).count == 1)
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
    /// C'est la fin de l'appel qui fait la réussite. Le chien de garde ne
    /// sert qu'à ne pas figer le test si l'appel ne repartait pas :
    /// `.timeLimit` n'y suffit pas, il ne reprend pas une continuation. Il
    /// note alors l'échec et relâche l'appel.
    @Test func letsAHeldCallGoWhenItsTaskIsCancelled() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(1))
        source.hold()

        let page = Task { try await source.albums(offset: 0, limit: 50) }
        await source.callReceived()
        page.cancel()
        let watchdog = Task {
            try await Task.sleep(for: .seconds(30))
            Issue.record("L'appel annulé est resté retenu.")
            source.releaseHeld()
        }

        await #expect(throws: CancellationError.self) { try await page.value }
        watchdog.cancel()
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

    // MARK: - Ticket de flux

    private static let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")
    private static let other = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "bea")

    private func ticketSource(now: @escaping () -> Date = Date.init) -> InMemoryCatalogSource {
        InMemoryCatalogSource(
            albums: [Fixture.detail(Fixture.album("a"), songs: 2)],
            holder: Self.account,
            now: now,
        )
    }

    /// Un ticket par appel, sur l'origine du compte, valable une heure selon
    /// l'horloge du faux.
    @Test func issuesAStreamTicketOnTheAccountOriginForAnHour() async throws {
        let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
        let source = ticketSource(now: clock.read)

        let first = try await source.streamTicket(trackID: "a-1", for: Self.account)
        let second = try await source.streamTicket(trackID: "a-1", for: Self.account)

        #expect(first.url.host() == "music.example.com")
        #expect(first.url.path().hasPrefix("/api/v2/stream/"))
        #expect(first.url != second.url)
        #expect(first.expiresAt == Date(timeIntervalSince1970: 1_000 + 3600))
        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-1")])
    }

    @Test func refusesATicketForAnUnknownTrack() async {
        let source = ticketSource()

        await #expect(throws: ServerError.notFound) {
            try await source.streamTicket(trackID: "absent", for: Self.account)
        }
    }

    /// Comme le client réel : sous un autre compte que la connexion, rien ne
    /// part — aucun appel noté — et l'issue est une annulation, pas un refus.
    @Test func sendsNothingForAnAccountThatIsNotConnected() async {
        let source = ticketSource()

        await #expect(throws: CancellationError.self) {
            try await source.streamTicket(trackID: "a-1", for: Self.other)
        }
        source.holder = nil
        await #expect(throws: CancellationError.self) {
            try await source.streamTicket(trackID: "a-1", for: Self.account)
        }
        #expect(source.calls.isEmpty)
    }

    /// Le compte change pendant que l'appel attend : la réponse n'est plus à
    /// personne.
    @Test func cancelsATicketWhoseAccountChangesDuringTheCall() async {
        let source = ticketSource()
        source.hold()

        let ticket = Task { try await source.streamTicket(trackID: "a-1", for: Self.account) }
        await source.callReceived()
        source.holder = Self.other
        source.releaseHeld()

        await #expect(throws: CancellationError.self) { try await ticket.value }
    }

    /// Même un refus : celui d'un serveur quitté ne dit rien du compte
    /// courant.
    @Test func cancelsARefusalThatArrivesUnderAnotherAccount() async {
        let source = ticketSource()
        source.hold()

        let ticket = Task { try await source.streamTicket(trackID: "a-1", for: Self.account) }
        await source.callReceived()
        source.failure = ServerError.unauthorized
        source.holder = nil
        source.releaseHeld()

        await #expect(throws: CancellationError.self) { try await ticket.value }
    }

    // MARK: - Paroles

    /// Les paroles d'un morceau ; `nil` pour un morceau qui n'en a pas ou
    /// que le catalogue ne connaît pas — le 404 que le client réel lit comme
    /// une absence (P4).
    @Test func servesTheLyricsOfATrack() async throws {
        let source = InMemoryCatalogSource(holder: Self.account)
        source.lyrics["s1"] = .plain(["Un"])

        #expect(try await source.lyrics(trackID: "s1", for: Self.account) == .plain(["Un"]))
        #expect(try await source.lyrics(trackID: "inconnu", for: Self.account) == nil)
        #expect(source.calls == [.lyrics(trackID: "s1"), .lyrics(trackID: "inconnu")])
    }

    /// Les gardes du ticket : rien ne part sous un autre compte, et rien ne
    /// revient à un compte qui a changé pendant l'appel.
    @Test func guardsLyricsLikeATicket() async {
        let source = InMemoryCatalogSource(holder: Self.account)
        source.lyrics["s1"] = .plain(["Un"])

        await #expect(throws: CancellationError.self) {
            try await source.lyrics(trackID: "s1", for: Self.other)
        }
        #expect(source.calls.isEmpty)

        source.hold()
        let lyrics = Task { try await source.lyrics(trackID: "s1", for: Self.account) }
        await source.callReceived()
        source.holder = Self.other
        source.releaseHeld()
        await #expect(throws: CancellationError.self) { try await lyrics.value }
    }

    // MARK: - Fiches

    /// La fiche d'une piste, d'un album ou d'un artiste, seule (D27).
    @Test func readsTheCardOfEachKind() async throws {
        let album = Fixture.album("a", title: "Marée")
        let artist = Fixture.artist("r", name: "Zéphyr", albumCount: 1)
        let detail = Fixture.detail(album, songs: 2)
        let source = InMemoryCatalogSource(albums: [detail], artists: [Fixture.detail(artist)], holder: Self.account)

        #expect(try await source.card(of: ServerEntity(.track, id: "a-2"), for: Self.account) == .track(detail.songs[1]))
        #expect(try await source.card(of: ServerEntity(.album, id: "a"), for: Self.account) == .album(album))
        #expect(try await source.card(of: ServerEntity(.artist, id: "r"), for: Self.account) == .artist(artist))
        await #expect(throws: ServerError.notFound) {
            try await source.card(of: ServerEntity(.album, id: "inconnu"), for: Self.account)
        }
        #expect(source.calls.count == 4)
    }

    /// Sous un autre compte, rien ne part — comme le ticket de flux.
    @Test func sendsNoCardRequestForAnAccountThatIsNotConnected() async {
        let source = ticketSource()

        await #expect(throws: CancellationError.self) {
            try await source.card(of: ServerEntity(.track, id: "a-1"), for: Self.other)
        }
        #expect(source.calls.isEmpty)
    }

    @Test func cancelsACardWhoseAccountChangesDuringTheCall() async {
        let source = ticketSource()
        source.hold()

        let card = Task { try await source.card(of: ServerEntity(.track, id: "a-1"), for: Self.account) }
        await source.callReceived()
        source.holder = Self.other
        source.releaseHeld()

        await #expect(throws: CancellationError.self) { try await card.value }
    }
}
