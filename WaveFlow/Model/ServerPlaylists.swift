import Foundation

// Les playlists d'un compte du serveur, telles que la relève les garde
// (règles PL1 à PL37 d'Android, `../waveflow-android/docs/playlists-du-serveur.md` ;
// ce qu'iOS en adapte est dans `docs/playlists-du-serveur-ios.md`).
//
// À part de `Playlist`, la playlist de l'appareil : celle-ci range des
// fichiers, l'autre des pistes du serveur, et les deux ne se mêlent jamais
// (PL1).

/// Une playlist du serveur, sans ses titres : ce qu'une liste en montre.
///
/// Les titres sont rangés à part (`PersonalDataRepository`) : une playlist en
/// tient jusqu'à 10 000, et celle-ci se récrit avec la projection à chaque
/// cœur touché.
nonisolated struct ServerPlaylist: Codable, Hashable, Sendable, Identifiable {

    /// UUID du serveur, gardé en chaîne comme dans `RemoteCatalog.swift`.
    let id: String

    let name: String
    let comment: String?

    /// Lisible par les autres comptes du serveur. Elle reste au compte, seul à
    /// la modifier.
    let isPublic: Bool

    /// La plus récemment modifiée se montre d'abord (PL2).
    let updatedAt: Date

    /// Les titres que le serveur **montrait** à ce compte quand la playlist a
    /// été lue : il garde ceux qu'il ne lui montre pas — fichier disparu,
    /// bibliothèque d'un autre —, et ne les compte pas. Un fichier disparu ou
    /// revenu depuis n'est pas au journal : le compte reste celui d'avant
    /// jusqu'à la relecture suivante.
    let songCount: Int

    /// La durée de ces titres, en secondes, l'unité de `DurationFormat`.
    let duration: TimeInterval

    /// Ce dont le serveur compose la pochette (`GET /playlists/{id}/cover`),
    /// en une valeur opaque. Gardée avant qu'un écran la montre : l'ajouter
    /// plus tard demanderait un second rattrapage (PL6).
    ///
    /// `nil` ne dit pas « sans pochette » : un serveur d'avant la 2.6 ne la
    /// donne pas, et sa mise à jour ne fait relire aucune playlist.
    let coverVersion: String?

    /// L'empreinte de la pochette du premier titre, celle que montre la ligne
    /// d'une liste, comme Android ; `nil` sans titre, ou sans pochette. Ici
    /// plutôt que lue dans les titres : il faudrait en décoder des milliers
    /// pour dessiner une vignette.
    let artworkHash: String?

    /// La même, sous le nom `name` et avec `songs` pour titres : ce qu'une
    /// liste montre d'une playlist que des écritures en attente changent
    /// (PL13). Sa date reste celle du serveur, et donc sa place dans la liste.
    func showing(name: String, songs: [RemoteSong]?) -> ServerPlaylist {
        ServerPlaylist(
            id: id,
            name: name,
            comment: comment,
            isPublic: isPublic,
            updatedAt: updatedAt,
            songCount: songs?.count ?? songCount,
            duration: songs.map { $0.reduce(0) { $0 + $1.duration } } ?? duration,
            coverVersion: coverVersion,
            artworkHash: songs.map { $0.first?.artworkHash } ?? artworkHash,
        )
    }
}

/// Une playlist du serveur et ses titres, telle qu'il la rend.
nonisolated struct ServerPlaylistDetail: Hashable, Sendable {

    let playlist: ServerPlaylist

    /// Dans l'ordre de la liste affichée, doublons compris. Ces positions sont
    /// celles que comprennent les déplacements et les retraits du serveur
    /// (PL5, PL12), tant qu'aucun fichier n'y a disparu ni reparu depuis la
    /// lecture.
    let songs: [RemoteSong]
}

/// Une playlist intelligente du serveur (PL17) : des règles qu'il évalue à la
/// demande, et non une liste de titres. Elle n'est pas dans le journal : rien
/// n'en est gardé sur l'appareil.
nonisolated struct ServerSmartPlaylist: Hashable, Sendable, Identifiable {

    /// UUID du serveur, gardé en chaîne comme dans `RemoteCatalog.swift`.
    let id: String
    let name: String

    /// Ce que sa dernière évaluation a rendu à ce compte ; `nil` si le serveur
    /// n'en a pas en mémoire (jamais ouverte, modifiée depuis, ou oubliée) : il
    /// n'évalue rien pour une liste.
    let songCount: Int?
}

/// Une playlist intelligente évaluée à l'instant, et les titres retenus, dans
/// l'ordre de ses règles.
nonisolated struct ServerSmartPlaylistDetail: Hashable, Sendable {
    let playlist: ServerSmartPlaylist
    let songs: [RemoteSong]
}

/// Ce qu'une sauvegarde change aux titres rangés des playlists d'un compte.
nonisolated struct PlaylistSongsChange: Equatable, Sendable {

    /// Vrai : les playlists absentes de [stored] perdent leurs titres (PL4).
    var replacesAll = false

    /// Les titres à ranger, par playlist : ils remplacent ceux d'avant.
    var stored: [String: [RemoteSong]] = [:]

    /// Les playlists qui ne sont plus au compte.
    var removed: Set<String> = []

    static let none = PlaylistSongsChange()

    /// Les titres de `playlists`, et rien d'autre (PL4).
    static func all(_ playlists: [ServerPlaylistDetail]) -> PlaylistSongsChange {
        PlaylistSongsChange(
            replacesAll: true,
            stored: Dictionary(playlists.map { ($0.playlist.id, $0.songs) }, uniquingKeysWith: { _, last in last }),
        )
    }
}
