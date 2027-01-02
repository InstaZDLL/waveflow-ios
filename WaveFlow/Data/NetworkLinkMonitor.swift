import Foundation
import Network

/// Le réseau du moment, par `NWPathMonitor` : ce qui décide si un relevé
/// complet du catalogue peut partir (U14).
///
/// Ne fait que lire le chemin ; ce qu'il veut dire est dans [NetworkLinkRule],
/// éprouvée dans le harnais. Hors de lui, `Network` n'existant pas sous Linux.
final class NetworkLinkMonitor: NetworkLinkWatch {

    private var monitor: NWPathMonitor?
    private var onChange: (@MainActor (NetworkLinkState) -> Void)?
    private var rule = NetworkLinkRule()

    /// Avance à chaque suivi ouvert : un chemin livré par un suivi fermé
    /// depuis ne compte pas.
    private var generation = 0

    func start(_ onChange: @escaping @MainActor (NetworkLinkState) -> Void) {
        stop()
        generation += 1
        let current = generation
        self.onChange = onChange
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            // Lu sur la file du suivi — le main actor —, puis passé tel quel.
            let seen = NetworkPathState(path)
            let isMetered = path.isExpensive || path.isConstrained
            MainActor.assumeIsolated { self?.received(seen, isMetered: isMetered, from: current) }
        }
        self.monitor = monitor
        monitor.start(queue: .main)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        onChange = nil
    }

    private func received(_ path: NetworkPathState, isMetered: Bool, from generation: Int) {
        guard generation == self.generation, monitor != nil else { return }
        onChange?(rule.receive(path, isMetered: isMetered))
    }
}
