import Foundation
import Observation

/// L'heure à laquelle la lecture doit s'arrêter d'elle-même — la minuterie de
/// veille d'Android (`SleepTimer.kt`).
///
/// Elle ne connaît pas le lecteur : elle dit **quand**, pas **quoi faire**.
/// [PlaybackController] la porte — jamais une vue ni un `Timer` d'interface :
/// on règle une minuterie puis on quitte l'écran, souvent l'application — et
/// met en pause dans [onExpire]. Ainsi « quand faut-il s'arrêter » s'éprouve
/// sans lecteur, et sous Linux (`SleepTimerTests`).
///
/// **Une échéance, pas un décompte.** [endsAt] ne bouge pas tant que la
/// minuterie n'est pas retouchée : changer de morceau, mettre en pause ou
/// reprendre ne la dérèglent pas, et qui veut un temps restant le dérive
/// ([remaining()]). L'horloge est monotone : en production, l'horloge
/// continue du système, qui ne recule pas quand l'heure du téléphone est
/// remise et compte le temps passé en veille, comme `elapsedRealtime` chez
/// Android.
///
/// **Rien ne garde l'application éveillée.** L'attente est une tâche
/// suspendue : pendant que la musique joue, iOS laisse tourner l'application
/// en arrière-plan (`UIBackgroundModes: audio`) et l'échéance tombe à
/// l'heure ; quand rien ne joue, iOS la suspend, et l'attente avec elle.
///
/// **En retard, elle arrête quand même.** Une application suspendue — en
/// pause, ou entre deux morceaux du serveur, le ticket du suivant en route
/// et plus aucun son — se réveille après l'échéance. Ce que le lecteur
/// s'apprête alors à jouer a été voulu avant elle, ou enchaîné de lui-même :
/// il doit s'arrêter. Le lecteur n'attend pas ce réveil pour le savoir : une
/// échéance atteinte se lit ([isDue]), et rien ne se lance plus après elle.
/// Un lancement demandé après l'échéance, lui, l'a déjà consommée
/// ([settleBeforeExplicitStart()]).
@Observable
final class SleepTimer {

    /// Les durées proposées, en minutes : celles d'Android.
    nonisolated static let choices = [5, 15, 30, 45, 60]

    /// L'échéance sur l'horloge [now], ou `nil` si aucune minuterie ne court.
    private(set) var endsAt: Duration?

    /// Appelée à l'échéance atteinte, fût-ce en retard, jamais à
    /// l'annulation : le lecteur y met en pause.
    @ObservationIgnored var onExpire: () -> Void = {}

    @ObservationIgnored private let now: () -> Duration
    @ObservationIgnored private let sleep: (Duration) async throws -> Void
    /// L'attente en cours ; lue par les tests, qui l'attendent plutôt qu'une
    /// horloge.
    @ObservationIgnored private(set) var waiting: Task<Void, Never>?

    /// Le numéro de la minuterie qui court. Annuler la tâche ne suffit pas :
    /// entre son réveil et ce qui suit, une autre minuterie a pu être posée,
    /// et l'ancienne effacerait alors son échéance. Chaque attente porte son
    /// numéro et ne touche à rien si ce n'est plus le sien.
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - now: une horloge monotone, en temps écoulé depuis une origine
    ///     quelconque ; celle du système par défaut.
    ///   - sleep: attend la durée donnée, ou lève si la tâche est annulée.
    init(
        now: @escaping () -> Duration = SleepTimer.systemNow,
        sleep: @escaping (Duration) async throws -> Void = SleepTimer.systemSleep,
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// L'attente ne tient pas la minuterie, mais lui survivrait : une heure
    /// suspendue pour rien derrière un lecteur disparu.
    deinit { waiting?.cancel() }

    /// Arme la minuterie pour `minutes`, en remplaçant celle qui courait.
    func start(minutes: Int) {
        start(.seconds(minutes * 60))
    }

    /// Arme la minuterie pour `duration`, en remplaçant celle qui courait.
    ///
    /// Une durée nulle ou négative ne décrit aucune attente : elle annule,
    /// plutôt que d'arrêter la lecture sur-le-champ.
    func start(_ duration: Duration) {
        let mine = extinguish()
        guard duration > .zero else { return }
        let deadline = now() + duration
        endsAt = deadline
        let now = self.now
        let sleep = self.sleep
        waiting = Task { [weak self] in
            // L'échéance fait foi, pas la durée de l'attente : un réveil en
            // avance attend encore ce qu'il manque.
            var left = deadline - now()
            while left > .zero {
                do { try await sleep(left) } catch { return }
                left = deadline - now()
            }
            self?.expire(mine)
        }
    }

    /// Éteint la minuterie sans arrêter la lecture.
    func cancel() {
        extinguish()
    }

    /// Un lancement que l'utilisateur demande — reprise, nouvelle file,
    /// autre morceau de la file, écran verrouillé — consomme une échéance
    /// déjà passée, sans pause : il veut de la musique, et l'attente, que la
    /// suspension de l'application a retenue, se réveillerait sinon juste
    /// après lui pour couper ce qu'il vient de relancer. Une échéance encore
    /// à venir reste.
    ///
    /// Un geste qui ne lance rien — un saut, « précédent » qui rembobine —
    /// n'y passe pas : la pause attendue tombe.
    ///
    /// **Tout** lancement de l'utilisateur doit passer par ici : c'est ce qui
    /// permet à l'échéance d'arrêter tout le reste, quel que soit son retard.
    /// Jamais ce que le lecteur enchaîne de lui-même (morceau suivant,
    /// répétition) : à l'échéance, celui-là doit s'arrêter.
    func settleBeforeExplicitStart() {
        if isDue { extinguish() }
    }

    /// L'échéance est atteinte et l'attente pas encore réveillée : au retour
    /// d'une suspension, ou dans la tolérance de [systemSleep(_:)]. Ce que le
    /// lecteur enchaînerait dans cet intervalle ne doit pas commencer, fût-ce
    /// pour être coupé aussitôt. Faux sans minuterie.
    var isDue: Bool { endsAt.map { now() >= $0 } ?? false }

    /// Ce qu'il reste à attendre, ou `nil` si aucune minuterie ne court.
    /// Jamais négatif : entre l'échéance et le réveil de l'attente, un
    /// décompte afficherait sinon un temps à rebours.
    func remaining() -> Duration? {
        endsAt.map { max($0 - now(), .zero) }
    }

    private func expire(_ mine: Int) {
        guard generation == mine else { return }
        // Éteinte **avant** de prévenir : qui regarde l'état en réagissant
        // voit une minuterie finie, pas une heure déjà passée.
        extinguish()
        onExpire()
    }

    /// Éteint ce qui court et ouvre un nouveau numéro, celui de la minuterie
    /// que [start(_:)] va poser.
    @discardableResult
    private func extinguish() -> Int {
        waiting?.cancel()
        waiting = nil
        endsAt = nil
        generation += 1
        return generation
    }

    // MARK: - Horloge du système

    private nonisolated static let origin = ContinuousClock.now

    /// Le temps écoulé sur l'horloge continue, qui compte la veille de
    /// l'appareil et ne recule jamais.
    nonisolated static func systemNow() -> Duration {
        origin.duration(to: .now)
    }

    /// Une attente sur la même horloge, à une seconde près : une minuterie
    /// affichée à la minute n'a que faire d'une précision qui coûterait des
    /// réveils au système.
    nonisolated static func systemSleep(_ duration: Duration) async throws {
        try await Task.sleep(for: duration, tolerance: .seconds(1), clock: .continuous)
    }
}

/// Ce que l'interface dit de la minuterie, comme Android (`SleepTimerSheet.kt`).
nonisolated enum SleepTimerText {

    static let title = "Minuterie de veille"
    static let cancel = "Annuler la minuterie"
    static let idle = "Aucune minuterie : la lecture continuera."
    /// La pastille du lecteur quand une minuterie court.
    static let pillTitle = "Veille"

    /// « 15 minutes », une durée proposée.
    static func choice(minutes: Int) -> String {
        minutes <= 1 ? "1 minute" : "\(minutes) minutes"
    }

    /// Le temps restant, arrondi à la minute **supérieure** : « 0 minute »
    /// pendant les dernières secondes ferait croire que la minuterie est
    /// passée sans rien faire.
    static func remaining(_ duration: Duration) -> String {
        choice(minutes: minutes(duration))
    }

    /// Les minutes restantes, arrondies vers le haut, une au moins.
    private static func minutes(_ duration: Duration) -> Int {
        let seconds = duration.components.seconds + (duration.components.attoseconds > 0 ? 1 : 0)
        return max(Int((seconds + 59) / 60), 1)
    }

    /// La pastille du lecteur : « Veille · 12 min », le temps restant
    /// arrondi comme [remaining(_:)].
    static func pill(_ remaining: Duration?) -> String {
        guard let remaining else { return pillTitle }
        return "\(pillTitle) · \(minutes(remaining)) min"
    }

    /// « Arrêt dans 12 minutes », ou [idle] sans minuterie.
    static func status(_ remaining: Duration?) -> String {
        remaining.map { "Arrêt dans \(Self.remaining($0))" } ?? idle
    }
}
