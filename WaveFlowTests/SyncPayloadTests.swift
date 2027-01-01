import Foundation
import Testing
@testable import WaveFlow

/// Les corps de la synchronisation, tels que le serveur les rend
/// (`src/api/sync/mod.rs`, `src/storage/sync/mod.rs`,
/// `src/services/model/personal.rs`), lus en types du domaine.
struct SyncPayloadTests {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(json.utf8))
    }

    /// Un instantané complet : partages et file ne sont pas lus ; d'un signet, seul l'identifiant de sa piste est gardé.
    @Test func readsASnapshot() throws {
        let snapshot = try decode(SnapshotPayload.self, """
        {
          "cursor": 42,
          "playlists": [{
            "id": "p", "owner_id": "o", "owner_username": "nayeon", "name": "Été", "comment": null,
            "public": true, "created_at": 1, "updated_at": 1700000002500, "cover_version": "c1",
            "songs": [
              {"id": "t2", "title": "Jóga", "album_id": "a1", "duration_ms": 300500, "suffix": "flac"},
              {"id": "t2", "title": "Jóga", "album_id": "a1", "duration_ms": 300500, "suffix": "flac"}
            ]
          }],
          "favorites": [{"entity_type": "album", "entity_id": "a1", "starred_at": 1700000000123}],
          "ratings": [{"entity_type": "track", "entity_id": "t1", "rating": 4, "updated_at": 1700000000000}],
          "queue": null,
          "history": [{"track_id": "t1", "submission": true, "played_at": 1700000001000}],
          "shares": [],
          "bookmarks": [{
            "position_ms": 95000, "comment": null, "created_at": 1, "updated_at": 2,
            "song": {"id": "t2", "title": "Jóga", "album_id": "a1", "duration_ms": 300000}
          }]
        }
        """).snapshot

        let joga = RemoteSong(
            id: "t2",
            title: "Jóga",
            artist: nil,
            artistId: nil,
            album: nil,
            albumId: "a1",
            year: nil,
            trackNumber: nil,
            discNumber: nil,
            durationMs: 300_500,
            artworkHash: nil,
        )
        #expect(snapshot == SyncSnapshot(
            cursor: 42,
            favorites: [.init(entityType: "album", entityID: "a1", starredAtMs: 1_700_000_000_123)],
            ratings: [.init(entityType: "track", entityID: "t1", rating: 4)],
            history: [.init(trackID: "t1", submission: true, playedAtMs: 1_700_000_001_000)],
            bookmarks: [.init(trackID: "t2", positionMs: 95_000, comment: nil, updatedAtMs: 2)],
            playlists: [ServerPlaylistDetail(
                playlist: ServerPlaylist(
                    id: "p",
                    name: "Été",
                    comment: nil,
                    isPublic: true,
                    updatedAt: Date(timeIntervalSince1970: 1_700_000_002.5),
                    songCount: 2,
                    duration: 601,
                    coverVersion: "c1",
                    artworkHash: nil,
                ),
                songs: [joga, joga],
            )],
        ))
    }

    /// Une playlist sans ses titres n'est pas une playlist vide : la lire
    /// ainsi viderait celle de l'appareil.
    @Test func playlistWithoutSongsFieldIsUnreadable() {
        #expect(throws: DecodingError.self) {
            try decode(PlaylistPayload.self, #"{"id": "p", "name": "Été", "public": false, "updated_at": 1}"#)
        }
    }

    /// Un instantané sans curseur ne dit pas d'où reprendre : illisible.
    @Test func snapshotWithoutCursorIsUnreadable() {
        #expect(throws: DecodingError.self) { try decode(SnapshotPayload.self, #"{"favorites": []}"#) }
    }

    /// Une page du journal ; un corps qui n'est pas un objet se lit comme
    /// un objet vide (D4), et les champs propres au serveur sont ignorés.
    @Test func readsAPageOfChanges() throws {
        let page = try decode(ChangesPayload.self, """
        {
          "changes": [
            {
              "cursor": 7, "event_id": "e", "operation_id": "o", "origin_device_id": null,
              "entity_type": "favorite", "entity_id": "a1", "action": "upsert",
              "payload": {"entity_type": "album", "entity_id": "a1", "starred": true},
              "changed_at": 1700000000000
            },
            {
              "cursor": 8, "event_id": "e", "operation_id": "o", "origin_device_id": null,
              "entity_type": "bookmark", "entity_id": "t1", "action": "delete",
              "payload": null, "changed_at": 1700000000001
            },
            {
              "cursor": 9, "event_id": "e", "operation_id": "o", "origin_device_id": null,
              "entity_type": "rating", "entity_id": "t1", "action": "upsert",
              "payload": [1, 2], "changed_at": 1700000000002
            }
          ],
          "next_cursor": 9,
          "has_more": true
        }
        """).page

        #expect(page.nextCursor == 9)
        #expect(page.hasMore)
        // Arrêté ici plutôt qu'aux indices suivants, qui feraient tomber tout
        // le processus de test.
        try #require(page.changes.map(\.entityType) == ["favorite", "bookmark", "rating"])
        #expect(page.changes[0].payload == [
            "entity_type": .string("album"), "entity_id": .string("a1"), "starred": .bool(true),
        ])
        #expect(page.changes[0].changedAtMs == 1_700_000_000_000)
        #expect(page.changes[1].payload == [:])
        #expect(page.changes[2].payload == [:])
    }

    /// Les nombres du journal se lisent en entiers exacts : un horodatage en
    /// millisecondes reste juste, une note décimale n'est pas une note, et
    /// une position au-delà de 2⁵³, qu'un `Double` arrondirait, garde son
    /// dernier chiffre.
    @Test func numbersReadAsExactIntegers() throws {
        let value = try decode(
            JSONValue.self,
            #"{"played_at": 1700000001234, "rating": 2.5, "ok": true, "position_ms": 9007199254740993}"#,
        )
        guard case .object(let fields) = value else { Issue.record("pas un objet"); return }

        #expect(fields["played_at"]?.int64Value == 1_700_000_001_234)
        #expect(fields["rating"]?.int64Value == nil)
        #expect(fields["ok"]?.boolValue == true)
        #expect(fields["position_ms"]?.int64Value == 9_007_199_254_740_993)
    }

    /// L'accusé, champ pour champ (`SyncAckRequest`).
    @Test func writesTheAcknowledgement() throws {
        let body = try JSONEncoder().encode(AckPayload(deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!, cursor: 12))
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(object["cursor"] as? Int == 12)
        #expect((object["device_id"] as? String)?.uppercased() == "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")
    }
}
