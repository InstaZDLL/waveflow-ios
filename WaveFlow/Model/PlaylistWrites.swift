import Foundation

// Les écritures des playlists du serveur, et ce qu'elles changent à
// l'affichage tant qu'une relève ne les a pas ramenées (PL8 à PL13 de
// `../waveflow-android/docs/playlists-du-serveur.md` ; ce qu'iOS en adapte est
// dans `docs/playlists-du-serveur-ios.md`).

/// Un geste sur une playlist du serveur (PL9).
///
/// Les positions sont celles de la liste **affichée** au moment du geste,
/// écritures en attente comprises (PL12) : la file part dans l'ordre, et le
/// serveur applique chacune sur la liste qu'a laissée la précédente.
///
/// Un ajout et une création portent la fiche du titre, et non son seul
/// identifiant : la ligne se montre aussitôt, hors ligne compris, là où
/// Android la cherche dans ses fiches rangées. Un champ ajouté à `RemoteSong`
/// doit donc rester facultatif pour la file aussi.
nonisolated enum PlaylistWrite: Codable, Hashable, Sendable {

    /// Avec son premier titre, ou vide.
    case create(name: String, song: RemoteSong?)
    case rename(String, name: String)

    /// Ajoute à la fin.
    case add(String, song: RemoteSong)

    /// `trackID` est la piste que l'écran montrait là : le serveur refuse
    /// (`409` `conflict`) plutôt que d'en retirer une autre (PL10).
    case remove(String, position: Int, trackID: String)

    /// Pour qu'elle s'affiche à `to`, une fois retirée de `from` ; gardée
    /// comme un retrait.
    case move(String, from: Int, to: Int, trackID: String)
    case delete(String)

    /// La playlist visée ; `nil` pour une création, que le serveur n'a pas
    /// encore nommée.
    var playlistID: String? {
        switch self {
        case .create: nil
        case .rename(let id, _), .add(let id, _), .remove(let id, _, _), .move(let id, _, _, _), .delete(let id): id
        }
    }

    /// Un retrait ou un déplacement, que le serveur refuse par un `409`
    /// `conflict` quand la piste n'est plus à la place dite (PL11).
    var isGuarded: Bool {
        switch self {
        case .remove, .move: true
        case .create, .rename, .add, .delete: false
        }
    }

    /// Change les titres de sa playlist.
    var editsSongs: Bool {
        switch self {
        case .add, .remove, .move: true
        case .create, .rename, .delete: false
        }
    }

    /// Une nouvelle écriture de même cible remplace celle qui n'est jamais
    /// partie (D17) : deux noms tapés hors ligne n'en laissent qu'un. Un ajout,
    /// un retrait, un déplacement ou une création est un geste à part, qui
    /// n'efface jamais celui d'avant (PL9).
    var replacesEarlier: Bool {
        switch self {
        case .rename, .delete: true
        case .create, .add, .remove, .move: false
        }
    }

    var target: String {
        switch self {
        case .create: "playlist:create"
        case .rename(let id, _): "playlist:\(id):name"
        case .add(let id, _): "playlist:\(id):add"
        case .remove(let id, _, _): "playlist:\(id):remove"
        case .move(let id, _, _, _): "playlist:\(id):move"
        case .delete(let id): "playlist:\(id):delete"
        }
    }

    /// La requête qui l'applique. Jamais `remove_indexes` pour un retrait : il
    /// n'a aucune garde contre une liste changée ailleurs (PL10).
    var request: WriteRequest {
        switch self {
        case .create(let name, let song):
            WriteRequest(
                method: "POST",
                path: "playlists",
                body: Self.json(CreateBody(name: name, trackIds: [song?.id].compactMap(\.self))),
                answer: .playlist(id: nil),
            )
        case .rename(let id, let name):
            WriteRequest(
                method: "PATCH",
                path: "playlists/\(id)",
                body: Self.json(["name": name]),
                answer: .playlist(id: id),
            )
        case .add(let id, let song):
            WriteRequest(
                method: "PATCH",
                path: "playlists/\(id)",
                body: Self.json(["add": [song.id]]),
                answer: .playlist(id: id),
            )
        case .remove(let id, let position, let trackID):
            WriteRequest(
                method: "POST",
                path: "playlists/\(id)/remove",
                body: #"{"position":\#(position),"track_id":"\#(trackID)"}"#,
                answer: .playlist(id: id),
            )
        case .move(let id, let from, let to, let trackID):
            WriteRequest(
                method: "POST",
                path: "playlists/\(id)/move",
                body: #"{"from":\#(from),"to":\#(to),"track_id":"\#(trackID)"}"#,
                answer: .playlist(id: id),
            )
        case .delete(let id):
            WriteRequest(method: "DELETE", path: "playlists/\(id)", body: nil)
        }
    }

    /// Applique ce geste à `songs`, les titres de sa playlist, comme le serveur
    /// le fera : un retrait ou un déplacement dont la piste n'est plus à sa
    /// place se saute, il serait refusé (PL11, PL13).
    func apply(to songs: inout [RemoteSong]) {
        switch self {
        case .add(_, let song):
            songs.append(song)
        case .remove(_, let position, let trackID):
            guard songs.indices.contains(position), songs[position].id == trackID else { return }
            songs.remove(at: position)
        case .move(_, let from, let to, let trackID):
            guard songs.indices.contains(from), songs.indices.contains(to), songs[from].id == trackID else { return }
            songs.insert(songs.remove(at: from), at: to)
        case .create, .rename, .delete:
            break
        }
    }

    private struct CreateBody: Encodable {
        let name: String
        let trackIds: [String]

        private enum CodingKeys: String, CodingKey {
            case name
            case trackIds = "track_ids"
        }
    }

    /// Un nom est un texte libre, guillemets compris : il s'encode, jamais ne
    /// se colle dans le corps.
    private static func json(_ body: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Des chaînes et des tableaux de chaînes s'encodent toujours.
        return (try? encoder.encode(body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// Ce qu'a donné un geste sur une playlist du serveur.
nonisolated enum PlaylistEditResult: Equatable, Sendable {

    /// En file, et déjà à l'écran.
    case accepted

    /// La playlist n'est plus là, ou la piste visée n'est plus à la place que
    /// l'écran montrait : rien n'est écrit, plutôt qu'un geste sur un autre
    /// titre.
    case changed

    /// Le serveur refuserait ce nom : vide, ou de plus de
    /// [PersonalWrite.maxPlaylistNameLength] caractères.
    case invalidName

    /// Un autre compte, une playlist ou un titre que le serveur ne prendrait
    /// pas, ou une file qui ne prend rien (D21 bis).
    case refused
}

/// Une playlist créée sur l'appareil, que la relève n'a pas encore ramenée
/// (PL13) : sans identifiant du serveur, elle ne s'ouvre pas et ne se modifie
/// pas.
nonisolated struct PendingServerPlaylist: Hashable, Sendable, Identifiable {

    /// Le rang de sa création dans la file.
    let id: Int64
    let name: String
    let songCount: Int
    let artworkHash: String?
}

extension PersonalWrite {

    /// Le plus long nom que le serveur accepte, compté comme lui.
    nonisolated static let maxPlaylistNameLength = 200

    /// `name` tel que le serveur le garde, sans blancs autour ; `nil` s'il le
    /// refuserait.
    nonisolated static func playlistName(_ name: String) -> String? {
        // En scalaires Unicode, comme `chars()` : un emoji composé en fait
        // plusieurs.
        name.nonBlank.flatMap { $0.unicodeScalars.count <= maxPlaylistNameLength ? $0 : nil }
    }

    /// L'écriture de `write`, son nom nettoyé ; `nil` si le serveur la
    /// refuserait à chaque essai : un nom vide ou trop long, un identifiant qui
    /// n'est pas un UUID, une position négative, un déplacement sur place.
    nonisolated static func playlist(editing write: PlaylistWrite) -> PersonalWrite? {
        if let id = write.playlistID, !isServerID(id) { return nil }
        switch write {
        case .create(let name, let song):
            guard let name = playlistName(name), song.map({ isServerID($0.id) }) ?? true else { return nil }
            return .playlist(.create(name: name, song: song))
        case .rename(let id, let name):
            guard let name = playlistName(name) else { return nil }
            return .playlist(.rename(id, name: name))
        case .add(_, let song):
            guard isServerID(song.id) else { return nil }
        case .remove(_, let position, let trackID):
            guard isServerID(trackID), position >= 0 else { return nil }
        case .move(_, let from, let to, let trackID):
            guard isServerID(trackID), from >= 0, to >= 0, from != to else { return nil }
        case .delete:
            break
        }
        return .playlist(write)
    }

    /// Le geste sur une playlist, si c'en est un.
    nonisolated var playlistWrite: PlaylistWrite? {
        if case .playlist(let write) = self { write } else { nil }
    }
}

extension WriteQueue {

    /// Les rangs des écritures qui changent les titres d'une playlist : ce qui
    /// fait relire une page ouverte.
    nonisolated var songEditIDs: [Int64] {
        items.filter { $0.write.playlistWrite?.editsSongs == true }.map(\.id)
    }

    /// Les playlists dont des titres changent par la file.
    nonisolated var editedPlaylistIDs: Set<String> {
        Set(items.compactMap { item in
            item.write.playlistWrite.flatMap { $0.editsSongs ? $0.playlistID : nil }
        })
    }

    /// Vrai si rien ne dit qu'une lecture de la playlist `id` porte un de ses
    /// gestes : parti, il n'était pas remis au rang `delivered` quand elle a
    /// commencé, et le serveur a pu l'appliquer avant d'y répondre, ou après.
    /// Un renommage ou une suppression se rejoue sans dommage.
    nonisolated func hasUncertainEdit(ofPlaylist id: String, readAfter delivered: Int64?) -> Bool {
        items.contains { item in
            guard item.wasTried, let write = item.write.playlistWrite, write.editsSongs, write.playlistID == id
            else { return false }
            return !item.isDelivered || item.id > delivered ?? 0
        }
    }

    /// Les titres de la playlist `id` tels que l'écran les montre : `songs`,
    /// puis les gestes de la file, dans l'ordre (PL13).
    nonisolated func songs(_ songs: [RemoteSong], ofPlaylist id: String) -> [RemoteSong] {
        var shown = songs
        for item in items {
            guard let write = item.write.playlistWrite, write.playlistID == id else { continue }
            write.apply(to: &shown)
        }
        return shown
    }
}
