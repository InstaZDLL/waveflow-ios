import Foundation

/// Un serveur simulé, branché sous `URLSession`.
///
/// Chaque instance a son identité et sa `URLSession` : deux suites peuvent s'en
/// servir en parallèle sans se voir. C'est ce qui remplace la sérialisation —
/// un emplacement unique partagé obligeait les tests à passer chacun leur tour,
/// et laissait celui qui aurait oublié d'installer sa réponse s'exécuter contre
/// celle du précédent.
///
/// - Note: exclue du harnais Linux : elle intercepte les requêtes par
///   `URLProtocol`, dont le comportement diffère hors plateformes Apple.
nonisolated final class StubServer: @unchecked Sendable {

    /// L'en-tête qui rattache une requête à son serveur simulé.
    fileprivate static let header = "X-Stub-Server"

    /// Références faibles : un registre qui retient ses entrées empêcherait
    /// `deinit` de s'exécuter, donc l'entrée d'être retirée — chaque serveur
    /// simulé survivrait à son test, avec sa `URLSession` et ses requêtes.
    fileprivate nonisolated(unsafe) static var registry: [String: WeakStub] = [:]
    fileprivate static let registryLock = NSLock()

    private let id = UUID().uuidString
    private let lock = NSLock()
    private var handler: (@Sendable (URLRequest) -> (Int, Data))?
    private var failure: URLError.Code?
    private var requests: [ServedRequest] = []
    private var waiters: [(id: UUID, path: String?, continuation: CheckedContinuation<Void, Never>)] = []
    private var heldPath: String?
    private var redirects: [String: (status: Int, target: URL)] = [:]
    private var openHeaders: [String: String]?
    private var heldDeliveries: [@Sendable () -> Void] = []
    private var stops = 0
    private var stopWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []

    /// Les requêtes reçues, dans l'ordre.
    var served: [ServedRequest] { lock.withLock { requests } }

    /// Une session dont toutes les requêtes arrivent ici.
    let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServerProtocol.self]
        configuration.httpAdditionalHeaders = [Self.header: id]
        session = URLSession(configuration: configuration)

        Self.registryLock.withLock { Self.registry[id] = WeakStub(self) }
    }

    deinit {
        Self.registryLock.withLock { _ = Self.registry.removeValue(forKey: id) }
    }

    /// Installe la réponse à rendre. Sans elle, une requête échoue franchement
    /// plutôt que de tomber sur celle d'un autre test.
    func respond(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) {
        lock.withLock {
            self.handler = handler
            failure = nil
            openHeaders = nil
        }
    }

    /// Fait échouer chaque requête avec `code`, sans aucune réponse : un
    /// serveur qui ne se joint pas. Jusqu'au prochain [respond].
    func fail(_ code: URLError.Code) {
        lock.withLock { failure = code }
    }

    /// L'échec à rendre à la place d'une réponse.
    fileprivate var installedFailure: URLError.Code? { lock.withLock { failure } }

    /// Rend `status` et `body` à chaque requête.
    func respond(status: Int, body: Data = Data()) {
        respond { _ in (status, body) }
    }

    /// Rend `status`, `headers` et `body` à chaque requête, **sans jamais
    /// terminer la réponse** : d'autres octets restent attendus.
    ///
    /// Ce qu'il faut pour prouver qu'un client agit pendant la réception :
    /// celui qui attendrait la fin du corps ne répondrait jamais. Le test
    /// s'arrête alors à la limite de temps de sa suite, qui annule la requête.
    func respondWithoutEnding(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        lock.withLock {
            handler = { _ in (status, body) }
            openHeaders = headers
        }
    }

    /// Les en-têtes d'une réponse à laisser ouverte, `nil` si elle se termine.
    fileprivate var headersOfOpenResponse: [String: String]? { lock.withLock { openHeaders } }

    /// Redirige (`status`) les requêtes de `path` vers `target`, comme un
    /// relais qui renvoie vers sa page de connexion. Si `URLSession` suit, la
    /// requête redirigée revient ici, servie par la réponse installée ; si le
    /// délégué refuse, la tâche rend la redirection elle-même, avec
    /// son `status`. La requête d'origine n'est pas enregistrée — elle n'a pas
    /// atteint le serveur.
    ///
    /// La requête redirigée est celle qu'`URLSession` émet contre un vrai
    /// serveur (mesuré sous iOS 26.5 et 27.2) : sans `Authorization`, et, pour
    /// un `POST`, un `GET` sans corps après un 301, 302 ou 303, le même `POST`
    /// avec son corps après un 307 ou un 308. Les autres méthodes n'ont pas
    /// été mesurées : elles repartent telles quelles.
    func redirect(path: String, to target: URL, status: Int = 307) {
        lock.withLock { redirects[path] = (status, target) }
    }

    /// La redirection de `request`, si son chemin en a une.
    fileprivate func redirection(of request: URLRequest) -> (status: Int, target: URL)? {
        lock.withLock { request.url.flatMap { redirects[$0.path] } }
    }

    /// Retient la réponse aux requêtes de `path` jusqu'à [releaseHeld].
    ///
    /// Ce qu'il faut pour agir *pendant* un appel et non juste après : savoir
    /// que la requête est partie ne suffit pas si la réponse la suit aussitôt.
    /// Le chemin est nommé plutôt que tout retenu en bloc — le test qui se
    /// déconnecte pendant un rafraîchissement a besoin que la déconnexion,
    /// elle, passe.
    ///
    /// C'est la **livraison** qui est mise de côté, jamais le fil qui la
    /// porte. Bloquer celui d'`URLSession` fige la file que tous les tests
    /// réseau du processus partagent : la première version le faisait, et
    /// l'hôte de test entier expirait, y compris sur des suites qui ne
    /// touchaient à rien.
    func hold(path: String) {
        lock.withLock { heldPath = path }
    }

    func releaseHeld() {
        let deliveries = lock.withLock {
            defer {
                heldPath = nil
                heldDeliveries = []
            }
            return heldDeliveries
        }
        deliveries.forEach { $0() }
    }

    /// Attend qu'une requête soit parvenue jusqu'ici.
    ///
    /// Ce qu'il faut à un test qui veut agir *pendant* un appel : sans ce
    /// point de rendez-vous, il agirait peut-être avant que l'appel ait
    /// commencé, et vérifierait alors tout autre chose que ce qu'il annonce.
    /// Rend la main tout de suite si une requête est déjà arrivée.
    ///
    /// Avec `path`, attend une requête de ce chemin-là : ce qu'il faut quand
    /// celle à saisir n'est pas la première — le rafraîchissement qui suit un
    /// refus, par exemple.
    ///
    /// Lève `CancellationError` si la tâche est annulée avant. Aucun délai
    /// ici : c'est le `.timeLimit` des suites qui borne l'attente d'une
    /// requête qui ne vient pas, et il n'agit qu'en annulant le test — une
    /// attente qui ne l'écouterait pas laisserait l'hôte pendu au lieu
    /// d'échouer.
    func requestReceived(path: String? = nil) async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // L'annulation se lit sous le verrou : arrivée avant
                // l'inscription, son gestionnaire n'a rien trouvé à reprendre.
                let resumeNow = lock.withLock {
                    guard !Task.isCancelled, !requests.contains(where: { Self.matches($0, path) }) else { return true }
                    waiters.append((id, path, continuation))
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            waiter?.resume()
        }
        // Une requête arrivée en même temps que l'annulation ne change rien :
        // le test est arrêté.
        try Task.checkCancellation()
    }

    /// Attend qu'`URLSession` ait arrêté une requête (`stopLoading`).
    ///
    /// Ce qu'il faut pour prouver qu'une annulation a atteint le réseau, et
    /// pas seulement l'appelant : une requête retenue qu'on abandonne ne
    /// s'arrête que si la tâche qui la porte est annulée. `URLSession`
    /// arrête aussi une requête après sa réponse, et l'arrêt se compte par
    /// serveur simulé : à n'attendre que sur une requête dont la livraison
    /// est retenue, d'un serveur simulé dont aucune autre requête ne s'est
    /// arrêtée avant. Rend la main tout de suite si un arrêt a déjà eu lieu ;
    /// même contrat d'annulation que [requestReceived].
    func requestStopped() async throws {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let resumeNow = lock.withLock {
                    guard !Task.isCancelled, stops == 0 else { return true }
                    stopWaiters.append((id, continuation))
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                guard let index = stopWaiters.firstIndex(where: { $0.id == id }) else { return nil }
                return stopWaiters.remove(at: index).continuation
            }
            waiter?.resume()
        }
        try Task.checkCancellation()
    }

    /// Note l'arrêt d'une requête et réveille ceux qui l'attendaient.
    fileprivate func stopped() {
        let waiting = lock.withLock {
            stops += 1
            defer { stopWaiters = [] }
            return stopWaiters.map(\.continuation)
        }
        waiting.forEach { $0.resume() }
    }

    private static func matches(_ request: ServedRequest, _ path: String?) -> Bool {
        path == nil || request.url?.path == path
    }

    /// Sert `request` : la réponse part par `deliver`, tout de suite ou au
    /// prochain [releaseHeld]. Rend `false` si aucune réponse n'est installée.
    fileprivate func serve(
        _ request: URLRequest,
        deliver: @escaping @Sendable (Int, Data) -> Void,
    ) throws -> Bool {
        let body = try request.readBody()
        let served = ServedRequest(
            url: request.url,
            method: request.httpMethod,
            headers: request.allHTTPHeaderFields ?? [:],
            body: body,
            timeout: request.timeoutInterval,
            cachePolicy: request.cachePolicy,
            allowsMeteredNetworks: request.allowsExpensiveNetworkAccess || request.allowsConstrainedNetworkAccess,
        )

        // Enregistrée et signalée même sans réponse installée : sinon un test
        // qui aurait oublié la sienne resterait pendu sur [requestReceived]
        // jusqu'à expiration, au lieu d'échouer en montrant ce qu'il a reçu.
        let handler = lock.withLock { self.handler }
        guard let handler else {
            wake(with: served)
            return false
        }

        // Le corps est reposé dans la requête transmise : `URLProtocol` ne
        // laisse qu'un flux, qui vient d'être lu et ne se relit pas. Un
        // gestionnaire qui inspecterait `httpBody` n'y trouverait rien, sans
        // rien pour le lui dire.
        //
        // Le flux d'abord : poser `httpBody` alors qu'un flux est encore là ne
        // le remplace pas, et le gestionnaire relirait un flux épuisé.
        var forwarded = request
        forwarded.httpBodyStream = nil
        forwarded.httpBody = body

        let (status, response) = handler(forwarded)

        let isHeld = wake(with: served, path: request.url?.path) {
            deliver(status, response)
        }

        if !isHeld { deliver(status, response) }
        return true
    }

    /// Enregistre la requête, met la livraison de côté si `path` est retenu,
    /// puis réveille ceux qui l'attendaient — dans cet ordre : le test qui
    /// reprend s'attend à ce que la retenue soit déjà en place. Rend `true`
    /// si la livraison a été mise de côté.
    ///
    /// La retenue se décide dans la même section verrouillée que la mise de
    /// côté : lue avant, un [releaseHeld] passé entre les deux mettrait la
    /// livraison de côté après la libération, et plus rien ne la livrerait —
    /// le test resterait pendu.
    @discardableResult
    private func wake(
        with served: ServedRequest,
        path: String? = nil,
        deliver: (@Sendable () -> Void)? = nil,
    ) -> Bool {
        let (waiting, held) = lock.withLock {
            requests.append(served)
            let woken = waiters.filter { Self.matches(served, $0.path) }.map(\.continuation)
            waiters.removeAll { Self.matches(served, $0.path) }

            let held = deliver != nil && path != nil && heldPath == path
            if held, let deliver { heldDeliveries.append(deliver) }
            return (woken, held)
        }
        waiting.forEach { $0.resume() }

        return held
    }
}

/// Une requête interceptée, corps déjà lu.
///
/// `URLProtocol` vide `httpBody` et ne laisse qu'un flux, qui ne se lit qu'une
/// fois : le retenir dans la requête elle-même rendrait `nil` à qui la relit.
nonisolated struct ServedRequest: Sendable {
    let url: URL?
    let method: String?
    let headers: [String: String]
    let body: Data?
    let timeout: TimeInterval
    let cachePolicy: URLRequest.CachePolicy

    /// Vrai si la requête accepte un réseau facturé, ou en mode données
    /// réduites.
    let allowsMeteredNetworks: Bool
}

/// Un `Dictionary` ne sait pas tenir ses valeurs faiblement ; cette boîte, si.
fileprivate nonisolated final class WeakStub: @unchecked Sendable {
    weak var stub: StubServer?
    init(_ stub: StubServer) { self.stub = stub }
}

private nonisolated final class StubServerProtocol: URLProtocol, @unchecked Sendable {

    /// Une livraison retenue peut être lâchée après l'abandon de la requête —
    /// une annulation, par exemple. Rien à remettre à un client qui n'écoute
    /// plus.
    private let stopLock = NSLock()
    private var stopped = false
    fileprivate var isStopped: Bool { stopLock.withLock { stopped } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func stopLoading() {
        stopLock.withLock { stopped = true }
        stub?.stopped()
    }

    /// Le serveur simulé de cette requête, s'il vit encore.
    private var stub: StubServer? {
        request.value(forHTTPHeaderField: StubServer.header).flatMap { id in
            StubServer.registryLock.withLock { StubServer.registry[id]?.stub }
        }
    }

    override func startLoading() {
        let stub = self.stub

        if let stub, let (status, target) = stub.redirection(of: request), let url = request.url {
            var redirected = request
            redirected.url = target
            redirected.setValue(nil, forHTTPHeaderField: "Authorization")
            if request.httpMethod == "POST", (301...303).contains(status) {
                redirected.httpMethod = "GET"
                redirected.httpBodyStream = nil
                redirected.httpBody = nil
            }
            let response = HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": target.absoluteString],
            )!
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            // Livrée aussi, puis terminée : une redirection refusée par la
            // tâche rend cette réponse, et sans elle la tâche attendrait sans
            // fin. Suivie, elle est ignorée (mesuré).
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if let code = stub?.installedFailure {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }

        do {
            let url = request.url!
            let openHeaders = stub?.headersOfOpenResponse
            let deliver: @Sendable (Int, Data) -> Void = { [weak self] status, body in
                guard let self, !self.isStopped else { return }

                let response = HTTPURLResponse(
                    url: url,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"].merging(openHeaders ?? [:]) { $1 },
                )!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: body)
                if openHeaders == nil { self.client?.urlProtocolDidFinishLoading(self) }
            }

            guard let stub, try stub.serve(request, deliver: deliver) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
                return
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

private nonisolated extension URLRequest {

    /// Le corps de la requête, où qu'il soit.
    ///
    /// Une lecture négative est une panne du flux, pas une fin : la confondre
    /// avec `0` rendrait un corps tronqué, et l'appelant verrait un échec de
    /// décodage à la place de la cause.
    func readBody() throws -> Data? {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return nil }

        stream.open()
        defer { stream.close() }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        // Lire jusqu'à zéro, sans consulter `hasBytesAvailable` : celui-ci
        // n'est pas une fin de flux mais une indication, fausse tant que la
        // première lecture n'a pas eu lieu sur certains flux. S'y fier rendait
        // un corps vide qui passait pour un corps.
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read < 0 { throw stream.streamError ?? URLError(.cannotParseResponse) }
            if read == 0 { return data }
            data.append(buffer, count: read)
        }
    }
}
