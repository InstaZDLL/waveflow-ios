import Foundation

/// Les appels d'authentification d'un serveur WaveFlow.
///
/// Sans état : il ne garde pas la session qu'il rend. C'est au niveau
/// au-dessus de décider où elle vit et quand la rafraîchir — ici on ne fait
/// que parler au serveur.
///
/// Aucun de ces appels ne suit une redirection, comme sur Android : un `307`
/// ou un `308` renverrait le corps tel quel à l'adresse désignée, un autre
/// hôte peut-être (mesuré sous iOS 26.5 et 27.2), et la page d'arrivée d'un
/// relais répondrait à la place du serveur — son 401 ferait oublier une
/// session que personne n'a refusée.
nonisolated struct AuthClient: Sendable {

    /// Ce que l'application déclare être. Il n'existe ni registre de clients ni
    /// secret côté serveur : l'identifiant sert à retrouver le grant, et la
    /// redirection à ramener le code dans l'application qui l'a demandé.
    static let clientId = "app.waveflow.ios"

    /// Schéma en nom de domaine inversé, ce que le serveur accepte pour un
    /// client natif — un mot seul serait revendicable par une autre
    /// application. C'est aussi ce que `ASWebAuthenticationSession` intercepte,
    /// sans avoir à le déclarer dans `Info.plist`.
    static let redirectURI = "\(clientId)://auth"

    /// Le schéma seul, que `ASWebAuthenticationSession` intercepte.
    static let callbackScheme = clientId

    let server: ServerAddress
    let session: URLSession
    let now: @Sendable () -> Date

    init(
        server: ServerAddress,
        session: URLSession = .shared,
        now: @escaping @Sendable () -> Date = { Date() },
    ) {
        self.server = server
        self.session = session
        self.now = now
    }

    /// Demande au serveur s'il se joint, avant d'ouvrir le navigateur.
    ///
    /// Rend la main dès qu'une réponse HTTP arrive, **quel que soit son
    /// statut** : un serveur sans cette route, ou un relais qui la redirige,
    /// se joint quand même, et c'est l'échange qui dira ce qui ne va pas. Seule
    /// une erreur d'`URLSession` remonte : le refus d'App Transport Security,
    /// une panne de réseau, l'accès au réseau local refusé.
    ///
    /// `/health` est publique et sans effet (`src/api/probes.rs` du serveur) :
    /// rien n'y part qui identifie qui que ce soit, pas même un cookie. La
    /// réponse ne vient jamais d'un cache, qui ne prouverait rien, et son corps
    /// ne se lit pas.
    func reach() async throws {
        var request = URLRequest(url: server.root("health"))
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.httpShouldHandleCookies = false
        // Court : quelqu'un attend devant l'écran. Le délai du système est
        // d'une minute, ce que prendrait une adresse IP où rien ne répond.
        request.timeoutInterval = 10
        let (body, _) = try await session.bytes(for: request, delegate: RedirectRefusal.shared)
        body.task.cancel()
    }

    /// L'adresse à ouvrir dans le navigateur système.
    ///
    /// Sous `/authorize` et non `/api/v2` : c'est une page de l'interface
    /// embarquée, pas un appel d'API.
    func authorizationURL(for pkce: PKCE, deviceName: String) -> URL {
        var components = URLComponents(url: server.root("authorize"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: Self.clientId),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: pkce.state),
            URLQueryItem(name: "device_name", value: deviceName),
        ]
        return components.url!
    }

    /// Lit le code et l'état rapportés par la redirection.
    ///
    /// L'état est comparé ici plutôt que chez l'appelant : c'est la seule
    /// vérification qui distingue une réponse à notre demande d'une réponse
    /// fabriquée, et la laisser facultative reviendrait à ne pas l'avoir.
    static func authorizationCode(from callback: URL, matching pkce: PKCE) -> String? {
        guard let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems,
              let state = items.first(where: { $0.name == "state" })?.value,
              state == pkce.state,
              let code = items.first(where: { $0.name == "code" })?.value?.nonBlank
        else { return nil }

        return code
    }

    /// Échange le code contre une session.
    ///
    /// Un code expire au bout de dix minutes et **est consommé par la première
    /// requête, y compris ratée** : en cas d'échec, il faut relancer
    /// l'autorisation, jamais rejouer le même code.
    ///
    /// Une redirection lève `ServerError.redirected` : le code et son
    /// vérificateur suffisent à ouvrir la session, et ne vont qu'au serveur.
    func exchange(code: String, with pkce: PKCE) async throws -> ServerSession {
        try await post(server.api("oauth/token"), body: [
            "code": code,
            "code_verifier": pkce.verifier,
            "client_id": Self.clientId,
            "redirect_uri": Self.redirectURI,
        ])
    }

    /// Rafraîchit la session.
    ///
    /// Le jeton rendu remplace l'ancien : le serveur le fait tourner, et
    /// rejouer un jeton déjà échangé ne mène nulle part.
    ///
    /// Une redirection lève `ServerError.redirected`, et le jeton ne part pas
    /// ailleurs. Ce n'est pas un refus : la session reste.
    func refresh(_ session: ServerSession) async throws -> ServerSession {
        try await post(server.api("auth/refresh"), body: ["refresh_token": session.refreshToken])
    }

    /// Révoque la session courante.
    ///
    /// Un échec n'est pas remonté : l'appelant efface la session de toute
    /// façon, et lui faire garder des jetons parce que le serveur n'a pas
    /// répondu serait le contraire de ce qu'il a demandé.
    ///
    /// Une redirection n'est pas suivie, et s'ignore comme un échec. Le jeton
    /// n'y serait pas livré : `URLSession` retire `Authorization` de la
    /// requête redirigée, même vers la même origine (mesuré sous iOS 26.5 et
    /// 27.2). Mais elle ne révoquerait donc rien non plus, et l'autre hôte n'a
    /// pas à apprendre la déconnexion.
    func logout(_ session: ServerSession) async {
        var request = URLRequest(url: server.api("auth/logout"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        _ = try? await self.session.data(for: request, delegate: RedirectRefusal.shared)
    }

    private func post(_ url: URL, body: [String: String]) async throws -> ServerSession {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request, delegate: RedirectRefusal.shared)
        // Avant le statut, comme `CatalogClient` : le 401 d'une page d'arrivée
        // n'est pas celui du serveur.
        if RedirectRefusal.caught(response, to: request) { throw ServerError.redirected }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0

        if let error = ServerError.from(status: status, body: data) { throw error }

        return try JSONDecoder().decode(AuthTokensPayload.self, from: data).session(receivedAt: now())
    }
}
