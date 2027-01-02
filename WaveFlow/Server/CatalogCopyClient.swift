import Foundation

/// Les lectures de la copie du catalogue, par le client du catalogue et ses
/// règles de session, comme la synchronisation (`SyncClient.swift`).
///
/// Aucune ne suit de redirection, et un renouvellement de session qui échoue
/// n'y passe pas pour une réponse de la route : un `404` ou un `409` y décident
/// du sort d'une copie.
///
/// Les corps se décodent hors du fil principal : un relevé complet en lit des
/// dizaines de 500 lignes à la suite.
extension CatalogClient: CatalogCopySource {

    func libraries(for account: CatalogAccount) async throws -> [RemoteLibrary] {
        let body = try await body("GET", "libraries", for: account)
        return try await Self.decoded { try JSONDecoder().decode([LibraryPayload].self, from: body).map(\.library) }
    }

    func page(
        of list: CatalogList,
        inLibrary id: String,
        offset: Int,
        limit: Int,
        for account: CatalogAccount,
    ) async throws -> CatalogRecordsPage {
        let path = switch list {
        case .songs: "songs"
        case .albums: "albums"
        case .artists: "artists"
        }
        let body = try await body(
            "GET",
            path,
            query: [
                URLQueryItem(name: "library_id", value: id),
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(limit)),
            ],
            for: account,
            refusesMeteredNetworks: true,
        )
        return try await Self.decoded { try CatalogListPayload.page(of: list, in: body) }
    }

    func events(
        inLibrary id: String,
        after cursor: Int64,
        limit: Int,
        for account: CatalogAccount,
    ) async throws -> LibraryEventsPage {
        let body = try await body(
            "GET",
            "libraries/\(try Self.segment(id))/events",
            query: [
                URLQueryItem(name: "after", value: String(cursor)),
                URLQueryItem(name: "limit", value: String(limit)),
            ],
            for: account,
        )
        return try await Self.decoded { try JSONDecoder().decode(LibraryEventsPayload.self, from: body).page }
    }

    func records(_ ids: CatalogRecordIDs, for account: CatalogAccount) async throws -> CatalogRecords {
        let request = try JSONEncoder().encode(CatalogLookupBody(ids))
        let body = try await body("POST", "catalog/lookup", sending: request, for: account)
        return try await Self.decoded { try JSONDecoder().decode(CatalogLookupPayload.self, from: body).records }
    }

    private func body(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        sending sent: Data? = nil,
        for account: CatalogAccount,
        refusesMeteredNetworks: Bool = false,
    ) async throws -> Data {
        guard session(heldBy: account) != nil else { throw CancellationError() }
        let (raw, _): (RawBody, ServerAddress) = try await call(
            method,
            path,
            query: query,
            heldBy: account,
            request: OutgoingRequest(
                body: sent,
                separatesSessionFailures: true,
                requiresNamedNotFound: true,
                refusesRedirects: true,
                refusesMeteredNetworks: refusesMeteredNetworks,
            ),
        )
        return raw.data
    }

    @concurrent
    private nonisolated static func decoded<Value: Sendable>(
        _ decode: @Sendable () throws -> Value,
    ) async throws -> Value {
        try decode()
    }
}
