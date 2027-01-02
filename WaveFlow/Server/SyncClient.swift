import Foundation

/// La synchronisation des données personnelles (RFC-003), par le client du
/// catalogue.
///
/// Une extension plutôt qu'un second client : les règles de la session sont
/// les mêmes et ne se recopient pas — une lecture de la connexion, un 401
/// qui périme le jeton, le renouvelle et rejoue **une** fois, une réponse
/// arrivée sous un autre titulaire ou après une déconnexion levée en
/// `CancellationError`, jamais rangée chez le nouveau. Chaque appel ne part
/// que sous le compte donné (`heldBy`), comme le ticket de flux.
///
/// Formes vérifiées dans le code du serveur (`src/api/sync/mod.rs`,
/// `src/storage/sync/mod.rs`, `src/api/favorites.rs`, `src/api/bookmarks.rs`,
/// `src/services/model/personal.rs`), pas seulement dans sa doc.
extension CatalogClient: PersonalDataSource {

    func snapshot(for account: CatalogAccount) async throws -> SyncSnapshot {
        try guarded(account)
        let (payload, _): (SnapshotPayload, ServerAddress) = try await call("GET", "sync/snapshot", heldBy: account)
        return payload.snapshot
    }

    func changes(after cursor: Int64, limit: Int, for account: CatalogAccount) async throws -> SyncChangesPage {
        try guarded(account)
        let (payload, _): (ChangesPayload, ServerAddress) = try await call(
            "GET",
            "sync/changes",
            query: [
                URLQueryItem(name: "after", value: String(cursor)),
                URLQueryItem(name: "limit", value: String(limit)),
            ],
            heldBy: account,
        )
        return payload.page
    }

    func playlist(id: String, for account: CatalogAccount) async throws -> ServerPlaylistDetail {
        try guarded(account)
        let (payload, _): (PlaylistPayload, ServerAddress) = try await call(
            "GET",
            "playlists/\(try Self.segment(id))",
            heldBy: account,
            // Un 404 retire la playlist de l'appareil : il doit venir du
            // serveur, pas d'un relais ni d'`auth/refresh` — ni d'un autre
            // chemin où une redirection mènerait, que le serveur dit absent
            // du même code.
            request: OutgoingRequest(
                separatesSessionFailures: true,
                requiresNamedNotFound: true,
                refusesRedirects: true,
            ),
        )
        // La réponse d'une autre playlist se rangerait à sa place, et celle
        // demandée resterait telle qu'avant, son changement passé. Casse
        // comprise : la liste se range sous l'identifiant rendu, les titres sous
        // celui demandé, et le serveur écrit les deux de même.
        guard payload.id == id else {
            throw ServerError.unexpected(status: 200, code: nil)
        }
        return payload.detail
    }

    func acknowledge(cursor: Int64, for account: CatalogAccount, beforeSending: () -> Bool) async throws {
        // L'appareil de la session du compte, celle qui enverra : `heldBy` le
        // garantit. Le serveur refuse (422) un appareil qui n'est pas au
        // compte, et l'accusé ne part qu'au mieux (D13).
        let deviceID = try guarded(account).deviceId
        let body = try JSONEncoder().encode(AckPayload(deviceId: deviceID, cursor: cursor))
        do {
            try await withoutActuallyEscaping(beforeSending) { beforeSending in
                let _: (NoContent, ServerAddress) = try await call(
                    "PUT",
                    "sync/ack",
                    heldBy: account,
                    request: OutgoingRequest(body: body, beforeSending: beforeSending),
                )
            }
        } catch is OutgoingRequest.Withdrawn {
            // Retiré par l'appelant : rien n'est parti.
        }
    }

    func playQueueRevision(for account: CatalogAccount) async throws -> Int64? {
        try guarded(account)
        let (payload, _): (PlayQueueRevisionPayload?, ServerAddress) = try await call(
            "GET",
            "queue",
            heldBy: account,
            // Les échecs se lisent comme ceux de l'envoi qui suit : une session
            // indisponible ou un relais ne comptent pas d'essai (PL31).
            request: OutgoingRequest(separatesSessionFailures: true, refusesRedirects: true),
        )
        guard let payload else { return 0 }
        return payload.revision
    }

    func deliver(
        _ write: PersonalWrite,
        operationID: UUID,
        for account: CatalogAccount,
        beforeSending: () -> Bool,
    ) async throws -> WriteDelivery {
        try guarded(account)
        let request = write.request
        do {
            return try await withoutActuallyEscaping(beforeSending) { beforeSending in
                // Sans `X-WaveFlow-Device-Id` (D22) : un appareil révoqué ferait
                // répondre 422 à toutes les écritures, pour toujours.
                let outgoing = OutgoingRequest(
                    body: request.body.map { Data($0.utf8) },
                    headers: ["X-WaveFlow-Operation-Id": operationID.uuidString.lowercased()],
                    beforeSending: beforeSending,
                    separatesSessionFailures: true,
                )
                switch request.answer {
                case .noContent:
                    let _: (NoContent, ServerAddress) = try await call(
                        request.method,
                        request.path,
                        heldBy: account,
                        request: outgoing,
                    )
                case .playlist(let id):
                    let answer: (WrittenPlaylist, ServerAddress)
                    do {
                        answer = try await call(request.method, request.path, heldBy: account, request: outgoing)
                    } catch is DecodingError {
                        // Un 2xx qui ne décrit aucune playlist : la page d'un
                        // relais, pas une remise. L'écriture reste en file.
                        throw ServerError.unexpected(status: 200, code: nil)
                    }
                    guard let id else { return .created(playlistID: answer.0.id) }
                    guard answer.0.id == id else { throw ServerError.unexpected(status: 200, code: nil) }
                }
                return .delivered
            }
        } catch is OutgoingRequest.Withdrawn {
            return .withdrawn
        }
    }

    /// Lève `CancellationError` sans rien envoyer si la connexion n'est pas
    /// celle de `account`, ou si la tâche est annulée.
    @discardableResult
    private func guarded(_ account: CatalogAccount) throws -> ServerSession {
        try Task.checkCancellation()
        guard let session = session(heldBy: account) else { throw CancellationError() }
        return session
    }
}

/// Le corps et les en-têtes d'une requête qui en porte, et ce qui passe juste
/// avant chaque envoi.
nonisolated struct OutgoingRequest {

    var body: Data?
    var headers: [String: String]

    /// Appelé une fois la session obtenue, juste avant chaque envoi — le
    /// rejeu d'après un 401 compris. `false` arrête tout sans rien envoyer,
    /// en levant [Withdrawn].
    var beforeSending: () -> Bool

    /// Vrai : un renouvellement de session qui échoue sans refus lève
    /// [SessionUnavailable] plutôt que son erreur brute. Pour une écriture,
    /// dont la file doit savoir qu'elle n'est pas partie, et pour la fiche
    /// d'un favori, qu'un 404 du renouvellement ferait tenir pour absente ;
    /// les autres lectures du catalogue rendent l'échec tel quel, comme le
    /// dit `CatalogSource`.
    var separatesSessionFailures: Bool

    /// Faux : un `401` remonte tel quel, sans périmer le jeton, le renouveler
    /// ni rejouer. Pour le signal « en cours d'écoute », qui part au mieux et
    /// n'a jamais de second essai (N16 des écoutes).
    var replaysAfterRefusal: Bool

    /// Vrai : un `404` n'est `ServerError.notFound` que s'il porte le code
    /// `not_found` du serveur ; sans lui — la page d'un relais, un corps
    /// vide —, il remonte en `ServerError.unexpected(status: 404, …)`. Pour
    /// une écoute, qu'un 404 ferait abandonner (N8).
    var requiresNamedNotFound: Bool

    /// Vrai : une redirection n'est pas suivie, même pour un `GET` — le `3xx`
    /// ou une réponse venue d'une autre adresse lèvent
    /// `ServerError.redirected`. Pour la vérification d'une piste, dont la
    /// réponse décide si une écoute est abandonnée, et pour les paroles, dont
    /// le relais apprendrait sinon quel morceau joue. Une écriture n'en suit
    /// jamais, quoi qu'on pose ici.
    var refusesRedirects: Bool

    /// Le plus d'octets de corps que la réponse peut porter, une fois
    /// décompressée ; `nil`, sans limite. Elle agit **pendant** la réception :
    /// le transfert s'arrête là, il n'est pas lu en entier puis refusé. Un
    /// succès plus gros lève [ResponseTooLarge] ; une erreur garde son statut
    /// et ne perd que son corps. Pour les paroles, dont un serveur compromis,
    /// ou un intermédiaire sur du `http://`, pourrait sinon remplir la
    /// mémoire.
    var maxResponseBytes: Int?

    /// Vrai : la requête ne part que sur un réseau qu'iOS ne dit ni « cher »
    /// ni en « mode données réduites » ; sinon elle lève
    /// [MeteredNetworkRefused]. Pour une page d'un relevé complet du
    /// catalogue, que le réseau ait changé ou non depuis qu'on l'a regardé
    /// (U14).
    var refusesMeteredNetworks: Bool

    /// Compte ce que les réponses pèsent sur le réseau. Une requête comptée ne
    /// suit pas de redirection, et sa réponse trop grosse lève
    /// [ResponseTooLarge] même quand son statut est une erreur : c'est son
    /// budget qui est passé, quoi que le serveur ait eu à dire.
    var meter: ResponseMeter?

    init(
        body: Data? = nil,
        headers: [String: String] = [:],
        beforeSending: @escaping () -> Bool = { true },
        separatesSessionFailures: Bool = false,
        replaysAfterRefusal: Bool = true,
        requiresNamedNotFound: Bool = false,
        refusesRedirects: Bool = false,
        maxResponseBytes: Int? = nil,
        refusesMeteredNetworks: Bool = false,
        meter: ResponseMeter? = nil,
    ) {
        self.body = body
        self.headers = headers
        self.beforeSending = beforeSending
        self.separatesSessionFailures = separatesSessionFailures
        self.replaysAfterRefusal = replaysAfterRefusal
        self.requiresNamedNotFound = requiresNamedNotFound
        self.refusesRedirects = refusesRedirects
        self.maxResponseBytes = maxResponseBytes
        self.refusesMeteredNetworks = refusesMeteredNetworks
        self.meter = meter
    }

    /// L'appelant a retiré la requête avant son envoi.
    struct Withdrawn: Error {}

    /// Le serveur a accepté la requête, mais sa réponse passe
    /// `maxResponseBytes` : elle n'a pas été lue.
    struct ResponseTooLarge: Error {}
}

/// La playlist que rend une écriture sur elle (PL9), dont seul l'identifiant
/// est lu : ses titres viennent par la relève, que la remise réveille.
nonisolated private struct WrittenPlaylist: Decodable {
    let id: String
}

/// Une réponse sans corps, que rien ne décode : le 204 et lui seul.
nonisolated struct NoContent: Decodable {
    init() {}
}

/// Le corps d'une réponse, tel qu'il est arrivé : pour qui le décode hors du
/// fil principal, où une page de 500 titres se sentirait
/// (`CatalogCopyClient`).
nonisolated struct RawBody: Decodable, Sendable {

    let data: Data

    init(data: Data) { self.data = data }

    /// Jamais appelé : `CatalogClient` rend le corps sans le décoder.
    init(from decoder: any Decoder) throws {
        throw DecodingError.dataCorrupted(DecodingError.Context(
            codingPath: decoder.codingPath,
            debugDescription: "Un corps brut ne se décode pas.",
        ))
    }
}
