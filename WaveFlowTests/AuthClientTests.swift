import Foundation
import Testing
@testable import WaveFlow

/// Les appels d'authentification, contre un serveur simulé.
///
/// - Note: exclue du harnais Linux : elle intercepte les requêtes par
///   `URLProtocol`, dont le comportement diffère hors plateformes Apple.
///
/// La limite de temps fait d'une requête attendue qui ne vient pas un échec
/// nommé, au lieu d'un hôte de test pendu : elle annule le test, et
/// `StubServer.requestReceived` l'écoute.
@Suite(.timeLimit(.minutes(1)))
struct AuthClientTests {

    private let server = ServerAddress("https://music.example.com")!
    private let pkce = PKCE(verifier: "un-verificateur", state: "un-etat")

    // MARK: - La vérification du serveur

    /// Quelqu'un attend devant l'écran : dix secondes, pas la minute du
    /// système. Et une réponse tirée d'un cache ne dirait rien du serveur.
    @Test func checksTheServerQuicklyAndNeverFromACache() async throws {
        let stub = StubServer()
        stub.respond(status: 200)

        try await client(stub).reach()

        let check = try #require(stub.served.first)
        #expect(check.timeout == 10)
        #expect(check.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData)
    }

    /// Les en-têtes suffisent à savoir que le serveur se joint : un corps qui
    /// n'en finit pas ne retient ni l'appelant ni la requête.
    @Test func reachesAServerWhoseAnswerNeverEnds() async throws {
        let stub = StubServer()
        stub.respondWithoutEnding(status: 200, body: Data("{".utf8))

        try await client(stub).reach()
        try await stub.requestStopped()
    }

    // MARK: - L'adresse d'autorisation

    @Test func opensTheEmbeddedAuthorizePageOutsideTheAPI() throws {
        let url = client().authorizationURL(for: pkce, deviceName: "iPhone de Nayeon")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))

        #expect(components.path == "/authorize")

        let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
        #expect(query["client_id"] == "app.waveflow.ios")
        #expect(query["redirect_uri"] == "app.waveflow.ios://auth")
        #expect(query["code_challenge"] == pkce.challenge)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["state"] == "un-etat")
        #expect(query["device_name"] == "iPhone de Nayeon")

        // Le vérificateur ne sort pas de l'application : c'est tout ce qui
        // sépare un code intercepté d'une session ouverte.
        #expect(url.absoluteString.contains(pkce.verifier) == false)
    }

    // MARK: - Le retour de la redirection

    @Test func readsTheCodeFromTheCallback() {
        let callback = URL(string: "app.waveflow.ios://auth?code=un-code&state=un-etat")!

        #expect(AuthClient.authorizationCode(from: callback, matching: pkce) == "un-code")
    }

    /// Un état qui ne correspond pas désigne une réponse qu'on n'a pas
    /// demandée. Le code qui l'accompagne ne vaut rien.
    @Test func refusesACallbackWhoseStateDoesNotMatch() {
        let callback = URL(string: "app.waveflow.ios://auth?code=un-code&state=autre-chose")!

        #expect(AuthClient.authorizationCode(from: callback, matching: pkce) == nil)
    }

    @Test(arguments: [
        "app.waveflow.ios://auth?state=un-etat",
        "app.waveflow.ios://auth?code=&state=un-etat",
        "app.waveflow.ios://auth?code=un-code",
        "app.waveflow.ios://auth?error=access_denied&state=un-etat",
    ])
    func refusesACallbackWithoutAUsableCode(_ raw: String) {
        #expect(AuthClient.authorizationCode(from: URL(string: raw)!, matching: pkce) == nil)
    }

    // MARK: - L'échange

    @Test func exchangesTheCodeAndDatesTheExpiry() async throws {
        let received = Date(timeIntervalSince1970: 1_000)
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)

        let session = try await client(stub, now: received).exchange(code: "un-code", with: pkce)

        // Les vérifications de la requête sont ici, pas dans le gestionnaire :
        // là-bas, une requête jamais émise n'y ferait échouer personne — elles
        // ne seraient tout simplement pas atteintes.
        let request = try #require(stub.served.first)
        #expect(request.url?.path == "/api/v2/oauth/token")
        #expect(request.method == "POST")

        let sent = try JSONDecoder().decode([String: String].self, from: #require(request.body))
        #expect(sent["code"] == "un-code")
        #expect(sent["code_verifier"] == "un-verificateur")
        #expect(sent["client_id"] == "app.waveflow.ios")
        #expect(sent["redirect_uri"] == "app.waveflow.ios://auth")

        #expect(session.accessToken == "wfa_abc")
        #expect(session.refreshToken == "wfr_def")
        #expect(session.username == "listener")
        #expect(session.deviceId == UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8"))
        // Une durée relative devient une date à la réception : stockée telle
        // quelle, elle ne voudrait plus rien dire au démarrage suivant.
        #expect(session.expiresAt == received.addingTimeInterval(900))
    }

    /// Le gestionnaire du serveur simulé doit pouvoir lire le corps qu'il
    /// reçoit : `URLProtocol` ne laisse qu'un flux, déjà consommé au moment où
    /// il est appelé, et il n'y trouverait rien sans rien pour l'en avertir.
    @Test func handsTheRequestBodyToTheStubHandler() async throws {
        let stub = StubServer()
        stub.respond { request in
            guard let body = request.httpBody,
                  let sent = try? JSONDecoder().decode([String: String].self, from: body),
                  sent["refresh_token"] == "wfr_attendu"
            else { return (400, Data()) }

            return (200, Self.tokens)
        }

        let refreshed = try await client(stub).refresh(session(refreshToken: "wfr_attendu"))

        #expect(refreshed.accessToken == "wfa_abc")
    }

    @Test func rejectsTheExchangeWithTheServersOwnError() async throws {
        let stub = StubServer()
        stub.respond(status: 401, body: Data(#"{"code":"unauthorized","message":"non"}"#.utf8))

        await #expect(throws: ServerError.unauthorized) {
            try await client(stub).exchange(code: "code-consomme", with: pkce)
        }
    }

    // MARK: - Le rafraîchissement

    @Test func sendsTheRefreshTokenAndReplacesThePair() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)

        let refreshed = try await client(stub).refresh(session(refreshToken: "wfr_ancien"))

        let request = try #require(stub.served.first)
        #expect(request.url?.path == "/api/v2/auth/refresh")

        let sent = try JSONDecoder().decode([String: String].self, from: #require(request.body))
        #expect(sent["refresh_token"] == "wfr_ancien")

        // Le serveur fait tourner le jeton : celui d'avant ne resservira pas.
        #expect(refreshed.refreshToken == "wfr_def")
        #expect(refreshed.accessToken == "wfa_abc")
    }

    // MARK: - La déconnexion

    /// L'appelant efface la session quoi qu'il arrive ; lui faire garder des
    /// jetons parce que le serveur n'a pas répondu serait le contraire de ce
    /// qu'il a demandé.
    @Test func logsOutWithoutReportingAFailure() async throws {
        let stub = StubServer()
        stub.respond(status: 503)

        await client(stub).logout(session(accessToken: "wfa_courant"))

        let request = try #require(stub.served.first)
        #expect(request.url?.path == "/api/v2/auth/logout")
        #expect(request.headers["Authorization"] == "Bearer wfa_courant")
    }

    // MARK: - Les redirections

    /// Un 307 ou un 308 renverrait le code et son vérificateur à l'adresse
    /// désignée ; un 302 ferait lire la page d'arrivée comme une session. Ici
    /// l'autre origine rendrait de vrais jetons : rien ne doit l'atteindre.
    @Test(arguments: [302, 307, 308])
    func redirectedExchangeIsNotFollowed(_ status: Int) async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/oauth/token", to: elsewhere, status: status)
        stub.respond(status: 200, body: Self.tokens)

        await #expect(throws: ServerError.redirected) {
            try await client(stub).exchange(code: "un-code", with: pkce)
        }
        #expect(stub.served.isEmpty)
    }

    /// Le jeton de rafraîchissement, de même.
    @Test(arguments: [302, 307, 308])
    func redirectedRefreshIsNotFollowed(_ status: Int) async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/auth/refresh", to: elsewhere, status: status)
        stub.respond(status: 200, body: Self.tokens)

        await #expect(throws: ServerError.redirected) {
            try await client(stub).refresh(session())
        }
        #expect(stub.served.isEmpty)
    }

    /// Rien ne le remonte, mais l'autre origine n'apprend pas la déconnexion.
    @Test(arguments: [302, 307, 308])
    func redirectedLogoutIsNotFollowed(_ status: Int) async {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/auth/logout", to: elsewhere, status: status)
        stub.respond(status: 204)

        await client(stub).logout(session())

        #expect(stub.served.isEmpty)
    }

    // MARK: - Fixtures

    private let elsewhere = URL(string: "https://ailleurs.example.com/connexion")!

    // `nonisolated` : lue depuis les réponses du serveur simulé, qui sont des
    // closures `@Sendable` hors du main actor.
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

    private func client(
        _ stub: StubServer = StubServer(),
        now: Date = Date(timeIntervalSince1970: 0),
    ) -> AuthClient {
        AuthClient(server: server, session: stub.session, now: { now })
    }

    private func session(accessToken: String = "wfa_x", refreshToken: String = "wfr_x") -> ServerSession {
        ServerSession(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date(timeIntervalSince1970: 900),
            deviceId: UUID(),
            userId: UUID(),
            username: "listener",
        )
    }
}
