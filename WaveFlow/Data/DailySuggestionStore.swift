import Foundation
import Observation

/// La suggestion du jour de l'accueil, et « Autre suggestion ».
///
/// Pendant iOS de la partie « suggestion » du `HomeViewModel` d'Android, sans
/// le serveur : le tirage lui-même est la fonction pure
/// `DailySuggestion.draw`, ce store ne fait que lui donner le jour, le
/// tirage enregistré, et garder pour la journée ce qu'elle a tiré.
///
/// Il n'observe rien de lui-même. L'écran lui passe la bibliothèque et
/// l'historique quand ils changent ([update(library:history:)]), et le
/// relance quand le jour peut avoir changé ([refresh()]) : retour au premier
/// plan, minuit passé. C'est ce qui le garde testable sans flux ni minuterie,
/// et sans dépendance vers deux autres stores.
///
/// Le tirage se calcule sur le main actor. Il parcourt la bibliothèque pour
/// une sorte au plus dans le cas courant (la première qui a des candidats),
/// et n'a lieu qu'à une écoute notée, une bibliothèque rechargée ou un appui ;
/// si une très grande bibliothèque le rendait sensible, `DailySuggestion.draw`
/// est pure et `Sendable` de bout en bout, prête à partir sur un autre fil.
@Observable
@MainActor
final class DailySuggestionStore {

    /// La bande à montrer, `nil` quand il n'y a rien à suggérer (S13).
    private(set) var band: SuggestionBand?

    private let storage: DailyDrawStorage
    private let now: () -> Date

    /// Relu à chaque calcul plutôt que figé : un voyageur qui change de
    /// fuseau change de jour avec lui (S2).
    private let timeZone: () -> TimeZone

    /// Le dernier tirage fait ici, gardé aussi en mémoire (S12) : si
    /// l'écriture échouait, la suggestion, une fois écoutée, ne serait plus
    /// tirée dans sa sorte, et la bande changerait sous les yeux. Il tient
    /// aussi le dernier appui sur « Autre suggestion », que le stockage
    /// aurait pu perdre : la bande ne changerait plus du tout.
    private var held: DailyDraw?

    /// Le jour que la bande montre : « Autre suggestion » s'y applique, et non
    /// au jour relu sur l'horloge, qui peut l'avoir devancé (S2).
    private var shownDay: Int?

    private var library: Library?
    private var history: [PlayHistoryEntry] = []

    init(
        storage: DailyDrawStorage,
        now: @escaping () -> Date = { Date() },
        timeZone: @escaping () -> TimeZone = { TimeZone.autoupdatingCurrent },
    ) {
        self.storage = storage
        self.now = now
        self.timeZone = timeZone
    }

    /// Retire au sort avec cette bibliothèque et cet historique (le plus
    /// récent d'abord, celui de `PlayHistoryStore.entries`).
    ///
    /// L'épinglée du jour revient tant que son morceau est dans la
    /// bibliothèque : écouter la suggestion ne la fait pas changer (S9).
    func update(library: Library, history: [PlayHistoryEntry]) {
        self.library = library
        self.history = history
        recompute()
    }

    /// Recalcule au jour de l'horloge, avec les dernières données reçues.
    func refresh() { recompute() }

    /// « Autre suggestion » : un appui de plus pour le jour montré, écrit
    /// d'après ce qui est enregistré et non d'après l'écran (S11).
    func showAnother() {
        let day = shownDay ?? DailyDraw.day(of: now(), in: timeZone())
        let pressed = DailyDraw.afterPress(known(on: day), on: day)
        held = pressed
        storage.save(pressed)
        recompute()
    }

    /// Le tirage de [day] tel qu'enregistré — sauf si la mémoire compte plus
    /// d'appuis que lui : le stockage n'a pas retenu le dernier, et le relire
    /// ramènerait la bande à la suggestion déjà refusée. Les appuis d'un jour
    /// ne font que croître, un compte plus petit sur disque ne peut donc être
    /// qu'une écriture perdue.
    private func known(on day: Int) -> DailyDraw {
        let stored = DailyDraw.current(storage.load(), on: day)
        guard let held, held.day == day, held.presses > stored.presses else { return stored }
        return DailyDraw(day: day, presses: held.presses)
    }

    private func recompute() {
        guard let library else { return }

        let date = now()
        let zone = timeZone()
        let today = DailyDraw.day(of: date, in: zone)
        let base = known(on: today)

        // Une épinglée enregistrée, et qui vaut encore, passe avant celle
        // tenue en mémoire pour le même appui. Disparue, elle ne compte plus
        // (S9).
        let storedIsValid = base.pinned?.resolved(in: library) != nil
        let effective = held.flatMap { held in
            !storedIsValid && held.day == base.day && held.presses == base.presses ? held : nil
        } ?? base

        let drawn = DailySuggestion.draw(effective, library: library, history: history, now: date)

        // Un tirage incomplet (bibliothèque pas encore chargée ou illisible)
        // se montre sans s'épingler : il ne dit pas ce que contient l'appareil.
        if drawn.isComplete, let suggestion = drawn.suggestion, suggestion.pinned != base.pinned {
            let pinned = suggestion.pinned
            held = DailyDraw(day: base.day, presses: base.presses, pinned: pinned)
            storage.save(DailyDraw.pinning(storage.load(), pinned, drawnFrom: base, today: today))
        }

        shownDay = today
        band = drawn.suggestion.map { SuggestionBand($0, day: today, presses: base.presses, timeZone: zone) }
    }
}
