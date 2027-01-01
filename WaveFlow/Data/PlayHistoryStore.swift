import Foundation
import Observation

/// L'historique d'écoute, partagé par toute l'application.
///
/// Porté au niveau de l'app comme `PlaylistStore` : le lecteur y écrit,
/// l'accueil y lit, et chacun ouvrant son propre flux dupliquerait
/// l'observation du stockage.
///
/// Il ne joint pas l'historique à la bibliothèque : `Library.resume(from:)` et
/// `Library.recentlyPlayedAlbums(from:excluding:)` le font, et l'écran a les
/// deux stores sous la main. Les joindre ici obligerait ce store à observer
/// aussi la bibliothèque.
@Observable
@MainActor
final class PlayHistoryStore {

    /// Les entrées, la plus récemment écoutée d'abord, bornées à
    /// [DailySuggestion.historyLimit] : la suggestion du jour lit loin
    /// dans l'historique (S17), et l'accueil n'en lit que le début — un seul
    /// flux sert les deux.
    private(set) var entries: [PlayHistoryEntry] = []

    /// Les morceaux de l'historique, pour savoir si la suggestion du jour a
    /// été écoutée depuis son tirage (`SuggestionBand.line`).
    ///
    /// Posé avec [entries] ([show(_:)]), et non recalculé à chaque lecture :
    /// jusqu'à [DailySuggestion.historyLimit] entrées à parcourir, pour un
    /// écran qui se relit plus souvent que l'historique ne change — à chaque
    /// morceau qui passe, par `RootView` qui pose le mini-lecteur. Même règle
    /// que les dérivés de `Library`, calculés dans son `init`.
    private(set) var playedSongIDs: Set<String> = []

    private(set) var isLoading = true

    private let repository: PlayHistoryRepository

    /// Lecture de l'horloge, injectable : c'est ici que l'écoute prend sa
    /// date, et un test doit pouvoir la choisir.
    private let now: () -> Date

    private var observation: Task<Void, Never>?

    /// Dernière écriture lancée. Chaque nouvelle l'attend : voir [record(songID:)].
    private var pendingWrites: Task<Void, Never>?

    init(repository: PlayHistoryRepository, now: @escaping () -> Date = { Date() }) {
        self.repository = repository
        self.now = now
    }

    // Pas de `deinit` annulant l'observation, pour la raison de
    // `LibraryStore` : le store vit aussi longtemps que l'application.

    // MARK: - Lecture

    /// Démarre l'observation si elle ne tourne pas déjà. Idempotent, et
    /// relance après une erreur : l'accueil n'a qu'à rappeler `load()` en
    /// apparaissant.
    func load() {
        guard observation == nil else { return }

        observation = Task { [repository] in
            do {
                for try await entries in repository.recent(limit: DailySuggestion.historyLimit) {
                    show(entries)
                    isLoading = false
                }
            } catch {
                // Un historique illisible coûte l'historique, pas la page —
                // comme sur Android : l'accueil garde ses ajouts récents et sa
                // suggestion, qui viennent de la bibliothèque. Pas de message :
                // l'historique n'est pas une donnée que l'utilisateur a
                // saisie, et il n'aurait rien à en faire.
                show([])
                isLoading = false
                // Terminée : le prochain `load()` en démarre une autre, plutôt
                // que de laisser l'historique figé pour toute la session.
                observation = nil
            }
        }
    }

    /// Le seul chemin vers [entries], pour que [playedSongIDs] le suive.
    private func show(_ entries: [PlayHistoryEntry]) {
        self.entries = entries
        playedSongIDs = Set(entries.map(\.songID))
    }

    // MARK: - Écriture

    /// Note une écoute de [songID], datée de maintenant.
    ///
    /// À appeler quand `ListeningTally.observe(position:)` rend
    /// l'identifiant : vingt secondes du morceau parcourues en lecture. Pas
    /// au lancement d'un morceau — un morceau sauté aussitôt n'est pas une
    /// écoute, et il prendrait la place de la reprise.
    ///
    /// Les écritures sont sérialisées dans leur ordre d'appel, comme celles de
    /// `PlaylistStore` : deux écoutes rapprochées partent dans deux tâches, et
    /// sans cette chaîne leur ordre d'arrivée au stockage pourrait inverser la
    /// reprise.
    ///
    /// Un échec est perdu sans bruit : une écoute manquée ne vaut pas une
    /// alerte au milieu de la musique, et il n'y aurait rien à y faire.
    func record(songID: String) {
        let date = now()
        let previous = pendingWrites

        pendingWrites = Task { [repository] in
            await previous?.value
            try? await repository.record(songID: songID, at: date)
        }
    }

    /// Attend la fin des écritures en cours — point d'accroche des tests.
    func waitForWrites() async {
        await pendingWrites?.value
    }
}
