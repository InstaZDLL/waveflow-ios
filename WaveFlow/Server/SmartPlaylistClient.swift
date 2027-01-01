import Foundation

/// Les playlists intelligentes du compte (PL17), par le client du catalogue :
/// une extension plutôt qu'un second client, comme les paroles
/// (`LyricsClient.swift`), pour les mêmes règles de session.
///
/// Formes vérifiées dans le code du serveur (`src/api/smart_playlists.rs`,
/// `src/services/smart_playlists/playlists.rs`), pas seulement dans sa doc.
extension CatalogClient {

    func smartPlaylists(for account: CatalogAccount) async throws -> [ServerSmartPlaylist] {
        try Task.checkCancellation()
        guard session(heldBy: account) != nil else { throw CancellationError() }
        // Sans `include_public` : le serveur ne rend alors que celles du
        // compte (PL2).
        let (list, _): ([SmartPlaylistPayload], ServerAddress) = try await call(
            "GET",
            "smart-playlists",
            heldBy: account,
            request: Self.smartPlaylistRequest,
        )
        return list.map(\.playlist)
    }

    func smartPlaylist(id: String, for account: CatalogAccount) async throws -> ServerSmartPlaylistDetail {
        try Task.checkCancellation()
        guard session(heldBy: account) != nil else { throw CancellationError() }
        let (payload, _): (SmartPlaylistPayload, ServerAddress) = try await call(
            "GET",
            "smart-playlists/\(try Self.segment(id))",
            heldBy: account,
            request: Self.smartPlaylistRequest,
        )
        // Sans ses titres, ou pour une autre, la réponse n'est pas celle d'une
        // évaluation : la montrer dirait « rien à écouter » de ce qu'on n'a
        // pas lu.
        guard payload.id == id, let songs = payload.songs else {
            throw ServerError.unexpected(status: 200, code: nil)
        }
        return ServerSmartPlaylistDetail(playlist: payload.playlist, songs: songs.map(\.song))
    }

    /// Un `404` fait dire à la page que la playlist n'existe plus : il doit
    /// venir de la route, pas d'un relais, d'`auth/refresh` ni d'un autre
    /// chemin où mènerait une redirection.
    private static var smartPlaylistRequest: OutgoingRequest {
        OutgoingRequest(separatesSessionFailures: true, requiresNamedNotFound: true, refusesRedirects: true)
    }
}
