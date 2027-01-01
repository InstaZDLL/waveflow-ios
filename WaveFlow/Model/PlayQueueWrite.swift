import Foundation

// La file de lecture que le serveur garde pour le compte (PL22 à PL37 de
// `../waveflow-android/docs/playlists-du-serveur.md` ; ce qu'iOS en adapte est
// dans `docs/playlists-du-serveur-ios.md`).

/// La file du lecteur, telle qu'elle part au serveur (PL25).
///
/// Jamais vide : rien sur iOS ne vide la file d'un geste. Elle ne se vide que
/// quand son compte est quitté, et l'effacer alors au serveur ôterait aux
/// autres appareils ce qu'ils ont justement à reprendre.
nonisolated struct PlayQueueWrite: Codable, Hashable, Sendable {

    /// Dans l'ordre du chargement, pas celui de l'aléatoire.
    let trackIDs: [String]

    let currentID: String
    let positionMs: Int64

    /// L'appareil, que les autres nomment : « File laissée sur … ».
    let client: String?

    /// La révision de la file qu'elle remplace (PL29), posée avec la marque
    /// « essayée » et jamais changée ensuite : le serveur ne reconnaît un
    /// rejeu qu'au même corps (PL31). `nil` tant qu'elle n'est pas partie, ou
    /// devant un serveur sans révision (PL34).
    private(set) var revision: Int64?

    /// Le plafond du serveur (`MAX_QUEUE_TRACKS`) : au-delà, 422 à chaque
    /// essai.
    static let maxTracks = 10_000

    /// `nil` si le serveur la refuserait à chaque essai : vide, trop longue, un
    /// identifiant qui n'est pas un UUID, une position négative.
    init?(trackIDs: [String], currentID: String, positionMs: Int64, client: String?) {
        guard (1...Self.maxTracks).contains(trackIDs.count), positionMs >= 0,
              PersonalWrite.isServerID(currentID), trackIDs.allSatisfy(PersonalWrite.isServerID)
        else { return nil }
        self.trackIDs = trackIDs
        self.currentID = currentID
        self.positionMs = positionMs
        self.client = client
    }

    /// La même, qui nomme la file qu'elle remplace.
    func replacing(revision: Int64?) -> PlayQueueWrite {
        var write = self
        write.revision = revision
        return write
    }

    var request: WriteRequest {
        let encoder = JSONEncoder()
        // L'ordre des champs, pour que deux envois aient le même corps.
        encoder.outputFormatting = .sortedKeys
        let body = Body(trackIds: trackIDs, current: currentID, positionMs: positionMs, client: client, revision: revision)
        // Des chaînes et des entiers s'encodent toujours.
        return WriteRequest(
            method: "PUT",
            path: "queue",
            body: (try? encoder.encode(body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}",
        )
    }

    private struct Body: Encodable {
        let trackIds: [String]
        let current: String
        let positionMs: Int64
        let client: String?
        let revision: Int64?

        private enum CodingKeys: String, CodingKey {
            case current, client, revision
            case trackIds = "track_ids"
            case positionMs = "position_ms"
        }
    }
}

extension PersonalWrite {

    /// La file de lecture, si c'en est une.
    nonisolated var playQueue: PlayQueueWrite? {
        if case .playQueue(let write) = self { write } else { nil }
    }
}

/// La file que le serveur garde, lue à l'ouverture de la pastille Playlists
/// (PL22). Jamais vide.
nonisolated struct LeftQueue: Equatable, Sendable {

    let songs: [RemoteSong]

    /// `nil` si sa piste en cours n'y est plus.
    let currentID: String?

    let positionMs: Int64

    /// L'appareil qui l'a laissée, s'il s'est nommé.
    let client: String?

    /// `nil` sans titre : il n'y a rien à reprendre.
    init?(songs: [RemoteSong], currentID: String?, positionMs: Int64, client: String?) {
        guard !songs.isEmpty else { return nil }
        self.songs = songs
        self.currentID = currentID
        self.positionMs = max(0, positionMs)
        self.client = client?.nonBlank
    }

    /// La piste en cours, à sa première place, sinon la première (PL22).
    var startIndex: Int { currentIndex ?? 0 }

    /// Où y reprendre : le début si la piste en cours n'y est plus, sa
    /// position ne dit rien d'une autre.
    var startPosition: TimeInterval { currentIndex == nil ? 0 : TimeInterval(positionMs) / 1000 }

    private var currentIndex: Int? { songs.firstIndex { $0.id == currentID } }
}
