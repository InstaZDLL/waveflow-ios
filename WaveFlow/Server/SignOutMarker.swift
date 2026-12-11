import Foundation

/// La marque d'une déconnexion que le stockage de la session n'a pas encore
/// effacée.
///
/// Un trousseau qui refuse d'effacer garde des jetons que l'utilisateur a
/// demandé d'oublier, et `ServerConnection.restore()` les relirait — dans le
/// même lancement comme au suivant (pas après une réinstallation : voir
/// `ServerConnection.forgetStoredConnection()`). La marque vit donc **hors** du trousseau :
/// rangée à côté de lui, elle tomberait dans la même panne. Elle ne contient
/// aucun jeton, seulement le fait qu'une déconnexion reste due.
///
/// `nonisolated` : `ServerConnection` en construit une par défaut, dans un
/// argument que Swift évalue hors du main actor. Elle n'est lue et écrite que
/// par `ServerConnection`, donc sur le main actor.
nonisolated protocol SignOutMarker {
    var isSet: Bool { get }
    func set(_ pending: Bool)
}

/// La marque dans `UserDefaults`, dont l'écriture ne signale aucun échec : pas
/// de seconde panne à rattraper.
nonisolated struct UserDefaultsSignOutMarker: SignOutMarker {

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "server.signOutPending") {
        self.defaults = defaults
        self.key = key
    }

    var isSet: Bool { defaults.bool(forKey: key) }

    func set(_ pending: Bool) {
        // Effacée plutôt qu'écrite à `false` : rien ne reste des préférences
        // d'un appareil dont toutes les déconnexions ont abouti.
        if pending {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// La marque des tests, neuve à chaque instance.
nonisolated final class InMemorySignOutMarker: SignOutMarker {

    private var pending: Bool

    init(_ pending: Bool = false) { self.pending = pending }

    var isSet: Bool { pending }

    func set(_ pending: Bool) { self.pending = pending }
}
