import SwiftUI

/// Le symbole de WaveFlow : le W du nom tracé comme une onde, une période et
/// demie de sinus d'un seul trait, à plat, dans l'accent par défaut.
///
/// C'est le dessin pour petites tailles du kit de la marque, au trait de 46
/// sur 256 : ses creux restent ouverts à 14 pt. Le W désigne le produit ;
/// `WaveMark`, la petite onde, orne.
///
/// Avec [breathes], ses creux et sa crête respirent à tour de rôle — pendant
/// une attente seulement, pour que l'écoute ne redessine rien en continu. Le
/// guide de la marque écarte toute pulsation ; le bureau et Android respirent
/// pourtant ainsi, et iOS les suit. Immobile sous « Réduire les animations ».
///
/// Décoratif : VoiceOver l'ignore, le texte à côté dit ce qu'il marque.
struct WaveFlowSymbol: View {

    var size: CGFloat
    var color: Color = .sonicAccent
    var breathes = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let breathing = breathes && !reduceMotion
        // Trente images par seconde suffisent à une respiration de quelques
        // points ; au repos, l'horloge s'arrête.
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !breathing)) { timeline in
            WaveFlowSymbolShape(
                heights: breathing ? .breathing(at: timeline.date.timeIntervalSinceReferenceDate) : .rest,
            )
            .stroke(color, style: StrokeStyle(
                lineWidth: WaveFlowSymbolShape.stroke * size / WaveFlowSymbolShape.box,
                lineCap: .round,
                lineJoin: .round,
            ))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Le trait central du W, mis à l'échelle de son cadre et centré dedans. Ses
/// bouts sont sur les points d'inflexion, pour qu'il se lise W et non M.
nonisolated struct WaveFlowSymbolShape: Shape {

    var heights = SymbolHeights.rest

    static let box: CGFloat = 256
    static let stroke: CGFloat = 46

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / Self.box
        guard scale > 0 else { return Path() }
        let middle = 124.0
        // Les abscisses et les poignées sont celles du tracé du kit
        // (`symbol-small-stroke.svg`) : elles sont le dessin, pas des réglages.
        let handle = 31.1 / 60
        func arch(_ path: inout Path, from x: Double, height: Double) {
            path.addCurve(
                to: CGPoint(x: x + 31, y: middle + height),
                control1: CGPoint(x: x + 10.23, y: middle + height * handle),
                control2: CGPoint(x: x + 19.84, y: middle + height),
            )
            path.addCurve(
                to: CGPoint(x: x + 62, y: middle),
                control1: CGPoint(x: x + 42.16, y: middle + height),
                control2: CGPoint(x: x + 51.77, y: middle + height * handle),
            )
        }
        var path = Path()
        path.move(to: CGPoint(x: 35, y: middle))
        arch(&path, from: 35, height: heights.firstTrough)
        arch(&path, from: 97, height: -heights.crest)
        arch(&path, from: 159, height: heights.secondTrough)
        return path.applying(
            CGAffineTransform(
                translationX: rect.minX + (rect.width - Self.box * scale) / 2,
                y: rect.minY + (rect.height - Self.box * scale) / 2,
            )
            .scaledBy(x: scale, y: scale),
        )
    }
}

/// Le logo de WaveFlow, symbole et nom, tel que le kit le compose : le
/// logotype est vectorisé, jamais retapé dans une police. Vert et encre en
/// clair, menthe et blanc en sombre.
struct WaveFlowLogo: View {

    /// Les proportions du bloc horizontal ; 120 pt de large au moins (le guide
    /// de la marque), soit 30 pt de haut.
    var height: CGFloat = 36

    var body: some View {
        Image(.logo)
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .accessibilityLabel("WaveFlow")
    }
}
