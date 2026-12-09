import SwiftUI

/// Une pochette de Sonic Editorial : l'image quand elle existe et se charge,
/// sinon une **pochette de secours** dessinée ([FallbackArtwork]) — jamais la
/// grande note de musique générique.
///
/// La taille vient de l'appelant (`.frame(width: 44, height: 44)` sur une
/// ligne, `.aspectRatio(1, contentMode: .fit)` pour une grande pochette) ; la
/// forme, de [cornerRadius] — un des rayons de `SonicRadius`.
///
/// Les pochettes sont des fichiers du cache disque : `AsyncImage` les charge
/// hors du fil principal, comme `ArtworkView`, que ce composant remplacera
/// écran par écran.
struct Artwork: View {

    let url: URL?

    /// Un identifiant stable — l'album, l'artiste, le morceau : la pochette de
    /// secours en tire sa teinte.
    let seed: String

    var cornerRadius: CGFloat = SonicRadius.thumbnail

    var body: some View {
        // Le cadre d'abord, l'image ensuite : `Color.clear` prend exactement
        // la place proposée, et l'image remplie se pose dessus. Rogner
        // l'image elle-même ne suffit pas — `scaledToFill` lui donne la
        // taille de l'image remplie, plus grande que le cadre dès qu'elle
        // n'est pas carrée, et une pochette paysage débordait de sa tuile
        // jusque sur la voisine (page `images` de la galerie).
        Color.clear
            .overlay {
                if let url {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            // En route ou illisible : le repli reste.
                            FallbackArtwork(seed: seed)
                        }
                    }
                } else {
                    FallbackArtwork(seed: seed)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
        .accessibilityHidden(true)
    }
}

/// La pochette de secours : une teinte tirée de [seed] (la même à chaque
/// fois, et la même que sur Android), un léger dégradé de cette teinte, et
/// l'onde de WaveFlow, statique, comme seule marque.
///
/// Rien d'autre : ni réseau, ni image générée, ni animation. Deux albums sans
/// pochette ne se confondent pas, et aucun ne ressemble à une erreur.
struct FallbackArtwork: View {

    let seed: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dark = colorScheme == .dark
        let top = SonicSeed.tintTop(seed, dark: dark).uiColor
        let bottom = SonicSeed.tint(seed, dark: dark).uiColor
        let wave = SonicSeed.waveInk(dark: dark).uiColor
        Canvas { context, size in
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(colors: [Color(uiColor: top), Color(uiColor: bottom)]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height),
                ),
            )
            let side = min(size.width, size.height)
            context.stroke(
                Self.wave(in: size),
                with: .color(Color(uiColor: wave)),
                style: StrokeStyle(lineWidth: side * Self.waveStroke, lineCap: .round),
            )
        }
    }

    private static let waveStroke = 0.045

    /// L'onde : une période et demie au milieu de la hauteur, qui s'arrête
    /// avant les bords — le motif de WaveFlow, pas une bande de décor.
    /// Mêmes proportions qu'Android (`fallbackWavePath`).
    private static func wave(in size: CGSize) -> Path {
        let margin = 0.22
        let left = size.width * margin
        let right = size.width * (1 - margin)
        let middle = size.height / 2
        let amplitude = min(size.width, size.height) * 0.07
        let steps = 48
        let periods = 1.5
        var path = Path()
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let point = CGPoint(
                x: left + (right - left) * t,
                y: middle - amplitude * sin(t * periods * 2 * .pi),
            )
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
