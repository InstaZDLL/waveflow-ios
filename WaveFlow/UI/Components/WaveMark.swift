import SwiftUI

/// Le motif de l'onde, seul ornement que Sonic permet.
///
/// Une courte ligne qui ondule — le tracé du bureau, `M0.5 5 C 5 0.5, 9 0.5,
/// 13.5 5 S 22 9.5, 26.5 5 S 35 0.5, 39.5 5` dans une boîte de 40 × 10 —, en
/// filet de 1,6 pt. Il marque ce qui joue et ce qui est ouvert ; il ne remplit
/// jamais rien, et ce n'est pas le symbole de l'application.
///
/// Décoratif : VoiceOver l'ignore, ce qu'il marque se dit ailleurs (« Morceau
/// courant » sur une ligne).
struct WaveMark: View {

    var color: Color = .sonicAccent

    /// La largeur dessinée ; la hauteur en est le quart, les proportions du
    /// motif. 40 pt par défaut, 24 sur une ligne de liste.
    var width: CGFloat = WaveMarkShape.width

    /// L'épaisseur du filet, en points, quelle que soit la taille dessinée :
    /// agrandi, le motif reste un filet.
    var lineWidth: CGFloat = 1.6

    var body: some View {
        WaveMarkShape()
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .frame(width: width, height: width * WaveMarkShape.height / WaveMarkShape.width)
            .accessibilityHidden(true)
    }
}

/// Le tracé de l'onde, mis à l'échelle de son cadre sans déformation et
/// centré dedans.
struct WaveMarkShape: Shape {

    static let width: CGFloat = 40
    static let height: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width / Self.width, rect.height / Self.height)
        guard scale > 0 else { return Path() }
        // Les `S` du tracé dépliés en `C` : le point de contrôle reflété.
        var path = Path()
        path.move(to: CGPoint(x: 0.5, y: 5))
        path.addCurve(to: CGPoint(x: 13.5, y: 5), control1: CGPoint(x: 5, y: 0.5), control2: CGPoint(x: 9, y: 0.5))
        path.addCurve(to: CGPoint(x: 26.5, y: 5), control1: CGPoint(x: 18, y: 9.5), control2: CGPoint(x: 22, y: 9.5))
        path.addCurve(to: CGPoint(x: 39.5, y: 5), control1: CGPoint(x: 31, y: 0.5), control2: CGPoint(x: 35, y: 0.5))
        return path.applying(
            CGAffineTransform(
                translationX: rect.minX + (rect.width - Self.width * scale) / 2,
                y: rect.minY + (rect.height - Self.height * scale) / 2,
            )
            .scaledBy(x: scale, y: scale),
        )
    }
}
