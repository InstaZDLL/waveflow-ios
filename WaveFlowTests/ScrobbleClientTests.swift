import Foundation
import Testing
@testable import WaveFlow

/// Les écoutes et le signal « en cours d'écoute » par le client du catalogue,
/// contre un serveur simulé : la route, les corps, l'identifiant d'opération,
/// et les règles de session — une redirection jamais suivie, un signal
/// jamais rejoué.
///
/// - Note: exclue du harnais Linux — elle passe par l'interception
///   d'`URLProtocol` et par `ServerConnection` (CryptoKit).
@Suite(.timeLimit(.minutes(1)))
struct ScrobbleClientTests {

    private let address = ServerAddress("https://music.example.com")!
    private let trackID = "11111111-2222-4333-8444-555555555555"
    private let operationID = UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-8E9FA0B1C2D3")!

    private var account: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    private func scrobble(_ account: CatalogAccount? = nil) -> PendingScrobble {
        PendingScrobble(
            operationID: operationID,
            account: account ?? self.account,
            trackID: trackID,
            playedAt: Date(timeIntervalSince1970: 1_700_000_000.5),
        )
    }

    // MARK: - Écoutes

    /// N6 : l'identifiant d'opération dans son en-tête, et `played_at` en
    /// millisecondes.
    @Test func submitsTheListenWithItsOperation() async throws {
        let stub = StubServer()
        stub.respond(status: 204)

        try await make(stub).submit(scrobble())

        let request = try #require(stub.served.first)
        #expect(request.method == "POST")
        #expect(request.url?.path() == "/api/v2/scrobbles")
        #expect(request.headers["X-WaveFlow-Operation-Id"] == "0a1b2c3d-4e5f-4a6b-8c7d-8e9fa0b1c2d3")
        #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = try #require(request.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["track_id"] as? String == trackID)
        #expect(json["submission"] as? Bool == true)
        #expect((json["played_at"] as? NSNumber)?.int64Value == 1_700_000_000_500)
    }

    /// N8 : une redirection n'est pas suivie, et l'écoute n'est pas remise.
    @Test func redirectedListenIsNotFollowed() async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/scrobbles", to: URL(string: "https://ailleurs.example.com/connexion")!)
        stub.respond(status: 204)

        await #expect(throws: ServerError.redirected) {
            try await make(stub).submit(scrobble())
        }
        #expect(stub.served.isEmpty)
    }

    /// N3 : rien ne part sous un autre compte que celui de l'écoute.
    @Test func sendsNothingForAnotherAccount() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let other = CatalogAccount(server: address.origin, username: "bea")

        await #expect(throws: CancellationError.self) {
            try await make(stub).submit(scrobble(other))
        }
        #expect(stub.served.isEmpty)
    }

    /// Seul le 404 du serveur, avec son code `not_found`, dit que la piste a
    /// disparu ; celui d'un relais, sans ce code, n'est pas pris pour lui.
    @Test(arguments: [
        (Data(#"{"code":"not_found","message":"Resource not found"}"#.utf8), ServerError.notFound),
        (Data(), ServerError.unexpected(status: 404, code: nil)),
        (Data("<html>Introuvable</html>".utf8), ServerError.unexpected(status: 404, code: nil)),
    ])
    func takesOnlyTheServerNotFoundForAMissingTrack(body: Data, expected: ServerError) async throws {
        let stub = StubServer()
        stub.respond(status: 404, body: body)

        await #expect(throws: expected) {
            try await make(stub).submit(scrobble())
        }
    }

    // MARK: - Vérification de la piste

    /// La page de la piste, sous la session : `200` lisible, la piste est là ;
    /// le 404 du serveur, elle a disparu.
    @Test func checksTheTrackOnItsPage() async throws {
        let stub = StubServer()
        let path = "/api/v2/tracks/\(CatalogJSON.songID)"
        stub.respond(status: 200, body: Data(CatalogJSON.song.utf8))
        let client = make(stub)

        #expect(try await client.trackPresence(trackID: CatalogJSON.songID, for: account) == .present)
        #expect(stub.served.map { $0.method } == ["GET"])
        #expect(stub.served.map { $0.url?.path() } == [path])

        stub.respond(status: 404, body: Data(#"{"code":"not_found","message":"Resource not found"}"#.utf8))
        #expect(try await client.trackPresence(trackID: CatalogJSON.songID, for: account) == .gone)
    }

    /// Ce qui ne tranche pas est levé, jamais pris pour une piste disparue :
    /// un 404 sans le code du serveur, une page qui n'est pas une piste.
    @Test(arguments: [
        (404, Data()),
        (404, Data("<html>Introuvable</html>".utf8)),
        (200, Data("<html>Connexion</html>".utf8)),
    ])
    func raisesWhatDoesNotSettleTheTrack(status: Int, body: Data) async throws {
        let stub = StubServer()
        stub.respond(status: status, body: body)

        await #expect(throws: (any Error).self) {
            _ = try await make(stub).trackPresence(trackID: CatalogJSON.songID, for: account)
        }
    }

    /// Une redirection n'est pas suivie, même pour cette lecture : sa réponse
    /// déciderait de l'abandon d'une écoute.
    @Test func doesNotFollowARedirectedCheck() async throws {
        let stub = StubServer()
        stub.redirect(
            path: "/api/v2/tracks/\(CatalogJSON.songID)",
            to: URL(string: "https://ailleurs.example.com/connexion")!,
        )
        stub.respond(status: 404, body: Data(#"{"code":"not_found"}"#.utf8))

        await #expect(throws: ServerError.redirected) {
            _ = try await make(stub).trackPresence(trackID: CatalogJSON.songID, for: account)
        }
        #expect(stub.served.isEmpty)
    }

    /// Jamais sous un autre compte que celui de l'écoute — pas même le
    /// renouvellement d'un jeton échu, qui appartient à la session d'un autre.
    @Test func checksNothingForAnotherAccountNorRenews() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data(CatalogJSON.song.utf8))
        let other = CatalogAccount(server: address.origin, username: "bea")

        await #expect(throws: CancellationError.self) {
            _ = try await make(stub, expiresAt: .distantPast).trackPresence(trackID: CatalogJSON.songID, for: other)
        }
        #expect(stub.served.isEmpty)
    }

    /// Un renouvellement qui échoue sans refus n'est pas une réponse de la
    /// route : l'écoute n'est pas partie (N8).
    @Test func listenWhoseSessionCannotBeRenewedIsNotSent() async throws {
        let stub = StubServer()
        stub.respond(status: 500)

        await #expect(throws: SessionUnavailable.self) {
            try await make(stub, expiresAt: .distantPast).submit(scrobble())
        }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"])
    }

    /// N8 : un 401 renouvelle et rejoue, avec le même identifiant
    /// d'opération.
    @Test func refusedListenIsRenewedAndReplayedOnce() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case (_, "Bearer wfa_abc"): (204, Data())
            default: (401, Data())
            }
        }

        try await make(stub).submit(scrobble())

        let listens = stub.served.filter { $0.url?.path() == "/api/v2/scrobbles" }
        #expect(listens.count == 2)
        #expect(Set(listens.map { $0.headers["X-WaveFlow-Operation-Id"] }) == ["0a1b2c3d-4e5f-4a6b-8c7d-8e9fa0b1c2d3"])
    }

    // MARK: - En cours d'écoute

    /// N14 : ni date, ni identifiant d'opération.
    @Test func announcesWithoutDateNorOperation() async throws {
        let stub = StubServer()
        stub.respond(status: 204)

        try await make(stub).announceNowPlaying(trackID: trackID, for: account)

        let request = try #require(stub.served.first)
        #expect(request.method == "POST")
        #expect(request.url?.path() == "/api/v2/scrobbles")
        #expect(request.headers["X-WaveFlow-Operation-Id"] == nil)
        let body = try #require(request.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["track_id"] as? String == trackID)
        #expect(json["submission"] as? Bool == false)
        #expect(json["played_at"] == nil)
    }

    /// N16 : un 401 n'est ni renouvelé ni rejoué.
    @Test func refusedAnnouncementIsNotReplayed() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/auth/refresh" ? (200, Self.tokens) : (401, Data())
        }

        await #expect(throws: ServerError.unauthorized) {
            try await make(stub).announceNowPlaying(trackID: trackID, for: account)
        }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/scrobbles"])
    }

    /// N15 : sous un autre compte, rien ne part — pas même le renouvellement
    /// d'un jeton échu, qui appartient à la session d'un autre.
    @Test func announcesNothingForAnotherAccountNorRenews() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let other = CatalogAccount(server: address.origin, username: "bea")

        await #expect(throws: CancellationError.self) {
            try await make(stub, expiresAt: .distantPast).announceNowPlaying(trackID: trackID, for: other)
        }
        #expect(stub.served.isEmpty)
    }

    /// N16 : une redirection n'est pas suivie non plus.
    @Test func redirectedAnnouncementIsNotFollowed() async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/scrobbles", to: URL(string: "https://ailleurs.example.com/connexion")!)
        stub.respond(status: 204)

        await #expect(throws: ServerError.redirected) {
            try await make(stub).announceNowPlaying(trackID: trackID, for: account)
        }
        #expect(stub.served.isEmpty)
    }

    // MARK: - Outils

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

    private func make(_ stub: StubServer, expiresAt: Date = Date(timeIntervalSince1970: 10_000)) -> CatalogClient {
        let session = stub.session
        let now = Date(timeIntervalSince1970: 0)
        let stored = StoredConnection(
            address: address,
            session: ServerSession(
                accessToken: "wfa_stocke",
                refreshToken: "wfr_stocke",
                expiresAt: expiresAt,
                deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!,
                userId: UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!,
                username: "listener",
            ),
        )
        let connection = ServerConnection(
            storage: InMemorySessionStorage(stored),
            signOutMarker: InMemorySignOutMarker(),
            now: { now },
            makeClient: { AuthClient(server: $0, session: session, now: { now }) },
        )
        connection.restore()
        return CatalogClient(connection: connection, session: session)
    }
}
