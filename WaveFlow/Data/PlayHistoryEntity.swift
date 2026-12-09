import Foundation
import SwiftData

/// La forme stockée d'une [PlayHistoryEntry].
///
/// Entité distincte du modèle, pour les raisons de `PlaylistEntity` : `@Model`
/// imposerait une classe au domaine, et `Model/` doit rester vérifiable sans
/// Mac, là où SwiftData n'existe pas.
@Model
final class PlayHistoryEntity {

    /// Une entrée par morceau : l'unicité est ce qui borne l'historique au
    /// nombre de morceaux distincts.
    @Attribute(.unique) var songID: String

    var lastPlayedAt: Date

    var playCount: Int

    init(songID: String, lastPlayedAt: Date, playCount: Int) {
        self.songID = songID
        self.lastPlayedAt = lastPlayedAt
        self.playCount = playCount
    }

    var asEntry: PlayHistoryEntry {
        PlayHistoryEntry(songID: songID, lastPlayedAt: lastPlayedAt, playCount: playCount)
    }
}
