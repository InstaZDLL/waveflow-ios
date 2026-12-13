import Foundation
import Testing
@testable import WaveFlow

/// « Se déconnecter et effacer ses données » (D8 bis) : l'effacement ne
/// dépend pas de la réponse du serveur à la déconnexion.
///
/// - Note: exclue du harnais Linux — `ServerConnection` passe par CryptoKit,
///   et la révocation par l'interception d'`URLProtocol` (`StubServer`).
///
/// La limite de temps fait d'une attente qui ne finit pas un échec nommé :
/// c'est ainsi que tomberait un effacement qui attendrait le logout retenu.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AccountErasureTests {

    private let address = ServerAddress("https://music.example.com")!
    private let favorite = ServerEntity(.album, id: "6f1c1d2e-0000-4000-8000-000000000002")

    private var account: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    /// Le logout ne répond jamais : la session est déjà oubliée, les données
    /// du compte déjà effacées, et la révocation, partie, attend encore.
    @Test func erasesBeforeTheServerAnswersTheSignOut() async throws {
        let stub = StubServer()
        // Une réponse installée, sans quoi `StubServer` fait échouer la
        // requête aussitôt au lieu de la retenir.
        stub.respond(status: 204)
        stub.hold(path: "/api/v2/auth/logout")
        let connection = makeConnection(stub)
        connection.restore()
        let repository = InMemoryPersonalDataRepository()
        let personalData = PersonalDataStore(
            source: InMemoryPersonalDataSource(holder: account),
            repository: repository,
            retryPause: { _ in try await Task.sleep(for: .seconds(1_000_000)) },
        )
        personalData.update(account: account)
        await settle(personalData)
        try #require(personalData.toggleFavorite(favorite, as: account))
        try #require(try repository.load(account.storageKey) != .empty)

        let (request, erasure) = await AccountErasure.signOutErasingData(
            of: account,
            connection: connection,
            personalData: personalData,
        )

        #expect(erasure == .erased)
        #expect(request == AccountErasure.Request(account: account, openings: 1))
        #expect(try repository.load(account.storageKey) == .empty)
        #expect(connection.isConnected == false)
        #expect(personalData.state == .signedOut)
        // La révocation est bien partie, après l'effacement.
        try await stub.requestReceived()
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/logout"])
        stub.releaseHeld()
    }

    // MARK: - Fixtures

    private func settle(_ store: PersonalDataStore) async {
        while store.refreshTask != nil || store.flushTask != nil {
            await store.refreshTask?.value
            await store.flushTask?.value
        }
    }

    private func makeConnection(_ stub: StubServer) -> ServerConnection {
        let session = stub.session
        return ServerConnection(
            storage: InMemorySessionStorage(StoredConnection(
                address: address,
                session: ServerSession(
                    accessToken: "wfa_stocke",
                    refreshToken: "wfr_stocke",
                    expiresAt: Date(timeIntervalSince1970: 10_000),
                    deviceId: UUID(),
                    userId: UUID(),
                    username: "listener",
                ),
            )),
            signOutMarker: InMemorySignOutMarker(),
            now: { Date(timeIntervalSince1970: 0) },
            makeClient: { AuthClient(server: $0, session: session, now: { Date(timeIntervalSince1970: 0) }) },
        )
    }
}
