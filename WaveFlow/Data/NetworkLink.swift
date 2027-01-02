import Foundation

/// Ce que coûte le réseau du moment (U14).
nonisolated enum NetworkLink: Equatable, Sendable {

    /// Aucun réseau que l'application puisse utiliser, ou rien de su encore.
    case absent

    /// Un réseau facturé au volume, ou que l'utilisateur veut ménager : ce
    /// qu'iOS dit « cher » (données mobiles, partage de connexion) ou en « mode
    /// données réduites ».
    case metered

    case free
}

/// Le réseau du moment. [network] le désigne : d'un Wi-Fi à un autre, [link]
/// est le même mais pas le réseau, et une panne s'y retente (C7). iOS ne
/// nomme pas les réseaux à l'application sans une permission de localisation :
/// c'est un numéro, qui avance quand il en revient un.
nonisolated struct NetworkLinkState: Equatable, Sendable {
    var link = NetworkLink.absent
    var network = 0
}

/// Lit [NetworkLinkState] dans la suite des chemins livrés par le système.
nonisolated struct NetworkLinkRule: Sendable {

    private var returns = NetworkReturnRule()
    private(set) var state = NetworkLinkState()

    init() {}

    mutating func receive(_ path: NetworkPathState, isMetered: Bool) -> NetworkLinkState {
        // Le même « retour du réseau » que pour les écoutes (N12).
        if returns.receive(path) { state.network += 1 }
        state.link = !path.usable ? .absent : isMetered ? .metered : .free
        return state
    }
}

/// Le suivi du réseau : le réseau du moment d'abord, puis chacun de ses
/// changements.
@MainActor
protocol NetworkLinkWatch: AnyObject {
    func start(_ onChange: @escaping @MainActor (NetworkLinkState) -> Void)
    func stop()
}
