import Foundation
import Testing
@testable import WaveFlow

/// Les lectures de la copie du catalogue contre un serveur simulé : routes,
/// paramètres, et le refus d'un réseau facturé pour les seules pages d'un
/// relevé.
///
/// - Note: exclue du harnais Linux — elle passe par l'interception
///   d'`URLProtocol` et par `ServerConnection` (CryptoKit).
@Suite(.timeLimit(.minutes(1)))
struct CatalogCopyClientTests {

    private let address = ServerAddress("https://music.example.com")!
    private let library = "11111111-2222-4333-8444-555555555555"

    private var account: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    @Test func readsTheLibraries() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("""
            [{"id": "\(library)", "name": "Musique", "events_cursor": 12}]
            """.utf8))

        let libraries = try await make(stub).libraries(for: account, metering: nil)

        #expect(libraries == [RemoteLibrary(id: library, name: "Musique", head: 12)])
        let request = try #require(stub.served.first)
        #expect(request.url?.path() == "/api/v2/libraries")
        // Quelques octets : ils partent aussi sur le forfait.
        #expect(request.allowsMeteredNetworks)
    }

    /// Une page d'un relevé refuse elle-même un réseau facturé : il peut le
    /// devenir entre le dernier regard et l'envoi (U14).
    @Test(arguments: [(CatalogList.songs, "songs"), (.albums, "albums"), (.artists, "artists")])
    func surveyPageRefusesMeteredNetworks(_ list: CatalogList, _ path: String) async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[]".utf8))

        let page = try await make(stub).page(of: list, inLibrary: library, offset: 500, limit: 500, for: account, metering: nil)

        #expect(page.count == 0)
        let request = try #require(stub.served.first)
        #expect(request.method == "GET")
        #expect(request.url?.path() == "/api/v2/\(path)")
        #expect(request.url?.query() == "library_id=\(library)&offset=500&limit=500")
        #expect(!request.allowsMeteredNetworks)
    }

    /// Sous un accord, la page accepte le forfait (Q10).
    @Test func agreedPageAcceptsMeteredNetworks() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[]".utf8))

        _ = try await make(stub).page(
            of: .songs, inLibrary: library, offset: 0, limit: 12, for: account, metering: CatalogTransfer(),
        )

        #expect(try #require(stub.served.first).allowsMeteredNetworks)
    }

    /// L'échantillon de l'estimation porte sur tout ce que le compte voit.
    @Test func sampleNamesNoLibrary() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[]".utf8))

        _ = try await make(stub).page(
            of: .songs, inLibrary: nil, offset: 0, limit: 20, for: account, metering: CatalogTransfer(budget: 100),
        )

        #expect(stub.served.first?.url?.query() == "offset=0&limit=20")
    }

    @Test func countsTheSongsOfALibrary() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(#"{"folders": [{"track_count": 4}], "unfiled_track_count": 3}"#.utf8))

        let count = try await make(stub).songCount(inLibrary: library, for: account, metering: CatalogTransfer())

        #expect(count == 7)
        #expect(stub.served.first?.url?.path() == "/api/v2/libraries/\(library)/folders")
    }

    // MARK: - Ce qui passe sur le réseau

    /// Le forfait paie des octets compressés : ce sont eux qui se comptent, et
    /// qui pèsent chaque ligne. Avec un budget, celui de l'estimation, la
    /// réponse se lit par un autre chemin (`bytes(for:)`), et se compte pareil.
    @Test(arguments: [nil, 1_000_000] as [Int64?])
    func transferCountsCompressedBytes(budget: Int64?) async throws {
        let body = Self.artists(400)
        let server = try await LoopbackServer(body: body)
        let transfer = CatalogTransfer(budget: budget)

        let page = try await make(server).page(
            of: .artists, inLibrary: nil, offset: 0, limit: 500, for: server.account, metering: transfer,
        )

        #expect(page.count == 400)
        #expect(transfer.received == Int64(server.sentBytes))
        #expect(server.sentBytes < body.count / 2)
        let rows = CatalogListPayload.rowSizes(in: body)
        let expected = Double(rows.reduce(0, +)) * Double(server.sentBytes) / Double(body.count)
        #expect(abs(page.weight.total - expected) < 0.001)
    }

    /// Une réponse coupée par le réseau a tout de même été payée.
    @Test func cutResponseIsCounted() async throws {
        let server = try await LoopbackServer(body: Self.artists(400), isCutHalfway: true)
        let transfer = CatalogTransfer()

        await #expect(throws: URLError.self) {
            try await make(server).page(
                of: .artists, inLibrary: nil, offset: 0, limit: 500, for: server.account, metering: transfer,
            )
        }

        #expect(transfer.received == Int64(server.sentBytes))
        #expect(transfer.received > 0)
    }

    /// Le budget agit pendant la réception : la réponse ne finit jamais, et une
    /// erreur trop lourde l'épuise comme une autre (Q14).
    @Test(arguments: [200, 500])
    func budgetStopsTheResponseOnItsWay(_ status: Int) async throws {
        let stub = StubServer()
        stub.respondWithoutEnding(status: status, body: Data(repeating: UInt8(ascii: " "), count: 200))

        await #expect(throws: CatalogTransfer.Exceeded.self) {
            try await make(stub).songCount(inLibrary: library, for: account, metering: CatalogTransfer(budget: 100))
        }
    }

    private static func artists(_ count: Int) -> Data {
        let rows = (0..<count).map { #"{"id": "a\#($0)", "library_id": "lib", "name": "Artiste \#($0)"}"# }
        return Data("[\(rows.joined(separator: ","))]".utf8)
    }

    private func make(_ server: LoopbackServer) -> CatalogClient {
        make(server.address, URLSession(configuration: .ephemeral))
    }

    @Test func readsTheEventsAfterTheCursor() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(#"{"events": [], "next_cursor": 9, "has_more": false}"#.utf8))

        let page = try await make(stub).events(inLibrary: library, after: 9, limit: 500, for: account)

        #expect(page == LibraryEventsPage(events: [], nextCursor: 9, hasMore: false))
        let request = try #require(stub.served.first)
        #expect(request.url?.path() == "/api/v2/libraries/\(library)/events")
        #expect(request.url?.query() == "after=9&limit=500")
        #expect(request.allowsMeteredNetworks)
    }

    /// Un curseur que le flux a oublié : la relève y lit un relevé à refaire.
    @Test func forgottenCursorIsAConflict() async throws {
        let stub = StubServer()
        stub.respond(status: 409, body: Data(#"{"code": "conflict"}"#.utf8))

        await #expect(throws: ServerError.operationConflict) {
            try await make(stub).events(inLibrary: library, after: 1, limit: 500, for: account)
        }
    }

    @Test func looksRecordsUp() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("""
            {"tracks": [], "albums": [], "artists": [{"id": "a1", "library_id": "\(library)", "name": "NAYEON"}]}
            """.utf8))

        let records = try await make(stub).records(CatalogRecordIDs(songs: ["s1"], artists: ["a1"]), for: account)

        #expect(records.artists.map(\.name) == ["NAYEON"])
        let request = try #require(stub.served.first)
        #expect(request.method == "POST")
        #expect(request.url?.path() == "/api/v2/catalog/lookup")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = try JSONDecoder().decode([String: [String]].self, from: #require(request.body))
        #expect(body == ["tracks": ["s1"], "albums": [], "artists": ["a1"]])
    }

    /// Un relais qui renvoie ailleurs n'est pas une liste vide : la copie
    /// serait vidée par lui.
    @Test func redirectIsNotAnEmptyCatalog() async throws {
        let stub = StubServer()
        stub.respond(status: 302, body: Data("[]".utf8))

        await #expect(throws: ServerError.redirected) { try await make(stub).libraries(for: account, metering: nil) }
    }

    /// La tâche a le compteur pour seul délégué : c'est à lui de refuser.
    @Test func redirectIsNotFollowed() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("[]".utf8))
        stub.redirect(path: "/api/v2/libraries", to: URL(string: "https://relay.example.com/login")!)

        await #expect(throws: ServerError.redirected) {
            try await make(stub).libraries(for: account, metering: nil)
        }

        #expect(stub.served.isEmpty)
    }

    @Test func anotherAccountAsksNothing() async throws {
        let stub = StubServer()
        let other = CatalogAccount(server: address.origin, username: "mina")

        await #expect(throws: CancellationError.self) { try await make(stub).libraries(for: other, metering: nil) }
        #expect(stub.served.isEmpty)
    }

    /// Un réseau simplement absent reste une erreur de réseau.
    @Test func plainNetworkErrorIsNotAMeteredRefusal() {
        #expect(!CatalogClient.isMeteredRefusal(URLError(.notConnectedToInternet)))
        // `NSURLErrorNetworkUnavailableReasonKey` : 0 cellulaire coupé, 1 cher,
        // 2 données réduites.
        for (reason, expected) in [(0, false), (1, true), (2, true)] {
            let error = URLError(
                .notConnectedToInternet,
                userInfo: [NSURLErrorNetworkUnavailableReasonKey: reason],
            )
            #expect(CatalogClient.isMeteredRefusal(error) == expected, "raison \(reason)")
        }
    }

    private func make(_ stub: StubServer) -> CatalogClient { make(address, stub.session) }

    private func make(_ address: ServerAddress, _ session: URLSession) -> CatalogClient {
        let now = Date(timeIntervalSince1970: 0)
        let connection = ServerConnection(
            storage: InMemorySessionStorage(StoredConnection(
                address: address,
                session: ServerSession(
                    accessToken: "wfa_stocke",
                    refreshToken: "wfr_stocke",
                    expiresAt: Date(timeIntervalSince1970: 10_000),
                    deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!,
                    userId: UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!,
                    username: "listener",
                ),
            )),
            signOutMarker: InMemorySignOutMarker(),
            now: { now },
            makeClient: { AuthClient(server: $0, session: session, now: { now }) },
        )
        connection.restore()
        return CatalogClient(connection: connection, session: session)
    }
}
