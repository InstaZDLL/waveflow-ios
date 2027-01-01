import Foundation

/// La création d'un lien de partage (PL20), par le client du catalogue.
///
/// Une extension plutôt qu'un second client, comme la synchronisation
/// (`SyncClient.swift`) : mêmes règles de session, et jamais de redirection
/// suivie. Un jeton refusé se renouvelle et la requête se rejoue **une** fois,
/// avec le même identifiant d'opération : le serveur rend alors le même lien.
///
/// Forme vérifiée dans le code du serveur (`src/api/shares.rs`,
/// `src/services/shares/mod.rs`) : de 1 à 400 titres, doublons admis, `404` si
/// l'un d'eux n'est plus lisible.
extension CatalogClient {

    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL {
        try Task.checkCancellation()
        // Avant toute requête : les titres du compte A n'ont rien à apprendre
        // au serveur du compte B.
        guard session(heldBy: account) != nil else { throw CancellationError() }
        let request = OutgoingRequest(
            body: try JSONEncoder().encode(ShareBody(trackIDs: share.trackIDs, description: share.description)),
            headers: ["X-WaveFlow-Operation-Id": share.operationID.uuidString.lowercased()],
            separatesSessionFailures: true,
            // « Un titre n'est plus là » ne se dit que du serveur lui-même.
            requiresNamedNotFound: true,
        )
        do {
            let (payload, address): (SharePayload, ServerAddress) = try await call(
                "POST",
                "shares",
                heldBy: account,
                request: request,
            )
            return try payload.link(origin: address.origin)
        } catch ServerError.unexpected(status: 409, code: "share_address_missing") {
            throw ShareError.noPublicAddress
        }
    }
}
