import SwiftUI

/// Une bascule à icône : aléatoire, répétition.
///
/// Allumée, elle prend l'accent **et** un point sous l'icône : l'état ne
/// repose pas sur la couleur seule. Éteinte, l'icône est en `ink2`.
///
/// VoiceOver l'annonce comme une bascule (le trait `isToggle`), avec son état
/// en valeur.
struct ToggleIcon: View {

    let systemImage: String
    let label: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                // Le pendant du point, au-dessus : l'icône reste au centre de
                // la rangée, alignée sur ses voisines.
                Color.clear.frame(width: Self.dot, height: Self.dot)
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(isOn ? Color.sonicAccent : Color.sonicInk2)
                Circle()
                    .fill(isOn ? Color.sonicAccent : .clear)
                    .frame(width: Self.dot, height: Self.dot)
            }
            .frame(minWidth: SonicSpacing.minTarget, minHeight: SonicSpacing.minTarget)
            .contentShape(.rect)
            .animation(.sonicTone, value: isOn)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Activé" : "Désactivé")
        .accessibilityAddTraits(.isToggle)
    }

    private static let dot: CGFloat = 4
}
