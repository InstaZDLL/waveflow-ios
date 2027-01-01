import Foundation
import Testing
@testable import WaveFlow

/// La file d'écritures d'un compte, sans stockage ni réseau (D14 à D21), et
/// les requêtes que ses écritures envoient.
struct WriteQueueTests {

    private let track = ServerEntity(.track, id: "6f1c1d2e-0000-4000-8000-000000000001")
    private let album = ServerEntity(.album, id: "6f1c1d2e-0000-4000-8000-000000000002")
    private let trackID = "6f1c1d2e-0000-4000-8000-000000000003"

    /// D17 : une écriture jamais essayée est remplacée par la suivante de
    /// même cible ; les autres cibles restent.
    @Test func untriedWriteOfTheSameTargetIsReplaced() {
        var queue = WriteQueue()
        queue.enqueue(.setFavorite(track, isFavorite: true))
        queue.enqueue(.setFavorite(album, isFavorite: true))
        queue.enqueue(.setFavorite(track, isFavorite: false))

        #expect(queue.items.map(\.write) == [.setFavorite(album, isFavorite: true), .setFavorite(track, isFavorite: false)])
    }

    /// D17 : une écriture essayée ou remise reste, la nouvelle la suit.
    @Test func triedOrDeliveredWriteStays() {
        var queue = WriteQueue()
        let tried = queue.enqueue(.setRating(album, stars: 2))
        let marked = queue.markTried(tried.id)
        #expect(marked)
        queue.enqueue(.setRating(album, stars: 3))
        let delivered = queue.enqueue(.setBookmark(trackID: trackID, positionMs: 1))
        queue.markDelivered(delivered.id)
        queue.enqueue(.setBookmark(trackID: trackID, positionMs: nil))

        #expect(queue.items.count == 4)
        // La prochaine à partir est la plus ancienne qui n'est pas remise.
        #expect(queue.next?.id == tried.id)
    }

    /// La marque « essayée » d'une écriture sortie de la file ne la recrée
    /// pas, et dit qu'elle ne doit pas partir.
    @Test func markingAWriteThatLeftTheQueueFails() {
        var queue = WriteQueue()
        let replaced = queue.enqueue(.setFavorite(track, isFavorite: true))
        queue.enqueue(.setFavorite(track, isFavorite: false))

        let marked = queue.markTried(replaced.id)
        #expect(!marked)
        #expect(queue.items.count == 1)
    }

    /// D21 : dix essais comptés, puis l'écriture est abandonnée ; un conflit
    /// en compte un et change l'identifiant.
    @Test func abandonsAfterTenCountedAttempts() {
        var queue = WriteQueue()
        let write = queue.enqueue(.setFavorite(track, isFavorite: true))
        for _ in 0..<8 {
            let abandoned = queue.countFailure(write.id)
            #expect(!abandoned)
        }
        let abandonedByConflict = queue.renewOperation(write.id, to: UUID())
        #expect(!abandonedByConflict)
        #expect(queue.item(write.id)?.operationID != write.operationID)

        let abandoned = queue.countFailure(write.id)
        #expect(abandoned)
        #expect(queue.isEmpty)
    }

    /// D21 : au-delà de 1 000 écritures, la plus ancienne sort.
    @Test func dropsTheOldestBeyondCapacity() {
        var queue = WriteQueue()
        for index in 0...WriteQueue.capacity {
            queue.enqueue(.setFavorite(ServerEntity(.track, id: String(format: "00000000-0000-4000-8000-%012d", index)), isFavorite: true))
        }

        #expect(queue.items.count == WriteQueue.capacity)
        #expect(queue.items.first?.id == 2)
    }

    /// D21 : la tête essayée et pas encore remise ne sort pas par le
    /// plafond — le serveur a pu l'appliquer. Plus ancienne que les 1 000
    /// dernières, elle reste en plus, et la suivante sort à sa place.
    /// Remise, elle sort comme les autres.
    @Test func capacitySparesTheTriedHead() {
        func favorite(_ index: Int) -> PersonalWrite {
            .setFavorite(ServerEntity(.track, id: String(format: "00000000-0000-4000-8000-%012d", index)), isFavorite: true)
        }
        var queue = WriteQueue()
        let head = queue.enqueue(favorite(0))
        _ = queue.markTried(head.id)
        for index in 1...(WriteQueue.capacity + 1) {
            queue.enqueue(favorite(index))
        }

        #expect(queue.items.count == WriteQueue.capacity + 1)
        #expect(queue.items.first?.id == head.id)
        #expect(queue.items.dropFirst().first?.id == 3)

        queue.markDelivered(head.id)
        queue.enqueue(favorite(WriteQueue.capacity + 2))

        #expect(queue.items.count == WriteQueue.capacity)
        #expect(queue.items.first?.id == 4)
    }

    /// D16 : la relève retire les remises jusqu'au rang noté, pas celles qui
    /// sont arrivées après, ni celles qui attendent encore.
    @Test func removesDeliveredWritesUpToTheNotedOne() throws {
        var queue = WriteQueue()
        let early = queue.enqueue(.setFavorite(track, isFavorite: true))
        let waiting = queue.enqueue(.setFavorite(album, isFavorite: true))
        queue.markDelivered(early.id)
        let noted = queue.lastDeliveredID
        let late = queue.enqueue(.setRating(album, stars: 1))
        queue.markDelivered(late.id)

        queue.removeDelivered(through: try #require(noted))

        #expect(queue.items.map(\.id) == [waiting.id, late.id])
    }

    // MARK: - Requêtes

    @Test func requestsAreTheServerRoutes() {
        #expect(PersonalWrite.setFavorite(album, isFavorite: true).request
            == WriteRequest(method: "PUT", path: "favorites/album/\(album.id)", body: nil))
        #expect(PersonalWrite.setFavorite(track, isFavorite: false).request
            == WriteRequest(method: "DELETE", path: "favorites/track/\(track.id)", body: nil))
        #expect(PersonalWrite.setRating(album, stars: 0).request
            == WriteRequest(method: "PUT", path: "ratings/album/\(album.id)", body: #"{"rating":0}"#))
        #expect(PersonalWrite.setBookmark(trackID: trackID, positionMs: 95_500).request
            == WriteRequest(method: "PUT", path: "bookmarks/\(trackID)", body: #"{"position_ms":95500}"#))
        #expect(PersonalWrite.setBookmark(trackID: trackID, positionMs: nil).request
            == WriteRequest(method: "DELETE", path: "bookmarks/\(trackID)", body: nil))
    }

    /// Ce que le serveur refuserait à chaque essai n'est pas une écriture.
    @Test func factoriesRefuseWhatTheServerWouldRefuse() {
        #expect(PersonalWrite.favorite(ServerEntity(.track, id: "x/../y"), true) == nil)
        #expect(PersonalWrite.rating(album, stars: -1) == nil)
        #expect(PersonalWrite.rating(album, stars: 6) == nil)
        #expect(PersonalWrite.bookmark(trackID: trackID, position: .milliseconds(-1)) == nil)
        #expect(PersonalWrite.bookmark(trackID: trackID, position: .microseconds(-500)) == nil)
        #expect(PersonalWrite.bookmark(trackID: trackID, position: .seconds(Int64.max)) == nil)
        #expect(PersonalWrite.bookmark(trackID: trackID, position: .milliseconds(Int64.max - 1))
            == .setBookmark(trackID: trackID, positionMs: Int64.max - 1))
        #expect(PersonalWrite.bookmark(trackID: trackID, position: .milliseconds(1_500))
            == .setBookmark(trackID: trackID, positionMs: 1_500))
        #expect(PersonalWrite.removeBookmark(trackID: "pas-un-uuid") == nil)
    }

    /// La file se relit telle qu'elle a été écrite : c'est ce que garde la
    /// base.
    @Test func roundTripsThroughItsEncoding() throws {
        var data = PersonalAccountData(cursor: 7)
        data.writes.enqueue(.setRating(album, stars: 4))
        data.projection.apply(.favoriteSet(track, at: Date(timeIntervalSince1970: 12.345)))
        data.projection.apply(.ratingSet(album, stars: 2))

        let decoded = try PersonalAccountData.decoded(from: JSONEncoder().encode(data))

        #expect(decoded == data)
        var next = decoded.writes
        let added = next.enqueue(.setRating(track, stars: 1))
        #expect(added.id == 2)
    }

    /// D2 : une projection qui ne se relit plus n'est qu'une copie, jetée
    /// avec son curseur pour qu'un instantané la reprenne ; la file, qui
    /// n'existe nulle part ailleurs, est gardée.
    @Test func unreadableProjectionIsDroppedButTheQueueKept() throws {
        var data = PersonalAccountData(cursor: 7)
        data.writes.enqueue(.setRating(album, stars: 4))
        data.projection.apply(.ratingSet(album, stars: 2))

        let decoded = try PersonalAccountData.decoded(from: Self.replacing("projection", in: data))

        #expect(decoded.cursor == nil)
        #expect(decoded.projection == PersonalProjection())
        #expect(decoded.writes == data.writes)
    }

    /// Un enregistrement d'avant `duePlaylists` garde sa projection et son
    /// curseur : sans quoi la mise à jour de l'app relirait tout.
    @Test func recordWithoutDuePlaylistsIsStillRead() throws {
        var data = PersonalAccountData(cursor: 7)
        data.projection.apply(.ratingSet(album, stars: 2))
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as? [String: Any])
        try #require(object.removeValue(forKey: "duePlaylists") != nil)

        let decoded = try PersonalAccountData.decoded(from: JSONSerialization.data(withJSONObject: object))

        #expect(decoded == data)
    }

    /// Une file illisible ne se perd pas sans le dire : tout l'enregistrement
    /// lève, projection lisible ou non.
    @Test func unreadableQueueFailsTheWholeRecord() throws {
        var data = PersonalAccountData(cursor: 7)
        data.writes.enqueue(.setRating(album, stars: 4))

        #expect(throws: (any Error).self) { try PersonalAccountData.decoded(from: Self.replacing("writes", in: data)) }
        #expect(throws: (any Error).self) { try PersonalAccountData.decoded(from: Data("pas du JSON".utf8)) }
    }

    /// L'enregistrement de `data`, dont le champ `key` est remplacé par une
    /// valeur qu'aucun décodeur ne lit.
    private static func replacing(_ key: String, in data: PersonalAccountData) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as? [String: Any])
        try #require(object[key] != nil)
        object[key] = "abîmé"
        return try JSONSerialization.data(withJSONObject: object)
    }
}
