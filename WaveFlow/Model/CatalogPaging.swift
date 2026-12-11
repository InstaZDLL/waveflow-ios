import Foundation

/// Une liste du catalogue distant, chargée page par page.
///
/// La règle seule, sans réseau ni écran : celui qui la tient (le store de
/// l'écran serveur) demande une page par [nextPage], la lance où il veut, et
/// rapporte ce qui en revient par [receive] ou [fail]. Le portage de
/// `loadNextPage` de `CatalogViewModel` d'Android, sorti d'un view-model pour
/// être vérifiable sans simulateur.
///
/// Ce qu'elle garantit :
///
/// - **une page en vol à la fois** : le défilement redemande sans attendre, et
///   deux requêtes au même offset afficheraient la même page deux fois ;
/// - **la fin est une page courte** : le serveur ne dit pas combien il en
///   reste, une page de moins de `limit` éléments est le seul signal ;
/// - **une page pour un ancien état est ignorée** : après [reset] (un
///   rechargement, un autre compte), la réponse à une demande d'avant
///   n'appartient plus à cette liste — elle pourrait être celle d'un autre
///   compte ;
/// - **un échec ne perd rien** : les pages déjà lues restent, et la page
///   suivante se redemande au même offset ;
/// - **un élément n'apparaît qu'une fois** : la pagination par offset décale
///   tout quand le serveur ajoute un album pendant le défilement, et la page
///   suivante rend alors un élément déjà reçu. Une liste SwiftUI ne supporte
///   pas deux fois le même identifiant ; le doublon est donc écarté, mais
///   compté dans l'offset, qui suit le serveur et non ce qui est affiché.
nonisolated struct CatalogPaging<Item: Identifiable> {

    /// Taille demandée à chaque page.
    let pageSize: Int

    /// Les éléments reçus, dans l'ordre du serveur, sans doublon.
    private(set) var items: [Item] = []

    /// Où reprendre côté serveur : la somme des pages reçues, doublons
    /// compris.
    private(set) var nextOffset = 0

    /// Vrai quand une page a rendu moins que demandé : il n'y a plus rien.
    private(set) var endReached = false

    /// Le dernier échec, effacé par la demande suivante.
    private(set) var failure: (any Error)?

    /// La demande en vol, la seule dont la réponse sera acceptée.
    private var pending: CatalogPageRequest?

    /// Change à chaque [reset] : une demande d'avant ne correspond plus.
    private var generation = 0

    private var knownIDs: Set<Item.ID> = []

    init(pageSize: Int = CatalogPage.size) {
        precondition(pageSize > 0, "Une page vide ne finirait jamais la liste.")
        self.pageSize = pageSize
    }

    /// Vrai pendant qu'une page est en vol.
    var isLoading: Bool { pending != nil }

    /// Vrai quand la liste est lue en entier et ne contient rien.
    var isEmptyCatalog: Bool { endReached && items.isEmpty }

    /// La page à demander, ou `nil` s'il n'y a pas lieu : une page est déjà en
    /// vol, ou la fin est atteinte.
    ///
    /// Après un échec, elle redemande la même page : rien de ce qui est lu
    /// n'est perdu, et l'offset n'a pas bougé.
    mutating func nextPage() -> CatalogPageRequest? {
        guard pending == nil, !endReached else { return nil }
        failure = nil
        let request = CatalogPageRequest(offset: nextOffset, limit: pageSize, generation: generation)
        pending = request
        return request
    }

    /// Ajoute la page reçue pour `request`.
    ///
    /// - Returns: `false` si la demande n'est plus celle en vol — la liste a
    ///   été remise à zéro depuis — et que la page a donc été ignorée.
    @discardableResult
    mutating func receive(_ page: [Item], for request: CatalogPageRequest) -> Bool {
        guard request == pending else { return false }
        pending = nil
        nextOffset += page.count
        endReached = page.count < request.limit
        for item in page where knownIDs.insert(item.id).inserted {
            items.append(item)
        }
        return true
    }

    /// Note l'échec de `request`, sans rien retirer de ce qui est déjà lu.
    ///
    /// Une annulation n'est pas un échec : la page cesse d'être en vol, sans
    /// message — c'est l'écran qui est parti, le serveur n'a rien refusé.
    ///
    /// - Returns: `false` si la demande n'est plus celle en vol.
    @discardableResult
    mutating func fail(_ error: any Error, for request: CatalogPageRequest) -> Bool {
        guard request == pending else { return false }
        pending = nil
        if !(error is CancellationError) { failure = error }
        return true
    }

    /// Repart de zéro : rechargement, ou autre compte.
    ///
    /// La page en vol, s'il y en a une, n'est pas annulée ici — la règle ne
    /// lance rien — mais sa réponse sera ignorée.
    mutating func reset() {
        generation += 1
        items = []
        knownIDs = []
        nextOffset = 0
        endReached = false
        failure = nil
        pending = nil
    }
}

extension CatalogPaging: Sendable where Item: Sendable, Item.ID: Sendable {}

/// Une page demandée : où, combien, et pour quel état de la liste.
nonisolated struct CatalogPageRequest: Hashable, Sendable {
    let offset: Int
    let limit: Int

    /// L'état de la liste au moment de la demande. Deux demandes au même
    /// offset avant et après une remise à zéro ne sont pas la même.
    fileprivate let generation: Int
}
