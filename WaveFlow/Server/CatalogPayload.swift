import Foundation

// Les réponses du catalogue de `/api/v2`, telles qu'elles arrivent.
//
// Les noms de champs sont ceux des structures du serveur (`AlbumItem`,
// `ArtistItem`, `ArtistSummary`, `SongItem`, `AlbumDetail`, `ArtistDetail`,
// `SearchResult`, dans `src/services/model/catalog.rs`), en snake_case. Seuls
// les champs que l'application montre sont lus : `JSONDecoder` ignore les
// autres, et le contrat dit d'ignorer ce qu'on ne sait pas lire.
//
// Distinctes des types du domaine (`RemoteCatalog.swift`) pour la même raison
// que `AuthTokensPayload` l'est de `ServerSession` : le format du fil reste
// ici, et le domaine ne connaît ni `release_group` en chaîne ni `library_id`.
// Rien que Foundation : la lecture se vérifie dans le harnais Linux.

/// `AlbumItem`.
nonisolated struct AlbumPayload: Decodable, Sendable {

    let id: String
    let title: String
    let artist: String?
    let artistId: String?
    let year: Int?
    let songCount: Int
    let durationMs: Int
    let releaseGroup: String?
    let artworkHash: String?

    var album: RemoteAlbum {
        RemoteAlbum(
            id: id,
            title: title,
            artist: artist,
            artistId: artistId,
            year: year,
            songCount: songCount,
            durationMs: durationMs,
            releaseGroup: Self.releaseGroup(releaseGroup),
            artworkHash: artworkHash,
        )
    }

    /// Une valeur inconnue — un serveur plus récent qui ajouterait une section
    /// — vaut `album`, la règle du serveur lui-même pour tout ce qui n'est pas
    /// classé (RFC-022, décision 2). Refuser l'album entier ferait échouer la
    /// page qui le porte.
    static func releaseGroup(_ raw: String?) -> RemoteReleaseGroup {
        raw.flatMap(RemoteReleaseGroup.init(rawValue:)) ?? .album
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, year
        case artistId = "artist_id"
        case songCount = "song_count"
        case durationMs = "duration_ms"
        case releaseGroup = "release_group"
        case artworkHash = "artwork_hash"
    }
}

/// `ArtistItem`, ou `ArtistSummary` qui l'aplatit et y ajoute `album_count`.
nonisolated struct ArtistPayload: Decodable, Sendable {

    let id: String
    let name: String

    /// Présent dans la liste des artistes et leur page, absent d'une
    /// recherche, qui rend des `ArtistItem` nus.
    let albumCount: Int?
    let artworkHash: String?

    var artist: RemoteArtist {
        RemoteArtist(id: id, name: name, albumCount: albumCount, artworkHash: artworkHash)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name
        case albumCount = "album_count"
        case artworkHash = "artwork_hash"
    }
}

/// `SongItem`.
nonisolated struct SongPayload: Decodable, Sendable {

    let id: String
    let title: String
    let artist: String?
    let artistId: String?
    let album: String?
    let albumId: String?
    let year: Int?
    let track: Int?
    let disc: Int?
    let durationMs: Int
    let artworkHash: String?

    var song: RemoteSong {
        RemoteSong(
            id: id,
            title: title,
            artist: artist,
            artistId: artistId,
            album: album,
            albumId: albumId,
            year: year,
            trackNumber: track,
            discNumber: disc,
            durationMs: durationMs,
            artworkHash: artworkHash,
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, artist, album, year, track, disc
        case artistId = "artist_id"
        case albumId = "album_id"
        case durationMs = "duration_ms"
        case artworkHash = "artwork_hash"
    }
}

/// `AlbumDetail` : les champs de l'album **aplatis** à côté de `songs`
/// (`#[serde(flatten)]` côté serveur), d'où le double décodage du même objet.
nonisolated struct AlbumDetailPayload: Decodable, Sendable {

    let album: AlbumPayload
    let songs: [SongPayload]

    init(from decoder: any Decoder) throws {
        album = try AlbumPayload(from: decoder)
        songs = try decoder.container(keyedBy: CodingKeys.self).decode([SongPayload].self, forKey: .songs)
    }

    var detail: RemoteAlbumDetail {
        RemoteAlbumDetail(album: album.album, songs: songs.map(\.song))
    }

    private enum CodingKeys: String, CodingKey {
        case songs
    }
}

/// `ArtistDetail`, aplati comme l'album.
nonisolated struct ArtistDetailPayload: Decodable, Sendable {

    let artist: ArtistPayload
    let albums: [AlbumPayload]

    /// Omis par le serveur quand il ne le calcule pas (`skip_serializing_if`) ;
    /// `GET /artists/{id}` le rend toujours, mais son absence veut dire « rien
    /// à montrer », pas une réponse fautive.
    let appearsOn: [AlbumPayload]

    init(from decoder: any Decoder) throws {
        artist = try ArtistPayload(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        albums = try container.decode([AlbumPayload].self, forKey: .albums)
        appearsOn = try container.decodeIfPresent([AlbumPayload].self, forKey: .appearsOn) ?? []
    }

    var detail: RemoteArtistDetail {
        RemoteArtistDetail(
            artist: artist.artist,
            albums: albums.map(\.album),
            appearsOn: appearsOn.map(\.album),
        )
    }

    private enum CodingKeys: String, CodingKey {
        case albums
        case appearsOn = "appears_on"
    }
}

/// `SearchResult`.
nonisolated struct SearchPayload: Decodable, Sendable {

    let artists: [ArtistPayload]
    let albums: [AlbumPayload]
    let songs: [SongPayload]

    var results: RemoteSearchResults {
        RemoteSearchResults(
            artists: artists.map(\.artist),
            albums: albums.map(\.album),
            songs: songs.map(\.song),
        )
    }
}
