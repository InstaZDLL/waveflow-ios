import Foundation
import Testing
@testable import WaveFlow

/// La minuterie de veille : une échéance sur une horloge monotone, que rien
/// ne dérègle (`SleepTimerTest.kt` d'Android). L'horloge et l'attente sont
/// injectées ([ManualTime]) : le temps n'avance que quand le test le dit, et
/// chaque attente rend la main quand le test la réveille.
@Suite(.timeLimit(.minutes(1)))
struct SleepTimerTests {

    private let time = ManualTime()
    private let timer: SleepTimer
    private let expirations = Counter()

    private final class Counter { var value = 0 }

    init() {
        timer = time.sleepTimer()
        timer.onExpire = { [expirations] in expirations.value += 1 }
    }

    @Test func armsADeadlineOnTheClock() async throws {
        time.now = .seconds(100)

        timer.start(minutes: 15)

        #expect(timer.endsAt == .seconds(100 + 900))
        try await time.sleepRequested(1)
        #expect(time.requested == [.seconds(900)])
        time.now = .seconds(160)
        #expect(timer.remaining() == .seconds(840))
    }

    @Test func pausesAtTheDeadline() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = timer.waiting

        time.advance(to: .seconds(900))
        await waiting?.value

        #expect(expirations.value == 1)
        #expect(timer.endsAt == nil)
        #expect(timer.remaining() == nil)
    }

    /// L'échéance fait foi, pas l'attente : réveillée trop tôt, la
    /// minuterie attend encore ce qu'il manque.
    @Test func waitsAgainWhenWokenEarly() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)

        time.advance(to: .seconds(899))
        try await time.sleepRequested(2)

        #expect(time.requested.last == .seconds(1))
        #expect(expirations.value == 0)
        #expect(timer.endsAt == .seconds(900))
    }

    /// Réarmer remplace : l'ancienne attente ne déclenche rien.
    @Test func replacesTheRunningTimer() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        let first = timer.waiting

        time.now = .seconds(60)
        timer.start(minutes: 30)
        await first?.value

        #expect(expirations.value == 0)
        #expect(timer.endsAt == .seconds(60 + 1_800))
    }

    /// L'ancienne attente s'est réveillée à son échéance juste avant qu'on
    /// réarme : elle ne doit ni effacer la nouvelle échéance, ni mettre en
    /// pause la lecture à laquelle on vient de donner une demi-heure.
    @Test func ignoresTheWakeOfATimerThatWasReplaced() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        let first = timer.waiting

        time.advance(to: .seconds(900))
        timer.start(minutes: 30)
        await first?.value

        #expect(expirations.value == 0)
        #expect(timer.endsAt == .seconds(900 + 1_800))
    }

    @Test func cancelsWithoutPausing() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = timer.waiting

        timer.cancel()
        await waiting?.value

        #expect(expirations.value == 0)
        #expect(timer.endsAt == nil)
    }

    /// Une durée nulle ou négative n'arrête pas la lecture sur-le-champ :
    /// elle éteint la minuterie.
    @Test(arguments: [Duration.zero, .seconds(-5)])
    func cancelsForANonPositiveDuration(duration: Duration) {
        timer.start(minutes: 15)

        timer.start(duration)

        #expect(timer.endsAt == nil)
        #expect(timer.waiting == nil)
    }

    /// Le temps restant ne passe jamais sous zéro, entre l'échéance et le
    /// réveil.
    @Test func neverReportsANegativeRemainder() {
        timer.start(minutes: 5)
        time.now = .seconds(400)

        #expect(timer.remaining() == .zero)
    }

    /// Un réveil très en retard vient d'une application suspendue : ce que
    /// le lecteur s'apprête à jouer a été voulu avant l'échéance, et elle
    /// l'arrête — un lancement d'après l'aurait consommée.
    @Test func stillPausesWhenWokenLongAfterTheDeadline() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = timer.waiting

        time.advance(to: .seconds(900 + 3_600))
        await waiting?.value

        #expect(expirations.value == 1)
        #expect(timer.endsAt == nil)
    }

    /// Une minuterie disparue n'en laisse pas l'attente suspendue.
    @Test func cancelsItsWaitWhenReleased() async throws {
        var timer: SleepTimer? = time.sleepTimer()
        timer?.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = try #require(timer?.waiting)

        timer = nil

        // Exigé : sans l'annulation, l'attente qui suit ne finirait pas.
        try #require(waiting.isCancelled)
        await waiting.value
    }

    /// Relancée cinq secondes après une échéance que la suspension a
    /// retenue, la lecture n'est pas coupée par le réveil qui suit : le
    /// lancement a consommé l'échéance.
    @Test func explicitStartAfterTheDeadlineConsumesIt() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        let waiting = timer.waiting
        time.now = .seconds(905)

        timer.settleBeforeExplicitStart()
        time.advance(to: .seconds(905))
        await waiting?.value

        #expect(timer.endsAt == nil)
        #expect(expirations.value == 0)
    }

    /// Une échéance encore à venir reste.
    @Test func explicitStartBeforeTheDeadlineKeepsIt() async throws {
        timer.start(minutes: 15)
        try await time.sleepRequested(1)
        time.now = .seconds(899)

        timer.settleBeforeExplicitStart()

        #expect(timer.endsAt == .seconds(900))
        let waiting = timer.waiting
        time.advance(to: .seconds(900))
        await waiting?.value
        #expect(expirations.value == 1)
    }

    /// L'échéance se lit dès qu'elle est atteinte, avant que l'attente ne se
    /// réveille ; consommée, ou sans minuterie, il n'y en a plus.
    @Test func isDueFromTheDeadlineUntilItIsConsumed() {
        #expect(!timer.isDue)
        timer.start(minutes: 15)
        time.now = .seconds(900) - .milliseconds(1)
        #expect(!timer.isDue)

        time.now = .seconds(900)
        #expect(timer.isDue)

        timer.settleBeforeExplicitStart()
        #expect(!timer.isDue)
    }

    // MARK: - L'horloge des tests

    /// L'attente d'une demande écoute l'annulation, celle que pose la limite
    /// de la suite : une minuterie qui ne demande jamais son attente fait
    /// échouer le test au lieu de pendre l'hôte.
    @Test func waitingForASleepRequestEndsWhenCancelled() async {
        let waiting = Task { try await time.sleepRequested(1) }
        // L'annulation doit trouver une attente inscrite, pas une tâche qui
        // n'a pas commencé : celle-ci lèverait sans rien attendre.
        while time.requestWaiters == 0 { await Task.yield() }
        waiting.cancel()

        let outcome = await waiting.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        #expect(time.requested.isEmpty)
    }

    // MARK: - Textes

    @Test func offersAndroidsDurations() {
        #expect(SleepTimer.choices == [5, 15, 30, 45, 60])
        #expect(SleepTimer.choices.map(SleepTimerText.choice) == [
            "5 minutes", "15 minutes", "30 minutes", "45 minutes", "60 minutes",
        ])
    }

    /// Arrondi à la minute supérieure : jamais « 0 minute ».
    @Test(arguments: [
        (Duration.zero, "1 minute"),
        (.milliseconds(500), "1 minute"),
        (.seconds(60), "1 minute"),
        (.seconds(61), "2 minutes"),
        (.seconds(899) + .milliseconds(500), "15 minutes"),
        (.seconds(900), "15 minutes"),
    ])
    func roundsTheRemainderUpToTheMinute(remaining: Duration, text: String) {
        #expect(SleepTimerText.remaining(remaining) == text)
    }

    @Test func labelsThePillWithTheRoundedRemainder() {
        #expect(SleepTimerText.pill(.seconds(661)) == "Veille · 12 min")
        #expect(SleepTimerText.pill(.zero) == "Veille · 1 min")
        #expect(SleepTimerText.pill(nil) == "Veille")
    }

    @Test func describesTheTimerState() {
        #expect(SleepTimerText.status(nil) == "Aucune minuterie : la lecture continuera.")
        #expect(SleepTimerText.status(.seconds(600)) == "Arrêt dans 10 minutes")
    }
}
