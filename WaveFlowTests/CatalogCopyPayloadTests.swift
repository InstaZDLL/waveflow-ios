import Foundation
import Testing
@testable import WaveFlow

/// Ce que la copie lit des réponses du serveur, champ pour champ. Les formes
/// viennent de son code (`services/model/catalog.rs`,
/// `storage/catalog/libraries.rs`).
struct CatalogCopyPayloadTests {

    @Test func readsASongWithAllItsCredits() throws {
        let page = try page(of: .songs, in: Data("[\(song())]".utf8))

        let copied = try #require(page.records.songs.first)
        #expect(page.count == 1)
        #expect(copied.song.title == "Popping")
        #expect(copied.song.trackNumber == 2)
        #expect(copied.song.discNumber == 1)
        #expect(copied.libraryID == "lib")
        // L'artiste principal d'abord, et chacun une fois.
        #expect(copied.artistIDs == ["a1", "a2"])
        // Un artiste déjà crédité comme tel ne l'est pas une seconde fois.
        #expect(copied.otherCreditIDs == ["a3", "a4"])
        #expect(copied.addedAtMs == 1_700_000_000_000)
        #expect(copied.fullHash == "f00d")
    }

    /// Un autre fichier d'un titre : compté, pour que l'`offset` avance, mais
    /// pas gardé (C2).
    @Test func anotherVersionIsCountedButNotKept() throws {
        let page = try page(of: .songs, in: Data("[\(song("s1-bis", versionOf: "\"s1\"")), \(song())]".utf8))

        #expect(page.count == 2)
        #expect(page.records.songs.map(\.id) == ["s1"])
    }

    /// Chaque ligne pèse sa taille, au taux de compression de la page : ni
    /// virgule, ni blanc entre deux lignes, ni accolade d'une chaîne n'y
    /// changent rien.
    @Test func weighsEachRowAtThePagesRate() throws {
        let rows = [
            #"{"id": "a1", "library_id": "lib", "name": "A }],[ \"\\"}"#,
            #"{"id":"a2","library_id":"lib","name":"É","roles":["x","y"]}"#,
        ]
        let body = Data("[ \(rows[0]) ,\n\(rows[1])]".utf8)
        #expect(CatalogListPayload.rowSizes(in: body) == rows.map(\.utf8.count))
        #expect(CatalogListPayload.rowSizes(in: Data("[ ]".utf8)).isEmpty)

        let page = try CatalogListPayload.page(of: .artists, in: body, received: Int64(body.count) / 2)

        let rate = Double(body.count / 2) / Double(body.count)
        #expect(page.weight.rows == 2)
        #expect(page.weight.total == Double(rows[0].utf8.count + rows[1].utf8.count) * rate)
        #expect(page.weight.heaviest == Double(rows.map(\.utf8.count).max()!) * rate)
    }

    @Test func countsTheSongsOfTheFolders() throws {
        func count(_ json: String) throws -> Int {
            try JSONDecoder().decode(LibraryFoldersPayload.self, from: Data(json.utf8)).songCount
        }
        #expect(try count(#"{"folders": [{"id": "f", "track_count": 4}, {"track_count": 5}], "unfiled_track_count": 3}"#) == 12)
        // Un compte manquant ou absurde n'est pas une petite bibliothèque.
        for json in [
            #"{"folders": []}"#,
            #"{"unfiled_track_count": 3}"#,
            #"{"folders": [{"track_count": -4}], "unfiled_track_count": 9}"#,
            #"{"folders": [{"track_count": 9223372036854775807}], "unfiled_track_count": 9}"#,
        ] {
            #expect(throws: DecodingError.self, "\(json)") { try count(json) }
        }
    }

    private func page(of list: CatalogList, in body: Data) throws -> CatalogRecordsPage {
        try CatalogListPayload.page(of: list, in: body, received: Int64(body.count))
    }

    @Test func readsAlbumsAndArtists() throws {
        let albums = try page(of: .albums, in: Data("""
            [{"id": "al1", "library_id": "lib", "title": "IM NAYEON", "artist": "NAYEON", "artist_id": "a1",
              "artists": [{"id": "a1", "name": "NAYEON"}, {"id": "a2", "name": "Felix"}], "year": 2022,
              "song_count": 7, "duration_ms": 1, "release_group": "ep", "created_at": 5, "artwork_hash": "h"}]
            """.utf8))
        let album = try #require(albums.records.albums.first)
        #expect(album.artistIDs == ["a1", "a2"])
        #expect(album.releaseGroup == .ep)
        #expect(album.addedAtMs == 5)
        #expect(album.libraryID == "lib")

        let artists = try page(of: .artists, in: Data("""
            [{"id": "a1", "library_id": "lib", "name": "NAYEON", "artwork_hash": null, "album_count": 1}]
            """.utf8))
        #expect(artists.records.artists == [CopiedArtist(id: "a1", libraryID: "lib", name: "NAYEON", artworkHash: nil)])
    }

    @Test func readsTheLibrariesAndTheirHead() throws {
        let body = Data(#"[{"id": "lib", "name": "Musique", "role": "owner", "events_cursor": 0}]"#.utf8)
        #expect(try JSONDecoder().decode([LibraryPayload].self, from: body).map(\.library)
            == [RemoteLibrary(id: "lib", name: "Musique", head: 0)])
        // Une tête absente n'est pas zéro : toute copie passerait pour périmée.
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LibraryPayload.self, from: Data(#"{"id": "lib", "name": "Musique"}"#.utf8))
        }
    }

    @Test func readsAnEventsPage() throws {
        let page = try JSONDecoder().decode(LibraryEventsPayload.self, from: Data("""
            {"events": [
               {"cursor": 8, "entity_type": "track", "entity_id": "s1", "action": "upsert", "payload": {}},
               {"cursor": 9, "entity_type": "album", "entity_id": "al1", "action": "delete", "payload": null},
               {"cursor": 10, "entity_type": "hologramme", "entity_id": "x", "action": "upsert"}],
             "next_cursor": 10, "has_more": true, "purged_through": 3}
            """.utf8)).page

        #expect(page == LibraryEventsPage(
            events: [
                .init(entity: ServerEntity(.track, id: "s1"), isRemoval: false),
                .init(entity: ServerEntity(.album, id: "al1"), isRemoval: true),
            ],
            nextCursor: 10,
            hasMore: true,
        ))
    }

    /// Les identifiants d'une relecture, et les paquets que le serveur accepte.
    @Test func splitsIdentifiersIntoChunks() throws {
        let ids = CatalogRecordIDs(songs: Set((0..<1_001).map(String.init)), albums: ["al1"])

        let chunks = ids.chunks(of: 500)

        #expect(chunks.map(\.songs.count) == [500, 500, 1])
        #expect(chunks.map(\.albums.count) == [1, 0, 0])
        #expect(chunks.reduce(CatalogRecordIDs()) { $0.union($1) } == ids)
        #expect(CatalogRecordIDs().chunks(of: 500).isEmpty)

        let body = try JSONEncoder().encode(CatalogLookupBody(CatalogRecordIDs(songs: ["b", "a"])))
        #expect(try JSONDecoder().decode([String: [String]].self, from: body)
            == ["tracks": ["a", "b"], "albums": [], "artists": []])
    }

    private func song(_ id: String = "s1", versionOf: String = "null") -> String {
        """
        {"id": "\(id)", "library_id": "lib", "title": "Popping", "artist": "NAYEON", "artist_id": "a1",
         "artists": [{"id": "a1", "name": "NAYEON"}, {"id": "a2", "name": "Felix"}],
         "album": "IM NAYEON", "album_id": "al1", "album_artist_id": "a1",
         "album_artists": [{"id": "a1", "name": "NAYEON"}, {"id": "a3", "name": "JYP"}],
         "contributors": [{"role": "composer", "sub_role": null, "artist": {"id": "a4", "name": "Kenzie"}},
                          {"role": "lyricist", "sub_role": null, "artist": {"id": "a2", "name": "Felix"}}],
         "year": 2022, "track": 2, "disc": 1, "duration_ms": 180000, "artwork_hash": "h",
         "created_at": 1700000000000, "full_hash": "f00d", "version_of": \(versionOf)}
        """
    }
}
