import Foundation
import Testing
@testable import WaveFlow

/// Les chargements partagés : un seul en vol par clé, chacun libre de
/// partir, et abandonné avec le dernier qui l'attendait.
///
/// Les chargements sont retenus par le test (`HeldLoad`), pas par une
/// horloge : rien ne finit tant qu'il ne l'a pas dit. La limite de temps fait
/// d'un rendez-vous qui ne vient pas un échec nommé au lieu d'un test pendu.
@Suite(.timeLimit(.minutes(1)))
struct SharedLoadsTests {

    /// Deux lignes de la même empreinte : un seul téléchargement, et la même
    /// réponse pour les deux.
    @Test func startsOneLoadForTwoWaitersOfTheSameKey() async {
        let loads = SharedLoads<String, Int>()
        let held = HeldLoad()
        let arrivals = Arrivals(loads)

        let first = Task { await loads.value(for: "a") { await held.load() } }
        await arrivals.reached(1)
        let second = Task { await loads.value(for: "a") { await held.load() } }
        await arrivals.reached(2)
        await held.started(1)
        held.finish(with: 7)

        #expect(await outcome(first) == 7)
        #expect(await outcome(second) == 7)
        #expect(held.starts == 1)
        #expect(loads.inFlight == 0)
    }

    /// Deux clés, deux chargements.
    @Test func startsOneLoadPerKey() async {
        let loads = SharedLoads<String, Int>()
        let held = HeldLoad()

        let first = Task { await loads.value(for: "a") { await held.load() } }
        let second = Task { await loads.value(for: "b") { await held.load() } }
        await held.started(2)
        held.finish(with: 1)
        held.finish(with: 2)

        #expect(Set([await outcome(first), await outcome(second)]) == [1, 2])
        #expect(held.starts == 2)
    }

    /// Une ligne qui sort de l'écran rend la main tout de suite, sans attendre
    /// la réponse — qui va quand même à celle qui reste.
    @Test func letsOneWaiterLeaveWithoutTheOthers() async {
        let loads = SharedLoads<String, Int>()
        let held = HeldLoad()
        let arrivals = Arrivals(loads)

        let left = Returns()
        let stayed = Returns()

        let leaving = Task { left.record(await loads.value(for: "a") { await held.load() }) }
        await arrivals.reached(1)
        Task { stayed.record(await loads.value(for: "a") { await held.load() }) }
        await arrivals.reached(2)
        await held.started(1)

        leaving.cancel()
        // Le chargement est toujours retenu : ce retour ne peut venir que du
        // départ de l'attente elle-même. Les retours s'attendent par
        // rendez-vous et non par `value` : une attente jamais reprise ferait
        // pendre le test, là où le rendez-vous cède à la limite de temps.
        await left.arrived()
        #expect(left.value == .some(nil))
        #expect(held.cancellations == 0)

        held.finish(with: 7)
        await stayed.arrived()
        #expect(stayed.value == .some(7))
    }

    /// Plus personne n'attend : le chargement est annulé, et une demande
    /// suivante en relance un.
    @Test func cancelsTheLoadWhenTheLastWaiterLeaves() async {
        let loads = SharedLoads<String, Int>()
        let held = HeldLoad()

        let leaving = Task { await loads.value(for: "a") { await held.load() } }
        await held.started(1)
        leaving.cancel()

        #expect(await outcome(leaving) == .some(nil))
        #expect(loads.inFlight == 0)
        await held.cancelled(1)

        let again = Task { await loads.value(for: "a") { await held.load() } }
        await held.started(2)
        held.finish(with: 3)
        #expect(await outcome(again) == 3)
    }

    /// Une attente annulée alors que la fin du chargement passe avant le
    /// retrait que l'annulation met en file sur le main actor : c'est la
    /// sortie qui tient la promesse — `nil`, pas la valeur.
    ///
    /// Le chargement annule lui-même l'attente puis rend sa valeur dans la
    /// même tranche du main actor : le retrait, mis en file, ne peut passer
    /// qu'après la fin. L'ordre ne dépend d'aucune file d'exécution.
    @Test func returnsNothingToAWaiterCancelledAsTheLoadFinishes() async {
        let loads = SharedLoads<String, Int>()
        let returned = Returns()
        let waiter = TaskBox()

        waiter.task = Task {
            returned.record(await loads.value(for: "a") {
                waiter.task?.cancel()
                return 7
            })
        }

        await returned.arrived()
        #expect(returned.value == .some(nil))
    }

    /// Une tâche déjà annulée ne lance rien.
    @Test func startsNothingForACancelledTask() async {
        let loads = SharedLoads<String, Int>()
        let held = HeldLoad()

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await loads.value(for: "a") { await held.load() }
        }

        #expect(await outcome(cancelled) == .some(nil))
        #expect(held.starts == 0)
        #expect(loads.inFlight == 0)
    }

    /// Une réponse donnée ne se garde pas : la demande suivante recharge —
    /// c'est le cache disque, pas cette table, qui retient les pochettes.
    @Test func forgetsAFinishedLoad() async {
        let loads = SharedLoads<String, Int>()
        let held = HeldLoad()

        let first = Task { await loads.value(for: "a") { await held.load() } }
        await held.started(1)
        held.finish(with: 1)
        #expect(await outcome(first) == 1)

        let second = Task { await loads.value(for: "a") { await held.load() } }
        await held.started(2)
        held.finish(with: 2)
        #expect(await outcome(second) == 2)
    }
}

/// Un chargement que le test termine quand il le décide, et qui compte ses
/// départs et ses annulations, avec un rendez-vous sur chacun.
private final class HeldLoad {

    private var pending: [CheckedContinuation<Int?, Never>] = []
    private let rendezvous = Rendezvous()

    private(set) var starts = 0
    private(set) var cancellations = 0

    func load() async -> Int? {
        starts += 1
        rendezvous.signal()
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending.append(continuation)
                ids.append(id)
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    private var ids: [UUID] = []

    /// Termine le plus ancien chargement retenu.
    func finish(with value: Int) {
        guard !pending.isEmpty else { return }
        ids.removeFirst()
        pending.removeFirst().resume(returning: value)
    }

    private func cancel(_ id: UUID) {
        cancellations += 1
        rendezvous.signal()
        guard let index = ids.firstIndex(of: id) else { return }
        ids.remove(at: index)
        pending.remove(at: index).resume(returning: nil)
    }

    func started(_ count: Int) async {
        await rendezvous.until { self.starts >= count }
    }

    func cancelled(_ count: Int) async {
        await rendezvous.until { self.cancellations >= count }
    }
}

/// Une tâche que son propre chargement peut annuler.
private final class TaskBox {
    var task: Task<Void, Never>?
}

/// Ce qu'une tâche a rendu, avec un rendez-vous sur son retour.
private final class Returns {

    private(set) var value: Int??
    private let rendezvous = Rendezvous()

    func record(_ value: Int?) {
        self.value = .some(value)
        rendezvous.signal()
    }

    func arrived() async {
        await rendezvous.until { self.value != nil }
    }
}

/// Les attentes inscrites dans une table, signalées par elle-même.
private final class Arrivals {

    private var count = 0
    private let rendezvous = Rendezvous()

    init(_ loads: SharedLoads<String, Int>) {
        loads.waiterAdded = { [unowned self] in
            count += 1
            rendezvous.signal()
        }
    }

    func reached(_ expected: Int) async {
        await rendezvous.until { self.count >= expected }
    }
}

/// Attend qu'une condition devienne vraie, réveillé à chaque signal ; relâché
/// aussi par l'annulation — celle de la limite de temps, qui ne reprend pas
/// une continuation d'elle-même.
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
