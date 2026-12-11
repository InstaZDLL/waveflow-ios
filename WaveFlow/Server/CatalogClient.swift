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
        let detail: AlbumDetailPayload = try await get("albums/\(try Self.segment(id))")
        return detail.detail
    }

    func artist(id: String) async throws -> RemoteArtistDetail {
        let detail: ArtistDetailPayload = try await get("artists/\(try Self.segment(id))")
        return detail.detail
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults {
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

    // MARK: - Requêtes

    /// Lit `path` avec une session valide, en réessayant une fois sur refus.
    ///
    /// `ServerConnection` rafraîchit déjà avant l'échéance, mais un jeton
    /// peut être révoqué avant elle : l'horloge le croit bon, le serveur
    /// répond 401. Le jeton refusé est alors périmé, la session renouvelée —
    /// un seul rafraîchissement quand plusieurs requêtes sont refusées
    /// ensemble, et chacune repart avec la session neuve — et la requête
    /// rejouée **une** fois. Un second refus remonte
    /// tel quel : la session est bel et bien fermée. Si c'est le
    /// rafraîchissement lui-même qui est refusé, `ServerConnection` oublie la
    /// connexion, comme pour tout autre appelant.
    private func get<Payload: Decodable>(_ path: String, query: [URLQueryItem] = []) async throws -> Payload {
        let first = try await connection.validConnection()
        do {
            return try await send(path, query: query, with: first)
        } catch ServerError.unauthorized {
            connection.expireAccessToken(first.session.accessToken)
            let renewed = try await connection.validConnection()
            // La requête a couru sans verrou : la connexion a pu passer à un
            // autre serveur ou à un autre compte entre-temps. Les identifiants
            // n'ont de sens que pour qui les a émis — rejouer ailleurs rendrait
            // un 404, ou pire la ressource d'un autre qui porterait le même.
            //
            // Une annulation et non un refus, comme dans `ServerConnection` :
            // personne n'a refusé la session, c'est l'état local qui est passé
            // à autre chose. L'écran ne doit pas dire « session refusée » à
            // qui vient de se connecter ailleurs.
            guard renewed.address == first.address, renewed.session.userId == first.session.userId else {
                throw CancellationError()
            }
            return try await send(path, query: query, with: renewed)
        }
    }

    private func send<Payload: Decodable>(
        _ path: String,
        query: [URLQueryItem],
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
        request.setValue("Bearer \(connection.session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError where error.code == .cancelled {
            // Une tâche annulée — l'écran est parti — n'est pas une panne de
            // réseau, et ne doit pas s'afficher comme telle.
            throw CancellationError()
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if let error = ServerError.from(status: status, body: data) { throw error }

        return try JSONDecoder().decode(Payload.self, from: data)
    }

    /// Un identifiant d'album ou d'artiste, sûr à poser dans le chemin.
    ///
    /// Le serveur n'en émet que des UUID. Tout autre chose ne désigne rien
    /// qu'il connaisse — et un `/` ou un `..` désignerait une autre route :
    /// c'est donc un absent, sans requête.
    private static func segment(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw ServerError.notFound }
        return id
    }

    private static func page(_ offset: Int, _ limit: Int) -> [URLQueryItem] {
        [URLQueryItem(name: "offset", value: String(offset)), URLQueryItem(name: "limit", value: String(limit))]
    }
}
