import Foundation

/// Les paroles d'un morceau du serveur (P4), par le client du catalogue.
///
/// Une extension plutôt qu'un second client, comme la synchronisation
/// (`SyncClient.swift`) : les règles de la session ne se recopient pas — une
/// lecture de la connexion, un 401 qui périme le jeton, le renouvelle et
/// rejoue **une** fois, une réponse arrivée sous un autre titulaire ou après
/// une déconnexion levée en `CancellationError`. L'appel ne part que sous le
/// compte de la file (`heldBy`), comme le ticket de flux.
///
/// Forme de la réponse vérifiée dans le code du serveur
/// (`src/api/tracks.rs`, `src/library/lyrics/mod.rs`), pas seulement dans sa
/// doc.
extension CatalogClient {

    func lyrics(trackID: String, for account: CatalogAccount) async throws -> Lyrics? {
        try Task.checkCancellation()
        // Avant toute requête : l'identifiant d'un morceau du compte A n'a rien
        // à apprendre au serveur du compte B.
        guard session(heldBy: account) != nil else { throw CancellationError() }
        // Un identifiant que le serveur n'a pas pu émettre n'a pas de paroles
        // à demander : `segment` le lève en `.notFound`, une absence.
        let request = OutgoingRequest(
            // Le 404 d'un `auth/refresh` en panne n'est pas celui de la route :
            // il ferait garder le morceau pour « sans paroles » (P7).
            separatesSessionFailures: true,
            refusesRedirects: true,
            maxResponseBytes: LyricsListPayload.maxBytes,
        )
        do {
            let (list, _): (LyricsListPayload, ServerAddress) = try await call(
                "GET",
                "tracks/\(try Self.segment(trackID))/lyrics",
                heldBy: account,
                request: request,
            )
            return list.lyrics
        } catch ServerError.notFound {
            // Un morceau inconnu ou devenu inaccessible n'a pas de paroles à
            // montrer : une absence, comme sur Android.
            return nil
        } catch is OutgoingRequest.ResponseTooLarge {
            // Au-delà de la limite, ce ne sont pas des paroles : une absence,
            // comme un `.lrc` voisin trop gros (`SidecarLyrics`).
            return nil
        }
    }
}
