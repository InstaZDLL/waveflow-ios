import Foundation

/// L'historique d'écoute, vu par le reste de l'application.
///
/// Un protocole pour que l'accueil et ses tests n'aient pas à connaître
/// SwiftData, comme [PlaylistRepository] — et comme l'interface du même nom
/// d'Android, qui leur évite Room.
nonisolated protocol PlayHistoryRepository: Sendable {

    /// Note une écoute de [songID] à [date] : la première crée l'entrée à une
    /// écoute, les suivantes la comptent et la redatent.
    ///
    /// La date est celle de l'écoute et non lue ici : c'est le lecteur qui sait
    /// quand elle a eu lieu, et un test qui la fixe n'a pas d'horloge à figer.
    func record(songID: String, at date: Date) async throws

    /// Flux des [limit] dernières entrées, la plus récemment écoutée d'abord,
    /// ré-émis à chaque écoute notée.
    ///
    /// L'état courant est émis dès l'abonnement. À date égale, l'identifiant
    /// départage : deux écoutes notées dans la même milliseconde ne doivent
    /// pas faire changer la reprise d'une émission à l'autre.
    func recent(limit: Int) -> AsyncThrowingStream<[PlayHistoryEntry], Error>
}

nonisolated extension Array where Element == PlayHistoryEntry {

    /// L'ordre de [PlayHistoryRepository.recent(limit:)] : la plus récente
    /// d'abord, puis l'identifiant.
    func sortedByRecency() -> [PlayHistoryEntry] {
        sorted { $0.lastPlayedAt != $1.lastPlayedAt ? $0.lastPlayedAt > $1.lastPlayedAt : $0.songID < $1.songID }
    }
}
