import Foundation
import Observation

/// Les fiches des favoris du compte ouvert — titre, artiste, pochette —, que
/// la pastille Favoris pose sur ses lignes (D27).
///
/// Le journal des données personnelles ne donne que des identifiants : chaque
/// ligne demande sa fiche quand elle paraît ([load(_:)], depuis la tâche de
/// la ligne), et seulement alors, comme la pagination du catalogue. Pas de
/// rafale à l'ouverture :
///
/// - une ligne qui sort de l'écran avant la réponse annule sa demande — et
///   la requête, si personne d'autre ne l'attend (`SharedLoads`) ;
/// - une même fiche n'est jamais demandée deux fois à la fois, et
///   [maxConcurrentRequests] requêtes au plus courent ensemble ([RequestGate]) ;
/// - une fiche lue, ou que le serveur ne connaît pas (404), ne se redemande
///   pas ; celles que le catalogue vient de rendre non plus ([remember(_:)]) :
///   les albums et les artistes de ses listes, ce qu'ouvre un détail, et les
///   albums et les titres d'une recherche.
///   Une fiche en échec se redemande à la prochaine apparition de sa ligne,
///   ou quand on la touche.
///
/// Tenu par `CatalogStore`, dont il suit le compte : un autre compte oublie
/// tout, et la réponse d'une requête partie sous l'ancien est jetée. Les
/// fiches ne sont gardées qu'en mémoire, le temps de la session ; Android les
/// range sur disque, par compte — un écart que dit
/// `docs/design/sonic-editorial-ios.md`.
///
/// Sans SwiftUI : il s'éprouve dans le harnais Linux, sur
/// `InMemoryCatalogSource`.
@Observable
@MainActor
final class FavoriteCards {

    /// Ce qu'on sait des fiches du compte courant ; une entité absente de la
    /// table n'est pas encore lue.
    private(set) var lookups: [ServerEntity: CardLookup] = [:]

    @ObservationIgnored private(set) var account: CatalogAccount?
    @ObservationIgnored private var source: (any CatalogSource)?

    /// Avance à chaque changement de compte : une réponse demandée avant ne
    /// s'écrit pas, même si le même compte est revenu entre-temps.
    @ObservationIgnored private var generation = 0

    @ObservationIgnored private let loads = SharedLoads<LoadKey, CardLookup>()

    /// Le guichet des requêtes, lu par les tests.
    @ObservationIgnored let gate: RequestGate

    /// D27 : quatre requêtes de fiche au plus en même temps, pour toute
    /// l'application.
    nonisolated static let maxConcurrentRequests = 4

    init(maxConcurrentRequests: Int = FavoriteCards.maxConcurrentRequests) {
        gate = RequestGate(limit: maxConcurrentRequests)
    }

    /// Appelé à chaque ligne qui attend une fiche, pour les tests
    /// (`SharedLoads.waiterAdded`) : savoir qu'une seconde ligne a rejoint
    /// la demande en vol.
    var loadWaiterAdded: (() -> Void)? {
        get { loads.waiterAdded }
        set { loads.waiterAdded = newValue }
    }

    /// Le compte de la session et sa source : un autre compte oublie toutes
    /// les fiches, et ce qui est en vol n'écrira rien.
    func update(account next: CatalogAccount?, source: (any CatalogSource)?) {
        guard next != account else { return }
        account = next
        self.source = source
        generation += 1
        lookups = [:]
    }

    /// Range les fiches que le catalogue vient de rendre sous le compte
    /// courant : la pastille ne les redemandera pas. Une fiche lue remplace
    /// celle qui était là.
    func remember(_ cards: [RemoteCard]) {
        guard account != nil else { return }
        for card in cards {
            lookups[card.entity] = .loaded(card)
        }
    }

    /// Demande la fiche de `entity`, sauf si elle est déjà lue ou absente.
    ///
    /// À appeler depuis la tâche de la ligne qui la montre : annulée quand la
    /// ligne sort de l'écran, elle rend la main tout de suite, sans rien
    /// écrire. Une fiche en échec repasse à « en chargement » le temps de sa
    /// nouvelle demande.
    func load(_ entity: ServerEntity) async {
        guard let account, let source, lookups[entity]?.isSettled != true else { return }
        if lookups[entity] == .failed { lookups[entity] = nil }
        let generation = self.generation
        let gate = self.gate
        let lookup = await loads.value(for: LoadKey(generation: generation, entity: entity)) {
            do {
                try await gate.enter()
            } catch {
                return nil
            }
            defer { gate.leave() }
            do {
                return .loaded(try await source.card(of: entity, for: account))
            } catch ServerError.notFound {
                return .absent
            } catch {
                // Abandonnée par toutes ses lignes : rien à dire. Une
                // annulation venue de la source seule — la connexion qui
                // change pendant la requête — est un échec, que le changement
                // de compte efface aussitôt.
                return Task.isCancelled ? nil : .failed
            }
        }
        // Une fiche rendue entre-temps par un détail ou une recherche
        // ([remember(_:)]) est plus sûre qu'un échec ou un 404 tardifs : elle
        // reste.
        guard let lookup, generation == self.generation else { return }
        // Une réponse qui décrit une autre entité — même sorte et autre
        // identifiant, ou autre sorte — ne va pas sur la ligne demandée : elle
        // y afficherait B quand la ligne ouvre A, ou lance B pour une piste.
        // Comme Android, qui range une fiche sous son propre identifiant :
        // elle va à son entité, comme celles que le catalogue rend
        // ([remember(_:)]), et la ligne demandée reste à lire, redemandée à
        // sa prochaine apparition.
        if case .loaded(let card) = lookup, card.entity != entity {
            lookups[card.entity] = lookup
            return
        }
        guard lookups[entity] == nil else { return }
        lookups[entity] = lookup
    }

    /// Un chargement en vol : une entité, sous un compte. La génération en
    /// fait partie pour qu'une demande du nouveau compte ne rejoigne pas une
    /// requête partie sous l'ancien.
    nonisolated private struct LoadKey: Hashable, Sendable {
        let generation: Int
        let entity: ServerEntity
    }
}

/// Un guichet qui laisse passer [limit] tâches à la fois : les suivantes
/// attendent leur tour, dans l'ordre d'arrivée.
///
/// Une attente annulée quitte la file sans prendre de place. Une place qui se
/// libère passe directement à la première en file, sans repasser par le
/// compteur : une tâche qui arriverait entre les deux ne la lui volerait pas.
///
/// Sur le main actor, comme ses appelants : la file n'a pas d'autre
/// protection, et n'en a pas besoin.
@MainActor
final class RequestGate {

    let limit: Int

    /// Les tâches passées et pas encore sorties.
    private(set) var running = 0

    private var queue: [(id: Int, continuation: CheckedContinuation<Bool, Never>)] = []
    private var nextID = 0

    /// Les tâches qui attendent leur tour.
    var queued: Int { queue.count }

    /// Appelé à chaque tâche mise en file, pour les tests : savoir qu'une
    /// demande attend, sans `Task.yield` qui ne le garantit pas.
    var queueChanged: (() -> Void)?

    init(limit: Int) {
        precondition(limit > 0, "Un guichet laisse passer au moins une tâche")
        self.limit = limit
    }

    /// Attend une place. Lève `CancellationError` si la tâche est annulée
    /// avant de l'avoir eue ; sinon, [leave()] doit suivre.
    func enter() async throws {
        try Task.checkCancellation()
        guard running >= limit else {
            running += 1
            return
        }
        let id = nextID
        nextID += 1
        let admitted = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                queue.append((id, continuation))
                queueChanged?()
            }
        } onCancel: {
            // Le gestionnaire court sur le fil de qui annule, parfois avant
            // que l'attente soit inscrite : le saut vers le main actor passe
            // après elle, et retirer par identifiant ne reprend qu'une fois —
            // `leave()` a pu lui donner la place entre-temps.
            Task { @MainActor [weak self] in self?.abandon(id) }
        }
        guard admitted else { throw CancellationError() }
        // Annulée, mais `leave()` lui a donné la place avant que `abandon`
        // passe : elle la rend aussitôt, au suivant, plutôt que de lancer une
        // requête que plus personne n'attend.
        if Task.isCancelled {
            leave()
            throw CancellationError()
        }
    }

    /// Rend sa place, à la première tâche en file s'il y en a une.
    func leave() {
        if queue.isEmpty {
            running -= 1
        } else {
            queue.removeFirst().continuation.resume(returning: true)
        }
    }

    private func abandon(_ id: Int) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue.remove(at: index).continuation.resume(returning: false)
        queueChanged?()
    }
}
