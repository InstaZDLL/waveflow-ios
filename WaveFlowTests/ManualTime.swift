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
    private var sleepWaiters: [CheckedContinuation<Void, Never>] = []

    /// Attend que le test réveille ; lève si la tâche est annulée, comme
    /// `Task.sleep`.
    func sleep(_ duration: Duration) async throws {
        requested.append(duration)
        let waiting = sleepWaiters
        sleepWaiters = []
        waiting.forEach { $0.resume() }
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

    /// Attend que `count` attentes aient été demandées en tout.
    func sleepRequested(_ count: Int) async {
        while requested.count < count {
            await withCheckedContinuation { sleepWaiters.append($0) }
        }
    }

    /// La minuterie de veille réglée sur cette horloge.
    func sleepTimer() -> SleepTimer {
        SleepTimer(now: { [self] in now }, sleep: { [self] in try await sleep($0) })
    }

    private func cancel(_ id: Int) {
        guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return }
        sleepers.remove(at: index).continuation.resume(throwing: CancellationError())
    }
}
