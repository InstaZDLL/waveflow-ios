import Foundation
import Testing
@testable import WaveFlow

/// Les fiches des favoris (D27) : une demande par fiche, gardée, jamais deux
/// à la fois, quatre requêtes au plus, et rien d'écrit sous un autre compte.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct FavoriteCardsTests {

    private typealias Fixture = RemoteCatalogFixture

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private let album = Fixture.album("a1", title: "Marée")
    private let artist = Fixture.artist("r1", name: "Zéphyr", albumCount: 2)

    private func source(holder: CatalogAccount? = nil) -> InMemoryCatalogSource {
        InMemoryCatalogSource(
            albums: [Fixture.detail(album, songs: 6)],
            artists: [Fixture.detail(artist)],
            holder: holder ?? first,
        )
    }

    private func cards(_ source: InMemoryCatalogSource, account: CatalogAccount? = nil) -> FavoriteCards {
        let cards = FavoriteCards()
        cards.update(account: account ?? first, source: source)
        return cards
    }

    private func track(_ index: Int) -> ServerEntity { ServerEntity(.track, id: "a1-\(index)") }

    // MARK: - Lecture

    @Test func readsEachKindOnceAndKeepsIt() async {
        let source = source()
        let cards = cards(source)
        let entities = [track(1), ServerEntity(.album, id: "a1"), ServerEntity(.artist, id: "r1")]

        for entity in entities { await cards.load(entity) }
        for entity in entities { await cards.load(entity) }

        #expect(source.calls == entities.map { .card($0) })
        #expect(cards.lookups[track(1)]?.isSettled == true)
        #expect(cards.lookups[entities[1]] == .loaded(.album(album)))
        #expect(cards.lookups[entities[2]] == .loaded(.artist(artist)))
    }

    /// Une fiche qui décrit une autre entité que celle demandée ne va pas sur
    /// sa ligne : comme Android, elle se range sous la sienne, et la ligne
    /// demandée reste à lire, redemandée ensuite. Une autre piste, puis une
    /// autre sorte.
    @Test func cardOfAnotherEntityStaysOffTheRequestedRow() async throws {
        let source = source()
        let cards = cards(source)
        let albumEntity = ServerEntity(.album, id: "a1")
        source.cardSubstitutes = [track(1): track(2), ServerEntity(.artist, id: "r1"): albumEntity]

        await cards.load(track(1))
        await cards.load(ServerEntity(.artist, id: "r1"))

        #expect(cards.lookups[track(1)] == nil)
        #expect(cards.lookups[ServerEntity(.artist, id: "r1")] == nil)
        guard case .loaded(let substitute) = try #require(cards.lookups[track(2)]) else {
            Issue.record("fiche de la piste 2 attendue")
            return
        }
        #expect(substitute.entity == track(2))
        #expect(cards.lookups[albumEntity] == .loaded(.album(album)))

        source.cardSubstitutes = [:]
        await cards.load(track(1))
        guard case .loaded(let own) = try #require(cards.lookups[track(1)]) else {
            Issue.record("fiche de la piste 1 attendue")
            return
        }
        #expect(own.entity == track(1))
    }

    /// Un 404 ne s'affiche pas, et ne se redemande pas.
    @Test func absentCardIsNotAskedAgain() async {
        let source = source()
        let cards = cards(source)
        let gone = ServerEntity(.track, id: "disparue")

        await cards.load(gone)
        await cards.load(gone)

        #expect(cards.lookups[gone] == .absent)
        #expect(source.calls == [.card(gone)])
    }

    /// Une autre erreur dit « Fiche indisponible » ; la demande suivante —
    /// la ligne qui reparaît, ou qu'on touche — redemande, et la ligne
    /// repasse à « Chargement… » le temps de la réponse.
    @Test func failedCardIsAskedAgainAndLoadsMeanwhile() async {
        let source = source()
        let cards = cards(source)
        source.failure = URLError(.notConnectedToInternet)

        await cards.load(track(1))
        #expect(cards.lookups[track(1)] == .failed)

        source.failure = nil
        source.hold()
        let retry = Task { await cards.load(track(1)) }
        await source.callsReceived(2)
        #expect(cards.lookups[track(1)] == nil)

        source.releaseHeld()
        await retry.value
        #expect(cards.lookups[track(1)]?.isSettled == true)
    }

    @Test func asksNothingWithoutAccount() async {
        let source = source()
        let cards = FavoriteCards()

        await cards.load(track(1))

        #expect(source.calls.isEmpty)
        #expect(cards.lookups.isEmpty)
    }

    /// Ce que le catalogue vient de rendre ne se redemande pas.
    @Test func rememberedCardsAreNotAsked() async {
        let source = source()
        let cards = cards(source)

        cards.remember([.album(album)])
        await cards.load(ServerEntity(.album, id: "a1"))

        #expect(source.calls.isEmpty)
        #expect(cards.lookups[ServerEntity(.album, id: "a1")] == .loaded(.album(album)))
    }

    /// Le détail d'un album, ouvert pendant que sa ligne attend sa fiche, la
    /// rend : l'échec qui arrive ensuite ne la remplace pas.
    @Test func cardRememberedDuringItsLoadOutlivesALateFailure() async {
        let source = source()
        let cards = cards(source)
        let entity = ServerEntity(.album, id: "a1")
        source.hold()

        let load = Task { await cards.load(entity) }
        await source.callsReceived(1)
        cards.remember([.album(album)])
        source.failure = URLError(.notConnectedToInternet)
        source.releaseHeld()
        await load.value

        #expect(cards.lookups[entity] == .loaded(.album(album)))
    }

    // MARK: - Pas de rafale

    /// Deux lignes de la même fiche n'en font qu'une requête.
    @Test func sameCardIsNeverAskedTwiceAtOnce() async {
        let source = source()
        let cards = cards(source)
        let arrivals = Arrivals(cards)
        source.hold()

        let one = Task { await cards.load(track(1)) }
        await source.callsReceived(1)
        let other = Task { await cards.load(track(1)) }
        await arrivals.reached(2)
        source.releaseHeld()
        await one.value
        await other.value

        #expect(source.calls == [.card(track(1))])
    }

    /// D27 : quatre requêtes au plus en même temps ; les suivantes attendent
    /// leur tour, et partent quand une place se libère.
    @Test func atMostFourRequestsRunTogether() async {
        let source = source()
        let cards = cards(source)
        let queue = QueueWatch(cards.gate)
        source.hold()

        let loads = (1...6).map { index in Task { await cards.load(track(index)) } }
        await source.callsReceived(4)
        await queue.reached(2)

        #expect(source.calls.count == 4)
        #expect(cards.gate.running == 4)

        source.releaseHeld()
        for load in loads { await load.value }
        #expect(source.calls.count == 6)
        #expect((1...6).allSatisfy { cards.lookups[track($0)]?.isSettled == true })
        #expect(cards.gate.running == 0)
    }

    /// Une ligne qui sort de l'écran pendant qu'elle attend son tour quitte
    /// la file sans prendre de place.
    @Test func cancelledWaitLeavesTheQueue() async {
        let source = source()
        let cards = cards(source)
        let queue = QueueWatch(cards.gate)
        source.hold()

        let running = (1...4).map { index in Task { await cards.load(track(index)) } }
        await source.callsReceived(4)
        let waiting = Task { await cards.load(track(5)) }
        await queue.reached(1)

        waiting.cancel()
        await waiting.value
        await queue.reached(0)

        source.releaseHeld()
        for load in running { await load.value }
        #expect(!source.calls.contains(.card(track(5))))
        #expect(cards.lookups[track(5)] == nil)
        #expect(cards.gate.running == 0)
    }

    /// Une attente annulée à qui le guichet donne la place dans le même
    /// passage — avant que son retrait de la file ne passe — n'entre pas :
    /// elle rend la place au lieu de lancer sa requête.
    @Test func cancelledWaiterHandedThePlaceGivesItBack() async throws {
        let gate = RequestGate(limit: 1)
        let queue = QueueWatch(gate)
        try await gate.enter()
        let waiting = Task {
            do {
                try await gate.enter()
                return true
            } catch {
                return false
            }
        }
        await queue.reached(1)

        // Sans suspension entre les deux : le retrait que l'annulation
        // programme sur le main actor passe après `leave()`.
        waiting.cancel()
        gate.leave()

        #expect(await waiting.value == false)
        #expect(gate.running == 0)
        #expect(gate.queued == 0)
    }

    // MARK: - Compte

    /// Une fiche ne vaut que pour le compte qui l'a lue : un autre compte
    /// oublie tout, et la réponse d'une requête partie sous l'ancien est
    /// jetée.
    @Test func anotherAccountDropsCardsAndInFlightAnswers() async {
        let source = source()
        let cards = cards(source)
        await cards.load(track(1))
        source.hold()
        let late = Task { await cards.load(track(2)) }
        await source.callsReceived(2)

        cards.update(account: second, source: self.source(holder: second))
        source.releaseHeld()
        await late.value

        #expect(cards.lookups.isEmpty)
    }

    /// Même si le compte revient pendant la requête : elle est partie sous
    /// une session qui n'est plus.
    @Test func answerFromBeforeTheAccountCameBackIsDropped() async {
        let source = source()
        let cards = cards(source)
        source.hold()
        let late = Task { await cards.load(track(1)) }
        await source.callsReceived(1)

        cards.update(account: nil, source: nil)
        cards.update(account: first, source: source)
        source.releaseHeld()
        await late.value

        #expect(cards.lookups.isEmpty)
    }
}

/// Les lignes inscrites sur une demande de fiche, signalées par elle-même.
@MainActor
private final class Arrivals {

    private var count = 0
    private let rendezvous = Rendezvous()

    init(_ cards: FavoriteCards) {
        cards.loadWaiterAdded = { [unowned self] in
            count += 1
            rendezvous.signal()
        }
    }

    func reached(_ expected: Int) async {
        await rendezvous.until { self.count >= expected }
    }
}

/// La file du guichet, signalée par lui-même.
@MainActor
private final class QueueWatch {

    private let gate: RequestGate
    private let rendezvous = Rendezvous()

    init(_ gate: RequestGate) {
        self.gate = gate
        gate.queueChanged = { [unowned self] in rendezvous.signal() }
    }

    func reached(_ expected: Int) async {
        await rendezvous.until { [gate] in gate.queued == expected }
    }
}

/// Attend qu'une condition devienne vraie, réveillé à chaque signal ; relâché
/// aussi par l'annulation — celle de la limite de temps.
@MainActor
private final class Rendezvous {

    private final class Waiter {
        let condition: () -> Bool
        var continuation: CheckedContinuation<Void, Never>?
        init(_ condition: @escaping () -> Bool) { self.condition = condition }

        func resume() {
            continuation?.resume()
            continuation = nil
        }
    }

    private var waiters: [Waiter] = []

    func signal() {
        let ready = waiters.filter { $0.condition() }
        waiters.removeAll { $0.condition() }
        ready.forEach { $0.resume() }
    }

    func until(_ condition: @escaping () -> Bool) async {
        guard !condition() else { return }
        let waiter = Waiter(condition)
        waiters.append(waiter)
        await withTaskCancellationHandler {
            await withCheckedContinuation { waiter.continuation = $0 }
        } onCancel: {
            Task { @MainActor in waiter.resume() }
        }
    }
}
