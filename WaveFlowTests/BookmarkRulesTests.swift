import Foundation
import Testing
@testable import WaveFlow

/// Les seuils des signets (D29) : la piste longue, la reprise, l'écriture et
/// l'effacement près de la fin — ceux de `ReglesDesSignets` d'Android.
struct BookmarkRulesTests {

    private let hour: Int64 = 3_600_000

    @Test func aLongTrackLastsTenMinutesAtLeast() {
        #expect(BookmarkRules.isLong(durationMs: 600_000))
        #expect(!BookmarkRules.isLong(durationMs: 599_999))
    }

    @Test func resumesAtTheBookmarkOnlyNearTheStartOfALongTrack() {
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 0, bookmarkMs: 600_000) == 600_000)
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 5_000, bookmarkMs: 600_000) == 600_000)
        // Déjà en route : on ne la ramène pas en arrière.
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 5_001, bookmarkMs: 600_000) == nil)
        // Une piste courte n'a pas de signet qui vaille.
        #expect(BookmarkRules.resumePoint(durationMs: 599_999, positionMs: 0, bookmarkMs: 300_000) == nil)
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 0, bookmarkMs: nil) == nil)
    }

    /// À 30 s au moins du début, à plus de 60 s de la fin : plus près de la
    /// fin, la piste était écoutée.
    @Test func resumesOnlyBetweenThirtySecondsInAndAMinuteBeforeTheEnd() {
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 0, bookmarkMs: 30_000) == 30_000)
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 0, bookmarkMs: 29_999) == nil)
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 0, bookmarkMs: hour - 60_001) == hour - 60_001)
        #expect(BookmarkRules.resumePoint(durationMs: hour, positionMs: 0, bookmarkMs: hour - 60_000) == nil)
    }

    @Test func writesTheReachedPositionFromThirtySecondsIn() {
        #expect(BookmarkRules.write(durationMs: hour, positionMs: 30_000) == .set(positionMs: 30_000))
        #expect(BookmarkRules.write(durationMs: hour, positionMs: 29_999) == .nothing)
        #expect(BookmarkRules.write(durationMs: 599_999, positionMs: 300_000) == .nothing)
    }

    /// À 60 s de la fin ou moins, la piste est écoutée : son signet s'efface.
    @Test func removesTheBookmarkAMinuteBeforeTheEnd() {
        #expect(BookmarkRules.write(durationMs: hour, positionMs: hour - 60_000) == .remove)
        #expect(BookmarkRules.write(durationMs: hour, positionMs: hour) == .remove)
        #expect(BookmarkRules.write(durationMs: hour, positionMs: hour - 60_001) == .set(positionMs: hour - 60_001))
    }

    @Test func playerPositionsBecomeWholeMilliseconds() {
        #expect(BookmarkRules.milliseconds(83.4567) == 83_456)
        #expect(BookmarkRules.milliseconds(-1) == 0)
        #expect(BookmarkRules.milliseconds(.nan) == 0)
        #expect(BookmarkRules.milliseconds(.infinity) == 0)
        #expect(BookmarkRules.milliseconds(1e300) == .max)
    }
}
