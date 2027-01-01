import Foundation
import Observation

/// « File laissée sur … » (PL22) : la file que le serveur garde pour le compte
/// ouvert, relue à chaque ouverture de la pastille Playlists.
///
/// Tenu par `CatalogStore`, dont il suit le compte, comme [SmartPlaylists].
@Observable
@MainActor
final class LeftQueueOffer {

    /// `nil` sans file, pendant sa lecture ou si elle échoue : l'écran ne dit
    /// rien d'une file qu'il n'a pas.
    private(set) var queue: LeftQueue?

    @ObservationIgnored private var account: CatalogAccount?
    @ObservationIgnored private var source: (any CatalogSource)?

    /// La lecture en vol, que les tests attendent.
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    func update(account next: CatalogAccount?, source: (any CatalogSource)?) {
        guard next != account else { return }
        task?.cancel()
        task = nil
        queue = nil
        account = next
        self.source = source
    }

    /// Relit la file. Celle d'avant ne se propose plus pendant ce temps : un
    /// autre appareil l'a peut-être remplacée, et la toucher remplacerait celle
    /// du lecteur.
    func refresh() {
        task?.cancel()
        queue = nil
        guard let source, let account else { return }
        task = Task { [weak self] in
            let read = (try? await source.leftQueue(for: account)) ?? nil
            // Une ouverture plus récente a pu déjà répondre. Garde non éprouvée :
            // le faux rend la main dès l'annulation, avant elle.
            guard !Task.isCancelled, let self else { return }
            self.queue = read
        }
    }
}
