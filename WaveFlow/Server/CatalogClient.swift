import Foundation

/// Le catalogue d'un serveur WaveFlow, lu par `/api/v2`.
///
/// Sans état : il ne garde ni page ni cache — c'est l'affaire de
/// [CatalogPaging] et de l'écran — et lit sa session dans `ServerConnection`
/// à chaque appel, pour ne jamais en présenter une que la connexion aurait
/// remplacée.
///
/// Aucun `library_id` n'est envoyé : le serveur rend alors tout ce que le
/// compte peut voir, toutes bibliothèques confondues, comme Android.
final class CatalogClient: CatalogSource {

    private let connection: ServerConnection
    private let session: URLSession

    init(connection: ServerConnection, session: URLSession = .shared) {
        self.connection = connection
        self.session = session
    }

    // MARK: - CatalogSource

    func albums(offset: Int, limit: Int) async throws -> [RemoteAlbum] {
        let page: [AlbumPayload] = try await get("albums", query: Self.page(offset, limit))
        return page.map(\.album)
    }

    func artists(offset: Int, limit: Int) async throws -> [RemoteArtist] {
        let page: [ArtistPayload] = try await get("artists", query: Self.page(offset, limit))
        return page.map(\.artist)
    }

    func album(id: String) async throws -> RemoteAlbumDetail {
        try Task.checkCancellation()
        let detail: AlbumDetailPayload = try await get("albums/\(try Self.segment(id))")
        return detail.detail
    }

    func artist(id: String) async throws -> RemoteArtistDetail {
        try Task.checkCancellation()
        let detail: ArtistDetailPayload = try await get("artists/\(try Self.segment(id))")
        return detail.detail
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults {
        // Avant le retour anticipé : une tâche annulée lève `CancellationError`
        // même quand il n'y a rien à demander — comme `album` et `artist`
        // devant un identifiant qui ne désigne rien.
        try Task.checkCancellation()
        // Le serveur rend trois listes vides pour un `q` blanc : l'appel ne
        // servirait à rien, et effacer le champ de recherche ne doit rien
        // coûter.
        guard query.nonBlank != nil else { return .empty }
        let results: SearchPayload = try await get(
            "search",
            query: [URLQueryItem(name: "q", value: query)] + Self.page(offset, limit),
        )
        return results.results
    }

    func streamTicket(trackID: String, for account: CatalogAccount) async throws -> StreamTicket {
        try Task.checkCancellation()
        // Avant toute requête : une file lancée sous un autre compte — ou
        // avant une déconnexion — n'a plus de ticket à demander, et l'envoyer
        // sous la session du compte courant serait parler pour lui.
        guard let current = connection.connection, Self.holds(current, account) else {
            throw CancellationError()
        }
        let path = "tracks/\(try Self.segment(trackID))/stream-ticket"
        let (ticket, address): (StreamTicketPayload, ServerAddress) = try await call(
            "POST",
            path,
            heldBy: account,
        )
        // L'origine de la session qui a demandé, pas celle du moment : la
        // garde du titulaire les a déjà confondues, mais le ticket n'a de
        // sens que sur le serveur qui l'a scellé.
        return try ticket.ticket(origin: address.origin)
    }

    func card(of entity: ServerEntity, for account: CatalogAccount) async throws -> RemoteCard {
        try Task.checkCancellation()
        // Avant toute requête, comme le ticket de flux : l'identifiant d'un
        // favori du compte A n'a rien à apprendre au serveur du compte B.
        guard let current = connection.connection, Self.holds(current, account) else {
            throw CancellationError()
        }
        let id = try Self.segment(entity.id)
        // Un renouvellement de session en échec sans refus (404, 500, réseau)
        // se sépare de la réponse de la route : son 404 ferait sinon tenir la
        // fiche pour absente, et la pastille masquerait la ligne jusqu'à la
        // fin de la session. `SessionUnavailable` est un échec qu'on réessaie.
        let request = OutgoingRequest(separatesSessionFailures: true)
        // Les corps des pages sont lus tels quels — la piste, l'album ou
        // l'artiste aplatis à côté du reste —, et seule l'entité est gardée :
        // la fiche d'un album n'a que faire de ses pistes.
        switch entity.kind {
        case .track:
            let (song, _): (SongPayload, ServerAddress) = try await call("GET", "tracks/\(id)", heldBy: account, request: request)
            return .track(song.song)
        case .album:
            let (album, _): (AlbumPayload, ServerAddress) = try await call("GET", "albums/\(id)", heldBy: account, request: request)
            return .album(album.album)
        case .artist:
            let (artist, _): (ArtistPayload, ServerAddress) = try await call("GET", "artists/\(id)", heldBy: account, request: request)
            return .artist(artist.artist)
        }
    }

    // MARK: - Requêtes

    /// Lit `path` avec une session valide, en réessayant une fois sur refus.
    ///
    /// La requête court sans verrou : la connexion a pu passer à un autre
    /// serveur ou à un autre compte — ou se fermer — pendant qu'elle courait.
    /// Ce qu'elle rapporte alors appartient à l'ancien titulaire : ni ses
    /// données ni son erreur n'ont à atteindre l'écran du nouveau, qui
    /// afficherait les albums d'un autre ou « session refusée » à qui vient de
    /// se connecter. Quelle que soit l'issue, elle devient donc une
    /// annulation — personne n'a rien refusé, c'est l'état local qui est
    /// passé à autre chose. Seuls l'adresse et le compte comptent : un
    /// rafraîchissement du même compte renouvelle les jetons sans rien
    /// changer à ce que la réponse désigne.
    ///
    /// Une exception : le renouvellement de la session de la requête refusé
    /// pour de bon. `ServerConnection` oublie alors la connexion — elle a donc
    /// changé —, mais c'est elle qui est refusée, et `.unauthorized` remonte.
    private func get<Payload: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Payload {
        try await call("GET", path, query: query).payload
    }

    /// [get(_:query:)] pour toute méthode, avec l'adresse du serveur qui a
    /// répondu — celle qu'un ticket de flux relatif complète.
    ///
    /// - Parameter account: quand il est donné, la requête ne part que sous
    ///   lui : une session d'un autre compte lève `CancellationError` sans
    ///   rien envoyer.
    /// - Parameter request: le corps et les en-têtes d'une écriture, et ce
    ///   qui doit passer juste avant chaque envoi (`SyncClient.swift`).
    ///
    /// Interne plutôt que privée : la synchronisation (`SyncClient.swift`)
    /// passe par elle, pour suivre les mêmes règles de session sans les
    /// recopier.
    func call<Payload: Decodable>(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        heldBy account: CatalogAccount? = nil,
        request: OutgoingRequest = OutgoingRequest(),
    ) async throws -> (payload: Payload, address: ServerAddress) {
        do {
            let answer: (payload: Payload, address: ServerAddress) = try await read(
                method,
                path,
                query: query,
                heldBy: account,
                request: request,
            )
            // Une tâche annulée lève `CancellationError`, même si la réponse
            // est arrivée : l'écran qui l'attendait est parti, et le contrat
            // de `CatalogSource` ne lui laisse pas de données. Garde non
            // éprouvée : avant la réponse, `URLSession` change déjà
            // l'annulation en `URLError.cancelled` ; seul reste l'instant
            // entre la réponse et ce retour, sans suspension qu'un test
            // puisse viser.
            try Task.checkCancellation()
            return answer
        } catch {
            // L'attente d'un rafraîchissement partagé ne s'interrompt pas — il
            // sert aussi les autres requêtes, et le délai du réseau la borne.
            // Mais une tâche annulée pendant cette attente — l'écran est parti
            // — n'a pas à rapporter son échec comme le sien.
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func read<Payload: Decodable>(
        _ method: String,
        _ path: String,
        query: [URLQueryItem],
        heldBy account: CatalogAccount?,
        request: OutgoingRequest,
    ) async throws -> (payload: Payload, address: ServerAddress) {
        let first = try await obtainConnection(for: request)
        // `validConnection()` a pu attendre un rafraîchissement : la session
        // qu'il rend est relue ici, juste avant l'envoi. Garde défensive,
        // qu'aucun test ne peut atteindre : la génération de
        // `ServerConnection` fait déjà échouer un rafraîchissement dont le
        // titulaire change, et la vérification d'avant l'appel couvre le
        // reste.
        if let account, !Self.holds(first, account) { throw CancellationError() }
        let payload: Payload
        do {
            payload = try await sendRenewing(method, path, query: query, request: request, from: first)
        } catch is SessionRefused {
            // La connexion a bien changé — `ServerConnection` vient de
            // l'oublier —, mais c'est cette session-là que le serveur refuse :
            // un vrai refus, que l'écran doit pouvoir dire.
            throw ServerError.unauthorized
        } catch {
            try ensureHeld(by: first)
            throw error
        }
        try ensureHeld(by: first)
        return (payload, first.address)
    }

    /// Envoie la requête, et la rejoue **une** fois si le serveur refuse le
    /// jeton.
    ///
    /// `ServerConnection` rafraîchit déjà avant l'échéance, mais un jeton
    /// peut être révoqué avant elle : l'horloge le croit bon, le serveur
    /// répond 401. Le jeton refusé est alors périmé, la session renouvelée —
    /// un seul rafraîchissement quand plusieurs requêtes sont refusées
    /// ensemble, et chacune repart avec la session neuve — et la requête
    /// rejouée. Un second refus remonte tel quel : la session est bel et bien
    /// fermée. Si c'est le rafraîchissement lui-même qui est refusé,
    /// `ServerConnection` oublie la connexion, comme pour tout autre appelant.
    private func sendRenewing<Payload: Decodable>(
        _ method: String,
        _ path: String,
        query: [URLQueryItem],
        request: OutgoingRequest,
        from first: StoredConnection,
    ) async throws -> Payload {
        do {
            return try await send(method, path, query: query, request: request, with: first)
        } catch ServerError.unauthorized where request.replaysAfterRefusal {
            // Un refus tardif, arrivé sous un autre compte ou après une
            // déconnexion, ne porte que sur la session d'avant : renouveler
            // maintenant lancerait le rafraîchissement du nouveau compte — ou
            // en rejoindrait un, avec son échec — pour une requête qui ne le
            // concerne pas.
            try ensureHeld(by: first)
            connection.expireAccessToken(first.session.accessToken)
            let renewed: StoredConnection
            do {
                renewed = try await obtainConnection(for: request)
            } catch ServerError.unauthorized {
                // Après la garde ci-dessus, ce refus ne peut porter que sur la
                // session de `first` : celui d'un rafraîchissement lancé pour
                // une connexion déjà remplacée lève une annulation.
                throw SessionRefused()
            }
            // Les identifiants n'ont de sens que pour qui les a émis : rejouer
            // ailleurs rendrait un 404, ou pire la ressource d'un autre qui
            // porterait le même. La génération de `ServerConnection` l'exclut
            // déjà — tout changement de titulaire pendant le renouvellement
            // le fait échouer —, mais l'envoi n'a pas à en dépendre : garde
            // défensive, qu'aucun test ne peut atteindre.
            guard Self.sameHolder(renewed, first) else { throw CancellationError() }
            return try await send(method, path, query: query, request: request, with: renewed)
        }
    }

    /// La connexion valide, le jeton renouvelé s'il le faut.
    ///
    /// Pour une requête qui le demande (`separatesSessionFailures` : une
    /// écriture, la fiche d'un favori), un échec du renouvellement autre qu'un refus
    /// (`unauthorized`) ou qu'une connexion qui a changé (`CancellationError`)
    /// devient [SessionUnavailable] : la requête n'est pas partie, et le 404
    /// ou le 500 de `auth/refresh` n'est pas une réponse de la route visée.
    /// Les autres reçoivent l'échec tel quel.
    private func obtainConnection(for request: OutgoingRequest) async throws -> StoredConnection {
        do {
            return try await connection.validConnection()
        } catch let error where request.separatesSessionFailures
            && !(error is CancellationError) && error as? ServerError != .unauthorized {
            throw SessionUnavailable(underlying: error)
        }
    }

    /// Lève `CancellationError` si la connexion n'est plus au titulaire de
    /// `first` — autre serveur, autre compte, ou plus de connexion du tout.
    private func ensureHeld(by first: StoredConnection) throws {
        guard let current = connection.connection, Self.sameHolder(current, first) else {
            throw CancellationError()
        }
    }

    /// Le renouvellement de la session de la requête refusé pour de bon.
    private nonisolated struct SessionRefused: Error {}

    private static func sameHolder(_ lhs: StoredConnection, _ rhs: StoredConnection) -> Bool {
        lhs.address == rhs.address && lhs.session.userId == rhs.session.userId
    }

    /// La session de la connexion si elle est celle de `account`, `nil`
    /// sinon — autre serveur, autre compte, ou plus de connexion du tout.
    func session(heldBy account: CatalogAccount) -> ServerSession? {
        guard let current = connection.connection, Self.holds(current, account) else { return nil }
        return current.session
    }

    /// La connexion est-elle celle de `account` ? Les mêmes champs que ceux
    /// dont `RootView` tire le compte du catalogue.
    private static func holds(_ connection: StoredConnection, _ account: CatalogAccount) -> Bool {
        connection.address.origin == account.server && connection.session.username == account.username
    }

    private func send<Payload: Decodable>(
        _ method: String,
        _ path: String,
        query: [URLQueryItem],
        request outgoing: OutgoingRequest,
        with connection: StoredConnection,
    ) async throws -> Payload {
        // `api(_:)` pose `/api/v2` une fois : l'adresse enregistrée est
        // l'origine, jamais l'API.
        var components = URLComponents(url: connection.address.api(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query
            // `URLComponents` laisse le `+` tel quel dans une requête, où le
            // serveur le lit comme une espace : chercher « C++ » chercherait
            // « C  ».
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }

        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue("Bearer \(connection.session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in outgoing.headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if let body = outgoing.body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        // Juste avant l'envoi, la session obtenue : rien ne part si l'appelant
        // a changé d'avis — une écriture retirée de sa file entre-temps.
        guard outgoing.beforeSending() else { throw OutgoingRequest.Withdrawn() }
        let refusesRedirects = method != "GET" || outgoing.refusesRedirects

        let delegate = refusesRedirects ? RedirectRefusal.shared : nil

        // `nil` : le corps passe la limite de la requête, et n'a pas été gardé.
        let received: Data?
        let response: URLResponse
        do {
            // Une écriture ne suit jamais une redirection : un 307 renverrait
            // son corps et son identifiant d'opération à l'adresse désignée,
            // un autre hôte peut-être. Le 3xx revient tel quel. Une lecture
            // qui le demande non plus (`refusesRedirects`).
            if let limit = outgoing.maxResponseBytes {
                (received, response) = try await Self.receive(request, upTo: limit, by: session, delegate: delegate)
            } else {
                (received, response) = try await session.data(for: request, delegate: delegate)
            }
        } catch let error as URLError where error.code == .cancelled {
            // Une tâche annulée — l'écran est parti — n'est pas une panne de
            // réseau, et ne doit pas s'afficher comme telle.
            throw CancellationError()
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Un refus au corps trop gros reste ce refus : son statut suffit à le
        // dire — le 401 se rejoue, le 429 n'est pas une absence —, et seul son
        // code est perdu.
        let data = received ?? Data()

        // Une écriture redirigée — par un relais vers sa page de connexion —
        // n'est pas remise, et une lecture qui refuse les redirections n'en
        // lit pas la page : le 3xx refusé plus haut, ou, si une redirection
        // a malgré tout été suivie, une réponse venue d'une autre adresse.
        // Lu avant le statut : le 404 ou le 401 d'une page d'arrivée n'est
        // pas celui de l'API, et ferait abandonner l'écriture ou renouveler
        // une session que personne n'a refusée.
        if refusesRedirects, (300..<400).contains(status) || !Self.answeredFrom(request, response) {
            throw ServerError.redirected
        }

        if let error = ServerError.from(status: status, body: data) {
            let code = ServerError.code(in: data)
            if error == .notFound, outgoing.requiresNamedNotFound, code != "not_found" {
                throw ServerError.unexpected(status: status, code: code)
            }
            throw error
        }
        guard received != nil else { throw OutgoingRequest.ResponseTooLarge() }

        if Payload.self == NoContent.self, let none = NoContent() as? Payload {
            // Le serveur rend 204 à chaque écriture et à l'accusé, rejeu
            // compris. Un autre 2xx — la page qu'un relais sert à l'adresse
            // même de l'écriture, sans la transmettre — n'est pas une remise.
            guard status == 204 else { throw ServerError.unexpected(status: status, code: nil) }
            return none
        }
        return try JSONDecoder().decode(Payload.self, from: data)
    }

    /// La réponse à `request`, son corps limité à `limit` octets : `nil` à sa
    /// place s'il les passe, le transfert arrêté aussitôt.
    ///
    /// `data(for:)` ne rend la main qu'une fois tout reçu : borner ensuite ne
    /// protégerait de rien. La longueur annoncée évite de lire ce qui sera
    /// refusé, mais ne fait pas foi — absente d'une réponse compressée,
    /// mensongère chez un serveur hostile — : ce sont les octets reçus, déjà
    /// décompressés, qui comptent.
    ///
    /// Hors du fil de l'appelant (`@concurrent`) : `AsyncBytes` se lit octet
    /// par octet, et deux millions de tours n'ont rien à faire sur le main
    /// actor. Les `cancel()` disent l'arrêt plutôt que de s'en remettre à la
    /// disparition d'`AsyncBytes`, qui arrête aussi le transfert (mesuré) sans
    /// que rien ne le documente ; garde non éprouvée, donc.
    @concurrent
    private nonisolated static func receive(
        _ request: URLRequest,
        upTo limit: Int,
        by session: URLSession,
        delegate: (any URLSessionTaskDelegate)?,
    ) async throws -> (Data?, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            return (nil, response)
        }
        // Un tableau plutôt qu'un `Data`, dont l'ajout octet par octet coûte
        // plus cher.
        var body: [UInt8] = []
        for try await byte in bytes {
            guard body.count < limit else {
                bytes.task.cancel()
                return (nil, response)
            }
            body.append(byte)
        }
        return (Data(body), response)
    }

    /// La réponse vient-elle de l'adresse demandée ? À l'écriture près
    /// (`isSameEndpoint`) : le système peut réécrire une adresse sans l'avoir
    /// quittée. Une réponse sans adresse n'est pas reconnue.
    private static func answeredFrom(_ request: URLRequest, _ response: URLResponse) -> Bool {
        guard let asked = request.url, let answered = response.url else { return false }
        return answered.isSameEndpoint(as: asked)
    }

    /// Un identifiant d'album, d'artiste ou de morceau, sûr à poser dans le
    /// chemin.
    ///
    /// Le serveur n'en émet que des UUID. Tout autre chose ne désigne rien
    /// qu'il connaisse — et un `/` ou un `..` désignerait une autre route :
    /// c'est donc un absent, sans requête.
    static func segment(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw ServerError.notFound }
        return id
    }

    private static func page(_ offset: Int, _ limit: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "limit", value: String(limit))]
    }
}

/// Refuse de suivre une redirection : la tâche rend le 3xx lui-même.
///
/// La variante à gestionnaire de fin plutôt que la variante `async` : sous
/// les réglages du projet, le pont Objective-C de cette dernière fait planter
/// le compilateur (Xcode 27, mesuré).
private nonisolated final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {

    static let shared = RedirectRefusal()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void,
    ) {
        completionHandler(nil)
    }
}
