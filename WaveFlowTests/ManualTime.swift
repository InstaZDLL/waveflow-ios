import Foundation
@testable import WaveFlow

/// Une horloge monotone réglable et des attentes qu'on réveille à la main,
/// pour la minuterie de veille : le temps n'avance que quand le test le dit.
///
/// Partagée par `SleepTimerTests`, qui éprouve l'échéance sans lecteur, et
/// `SleepTimerPlaybackTests`, qui éprouve la pause qu'elle déclenche.
final class ManualTime {

    var now: Duration = .zero
    private(set) var requested: [Duration] = []
    private var sleepers: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    private var nextID = 0
    private var sleepWaiters: [(id: Int, continuation: CheckedContinuation<Void, Never>)] = []

    /// Attend que le test réveille ; lève si la tâche est annulée, comme
    /// `Task.sleep`.
    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        let waiting = sleepWaiters
        sleepWaiters = []
        waiting.forEach { $0.continuation.resume() }
        let id = nextID
        nextID += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { sleepers.append((id, $0)) }
        } onCancel: {
            // Hors du main actor, parfois avant que la continuation soit
            // posée : le saut vers lui passe après elle.
            Task { @MainActor [weak self] in self?.cancel(id) }
        }
    }

    /// Avance l'horloge et réveille toutes les attentes.
    func advance(to instant: Duration) {
        now = instant
        let waking = sleepers
        sleepers = []
        waking.forEach { $0.continuation.resume() }
    }

    /// Les tests en attente d'une demande ([sleepRequested(_:)]).
    var requestWaiters: Int { sleepWaiters.count }

    /// Attend que `count` attentes aient été demandées en tout.
    ///
    /// Lève `CancellationError` si la tâche est annulée, comme
    /// `StubServer.requestReceived` : c'est le `.timeLimit` des suites qui
    /// borne l'attente d'une minuterie qui ne demande jamais la sienne, et il
    /// n'agit qu'en annulant le test — une attente qui ne l'écouterait pas
    /// laisserait l'hôte pendu au lieu d'échouer.
    func sleepRequested(_ count: Int) async throws {
        while requested.count < count {
            try Task.checkCancellation()
            let id = nextID
            nextID += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { sleepWaiters.append((id, $0)) }
            } onCancel: {
                // Comme pour `sleep` : le saut vers le main actor passe après
                // l'inscription de la continuation.
                Task { @MainActor [weak self] in self?.wakeWaiter(id) }
            }
        }
    }

    /// La minuterie de veille réglée sur cette horloge.
    func sleepTimer() -> SleepTimer {
        SleepTimer(now: { [self] in now }, sleep: { [self] in try await sleep($0) })
    }

    private func wakeWaiter(_ id: Int) {
        guard let index = sleepWaiters.firstIndex(where: { $0.id == id }) else { return }
        sleepWaiters.remove(at: index).continuation.resume()
    }

    private func cancel(_ id: Int) {
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return }
        sleepers.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
