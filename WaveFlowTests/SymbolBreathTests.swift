import Foundation
import Testing
@testable import WaveFlow

/// La respiration du symbole, aux mesures du bureau et d'Android.
struct SymbolBreathTests {

    /// Chaque extrême va de sa pleine hauteur à 73 %, jamais au-delà.
    @Test func breathesBetweenFullHeightAndItsFloor() {
        let heights = stride(from: 0, to: 1.5, by: 0.01).map { SymbolHeights.breathing(at: $0) }

        for values in [heights.map(\.firstTrough), heights.map(\.crest), heights.map(\.secondTrough)] {
            #expect(abs((values.max() ?? 0) - 60) < 0.01)
            #expect(abs((values.min() ?? 0) - 44) < 0.01)
        }
    }

    /// Les trois extrêmes respirent à tour de rôle, pas ensemble.
    @Test func staggersTheThreeHeights() {
        let lag = 1.05 / (2 * .pi) * 1.5
        let start = SymbolHeights.breathing(at: 0)

        #expect(start.firstTrough < start.crest)
        #expect(abs(SymbolHeights.breathing(at: lag).crest - start.firstTrough) < 0.0001)
        #expect(abs(SymbolHeights.breathing(at: 2 * lag).secondTrough - start.firstTrough) < 0.0001)
    }
}
