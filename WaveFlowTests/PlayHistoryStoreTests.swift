import Foundation
import Testing
@testable import WaveFlow

/// Le store de l'historique : ce que l'accueil lit, et comment le lecteur y
/// écrit.
///
/// Limité à une minute : c'est la seule borne de [waitForEntries], qui n'a
/// pas d'échéance à elle.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PlayHistoryStoreTests {

    /// Attend que le store ait reçu [count] entrées du flux : le flux arrive
    /// par une autre tâche, et un nombre fixe de `yield` dépendrait de
    /// l'ordonnancement.
    ///
    /// Aucune échéance d'horloge : les deux secondes d'avant, le runner chargé
    /// de la CI les dépassait sans que le store soit en faute. C'est la limite
    /// de temps de la suite qui borne une entrée qui ne vient pas, et elle
    /// n'agit qu'en annulant le test : `Task.sleep` lève alors, et l'attente
    /// échoue en le disant plutôt que de laisser une assertion trompeuse
    /// juger un état jamais atteint.
    private func waitForEntries(
        _ store: PlayHistoryStore,
        count: Int,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async {
        while store.entries.count != count || store.isLoading {
            do {
                try await Task.sleep(for: .milliseconds(1))
            } catch {
                Issue.record(
                    "le store n'a pas reçu \(count) entrée(s) avant la limite de temps du test",
                    sourceLocation: sourceLocation,
                )
                return
            }
        }
    }

    @Test func loadsWhatIsStored() async {
        let stored = PlayHistoryEntry(songID: "a", lastPlayedAt: SongFixture.now, playCount: 4)
        let store = PlayHistoryStore(repository: InMemoryPlayHistoryRepository(entries: [stored]))

        store.load()
        await waitForEntries(store, count: 1)

        #expect(store.entries == [stored])
        #expect(store.isLoading == false)
    }

    /// Un flux tombé en erreur ne fige pas l'historique : le prochain
    /// `load()` le relance.
    @Test func reloadsAfterAFailedObservation() async {
        let stored = PlayHistoryEntry(songID: "a", lastPlayedAt: SongFixture.now, playCount: 1)
        let store = PlayHistoryStore(repository: FailingOnceRepository(entries: [stored]))

        store.load()
        await waitForEntries(store, count: 0)
        store.load()
        await waitForEntries(store, count: 1)

        #expect(store.entries == [stored])
    }

    /// L'écoute prend sa date de l'horloge du store, lue au moment de
    /// l'appel.
    @Test func datesAPlayWithItsClock() async {
        let clock = MutableClock(SongFixture.day(-1))
        let store = PlayHistoryStore(repository: InMemoryPlayHistoryRepository(), now: clock.read)
        store.load()

        store.record(songID: "a")
        clock.set(SongFixture.now)
        await store.waitForWrites()
        await waitForEntries(store, count: 1)

        #expect(store.entries.first?.lastPlayedAt == SongFixture.day(-1))
    }

    /// Les morceaux écoutés suivent l'historique : ceux du stockage, puis
    /// chaque nouvelle écoute. Le test garde l'oubli de [playedSongIDs] dans
    /// `show(_:)` ; il ne distingue pas une valeur posée d'une valeur
    /// recalculée à chaque lecture, que l'ancienne propriété calculée passait
    /// aussi — ce coût-là ne s'observe pas ici.
    @Test func keepsThePlayedSongsInStepWithTheHistory() async {
        let stored = PlayHistoryEntry(songID: "a", lastPlayedAt: SongFixture.day(-1), playCount: 2)
        let store = PlayHistoryStore(
            repository: InMemoryPlayHistoryRepository(entries: [stored]),
            now: { SongFixture.now },
        )

        store.load()
        await waitForEntries(store, count: 1)
        #expect(store.playedSongIDs == ["a"])

        store.record(songID: "b")
        await store.waitForWrites()
        await waitForEntries(store, count: 2)
        #expect(store.playedSongIDs == ["a", "b"])
    }

    /// Deux écoutes rapprochées arrivent au stockage dans leur ordre : la
    /// dernière lancée est bien la reprise, même si leurs dates sont égales.
    @Test func recordsPlaysInTheOrderTheyWereMade() async {
        let repository = OrderRecordingRepository()
        let store = PlayHistoryStore(repository: repository, now: { SongFixture.now })

        store.record(songID: "a")
        store.record(songID: "b")
        await store.waitForWrites()

        #expect(repository.order == ["a", "b"])
    }
}

/// Un dépôt dont le premier flux échoue, et les suivants rendent [entries].
private nonisolated final class FailingOnceRepository: PlayHistoryRepository, @unchecked Sendable {

    private struct Unreadable: Error {}

    private let lock = NSLock()
    private var subscriptions = 0
    private let entries: [PlayHistoryEntry]

    init(entries: [PlayHistoryEntry]) { self.entries = entries }

    func record(songID: String, at date: Date) async throws {}

    func recent(limit: Int) -> AsyncThrowingStream<[PlayHistoryEntry], Error> {
        let isFirst = lock.withLock { () -> Bool in subscriptions += 1; return subscriptions == 1 }
        return AsyncThrowingStream { [entries] continuation in
            if isFirst {
                continuation.finish(throwing: Unreadable())
            } else {
                continuation.yield(entries)
            }
        }
    }
}

/// Un dépôt qui retient la première écoute jusqu'à ce que la seconde arrive.
///
/// Sans la chaîne d'écritures du store, la seconde arrive pendant que la
/// première attend : elle s'inscrit, *puis* libère la première — l'ordre est
/// inversé à coup sûr, sans dépendre de l'ordonnancement. Avec la chaîne, la
/// seconde ne part qu'après la première, qui ne la voit donc jamais venir :
/// elle repart d'elle-même au bout de 200 ms, et l'ordre est respecté.
///
/// Prouver qu'une écoute *n'arrive pas* demande une borne de temps : sur une
/// machine assez chargée pour retarder la seconde tâche de plus de 200 ms,
/// un store sans chaîne passerait aussi. Le délai ne peut donc produire qu'un
/// faux vert, jamais un faux échec.
private nonisolated final class OrderRecordingRepository: PlayHistoryRepository, @unchecked Sendable {

    private let lock = NSLock()
    private var recorded: [String] = []
    private var calls = 0
    private var heldFirst: CheckedContinuation<Void, Never>?

    var order: [String] { lock.withLock { recorded } }

    func record(songID: String, at date: Date) async throws {
        let isFirst = lock.withLock { () -> Bool in calls += 1; return calls == 1 }

        guard isFirst else {
            let first = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                recorded.append(songID)
                defer { heldFirst = nil }
                return heldFirst
            }
            first?.resume()
            return
        }

        await withCheckedContinuation { continuation in
            lock.withLock { heldFirst = continuation }
            Task {
                try? await Task.sleep(for: .milliseconds(200))
                self.releaseFirst()
            }
        }
        lock.withLock { recorded.append(songID) }
    }

    /// Libère la première écoute si personne ne l'a fait : chaque
    /// continuation n'est reprise qu'une fois.
    private func releaseFirst() {
        let first = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { heldFirst = nil }
            return heldFirst
        }
        first?.resume()
    }

    func recent(limit: Int) -> AsyncThrowingStream<[PlayHistoryEntry], Error> {
        AsyncThrowingStream { $0.yield([]) }
    }
}
