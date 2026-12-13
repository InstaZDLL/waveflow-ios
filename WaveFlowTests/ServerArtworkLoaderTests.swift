import Foundation
import Testing
@testable import WaveFlow

/// Le chargeur des pochettes du serveur, contre un serveur simulé : ce qu'il
/// demande, ce qu'il garde, et ce qu'il refuse de montrer.
///
/// - Note: exclue du harnais Linux — elle passe par l'interception
///   d'`URLProtocol`, par `ServerConnection` (CryptoKit) et par ImageIO.
///
/// La limite de temps fait d'une requête attendue qui ne vient pas un échec
/// nommé, au lieu d'un hôte de test pendu : elle annule le test, et
/// `StubServer.requestReceived` l'écoute.
@Suite(.timeLimit(.minutes(1)))
struct ServerArtworkLoaderTests {

    private let address = ServerAddress("https://music.example.com")!
    private let hash = "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"

    // MARK: - Requête

    /// Par empreinte, avec le jeton, et le fichier rendu est sur disque.
    @Test func downloadsTheArtworkByItsHashWithTheToken() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            let loader = make(stub, cache: cache)

            let file = try #require(await loader.file(for: hash))

            let request = try #require(stub.served.first)
            #expect(request.url?.path() == "/api/v2/artwork/\(hash)")
            #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
            #expect(try Data(contentsOf: file) == Self.png)
            #expect(file == cache.fileURL(hash: hash, server: address.origin))
        }
    }

    /// Pas d'empreinte, pas de requête : la pochette de secours, sans
    /// aller-retour pour un 404.
    @Test func sendsNothingWithoutAHash() async throws {
        try await withCache { cache in
            let stub = StubServer()
            let loader = make(stub, cache: cache)

            #expect(await loader.file(for: nil) == nil)
            #expect(await loader.file(for: "") == nil)
            #expect(stub.served.isEmpty)
        }
    }

    /// Une empreinte attendue sous un autre compte que le titulaire ne part
    /// pas : ni requête, ni disque. Sous le sien, elle se télécharge.
    @Test func sendsNothingForAnotherAccountThanTheHolder() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            let loader = make(stub, cache: cache)
            let other = CatalogAccount(server: address.origin, username: "autre")
            let otherServer = CatalogAccount(server: URL(string: "https://autre.example.com")!, username: "listener")

            #expect(await loader.file(for: hash, expecting: other) == nil)
            #expect(await loader.file(for: hash, expecting: otherServer) == nil)
            #expect(stub.served.isEmpty)

            let holder = CatalogAccount(server: address.origin, username: "listener")
            #expect(await loader.file(for: hash, expecting: holder) != nil)
            #expect(stub.served.count == 1)

            // Pochette sur disque : un autre compte attendu n'en reçoit pas
            // davantage, et rien ne repart.
            #expect(await loader.file(for: hash, expecting: other) == nil)
            #expect(await loader.file(for: hash, expecting: otherServer) == nil)
            #expect(stub.served.count == 1)
        }
    }

    /// Une empreinte venue de la réponse ne désigne jamais une autre route.
    @Test func sendsNothingForAHashThatWouldLeaveItsSegment() async throws {
        try await withCache { cache in
            let stub = StubServer()
            let loader = make(stub, cache: cache)

            #expect(await loader.file(for: "../albums") == nil)
            #expect(await loader.file(for: "a/b") == nil)
            #expect(stub.served.isEmpty)
        }
    }

    /// Une pochette déjà sur disque se relit sans requête, et dès la première
    /// image (`cachedFile`).
    @Test func readsTheCachedFileWithoutARequest() async throws {
        try await withCache { cache in
            let first = StubServer()
            first.respond(status: 200, body: Self.png)
            let downloaded = try #require(await make(first, cache: cache).file(for: hash))

            let second = StubServer()
            let loader = make(second, cache: cache)

            #expect(loader.cachedFile(for: hash) == downloaded)
            #expect(await loader.file(for: hash) == downloaded)
            #expect(second.served.isEmpty)
        }
    }

    /// Une tâche déjà annulée ne reçoit rien, pas même ce qui est sur disque :
    /// le lecteur s'en remet à ce `nil` pour ne pas poser la pochette d'un
    /// morceau qu'il a déjà quitté.
    @Test func handsNothingFromTheDiskToACancelledTask() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            let loader = make(stub, cache: cache)
            try #require(await loader.file(for: hash) != nil)

            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await loader.file(for: hash)
            }

            #expect(await outcome(cancelled) == .some(nil))
            #expect(stub.served.count == 1)
        }
    }

    // MARK: - Échecs silencieux

    /// Un 404, même avec un corps : rien n'est gardé ni rendu.
    @Test func keepsTheFallbackForAMissingArtwork() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 404, body: Self.png)

            #expect(await make(stub, cache: cache).file(for: hash) == nil)
            #expect(cache.existingFile(hash: hash, server: address.origin) == nil)
        }
    }

    /// Un corps qui n'est pas une image n'est pas gardé : relu, il serait
    /// refusé à chaque affichage.
    @Test func keepsNothingThatIsNotAnImage() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Data("<html>pas une image</html>".utf8))

            #expect(await make(stub, cache: cache).file(for: hash) == nil)
            #expect(cache.existingFile(hash: hash, server: address.origin) == nil)
        }
    }

    // MARK: - Refus de la session

    /// Un jeton révoqué avant son échéance : un renouvellement, une relance,
    /// et la pochette.
    @Test func renewsTheSessionOnceAndRetriesAfterARefusal() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond { request in
                switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
                case ("/api/v2/auth/refresh", _): (200, Self.tokens)
                case ("/api/v2/artwork/\(self.hash)", "Bearer wfa_abc"): (200, Self.png)
                default: (401, Data())
                }
            }
            let loader = make(stub, cache: cache)

            #expect(await loader.file(for: hash) != nil)
            #expect(stub.served.map { $0.url?.path() } == [
                "/api/v2/artwork/\(hash)", "/api/v2/auth/refresh", "/api/v2/artwork/\(hash)",
            ])
        }
    }

    /// Un second refus laisse la pochette de secours : relancer encore
    /// bouclerait.
    @Test func givesUpAfterASecondRefusal() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond { request in
                request.url?.path() == "/api/v2/auth/refresh" ? (200, Self.tokens) : (401, Data())
            }

            #expect(await make(stub, cache: cache).file(for: hash) == nil)
            #expect(stub.served.map { $0.url?.path() } == [
                "/api/v2/artwork/\(hash)", "/api/v2/auth/refresh", "/api/v2/artwork/\(hash)",
            ])
        }
    }

    // MARK: - Titulaire

    /// Même serveur, autre compte : la pochette demandée par l'ancien ne
    /// s'affiche pas chez le nouveau, même servie.
    @Test func doesNotHandTheOldAccountsArtworkToTheNewOne() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond { request in
                request.url?.path() == "/api/v2/oauth/token" ? (200, Self.otherAccountTokens()) : (200, Self.png)
            }
            stub.hold(path: "/api/v2/artwork/\(hash)")
            let connection = makeConnection(stub)
            let loader = ServerArtworkLoader(connection: connection, session: stub.session, cache: cache)

            let artwork = Task { await loader.file(for: hash) }
            try await stub.requestReceived()
            try await signIn(connection)
            try #require(connection.connection?.session.username == "autre")
            stub.releaseHeld()

            #expect(await outcome(artwork) == .some(nil))
        }
    }

    /// Une pochette qui arrive après la déconnexion n'a plus d'écran où
    /// s'afficher.
    @Test func dropsAnArtworkArrivingAfterSignOut() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            stub.hold(path: "/api/v2/artwork/\(hash)")
            let connection = makeConnection(stub)
            let loader = ServerArtworkLoader(connection: connection, session: stub.session, cache: cache)

            let artwork = Task { await loader.file(for: hash) }
            try await stub.requestReceived()
            await connection.signOut()
            stub.releaseHeld()

            #expect(await outcome(artwork) == .some(nil))
            // Écrite quand même, sous le dossier de son serveur — mais pas
            // rendue.
            #expect(cache.existingFile(hash: hash, server: address.origin) != nil)
        }
    }

    /// Une déconnexion passée après la vérification du téléchargement, mais
    /// avant que la demande reprenne : la pochette n'est pas rendue, même
    /// écrite sur disque.
    @Test func dropsAnArtworkWhenSignOutComesBetweenDownloadAndReturn() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            let connection = makeConnection(stub)
            let loader = ServerArtworkLoader(connection: connection, session: stub.session, cache: cache)
            loader.downloadReturned = { await connection.signOut() }

            #expect(await loader.file(for: hash) == nil)
            #expect(connection.connection == nil)
            #expect(cache.existingFile(hash: hash, server: address.origin) != nil)
        }
    }

    /// Le refus tardif adressé à l'ancien compte ne lance pas le
    /// rafraîchissement du nouveau, dont la session est ici à échéance.
    @Test func doesNotRenewTheNewAccountsSessionForALateRefusal() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond { request in
                switch request.url?.path() {
                case "/api/v2/oauth/token": (200, Self.otherAccountTokens(expiresIn: 10))
                case "/api/v2/auth/refresh": (503, Data())
                default: (401, Data())
                }
            }
            stub.hold(path: "/api/v2/artwork/\(hash)")
            let connection = makeConnection(stub)
            let loader = ServerArtworkLoader(connection: connection, session: stub.session, cache: cache)

            let artwork = Task { await loader.file(for: hash) }
            try await stub.requestReceived()
            try await signIn(connection)
            try #require(connection.connection?.session.username == "autre")
            stub.releaseHeld()

            #expect(await outcome(artwork) == .some(nil))
            #expect(stub.served.map { $0.url?.path() } == ["/api/v2/artwork/\(hash)", "/api/v2/oauth/token"])
        }
    }

    // MARK: - Partage

    /// Un album et ses pistes portent la même empreinte : un seul
    /// téléchargement pour toutes les lignes qui la montrent.
    @Test func downloadsOnceForTwoRowsWithTheSameHash() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            stub.hold(path: "/api/v2/artwork/\(hash)")
            let loader = make(stub, cache: cache)
            let waiters = WaiterCount(loader)

            let album = Task { await loader.file(for: hash) }
            try await stub.requestReceived()
            let track = Task { await loader.file(for: hash) }
            await waiters.reached(2)
            stub.releaseHeld()

            let files = [await outcome(album), await outcome(track)]
            #expect(files.allSatisfy { $0.flatMap { $0 } != nil })
            #expect(stub.served.count == 1)
        }
    }

    /// La dernière ligne partie, le téléchargement est abandonné — jusqu'à
    /// la requête, qu'`URLSession` arrête : la réponse est retenue, seule
    /// l'annulation du téléchargement peut l'arrêter.
    @Test func abandonsTheDownloadWhenEveryRowLeaves() async throws {
        try await withCache { cache in
            let stub = StubServer()
            stub.respond(status: 200, body: Self.png)
            stub.hold(path: "/api/v2/artwork/\(hash)")
            let loader = make(stub, cache: cache)

            let row = Task { await loader.file(for: hash) }
            try await stub.requestReceived()
            row.cancel()

            #expect(await outcome(row) == .some(nil))
            #expect(loader.downloadsInFlight == 0)
            try await stub.requestStopped()
            stub.releaseHeld()
        }
    }

    // MARK: - Fixtures

    /// Un PNG d'un pixel, lisible par ImageIO.
    private nonisolated static let png = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==")!

    /// Le même compte que celui de la connexion enregistrée : un
    /// renouvellement prolonge la session sans en changer le titulaire.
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

    private func stored() -> StoredConnection {
        StoredConnection(
            address: address,
            session: ServerSession(
                accessToken: "wfa_stocke",
                refreshToken: "wfr_stocke",
                expiresAt: Date(timeIntervalSince1970: 10_000),
                deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!,
                userId: UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!,
                username: "listener",
            ),
        )
    }

    /// Une connexion à l'instant zéro : rien ne se rafraîchit avant le
    /// premier refus.
    private func makeConnection(_ stub: StubServer) -> ServerConnection {
        let session = stub.session
        let now = Date(timeIntervalSince1970: 0)
        let connection = ServerConnection(
            storage: InMemorySessionStorage(stored()),
            signOutMarker: InMemorySignOutMarker(),
            now: { now },
            makeClient: { AuthClient(server: $0, session: session, now: { now }) },
        )
        connection.restore()
        return connection
    }

    private func make(_ stub: StubServer, cache: ArtworkDiskCache) -> ServerArtworkLoader {
        ServerArtworkLoader(connection: makeConnection(stub), session: stub.session, cache: cache)
    }

    /// Termine une connexion au même serveur, avec les jetons que rend le
    /// serveur simulé sur `/oauth/token`.
    private func signIn(_ connection: ServerConnection) async throws {
        let authorization = connection.beginSignIn(to: address, deviceName: "iPhone")
        let state = try #require(
            URLComponents(url: authorization, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value,
        )
        await connection.completeSignIn(callback: URL(string: "app.waveflow.ios://auth?code=un-code&state=\(state)")!)
        try #require(connection.connection?.address == address)
    }

    /// Un cache dans un dossier temporaire à lui, effacé après le test.
    private func withCache(_ body: (ArtworkDiskCache) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ServerArtworkLoaderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await body(ArtworkDiskCache(directory: directory))
    }
}

/// Les demandes qui attendent un téléchargement, signalées par le chargeur
/// lui-même — sans `Task.yield`, qui ne garantit pas qu'une seconde ligne a
/// rejoint la première. Relâché aussi par l'annulation de la limite de temps.
private final class WaiterCount {

    private var count = 0
    private var waiting: [(expected: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(_ loader: ServerArtworkLoader) {
        loader.downloadWaiterAdded = { [unowned self] in
            count += 1
            let ready = waiting.filter { $0.expected <= count }
            waiting.removeAll { $0.expected <= count }
            ready.forEach { $0.continuation.resume() }
        }
    }

    func reached(_ expected: Int) async {
        guard count < expected else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append((expected, $0)) }
        } onCancel: {
            Task { @MainActor in
                let all = self.waiting
                self.waiting = []
                all.forEach { $0.continuation.resume() }
            }
        }
    }
}

extension ServerArtworkLoader {

    /// Sans compte attendu : les tests d'ici éprouvent le reste du contrat.
    fileprivate func file(for hash: String?) async -> URL? {
        await file(for: hash, expecting: nil)
    }
}
