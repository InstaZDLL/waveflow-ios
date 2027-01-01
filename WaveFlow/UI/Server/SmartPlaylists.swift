import Foundation
import Observation

/// Ce qu'on sait de la liste des intelligentes.
nonisolated enum SmartPlaylistsReading: Equatable, Sendable {
    /// Pas encore de réponse.
    case pending

    /// La lecture a échoué. Muet tant que les playlists du compte ont de quoi
    /// se montrer, comme sur Android ; mais ce n'est pas « aucune ».
    case failed

    /// Dans l'ordre du serveur, la plus récemment modifiée d'abord.
    case playlists([ServerSmartPlaylist])
}

/// Les playlists intelligentes du compte ouvert (PL17) : leur liste, relue à
/// chaque ouverture de la pastille Playlists, et celle dont la page est
/// ouverte, évaluée par le serveur à chaque ouverture.
///
/// Tout vit en mémoire : elles ne sont pas dans le journal, et ce que leurs
/// règles retiennent change sans qu'un événement le dise.
///
/// Tenu par `CatalogStore`, dont il suit le compte, comme `FavoriteCards` : un
/// autre compte oublie tout, et la réponse d'une requête partie sous l'ancien
/// est jetée.
///
/// Sans SwiftUI : il s'éprouve dans le harnais Linux, sur
/// `InMemoryCatalogSource`.
@Observable
@MainActor
final class SmartPlaylists {

    private(set) var list = SmartPlaylistsReading.pending

    /// La dernière page ouverte, et elle seule : le résultat d'une autre,
    /// ouverte avant, ne se montre pas sous la sienne.
    private var opened: (id: String, detail: RemoteDetail<ServerSmartPlaylistDetail>)?

    @ObservationIgnored private(set) var account: CatalogAccount?
    @ObservationIgnored private var source: (any CatalogSource)?

    // Les lectures en vol, que les tests attendent.
    @ObservationIgnored private(set) var listTask: Task<Void, Never>?
    @ObservationIgnored private(set) var evaluationTask: Task<Void, Never>?

    /// Le compte de la session et sa source.
    func update(account next: CatalogAccount?, source: (any CatalogSource)?) {
        guard next != account else { return }
        listTask?.cancel()
        evaluationTask?.cancel()
        listTask = nil
        evaluationTask = nil
        account = next
        self.source = source
        list = .pending
        opened = nil
    }

    /// Relit la liste. Celle d'avant reste montrée jusqu'à la réponse ; une
    /// lecture encore en vol s'arrête, sa réponse vaudrait moins que celle-ci.
    /// Un échec, lui, redevient une attente : « Réessayer » se voit.
    func refresh() {
        guard let source, let account else { return }
        if list == .failed { list = .pending }
        listTask?.cancel()
        listTask = Task { [weak self] in
            let read = (try? await source.smartPlaylists(for: account)).map(SmartPlaylistsReading.playlists) ?? .failed
            guard !Task.isCancelled, let self else { return }
            self.list = read
        }
    }

    /// Ce qu'on sait de la page de `id` : `nil` si une autre a été ouverte
    /// depuis, ou aucune sous ce compte.
    func page(of id: String) -> RemoteDetail<ServerSmartPlaylistDetail>? {
        opened.flatMap { $0.id == id ? $0.detail : nil }
    }

    /// Fait évaluer `id` par le serveur : à l'ouverture de sa page, et pour
    /// « Réessayer ». Une évaluation d'avant ne se ressert pas.
    func open(_ id: String) {
        guard let source, let account else { return }
        evaluationTask?.cancel()
        opened = (id, .loading)
        evaluationTask = Task { [weak self] in
            let outcome: RemoteDetail<ServerSmartPlaylistDetail>
            do {
                outcome = RemoteDetail(value: try await source.smartPlaylist(id: id, for: account))
            } catch {
                // L'abandon de la source sans que cette tâche soit annulée est
                // un échec comme un autre : la page resterait sinon « en
                // évaluation », sans « Réessayer ».
                outcome = RemoteDetail(failure: ServerPlaylistRules.evaluationFailureMessage(error))
            }
            guard !Task.isCancelled, let self else { return }
            self.opened = (id, outcome)
        }
    }
}
