import Foundation

/// Des chargements partagés par clé : un seul en vol par clé, quel que soit
/// le nombre de ceux qui l'attendent, et abandonné quand plus personne ne
/// l'attend.
///
/// Ce qu'il faut aux pochettes du serveur : un album et ses pistes portent la
/// même empreinte, et une grille en montre plusieurs fois la même — chaque
/// ligne qui la demande attend le même téléchargement au lieu d'en lancer un.
/// Une ligne qui sort de l'écran annule son attente, et seulement la sienne :
/// elle rend la main tout de suite, sans attendre une réponse que les autres
/// attendent encore. Le téléchargement n'est annulé qu'avec la dernière.
///
/// Sur le main actor, comme ses appelants : la table des chargements n'a pas
/// d'autre protection, et n'en a pas besoin.
final class SharedLoads<Key: Hashable & Sendable, Value: Sendable> {

    /// Un chargement en vol et ceux qui l'attendent.
    private final class Load {
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Value?, Never>] = [:]
    }

    private var loads: [Key: Load] = [:]

    /// Combien de chargements sont en vol, pour les tests.
    var inFlight: Int { loads.count }

    /// Appelé à chaque attente inscrite, pour les tests : savoir qu'une
    /// seconde ligne a rejoint le chargement en vol, sans `Task.yield` qui ne
    /// le garantit pas.
    var waiterAdded: (() -> Void)?

    /// Attendu entre le retour d'un chargement et la reprise de ceux qui
    /// l'attendent, pour les tests : ce qui doit se passer *dans* cet
    /// intervalle — une déconnexion, par exemple — s'y place à coup sûr,
    /// sans dépendre de l'ordre de la file du main actor.
    var loadReturned: (() async -> Void)?

    /// La valeur de `key` : celle du chargement en vol s'il y en a un, sinon
    /// celle d'un chargement lancé par `start`.
    ///
    /// Rend `nil` si le chargement rend `nil`, ou si la tâche appelante est
    /// annulée — tout de suite, sans attendre le chargement, qui continue
    /// pour les autres.
    func value(for key: Key, start: @escaping () async -> Value?) async -> Value? {
        guard !Task.isCancelled else { return nil }
        let id = UUID()
        let value = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Synchrone sur le main actor : le chargement lancé ici ne
                // peut pas finir avant que l'attente soit inscrite.
                let load = loads[key] ?? begin(key, start)
                load.waiters[id] = continuation
                waiterAdded?()
            }
        } onCancel: {
            // Le gestionnaire court sur le fil de qui annule : l'attente se
            // retire sur le main actor, après son inscription — une
            // annulation arrivée avant celle-ci a été vue par la garde
            // d'entrée, ou bien son saut vers le main actor passe après le
            // bloc synchrone ci-dessus.
            Task { @MainActor in self.leave(key, id) }
        }
        // Une annulation venue d'un autre fil met son retrait en file sur le
        // main actor : si la fin du chargement y était déjà, elle passe
        // avant, et rend la valeur à une attente annulée. La promesse tient
        // ici, à la sortie, plutôt que sur l'ordre de la file.
        return Task.isCancelled ? nil : value
    }

    private func begin(_ key: Key, _ start: @escaping () async -> Value?) -> Load {
        let load = Load()
        loads[key] = load
        load.task = Task {
            let value = await start()
            await loadReturned?()
            finish(key, load, value)
        }
        return load
    }

    /// Rend la valeur à tous ceux qui l'attendent encore.
    private func finish(_ key: Key, _ load: Load, _ value: Value?) {
        // Un chargement abandonné a déjà quitté la table, et un autre a pu
        // prendre sa place depuis : ce n'est pas à lui de l'en retirer.
        if loads[key] === load { loads[key] = nil }
        let waiters = load.waiters
        load.waiters = [:]
        waiters.values.forEach { $0.resume(returning: value) }
    }

    /// Retire une attente annulée, et abandonne le chargement si c'était la
    /// dernière.
    private func leave(_ key: Key, _ id: UUID) {
        guard let load = loads[key], let waiter = load.waiters.removeValue(forKey: id) else { return }
        waiter.resume(returning: nil)
        if load.waiters.isEmpty {
            loads[key] = nil
            load.task?.cancel()
        }
    }
}
