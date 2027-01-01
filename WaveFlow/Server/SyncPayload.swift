import Foundation

// Les corps de la synchronisation, tels que le serveur les rend, lus en types
// du domaine (`Model/PersonalDataSource.swift`). Sans réseau : ils se lisent
// et s'éprouvent sous Linux, comme `CatalogPayload.swift`.
//
/// `SyncSnapshot` côté serveur. Partages et file de lecture ne sont pas lus
/// (PL7) : un champ absent ou d'une forme inattendue n'y fait pas échouer
/// l'instantané.
nonisolated struct SnapshotPayload: Decodable, Sendable {

    let cursor: Int64
    let favorites: [Favorite]
    let ratings: [Rating]
    let history: [Listen]
    let bookmarks: [Bookmark]
    let playlists: [PlaylistPayload]

    struct Favorite: Decodable, Sendable {
        let entityType: String
        let entityId: String
        let starredAt: Int64

        private enum CodingKeys: String, CodingKey {
            case entityType = "entity_type"
            case entityId = "entity_id"
            case starredAt = "starred_at"
        }
    }

    struct Rating: Decodable, Sendable {
        let entityType: String
        let entityId: String
        let rating: Int

        private enum CodingKeys: String, CodingKey {
            case entityType = "entity_type"
            case entityId = "entity_id"
            case rating
        }
    }

    struct Listen: Decodable, Sendable {
        let trackId: String
        let submission: Bool
        let playedAt: Int64

        private enum CodingKeys: String, CodingKey {
            case trackId = "track_id"
            case submission
            case playedAt = "played_at"
        }
    }

    /// `BookmarkItem` : la piste entière (`SongItem`), dont seul
    /// l'identifiant est lu.
    struct Bookmark: Decodable, Sendable {
        let positionMs: Int64
        let comment: String?
        let updatedAt: Int64
        let song: Song

        struct Song: Decodable, Sendable {
            let id: String
        }

        private enum CodingKeys: String, CodingKey {
            case positionMs = "position_ms"
            case comment
            case updatedAt = "updated_at"
            case song
        }
    }

    private enum CodingKeys: String, CodingKey {
        case cursor, favorites, ratings, history, bookmarks, playlists
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try container.decode(Int64.self, forKey: .cursor)
        favorites = try container.decodeIfPresent([Favorite].self, forKey: .favorites) ?? []
        ratings = try container.decodeIfPresent([Rating].self, forKey: .ratings) ?? []
        history = try container.decodeIfPresent([Listen].self, forKey: .history) ?? []
        bookmarks = try container.decodeIfPresent([Bookmark].self, forKey: .bookmarks) ?? []
        playlists = try container.decodeIfPresent([PlaylistPayload].self, forKey: .playlists) ?? []
    }

    var snapshot: SyncSnapshot {
        SyncSnapshot(
            cursor: cursor,
            favorites: favorites.map { .init(entityType: $0.entityType, entityID: $0.entityId, starredAtMs: $0.starredAt) },
            ratings: ratings.map { .init(entityType: $0.entityType, entityID: $0.entityId, rating: $0.rating) },
            history: history.map { .init(trackID: $0.trackId, submission: $0.submission, playedAtMs: $0.playedAt) },
            bookmarks: bookmarks.map {
                .init(trackID: $0.song.id, positionMs: $0.positionMs, comment: $0.comment, updatedAtMs: $0.updatedAt)
            },
            playlists: playlists.map(\.detail),
        )
    }
}

/// `PlaylistItem` : dans l'instantané et à `GET /playlists/{id}`.
nonisolated struct PlaylistPayload: Decodable, Sendable {

    let id: String
    let name: String
    let comment: String?
    let isPublic: Bool
    let updatedAt: Int64

    /// Absent d'un serveur d'avant les pochettes de playlist.
    let coverVersion: String?
    let songs: [SongPayload]

    var detail: ServerPlaylistDetail {
        ServerPlaylistDetail(
            playlist: ServerPlaylist(
                id: id,
                name: name,
                comment: comment,
                isPublic: isPublic,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(updatedAt) / 1000),
                songCount: songs.count,
                duration: songs.reduce(0) { $0 + TimeInterval($1.durationMs) / 1000 },
                coverVersion: coverVersion,
                artworkHash: songs.first?.artworkHash,
            ),
            songs: songs.map(\.song),
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, comment, songs
        case isPublic = "public"
        case updatedAt = "updated_at"
        case coverVersion = "cover_version"
    }
}

/// `SyncPage` côté serveur.
nonisolated struct ChangesPayload: Decodable, Sendable {

    let changes: [Change]
    let nextCursor: Int64
    let hasMore: Bool

    /// `SyncChange` : `event_id`, `operation_id` et `origin_device_id` ne
    /// sont pas lus — ce client applique de nouveau ses propres écritures,
    /// sans effet sur la projection (D22).
    struct Change: Decodable, Sendable {
        let entityType: String
        let entityId: String
        let action: String
        let payload: JSONValue?
        let changedAt: Int64

        private enum CodingKeys: String, CodingKey {
            case entityType = "entity_type"
            case entityId = "entity_id"
            case action
            case payload
            case changedAt = "changed_at"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case changes
        case nextCursor = "next_cursor"
        case hasMore = "has_more"
    }

    var page: SyncChangesPage {
        SyncChangesPage(
            changes: changes.map { change in
                // Un corps qui n'est pas un objet se lit comme un objet vide :
                // c'est ce changement seul qui sera jugé (D4).
                let payload: [String: JSONValue] = if case .object(let fields)? = change.payload { fields } else { [:] }
                return RawSyncChange(
                    entityType: change.entityType,
                    entityID: change.entityId,
                    action: change.action,
                    payload: payload,
                    changedAtMs: change.changedAt,
                )
            },
            nextCursor: nextCursor,
            hasMore: hasMore,
        )
    }
}

/// `SyncAckRequest`.
nonisolated struct AckPayload: Encodable, Sendable {
    let deviceId: UUID
    let cursor: Int64

    private enum CodingKeys: String, CodingKey {
        case deviceId = "device_id"
        case cursor
    }
}

extension JSONValue: Decodable {

    nonisolated init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            // Avant `Double` : lu d'abord en `Double`, `9007199254740993`
            // deviendrait `9007199254740992`. Un nombre à fraction ou hors
            // d'`Int64` n'est pas lu ici, et passe en `Double`.
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }
}

/// `QueueItem`, réduite à sa révision : ses titres ne servent pas à l'envoi.
nonisolated struct PlayQueueRevisionPayload: Decodable {

    /// Absente d'un serveur d'avant elle.
    let revision: Int64?

    /// Hors bornes, la réponse est illisible : la nôtre nomme la révision
    /// suivante une fois remise, et le serveur compte depuis 0.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        revision = try container.decodeIfPresent(Int64.self, forKey: .revision)
        if let revision, !(0..<Int64.max).contains(revision) {
            throw DecodingError.dataCorruptedError(forKey: .revision, in: container, debugDescription: "Révision hors bornes")
        }
    }

    private enum CodingKeys: String, CodingKey { case revision }
}
