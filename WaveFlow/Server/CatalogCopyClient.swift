import Foundation

/// Les lectures de la copie du catalogue, par le client du catalogue et ses
/// règles de session, comme la synchronisation (`SyncClient.swift`).
///
/// Aucune ne suit de redirection, et un renouvellement de session qui échoue
/// n'y passe pas pour une réponse de la route : un `404` ou un `409` y décident
/// du sort d'une copie.
///
/// Une lecture comptée (`CatalogTransfer`) compte ce qui passe sur le réseau,
/// compressé (`ResponseMeter`). Sous un budget, la réponse se borne en revanche
/// à ses octets décompressés, les seuls visibles en route : elle s'arrête donc
/// plus tôt qu'il ne faudrait, et jamais trop tard.
///
/// Les corps se décodent hors du fil principal : un relevé complet en lit des
/// dizaines de 500 lignes à la suite.
extension CatalogClient: CatalogCopySource {

    func libraries(for account: CatalogAccount, metering transfer: CatalogTransfer?) async throws -> [RemoteLibrary] {
        let (body, _) = try await body("GET", "libraries", for: account, metering: transfer)
        return try await Self.decoded { try JSONDecoder().decode([LibraryPayload].self, from: body).map(\.library) }
    }

    func songCount(
        inLibrary id: String,
        for account: CatalogAccount,
        metering transfer: CatalogTransfer?,
    ) async throws -> Int {
        let path = "libraries/\(try Self.segment(id))/folders"
        let (body, _) = try await body("GET", path, for: account, metering: transfer)
        return try await Self.decoded { try JSONDecoder().decode(LibraryFoldersPayload.self, from: body).songCount }
    }

    func page(
        of list: CatalogList,
        inLibrary id: String?,
        offset: Int,
        limit: Int,
        for account: CatalogAccount,
        metering transfer: CatalogTransfer?,
    ) async throws -> CatalogRecordsPage {
        let path = switch list {
        case .songs: "songs"
        case .albums: "albums"
        case .artists: "artists"
        }
        let library = id.map { [URLQueryItem(name: "library_id", value: $0)] } ?? []
        let (body, received) = try await body(
            "GET",
            path,
            query: library + [
                URLQueryItem(name: "offset", value: String(offset)),
                URLQueryItem(name: "limit", value: String(limit)),
            ],
            for: account,
            refusesMeteredNetworks: transfer == nil,
            metering: transfer,
        )
        return try await Self.decoded { try CatalogListPayload.page(of: list, in: body, received: received) }
    }

    func events(
        inLibrary id: String,
        after cursor: Int64,
        limit: Int,
        for account: CatalogAccount,
    ) async throws -> LibraryEventsPage {
        let (body, _) = try await body(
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
        let (body, _) = try await body("POST", "catalog/lookup", sending: request, for: account)
        return try await Self.decoded { try JSONDecoder().decode(CatalogLookupPayload.self, from: body).records }
    }

    /// Le corps, et ce qu'il a pesé sur le réseau.
    private func body(
        _ method: String,
        _ path: String,
        query: [URLQueryItem] = [],
        sending sent: Data? = nil,
        for account: CatalogAccount,
        refusesMeteredNetworks: Bool = false,
        metering transfer: CatalogTransfer? = nil,
    ) async throws -> (Data, received: Int64) {
        guard session(heldBy: account) != nil else { throw CancellationError() }
        let meter = ResponseMeter()
        defer { transfer?.add(meter.received) }
        do {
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
                    maxResponseBytes: transfer?.remaining.map { Int($0) },
                    refusesMeteredNetworks: refusesMeteredNetworks,
                    meter: meter,
                ),
            )
            return (raw.data, meter.lastReceived)
        } catch is OutgoingRequest.ResponseTooLarge {
            throw CatalogTransfer.Exceeded()
        }
    }

    @concurrent
    private nonisolated static func decoded<Value: Sendable>(
        _ decode: @Sendable () throws -> Value,
    ) async throws -> Value {
        try decode()
    }
}
