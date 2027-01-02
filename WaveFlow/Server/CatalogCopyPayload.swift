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

    /// - Parameter received: ce que `body` a pesé sur le réseau, compressé.
    static func page(of list: CatalogList, in body: Data, received: Int64) throws -> CatalogRecordsPage {
        let decoder = JSONDecoder()
        func page(_ records: CatalogRecords, _ count: Int) -> CatalogRecordsPage {
            let weight = CatalogPageWeight(sizes: rowSizes(in: body), body: body.count, received: received)
            return CatalogRecordsPage(records: records, count: count, weight: weight)
        }
        switch list {
        case .songs:
            let rows = try decoder.decode([CopiedSongPayload].self, from: body)
            return page(CatalogRecords(songs: rows.compactMap(\.copied)), rows.count)
        case .albums:
            let rows = try decoder.decode([CopiedAlbumPayload].self, from: body)
            return page(CatalogRecords(albums: rows.map(\.copied)), rows.count)
        case .artists:
            let rows = try decoder.decode([CopiedArtistPayload].self, from: body)
            return page(CatalogRecords(artists: rows.map(\.copied)), rows.count)
        }
    }

    /// La taille de chaque élément du tableau `body`, en octets. Le corps vient
    /// d'être décodé, il est donc bien formé : suivre les chaînes et la
    /// profondeur suffit, sans décoder chaque ligne une seconde fois.
    static func rowSizes(in body: Data) -> [Int] {
        var sizes: [Int] = []
        var depth = 0, size = 0
        var isInString = false, isEscaped = false
        for byte in body {
            if isInString {
                size += 1
                if isEscaped { isEscaped = false }
                else if byte == UInt8(ascii: "\\") { isEscaped = true }
                else if byte == UInt8(ascii: "\"") { isInString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                if depth > 0 { size += 1 }
                depth += 1
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                depth -= 1
                if depth > 0 { size += 1 }
            case UInt8(ascii: ",") where depth == 1:
                sizes.append(size)
                size = 0
            case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\r"), UInt8(ascii: "\t"):
                // Hors d'une chaîne, du blanc entre deux lignes n'est d'aucune.
                if depth > 1 { size += 1 }
            default:
                size += 1
                isInString = byte == UInt8(ascii: "\"")
            }
        }
        if size > 0 { sizes.append(size) }
        return sizes
    }
}

/// `FiledTree`, dont seuls les comptes servent : leur somme est le nombre de
/// titres de la bibliothèque.
nonisolated struct LibraryFoldersPayload: Decodable, Sendable {

    let songCount: Int

    private struct Folder: Decodable {
        let songCount: Int

        enum CodingKeys: String, CodingKey { case songCount = "track_count" }
    }

    /// Les deux champs sont exigés : manquants, l'estimation annoncerait moins
    /// que ce que le relevé coûtera.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let folders = try container.decode([Folder].self, forKey: .folders)
        var total = try container.decode(Int.self, forKey: .unfiled)
        var isReadable = total >= 0
        for folder in folders {
            let (sum, overflows) = total.addingReportingOverflow(folder.songCount)
            isReadable = isReadable && folder.songCount >= 0 && !overflows
            total = sum
        }
        guard isReadable else {
            throw DecodingError.dataCorruptedError(forKey: .folders, in: container, debugDescription: "Comptes illisibles.")
        }
        songCount = total
    }

    private enum CodingKeys: String, CodingKey {
        case folders
        case unfiled = "unfiled_track_count"
    }
}

/// `first` s'il existe, puis `others`, chacun une fois et dans l'ordre.
nonisolated private func unique(_ first: [String?], _ others: [String]) -> [String] {
    var seen: Set<String> = []
    return (first.compactMap(\.self) + others).filter { seen.insert($0).inserted }
}
