import Foundation

/// Le tri « ajout récent », pour les titres et les albums.
///
/// Les plus récemment ajoutés d'abord. Un élément non daté (`addedAt == nil`)
/// passe après tous les autres, comme le `0` d'Android que le `MediaStore` met
/// aux fichiers qu'il ne date pas.
///
/// À date égale — un album importé d'un coup, ou tout ce qui n'est pas daté —
/// l'ordre reçu est gardé : celui de la bibliothèque, par titre. C'est ce que
/// fait le `sortedByDescending` d'Android, qui est stable. `sorted(by:)` ne
/// promet pas de l'être, d'où le rang d'origine en dernier critère plutôt
/// qu'un ordre qui dépendrait de l'implémentation du tri. Garde non éprouvée :
/// le tri actuel de la bibliothèque standard se trouve être stable, et aucun
/// test ne tombe sans elle.
nonisolated extension Array where Element == Song {

    func sortedByRecentlyAdded() -> [Song] { sortedByAddition(\.addedAt) }
}

nonisolated extension Array where Element == Album {

    func sortedByRecentlyAdded() -> [Album] { sortedByAddition(\.addedAt) }
}

private nonisolated extension Array {

    func sortedByAddition(_ addedAt: (Element) -> Date?) -> [Element] {
        enumerated()
            .sorted { lhs, rhs in
                switch (addedAt(lhs.element), addedAt(rhs.element)) {
                case let (left?, right?) where left != right: left > right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }
}
