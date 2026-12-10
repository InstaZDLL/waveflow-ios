import Foundation

/// Historique tenu en mémoire, sans persistance.
///
/// Le double des tests de l'accueil, et le repli de [PlaylistPersistence]
/// quand aucun stockage ne s'ouvre : l'historique vit alors le temps de la
/// session plutôt que d'empêcher l'application de démarrer.
///
/// Même patron que `InMemoryPlaylistRepository` : tout l'état passe par un
/// verrou, et la publication se fait sous ce verrou pour que deux écoutes
/// notées en même temps ne livrent pas leurs instantanés à l'envers.
nonisolated final class InMemoryPlayHistoryRepository: PlayHistoryRepository, @unchecked Sendable {

    /// Protège `entries` et `subscribers`.
    private let lock = NSLock()

    private var entries: [String: PlayHistoryEntry] = [:]

    private var subscribers: [UUID: Subscriber] = [:]

    private struct Subscriber {
        let limit: Int
        let continuation: AsyncThrowingStream<[PlayHistoryEntry], Error>.Continuation
    }

    init(entries: [PlayHistoryEntry] = []) {
        self.entries = Dictionary(entries.map { ($0.songID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    deinit {
        for subscriber in subscribers.values { subscriber.continuation.finish() }
    }

    func record(songID: String, at date: Date) async throws {
        lock.withLock {
            let count = entries[songID]?.playCount ?? 0
            entries[songID] = PlayHistoryEntry(songID: songID, lastPlayedAt: date, playCount: count + 1)

            let sorted = Array(entries.values).sortedByRecency()
            for subscriber in subscribers.values {
                subscriber.continuation.yield(Array(sorted.prefix(subscriber.limit)))
            }
        }
    }

    func recent(limit: Int) -> AsyncThrowingStream<[PlayHistoryEntry], Error> {
        AsyncThrowingStream { continuation in
            let id = UUID()

            continuation.onTermination = { [weak self] _ in
                self?.lock.withLock { self?.subscribers[id] = nil }
            }

            // Inscription et premier envoi dans la même section critique que
            // les publications : une écoute notée entre les deux livrerait
            // sinon l'état récent avant l'instantané destiné à l'abonné.
            lock.withLock {
                subscribers[id] = Subscriber(limit: limit, continuation: continuation)
                continuation.yield(Array(Array(entries.values).sortedByRecency().prefix(limit)))
            }
        }
    }
}
