import Foundation
import Testing
@testable import WaveFlow

/// La lecture des réponses du catalogue, sur des corps de la forme exacte
/// que le serveur sérialise — champs ignorés compris : un champ en plus ne
/// doit rien casser, un champ renommé doit faire tomber un test.
struct CatalogPayloadTests {

    @Test func readsAnAlbumItem() throws {
        let album = try decode(AlbumPayload.self, CatalogJSON.album).album

        #expect(album == RemoteAlbum(
            id: CatalogJSON.albumID,
            title: "Homogenic",
            artist: "Björk",
            artistId: CatalogJSON.artistID,
            year: 1997,
            songCount: 10,
            durationMs: 2_609_000,
            releaseGroup: .album,
            artworkHash: "a1b2c3",
        ))
        #expect(album.duration == 2609)
    }

    /// Un album sans crédit ni année ni pochette : `null` côté serveur.
    @Test func readsAnAlbumWithoutOptionalFields() throws {
        let album = try decode(AlbumPayload.self, CatalogJSON.bareAlbum).album

        #expect(album.artist == nil)
        #expect(album.artistId == nil)
        #expect(album.year == nil)
        #expect(album.artworkHash == nil)
    }

    @Test(arguments: RemoteReleaseGroup.allCases)
    func readsEveryReleaseGroup(group: RemoteReleaseGroup) throws {
        let json = CatalogJSON.album.replacingOccurrences(of: #""release_group": "album""#, with: #""release_group": "\#(group.rawValue)""#)

        #expect(try decode(AlbumPayload.self, json).album.releaseGroup == group)
    }

    /// La règle du serveur pour ce qui n'est pas classé : un album. Refuser
    /// l'album ferait échouer toute la page qui le porte.
    @Test func filesAnUnknownReleaseGroupAsAnAlbum() throws {
        let json = CatalogJSON.album.replacingOccurrences(of: #""release_group": "album""#, with: #""release_group": "mixtape""#)

        #expect(try decode(AlbumPayload.self, json).album.releaseGroup == .album)
    }

    /// `ArtistSummary` : l'artiste aplati, et son nombre d'albums.
    @Test func readsAnArtistSummary() throws {
        let artist = try decode(ArtistPayload.self, CatalogJSON.artistSummary).artist

        #expect(artist == RemoteArtist(id: CatalogJSON.artistID, name: "Björk", albumCount: 9, artworkHash: "d4e5f6"))
    }

    /// Une recherche rend des `ArtistItem` nus : pas de compte, et surtout
    /// pas zéro.
    @Test func leavesTheAlbumCountUnknownOnABareArtist() throws {
        #expect(try decode(ArtistPayload.self, CatalogJSON.artistItem).artist.albumCount == nil)
    }

    @Test func readsASongItem() throws {
        let song = try decode(SongPayload.self, CatalogJSON.song).song

        #expect(song == RemoteSong(
            id: CatalogJSON.songID,
            title: "Jóga",
            artist: "Björk",
            artistId: CatalogJSON.artistID,
            album: "Homogenic",
            albumId: CatalogJSON.albumID,
            year: 1997,
            trackNumber: 2,
            discNumber: 1,
            durationMs: 305_000,
            artworkHash: "a1b2c3",
        ))
    }

    @Test func readsAnAlbumDetailFlattenedBesideItsSongs() throws {
        let detail = try decode(AlbumDetailPayload.self, CatalogJSON.albumDetail).detail

        #expect(detail.album.title == "Homogenic")
        #expect(detail.album.songCount == 10)
        #expect(detail.songs.map(\.title) == ["Jóga"])
    }

    @Test func readsAnArtistDetailWithItsAlbumsAndAppearances() throws {
        let detail = try decode(ArtistDetailPayload.self, CatalogJSON.artistDetail).detail

        #expect(detail.artist.name == "Björk")
        #expect(detail.artist.albumCount == 9)
        #expect(detail.albums.map(\.title) == ["Homogenic"])
        #expect(detail.appearsOn.map(\.title) == ["Split"])
    }

    /// `skip_serializing_if` : sans apparitions calculées, la clé manque.
    @Test func readsAnArtistDetailWithoutAppearances() throws {
        let detail = try decode(ArtistDetailPayload.self, CatalogJSON.artistDetailWithoutAppearances).detail

        #expect(detail.appearsOn.isEmpty)
        #expect(detail.albums.count == 1)
    }

    @Test func readsTheThreeKindsOfASearch() throws {
        let results = try decode(SearchPayload.self, CatalogJSON.search).results

        #expect(results.artists.map(\.name) == ["Björk"])
        #expect(results.albums.map(\.title) == ["Homogenic"])
        #expect(results.songs.map(\.title) == ["Jóga"])
    }

    // MARK: - Ticket de flux

    /// Le chemin relatif se pose sur l'origine du serveur — port compris —, et
    /// l'échéance en millisecondes devient une date.
    @Test func resolvesAStreamTicketAgainstTheServerOrigin() throws {
        let origin = URL(string: "https://music.example.com:8443")!

        let ticket = try decode(StreamTicketPayload.self, CatalogJSON.streamTicket).ticket(origin: origin)

        #expect(ticket.url.absoluteString == "https://music.example.com:8443/api/v2/stream/\(CatalogJSON.sealedTicket)")
        #expect(ticket.expiresAt == Date(timeIntervalSince1970: 1_787_000_000.5))
    }

    /// Ce que le serveur promet de ne jamais rendre, et que le client refuse
    /// comme Android : une URL absolue ou relative au protocole enverrait la
    /// lecture vers un hôte auprès duquel personne ne s'est authentifié, et un
    /// chemin sans barre initiale n'est pas celui du contrat.
    @Test(arguments: [
        "https://ailleurs.example.net/api/v2/stream/x",
        "//ailleurs.example.net/api/v2/stream/x",
        "api/v2/stream/x",
        "",
    ])
    func refusesAStreamTicketThatIsNotARelativePath(url: String) throws {
        let payload = StreamTicketPayload(url: url, expiresAt: 0)

        #expect(throws: DecodingError.self) {
            try payload.ticket(origin: URL(string: "https://music.example.com")!)
        }
    }

    /// La marge prise avant l'échéance : à une minute de la fin, un ticket ne
    /// reçoit plus de nouvelle requête.
    @Test func callsAStreamTicketStaleAMinuteBeforeItExpires() {
        let expiry = Date(timeIntervalSince1970: 10_000)
        let ticket = StreamTicket(url: URL(string: "https://music.example.com/api/v2/stream/x")!, expiresAt: expiry)

        #expect(!ticket.isStale(at: expiry.addingTimeInterval(-StreamTicket.margin - 1)))
        #expect(ticket.isStale(at: expiry.addingTimeInterval(-StreamTicket.margin)))
        #expect(ticket.isStale(at: expiry.addingTimeInterval(1)))
    }

    private func decode<Payload: Decodable>(_ type: Payload.Type, _ json: String) throws -> Payload {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }
}

/// Des corps de réponse du catalogue, champ pour champ ceux que le serveur
/// sérialise (`src/services/model/catalog.rs`), y compris ceux qu'on ignore.
///
/// Partagés avec `CatalogClientTests`, qui les sert par `StubServer`.
nonisolated enum CatalogJSON {

    static let albumID = "0b6f1e7c-5a8e-4f8b-9d2a-1c3e5f7a9b01"
    static let artistID = "7d1c2b3a-4e5f-4a6b-8c9d-0e1f2a3b4c5d"
    static let songID = "3f2e1d0c-9b8a-4765-8432-10fedcba9876"
    static let libraryID = "11111111-2222-4333-8444-555555555555"

    /// Un ticket scellé tel que le serveur le forme : de l'URL-safe base64.
    static let sealedTicket = "v1.AbCdEf-_0123456789"

    /// `StreamTicketResponse`.
    static let streamTicket = """
        {
          "url": "/api/v2/stream/\(sealedTicket)",
          "expires_at": 1787000000500
        }
        """

    static let album = """
        {
          "id": "\(albumID)",
          "library_id": "\(libraryID)",
          "title": "Homogenic",
          "artist": "Björk",
          "artist_id": "\(artistID)",
          "artwork_hash": "a1b2c3",
          "year": 1997,
          "is_compilation": false,
          "musicbrainz_id": null,
          "sort_name": null,
          "artists": [{ "id": "\(artistID)", "name": "Björk" }],
          "genres": ["Electronic"],
          "original_release_date": "1997-09-22",
          "release_date": "1997-09-22",
          "release_types": ["album"],
          "release_group": "album",
          "record_labels": ["One Little Indian"],
          "disc_titles": [],
          "created_at": 1700000000000,
          "starred_at": null,
          "user_rating": null,
          "play_count": 3,
          "last_played_at": null,
          "song_count": 10,
          "duration_ms": 2609000
        }
        """

    static let bareAlbum = """
        {
          "id": "\(albumID)",
          "library_id": "\(libraryID)",
          "title": "Sans titre",
          "artist": null,
          "artist_id": null,
          "artwork_hash": null,
          "year": null,
          "is_compilation": false,
          "artists": [],
          "genres": [],
          "release_types": [],
          "release_group": "album",
          "record_labels": [],
          "disc_titles": [],
          "created_at": 0,
          "play_count": 0,
          "song_count": 1,
          "duration_ms": 1000
        }
        """

    static let artistItem = """
        {
          "id": "\(artistID)",
          "library_id": "\(libraryID)",
          "name": "Björk",
          "artwork_hash": "d4e5f6",
          "musicbrainz_id": null,
          "sort_name": null,
          "starred_at": null,
          "user_rating": null,
          "roles": ["artist", "albumartist"]
        }
        """

    static let artistSummary = """
        {
          "id": "\(artistID)",
          "library_id": "\(libraryID)",
          "name": "Björk",
          "artwork_hash": "d4e5f6",
          "musicbrainz_id": null,
          "sort_name": null,
          "starred_at": null,
          "user_rating": null,
          "roles": ["artist", "albumartist"],
          "album_count": 9
        }
        """

    static let song = """
        {
          "id": "\(songID)",
          "library_id": "\(libraryID)",
          "album_id": "\(albumID)",
          "title": "Jóga",
          "album": "Homogenic",
          "artist": "Björk",
          "artist_id": "\(artistID)",
          "genre": "Electronic",
          "year": 1997,
          "track": 2,
          "disc": 1,
          "duration_ms": 305000,
          "bitrate": 256,
          "codec": "aac",
          "suffix": "m4a",
          "size": 9800000,
          "artwork_hash": "a1b2c3",
          "full_hash": "\(String(repeating: "0", count: 64))",
          "created_at": 1700000000000,
          "starred_at": null,
          "user_rating": null,
          "play_count": 0,
          "last_played_at": null,
          "artists": [{ "id": "\(artistID)", "name": "Björk" }],
          "genres": ["Electronic"],
          "album_artist": "Björk",
          "album_artist_id": "\(artistID)",
          "album_artists": [{ "id": "\(artistID)", "name": "Björk" }],
          "contributors": [],
          "isrc": [],
          "moods": [],
          "explicit_status": null,
          "clip": null,
          "replay_gain_track_gain": -6.5
        }
        """

    /// `AlbumDetail` : les champs de l'album aplatis, puis `songs`.
    static let albumDetail = String(album.dropLast()) + #", "songs": [\#(song)] }"#

    static let artistDetail = String(artistSummary.dropLast())
        + #", "albums": [\#(album)], "appears_on": [\#(appearance)] }"#

    static let artistDetailWithoutAppearances = String(artistSummary.dropLast()) + #", "albums": [\#(album)] }"#

    static let search = #"{ "artists": [\#(artistItem)], "albums": [\#(album)], "songs": [\#(song)] }"#

    private static let appearance = album
        .replacingOccurrences(of: "\"Homogenic\"", with: "\"Split\"")
        .replacingOccurrences(of: albumID, with: "99999999-8888-4777-8666-555555555555")
}
