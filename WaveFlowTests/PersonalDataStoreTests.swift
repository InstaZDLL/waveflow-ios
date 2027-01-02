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

    /// D1 : le port par défaut du schéma ne change pas la clé du compte —
    /// une reconnexion tapée sans lui retrouve ses données et sa file —,
    /// un autre port, si.
    @Test func storageKeyIgnoresOnlyTheDefaultPort() throws {
        func key(_ server: String) throws -> String {
            CatalogAccount(server: try #require(URL(string: server)), username: "nayeon").storageKey
        }

        #expect(try key("https://music.exemple.com:443") == key("https://music.exemple.com"))
        #expect(try key("http://music.exemple.com:80") == key("http://music.exemple.com"))
        #expect(try key("https://music.exemple.com") == "https://music.exemple.com#nayeon")
        #expect(try key("https://music.exemple.com:8443") == "https://music.exemple.com:8443#nayeon")
        #expect(try key("http://music.exemple.com:443") != key("http://music.exemple.com"))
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

    /// D13 : la base de repli en mémoire reçoit la relève pour l'affichage,
    /// mais l'accusé ne part pas — ce qu'elle tient se perd avec le
    /// processus.
    @Test func memoryFallbackShowsTheRefreshWithoutAcknowledging() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.setFavorite(track, true, by: first)
        let repository = InMemoryPersonalDataRepository()
        repository.keepsDataDurably = false
        let store = store(source, repository)

        store.update(account: first)
        await settle(store)

        #expect(store.state.view?.isFavorite(track) == true)
        #expect(source.acknowledgements[first] == nil)
        #expect(!source.calls.contains { if case .acknowledge = $0 { true } else { false } })
    }

    /// L'instantané rend les écoutes les plus récentes par leur date, comme
    /// le serveur, et non les dernières arrivées : une écoute ancienne notée
    /// en retard — un appareil resté hors ligne — n'en chasse pas une plus
    /// récente.
    @Test func snapshotKeepsTheMostRecentListensWhateverTheirArrival() async {
        let source = InMemoryPersonalDataSource(holder: first)
        for index in 1...PersonalProjection.historyLimit {
            source.recordListen(trackID: "piste-\(index)", at: Date(timeIntervalSince1970: Double(index)), by: first)
        }
        source.recordListen(trackID: "en-retard", at: Date(timeIntervalSince1970: 0), by: first)
        let store = store(source)

        store.update(account: first)
        await settle(store)

        let history = store.state.view?.history ?? []
        #expect(history.count == PersonalProjection.historyLimit)
        #expect(!history.contains { $0.trackID == "en-retard" })
    }

    /// D13 : une page vide n'écrit rien, et la relève n'accuse pas une
    /// seconde fois le curseur déjà accusé.
    @Test func acknowledgesNothingAfterAnEmptyPage() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        store.refresh()
        await settle(store)

        #expect(source.acknowledgements[first] == [0])
    }

    /// D13 : une base qui refuse la sauvegarde ne garde aucun nouveau
    /// curseur, et rien n'est accusé — ni l'instantané d'une première
    /// relève, ni la page d'une suivante.
    @Test func acknowledgesNothingWhenTheSaveFails() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.setFavorite(track, true, by: first)
        let repository = InMemoryPersonalDataRepository()
        repository.writeFailure = CocoaError(.fileWriteOutOfSpace)
        let store = store(source, repository)

        store.update(account: first)
        await settle(store)
        #expect(repository.stored(first.storageKey)?.cursor == nil)
        #expect(!source.calls.contains { if case .acknowledge = $0 { true } else { false } })

        repository.writeFailure = nil
        store.refresh()
        await settle(store)
        let cursor = repository.stored(first.storageKey)?.cursor
        let acknowledgements = source.acknowledgements[first]
        #expect(cursor != nil)
        #expect(acknowledgements == cursor.map { [$0] })

        source.setRating(album, stars: 4, by: first)
        repository.writeFailure = CocoaError(.fileWriteOutOfSpace)
        store.refresh()
        await settle(store)

        #expect(repository.stored(first.storageKey)?.cursor == cursor)
        #expect(source.acknowledgements[first] == acknowledgements)
    }

    // MARK: - File d'écritures

    /// D14, D15, D16 : l'écriture entre sur disque, s'affiche tout de suite
    /// et part avec son identifiant d'opération.
    @Test func writeIsStoredShownAndSentWithItsOperationID() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        source.fail(.deliver, with: URLError(.notConnectedToInternet))
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        #expect(store.setFavorite(track, true, as: first))
        #expect(store.state.view?.favorites == [ServerFavorite(entity: track, starredAt: nil, isPending: true)])
        await settle(store)

        let pending = try #require(repository.stored(first.storageKey)?.writes.items.first)
        #expect(pending.write == .setFavorite(track, isFavorite: true))
        #expect(source.calls.contains(.deliver(target: "favorite:track:\(track.id)", operationID: pending.operationID)))
        // Hors ligne, l'écriture reste, sans essai compté, et le cœur reste plein.
        #expect(pending.attempts == 0)
        #expect(store.state.view?.isFavorite(track) == true)
    }

    /// D16 : une écriture remise reste affichée jusqu'à la relève qui la
    /// ramène, puis quitte la file ; la relève part d'elle-même (D10).
    @Test func deliveredWriteLeavesTheQueueWithTheRefreshThatBringsItBack() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        store.setFavorite(track, true, as: first)
        await settle(store)

        let deliver = try #require(source.calls.firstIndex { if case .deliver = $0 { true } else { false } })
        #expect(source.calls[(deliver + 1)...].contains(.changes(after: 0, limit: 500)))
        #expect(repository.stored(first.storageKey)?.writes.isEmpty == true)
        #expect(store.state.view?.favorites.map(\.entity) == [track])
        #expect(store.state.view?.favorites.first?.isPending == false)
    }

    /// D17 : dix touchers sans session pour partir laissent une écriture.
    /// D16 : une page du milieu ne retire pas les écritures remises — elle ne
    /// les porte peut-être pas encore. Une relève qui échoue avant sa
    /// dernière page les laisse sur l'affichage.
    @Test func deliveredWriteStaysUntilTheLastPage() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)
        for index in 0..<PersonalDataStore.pageSize {
            source.recordListen(trackID: "piste-\(index)", at: Date(timeIntervalSince1970: Double(index)), by: first)
        }
        source.fail(.changes, with: URLError(.timedOut), after: 1)

        store.setFavorite(track, true, as: first)
        await settle(store)

        #expect(source.acknowledgements[first] == [0, 500])
        let items = try #require(repository.stored(first.storageKey)?.writes.items)
        #expect(items.map(\.isDelivered) == [true])
        #expect(store.state.view?.isFavorite(track) == true)
    }

    @Test func tapsThatCouldNotLeaveReplaceEachOther() async throws {
        let source = InMemoryPersonalDataSource(holder: second)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        for _ in 0..<10 {
            store.toggleFavorite(track, as: first)
            await settle(store)
        }

        #expect(repository.stored(first.storageKey)?.writes.items.map(\.write) == [.setFavorite(track, isFavorite: false)])
        #expect(!source.calls.contains { if case .deliver = $0 { true } else { false } })
    }

    /// D17 : remplacée pendant que sa session s'obtenait, l'écriture ne part
    /// pas ; celle qui la remplace passe ensuite.
    @Test func writeReplacedWhileItsSessionIsObtainedDoesNotLeave() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let gate = Gate()
        source.obtainingSession = { await gate.passFirst() }
        let store = store(source)
        store.update(account: first)
        await settle(store)

        _ = store.setFavorite(track, true, as: first)
        while !gate.isWaiting { await Task.yield() }
        _ = store.setFavorite(track, false, as: first)
        gate.open()
        await settle(store)

        let deliveries = source.calls.filter { if case .deliver = $0 { true } else { false } }
        #expect(deliveries.count == 1)
        #expect(store.state.view?.isFavorite(track) == false)
    }

    /// D17 : une écriture déjà essayée ne se remplace plus — le serveur a pu
    /// l'appliquer ; la nouvelle la suit.
    @Test func triedWriteIsFollowedNotReplaced() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        source.fail(.deliver, with: ServerError.unexpected(status: 500, code: nil))
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        store.rate(album, stars: 3, as: first)
        await settle(store)
        store.rate(album, stars: 5, as: first)

        let items = try #require(repository.stored(first.storageKey)?.writes.items)
        #expect(items.map(\.write) == [.setRating(album, stars: 3), .setRating(album, stars: 5)])
        #expect(items.map(\.attempts) == [1, 0])
        #expect(store.state.view?.rating(of: album) == 5)
    }

    /// D20 : un 404 abandonne l'écriture, et l'affichage revient à la
    /// projection.
    @Test func notFoundAbandonsTheWrite() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.knownIDs = []
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        store.setFavorite(track, true, as: first)
        await settle(store)

        #expect(store.state.view?.isFavorite(track) == false)
        #expect(repository.stored(first.storageKey)?.writes.isEmpty == true)
        #expect(store.retryTask == nil)
    }

    /// D20 : un 409 `conflict` donne un nouvel identifiant d'opération,
    /// compte un essai et attend.
    @Test func operationConflictRenewsTheOperationID() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        source.fail(.deliver, with: ServerError.operationConflict)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        store.setFavorite(track, true, as: first)
        let before = try #require(repository.stored(first.storageKey)?.writes.items.first)
        await settle(store)

        let after = try #require(repository.stored(first.storageKey)?.writes.items.first)
        #expect(after.operationID != before.operationID)
        #expect(after.attempts == 1)
        #expect(store.retryTask != nil)
    }

    /// D20 : un refus de la session laisse l'écriture, sans essai compté ni
    /// relance : on attend que la session change.
    @Test func refusedSessionBlocksWithoutCountingNorRetrying() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        source.fail(.deliver, with: ServerError.unauthorized)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)

        store.setFavorite(track, true, as: first)
        await settle(store)

        #expect(repository.stored(first.storageKey)?.writes.items.map(\.attempts) == [0])
        #expect(store.retryTask == nil)
    }

    /// D19 : l'attente après un échec double, de 30 s à 30 min, et revient à
    /// 30 s après une remise.
    /// D20 : injoignable, 503, une redirection — suivie ou non —, un 2xx qui
    /// n'est pas le 204 de la route : rien ne dit que le serveur a reçu
    /// l'écriture, qui reste, sans essai compté.
    @Test func transientFailuresKeepTheWriteUncounted() async throws {
        let failures: [any Error] = [
            URLError(.timedOut),
            ServerError.unavailable,
            ServerError.redirected,
            ServerError.unexpected(status: 302, code: nil),
            ServerError.unexpected(status: 200, code: nil),
        ]
        for failure in failures {
            let source = InMemoryPersonalDataSource(holder: first)
            source.fail(.deliver, with: failure)
            let repository = InMemoryPersonalDataRepository()
            let store = store(source, repository)
            store.update(account: first)
            await settle(store)

            store.setFavorite(track, true, as: first)
            await settle(store)

            let items = try #require(repository.stored(first.storageKey)?.writes.items)
            #expect(items.map(\.attempts) == [0], "\(failure)")
            #expect(items.map(\.isDelivered) == [false], "\(failure)")
        }
    }

    /// D17, D20 : une session qui ne s'obtient pas sans être refusée — un
    /// renouvellement en 404, en 500, ou qui rend une page — laisse
    /// l'écriture, jamais partie, sans essai compté.
    @Test func writeWhoseSessionCannotBeObtainedStaysUncounted() async throws {
        let failures: [any Error] = [
            ServerError.notFound,
            ServerError.unexpected(status: 500, code: nil),
            DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "HTML")),
        ]
        for failure in failures {
            let source = InMemoryPersonalDataSource(holder: first)
            source.obtainingSession = { throw SessionUnavailable(underlying: failure) }
            let repository = InMemoryPersonalDataRepository()
            let store = store(source, repository)
            store.update(account: first)
            await settle(store)

            store.setFavorite(track, true, as: first)
            await settle(store)

            let items = try #require(repository.stored(first.storageKey)?.writes.items)
            #expect(items.map(\.attempts) == [0], "\(failure)")
            #expect(items.map(\.isDelivered) == [false], "\(failure)")
        }
    }

    @Test func waitAfterAFailureDoubles() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)

        source.fail(.deliver, with: URLError(.timedOut))
        source.fail(.deliver, with: URLError(.timedOut))
        store.setFavorite(track, true, as: first)
        await settle(store)
        #expect(store.retryDelay == .seconds(60))
        store.flushWrites()
        await settle(store)
        #expect(store.retryDelay == .seconds(120))

        store.flushWrites()
        await settle(store)
        #expect(store.retryDelay == .seconds(30))
        #expect(store.retryTask == nil)
    }

    /// D19 : la tournée reprend d'elle-même au bout de l'attente.
    @Test func failedRoundResumesAfterTheWait() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.fail(.deliver, with: URLError(.timedOut))
        var waited: [Duration] = []
        let store = PersonalDataStore(
            source: source,
            repository: InMemoryPersonalDataRepository(),
            retryPause: { waited.append($0) },
        )
        store.update(account: first)
        await settle(store)

        store.setFavorite(track, true, as: first)
        await settle(store)
        await store.retryTask?.value
        await settle(store)

        #expect(waited == [.seconds(30)])
        #expect(source.calls.filter { if case .deliver = $0 { true } else { false } }.count == 2)
    }

    /// D24 : une action d'un compte qui n'est plus ouvert ne passe pas au
    /// suivant.
    @Test func refusesAWriteFromAnAccountNoLongerOpen() {
        let store = store(InMemoryPersonalDataSource(holder: first))
        store.update(account: first)

        #expect(!store.setFavorite(track, true, as: second))
        #expect(!store.rate(album, stars: 2, as: second))
        #expect(!store.toggleFavorite(track, as: second))
    }

    /// Ce que le serveur refuserait à chaque essai n'entre pas en file.
    @Test func refusesWhatTheServerWouldAlwaysRefuse() {
        let store = store(InMemoryPersonalDataSource(holder: first))
        store.update(account: first)

        #expect(!store.setFavorite(ServerEntity(.track, id: "../albums"), true, as: first))
        #expect(!store.rate(album, stars: 6, as: first))
        #expect(!store.setBookmark(trackID: trackID, at: .seconds(-1), as: first, epoch: 0))
    }

    /// D21 bis : sans exclusion des sauvegardes, la file refuse tout.
    @Test func refusesWritesWhileTheStoreWouldBeBackedUp() {
        let repository = InMemoryPersonalDataRepository()
        repository.keepsWrites = false
        let store = store(InMemoryPersonalDataSource(holder: first), repository)
        store.update(account: first)

        #expect(!store.setFavorite(track, true, as: first))
        #expect(repository.stored(first.storageKey) == nil)
    }

    /// D18 : le signet d'une piste du compte quitté attend sa reconnexion, et
    /// part alors sous lui.
    @Test func bookmarkWaitsForItsAccountToComeBack() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)
        let epoch = store.epoch(of: first)
        store.update(account: second)
        source.holder = second

        #expect(store.setBookmark(trackID: trackID, at: .seconds(95), as: first, epoch: epoch))
        await settle(store)
        #expect(repository.stored(first.storageKey)?.writes.items.count == 1)
        #expect(!source.calls.contains { if case .deliver = $0 { true } else { false } })

        source.holder = first
        store.update(account: first)
        await settle(store)

        #expect(store.bookmark(trackID: trackID, under: first)?.positionMs == 95_000)
        #expect(repository.stored(first.storageKey)?.writes.isEmpty == true)
    }

    // MARK: - Effacement

    @Test func erasureIsAbandonedWhileTheAccountIsOpenOrReopened() {
        let repository = InMemoryPersonalDataRepository()
        let store = store(InMemoryPersonalDataSource(holder: first), repository)
        store.update(account: first)
        store.setFavorite(track, true, as: first)
        let openings = store.openings(of: first)

        #expect(store.eraseData(of: first, openings: openings) == .abandoned)
        store.update(account: nil)
        store.update(account: first)
        store.update(account: nil)
        #expect(store.eraseData(of: first, openings: openings) == .abandoned)
        #expect(repository.stored(first.storageKey) != nil)
    }

    /// D8 bis : curseur, projection et écritures du compte, et de lui seul.
    @Test func erasureRemovesThatAccountOnly() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: second)
        source.holder = second
        await settle(store)
        store.update(account: first)
        source.holder = first
        await settle(store)
        store.setFavorite(track, true, as: first)
        let openings = store.openings(of: first)
        store.update(account: nil)

        #expect(store.eraseData(of: first, openings: openings) == .erased)
        #expect(repository.stored(first.storageKey) == nil)
        #expect(repository.stored(second.storageKey) != nil)
    }

    /// D6 : la réponse d'une relève partie avant l'effacement de son compte
    /// se jette, même si la session est toujours la sienne côté serveur.
    @Test func erasureDiscardsARefreshInFlight() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.setFavorite(track, true, by: first)
        source.hold()
        let repository = InMemoryPersonalDataRepository()
        let store = store(source, repository)
        store.update(account: first)
        await source.callsReceived(1)
        let openings = store.openings(of: first)
        store.update(account: nil)

        #expect(store.eraseData(of: first, openings: openings) == .erased)
        source.releaseHeld()
        await settle(store)

        #expect(repository.stored(first.storageKey) == nil)
        #expect(source.acknowledgements[first] == nil)
    }

    /// D6, D13 : la page écrite avant un effacement ne s'accuse pas après
    /// lui, même le compte rouvert entre-temps — il repart d'un instantané,
    /// le seul curseur accusé ensuite.
    @Test func erasureDuringARefreshAcknowledgesNothingFromBefore() async {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = store(source)
        store.update(account: first)
        await settle(store)
        for index in 0..<501 {
            source.recordListen(trackID: "piste-\(index)", at: Date(timeIntervalSince1970: Double(index)), by: first)
        }
        let before = source.calls.count

        // La première page passe et s'écrit ; la seconde est retenue.
        source.hold()
        store.refresh()
        await source.callsReceived(before + 1)
        source.releaseHeld()
        source.hold()
        await source.callsReceived(before + 2)
        let openings = store.openings(of: first)
        store.update(account: nil)
        #expect(store.eraseData(of: first, openings: openings) == .erased)
        store.update(account: first)
        source.releaseHeld()
        await settle(store)

        #expect(source.acknowledgements[first] == [0, 501])
    }

    /// D6, D13 : effacé puis rouvert pendant que l'accusé obtenait sa
    /// session — un 401 renouvelé, avant le rejeu —, le compte ne voit pas
    /// partir l'accusé d'avant ; seul celui de sa nouvelle relève part.
    @Test func erasureWhileTheAcknowledgementObtainsItsSessionSendsNothing() async {
        let source = InMemoryPersonalDataSource(holder: first)
        source.setFavorite(track, true, by: first)
        let store = store(source)
        var erased = false
        source.obtainingAcknowledgementSession = { [first] in
            guard !erased else { return }
            erased = true
            let openings = store.openings(of: first)
            store.update(account: nil)
            #expect(store.eraseData(of: first, openings: openings) == .erased)
            store.update(account: first)
        }

        store.update(account: first)
        await settle(store)

        #expect(erased)
        #expect(source.acknowledgements[first]?.count == 1)
    }

    /// D8 bis : effacé pendant qu'une écriture obtenait sa session, le compte
    /// rouvert ne voit ni partir l'écriture d'avant, ni la sienne marquée à
    /// sa place — la nouvelle file reprend les mêmes rangs.
    @Test func erasureDuringASendLeavesTheNewQueueAlone() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let gate = Gate()
        source.obtainingSession = { await gate.passFirst() }
        let store = store(source)
        store.update(account: first)
        await settle(store)
        store.setFavorite(track, true, as: first)
        while !gate.isWaiting { await Task.yield() }

        store.update(account: nil)
        #expect(store.eraseData(of: first, openings: store.openings(of: first)) == .erased)
        store.update(account: first)
        store.rate(album, stars: 4, as: first)
        gate.open()
        await settle(store)

        let targets = source.calls.compactMap { call -> String? in
            if case .deliver(let target, _) = call { target } else { nil }
        }
        #expect(targets == [PersonalWrite.setRating(album, stars: 4).target])
        #expect(store.state.view?.rating(of: album) == 4)
        #expect(store.state.view?.isFavorite(track) == false)
    }

    /// D8 bis : effacé pendant la requête elle-même, le retour de l'écriture
    /// d'avant — remise ou en échec — ne se note pas dans la nouvelle file,
    /// dont la première écriture a le même rang. En échec, la nouvelle échoue
    /// une fois à son tour, puis passe : un échec d'avant compté sur elle la
    /// laisserait en file.
    @Test func erasureDuringTheRequestLeavesTheNewQueueAlone() async throws {
        let cases: [(failure: ServerError?, ratingSends: Int)] = [(nil, 1), (.unexpected(status: 500, code: nil), 2)]
        for (failure, ratingSends) in cases {
            let source = InMemoryPersonalDataSource(holder: first)
            if let failure {
                source.fail(.deliver, with: failure)
                source.fail(.deliver, with: failure)
            }
            let repository = InMemoryPersonalDataRepository()
            let store = store(source, repository)
            store.update(account: first)
            await settle(store)
            source.hold()
            let before = source.calls.count
            store.setFavorite(track, true, as: first)
            await source.callsReceived(before + 1)

            store.update(account: nil)
            #expect(store.eraseData(of: first, openings: store.openings(of: first)) == .erased)
            store.update(account: first)
            store.rate(album, stars: 4, as: first)
            source.releaseHeld()
            await settle(store)

            let rating = PersonalWrite.setRating(album, stars: 4).target
            let targets = source.calls.compactMap { call -> String? in
                if case .deliver(let target, _) = call { target } else { nil }
            }
            #expect(targets.filter { $0 == rating }.count == ratingSends, "\(String(describing: failure))")
            #expect(store.state.view?.rating(of: album) == 4, "\(String(describing: failure))")
            #expect(repository.stored(first.storageKey)?.writes.items.isEmpty == true, "\(String(describing: failure))")
        }
    }

    /// D8 bis : une lecture commencée avant l'effacement ne recrée aucun
    /// signet.
    @Test func bookmarkFromBeforeTheErasureIsRefused() {
        let repository = InMemoryPersonalDataRepository()
        let store = store(InMemoryPersonalDataSource(holder: first), repository)
        store.update(account: first)
        let epoch = store.epoch(of: first)
        let openings = store.openings(of: first)
        store.update(account: nil)
        #expect(store.eraseData(of: first, openings: openings) == .erased)

        #expect(!store.setBookmark(trackID: trackID, at: .seconds(60), as: first, epoch: epoch))
        #expect(!store.removeBookmark(trackID: trackID, as: first, epoch: epoch))
        #expect(repository.stored(first.storageKey) == nil)
    }

    /// D8 bis : un effacement que la base refuse le dit, et l'époque a
    /// avancé quand même.
    @Test func refusedErasureSaysSoAndStillAdvancesTheEpoch() {
        let repository = InMemoryPersonalDataRepository()
        let store = store(InMemoryPersonalDataSource(holder: first), repository)
        store.update(account: first)
        let openings = store.openings(of: first)
        store.update(account: nil)
        repository.writeFailure = CocoaError(.fileWriteNoPermission)

        #expect(store.eraseData(of: first, openings: openings) == .failed)
        #expect(store.epoch(of: first) == 1)
    }

    /// La copie du catalogue a sa base, et part avec les données du compte,
    /// même si l'une des deux refuse : l'effacement entier est alors à
    /// reprendre (D8 ter).
    @Test func erasureTakesTheCatalogCopyAlong() throws {
        let repository = InMemoryPersonalDataRepository()
        let copies = InMemoryCatalogCopyRepository()
        let store = PersonalDataStore(
            source: InMemoryPersonalDataSource(holder: first),
            repository: repository,
            catalogCopies: copies,
        )
        func fill() throws {
            try repository.save(PersonalAccountData(cursor: 4), playlistSongs: .none, for: first.storageKey)
            let library = RemoteLibrary(id: "lib", name: "Musique", head: 1)
            try copies.align([library], lease: copies.lease(for: first.storageKey))
        }

        // La copie refuse : le reste s'efface quand même.
        try fill()
        copies.failure = CocoaError(.fileWriteNoPermission)
        #expect(store.eraseData(of: first, openings: 0) == .failed)
        #expect(repository.stored(first.storageKey) == nil)
        copies.failure = nil
        #expect(try copies.libraries(of: first.storageKey).count == 1)

        // Le reste refuse : la copie s'efface quand même.
        try fill()
        repository.writeFailure = CocoaError(.fileWriteNoPermission)
        #expect(store.eraseData(of: first, openings: 0) == .failed)
        #expect(try copies.libraries(of: first.storageKey).isEmpty)
        repository.writeFailure = nil

        // Abandonné, l'effacement ne touche ni l'un ni l'autre.
        try fill()
        #expect(store.eraseData(of: first, openings: 3) == .abandoned)
        #expect(try copies.libraries(of: first.storageKey).count == 1)

        #expect(store.eraseData(of: first, openings: 0) == .erased)
        #expect(repository.stored(first.storageKey) == nil)
        #expect(try copies.libraries(of: first.storageKey).isEmpty)
    }
}

/// Retient le premier passage jusqu'à [open] ; les suivants passent.
@MainActor
private final class Gate {

    private var continuation: CheckedContinuation<Void, Never>?
    private var passes = 0

    var isWaiting: Bool { continuation != nil }

    func passFirst() async {
        passes += 1
        guard passes == 1 else { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func open() {
        continuation?.resume()
        continuation = nil
    }
}
