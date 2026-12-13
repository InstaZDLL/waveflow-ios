import Foundation
@testable import WaveFlow

/// Fabrique commune des albums, artistes et morceaux du catalogue distant.
///
/// Les identifiants sont libres : seul le client HTTP en reçoit de vrais
/// UUID, et le domaine ne fait que les renvoyer.
enum RemoteCatalogFixture {

    static func album(
        _ id: String,
        title: String? = nil,
        artist: String? = "Artiste",
        artistId: String? = "artiste",
        songCount: Int = 0,
        releaseGroup: RemoteReleaseGroup = .album,
    ) -> RemoteAlbum {
        RemoteAlbum(
            id: id,
            title: title ?? id,
            artist: artist,
            artistId: artistId,
            year: nil,
            songCount: songCount,
            durationMs: 0,
            releaseGroup: releaseGroup,
            artworkHash: nil,
        )
    }

    static func artist(_ id: String, name: String? = nil, albumCount: Int? = 0) -> RemoteArtist {
        RemoteArtist(id: id, name: name ?? id, albumCount: albumCount, artworkHash: nil)
    }

    static func song(
        _ id: String,
        title: String? = nil,
        artist: String? = "Artiste",
        album: String? = nil,
        albumId: String? = nil,
        track: Int? = nil,
        artworkHash: String? = nil,
        durationMs: Int = 180_000,
    ) -> RemoteSong {
        RemoteSong(
            id: id,
            title: title ?? id,
            artist: artist,
            artistId: nil,
            album: album,
            albumId: albumId,
            year: nil,
            trackNumber: track,
            discNumber: nil,
            durationMs: durationMs,
            artworkHash: artworkHash,
        )
    }

    /// Un album et ses morceaux, titrés « <album> 1 », « <album> 2 »…
    static func detail(_ album: RemoteAlbum, songs count: Int = 0) -> RemoteAlbumDetail {
        RemoteAlbumDetail(
            album: album,
            songs: (0..<count).map { index in
                song("\(album.id)-\(index + 1)", title: "\(album.title) \(index + 1)", album: album.title, albumId: album.id, track: index + 1)
            },
        )
    }

    static func detail(_ artist: RemoteArtist, albums: [RemoteAlbum] = [], appearsOn: [RemoteAlbum] = []) -> RemoteArtistDetail {
        RemoteArtistDetail(artist: artist, albums: albums, appearsOn: appearsOn)
    }

    /// `count` albums aux titres numérotés sur trois chiffres, pour que le tri
    /// par titre soit aussi l'ordre de création.
    static func numberedAlbums(_ count: Int) -> [RemoteAlbumDetail] {
        (0..<count).map { detail(album(String(format: "album-%03d", $0))) }
    }
}
