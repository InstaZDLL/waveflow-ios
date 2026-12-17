import Foundation
import Testing
@testable import WaveFlow

/// L'envoi des écoutes au serveur et le signal « en cours d'écoute » : la
/// file sur disque, le tableau des réponses, le rythme et les réveils, contre
/// `InMemoryScrobbleDestination`, qui refuse comme le client réel.
@Suite(.timeLimit(.minutes(1)))
struct ScrobbleStoreTests {

    private static let ana = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")
    private static let bea = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "bea")
    private static let trackID = "11111111-2222-4333-8444-555555555555"
    private static let otherTrackID = "66666666-7777-4888-9999-000000000000"

    private static let neverEnding: (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(1_000_000))
    }

    private func store(
        _ destination: InMemoryScrobbleDestination,
        _ storage: (any ScrobbleStorage)? = nil,
        network: (any NetworkReturnWatch)? = nil,
        retryPause: @escaping (Duration) async throws -> Void = Self.neverEnding,
        now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_700_000_000) },
        clock: (() -> ContinuousClock.Instant)? = nil,
    ) -> ScrobbleStore {
        // Figée par défaut, comme l'heure murale : une machine chargée ne fait
        // pas tomber l'échéance d'une route absente au milieu d'un test. Seuls
        // les tests de l'échéance la font avancer.
        let frozen = ContinuousClock.now
        return ScrobbleStore(
            destination: destination,
            storage: storage ?? InMemoryScrobbleStorage(),
            network: network,
            retryPause: retryPause,
            now: now,
            clock: clock ?? { frozen },
        )
    }

    /// Attend la fin de la tournée en cours et de celles qu'elle relance.
    private func settle(_ store: ScrobbleStore) async {
        while let flush = store.flushTask { await flush.value }
    }

    /// Cède la main jusqu'à ce que `condition` tienne. La limite de temps
    /// annule le test sans arrêter la boucle : elle écoute l'annulation, et
    /// une attente qui ne vient pas devient un échec au lieu de tourner.
    private func waitUntil(_ condition: () -> Bool) async throws {
        while !condition() {
            try Task.checkCancellation()
            await Task.yield()
        }
    }

    // MARK: - La file

    /// N5 : l'écoute est sur disque quand le serveur la reçoit, avec son
    /// identifiant d'opération.
    @Test func writesTheListenBeforeSendingIt() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let storage = InMemoryScrobbleStorage()
        var onDisk: [[PendingScrobble]] = []
        destination.onSubmit = { _ in onDisk.append(storage.scrobbles) }
        let store = store(destination, storage)
        store.update(account: Self.ana)

        #expect(store.record(trackID: Self.trackID, as: Self.ana))
        await settle(store)

        let sent = destination.submitted
        #expect(sent.count == 1)
        #expect(onDisk.first?.map(\.operationID) == sent.map(\.operationID))
        #expect(sent.first?.playedAtMs == 1_700_000_000_000)
        // Reçue : elle sort de la file, sur disque aussi.
        #expect(storage.scrobbles.isEmpty)
    }

    /// N5 : une file qui ne s'écrit pas ne prend pas l'écoute, et rien ne
    /// part.
    @Test func dropsAListenTheDiskRefuses() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let storage = InMemoryScrobbleStorage()
        storage.failsToSave = true
        let store = store(destination, storage)
        store.update(account: Self.ana)

        #expect(!store.record(trackID: Self.trackID, as: Self.ana))
        await settle(store)

        #expect(destination.calls.isEmpty)
        #expect(store.pending.isEmpty)
    }

    /// Une file qu'on n'a pas su lire n'est jamais réécrite à l'aveugle.
    @Test func neverOverwritesAQueueItCouldNotRead() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let kept = PendingScrobble(account: Self.ana, trackID: Self.trackID, playedAt: Date())
        let storage = InMemoryScrobbleStorage([kept])
        storage.failsToLoad = true
        let store = store(destination, storage)

        #expect(!store.record(trackID: Self.otherTrackID, as: Self.ana))
        #expect(storage.scrobbles == [kept])
        #expect(storage.saves == 0)

        // Lisible de nouveau : rien n'est perdu.
        storage.failsToLoad = false
        store.update(account: Self.ana)
        await settle(store)
        #expect(destination.submitted.map(\.operationID) == [kept.operationID])
    }

    /// N2 : un identifiant qui n'est pas un UUID n'entre pas en file.
    @Test func refusesATrackThatIsNotAServerOne() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let store = store(destination)
        store.update(account: Self.ana)

        #expect(!store.record(trackID: "Musique/joga.m4a", as: Self.ana))
        await settle(store)

        #expect(destination.calls.isEmpty)
    }

    /// N13 : ce qui reste en file repart au lancement suivant, sur le vrai
    /// fichier.
    @Test func sendsWhatTheLastLaunchLeftBehind() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "ScrobbleStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "PendingScrobbles.json")

        // Un premier lancement, sans session : l'écoute attend.
        let before = store(InMemoryScrobbleDestination(), ScrobbleFile(url: file))
        #expect(before.record(trackID: Self.trackID, as: Self.ana))
        let operation = try #require(before.pending.first?.operationID)

        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let after = store(destination, ScrobbleFile(url: file))
        after.update(account: Self.ana)
        await settle(after)

        #expect(destination.submitted.map(\.operationID) == [operation])
        #expect(try ScrobbleFile(url: file).load().isEmpty)
    }

    // MARK: - Les comptes

    /// N3 : une écoute ne part que vers son compte ; les autres attendent le
    /// leur, sans essai compté, et partent à son ouverture.
    @Test func sendsEachListenToItsOwnAccountOnly() async {
        let destination = InMemoryScrobbleDestination(holder: Self.bea)
        let store = store(destination)
        store.update(account: Self.bea)

        // Une file orpheline : son morceau finit sous le compte quitté.
        store.record(trackID: Self.trackID, as: Self.ana)
        store.record(trackID: Self.otherTrackID, as: Self.bea)
        await settle(store)

        #expect(destination.submitted.map(\.trackID) == [Self.otherTrackID])
        #expect(destination.submitted.map(\.account) == [Self.bea])
        #expect(store.pending.map(\.account) == [Self.ana])
        #expect(store.pending.first?.failures == 0)

        destination.holder = Self.ana
        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.map(\.account) == [Self.bea, Self.ana])
        #expect(store.pending.isEmpty)
    }

    /// N3 : une déconnexion ne vide rien ; le retour du compte envoie.
    @Test func keepsListensAcrossASignOut() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let store = store(destination)
        store.update(account: nil)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        #expect(destination.calls.isEmpty)

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 1)
    }

    /// Le client lève une annulation quand la session a changé pendant
    /// l'envoi, même si le serveur l'a prise : l'écoute reste, sans essai
    /// compté, et rien n'attend.
    @Test func waitsWithoutCountingWhenTheSessionChangedMeanwhile() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.onSubmit = { _ in destination.holder = Self.bea }
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 1)
        #expect(store.pending.first?.failures == 0)
        #expect(store.retryTask == nil)
    }

    // MARK: - Les réponses (N8)

    /// Pas de réseau, une semaine durant : aucun essai compté (N9).
    @Test func countsNoFailureWithoutNetwork() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = Array(repeating: URLError(.notConnectedToInternet), count: 15)
        let store = store(destination)
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        for _ in 1..<15 {
            store.flush()
            await settle(store)
        }

        #expect(destination.submitted.count == 15)
        #expect(store.pending.count == 1)
        #expect(store.pending.first?.failures == 0)
        // Le même identifiant d'opération à chaque essai (N6).
        #expect(Set(destination.submitted.map(\.operationID)).count == 1)
    }

    /// Ce qui ne compte pas d'essai : l'écoute reste, et la tournée attend.
    @Test(arguments: [
        ServerError.redirected,
        .unavailable,
        .rateLimited,
        .unexpected(status: 502, code: nil),
        .unexpected(status: 504, code: nil),
        .unexpected(status: 200, code: nil),
        .unexpected(status: 302, code: nil),
        // Un 404 sans le code du serveur : un relais, une route absente.
        .unexpected(status: 404, code: nil),
    ])
    func keepsWithoutCounting(error: ServerError) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [error]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.first?.failures == 0)
        #expect(store.retryTask != nil)
    }

    /// Un renouvellement de session qui échoue sans refus : l'écoute n'est
    /// pas partie.
    @Test func keepsWithoutCountingWhenTheSessionCannotBeRenewed() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [SessionUnavailable(underlying: ServerError.notFound)]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.first?.failures == 0)
        #expect(store.retryTask != nil)
    }

    /// Un refus de la session — deux 401, ou un 403 — attend un réveil, sans
    /// essai compté ni minuterie.
    @Test(arguments: [ServerError.unauthorized, .forbidden])
    func waitsForAWakeWhenTheSessionIsRefused(error: ServerError) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [error]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.first?.failures == 0)
        #expect(store.retryTask == nil)

        store.flush()
        await settle(store)
        #expect(store.pending.isEmpty)
    }

    /// Une écoute notée sous `https://hôte:443` part quand la session se
    /// rouvre sous `https://hôte` : le même compte à la clé près (D1), envoyé
    /// sous l'adresse de la session.
    @Test func sendsTheListenOfTheSameAccountUnderAnotherSpelling() async {
        let spelled = CatalogAccount(server: URL(string: "https://music.example.com:443")!, username: "ana")
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let store = store(destination)
        store.update(account: nil)
        store.record(trackID: Self.trackID, as: spelled)

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.map(\.account) == [Self.ana])
        #expect(store.pending.isEmpty)
    }

    // MARK: - Le 404 vérifié au catalogue

    /// Une piste supprimée : le catalogue confirme le 404, l'écoute sort et la
    /// tournée continue avec la suivante.
    @Test func abandonsTheListenOfADeletedTrack() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.gone)]
        let store = store(destination)
        store.update(account: nil)
        store.record(trackID: Self.trackID, as: Self.ana)
        store.record(trackID: Self.otherTrackID, as: Self.ana)

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.checkedTrackIDs == [Self.trackID])
        #expect(destination.submitted.map(\.trackID) == [Self.trackID, Self.otherTrackID])
        #expect(store.pending.isEmpty)
    }

    /// La piste existe : c'est la route `/scrobbles` qui manque. L'écoute
    /// reste sans essai compté, et la tournée s'arrête jusqu'au délai — pas
    /// une vérification par écoute.
    @Test func keepsTheListenWhenTheRouteIsMissing() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.present)]
        let store = store(destination)
        store.update(account: nil)
        store.record(trackID: Self.trackID, as: Self.ana)
        store.record(trackID: Self.otherTrackID, as: Self.ana)

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.checkedTrackIDs == [Self.trackID])
        #expect(destination.submitted.map(\.trackID) == [Self.trackID])
        #expect(store.pending.map(\.failures) == [0, 0])
        #expect(store.retryTask != nil)
    }

    /// Une route absente pose l'échéance du délai en cours : d'ici là, ni
    /// les écoutes notées, ni le premier plan, ni le retour du réseau ne
    /// relancent d'envoi ni de vérification. L'attente finie, une tournée.
    @Test func holdsTheWakesUntilTheDeadlineWhenTheRouteIsMissing() async throws {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.present)]
        let network = FakeNetwork()
        let pause = PauseGate()
        let store = store(destination, network: network, retryPause: { _ in try await pause.wait() })
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        #expect(destination.submitted.count == 1)
        #expect(destination.checkedTrackIDs.count == 1)

        store.record(trackID: Self.otherTrackID, as: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        store.flush()
        network.returns()
        await settle(store)
        #expect(destination.submitted.count == 1)
        #expect(destination.checkedTrackIDs.count == 1)
        #expect(store.pending.count == 3)

        // La reprise est une tâche à part, que `settle` n'attend pas : ouvert
        // avant qu'elle n'entre dans l'attente, le portillon ne retiendrait
        // personne, et elle y resterait jusqu'à la limite de temps.
        try await waitUntil { pause.isWaiting }
        pause.open()
        try await waitUntil { destination.submitted.count == 4 }
        await settle(store)
        #expect(destination.checkedTrackIDs.count == 1)
        #expect(store.pending.isEmpty)
    }

    /// Le réseau revenu pendant la tournée qui trouve la route absente ne
    /// relance rien, et l'attente du délai est bien posée.
    @Test func keepsTheWaitWhenTheNetworkReturnsDuringAMissingRoute() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.present)]
        let network = FakeNetwork()
        destination.onSubmit = { _ in network.returns() }
        let store = store(destination, network: network)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 1)
        #expect(store.retryTask != nil)
    }

    /// L'échéance se mesure sur l'horloge monotone : l'heure murale réglée
    /// en avant d'une heure, puis en arrière, ne laisse passer aucun réveil
    /// avant la fin du délai.
    @Test func waitsOnAMonotonicClockWhenTheWallClockJumps() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.present)]
        var wall = Date(timeIntervalSince1970: 1_700_000_000)
        let instant = ContinuousClock.now
        let store = store(destination, now: { wall }, clock: { instant })
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        wall += 3_600
        store.record(trackID: Self.otherTrackID, as: Self.ana)
        await settle(store)
        wall -= 7_200
        store.flush()
        await settle(store)

        #expect(destination.submitted.count == 1)
        #expect(store.pending.count == 2)
    }

    /// La tournée que lance la fin de l'attente consomme l'échéance, même si
    /// l'horloge ne l'a pas encore atteinte : une écoute notée ensuite part,
    /// au lieu d'attendre un minuteur qui n'existe plus.
    @Test func consumesTheDeadlineWhenItsRoundStarts() async throws {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.present)]
        let pause = PauseGate()
        let instant = ContinuousClock.now
        let store = store(destination, retryPause: { _ in try await pause.wait() }, clock: { instant })
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        try await waitUntil { pause.isWaiting }
        pause.open()
        try await waitUntil { destination.submitted.count == 2 }
        await settle(store)
        #expect(store.pending.isEmpty)

        store.record(trackID: Self.otherTrackID, as: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 3)
        #expect(store.pending.isEmpty)
    }

    /// L'ouverture d'un compte lève l'échéance : une reconnexion peut viser
    /// un serveur mis à jour.
    @Test func liftsTheDeadlineWhenAnAccountOpens() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.success(.present)]
        let store = store(destination)
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        store.update(account: nil)
        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 2)
        #expect(store.pending.isEmpty)
    }

    /// Une vérification qui échoue pour l'instant — réseau, 429, 5xx — garde
    /// l'écoute, sans essai compté, pour le délai suivant.
    @Test(arguments: [
        URLError(.notConnectedToInternet),
        ServerError.rateLimited,
        ServerError.unavailable,
        ServerError.unexpected(status: 500, code: nil),
        ServerError.unexpected(status: 502, code: nil),
    ] as [any Error & Sendable])
    func keepsTheListenWhenTheCheckFailsForNow(error: any Error & Sendable) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.failure(error)]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.map(\.failures) == [0])
        #expect(store.retryTask != nil)
    }

    /// Une réponse qui ne tranche pas garde l'écoute par précaution :
    /// 404 sans code, redirection, corps illisible, session indisponible.
    @Test(arguments: [
        ServerError.unexpected(status: 404, code: nil),
        ServerError.redirected,
        DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "page d'un relais")),
        SessionUnavailable(underlying: ServerError.notFound),
    ] as [any Error & Sendable])
    func keepsTheListenWhenTheCheckIsAmbiguous(error: any Error & Sendable) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.failure(error)]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.map(\.failures) == [0])
        #expect(store.retryTask != nil)
    }

    /// Une vérification refusée, ou partie sous une autre connexion : les
    /// règles de session, sans abandon — l'écoute attend un réveil.
    @Test(arguments: [ServerError.unauthorized, .forbidden])
    func waitsForAWakeWhenTheCheckIsRefused(error: ServerError) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.notFound]
        destination.trackPresences = [.failure(error)]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.map(\.failures) == [0])
        #expect(store.retryTask == nil)
    }

    /// 404 et 409 `conflict` ne changeront pas : l'écoute sort, et la tournée
    /// continue avec la suivante.
    @Test(arguments: [ServerError.notFound, .operationConflict])
    func abandonsWhatWillNeverChange(error: ServerError) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [error]
        let store = store(destination)
        store.update(account: nil)
        store.record(trackID: Self.trackID, as: Self.ana)
        store.record(trackID: Self.otherTrackID, as: Self.ana)

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.map(\.trackID) == [Self.trackID, Self.otherTrackID])
        #expect(store.pending.isEmpty)
        #expect(store.retryTask == nil)
    }

    /// Le reste compte un essai — un 409 au code inconnu compris : jamais sur
    /// le statut seul —, et le dixième abandonne (N9).
    @Test(arguments: [
        ServerError.unexpected(status: 500, code: nil),
        ServerError.unexpected(status: 400, code: nil),
        ServerError.validation(message: nil),
        ServerError.cursorExpired,
        ServerError.unexpected(status: 409, code: "autre"),
    ] as [any Error & Sendable])
    func countsEveryOtherFailureUpToTen(error: any Error & Sendable) async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = Array(repeating: error, count: ScrobbleQueue.maxFailures)
        let store = store(destination)
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        #expect(store.pending.first?.failures == 1)

        for _ in 2..<ScrobbleQueue.maxFailures {
            store.flush()
            await settle(store)
        }
        #expect(store.pending.first?.failures == 9)

        store.flush()
        await settle(store)
        #expect(store.pending.isEmpty)
    }

    /// Une réponse illisible compte aussi.
    @Test func countsAnUnreadableAnswer() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: ""))]
        let store = store(destination)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(store.pending.first?.failures == 1)
    }

    // MARK: - Le rythme

    /// N10 : la plus ancienne d'abord, une à la fois, et le premier échec
    /// arrête la tournée.
    @Test func stopsTheRoundAtTheFirstFailure() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let store = store(destination)
        store.update(account: nil)
        store.record(trackID: Self.trackID, as: Self.ana)
        store.record(trackID: Self.otherTrackID, as: Self.ana)
        destination.submitFailures = [URLError(.timedOut)]

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.map(\.trackID) == [Self.trackID])
        #expect(store.pending.count == 2)
    }

    /// N11 : 30 s, puis le double à chaque échec, sans dépasser 30 min ; un
    /// envoi réussi ramène à 30 s.
    @Test func doublesTheWaitUpToHalfAnHour() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = Array(repeating: URLError(.timedOut), count: 8)
        var waited: [Duration] = []
        let store = store(destination, retryPause: { waited.append($0) })
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)

        while store.flushTask != nil || store.retryTask != nil {
            await store.flushTask?.value
            await store.retryTask?.value
        }

        #expect(waited.map { $0.components.seconds } == [30, 60, 120, 240, 480, 960, 1_800, 1_800])
        #expect(store.pending.isEmpty)
        #expect(store.retryDelay == .seconds(30))
    }

    /// N12 : au retour au premier plan, `RootView` relance l'envoi — iOS a pu
    /// suspendre l'application pendant l'attente.
    @Test func resumesSendingOnTheReturnToTheForeground() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [URLError(.timedOut)]
        let store = store(destination)
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        #expect(store.retryTask != nil)

        // Ce que fait `RootView` quand la scène redevient active.
        store.flush()
        await settle(store)

        #expect(destination.submitted.count == 2)
        #expect(store.pending.isEmpty)
        #expect(store.retryTask == nil)
    }

    /// N12 : une écoute notée pendant l'attente relance aussitôt.
    @Test func aNewListenCutsTheWaitShort() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [URLError(.timedOut)]
        let store = store(destination)
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        store.record(trackID: Self.otherTrackID, as: Self.ana)
        await settle(store)

        #expect(destination.submitted.map(\.trackID) == [Self.trackID, Self.trackID, Self.otherTrackID])
        #expect(store.pending.isEmpty)
    }

    // MARK: - Le réseau

    /// N12 : le retour du réseau pendant l'attente relance une tournée.
    @Test func networkReturnDuringTheWaitSendsAgain() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [URLError(.notConnectedToInternet)]
        let network = FakeNetwork()
        let store = store(destination, network: network)
        store.update(account: Self.ana)
        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        #expect(store.retryTask != nil)
        #expect(network.isWatching)

        network.returns()
        await settle(store)

        #expect(destination.submitted.count == 2)
        #expect(store.pending.isEmpty)
        // La file vide, le suivi se ferme.
        #expect(!network.isWatching)
    }

    /// N12 : un réseau revenu pendant la requête qui échoue compte : la
    /// tournée suivante part sans attendre.
    @Test func networkReturnDuringTheFailedRequestSendsAgain() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [URLError(.networkConnectionLost)]
        let network = FakeNetwork()
        destination.onSubmit = { _ in if destination.submitted.count == 1 { network.returns() } }
        let store = store(destination, network: network)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 2)
        #expect(store.pending.isEmpty)
    }

    /// N12 : un retour vu pendant un envoi réussi désigne le réseau même de
    /// la requête suivante : il n'écourte pas l'attente de son échec.
    @Test func anOlderReturnDoesNotCutTheWait() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let network = FakeNetwork()
        destination.onSubmit = { _ in
            switch destination.submitted.count {
            case 1: network.returns()
            case 2: destination.submitFailures = [URLError(.timedOut)]
            default: break
            }
        }
        let store = store(destination, network: network)
        store.update(account: nil)
        store.record(trackID: Self.trackID, as: Self.ana)
        store.record(trackID: Self.otherTrackID, as: Self.ana)

        store.update(account: Self.ana)
        await settle(store)

        #expect(destination.submitted.count == 2)
        #expect(store.pending.count == 1)
        #expect(store.retryTask != nil)
    }

    /// Sans session, ni suivi ouvert ni minuterie : seul un réveil relance.
    @Test func watchesNothingWhileBlocked() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.submitFailures = [ServerError.unauthorized]
        let network = FakeNetwork()
        let store = store(destination, network: network)
        store.update(account: Self.ana)

        store.record(trackID: Self.trackID, as: Self.ana)
        await settle(store)
        network.returns()
        await settle(store)

        #expect(!network.isWatching)
        #expect(destination.submitted.count == 1)
    }

    // MARK: - En cours d'écoute

    private static func remote(_ id: String = trackID, _ account: CatalogAccount = ana) -> RemoteTrack {
        RemoteTrack(song: RemoteCatalogFixture.song(id), account: account)
    }

    /// N14 : sans identifiant d'opération ni date, sous le compte du morceau,
    /// et jamais en file.
    @Test func announcesWithoutQueueing() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let store = store(destination)

        store.announceNowPlaying(Self.remote())
        await store.waitForAnnouncements()

        #expect(destination.announced == [.init(trackID: Self.trackID, account: Self.ana, operationID: nil, playedAtMs: nil)])
        #expect(store.pending.isEmpty)
    }

    /// N18 : un seul signal en vol ; le suivant part une fois l'ancien fini,
    /// annulé par lui.
    @Test func keepsOneAnnouncementInFlight() async throws {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.holdsAnnouncements = true
        let store = store(destination)

        store.announceNowPlaying(Self.remote())
        try await waitUntil { destination.announcementsInFlight > 0 }
        store.announceNowPlaying(Self.remote(Self.otherTrackID))
        store.announceNowPlaying(Self.remote())
        try await waitUntil { destination.announced.count >= 2 }
        destination.releaseAnnouncements()
        await store.waitForAnnouncements()

        #expect(destination.mostAnnouncementsInFlight == 1)
        // Le second, annulé par le troisième avant de partir, ne part pas.
        #expect(destination.announced.map(\.trackID) == [Self.trackID, Self.trackID])
    }

    /// Un autre morceau commence : le signal en vol est périmé.
    @Test func withdrawsTheAnnouncementInFlight() async throws {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        destination.holdsAnnouncements = true
        let store = store(destination)

        store.announceNowPlaying(Self.remote())
        try await waitUntil { destination.announcementsInFlight > 0 }
        store.withdrawNowPlaying()
        await store.waitForAnnouncements()

        #expect(destination.announcementsInFlight == 0)
    }

    /// N2 : un identifiant qui n'est pas un UUID ne part pas. Le compte, lui,
    /// ne se juge pas ici : le client refuse un autre compte que celui de la
    /// session avant toute requête (N15, `ScrobbleClientTests`), et le lecteur
    /// n'envoie rien pour une file orpheline, même revenue à son compte
    /// (`RemoteScrobbleTests`).
    @Test func announcesNothingForAnIdentifierThatIsNotAUUID() async {
        let destination = InMemoryScrobbleDestination(holder: Self.ana)
        let store = store(destination)

        store.announceNowPlaying(Self.remote("Musique/joga.m4a"))
        await store.waitForAnnouncements()

        #expect(destination.calls.isEmpty)
    }
}

/// Un suivi du réseau dont le test décide des retours.
/// Le retour du réseau tel que `NetworkReturnMonitor` le lit des chemins.
struct NetworkReturnRuleTests {

    private static func path(usable: Bool = true, _ routes: NetworkPathState.Interface...) -> NetworkPathState {
        NetworkPathState(usable: usable) { routes.contains($0) }
    }

    /// Le chemin du départ n'est pas un retour, ni le même chemin relivré.
    @Test func ignoresTheFirstPathAndTheSameRoute() {
        var rule = NetworkReturnRule()
        let first = rule.receive(Self.path(.wifi))
        let same = rule.receive(Self.path(.wifi))
        #expect(!first)
        #expect(!same)
    }

    /// Les interfaces possibles du chemin passent du Wi-Fi au réseau mobile :
    /// un retour. La règle ne lit pas les interfaces disponibles, où le Wi-Fi
    /// peut rester en tête ; le test construit le changement d'ensemble, pas
    /// une observation du trafic.
    @Test func seesARouteSwitchAsAReturn() {
        var rule = NetworkReturnRule()
        _ = rule.receive(Self.path(.wifi))
        let switched = rule.receive(Self.path(.cellular))
        #expect(switched)
    }

    /// Un réseau qui revient après sa perte est un retour ; un chemin
    /// inutilisable ne l'est jamais.
    @Test func seesAPathBackAfterItsLoss() {
        var rule = NetworkReturnRule()
        _ = rule.receive(Self.path(.wifi))
        let lost = rule.receive(Self.path(usable: false))
        let back = rule.receive(Self.path(.wifi))
        #expect(!lost)
        #expect(back)
    }
}

/// L'attente d'après un échec, tenue par le test : elle finit quand il
/// l'ouvre, ou levée en annulation quand sa tâche l'est, comme `Task.sleep`.
/// Une ouverture ne libère que les attentes déjà là : le test attend
/// `isWaiting` avant d'ouvrir.
@MainActor
private final class PauseGate {

    private var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]

    /// Vrai dès qu'une attente est effectivement retenue.
    var isWaiting: Bool { !waiting.isEmpty }

    func wait() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiting[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        waiting.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    func open() {
        let all = waiting.values
        waiting = [:]
        all.forEach { $0.resume() }
    }
}

private final class FakeNetwork: NetworkReturnWatch {

    private var onReturn: (@MainActor () -> Void)?

    var isWatching: Bool { onReturn != nil }

    func start(_ onReturn: @escaping @MainActor () -> Void) {
        self.onReturn = onReturn
    }

    func stop() {
        onReturn = nil
    }

    func returns() {
        onReturn?()
    }
}
