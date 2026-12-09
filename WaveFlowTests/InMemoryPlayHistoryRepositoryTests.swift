import Foundation
import Testing
@testable import WaveFlow

/// Le contrat de [PlayHistoryRepository], sur le dépôt en mémoire — vérifiable
/// sans Mac. `SwiftDataPlayHistoryRepositoryTests` reprend les mêmes cas sur
/// le stockage réel.
struct InMemoryPlayHistoryRepositoryTests {

    private func day(_ days: Double) -> Date { SongFixture.day(days) }

    private func first(
        _ repository: PlayHistoryRepository,
        limit: Int = 100,
    ) async throws -> [PlayHistoryEntry] {
        var emissions = repository.recent(limit: limit).makeAsyncIterator()
        return try #require(try await emissions.next())
    }

    @Test func emitsAnEmptyHistoryAtFirst() async throws {
        #expect(try await first(InMemoryPlayHistoryRepository()).isEmpty)
    }

    /// La première écoute crée l'entrée à une écoute.
    @Test func recordsAFirstPlay() async throws {
        let repository = InMemoryPlayHistoryRepository()

        try await repository.record(songID: "a", at: day(0))

        #expect(try await first(repository) == [PlayHistoryEntry(songID: "a", lastPlayedAt: day(0), playCount: 1)])
    }

    /// Les suivantes la comptent et la redatent : une entrée par morceau,
    /// jamais un journal.
    @Test func countsAndRedatesLaterPlays() async throws {
        let repository = InMemoryPlayHistoryRepository()

        try await repository.record(songID: "a", at: day(-2))
        try await repository.record(songID: "a", at: day(0))

        #expect(try await first(repository) == [PlayHistoryEntry(songID: "a", lastPlayedAt: day(0), playCount: 2)])
    }

    @Test func emitsTheMostRecentFirst() async throws {
        let repository = InMemoryPlayHistoryRepository()

        try await repository.record(songID: "a", at: day(-3))
        try await repository.record(songID: "b", at: day(-1))
        try await repository.record(songID: "c", at: day(-2))
        try await repository.record(songID: "a", at: day(0))

        #expect(try await first(repository).map(\.songID) == ["a", "b", "c"])
    }

    /// À date égale, l'identifiant départage : la reprise ne doit pas changer
    /// d'une émission à l'autre.
    @Test func breaksTiesByIdentifier() async throws {
        let repository = InMemoryPlayHistoryRepository()

        try await repository.record(songID: "b", at: day(0))
        try await repository.record(songID: "a", at: day(0))

        #expect(try await first(repository).map(\.songID) == ["a", "b"])
    }

    @Test func stopsAtTheLimit() async throws {
        let repository = InMemoryPlayHistoryRepository()
        for (index, id) in ["a", "b", "c"].enumerated() {
            try await repository.record(songID: id, at: day(Double(index)))
        }

        #expect(try await first(repository, limit: 2).map(\.songID) == ["c", "b"])
    }

    /// La borne vaut aussi pour ce qui est publié après une écoute, pas
    /// seulement pour le premier envoi.
    @Test func stopsAtTheLimitAfterAPlay() async throws {
        let repository = InMemoryPlayHistoryRepository()
        try await repository.record(songID: "a", at: day(0))
        var emissions = repository.recent(limit: 1).makeAsyncIterator()
        _ = try await emissions.next()

        try await repository.record(songID: "b", at: day(1))

        #expect(try await emissions.next()?.map(\.songID) == ["b"])
    }

    @Test func emitsAgainAfterEachPlay() async throws {
        let repository = InMemoryPlayHistoryRepository()
        var emissions = repository.recent(limit: 10).makeAsyncIterator()
        _ = try await emissions.next()

        try await repository.record(songID: "a", at: day(0))

        #expect(try await emissions.next()?.map(\.songID) == ["a"])
    }
}
