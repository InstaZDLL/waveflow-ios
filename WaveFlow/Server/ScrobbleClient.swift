import Foundation

/// Les écoutes envoyées au serveur et le signal « en cours d'écoute »
/// (`POST /api/v2/scrobbles`), par le client du catalogue.
///
/// Une extension plutôt qu'un second client, comme la synchronisation
/// (`SyncClient.swift`) : les règles de la session ne se recopient pas — une
/// lecture de la connexion, une réponse arrivée sous un autre titulaire ou
/// après une déconnexion levée en `CancellationError`, une écriture qui ne
/// suit jamais une redirection (`3xx` levé en `ServerError.redirected`) et
/// qui n'est remise que sur un `204`.
///
/// Forme vérifiée dans le code du serveur (`src/api/playback.rs`,
/// `src/services/playback.rs`) : `track_id` est un UUID, `played_at` des
/// millisecondes depuis l'époque Unix, refusé en `422` s'il est négatif ou à
/// plus de cinq minutes dans le futur du serveur.
extension CatalogClient: ScrobbleDestination {

    func submit(_ scrobble: PendingScrobble) async throws {
        try sessionGuard(scrobble.account)
        let body = try JSONEncoder().encode(ScrobblePayload(
            trackID: scrobble.trackID,
            submission: true,
            playedAt: scrobble.playedAtMs,
        ))
        let _: (NoContent, ServerAddress) = try await call(
            "POST",
            "scrobbles",
            heldBy: scrobble.account,
            request: OutgoingRequest(
                body: body,
                headers: ["X-WaveFlow-Operation-Id": scrobble.operationID.uuidString.lowercased()],
                // Un renouvellement en échec sans refus n'est pas un essai de
                // l'écoute (N8).
                separatesSessionFailures: true,
                // Seul le 404 du serveur dit que la piste a disparu.
                requiresNamedNotFound: true,
            ),
        )
    }

    func announceNowPlaying(trackID: String, for account: CatalogAccount) async throws {
        // Avant toute requête, et donc avant tout renouvellement du jeton : un
        // signal qui ne partira pas ne renouvelle pas la session d'un autre
        // compte, et ne la ferme pas si le serveur refuse (N15).
        try sessionGuard(account)
        // Sans `played_at` : le serveur date le début à son horloge, et une
        // horloge de l'appareil en avance ne peut pas le faire refuser. Sans
        // identifiant d'opération : le signal n'est jamais renvoyé (N14, N16).
        let body = try JSONEncoder().encode(ScrobblePayload(trackID: trackID, submission: false, playedAt: nil))
        let _: (NoContent, ServerAddress) = try await call(
            "POST",
            "scrobbles",
            heldBy: account,
            // Au mieux : un `401` n'est ni renouvelé ni rejoué (N16).
            request: OutgoingRequest(body: body, replaysAfterRefusal: false),
        )
    }

    func trackPresence(trackID: String, for account: CatalogAccount) async throws -> TrackPresence {
        try sessionGuard(account)
        let path = "tracks/\(try Self.segment(trackID))"
        do {
            // Le corps doit se lire en piste : la page d'un relais servie en
            // `200` n'est pas une réponse du catalogue, et l'erreur de lecture
            // garde l'écoute.
            let _: (SongPayload, ServerAddress) = try await call(
                "GET",
                path,
                heldBy: account,
                request: OutgoingRequest(
                    // Le 404 d'un renouvellement n'est pas celui de la piste.
                    separatesSessionFailures: true,
                    requiresNamedNotFound: true,
                    // Une réponse venue d'ailleurs ne décide pas de l'abandon.
                    refusesRedirects: true,
                ),
            )
            return .present
        } catch ServerError.notFound {
            return .gone
        }
    }

    /// Lève `CancellationError` sans rien envoyer si la connexion n'est pas
    /// celle de `account`, ou si la tâche est annulée.
    private func sessionGuard(_ account: CatalogAccount) throws {
        try Task.checkCancellation()
        guard session(heldBy: account) != nil else { throw CancellationError() }
    }
}

/// `ScrobbleRequest` du serveur.
nonisolated struct ScrobblePayload: Encodable, Sendable {
    let trackID: String
    let submission: Bool

    /// Absent du corps quand il vaut `nil` : le serveur date alors lui-même.
    let playedAt: Int64?

    private enum CodingKeys: String, CodingKey {
        case trackID = "track_id"
        case submission
        case playedAt = "played_at"
    }
}
