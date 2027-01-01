import Foundation

// Le catalogue d'un serveur WaveFlow, tel que l'application l'affiche.
//
// Des types à part, jamais des `Song` ni une `Library` : RFC-003 interdit de
// fusionner le catalogue distant avec la bibliothèque locale tant que le
// rapprochement par empreinte (RFC-004) n'existe pas. Un `RemoteSong` n'a
// d'ailleurs ni URL de fichier ni clé de regroupement dérivée des tags : ses
// identifiants sont ceux du serveur, qui n'ont de sens que pour lui.
//
// Seuls les champs que les écrans montrent sont gardés. Le serveur en rend
// bien plus (notes, compteurs d'écoute, crédits détaillés, ReplayGain…) ; les
// ajouter le jour où un écran les lit coûte une ligne, les porter d'avance
// ferait croire qu'on s'en sert. `artworkHash` fait exception : il attend la
// tranche des pochettes, qui adressera `/artwork/{hash}`.
//
// La lecture du JSON vit côté `Server/` (`CatalogPayload.swift`) : ce fichier
// reste du domaine pur, sans rien des noms de champs du contrat.

/// Un album du serveur, tel que les listes et les recherches le rendent.
nonisolated struct RemoteAlbum: Identifiable, Hashable, Sendable {

    /// UUID du serveur, gardé en chaîne : on ne fait que le lui renvoyer.
    let id: String

    let title: String

    /// Le crédit d'album affiché, `nil` quand aucun fichier n'en porte.
    let artist: String?

    /// L'artiste à ouvrir depuis l'album, `nil` sans crédit.
    let artistId: String?

    let year: Int?

    /// Morceaux disponibles de l'album et leur durée totale, comptés par le
    /// serveur : une liste n'a jamais à charger les morceaux pour les dire.
    let songCount: Int
    let durationMs: Int

    let releaseGroup: RemoteReleaseGroup

    /// Empreinte de la pochette, pour la tranche des pochettes.
    let artworkHash: String?

    /// La durée en secondes, l'unité de `DurationFormat`.
    var duration: TimeInterval { TimeInterval(durationMs) / 1000 }
}

/// La section d'une discographie où ranger un album.
///
/// Décidée par le serveur (RFC-022, décision 2) à partir des types de
/// parution MusicBrainz, pour qu'aucun client ne réinterprète ce vocabulaire
/// à sa façon. On la lit, on ne la recalcule pas.
nonisolated enum RemoteReleaseGroup: String, Hashable, Sendable, CaseIterable {
    case album
    case ep
    case single
    case live
    case compilation
}

/// Un artiste du serveur.
nonisolated struct RemoteArtist: Identifiable, Hashable, Sendable {

    let id: String

    let name: String

    /// Nombre d'albums dont il est l'artiste d'album. `nil` dans une
    /// recherche : le serveur n'y rend pas ce compte, et 0 serait faux.
    let albumCount: Int?

    let artworkHash: String?
}

/// Un morceau du serveur.
///
/// `Codable` pour les titres des playlists du serveur, gardés sur l'appareil
/// (PL3) : un champ ajouté ici doit être facultatif, sinon les titres déjà
/// rangés ne se liraient plus.
nonisolated struct RemoteSong: Identifiable, Codable, Hashable, Sendable {

    let id: String

    let title: String

    /// Le crédit complet du morceau, invités compris.
    let artist: String?

    /// L'artiste principal crédité, le premier de [artist].
    let artistId: String?

    let album: String?
    let albumId: String?

    let year: Int?

    /// Numéros de piste et de disque, `nil` quand le tag manque.
    let trackNumber: Int?
    let discNumber: Int?

    let durationMs: Int

    let artworkHash: String?

    /// La durée en secondes, l'unité de `DurationFormat`.
    var duration: TimeInterval { TimeInterval(durationMs) / 1000 }
}

/// Un album et ses morceaux, d'un seul appel.
///
/// Les morceaux sont dans l'ordre du serveur, qui les trie par disque puis
/// par piste, les numéros manquants en dernier : le client n'a rien à retrier.
nonisolated struct RemoteAlbumDetail: Hashable, Sendable {
    let album: RemoteAlbum
    let songs: [RemoteSong]

    /// Les fiches qu'il donne : l'album et chacune de ses pistes (D27).
    var cards: [RemoteCard] { [.album(album)] + songs.map(RemoteCard.track) }
}

/// Un artiste, ses albums et ceux où il apparaît.
nonisolated struct RemoteArtistDetail: Hashable, Sendable {

    let artist: RemoteArtist

    /// Les albums dont il est l'artiste d'album, par année puis par titre.
    let albums: [RemoteAlbum]

    /// Les albums où il est crédité sur un morceau sans être artiste de
    /// l'album — un invité, un split (RFC-022, décision 3). Vide quand il n'y
    /// en a aucun.
    let appearsOn: [RemoteAlbum]

    /// Les fiches qu'il donne : l'artiste et ses albums (D27).
    var cards: [RemoteCard] { [.artist(artist)] + (albums + appearsOn).map(RemoteCard.album) }
}

/// La fiche d'une entité du serveur : ce qu'une ligne de la page des favoris
/// montre d'elle (D27). Le journal des données personnelles ne donne que des
/// identifiants ; la fiche se lit à part, entité par entité.
nonisolated enum RemoteCard: Hashable, Sendable {
    case track(RemoteSong)
    case album(RemoteAlbum)
    case artist(RemoteArtist)

    /// L'entité que la fiche décrit.
    var entity: ServerEntity {
        switch self {
        case .track(let song): ServerEntity(.track, id: song.id)
        case .album(let album): ServerEntity(.album, id: album.id)
        case .artist(let artist): ServerEntity(.artist, id: artist.id)
        }
    }
}

/// Ce qu'une recherche rend, en trois sortes.
///
/// Le serveur filtre par son index plein texte, mais ne classe pas par
/// pertinence : chaque liste est triée par titre ou par nom, sans tenir
/// compte de la casse, puis par identifiant. Rien n'est reclassé ici.
nonisolated struct RemoteSearchResults: Hashable, Sendable {

    let artists: [RemoteArtist]
    let albums: [RemoteAlbum]
    let songs: [RemoteSong]

    static let empty = RemoteSearchResults(artists: [], albums: [], songs: [])

    var isEmpty: Bool { artists.isEmpty && albums.isEmpty && songs.isEmpty }

    /// Les fiches qu'elle donne (D27). Pas ses artistes : une recherche ne
    /// porte pas leur nombre d'albums, et la fiche de la page des favoris le
    /// montre.
    var cards: [RemoteCard] { albums.map(RemoteCard.album) + songs.map(RemoteCard.track) }
}

/// Une URL de lecture d'un morceau du serveur, et son échéance.
///
/// Le serveur la scelle pour un compte et un morceau : elle se lit sans
/// en-tête, d'où son usage — `AVPlayer` ne sait pas poser de `Bearer` sur ses
/// requêtes de plages. Elle se demande **juste avant de charger** le morceau,
/// jamais à la construction de la file : celle-ci peut durer plus d'une heure,
/// et les derniers tickets seraient périmés avant d'être atteints.
nonisolated struct StreamTicket: Hashable, Sendable {

    /// Absolue, sur l'origine du serveur qui l'a émise.
    let url: URL

    /// Au-delà, le serveur répond 404 à chaque plage demandée.
    let expiresAt: Date

    /// La marge prise avant l'échéance : une reprise ou un saut demandés à
    /// une minute de la fin ont le temps de lire quelques plages avant qu'elle
    /// tombe — et l'horloge de l'appareil n'est pas celle du serveur.
    static let margin: TimeInterval = 60

    /// Trop près de l'échéance pour qu'on lui confie une nouvelle requête.
    func isStale(at now: Date) -> Bool {
        now.addingTimeInterval(Self.margin) >= expiresAt
    }
}
