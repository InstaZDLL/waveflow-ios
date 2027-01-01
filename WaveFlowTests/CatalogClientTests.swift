import Foundation
import Testing
@testable import WaveFlow

/// Le client du catalogue, contre un serveur simulé : ce qu'il demande, ce
/// qu'il lit, et ce qu'il fait d'un refus.
///
/// - Note: exclue du harnais Linux — elle passe par l'interception
///   d'`URLProtocol` et par `ServerConnection` (CryptoKit).
///
/// La limite de temps fait d'une requête attendue qui ne vient pas un échec
/// nommé, au lieu d'un hôte de test pendu : elle annule le test, et
/// `StubServer.requestReceived` l'écoute.
@Suite(.timeLimit(.minutes(1)))
struct CatalogClientTests {

    private let address = ServerAddress("https://music.example.com")!
    private let other = ServerAddress("https://autre.example.com")!

    // MARK: - Requêtes

    /// La page demandée, le jeton, et aucun `library_id` : le serveur rend
    /// tout ce que le compte peut voir.
    @Test func listsAlbumsWithItsTokenAndPageAcrossEveryLibrary() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[\(CatalogJSON.album)]".utf8))
        let client = make(stub)

        let albums = try await client.albums(offset: 50, limit: 50)

        #expect(albums.map(\.title) == ["Homogenic"])
        let request = try #require(stub.served.first)
        #expect(request.url?.path() == "/api/v2/albums")
        #expect(query(of: request) == ["offset": "50", "limit": "50"])
        #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
    }

    @Test func listsArtistsWithTheirAlbumCount() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[\(CatalogJSON.artistSummary)]".utf8))

        let artists = try await make(stub).artists(offset: 0, limit: 50)

        #expect(artists.map(\.albumCount) == [9])
        #expect(stub.served.first?.url?.path() == "/api/v2/artists")
        #expect(query(of: try #require(stub.served.first)) == ["offset": "0", "limit": "50"])
    }

    @Test func readsAnAlbumWithItsSongs() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(CatalogJSON.albumDetail.utf8))

        let detail = try await make(stub).album(id: CatalogJSON.albumID)

        #expect(detail.songs.map(\.title) == ["Jóga"])
        #expect(stub.served.first?.url?.path() == "/api/v2/albums/\(CatalogJSON.albumID)")
    }

    @Test func readsAnArtistWithItsAlbumsAndAppearances() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(CatalogJSON.artistDetail.utf8))

        let detail = try await make(stub).artist(id: CatalogJSON.artistID)

        #expect(detail.albums.map(\.title) == ["Homogenic"])
        #expect(detail.appearsOn.map(\.title) == ["Split"])
        #expect(stub.served.first?.url?.path() == "/api/v2/artists/\(CatalogJSON.artistID)")
    }

    /// Le `+` doit arriver comme un `+` : laissé tel quel, le serveur y lirait
    /// une espace.
    @Test func searchesWithTheQueryAsTyped() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(CatalogJSON.search.utf8))

        let results = try await make(stub).search("C++ & co", offset: 0, limit: 50)

        #expect(results.songs.map(\.title) == ["Jóga"])
        let request = try #require(stub.served.first)
        #expect(request.url?.path() == "/api/v2/search")
        #expect(query(of: request) == ["q": "C++ & co", "offset": "0", "limit": "50"])
    }

    /// Effacer le champ de recherche ne coûte rien : le serveur rendrait trois
    /// listes vides.
    @Test func doesNotSendABlankSearch() async throws {
        let stub = StubServer()

        let results = try await make(stub).search("   ", offset: 0, limit: 50)

        #expect(results.isEmpty)
        #expect(stub.served.isEmpty)
    }

    /// Une tâche annulée lève `CancellationError` même sans rien à demander :
    /// l'écran parti ne reçoit pas les trois listes vides.
    @Test func cancelsABlankSearchInACancelledTask() async throws {
        let stub = StubServer()
        let client = make(stub)

        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.search("   ", offset: 0, limit: 50)
        }

        await #expect(throws: CancellationError.self) { try await search.value }
        #expect(stub.served.isEmpty)
    }

    /// De même devant un identifiant qui ne désigne rien : l'annulation passe
    /// avant l'« introuvable », que personne n'attend plus.
    @Test func cancelsAnUnknownIdentifierInACancelledTask() async throws {
        let stub = StubServer()
        let client = make(stub)

        let detail = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await client.artist(id: "pas-un-uuid")
        }

        await #expect(throws: CancellationError.self) { try await detail.value }
        #expect(stub.served.isEmpty)
    }

    // MARK: - Pagination

    /// Le client et la règle ensemble : on demande tant qu'une page est
    /// pleine, et on s'arrête sur la courte.
    @Test func pagesThroughTheCatalogUntilAShortPage() async throws {
        let stub = StubServer()
        stub.respond { request in
            let offset = Int(Self.queryItems(request.url)["offset"] ?? "") ?? -1
            let count = offset == 0 ? 2 : 1
            let albums = (0..<count).map { index in
                CatalogJSON.album.replacingOccurrences(
                    of: CatalogJSON.albumID,
                    with: String(format: "00000000-0000-4000-8000-%012d", offset + index),
                )
            }
            return (200, Data("[\(albums.joined(separator: ","))]".utf8))
        }
        let client = make(stub)
        var paging = CatalogPaging<RemoteAlbum>(pageSize: 2)

        // Exactement deux pages, pas une boucle : un offset qui resterait
        // bloqué ferait tourner celle-ci sans fin au lieu d'échouer.
        for _ in 0..<2 {
            let next = paging.nextPage()
            let request = try #require(next)
            paging.receive(try await client.albums(offset: request.offset, limit: request.limit), for: request)
        }

        let after = paging.nextPage()
        #expect(after == nil)
        #expect(paging.items.count == 3)
        #expect(paging.endReached)
        #expect(stub.served.compactMap { Self.queryItems($0.url)["offset"] } == ["0", "2"])
        #expect(stub.served.compactMap { Self.queryItems($0.url)["limit"] } == ["2", "2"])
    }

    // MARK: - Erreurs

    /// Absent ou inaccessible : le serveur ne distingue pas les deux.
    @Test func reportsAMissingAlbumAsNotFound() async {
        let stub = StubServer()
        stub.respond(status: 404, body: Data(#"{"code":"not_found","message":"Not found"}"#.utf8))

        await #expect(throws: ServerError.notFound) {
            try await make(stub).album(id: CatalogJSON.albumID)
        }
    }

    /// Le serveur n'émet que des UUID : autre chose ne désigne rien qu'il
    /// connaisse, et un `/` désignerait une autre route.
    @Test func refusesAnIdentifierThatIsNotTheServers() async {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(CatalogJSON.albumDetail.utf8))

        await #expect(throws: ServerError.notFound) {
            try await make(stub).album(id: "../tracks/\(CatalogJSON.songID)")
        }
        #expect(stub.served.isEmpty)
    }

    // MARK: - Refus de la session

    /// Un jeton révoqué avant son échéance : un renouvellement, une relance,
    /// et la réponse.
    @Test func renewsTheSessionOnceAndRetriesAfterARefusal() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case ("/api/v2/albums", "Bearer wfa_abc"): (200, Data("[\(CatalogJSON.album)]".utf8))
            default: (401, Data())
            }
        }
        let storage = InMemorySessionStorage(stored())
        let connection = makeConnection(stub, storage: storage)
        let client = CatalogClient(connection: connection, session: stub.session)

        let albums = try await client.albums(offset: 0, limit: 50)

        #expect(albums.count == 1)
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/auth/refresh", "/api/v2/albums"])
        #expect(stub.served.last?.headers["Authorization"] == "Bearer wfa_abc")
        // La paire renouvelée est gardée, pas seulement utilisée.
        #expect(try storage.load().connection?.session.accessToken == "wfa_abc")
    }

    /// Un second refus remonte : la session est bel et bien fermée, et la
    /// relancer encore bouclerait.
    @Test func givesUpAfterASecondRefusal() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/auth/refresh" ? (200, Self.tokens) : (401, Data())
        }

        await #expect(throws: ServerError.unauthorized) {
            try await make(stub).albums(offset: 0, limit: 50)
        }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/auth/refresh", "/api/v2/albums"])
    }

    /// Si c'est le renouvellement qui est refusé, le chemin de
    /// `ServerConnection` s'applique : la connexion est oubliée.
    @Test func dropsTheConnectionWhenTheRenewalIsRefused() async throws {
        let stub = StubServer()
        stub.respond(status: 401)
        let storage = InMemorySessionStorage(stored())
        let connection = makeConnection(stub, storage: storage)
        let client = CatalogClient(connection: connection, session: stub.session)

        await #expect(throws: ServerError.unauthorized) {
            try await client.albums(offset: 0, limit: 50)
        }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/auth/refresh"])
        #expect(connection.isConnected == false)
        #expect(try storage.load() == .empty)
    }

    /// La requête a couru sans verrou : connecté entre-temps à un autre
    /// serveur, le refus de l'ancien ne se rejoue pas chez le nouveau, où
    /// l'identifiant demandé ne veut rien dire. Une annulation, pas un refus :
    /// la nouvelle connexion, elle, n'a rien de refusé.
    @Test func doesNotRetryOnAnotherServerConnectedMeanwhile() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token" ? (200, Self.tokens) : (401, Data())
        }
        stub.hold(path: "/api/v2/albums")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived()

        let authorization = connection.beginSignIn(to: other, deviceName: "iPhone")
        let state = try #require(Self.queryItems(authorization)["state"])
        await connection.completeSignIn(callback: URL(string: "app.waveflow.ios://auth?code=un-code&state=\(state)")!)
        try #require(connection.connection?.address == other)
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.host() } == ["music.example.com", "autre.example.com"])
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/oauth/token"])
    }

    /// Même serveur, autre compte : la ressource demandée par l'ancien n'a
    /// pas à être rendue au nouveau.
    @Test func doesNotRetryForAnotherAccountConnectedMeanwhile() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token" ? (200, Self.otherAccountTokens()) : (401, Data())
        }
        stub.hold(path: "/api/v2/albums")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived()

        let authorization = connection.beginSignIn(to: address, deviceName: "iPhone")
        let state = try #require(Self.queryItems(authorization)["state"])
        await connection.completeSignIn(callback: URL(string: "app.waveflow.ios://auth?code=un-code&state=\(state)")!)
        try #require(connection.connection?.address == address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/oauth/token"])
    }

    /// Une réponse servie à l'ancien compte reste à l'ancien compte : même
    /// acceptée par le serveur, elle ne s'affiche pas chez le nouveau.
    @Test func doesNotHandTheOldAccountsAnswerToTheNewOne() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token"
                ? (200, Self.otherAccountTokens())
                : (200, Data("[\(CatalogJSON.album)]".utf8))
        }
        stub.hold(path: "/api/v2/albums")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived()
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
    }

    /// Un refus qui arrive après la déconnexion ne dit pas « session
    /// refusée » : personne n'est plus connecté pour l'entendre, et rien n'est
    /// à renouveler.
    @Test func cancelsALateRefusalAfterSignOut() async throws {
        let stub = StubServer()
        stub.respond(status: 401)
        stub.hold(path: "/api/v2/albums")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived()
        await connection.signOut()
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/auth/logout"])
    }

    /// Le refus tardif adressé à l'ancien compte ne lance pas le
    /// rafraîchissement du nouveau — dont la session est ici à échéance, et
    /// dont l'échec n'a pas à remonter à cette requête.
    @Test func doesNotRenewTheNewAccountsSessionForALateRefusal() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch request.url?.path() {
            case "/api/v2/oauth/token": (200, Self.otherAccountTokens(expiresIn: 10))
            case "/api/v2/auth/refresh": (503, Data())
            default: (401, Data())
            }
        }
        stub.hold(path: "/api/v2/albums")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived()
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/oauth/token"])
    }

    /// Un autre compte connecté pendant le renouvellement : l'échec de
    /// celui-ci porte sur la session d'avant, et ne s'affiche pas chez le
    /// nouveau.
    @Test func cancelsWhenTheAccountChangesDuringTheRenewal() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch request.url?.path() {
            case "/api/v2/oauth/token": (200, Self.otherAccountTokens())
            case "/api/v2/auth/refresh": (503, Data())
            default: (401, Data())
            }
        }
        stub.hold(path: "/api/v2/auth/refresh")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived(path: "/api/v2/auth/refresh")
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/albums", "/api/v2/auth/refresh", "/api/v2/oauth/token"])
    }

    /// Une session déjà à échéance se renouvelle avant la première requête :
    /// si un autre compte s'installe pendant ce renouvellement, son échec ne
    /// remonte pas chez lui, et la requête ne part pas.
    @Test func cancelsWhenTheAccountChangesBeforeTheFirstRequest() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token" ? (200, Self.otherAccountTokens()) : (503, Data())
        }
        stub.hold(path: "/api/v2/auth/refresh")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored(expiresAt: 10)))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived(path: "/api/v2/auth/refresh")
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh", "/api/v2/oauth/token"])
    }

    /// Sans changement de connexion, le serveur indisponible au
    /// renouvellement se dit tel quel : l'écran peut proposer de réessayer.
    @Test func reportsAnUnavailableRenewalAsIs() async throws {
        let stub = StubServer()
        stub.respond(status: 503)
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored(expiresAt: 10)))
        let client = CatalogClient(connection: connection, session: stub.session)

        await #expect(throws: ServerError.unavailable) { try await client.albums(offset: 0, limit: 50) }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"])
        #expect(connection.isConnected)
    }

    /// Une requête annulée pendant le renouvellement partagé — l'écran est
    /// parti — renonce sur une annulation, même s'il échoue ensuite : son
    /// 503 sert aux autres, pas à elle. Le renouvellement, lui, va à son
    /// terme.
    @Test func cancelsARequestCancelledWhileTheRenewalFails() async throws {
        let stub = StubServer()
        stub.respond(status: 503)
        stub.hold(path: "/api/v2/auth/refresh")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored(expiresAt: 10)))
        let client = CatalogClient(connection: connection, session: stub.session)

        let page = Task { try await client.albums(offset: 0, limit: 50) }
        try await stub.requestReceived(path: "/api/v2/auth/refresh")
        page.cancel()
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await page.value }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"])
        #expect(connection.isConnected)
    }

    /// Une erreur servie à l'ancien compte reste à l'ancien compte : un
    /// « introuvable » qui le concernait ne s'affiche pas chez le nouveau.
    @Test func cancelsAFailureServedToTheOldAccount() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token"
                ? (200, Self.otherAccountTokens())
                : (404, Data(#"{"code":"not_found","message":"Not found"}"#.utf8))
        }
        stub.hold(path: "/api/v2/albums/\(CatalogJSON.albumID)")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let detail = Task { try await client.album(id: CatalogJSON.albumID) }
        try await stub.requestReceived()
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await detail.value }
    }

    /// Deux pages refusées ensemble — albums et artistes, par exemple : un
    /// seul renouvellement, et les deux repartent avec la session neuve.
    /// Celle qui rejoint le renouvellement reprend avant celle qui l'a lancé :
    /// elle doit trouver la connexion déjà en place.
    @Test func renewsOnceForTwoRequestsRefusedTogether() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case ("/api/v2/albums", "Bearer wfa_abc"): (200, Data("[\(CatalogJSON.album)]".utf8))
            case ("/api/v2/artists", "Bearer wfa_abc"): (200, Data("[\(CatalogJSON.artistSummary)]".utf8))
            default: (401, Data())
            }
        }
        let client = make(stub)

        async let albums = client.albums(offset: 0, limit: 50)
        async let artists = client.artists(offset: 0, limit: 50)
        let (albumPage, artistPage) = try await (albums, artists)

        #expect(albumPage.count == 1)
        #expect(artistPage.count == 1)
        #expect(stub.served.filter { $0.url?.path() == "/api/v2/auth/refresh" }.count == 1)
    }

    // MARK: - Partage

    private let shared = ShareRequest(trackIDs: [CatalogJSON.songID, CatalogJSON.songID], description: "Été")

    /// PL20 : un `POST` direct, son identifiant d'opération, les titres dans
    /// l'ordre et le nom ; un chemin se pose sur l'origine du compte.
    @Test func createsAShareLink() async throws {
        let stub = StubServer()
        stub.respond(status: 201, body: Data(#"{"id": "x", "url": "/share/jeton", "track_ids": []}"#.utf8))

        let link = try await make(stub).share(shared, for: listener)

        #expect(link.absoluteString == "https://music.example.com/share/jeton")
        let request = try #require(stub.served.first)
        #expect(request.method == "POST")
        #expect(request.url?.path() == "/api/v2/shares")
        #expect(request.headers["X-WaveFlow-Operation-Id"] == shared.operationID.uuidString.lowercased())
        let sent = try #require(request.body)
        let body = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["track_ids"] as? [String] == shared.trackIDs)
        #expect(body["description"] as? String == "Été")
        #expect(body.count == 2)
    }

    /// Un jeton refusé se renouvelle, et le second essai porte la même
    /// opération : le serveur ne fait pas deux liens.
    @Test func replaysAShareUnderTheSameOperation() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case (_, "Bearer wfa_abc"): (201, Data(#"{"url": "https://public.example.org/share/jeton"}"#.utf8))
            default: (401, Data())
            }
        }

        let link = try await make(stub).share(shared, for: listener)

        #expect(link.absoluteString == "https://public.example.org/share/jeton")
        let sent = stub.served.filter { $0.url?.path() == "/api/v2/shares" }
        #expect(sent.count == 2)
        #expect(Set(sent.map { $0.headers["X-WaveFlow-Operation-Id"] }).count == 1)
    }

    /// PL21 : pas d'adresse publique se dit à part ; un autre `409`, non.
    @Test func tellsAServerWithoutAPublicAddress() async {
        let missing = StubServer()
        missing.respond(status: 409, body: Data(#"{"code": "share_address_missing"}"#.utf8))
        await #expect(throws: ShareError.noPublicAddress) { try await make(missing).share(shared, for: listener) }

        let conflict = StubServer()
        conflict.respond(status: 409, body: Data(#"{"code": "conflict"}"#.utf8))
        await #expect(throws: ServerError.operationConflict) { try await make(conflict).share(shared, for: listener) }
    }

    /// « Un titre n'est plus sur le serveur » ne vient que de lui, pas du
    /// `404` d'un relais.
    @Test func shareNotFoundComesFromTheServer() async {
        let gone = StubServer()
        gone.respond(status: 404, body: Data(#"{"code": "not_found"}"#.utf8))
        await #expect(throws: ServerError.notFound) { try await make(gone).share(shared, for: listener) }

        let relay = StubServer()
        relay.respond(status: 404, body: Data("<html>".utf8))
        await #expect(throws: ServerError.unexpected(status: 404, code: nil)) {
            try await make(relay).share(shared, for: listener)
        }
    }

    /// Les titres d'un autre compte ne partent pas sous celui-ci.
    @Test func sendsNoShareForAnotherAccount() async {
        let stub = StubServer()
        await #expect(throws: CancellationError.self) {
            try await make(stub).share(shared, for: CatalogAccount(server: address.origin, username: "autre"))
        }
        #expect(stub.served.isEmpty)
    }

    // MARK: - Ticket de flux

    /// Le compte de [stored] : le titulaire de la connexion des tests.
    private var listener: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    /// Un `POST` avec le jeton, sans `format` — l'original —, et le chemin
    /// relatif posé sur l'origine du serveur.
    @Test func mintsAStreamTicketAndResolvesItAgainstTheOrigin() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(CatalogJSON.streamTicket.utf8))

        let ticket = try await make(stub).streamTicket(trackID: CatalogJSON.songID, for: listener)

        #expect(ticket.url.absoluteString == "https://music.example.com/api/v2/stream/\(CatalogJSON.sealedTicket)")
        #expect(ticket.expiresAt == Date(timeIntervalSince1970: 1_787_000_000.5))
        let request = try #require(stub.served.first)
        #expect(request.method == "POST")
        #expect(request.url?.path() == "/api/v2/tracks/\(CatalogJSON.songID)/stream-ticket")
        #expect(query(of: request).isEmpty)
        #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
    }

    /// Une URL absolue enverrait la lecture vers un hôte que personne n'a
    /// authentifié : refusée comme une réponse illisible.
    @Test func refusesAnAbsoluteStreamURL() async {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(#"{"url": "https://ailleurs.example.net/x", "expires_at": 1}"#.utf8))

        await #expect(throws: DecodingError.self) {
            try await make(stub).streamTicket(trackID: CatalogJSON.songID, for: listener)
        }
    }

    /// La file d'un autre compte ne demande rien sous la session du compte
    /// courant : annulation, et aucune requête.
    @Test func sendsNoTicketRequestForAnotherAccount() async {
        let stub = StubServer()
        let client = make(stub)

        await #expect(throws: CancellationError.self) {
            try await client.streamTicket(
                trackID: CatalogJSON.songID,
                for: CatalogAccount(server: address.origin, username: "autre"),
            )
        }
        await #expect(throws: CancellationError.self) {
            try await client.streamTicket(
                trackID: CatalogJSON.songID,
                for: CatalogAccount(server: other.origin, username: "listener"),
            )
        }
        #expect(stub.served.isEmpty)
    }

    /// Déconnecté, la file n'a plus de compte pour la lire : annulation, et
    /// non « session refusée », que personne n'a dite.
    @Test func cancelsATicketAfterSignOut() async {
        let stub = StubServer()
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)
        await connection.signOut()
        try? #require(!connection.isConnected)
        let served = stub.served.count

        await #expect(throws: CancellationError.self) {
            try await client.streamTicket(trackID: CatalogJSON.songID, for: listener)
        }
        #expect(stub.served.count == served)
    }

    /// Un morceau absent ou devenu inaccessible.
    @Test func reportsAMissingTrackAsNotFound() async {
        let stub = StubServer()
        stub.respond(status: 404, body: Data(#"{"code":"not_found","message":"Not found"}"#.utf8))

        await #expect(throws: ServerError.notFound) {
            try await make(stub).streamTicket(trackID: CatalogJSON.songID, for: listener)
        }
    }

    /// Le compte change pendant la requête : le ticket scellé pour l'ancien
    /// n'est rendu à personne.
    @Test func cancelsATicketMintedForTheAccountThatLeft() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token"
                ? (200, Self.otherAccountTokens())
                : (200, Data(CatalogJSON.streamTicket.utf8))
        }
        stub.hold(path: "/api/v2/tracks/\(CatalogJSON.songID)/stream-ticket")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let ticket = Task { try await client.streamTicket(trackID: CatalogJSON.songID, for: listener) }
        try await stub.requestReceived()
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await ticket.value }
    }

    /// Un jeton révoqué avant son échéance : renouvelé une fois, et le
    /// ticket redemandé — en `POST` encore.
    @Test func renewsTheSessionOnceForATicket() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case (_, "Bearer wfa_abc"): (200, Data(CatalogJSON.streamTicket.utf8))
            default: (401, Data())
            }
        }

        let ticket = try await make(stub).streamTicket(trackID: CatalogJSON.songID, for: listener)

        #expect(ticket.url.path().hasPrefix("/api/v2/stream/"))
        let path = "/api/v2/tracks/\(CatalogJSON.songID)/stream-ticket"
        #expect(stub.served.map { $0.url?.path() } == [path, "/api/v2/auth/refresh", path])
        #expect(stub.served.last?.method == "POST")
    }

    // MARK: - Fiches des favoris

    /// Une fiche par sorte, par la page de l'entité (D27) : la piste avec son
    /// chemin relatif, l'album avec ses pistes, l'artiste avec ses albums —
    /// seule l'entité est gardée.
    @Test func readsTheCardOfEachKindFromItsPage() async throws {
        let stub = StubServer()
        let track = String(CatalogJSON.song.dropLast()) + #", "relative_path": "Björk/Homogenic/02.m4a" }"#
        stub.respond { request in
            switch request.url?.path() {
            case "/api/v2/tracks/\(CatalogJSON.songID)": (200, Data(track.utf8))
            case "/api/v2/albums/\(CatalogJSON.albumID)": (200, Data(CatalogJSON.albumDetail.utf8))
            case "/api/v2/artists/\(CatalogJSON.artistID)": (200, Data(CatalogJSON.artistDetail.utf8))
            default: (404, Data())
            }
        }
        let client = make(stub)

        let song = try await client.card(of: ServerEntity(.track, id: CatalogJSON.songID), for: listener)
        let album = try await client.card(of: ServerEntity(.album, id: CatalogJSON.albumID), for: listener)
        let artist = try await client.card(of: ServerEntity(.artist, id: CatalogJSON.artistID), for: listener)

        guard case .track(let remoteSong) = song, case .album(let remoteAlbum) = album,
              case .artist(let remoteArtist) = artist else {
            Issue.record("sortes inattendues : \(song), \(album), \(artist)")
            return
        }
        #expect(remoteSong.title == "Jóga")
        #expect(remoteAlbum.title == "Homogenic")
        #expect(remoteArtist.albumCount == 9)
        #expect(stub.served.map(\.method) == ["GET", "GET", "GET"])
        #expect(stub.served.allSatisfy { $0.headers["Authorization"] == "Bearer wfa_stocke" })
    }

    /// Le favori d'un autre compte ne se lit pas sous la session du compte
    /// courant : annulation, et aucune requête — son identifiant n'a rien à
    /// apprendre à ce serveur.
    @Test func sendsNoCardRequestForAnotherAccount() async {
        let stub = StubServer()
        let client = make(stub)
        let entity = ServerEntity(.album, id: CatalogJSON.albumID)

        await #expect(throws: CancellationError.self) {
            try await client.card(of: entity, for: CatalogAccount(server: address.origin, username: "autre"))
        }
        await #expect(throws: CancellationError.self) {
            try await client.card(of: entity, for: CatalogAccount(server: other.origin, username: "listener"))
        }
        #expect(stub.served.isEmpty)
    }

    /// Une entité disparue du serveur ou devenue inaccessible : la ligne que
    /// la pastille masque.
    @Test func reportsAMissingCardAsNotFound() async {
        let stub = StubServer()
        stub.respond(status: 404, body: Data(#"{"code":"not_found","message":"Not found"}"#.utf8))

        await #expect(throws: ServerError.notFound) {
            try await make(stub).card(of: ServerEntity(.artist, id: CatalogJSON.artistID), for: listener)
        }
    }

    /// Le 404 de `auth/refresh` n'est pas celui de la fiche : sans quoi la
    /// pastille tiendrait pour disparue, et masquerait jusqu'à la fin de la
    /// session, une entité que le serveur n'a jamais été interrogé sur elle.
    /// Avant l'envoi (session échue) comme au rejeu d'après un 401.
    @Test func cardWhoseRenewalFailsIsNotReportedMissing() async throws {
        let entity = ServerEntity(.album, id: CatalogJSON.albumID)

        let expired = StubServer()
        expired.respond(status: 404)
        let client = CatalogClient(
            connection: makeConnection(expired, storage: InMemorySessionStorage(stored(expiresAt: 10))),
            session: expired.session,
        )
        await #expect(throws: SessionUnavailable.self) { try await client.card(of: entity, for: listener) }
        #expect(expired.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"])

        let refused = StubServer()
        refused.respond { request in
            request.url?.path() == "/api/v2/auth/refresh" ? (404, Data()) : (401, Data())
        }
        await #expect(throws: SessionUnavailable.self) { try await make(refused).card(of: entity, for: listener) }
        #expect(refused.served.map { $0.url?.path() } == ["/api/v2/albums/\(CatalogJSON.albumID)", "/api/v2/auth/refresh"])
    }

    /// Le compte change pendant la lecture : la fiche de l'ancien n'est rendue
    /// à personne.
    @Test func cancelsACardReadForTheAccountThatLeft() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token"
                ? (200, Self.otherAccountTokens())
                : (200, Data(CatalogJSON.albumDetail.utf8))
        }
        stub.hold(path: "/api/v2/albums/\(CatalogJSON.albumID)")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let card = Task { try await client.card(of: ServerEntity(.album, id: CatalogJSON.albumID), for: listener) }
        try await stub.requestReceived()
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await card.value }
    }

    // MARK: - Playlists intelligentes

    private nonisolated static let smartID = "6f1c1d2e-0000-4000-8000-0000000000b1"

    /// `SmartPlaylistItem` tel que le serveur l'écrit, règles comprises.
    private nonisolated static func smartJSON(id: String = smartID, known: Bool, songs: String? = nil) -> String {
        """
        {"id":"\(id)","owner_id":"6f1c1d2e-0000-4000-8000-0000000000c1","owner_username":"listener",
         "name":"Les plus écoutées","comment":null,"public":false,"rules":{"match":"all","rules":[]},
         "created_at":1,"updated_at":2,"evaluated_at":\(known ? "3" : "null"),
         "song_count":\(known ? "1" : "null"),"duration_ms":\(known ? "301000" : "null")\(songs.map { ",\"songs\":[\($0)]" } ?? "")}
        """
    }

    /// Celles du compte seul : aucun `include_public` (PL2), et le nombre de
    /// titres quand le serveur le connaît.
    @Test func listsTheAccountsSmartPlaylists() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[\(Self.smartJSON(known: true)),\(Self.smartJSON(known: false))]".utf8))

        let playlists = try await make(stub).smartPlaylists(for: listener)

        #expect(playlists.map(\.name) == ["Les plus écoutées", "Les plus écoutées"])
        #expect(playlists.map(\.songCount) == [1, nil])
        let request = try #require(stub.served.first)
        #expect(request.method == "GET")
        #expect(request.url?.path() == "/api/v2/smart-playlists")
        #expect(request.url?.query() == nil)
    }

    @Test func evaluatesASmartPlaylistWithItsSongs() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(Self.smartJSON(known: true, songs: CatalogJSON.song).utf8))

        let detail = try await make(stub).smartPlaylist(id: Self.smartID, for: listener)

        #expect(detail.playlist == ServerSmartPlaylist(id: Self.smartID, name: "Les plus écoutées", songCount: 1))
        #expect(detail.songs.map(\.id) == [CatalogJSON.songID])
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/smart-playlists/\(Self.smartID)"])
    }

    /// Sans titres, ou pour une autre playlist : pas une évaluation vide.
    @Test func refusesAnAnswerThatIsNotTheEvaluation() async {
        let other = "6f1c1d2e-0000-4000-8000-0000000000b2"
        for body in [Self.smartJSON(known: true), Self.smartJSON(id: other, known: true, songs: "")] {
            let stub = StubServer()
            stub.respond(status: 200, body: Data(body.utf8))
            await #expect(throws: ServerError.unexpected(status: 200, code: nil)) {
                try await make(stub).smartPlaylist(id: Self.smartID, for: listener)
            }
        }
    }

    /// « N'existe plus » ne se dit que sur la foi du serveur ; son budget
    /// dépassé se distingue.
    @Test func tellsAMissingSmartPlaylistFromARelayAndABudget() async {
        let cases: [(Int, String, ServerError)] = [
            (404, #"{"code":"not_found","message":"Not found"}"#, .notFound),
            (404, "<html></html>", .unexpected(status: 404, code: nil)),
            (503, #"{"code":"evaluation_budget","message":"Too much"}"#, .unavailable),
            (302, "", .redirected),
        ]
        for (status, body, error) in cases {
            let stub = StubServer()
            stub.respond(status: status, body: Data(body.utf8))
            await #expect(throws: error) {
                try await make(stub).smartPlaylist(id: Self.smartID, for: listener)
            }
        }
    }

    @Test func sendsNoSmartPlaylistRequestForAnotherAccount() async {
        let stub = StubServer()
        let client = make(stub)
        let stranger = CatalogAccount(server: address.origin, username: "autre")

        await #expect(throws: CancellationError.self) { try await client.smartPlaylists(for: stranger) }
        await #expect(throws: CancellationError.self) { try await client.smartPlaylist(id: Self.smartID, for: stranger) }
        #expect(stub.served.isEmpty)
    }

    // MARK: - Paroles

    private nonisolated static let lyricsJSON = """
        {"trackId":"6f1c1d2e-0000-4000-8000-000000000001","structuredLyrics":[
         {"displayTitle":"Jóga","lang":"xxx","synced":true,"line":[{"start":1000,"value":"Un"}]},
         {"displayTitle":"Jóga","lang":"xxx","synced":false,"line":[{"value":"Simple"}]}]}
        """

    /// Un `GET` avec le jeton, sur la route du morceau : la première feuille
    /// (P4).
    @Test func readsTheFirstLyricsSheetOfATrack() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(Self.lyricsJSON.utf8))

        let lyrics = try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener)

        #expect(lyrics == .synced([SyncedLine(start: 1_000, text: "Un")]))
        let request = try #require(stub.served.first)
        #expect(request.method == "GET")
        #expect(request.url?.path() == "/api/v2/tracks/\(CatalogJSON.songID)/lyrics")
        #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
    }

    /// Le 404 dit l'absence, comme une liste sans feuille.
    @Test func readsAMissingSheetAsNoLyrics() async throws {
        let missing = StubServer()
        missing.respond(status: 404, body: Data(#"{"code":"not_found","message":"Not found"}"#.utf8))
        let empty = StubServer()
        empty.respond(status: 200, body: Data(#"{"trackId":"x","structuredLyrics":[]}"#.utf8))

        #expect(try await make(missing).lyrics(trackID: CatalogJSON.songID, for: listener) == nil)
        #expect(try await make(empty).lyrics(trackID: CatalogJSON.songID, for: listener) == nil)
    }

    /// Un `429` n'a jamais dit qu'il n'y avait pas de paroles : il remonte.
    @Test func reportsARateLimitAsARefusalNotAnAbsence() async {
        let stub = StubServer()
        stub.respond(status: 429, body: Data(#"{"code":"rate_limited","message":"Slow down"}"#.utf8))

        await #expect(throws: ServerError.rateLimited) {
            try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener)
        }
    }

    /// Un jeton révoqué avant son échéance : renouvelé une fois, et les
    /// paroles redemandées.
    @Test func renewsTheSessionOnceForLyrics() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case (_, "Bearer wfa_abc"): (200, Data(Self.lyricsJSON.utf8))
            default: (401, Data())
            }
        }

        let lyrics = try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener)

        #expect(lyrics == .synced([SyncedLine(start: 1_000, text: "Un")]))
        let path = "/api/v2/tracks/\(CatalogJSON.songID)/lyrics"
        #expect(stub.served.map { $0.url?.path() } == [path, "/api/v2/auth/refresh", path])
    }

    /// Le 404 de `auth/refresh` n'est pas celui des paroles : sans quoi le
    /// morceau serait tenu pour sans paroles, et gardé tel, alors que le
    /// serveur n'a jamais été interrogé sur lui.
    @Test func lyricsWhoseRenewalFailsAreNotReportedMissing() async {
        let refused = StubServer()
        refused.respond { request in
            request.url?.path() == "/api/v2/auth/refresh" ? (404, Data()) : (401, Data())
        }

        await #expect(throws: SessionUnavailable.self) {
            try await make(refused).lyrics(trackID: CatalogJSON.songID, for: listener)
        }
    }

    /// La file d'un autre compte ne demande rien sous la session du compte
    /// courant : l'identifiant de son morceau n'a rien à apprendre à ce
    /// serveur.
    @Test func sendsNoLyricsRequestForAnotherAccount() async {
        let stub = StubServer()
        let client = make(stub)

        await #expect(throws: CancellationError.self) {
            try await client.lyrics(trackID: CatalogJSON.songID, for: CatalogAccount(server: address.origin, username: "autre"))
        }
        await #expect(throws: CancellationError.self) {
            try await client.lyrics(trackID: CatalogJSON.songID, for: CatalogAccount(server: other.origin, username: "listener"))
        }
        #expect(stub.served.isEmpty)
    }

    /// Le compte change pendant la lecture : les paroles de l'ancien ne sont
    /// rendues à personne.
    @Test func cancelsLyricsReadForTheAccountThatLeft() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/oauth/token"
                ? (200, Self.otherAccountTokens())
                : (200, Data(Self.lyricsJSON.utf8))
        }
        stub.hold(path: "/api/v2/tracks/\(CatalogJSON.songID)/lyrics")
        let connection = makeConnection(stub, storage: InMemorySessionStorage(stored()))
        let client = CatalogClient(connection: connection, session: stub.session)

        let lyrics = Task { try await client.lyrics(trackID: CatalogJSON.songID, for: listener) }
        try await stub.requestReceived()
        try await signIn(connection, to: address)
        try #require(connection.connection?.session.username == "autre")
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await lyrics.value }
    }

    /// Une lecture du catalogue suit une redirection ; les paroles, non : le
    /// relais qui renvoie ailleurs n'apprend pas quel morceau joue, et sa
    /// page n'est pas lue comme une absence.
    @Test func doesNotFollowARedirectForLyrics() async {
        let stub = StubServer()
        stub.redirect(
            path: "/api/v2/tracks/\(CatalogJSON.songID)/lyrics",
            to: URL(string: "https://ailleurs.example.com/collecte")!,
        )
        stub.respond(status: 200, body: Data(Self.lyricsJSON.utf8))

        await #expect(throws: ServerError.redirected) {
            try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener)
        }
        #expect(stub.served.isEmpty)
    }

    /// Les paroles, suivies d'espaces que le JSON ignore jusqu'à `count`
    /// octets.
    private static func paddedLyrics(to count: Int) -> Data {
        let json = Data(lyricsJSON.utf8)
        return json + Data(repeating: 0x20, count: count - json.count)
    }

    /// La limite est comprise : au dernier octet près, la réponse se lit.
    @Test func readsLyricsThatJustFitTheLimit() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.paddedLyrics(to: LyricsListPayload.maxBytes))

        let lyrics = try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener)

        #expect(lyrics == .synced([SyncedLine(start: 1_000, text: "Un")]))
    }

    /// Une longueur annoncée au-delà de la limite se refuse avant le premier
    /// octet du corps, qui n'arrive ici jamais. Une absence, comme un `.lrc`
    /// voisin trop gros.
    @Test func refusesLyricsAnnouncedTooLargeBeforeTheirBody() async throws {
        let stub = StubServer()
        stub.respondWithoutEnding(
            status: 200,
            headers: ["Content-Length": String(LyricsListPayload.maxBytes + 1)],
        )

        #expect(try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener) == nil)
        try await stub.requestStopped()
    }

    /// Sans longueur annoncée, ou avec une fausse, le premier octet de trop
    /// arrête le transfert : la réponse n'a pas de fin, et un client qui
    /// l'attendrait pour juger ne rendrait jamais la main.
    @Test(arguments: [[:], ["Content-Length": "10"]])
    func stopsReceivingLyricsPastTheLimit(headers: [String: String]) async throws {
        let stub = StubServer()
        stub.respondWithoutEnding(
            status: 200,
            headers: headers,
            body: Self.paddedLyrics(to: LyricsListPayload.maxBytes + 1),
        )

        #expect(try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener) == nil)
        try await stub.requestStopped()
    }

    /// Un refus au corps démesuré reste un refus : en faire une absence
    /// dirait qu'il n'y a pas de paroles, quand le serveur a dit « plus
    /// tard ».
    @Test func keepsTheStatusOfAnOversizedRefusal() async throws {
        let stub = StubServer()
        stub.respondWithoutEnding(status: 429, body: Self.paddedLyrics(to: LyricsListPayload.maxBytes + 1))

        await #expect(throws: ServerError.rateLimited) {
            try await make(stub).lyrics(trackID: CatalogJSON.songID, for: listener)
        }
        try await stub.requestStopped()
    }

    /// Annulée alors qu'un début de corps est déjà remis à `URLSession`, la
    /// demande arrête le transfert et se dit annulée, pas en panne.
    @Test func cancelsLyricsWhoseBodyIsStillArriving() async throws {
        let stub = StubServer()
        stub.respondWithoutEnding(status: 200, body: Data(Self.lyricsJSON.utf8))
        stub.hold(path: "/api/v2/tracks/\(CatalogJSON.songID)/lyrics")
        let client = make(stub)

        let lyrics = Task { try await client.lyrics(trackID: CatalogJSON.songID, for: listener) }
        try await stub.requestReceived()
        stub.releaseHeld()
        lyrics.cancel()

        // Avant d'attendre la tâche : une annulation qui n'atteindrait pas le
        // réseau la laisserait pendre, et cette attente-ci écoute la limite de
        // la suite.
        try await stub.requestStopped()
        await #expect(throws: CancellationError.self) { try await lyrics.value }
    }

    /// La limite est celle des paroles seules : une page du catalogue plus
    /// grosse se lit comme avant.
    @Test func readsACatalogPageOfAnySize() async throws {
        let stub = StubServer()
        let page = Data("[\(CatalogJSON.album)]".utf8)
        stub.respond(status: 200, body: page + Data(repeating: 0x20, count: LyricsListPayload.maxBytes))

        let albums = try await make(stub).albums(offset: 0, limit: 50)

        #expect(albums.map(\.title) == ["Homogenic"])
    }

    // MARK: - Fixtures

    /// Un autre compte du même serveur. `expiresIn` sous la marge de
    /// `ServerSession.isExpired` rend une session déjà à rafraîchir.
    private nonisolated static func otherAccountTokens(expiresIn: Int = 900) -> Data {
        Data("""
        {
          "access_token": "wfa_autre",
          "refresh_token": "wfr_autre",
          "token_type": "Bearer",
          "expires_in": \(expiresIn),
          "user": {
            "id": "9F0E8D7C-6B5A-4948-8776-655443322110",
            "username": "autre",
            "role": "user"
          },
          "device_id": "9F0E8D7C-6B5A-4948-8776-655443322111"
        }
        """.utf8)
    }

    private nonisolated static let tokens = Data("""
        {
          "access_token": "wfa_abc",
          "refresh_token": "wfr_def",
          "token_type": "Bearer",
          "expires_in": 900,
          "user": {
            "id": "6BA7B810-9DAD-11D1-80B4-00C04FD430C8",
            "username": "listener",
            "role": "user"
          },
          "device_id": "6BA7B811-9DAD-11D1-80B4-00C04FD430C8"
        }
        """.utf8)

    /// Le même compte que celui des jetons rendus : un renouvellement prolonge
    /// la session, il n'en change pas le titulaire. `expiresAt` sous la marge
    /// de `ServerSession.isExpired` à l'instant zéro la rend à renouveler dès
    /// la première requête.
    private func stored(expiresAt: TimeInterval = 10_000) -> StoredConnection {
        StoredConnection(
            address: address,
            session: ServerSession(
                accessToken: "wfa_stocke",
                refreshToken: "wfr_stocke",
                expiresAt: Date(timeIntervalSince1970: expiresAt),
                deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!,
                userId: UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!,
                username: "listener",
            ),
        )
    }

    /// Une connexion à l'instant zéro : avec l'échéance par défaut de
    /// [stored], rien ne se rafraîchit avant le premier refus.
    private func makeConnection(_ stub: StubServer, storage: SessionStorage) -> ServerConnection {
        let session = stub.session
        let now = Date(timeIntervalSince1970: 0)
        let connection = ServerConnection(
            storage: storage,
            signOutMarker: InMemorySignOutMarker(),
            now: { now },
            makeClient: { AuthClient(server: $0, session: session, now: { now }) },
        )
        connection.restore()
        return connection
    }

    /// Termine une connexion à `address`, avec les jetons que rend le
    /// serveur simulé sur `/oauth/token`.
    private func signIn(_ connection: ServerConnection, to address: ServerAddress) async throws {
        let authorization = connection.beginSignIn(to: address, deviceName: "iPhone")
        let state = try #require(Self.queryItems(authorization)["state"])
        await connection.completeSignIn(callback: URL(string: "app.waveflow.ios://auth?code=un-code&state=\(state)")!)
        try #require(connection.connection?.address == address)
    }

    private func make(_ stub: StubServer) -> CatalogClient {
        CatalogClient(
            connection: makeConnection(stub, storage: InMemorySessionStorage(stored())),
            session: stub.session,
        )
    }

    /// La requête telle que le serveur la lit, `+` compris : `URLComponents`
    /// le décoderait en `+`, là où un serveur y lit une espace.
    private func query(of request: ServedRequest) -> [String: String] {
        Self.queryItems(request.url)
    }

    private nonisolated static func queryItems(_ url: URL?) -> [String: String] {
        guard let query = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) })?.percentEncodedQuery
        else { return [:] }
        var items: [String: String] = [:]
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            let decode = { (raw: String) in
                raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? raw
            }
            items[decode(parts[0])] = parts.count > 1 ? decode(parts[1]) : ""
        }
        return items
    }
}
