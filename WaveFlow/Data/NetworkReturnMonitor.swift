import Foundation
import Network

/// Le retour du réseau, par `NWPathMonitor` : ce qui écourte l'attente de
/// l'envoi des écoutes après un échec (N12).
///
/// Un retour, c'est un chemin utilisable (`.satisfied`) après un chemin qui
/// ne l'était pas, ou par une autre interface que celle du moment — le Wi-Fi
/// qui prend la main sur le réseau mobile, ou l'inverse. Le premier chemin
/// livré, celui du départ, n'en est pas un. Un réseau que le système interdit
/// à l'application (données mobiles coupées pour elle) n'est pas
/// `.satisfied` : il ne relance rien tant qu'il le reste.
///
/// Un réveil seulement : le chemin dit qu'une interface existe, pas que le
/// serveur répond. Hors du harnais Linux, où `Network` n'existe pas.
final class NetworkReturnMonitor: NetworkReturnWatch {

    /// Ce qu'on retient d'un chemin pour reconnaître un retour.
    private nonisolated struct Path: Equatable, Sendable {
        let usable: Bool
        let interface: String?
    }

    private var monitor: NWPathMonitor?
    private var onReturn: (@MainActor () -> Void)?
    private var last: Path?

    /// Avance à chaque suivi ouvert : un chemin livré par un suivi fermé
    /// depuis ne compte pas.
    private var generation = 0

    func start(_ onReturn: @escaping @MainActor () -> Void) {
        stop()
        generation += 1
        let current = generation
        self.onReturn = onReturn
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            // Lu sur la file du suivi — le main actor —, puis passé tel quel.
            let seen = Path(usable: path.status == .satisfied, interface: path.availableInterfaces.first?.name)
            MainActor.assumeIsolated { self?.received(seen, from: current) }
        }
        self.monitor = monitor
        monitor.start(queue: .main)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        onReturn = nil
        last = nil
    }

    private func received(_ path: Path, from generation: Int) {
        guard generation == self.generation, monitor != nil else { return }
        let returned = isReturn(path)
        last = path
        if returned { onReturn?() }
    }

    private func isReturn(_ path: Path) -> Bool {
        guard let last, path.usable else { return false }
        return !last.usable || last.interface != path.interface
    }
}
