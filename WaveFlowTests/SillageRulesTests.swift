import Foundation
import Testing
@testable import WaveFlow

/// La place de la pastille « Veille » sous le sillage.
struct SillageRulesTests {

    /// La place réservée est celle de la durée entière : elle ne change pas
    /// quand le temps écoulé gagne un chiffre.
    @Test(arguments: [(240.0, "4:00", "−4:00"), (725, "12:05", "−12:05"), (3_723, "1:02:03", "−1:02:03")])
    func reservesTheWidestFormOfBothTimes(duration: TimeInterval, elapsed: String, remaining: String) {
        let widest = SillageRules.widestTimes(duration: duration)
        #expect(widest.elapsed == elapsed)
        #expect(widest.remaining == remaining)
    }

    /// Sans durée, le temps écoulé peut encore passer l'heure.
    @Test(arguments: [0, -1, TimeInterval.nan, .infinity])
    func reservesHoursWhileTheDurationIsUnknown(duration: TimeInterval) {
        let widest = SillageRules.widestTimes(duration: duration)
        #expect(widest.elapsed == "9:59:59")
        #expect(widest.remaining == "--:--")
    }

    /// Centrée, la pastille compte la plus large des durées des deux côtés,
    /// et l'air entre elles ; au point près, elle tient encore.
    @Test func movesBelowOnlyWhenTheTimesLeaveTooLittleRoom() {
        #expect(SillageRules.statusFitsBetweenTimes(width: 335, times: 40, status: 239))
        #expect(!SillageRules.statusFitsBetweenTimes(width: 335, times: 40, status: 239.5))
        #expect(!SillageRules.statusFitsBetweenTimes(width: 335, times: 130, status: 80))
    }
}
