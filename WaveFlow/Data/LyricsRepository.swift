import Foundation

/// Les paroles d'un morceau, d'où qu'il vienne (P1 à P8).
///
/// Un fichier de l'appareil ne prend ses paroles que dans son fichier — tags
/// d'abord, `.lrc` voisin ensuite —, sans **aucun appel réseau**, même avec
/// une session ouverte. Un morceau du serveur ne les prend que du serveur,
/// sous le compte de la file. Aucun n'est rapproché de l'autre (RFC-003, P5) :
/// il n'y a pas de source à préférer. Les écrans ne parlent qu'au dépôt ; lui
/// seul touche aux fichiers et au réseau.
///
/// Les sources sont injectées pour s'éprouver sans fichier ni serveur.
final class LyricsRepository {

    /// Lit des paroles dans un fichier de l'appareil.
    typealias FileReader = (URL) async -> Lyrics?

    private let embedded: FileReader
    private let sidecar: FileReader
    private let server: any CatalogSource

    /// Ce qui a été trouvé, **et ce qui n'a pas été trouvé** dans un fichier,
    /// pour les derniers morceaux (P7), du plus ancien au plus récent
    /// ([keeps(_:of:)]). Les pannes n'y entrent pas : la prochaine demande
    /// réessaie. La clé porte le compte
    /// d'un morceau du serveur : le même identifiant sous un autre compte
    /// n'est pas le même morceau.
    private var kept: [(id: QueueTrack.ID, result: LyricsResult)] = []

    /// Les morceaux gardés, au plus : ceux d'Android.
    static let capacity = 32

    /// - Parameters:
    ///   - embedded: les paroles des tags du fichier.
    ///   - sidecar: celles du `.lrc` voisin du même fichier.
    ///   - server: le catalogue, pour un morceau du serveur.
    init(embedded: @escaping FileReader, sidecar: @escaping FileReader, server: any CatalogSource) {
        self.embedded = embedded
        self.sidecar = sidecar
        self.server = server
    }

    /// Les paroles de `track`, ou `nil` si la recherche a été abandonnée —
    /// sa tâche annulée, parce que le morceau a changé (P8) : rien n'est
    /// alors gardé, une lecture interrompue ne disant pas qu'il n'y en a
    /// pas, et l'ordre de ce qui l'était déjà ne bouge pas.
    ///
    /// Deux demandes simultanées du même morceau cherchent chacune de leur
    /// côté, comme sur Android : elles trouvent la même chose.
    func lyrics(for track: QueueTrack) async -> LyricsResult? {
        // Une tâche annulée avant d'avoir commencé s'exécute quand même.
        guard !Task.isCancelled else { return nil }
        if let index = kept.firstIndex(where: { $0.id == track.id }) {
            // Le plus récent en queue : c'est le plus ancien qui part.
            let entry = kept.remove(at: index)
            kept.append(entry)
            return entry.result
        }

        let result = await search(track)
        guard !Task.isCancelled else { return nil }
        if Self.keeps(result, of: track) { keep(result, for: track.id) }
        return result
    }

    /// Ce qu'une réponse dit pour de bon, et qui se garde.
    ///
    /// Une panne ne dit rien. L'absence d'un **morceau du serveur** non plus,
    /// écart à P7 : le serveur cherche chez LRCLIB, et une recherche de plus
    /// de 4 s n'arrive que dans la réponse suivante (guide de l'API) — la
    /// redemander au prochain affichage est ce qui la fait paraître.
    /// L'absence d'un fichier de l'appareil, elle, ne change pas sans lui.
    static func keeps(_ result: LyricsResult, of track: QueueTrack) -> Bool {
        switch result {
        case .found: true
        case .absent: track.remoteTrack == nil
        case .unavailable: false
        }
    }

    private func search(_ track: QueueTrack) async -> LyricsResult {
        switch track {
        case .local(let song):
            // Des paroles embarquées, même simples, passent devant un `.lrc`
            // synchronisé : c'est l'ordre décidé (P1).
            var lyrics = await embedded(song.url)
            if lyrics == nil, !Task.isCancelled { lyrics = await sidecar(song.url) }
            return lyrics.map(LyricsResult.found) ?? .absent
        case .remote(let remote):
            do {
                return try await server.lyrics(trackID: remote.song.id, for: remote.account)
                    .map(LyricsResult.found) ?? .absent
            } catch {
                // Tout refus autre qu'une absence — un `429` d'abord, une
                // session fermée, une connexion passée à un autre compte —
                // dit « pas maintenant », jamais « pas de paroles » (P4).
                return .unavailable
            }
        }
    }

    private func keep(_ result: LyricsResult, for id: QueueTrack.ID) {
        kept.removeAll { $0.id == id }
        kept.append((id, result))
        if kept.count > Self.capacity { kept.removeFirst(kept.count - Self.capacity) }
    }
}
