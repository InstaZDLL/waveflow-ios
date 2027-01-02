import Foundation

// Ce que la copie du catalogue lit de `/api/v2`, en plus de ce qu'en lisent
// les écrans (`CatalogPayload.swift`) : la bibliothèque, tous les crédits, la
// date d'ajout, l'empreinte du fichier.
//
// Les noms sont ceux de `src/services/model/catalog.rs` et
// `src/storage/catalog/libraries.rs` du serveur. Rien que Foundation : la
// lecture se vérifie dans le harnais Linux.

/// `LibraryAccess`, dont seuls le nom et la tête du flux servent.
nonisolated struct LibraryPayload: Decodable, Sendable {

    let id: String
    let name: String

    /// Exigé : pris pour zéro, un serveur qui ne le rendrait pas ferait passer
    /// toute copie pour périmée (C6).
    let eventsCursor: Int64

    var library: RemoteLibrary { RemoteLibrary(id: id, name: name, head: eventsCursor) }

    private enum CodingKeys: String, CodingKey {
        case id, name
        case eventsCursor = "events_cursor"
    }
}

/// `ArtistRef`.
nonisolated private struct ArtistRefPayload: Decodable, Sendable {
    let id: String
}

/// `Contributor`.
nonisolated private struct ContributorPayload: Decodable, Sendable {
    let artist: ArtistRefPayload
}

/// `SongItem`, tel que la copie le garde.
nonisolated struct CopiedSongPayload: Decodable, Sendable {

    /// `nil` pour un autre fichier d'un titre que la copie a déjà
    /// (`version_of`, RFC-036) : les listes ne le rendent pas, une relecture
    /// par identifiant si, et il sort alors de la copie (C2).
    let copied: CopiedSong?

    init(from decoder: any Decoder) throws {
        let song = try SongPayload(from: decoder).song
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decodeIfPresent(String.self, forKey: .versionOf) == nil else {
            copied = nil
            return
        }
        let artists = try container.decodeIfPresent([ArtistRefPayload].self, forKey: .artists) ?? []
        let albumArtistID = try container.decodeIfPresent(String.self, forKey: .albumArtistID)
        let albumArtists = try container.decodeIfPresent([ArtistRefPayload].self, forKey: .albumArtists) ?? []
        let contributors = try container.decodeIfPresent([ContributorPayload].self, forKey: .contributors) ?? []

        let artistIDs = unique([song.artistId], artists.map(\.id))
        let credits = unique([albumArtistID], albumArtists.map(\.id) + contributors.map(\.artist.id))
        copied = CopiedSong(
            song: song,
            libraryID: try container.decode(String.self, forKey: .libraryID),
            artistIDs: artistIDs,
            otherCreditIDs: credits.filter { !artistIDs.contains($0) },
            addedAtMs: try container.decodeIfPresent(Int64.self, forKey: .createdAt),
            fullHash: try container.decodeIfPresent(String.self, forKey: .fullHash),
        )
    }

    private enum CodingKeys: String, CodingKey {
        case artists, contributors
        case libraryID = "library_id"
        case albumArtistID = "album_artist_id"
        case albumArtists = "album_artists"
        case createdAt = "created_at"
        case fullHash = "full_hash"
        case versionOf = "version_of"
    }
}

/// `AlbumItem`, tel que la copie le garde.
nonisolated struct CopiedAlbumPayload: Decodable, Sendable {

    let copied: CopiedAlbum

    init(from decoder: any Decoder) throws {
        let album = try AlbumPayload(from: decoder).album
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let artists = try container.decodeIfPresent([ArtistRefPayload].self, forKey: .artists) ?? []
        copied = CopiedAlbum(
            id: album.id,
            libraryID: try container.decode(String.self, forKey: .libraryID),
            title: album.title,
            artist: album.artist,
            artistId: album.artistId,
            artistIDs: unique([album.artistId], artists.map(\.id)),
            year: album.year,
            releaseGroup: album.releaseGroup,
            addedAtMs: try container.decodeIfPresent(Int64.self, forKey: .createdAt),
            artworkHash: album.artworkHash,
        )
    }

    private enum CodingKeys: String, CodingKey {
        case artists
        case libraryID = "library_id"
        case createdAt = "created_at"
    }
}

/// `ArtistSummary`, tel que la copie le garde.
nonisolated struct CopiedArtistPayload: Decodable, Sendable {

    let id: String
    let libraryID: String
    let name: String
    let artworkHash: String?

    var copied: CopiedArtist {
        CopiedArtist(id: id, libraryID: libraryID, name: name, artworkHash: artworkHash)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name
        case libraryID = "library_id"
        case artworkHash = "artwork_hash"
    }
}

/// `CatalogLookupResult`.
nonisolated struct CatalogLookupPayload: Decodable, Sendable {

    let tracks: [CopiedSongPayload]
    let albums: [CopiedAlbumPayload]
    let artists: [CopiedArtistPayload]

    var records: CatalogRecords {
        CatalogRecords(
            songs: tracks.compactMap(\.copied),
            albums: albums.map(\.copied),
            artists: artists.map(\.copied),
        )
    }
}

/// `CatalogLookupRequest`.
nonisolated struct CatalogLookupBody: Encodable, Sendable {

    let tracks: [String]
    let albums: [String]
    let artists: [String]

    init(_ ids: CatalogRecordIDs) {
        tracks = ids.songs.sorted()
        albums = ids.albums.sorted()
        artists = ids.artists.sorted()
    }
}

/// Une page de `GET /api/v2/libraries/{id}/events` (RFC-007).
nonisolated struct LibraryEventsPayload: Decodable, Sendable {

    private struct Event: Decodable, Sendable {
        let entityType: String
        let entityId: String
        let action: String

        enum CodingKeys: String, CodingKey {
            case action
            case entityType = "entity_type"
            case entityId = "entity_id"
        }
    }

    private let events: [Event]
    private let nextCursor: Int64
    private let hasMore: Bool

    /// Une sorte d'entité inconnue est ignorée, comme le veut le contrat ; une
    /// action inconnue fait relire l'entité, ce qui vaut pour toutes.
    var page: LibraryEventsPage {
        LibraryEventsPage(
            events: events.compactMap { event in
                ServerEntityKind(rawValue: event.entityType).map {
                    LibraryEventsPage.Event(
                        entity: ServerEntity($0, id: event.entityId),
                        isRemoval: event.action == "delete",
                    )
                }
            },
            nextCursor: nextCursor,
            hasMore: hasMore,
        )
    }

    private enum CodingKeys: String, CodingKey {
        case events
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }
}

/// Une page d'une liste du catalogue, lue pour la copie.
nonisolated enum CatalogListPayload {

    static func page(of list: CatalogList, in body: Data) throws -> CatalogRecordsPage {
        let decoder = JSONDecoder()
        switch list {
        case .songs:
            let rows = try decoder.decode([CopiedSongPayload].self, from: body)
            return CatalogRecordsPage(records: CatalogRecords(songs: rows.compactMap(\.copied)), count: rows.count)
        case .albums:
            let rows = try decoder.decode([CopiedAlbumPayload].self, from: body)
            return CatalogRecordsPage(records: CatalogRecords(albums: rows.map(\.copied)), count: rows.count)
        case .artists:
            let rows = try decoder.decode([CopiedArtistPayload].self, from: body)
            return CatalogRecordsPage(records: CatalogRecords(artists: rows.map(\.copied)), count: rows.count)
        }
    }
}

/// `first` s'il existe, puis `others`, chacun une fois et dans l'ordre.
nonisolated private func unique(_ first: [String?], _ others: [String]) -> [String] {
    var seen: Set<String> = []
    return (first.compactMap(\.self) + others).filter { seen.insert($0).inserted }
}
