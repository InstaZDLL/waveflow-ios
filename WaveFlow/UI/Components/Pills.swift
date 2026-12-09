import SwiftUI

/// Une action secondaire à étiquette, sur la `surface` : « Tout voir »,
/// « Aléatoire », une pastille qui dit un réglage actif. Choisie, elle prend
/// l'accent.
///
/// Dessinée à 40 pt de haut, elle répond sur toute la cible minimale (44 pt).
///
/// - Parameter isSelected: l'état d'une **bascule**, annoncé comme celui de
///   `ToggleIcon` (« Activé » / « Désactivé ») ; `nil` pour un simple bouton,
///   qui n'annonce alors aucun état à VoiceOver.
struct SonicPill: View {

    let title: String
    var systemImage: String?
    var isSelected: Bool?
    let action: () -> Void

    var body: some View {
        let ink = isSelected == true ? Color.sonicAccent : Color.sonicInk2
        Button(action: action) {
            PillLabel(title: title, systemImage: systemImage)
                .foregroundStyle(ink)
                .background(Color.sonicSurface, in: .capsule)
                .frame(minHeight: SonicSpacing.minTarget)
                .contentShape(.capsule)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityAddTraits(isSelected == nil ? [] : .isToggle)
        .accessibilityValue(isSelected.map { $0 ? "Activé" : "Désactivé" } ?? "")
    }
}

/// L'action principale d'une page, pleine d'accent : « Lire ». Les autres
/// actions de la page sont des [SonicPill] tonales.
///
/// L'encre est `onAccent` : blanche en clair (5,5:1), presque noire en sombre
/// (8,6:1) — le blanc sur l'accent vif du sombre ne tiendrait pas (1,9:1).
struct PrimaryPill: View {

    let title: String
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PillLabel(title: title, systemImage: systemImage, minHeight: SonicSpacing.minTarget)
                .foregroundStyle(Color.sonicOnAccent)
                .background(Color.sonicAccent, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(PressScaleButtonStyle())
    }
}

/// L'icône et l'étiquette d'une pilule, à sa hauteur et dans ses marges.
private struct PillLabel: View {

    let title: String
    let systemImage: String?
    var minHeight: CGFloat = 40

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            Text(title)
                .sonicFont(.trackTitle)
                // Une étiquette trop longue finit par « … » plutôt que de
                // tomber au dernier mot entier et sembler complète ; aux
                // tailles d'accessibilité, elle passe à la ligne.
                .sonicLineLimit()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .frame(minHeight: minHeight)
    }
}
