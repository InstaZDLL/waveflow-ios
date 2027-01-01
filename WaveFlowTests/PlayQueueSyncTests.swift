import Foundation
import Testing
@testable import WaveFlow

/// La file de lecture envoyée au serveur par la file d'écritures (PL24 à PL36
/// d'Android), et la révision qui l'empêche d'écraser sans le savoir celle
/// d'un autre appareil.
@MainActor
struct PlayQueueSyncTests {

    private let account = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let other = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private static func id(_ index: Int) -> String {
        "6f1c1d2e-0000-4000-8000-" + String(repeating: "0", count: 12 - String(index).count) + String(index)
    }

    private func queue(_ index: Int, at positionMs: Int64 = 0, client: String = "iPhone") throws -> PlayQueueWrite {
        try #require(PlayQueueWrite(
            trackIDs: [Self.id(index), Self.id(index + 1)],
            currentID: Self.id(index),
            positionMs: positionMs,
            client: client,
        ))
    }

    private func store(
        _ source: InMemoryPersonalDataSource,
        _ repository: InMemoryPersonalDataRepository,
    ) -> PersonalDataStore {
        PersonalDataStore(source: source, repository: repository) { _ in
            try await Task.sleep(for: .seconds(1_000_000))
        }
    }

    /// Un store ouvert sur le compte, sa première relève faite.
    private func opened(
        _ source: InMemoryPersonalDataSource,
        _ repository: InMemoryPersonalDataRepository? = nil,
    ) async -> PersonalDataStore {
        let store = store(source, repository ?? InMemoryPersonalDataRepository())
        store.update(account: account)
        await settle(store)
        return store
    }

    private func settle(_ store: PersonalDataStore) async {
        while store.refreshTask != nil || store.flushTask != nil {
            await store.refreshTask?.value
            await store.flushTask?.value
        }
    }

    private func deliveries(_ source: InMemoryPersonalDataSource) -> [UUID] {
        source.calls.compactMap { if case .deliver("queue", let id) = $0 { id } else { nil } }
    }

    private func revisionReads(_ source: InMemoryPersonalDataSource) -> Int {
        source.calls.count { $0 == .playQueueRevision }
    }

    private func waiting(_ repository: InMemoryPersonalDataRepository, _ account: CatalogAccount) -> [PendingWrite] {
        repository.stored(account.storageKey)?.writes.items ?? []
    }

    // MARK: - La révision tenue

    /// PL29, PL32 : la première lit la révision du serveur, les suivantes la
    /// connaissent. Remise, elle quitte la file aussitôt, sans relève.
    @Test func firstQueueReadsTheRevisionAndTheNextHoldIt() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        source.setPlayQueue(try queue(8, client: "Pixel 8"), by: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        let snapshots = source.calls.count

        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)

        #expect(source.playQueue(of: account)?.queue.replacing(revision: nil) == (try queue(1)))
        #expect(source.playQueue(of: account)?.revision == 2)
        #expect(repository.stored(account.storageKey)?.playQueueRevision == 2)
        #expect(waiting(repository, account).isEmpty)
        #expect(source.calls.count == snapshots + 2)

        store.sendPlayQueue(try queue(1, at: 9_000), as: account, epoch: 0)
        await settle(store)

        #expect(source.playQueue(of: account)?.queue.positionMs == 9_000)
        #expect(revisionReads(source) == 1)
    }

    /// PL36 : elle survit au redémarrage.
    @Test func heldRevisionSurvivesARelaunch() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let first = await opened(source, repository)
        first.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(first)

        let second = await opened(source, repository)
        second.sendPlayQueue(try queue(2), as: account, epoch: 0)
        await settle(second)

        #expect(source.playQueue(of: account)?.revision == 2)
        #expect(revisionReads(source) == 1)
    }

    /// Rangée avec la file, elle se relit, même quand la projection ne se lit
    /// plus ; un enregistrement d'avant elle n'en a pas.
    @Test func revisionIsKeptWithTheQueue() throws {
        var data = PersonalAccountData(cursor: 4)
        data.playQueueRevision = 7
        data.writes.enqueue(.playQueue(try queue(1)))
        let payload = try JSONEncoder().encode(data)
        #expect(try PersonalAccountData.decoded(from: payload) == data)

        var fields = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        fields["projection"] = "abîmée"
        let damaged = try PersonalAccountData.decoded(from: JSONSerialization.data(withJSONObject: fields))
        #expect(damaged.cursor == nil)
        #expect(damaged.writes == data.writes)
        #expect(damaged.playQueueRevision == 7)

        fields["projection"] = nil
        fields["playQueueRevision"] = nil
        #expect(try PersonalAccountData.decoded(from: JSONSerialization.data(withJSONObject: fields)).playQueueRevision == nil)
    }

    // MARK: - Hors ligne

    /// PL24, D17 : hors ligne, seule la dernière part au retour du réseau. Une
    /// révision qui ne se lit pas ne marque rien : la file reste remplaçable
    /// (PL31).
    @Test func offlineOnlyTheLastQueueLeaves() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        source.failure = URLError(.notConnectedToInternet)
        for index in 1...3 {
            store.sendPlayQueue(try queue(index), as: account, epoch: 0)
            await settle(store)
        }
        #expect(waiting(repository, account).map(\.wasTried) == [false])
        #expect(waiting(repository, account).map(\.attempts) == [0])

        source.failure = nil
        store.flushWrites()
        await settle(store)

        #expect(deliveries(source).count == 1)
        #expect(source.playQueue(of: account)?.queue.trackIDs == (try queue(3)).trackIDs)
    }

    /// PL31 : partie sans réponse, elle repart avec le même corps et le même
    /// identifiant. Le serveur la reconnaît, et la révision ne se relit pas.
    @Test func unansweredQueueIsReplayedAsItWas() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        source.fail(.deliver, with: URLError(.networkConnectionLost))
        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)
        let sent = try #require(waiting(repository, account).first)
        #expect(sent.wasTried)
        #expect(sent.write.playQueue?.revision == 0)
        source.applyUnanswered(sent.write, operationID: sent.operationID, for: account)

        store.flushWrites()
        await settle(store)

        #expect(deliveries(source) == [sent.operationID, sent.operationID])
        #expect(source.playQueue(of: account)?.revision == 1)
        #expect(repository.stored(account.storageKey)?.playQueueRevision == 1)
        #expect(waiting(repository, account).isEmpty)
        #expect(revisionReads(source) == 1)
    }

    /// PL32 : la remise et la révision s'écrivent ensemble. Refusées par la
    /// base, rien n'avance, et le rejeu les rend.
    @Test func deliveryAndRevisionAreWrittenTogether() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)
        source.hold()
        store.sendPlayQueue(try queue(2), as: account, epoch: 0)
        await source.callsReceived(source.calls.count + 1)
        repository.writeFailure = CocoaError(.fileWriteOutOfSpace)
        source.releaseHeld()
        await settle(store)
        #expect(source.playQueue(of: account)?.revision == 2)
        #expect(repository.stored(account.storageKey)?.playQueueRevision == 1)
        #expect(waiting(repository, account).count == 1)

        repository.writeFailure = nil
        store.flushWrites()
        await settle(store)

        #expect(source.playQueue(of: account)?.revision == 2)
        #expect(repository.stored(account.storageKey)?.playQueueRevision == 2)
        #expect(waiting(repository, account).isEmpty)
    }

    // MARK: - Un autre appareil

    /// PL33 : la file d'un autre appareil reste. Celles qui attendaient
    /// derrière partent avec la refusée, sans essai, et les autres écritures
    /// passent ; la suivante relit la révision.
    @Test func queueOfAnotherDeviceIsNotOverwritten() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)
        source.fail(.deliver, with: URLError(.networkConnectionLost))
        store.sendPlayQueue(try queue(2), as: account, epoch: 0)
        await settle(store)
        source.setPlayQueue(try queue(8, client: "Pixel 8"), by: account)
        source.hold()
        let received = source.calls.count
        store.sendPlayQueue(try queue(3), as: account, epoch: 0)
        store.setFavorite(ServerEntity(.track, id: Self.id(5)), true, as: account)
        await source.callsReceived(received + 1)
        source.releaseHeld()
        await settle(store)

        #expect(source.playQueue(of: account)?.queue.client == "Pixel 8")
        #expect(repository.stored(account.storageKey)?.playQueueRevision == nil)
        #expect(waiting(repository, account).isEmpty)
        #expect(deliveries(source).count == 3)
        #expect(store.state.view?.isFavorite(ServerEntity(.track, id: Self.id(5))) == true)
        #expect(store.retryTask == nil)

        store.sendPlayQueue(try queue(4), as: account, epoch: 0)
        await settle(store)
        #expect(source.playQueue(of: account)?.queue.trackIDs == (try queue(4)).trackIDs)
        #expect(revisionReads(source) == 2)
    }

    /// PL35 : un identifiant déjà pris en demande un neuf, avec le même corps.
    @Test func conflictKeepsTheNamedRevision() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        source.fail(.deliver, with: ServerError.operationConflict)

        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)

        let renewed = try #require(waiting(repository, account).first)
        #expect(renewed.attempts == 1)
        #expect(renewed.write.playQueue?.revision == 0)
        #expect(deliveries(source).first != renewed.operationID)
        store.flushWrites()
        await settle(store)
        #expect(source.playQueue(of: account)?.revision == 1)
        #expect(revisionReads(source) == 1)
    }

    // MARK: - La lecture de la révision

    /// PL31 : une panne du serveur compte un essai, sans quoi la file en tête
    /// bloquerait les autres écritures sans fin ; un 404 l'abandonne.
    @Test func revisionFailuresCountLikeDeliveries() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        source.fail(.playQueueRevision, with: ServerError.unexpected(status: 500, code: nil))
        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)
        #expect(waiting(repository, account).map(\.attempts) == [1])
        #expect(waiting(repository, account).map(\.wasTried) == [false])

        source.fail(.playQueueRevision, with: ServerError.unauthorized)
        store.flushWrites()
        await settle(store)
        #expect(waiting(repository, account).map(\.attempts) == [1])
        #expect(store.retryTask == nil)

        source.fail(.playQueueRevision, with: ServerError.notFound)
        store.flushWrites()
        await settle(store)
        #expect(waiting(repository, account).isEmpty)
        #expect(deliveries(source).isEmpty)
    }

    /// Une file remplacée pendant la lecture de la révision ne part pas : la
    /// plus récente passe, avec sa propre lecture.
    @Test func queueReplacedDuringTheRevisionReadDoesNotLeave() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let store = await opened(source)
        source.hold()
        let received = source.calls.count
        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await source.callsReceived(received + 1)

        store.sendPlayQueue(try queue(2), as: account, epoch: 0)
        source.releaseHeld()
        await settle(store)

        #expect(deliveries(source).count == 1)
        #expect(source.playQueue(of: account)?.queue.trackIDs == (try queue(2)).trackIDs)
    }

    /// PL34 : un serveur d'avant la révision reçoit la file sans elle, et
    /// n'est interrogé qu'une fois.
    @Test func serverWithoutRevisionsIsAskedOnce() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        source.hasPlayQueueRevisions = false
        source.setPlayQueue(try queue(8, client: "Pixel 8"), by: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)

        for index in 1...2 {
            store.sendPlayQueue(try queue(index), as: account, epoch: 0)
            await settle(store)
            #expect(source.playQueue(of: account)?.queue == (try queue(index)))
        }

        #expect(revisionReads(source) == 1)
        #expect(repository.stored(account.storageKey)?.playQueueRevision == nil)
    }

    // MARK: - Le compte

    /// PL26 : la file d'un compte quitté attend son retour ; effacé depuis, il
    /// n'en reçoit pas.
    @Test func queueStaysWithItsAccountAndEpoch() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        source.holder = other
        store.update(account: other)
        await settle(store)

        #expect(store.sendPlayQueue(try queue(1), as: account, epoch: 0))
        await settle(store)
        #expect(deliveries(source).isEmpty)
        #expect(waiting(repository, account).count == 1)

        #expect(store.eraseData(of: account, openings: store.openings(of: account)) == .erased)
        #expect(!store.sendPlayQueue(try queue(1), as: account, epoch: 0))
        #expect(waiting(repository, account).isEmpty)
    }

    /// Un 412 arrivé après l'effacement du compte ne retire rien de sa
    /// nouvelle file (PL33, D8 bis).
    @Test func movedRevisionAfterAnErasureLeavesTheNewQueue() async throws {
        let source = InMemoryPersonalDataSource(holder: account)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened(source, repository)
        store.sendPlayQueue(try queue(1), as: account, epoch: 0)
        await settle(store)
        source.hold()
        let received = source.calls.count
        store.sendPlayQueue(try queue(2), as: account, epoch: 0)
        await source.callsReceived(received + 1)
        source.fail(.deliver, with: ServerError.queueRevisionMoved)

        store.update(account: nil)
        #expect(store.eraseData(of: account, openings: store.openings(of: account)) == .erased)
        store.update(account: account)
        store.sendPlayQueue(try queue(3), as: account, epoch: store.epoch(of: account))
        source.releaseHeld()
        await settle(store)

        #expect(source.playQueue(of: account)?.queue.trackIDs == (try queue(3)).trackIDs)
        #expect(repository.stored(account.storageKey)?.playQueueRevision == 2)
    }

    // MARK: - Ce que le serveur refuserait

    @Test func refusesWhatTheServerWouldAlwaysRefuse() {
        let id = Self.id(1)
        func write(_ ids: [String], current: String = id, at positionMs: Int64 = 0) -> PlayQueueWrite? {
            PlayQueueWrite(trackIDs: ids, currentID: current, positionMs: positionMs, client: nil)
        }
        #expect(write([]) == nil)
        #expect(write([id, "album/1"]) == nil)
        #expect(write([id], at: -1) == nil)
        #expect(write(Array(repeating: id, count: 10_000)) != nil)
        #expect(write(Array(repeating: id, count: 10_001)) == nil)
        #expect(write([id])?.request.body == #"{"current":"\#(id)","position_ms":0,"track_ids":["\#(id)"]}"#)
    }
}
