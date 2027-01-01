import Foundation

/// La file laissée sur un autre appareil (PL22), par le client du catalogue,
/// avec ses règles de session. Sa révision, pour l'envoi, est dans
/// `SyncClient.swift`.
///
/// Forme vérifiée dans le code du serveur (`src/api/playback.rs`,
/// `QueueItem`), pas seulement dans sa doc.
extension CatalogClient {

    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue? {
        try Task.checkCancellation()
        guard session(heldBy: account) != nil else { throw CancellationError() }
        let (payload, _): (PlayQueuePayload?, ServerAddress) = try await call(
            "GET",
            "queue",
            heldBy: account,
            request: OutgoingRequest(separatesSessionFailures: true, refusesRedirects: true),
        )
        return payload?.queue
    }
}
