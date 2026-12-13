import Foundation
import Testing
@testable import WaveFlow

/// Le store des données personnelles : la relève, la file d'écritures et
/// l'effacement d'un compte (D1 à D21 d'Android), sur le faux serveur qui
/// tient un vrai journal et sur le dépôt en mémoire.
@MainActor
struct PersonalDataStoreTests {

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private let track = ServerEntity(.track, id: "6f1c1d2e-0000-4000-8000-000000000001")
    private let album = ServerEntity(.album, id: "6f1c1d2e-0000-4000-8000-000000000002")
    private let trackID = "6f1c1d2e-0000-4000-8000-000000000003"

    /// Une attente qui ne finit qu'à son annulation : aucun test ne dépend
    /// d'une horloge, et celui qui veut la relance la provoque lui-même.
    private static let neverEnding: (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(1_000_000))
    }

    private func store(
        _ source: InMemoryPersonalDataSource,
        _ repository: InMemoryPersonalDataRepository? = nil,
    ) -> PersonalDataStore {
        PersonalDataStore(
            source: source,
            repository: repository ?? InMemoryPersonalDataRepository(),
            retryPause: Self.neverEnding,
        )
    }

    /// Attend la fin de la relève et de la tournée en cours, et de celles
    /// qu'elles relancent.
    private func settle(_ store: PersonalDataStore) async {
        while store.refreshTask != nil || store.flushTask != nil {
            await store.refreshTask?.value
            await store.flushTask?.value
        }
    }

    // MARK: - État

    @Test func loadsUntilTheSessionIsKnownThenSaysSignedOut() {
        let store = store(InMemoryPersonalDataSource())
        #expect(store.state == .loading)

        store.update(account: nil)

        #expect(store.state == .signedOut)
    }

    @Test func unreadableStoreIsSaidAndRetriedByRefresh() async {
        let repository = InMemoryPersonalDataRepository()
        repository.readFailure = CocoaError(.fileReadCorruptFile)
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source, repository)

        store.update(account: first)
        await settle(store)
        #expect(store.state == .unreadable)

        repository.readFailure = nil
        store.refresh()
        await settle(store)

        #expect(store.state.view?.account == first)
    }

    // MARK: - Relève

    @Test func firstRefreshTakesASnapshotThenReadsTheJournal() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.setFavorite(track, true, by: first)
        source.setRating(album, stars: 4, by: first)
        let store = store(source)

        store.update(account: first)
        await settle(store)

        #expect(source.calls.prefix(2) == [.snapshot, .changes(after: 2, limit: 500)])
        #expect(store.state.view?.isFavorite(track) == true)
        #expect(store.state.view?.rating(of: album) == 4)
        #expect(source.acknowledgements[first] == [2])
    }

    /// D3 : les pages suivantes partent du curseur écrit, sans reprendre
    /// d'instantané.
    @Test func laterRefreshReadsOnlyTheJournal() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        source.setFavorite(track, true, by: first)
        store.refresh()
        await settle(store)

        #expect(source.calls.filter { $0 == .snapshot }.count == 1)
        #expect(store.state.view?.isFavorite(track) == true)
    }

    /// D11 : les réveils reçus pendant une relève se fondent en une seule
    /// suivante.
    @Test func wakesDuringARefreshMergeIntoOne() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.hold()
        let store = store(source)
        store.update(account: first)
        await source.callsReceived(1)

        store.refresh()
        store.refresh()
        store.refresh()
        source.releaseHeld()
        await settle(store)

        #expect(source.calls.filter { if case .changes = $0 { true } else { false } }.count == 2)
    }

    /// D11 : un échec attend le réveil suivant, sans boucle de relance.
    @Test func failedRefreshDoesNotRetryByItself() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.fail(.snapshot, with: URLError(.notConnectedToInternet))
        let store = store(source)

        store.update(account: first)
        await settle(store)

        #expect(source.calls == [.snapshot])
        #expect(store.state.view?.favorites == [])
    }

    /// D5 : un curseur expiré fait reprendre un instantané, qui remplace la
    /// projection.
    @Test func expiredCursorTakesASnapshot() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        source.setFavorite(track, true, by: first)
        source.journalFloor = 100

        store.refresh()
        await settle(store)

        #expect(source.calls.filter { $0 == .snapshot }.count == 2)
        #expect(store.state.view?.isFavorite(track) == true)
    }

    /// D4 : un type connu illisible fait reprendre un instantané.
    @Test func unreadableChangeTakesASnapshot() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        source.appendRawEvent(
            RawSyncChange(entityType: "rating", entityID: album.id, action: "upsert", payload: [:], changedAtMs: 0),
            by: first,
        )

        store.refresh()
        await settle(store)

        #expect(source.calls.filter { $0 == .snapshot }.count == 2)
    }

    /// D13 : une relève qui a écrit une page puis échoue sur la suivante
    /// accuse ce qu'elle a écrit.
    @Test func acknowledgesWhatWasWrittenEvenIfTheNextPageFails() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        for index in 0..<501 {
            source.recordListen(trackID: "piste-\(index)", at: Date(timeIntervalSince1970: Double(index)), by: first)
        }
        source.fail(.changes, with: URLError(.timedOut), after: 1)

        store.refresh()
        await settle(store)

        #expect(source.acknowledgements[first] == [0, 500])
        #expect(store.state.view?.history.count == 500)
    }

    /// D13 : une relève qui n'a rien écrit n'accuse rien.
    @Test func acknowledgesNothingWhenNothingWasWritten() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        store.refresh()
        await settle(store)

        #expect(source.acknowledgements[first] == [0])
    }
}
