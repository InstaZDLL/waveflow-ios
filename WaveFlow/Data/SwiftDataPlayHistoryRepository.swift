import Foundation
import SwiftData

/// Historique d'écoute persisté par SwiftData.
///
/// Pendant de `InMemoryPlayHistoryRepository`, dont il reproduit le contrat :
/// état courant émis dès l'abonnement, plus récente d'abord, identifiant pour
/// départager. Même découpage que `SwiftDataPlaylistRepository` : le
/// `ModelContext`, qui n'est pas `Sendable`, vit dans un acteur.
///
/// Il partage le conteneur des playlists ([LocalDatabase]) : une seule base à
/// ouvrir, à écarter et à recréer, et un seul avis à montrer si elle ne se
/// relit pas.
nonisolated final class SwiftDataPlayHistoryRepository: PlayHistoryRepository {

    private let storage: PlayHistoryStorage

    init(container: ModelContainer) {
        self.storage = PlayHistoryStorage(modelContainer: container)
    }

    func record(songID: String, at date: Date) async throws {
        try await storage.record(songID: songID, at: date)
    }

    func recent(limit: Int) -> AsyncThrowingStream<[PlayHistoryEntry], Error> {
        AsyncThrowingStream { continuation in
            let id = UUID()

            continuation.onTermination = { [storage] _ in
                Task { await storage.unsubscribe(id) }
            }

            // Inscription et premier envoi dans le même appel d'acteur, pour
            // la raison donnée dans `SwiftDataPlaylistRepository.playlists()`.
            Task { [storage] in await storage.subscribe(id, limit: limit, continuation) }
        }
    }
}

/// Le `ModelContext` de l'historique et ses abonnés, tenus par un acteur.
///
/// **Aucune méthode ne suspend**, comme `PlaylistStorage` et pour la même
/// raison : l'acteur est réentrant, et un `await` entre la lecture d'une
/// entrée et son enregistrement laisserait deux écoutes simultanées du même
/// morceau n'en compter qu'une — le défaut que le `@Transaction` du DAO
/// d'Android ferme de son côté.
@ModelActor
actor PlayHistoryStorage {

    private struct Subscriber {
        let limit: Int
        let continuation: AsyncThrowingStream<[PlayHistoryEntry], Error>.Continuation
    }

    private var subscribers: [UUID: Subscriber] = [:]

    /// Flux terminés avant que leur inscription ait pu être traitée : voir
    /// `PlaylistStorage.terminatedBeforeSubscribing`, dont c'est le pendant.
    private var terminatedBeforeSubscribing: Set<UUID> = []

    deinit {
        for subscriber in subscribers.values { subscriber.continuation.finish() }
    }

    // MARK: - Abonnements

    func subscribe(
        _ id: UUID,
        limit: Int,
        _ continuation: AsyncThrowingStream<[PlayHistoryEntry], Error>.Continuation,
    ) {
        guard terminatedBeforeSubscribing.remove(id) == nil else { return }

        // Inscrit avant de lire, pour que `unsubscribe` retrouve l'entrée si
        // l'instantané échoue et que `finish` déclenche `onTermination`.
        subscribers[id] = Subscriber(limit: limit, continuation: continuation)

        do {
            continuation.yield(try snapshot(limit: limit))
        } catch {
            continuation.finish(throwing: error)
        }
    }

    func unsubscribe(_ id: UUID) {
        guard subscribers.removeValue(forKey: id) == nil else { return }
        terminatedBeforeSubscribing.insert(id)
    }

    // MARK: - Écriture

    /// Compte une écoute : lecture de l'entrée, compte et enregistrement dans
    /// le même appel d'acteur, donc sans qu'une autre écoute s'y glisse.
    func record(songID: String, at date: Date) throws {
        var descriptor = FetchDescriptor<PlayHistoryEntity>(predicate: #Predicate { $0.songID == songID })
        descriptor.fetchLimit = 1

        if let entity = try modelContext.fetch(descriptor).first {
            entity.lastPlayedAt = date
            entity.playCount += 1
        } else {
            modelContext.insert(PlayHistoryEntity(songID: songID, lastPlayedAt: date, playCount: 1))
        }

        // Un enregistrement raté ne laisse rien en attente dans le contexte :
        // sinon la prochaine écoute réussie enregistrerait celle-ci avec elle,
        // et la relecture verrait un compte déjà augmenté. Garde non éprouvée
        // — faire échouer `save()` à la demande n'a pas de prise dans les
        // tests.
        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        publish()
    }

    // MARK: - Interne

    /// Le tri et la borne sont laissés au stockage : l'historique peut compter
    /// des milliers d'entrées, et l'accueil n'en lit qu'une partie. À date
    /// égale, l'identifiant départage selon la comparaison du stockage, qui
    /// peut différer du `<` de Swift sur un chemin non ASCII : le contrat ne
    /// demande qu'un ordre stable, pas le même que le dépôt en mémoire.
    private func snapshot(limit: Int) throws -> [PlayHistoryEntry] {
        var descriptor = FetchDescriptor<PlayHistoryEntity>(
            sortBy: [SortDescriptor(\.lastPlayedAt, order: .reverse), SortDescriptor(\.songID)],
        )
        descriptor.fetchLimit = limit
        return try modelContext.fetch(descriptor).map(\.asEntry)
    }

    /// Publie l'état courant à chaque abonné, à sa borne.
    ///
    /// Ne lève pas, pour la raison de `PlaylistStorage.publish()` : l'écoute
    /// est déjà enregistrée, et une erreur de *lecture* rendue à l'appelant
    /// lui ferait croire le contraire. Un abonné qu'on ne peut plus servir voit
    /// son flux se terminer sur l'erreur.
    private func publish() {
        for subscriber in subscribers.values {
            do {
                subscriber.continuation.yield(try snapshot(limit: subscriber.limit))
            } catch {
                subscriber.continuation.finish(throwing: error)
            }
        }
    }
}
