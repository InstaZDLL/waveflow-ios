import SwiftUI

/// Le disque de lecture : l'accent plein, l'action principale, la seule que
/// l'accent remplit.
///
/// **Il reste vert** : l'accent de Sonic, jamais une couleur tirée de la
/// pochette (décision du 28/11 côté Android, cause des « contrôles violets »).
///
/// L'attente se dessine **en anneau autour** du disque plutôt qu'à sa place :
/// le disque garde son icône et sa taille, la rangée ne bouge pas, et le
/// bouton reste un bouton pendant l'attente. Sous le doigt, il s'enfonce à
/// 96 %.
///
/// - Parameter isPlaying: le disque propose « Pause » plutôt que « Lecture »
///   — l'icône et ce que dit VoiceOver. C'est l'intention qui compte, pas le
///   son : un chargement avec lecture demandée propose déjà la pause.
struct PlayButton: View {

    let isPlaying: Bool
    var isBuffering = false
    var size: CGFloat = SonicSpacing.playerPlayButton
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(Color.sonicOnAccent)
                .frame(width: size, height: size)
                .background(Color.sonicAccent, in: .circle)
                // La cible minimale, même pour un petit disque (le mini-lecteur
                // en a un de 40 pt).
                .frame(minWidth: SonicSpacing.minTarget, minHeight: SonicSpacing.minTarget)
                .contentShape(.circle)
        }
        .buttonStyle(PressScaleButtonStyle())
        .padding(Self.ringGap)
        .overlay {
            if isBuffering {
                BufferingRing()
            }
        }
        .accessibilityLabel(isPlaying ? "Pause" : "Lecture")
        .accessibilityValue(isBuffering ? "Chargement du morceau" : "")
    }

    /// L'écart entre le disque et l'anneau d'attente.
    static let ringGap: CGFloat = 6
}

/// L'anneau d'attente : un arc de l'accent qui tourne sur sa piste pâle.
/// Sous « Réduire les animations », il ne tourne plus : il bat, en fondu.
private struct BufferingRing: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            // La piste pâle, opaque sous « Réduire la transparence » :
            // composée sur la toile.
            Circle().stroke(
                reduceTransparency ? Color.sonicVeil(.accent, opacity: 0.18) : Color.sonicAccent.opacity(0.18),
                lineWidth: 2,
            )
            // Une vue neuve à chaque bascule du réglage : une animation
            // répétée ne se remplace pas, elle reste celle de l'apparition.
            // Sans cette identité, l'anneau affiché pendant la bascule se
            // figeait — arc complet immobile dans un sens, arc arrêté sans
            // battement dans l'autre.
            BufferingArc(reduceMotion: reduceMotion)
                .id(reduceMotion)
        }
        .accessibilityHidden(true)
    }
}

/// L'arc de l'anneau, qui lance son animation en apparaissant.
private struct BufferingArc: View {

    let reduceMotion: Bool
    @State private var turning = false

    var body: some View {
        Circle()
            .trim(from: 0, to: reduceMotion ? 1 : 0.28)
            .stroke(Color.sonicAccent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .rotationEffect(.degrees(turning && !reduceMotion ? 360 : 0))
            .opacity(reduceMotion && turning ? 0.35 : 1)
            .onAppear {
                withAnimation(reduceMotion
                    ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true)
                    : .linear(duration: 1).repeatForever(autoreverses: false)) {
                    turning = true
                }
            }
    }
}

/// Un bouton qui s'enfonce sous le doigt, sur la courbe de WaveFlow. Une
/// taille qui change d'un vingt-cinquième : sous « Réduire les animations »,
/// ce retour au toucher reste, il ne déplace rien.
struct PressScaleButtonStyle: ButtonStyle {

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? SonicMotion.pressedScale : 1)
            .animation(.sonicTone, value: configuration.isPressed)
    }
}
