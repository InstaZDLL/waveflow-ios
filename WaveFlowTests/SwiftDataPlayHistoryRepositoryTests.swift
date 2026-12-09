import Foundation
import SwiftData
import Testing
@testable import WaveFlow

/// Le dépôt SwiftData de l'historique : le contrat vérifié par
/// `InMemoryPlayHistoryRepositoryTests`, sur le stockage réel, plus ce qui
/// n'a de sens qu'ici — la persistance et la concurrence.
///
/// - Note: exclue du harnais Linux, SwiftData n'y existant pas.
struct SwiftDataPlayHistoryRepositoryTests {

    private let container: ModelContainer

    init() throws {
        container = try LocalDatabase.makeInMemoryContainer()
    }

    private func day(_ days: Double) -> Date { SongFixture.day(days) }

    private func first(
        _ repository: PlayHistoryRepository,
        limit: Int = 100,
    ) async throws -> [PlayHistoryEntry] {
        var emissions = repository.recent(limit: limit).makeAsyncIterator()
        return try #require(try await emissions.next())
    }

    // MARK: - Contrat

    @Test func emitsAnEmptyHistoryAtFirst() async throws {
        #expect(try await first(SwiftDataPlayHistoryRepository(container: container)).isEmpty)
    }

    @Test func countsAndRedatesLaterPlays() async throws {
        let repository = SwiftDataPlayHistoryRepository(container: container)

        try await repository.record(songID: "a", at: day(-2))
        #expect(try await first(repository) == [PlayHistoryEntry(songID: "a", lastPlayedAt: day(-2), playCount: 1)])

        try await repository.record(songID: "a", at: day(0))
        #expect(try await first(repository) == [PlayHistoryEntry(songID: "a", lastPlayedAt: day(0), playCount: 2)])
    }

    @Test func emitsTheMostRecentFirstBreakingTiesByIdentifier() async throws {
        let repository = SwiftDataPlayHistoryRepository(container: container)

        try await repository.record(songID: "c", at: day(-3))
        try await repository.record(songID: "b", at: day(-1))
        try await repository.record(songID: "a", at: day(-1))
        try await repository.record(songID: "d", at: day(-2))

        #expect(try await first(repository).map(\.songID) == ["a", "b", "d", "c"])
    }

    @Test func stopsAtTheLimit() async throws {
        let repository = SwiftDataPlayHistoryRepository(container: container)
        for (index, id) in ["a", "b", "c"].enumerated() {
            try await repository.record(songID: id, at: day(Double(index)))
        }

        #expect(try await first(repository, limit: 2).map(\.songID) == ["c", "b"])
    }

    @Test func emitsAgainAfterEachPlay() async throws {
        let repository = SwiftDataPlayHistoryRepository(container: container)
        var emissions = repository.recent(limit: 10).makeAsyncIterator()
        _ = try await emissions.next()

        try await repository.record(songID: "a", at: day(0))

        #expect(try await emissions.next()?.map(\.songID) == ["a"])
    }

    // MARK: - Propre au stockage

    /// Cinquante écoutes simultanées du même morceau : aucune ne se perd. La
    /// lecture de l'entrée et son enregistrement se font dans le même appel
    /// d'acteur ; séparés, deux écoutes liraient le même compte.
    @Test func concurrentPlaysAreAllCounted() async throws {
        let repository = SwiftDataPlayHistoryRepository(container: container)

        // Les erreurs des écoutes remontent avec leur cause, plutôt que de
        // se lire seulement dans un compte trop bas.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask { try await repository.record(songID: "a", at: SongFixture.day(Double(index))) }
            }
            try await group.waitForAll()
        }

        #expect(try await first(repository).first?.playCount == 50)
    }

    /// Le vrai aller-retour disque : l'historique survit à la fermeture de son
    /// conteneur, comme à un relancement de l'application.
    @Test func persistsAcrossContainers() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        try await SwiftDataPlayHistoryRepository(container: LocalDatabase.makeContainer(in: directory))
            .record(songID: "a", at: day(0))

        let reopened = try await first(SwiftDataPlayHistoryRepository(container: LocalDatabase.makeContainer(in: directory)))

        #expect(reopened == [PlayHistoryEntry(songID: "a", lastPlayedAt: day(0), playCount: 1)])
    }
}
