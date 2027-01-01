import Foundation

// La respiration du symbole de WaveFlow, sans rien dessiner : elle se calcule
// sans écran, et s'éprouve dans le harnais Linux.

/// Les hauteurs des trois extrêmes du W — premier creux, crête, second creux —
/// dans sa boîte de 256.
///
/// Les mesures sont celles du bureau (`WaveFlowLogo.tsx`) et d'Android
/// (`WaveFlowSymbol.kt`) : chaque extrême descend à 73 % de sa hauteur et
/// remonte en 1,5 s, un peu plus d'un radian après son voisin.
nonisolated struct SymbolHeights: Equatable, Sendable {

    var firstTrough: Double
    var crest: Double
    var secondTrough: Double

    static let full = 60.0
    static let depth = 16.0
    static let period = 1.5
    static let lag = 1.05

    /// Le W dessiné, chaque extrême à sa pleine hauteur.
    static let rest = SymbolHeights(firstTrough: full, crest: full, secondTrough: full)

    /// Les hauteurs à l'instant [time], en secondes, pendant une respiration.
    static func breathing(at time: TimeInterval) -> SymbolHeights {
        // Ramené à une période avant le sinus : la date de référence compte en
        // centaines de millions de secondes.
        let phase = time.truncatingRemainder(dividingBy: period) / period * 2 * .pi
        func height(_ rank: Double) -> Double {
            full - depth * (1 + sin(phase - rank * lag)) / 2
        }
        return SymbolHeights(firstTrough: height(0), crest: height(1), secondTrough: height(2))
    }
}
