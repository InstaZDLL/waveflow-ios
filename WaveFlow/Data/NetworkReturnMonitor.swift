import Foundation
import Network

/// Le retour du réseau, par `NWPathMonitor` : ce qui écourte l'attente de
/// l'envoi des écoutes après un échec (N12).
///
/// Un retour, c'est un chemin utilisable (`.satisfied`) après un chemin qui
/// ne l'était pas, ou dont les interfaces possibles ont changé
/// ([NetworkReturnRule], éprouvée dans le harnais) : celles que ses
/// connexions peuvent emprunter (`usesInterfaceType`), pas la première
/// disponible, qui peut rester le Wi-Fi pendant que le chemin passe au réseau
/// mobile. Une bascule qui laisse le même ensemble ne se voit pas. Un réseau que le système interdit
/// à l'application (données mobiles coupées pour elle) n'est pas
/// `.satisfied` : il ne relance rien tant qu'il le reste.
///
/// Un réveil seulement : le chemin dit qu'une interface existe, pas que le
/// serveur répond. Hors du harnais Linux, où `Network` n'existe pas.
final class NetworkReturnMonitor: NetworkReturnWatch {

    private var monitor: NWPathMonitor?
    private var onReturn: (@MainActor () -> Void)?
    private var rule = NetworkReturnRule()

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
            let seen = NetworkPathState(path)
            MainActor.assumeIsolated { self?.received(seen, from: current) }
        }
        self.monitor = monitor
        monitor.start(queue: .main)
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
        onReturn = nil
        rule = NetworkReturnRule()
    }

    private func received(_ path: NetworkPathState, from generation: Int) {
        guard generation == self.generation, monitor != nil else { return }
        if rule.receive(path) { onReturn?() }
    }
}

nonisolated extension NetworkPathState {

    init(_ path: NWPath) {
        self.init(usable: path.status == .satisfied) { path.usesInterfaceType($0.type) }
    }
}

private nonisolated extension NetworkPathState.Interface {

    var type: NWInterface.InterfaceType {
        switch self {
        case .wifi: .wifi
        case .cellular: .cellular
        case .wiredEthernet: .wiredEthernet
        case .loopback: .loopback
        case .other: .other
        }
    }
}
