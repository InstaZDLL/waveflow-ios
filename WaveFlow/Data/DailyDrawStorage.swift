import Foundation

/// Où survit le tirage de la suggestion du jour, d'un lancement à l'autre.
///
/// Un protocole pour que les tests de [DailySuggestionStore] n'écrivent pas
/// dans les préférences de l'hôte de tests.
protocol DailyDrawStorage: AnyObject {

    /// Le tirage enregistré, `nil` s'il n'y en a jamais eu ou qu'il est
    /// illisible : le jour reprend alors à sa première suggestion, ce qui ne
    /// coûte rien.
    func load() -> DailyDraw?

    func save(_ draw: DailyDraw?)
}

/// Le tirage dans `UserDefaults`.
///
/// Pas dans la base SwiftData : c'est un seul enregistrement, qui change
/// chaque jour, et le perdre ne coûte qu'une autre suggestion — rien qui
/// justifie de le faire passer par la dégradation par paliers des playlists.
/// Android le tient de même à part, dans son propre DataStore.
///
/// Lu et écrit sur le main actor : la lecture-modification-écriture d'« Autre
/// suggestion » ne peut donc pas être devancée par une autre écriture (S11).
final class UserDefaultsDailyDrawStorage: DailyDrawStorage {

    private let defaults: UserDefaults
    private let key: String

    init(defaults: UserDefaults = .standard, key: String = "suggestion.dailyDraw") {
        self.defaults = defaults
        self.key = key
    }

    func load() -> DailyDraw? {
        guard let data = defaults.data(forKey: key) else { return nil }
        // Illisible — une version future, un fichier abîmé — vaut « aucun
        // tirage », comme sur Android, plutôt qu'une panne de l'accueil. Un
        // nombre d'appuis hors de ce qu'`afterPress` peut écrire aussi : près
        // d'`Int.max`, `day + presses` déborderait et l'application
        // planterait à chaque calcul jusqu'au lendemain. Le jour, lui, n'entre
        // dans un calcul que s'il est celui de l'horloge (`DailyDraw.current`).
        guard let draw = try? JSONDecoder().decode(DailyDraw.self, from: data),
              (0...DailyDraw.maximumPresses).contains(draw.presses)
        else { return nil }
        return draw
    }

    func save(_ draw: DailyDraw?) {
        guard let draw else {
            defaults.removeObject(forKey: key)
            return
        }
        // Un encodage raté laisse l'ancien tirage plutôt que de l'effacer : le
        // store garde de toute façon le sien en mémoire (S12).
        guard let data = try? JSONEncoder().encode(draw) else { return }
        defaults.set(data, forKey: key)
    }
}

/// Le tirage en mémoire : le double des tests, et ce que prend la galerie
/// (voir `WaveFlowApp.makeDailyDrawStorage()`).
final class InMemoryDailyDrawStorage: DailyDrawStorage {

    private var draw: DailyDraw?

    init(_ draw: DailyDraw? = nil) { self.draw = draw }

    func load() -> DailyDraw? { draw }

    func save(_ draw: DailyDraw?) { self.draw = draw }
}
