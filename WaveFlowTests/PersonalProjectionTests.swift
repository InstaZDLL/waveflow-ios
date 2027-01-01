import Foundation
import Testing
@testable import WaveFlow

/// La projection des données personnelles : la lecture du journal (D4, D7),
/// l'instantané (D2) et l'affichage des écritures en attente par-dessus
/// (D16). Les corps sont ceux que le serveur écrit dans son journal.
struct PersonalProjectionTests {

    private let account = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let track = ServerEntity(.track, id: "6f1c1d2e-0000-4000-8000-000000000001")
    private let album = ServerEntity(.album, id: "6f1c1d2e-0000-4000-8000-000000000002")
    private let trackID = "6f1c1d2e-0000-4000-8000-000000000003"

    private func change(
        _ type: String,
        _ action: String,
        id: String = "6f1c1d2e-0000-4000-8000-000000000001",
        _ payload: [String: JSONValue],
        at: Int64 = 1_000,
    ) -> RawSyncChange {
        RawSyncChange(entityType: type, entityID: id, action: action, payload: payload, changedAtMs: at)
    }

    private func favorite(_ action: String, _ entity: ServerEntity) -> RawSyncChange {
        change("favorite", action, id: entity.id, [
            "entity_type": .string(entity.kind.rawValue),
            "entity_id": .string(entity.id),
            "starred": .bool(action == "upsert"),
        ])
    }

    private func applied(_ raws: [RawSyncChange], to start: PersonalProjection = PersonalProjection()) -> PersonalProjection {
        var projection = start
        for raw in raws {
            if case .change(let change) = PersonalProjection.read(raw) { projection.apply(change) }
        }
        return projection
    }

    // MARK: - Le journal

    @Test func readsAFavoriteSetAndRemoved() {
        #expect(PersonalProjection.read(favorite("upsert", track)) == .change(.favoriteSet(track, at: Date(timeIntervalSince1970: 1))))
        #expect(PersonalProjection.read(favorite("delete", track)) == .change(.favoriteRemoved(track)))
    }

    /// Une sorte que ce client n'affiche pas s'ignore ; un favori sans sorte
    /// ne dit pas ce qu'il vise : illisible.
    @Test func favoriteOfUnknownKindIsIgnoredWithoutKindUnreadable() {
        #expect(PersonalProjection.read(change("favorite", "upsert", ["entity_type": .string("playlist")])) == .ignored)
        #expect(PersonalProjection.read(change("favorite", "upsert", [:])) == .unreadable)
    }

    @Test func readsRatings() {
        let set = change("rating", "upsert", id: album.id, ["entity_type": .string("album"), "rating": .number(4)])
        let zero = change("rating", "upsert", id: album.id, ["entity_type": .string("album"), "rating": .number(0)])
        let deleted = change("rating", "delete", id: album.id, ["entity_type": .string("album"), "rating": .number(0)])
        let tooHigh = change("rating", "upsert", id: album.id, ["entity_type": .string("album"), "rating": .number(6)])
        let missing = change("rating", "upsert", id: album.id, ["entity_type": .string("album")])

        #expect(PersonalProjection.read(set) == .change(.ratingSet(album, stars: 4)))
        #expect(PersonalProjection.read(zero) == .change(.ratingCleared(album)))
        #expect(PersonalProjection.read(deleted) == .change(.ratingCleared(album)))
        #expect(PersonalProjection.read(tooHigh) == .unreadable)
        #expect(PersonalProjection.read(missing) == .unreadable)
    }

    /// D7 : seule une écoute terminée compte ; le signal « en cours »
    /// s'ignore, et une écoute sans `submission` est illisible.
    @Test func keepsOnlyFinishedListens() {
        let finished = change("scrobble", "append", [
            "track_id": .string(trackID), "submission": .bool(true), "played_at": .number(5_000),
        ])
        let nowPlaying = change("scrobble", "upsert", [
            "track_id": .string(trackID), "submission": .bool(false), "played_at": .number(5_000),
        ])
        let unsaid = change("scrobble", "append", ["track_id": .string(trackID), "played_at": .number(5_000)])

        #expect(PersonalProjection.read(finished) == .change(.listened(ServerListen(
            trackID: trackID,
            playedAt: Date(timeIntervalSince1970: 5),
        ))))
        #expect(PersonalProjection.read(nowPlaying) == .ignored)
        #expect(PersonalProjection.read(unsaid) == .unreadable)
    }

    @Test func readsBookmarks() {
        let set = change("bookmark", "upsert", id: trackID, [
            "track_id": .string(trackID), "position_ms": .number(90_000), "comment": .null,
        ])
        let removed = change("bookmark", "delete", id: trackID, ["track_id": .string(trackID)])
        let negative = change("bookmark", "upsert", id: trackID, ["track_id": .string(trackID), "position_ms": .number(-1)])

        #expect(PersonalProjection.read(set) == .change(.bookmarkSet(
            trackID: trackID,
            positionMs: 90_000,
            comment: nil,
            at: Date(timeIntervalSince1970: 1),
        )))
        #expect(PersonalProjection.read(removed) == .change(.bookmarkRemoved(trackID: trackID)))
        #expect(PersonalProjection.read(negative) == .unreadable)
    }

    /// PL5 : une playlist changée est à relire, quel que soit son corps ;
    /// supprimée, elle sort.
    @Test func readsPlaylistChangesByTheirIdentifierAlone() {
        #expect(PersonalProjection.read(change("playlist", "upsert", id: "p1", [:])) == .playlistChanged(id: "p1"))
        #expect(PersonalProjection.read(change("playlist", "delete", id: "p1", [:])) == .change(.playlistRemoved(id: "p1")))
    }

    /// PL7 : partages et file de lecture s'ignorent ; une action inconnue d'un
    /// type connu aussi.
    @Test func ignoresWhatThisClientDoesNotKeep() {
        for type in ["share", "queue", "podcast"] {
            #expect(PersonalProjection.read(change(type, "upsert", [:])) == .ignored)
        }
        #expect(PersonalProjection.read(change("favorite", "merge", [:])) == .ignored)
        #expect(PersonalProjection.read(change("bookmark", "merge", [:])) == .ignored)
        #expect(PersonalProjection.read(change("playlist", "merge", [:])) == .ignored)
    }

    /// D4 : recevoir deux fois la même page ne change rien.
    @Test func applyingAPageTwiceChangesNothing() {
        let page = [
            favorite("upsert", track),
            favorite("upsert", album),
            change("scrobble", "append", ["track_id": .string(trackID), "submission": .bool(true), "played_at": .number(5_000)]),
            change("bookmark", "upsert", id: trackID, ["track_id": .string(trackID), "position_ms": .number(1)]),
        ]
        let once = applied(page)

        #expect(applied(page, to: once) == once)
        #expect(once.favorites.map(\.entity) == [album, track])
        #expect(once.history.count == 1)
        #expect(once.bookmarks.map(\.trackID) == [trackID])
        #expect(once.bookmarks.map(\.positionMs) == [1])
    }

    /// D7 : l'historique garde les 500 écoutes les plus récentes, dans
    /// l'ordre, même reçues dans le désordre.
    @Test func boundsTheHistoryToTheMostRecent() {
        var projection = PersonalProjection()
        for second in (0..<510).reversed() + [3, 700] {
            projection.apply(.listened(ServerListen(trackID: "t", playedAt: Date(timeIntervalSince1970: Double(second)))))
        }

        #expect(projection.history.count == 500)
        #expect(projection.history.first?.playedAt == Date(timeIntervalSince1970: 700))
        #expect(projection.history.last?.playedAt == Date(timeIntervalSince1970: 11))
    }

    /// Un favori ou un signet du journal prend sa place par sa date, comme
    /// Android qui trie à la lecture : une date plus ancienne qu'une entrée
    /// déjà là — horloges du serveur — ne passe pas devant. Un signet
    /// reposé quitte d'abord son ancienne place.
    @Test func journalPlacesFavoritesAndBookmarksByTheirDate() {
        let otherTrack = "6f1c1d2e-0000-4000-8000-000000000005"
        let start = PersonalProjection(snapshot: SyncSnapshot(
            cursor: 9,
            favorites: [.init(entityType: "track", entityID: track.id, starredAtMs: 5_000)],
            bookmarks: [
                .init(trackID: trackID, positionMs: 1, comment: nil, updatedAtMs: 7_000),
                .init(trackID: otherTrack, positionMs: 2, comment: nil, updatedAtMs: 5_000),
            ],
        ))
        let albumFavorite = change("favorite", "upsert", id: album.id, [
            "entity_type": .string("album"), "entity_id": .string(album.id), "starred": .bool(true),
        ], at: 3_000)
        let bookmark = change("bookmark", "upsert", id: trackID, [
            "track_id": .string(trackID), "position_ms": .integer(3),
        ], at: 4_000)

        let projection = applied([albumFavorite, bookmark], to: start)

        #expect(projection.favorites.map(\.entity) == [track, album])
        #expect(projection.bookmarks.map(\.trackID) == [otherTrack, trackID])
        #expect(projection.bookmarks.map(\.positionMs) == [2, 3])
    }

    /// À égalité d'instant, l'instantané garde l'ordre du serveur, et une
    /// écoute du journal, plus récente, passe devant (le serveur range à
    /// égalité par rang décroissant).
    @Test func journalListenGoesAheadOfTheSameInstant() {
        let start = PersonalProjection(snapshot: SyncSnapshot(
            cursor: 9,
            history: [
                .init(trackID: "premiere", submission: true, playedAtMs: 8_000),
                .init(trackID: "seconde", submission: true, playedAtMs: 8_000),
            ],
        ))
        #expect(start.history.map(\.trackID) == ["premiere", "seconde"])

        let projection = applied([
            change("scrobble", "append", [
                "track_id": .string("nouvelle"), "submission": .bool(true), "played_at": .integer(8_000),
            ]),
        ], to: start)

        #expect(projection.history.map(\.trackID) == ["nouvelle", "premiere", "seconde"])
    }

    // MARK: - L'instantané

    /// D2 : ce que ce client ne garde pas est retiré de l'instantané comme le
    /// journal l'ignore.
    @Test func snapshotKeepsWhatTheJournalWouldKeep() {
        let projection = PersonalProjection(snapshot: SyncSnapshot(
            cursor: 9,
            favorites: [
                .init(entityType: "track", entityID: track.id, starredAtMs: 1_000),
                .init(entityType: "playlist", entityID: "p", starredAtMs: 3_000),
                .init(entityType: "album", entityID: album.id, starredAtMs: 2_000),
            ],
            ratings: [
                .init(entityType: "album", entityID: album.id, rating: 3),
                .init(entityType: "album", entityID: "trop", rating: 9),
            ],
            history: [
                .init(trackID: trackID, submission: false, playedAtMs: 9_000),
                .init(trackID: trackID, submission: true, playedAtMs: 8_000),
            ],
            bookmarks: [.init(trackID: trackID, positionMs: 42_000, comment: "là", updatedAtMs: 7_000)],
        ))

        #expect(projection.favorites.map(\.entity) == [album, track])
        #expect(projection.ratings == [album: 3])
        #expect(projection.history == [ServerListen(trackID: trackID, playedAt: Date(timeIntervalSince1970: 8))])
        #expect(projection.bookmarks.map(\.positionMs) == [42_000])
        #expect(projection.bookmarks.first?.comment == "là")
    }

    // MARK: - L'affichage

    /// D16 : un cœur touché hors ligne reste plein, en tête, même si le
    /// serveur dit autre chose ; une note effacée en attente l'efface.
    @Test func pendingWritesShowOverTheProjection() throws {
        let projection = applied([
            favorite("upsert", album),
            favorite("upsert", track),
            change("rating", "upsert", id: album.id, [
                "entity_type": .string("album"), "entity_id": .string(album.id), "rating": .number(4),
            ]),
        ])
        try #require(projection.ratings[album] == 4)
        var writes = WriteQueue()
        writes.enqueue(.setFavorite(track, isFavorite: false))
        writes.enqueue(.setFavorite(album, isFavorite: true))
        writes.enqueue(.setRating(album, stars: 0))
        writes.enqueue(.setBookmark(trackID: trackID, positionMs: 30_000))

        let view = projection.view(for: account, with: writes)

        #expect(view.favorites.map(\.entity) == [album])
        #expect(view.favorites.first?.isPending == true)
        #expect(view.rating(of: album) == 0)
        #expect(view.bookmark(trackID: trackID)?.positionMs == 30_000)
        #expect(view.bookmark(trackID: trackID)?.isPending == true)
    }

    /// D16 : la dernière intention de chaque cible l'emporte, et les
    /// écritures en attente s'affichent de la plus récente à la plus
    /// ancienne — une cible reprise après un essai remonte en tête.
    @Test func latestIntentPerTargetWinsInOrder() {
        let other = ServerEntity(.artist, id: "6f1c1d2e-0000-4000-8000-000000000004")
        let projection = applied([favorite("upsert", other)])
        var writes = WriteQueue()
        // Essayées, elles restent en file quand la même cible revient (D17).
        let firstTrack = writes.enqueue(.setFavorite(track, isFavorite: true))
        _ = writes.markTried(firstTrack.id)
        writes.enqueue(.setFavorite(album, isFavorite: true))
        writes.enqueue(.setFavorite(track, isFavorite: true))
        let firstRating = writes.enqueue(.setRating(album, stars: 2))
        _ = writes.markTried(firstRating.id)
        writes.enqueue(.setRating(album, stars: 5))
        let firstBookmark = writes.enqueue(.setBookmark(trackID: trackID, positionMs: 10_000))
        _ = writes.markTried(firstBookmark.id)
        writes.enqueue(.setBookmark(trackID: trackID, positionMs: nil))

        let view = projection.view(for: account, with: writes)

        #expect(view.favorites.map(\.entity) == [track, album, other])
        #expect(view.favorites.map(\.isPending) == [true, true, false])
        #expect(view.rating(of: album) == 5)
        #expect(view.bookmark(trackID: trackID) == nil)
    }

    /// D16 : une écriture remise reste affichée, sans être en attente.
    @Test func deliveredWriteStaysShownWithoutBeingPending() {
        var writes = WriteQueue()
        let pending = writes.enqueue(.setFavorite(track, isFavorite: true))
        writes.markDelivered(pending.id)

        let view = PersonalProjection().view(for: account, with: writes)

        #expect(view.favorites == [ServerFavorite(entity: track, starredAt: nil, isPending: false)])
    }
}
