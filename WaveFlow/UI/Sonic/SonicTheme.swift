import SwiftUI
import UIKit

// La couche SwiftUI des jetons de Sonic Editorial : `SonicPalette.swift` tient
// les valeurs (et leurs tests), ce fichier les habille en `Color` et en
// `Animation`.
//
// Liquid Glass sert la navigation, il ne définit pas le contenu : barre
// d'onglets, barres de navigation, menus, sheets et popovers restent les
// composants natifs d'iOS 26, avec leur verre. Rien ici ne recrée ce verre ;
// les jetons habillent le contenu — pages, listes, pochettes, lecteur.

// MARK: - Couleurs

nonisolated extension Color {

    static let sonicCanvas = sonic(.canvas)
    static let sonicRaised = sonic(.raised)
    static let sonicSurface = sonic(.surface)
    static let sonicFloating = sonic(.floating)
    static let sonicInk = sonic(.ink)
    static let sonicInk2 = sonic(.ink2)
    static let sonicInk3 = sonic(.ink3)
    static let sonicAccent = sonic(.accent)
    static let sonicOnAccent = sonic(.onAccent)
    static let sonicHairline = sonic(.hairline)
    static let sonicAtmosphere = sonic(.atmosphere)

    /// L'accent qui porte une encre **blanche**, dans les deux apparences :
    /// celui du clair (5,5:1). Pour les rares contrôles natifs qui écrivent
    /// leur libellé en blanc sur la teinte qu'on leur donne, quelle que soit
    /// l'apparence — les actions de balayage d'une ligne. L'accent du sombre
    /// n'y donnerait que 1,9:1.
    static let sonicAccentUnderWhite = Color(uiColor: SonicPalette.light.accent.uiColor)

    /// Le rouge d'une action de balayage qui retire sans pouvoir porter
    /// `role: .destructive`. Plus sombre que celui du système, sur lequel le
    /// libellé blanc ne tient pas 4,5:1.
    static let sonicDestructiveUnderWhite = Color(uiColor: SonicPalette.destructiveUnderWhite.uiColor)

    /// Un jeton, résolu à l'apparence du moment.
    ///
    /// `UIColor(dynamicProvider:)` plutôt qu'un `Color` par apparence : la
    /// couleur se résout aux traits de la vue qui la peint, au moment où elle
    /// la peint. Elle suit donc le thème des réglages, posé sur les fenêtres
    /// (`ThemeChoice.applyToWindows`), jusque dans ce qu'elles présentent —
    /// lecteur plein écran, sheets —, et change d'apparence sans reconstruire
    /// la vue.
    static func sonic(_ token: SonicToken) -> Color {
        Color(uiColor: UIColor { traits in
            SonicPalette.of(dark: traits.userInterfaceStyle == .dark)[token].uiColor
        })
    }

    /// Un voile ([token] à [opacity]) vu sur la page, rendu opaque : ce que
    /// l'écran montrerait, sans transparence. Sert sous « Réduire la
    /// transparence ».
    static func sonicVeil(_ token: SonicToken, opacity: Double) -> Color {
        Color(uiColor: UIColor { traits in
            let palette = SonicPalette.of(dark: traits.userInterfaceStyle == .dark)
            return palette[token].opacity(opacity).over(palette.canvas).uiColor
        })
    }
}

nonisolated extension SonicRGB {
    var uiColor: UIColor {
        UIColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}

// MARK: - Mouvement

nonisolated extension Animation {

    /// La courbe unique de WaveFlow, sur une durée.
    static func sonic(duration: TimeInterval) -> Animation {
        let c = SonicMotion.curve
        return .timingCurve(c.x1, c.y1, c.x2, c.y2, duration: duration)
    }

    /// Un ton, une couleur (180 ms) : un fondu, gardé sous « Réduire les
    /// animations ».
    static let sonicTone = sonic(duration: SonicMotion.tone)

    /// Une lumière qui s'allume (900 ms) : un fondu, gardé lui aussi.
    static let sonicLight = sonic(duration: SonicMotion.light)

    /// Une forme ou une position (320 ms) — `nil` sous « Réduire les
    /// animations » : l'élément saute à sa place. À passer à
    /// `withAnimation` / `.animation(_:value:)`, qui acceptent `nil`.
    static func sonicShape(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : sonic(duration: SonicMotion.shape)
    }
}

// MARK: - Habillage

extension View {

    /// Le thème de Sonic, posé une fois à la racine : l'accent de Sonic comme
    /// teinte, ce que les contrôles natifs — barres, onglets, alertes —
    /// allument.
    func sonicTheme() -> some View {
        tint(.sonicAccent)
    }

    /// Une page de Sonic, posée sur le contenu de chaque écran (sous sa
    /// `NavigationStack`, avant ses `.toolbar`).
    ///
    /// - La toile (`canvas`) derrière le contenu, à la place du blanc ou du
    ///   noir du système. Les listes et grilles qui défilent laissent voir la
    ///   toile au lieu de peindre leur propre fond — mais pas les lignes d'une
    ///   liste : voir [sonicRow].
    /// - Les trois niveaux hiérarchiques d'iOS pointés sur les encres de
    ///   Sonic : un `.foregroundStyle(.secondary)` déjà écrit dans un écran
    ///   prend `ink2`, un `.tertiary` prend `ink3`, sans toucher à l'écran.
    ///
    /// Pas à la racine : les boutons natifs d'une barre de navigation lisent
    /// eux aussi ce style, et passaient de l'accent à l'encre (vu sur le
    /// simulateur). Posée sur le contenu, la page n'atteint pas les `.toolbar`
    /// écrits après elle, ni les sheets, qui gardent leurs couleurs natives.
    /// Pour la même raison, un `Form` prend [sonicFormPage].
    func sonicPage() -> some View {
        foregroundStyle(Color.sonicInk, Color.sonicInk2, Color.sonicInk3)
            .sonicCanvas()
    }

    /// Une page de Sonic dont le contenu est un `Form` : la toile, **sans**
    /// les encres.
    ///
    /// Les boutons d'un `Form` lisent le style de premier plan comme ceux
    /// d'une barre : sous [sonicPage], « Se connecter » perdait l'accent et
    /// « Se déconnecter » (`.destructive`) son rouge, tous deux passés à
    /// l'encre (vu sur le simulateur, page `form` de la galerie). Un
    /// formulaire n'est fait que de contrôles natifs : il garde leurs
    /// couleurs, la teinte de [sonicTheme] comprise.
    func sonicFormPage() -> some View {
        sonicCanvas()
    }

    /// La toile derrière le contenu, à la place du fond du système.
    private func sonicCanvas() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.sonicCanvas)
    }

    /// Une ligne de liste posée sur la toile.
    ///
    /// Une `List` en `.plain` peint chaque ligne du fond du système, par-dessus
    /// la toile de [sonicPage], et `listRowBackground` ne se transmet pas
    /// depuis la liste (essayé) : il se pose sur chaque ligne. Le séparateur
    /// prend le filet de Sonic (`hairline`).
    func sonicRow() -> some View {
        listRowBackground(Color.clear)
            .listRowSeparatorTint(Color.sonicHairline)
    }

    /// Le bouton plein natif (`.borderedProminent`), son libellé à l'encre
    /// de l'accent. Le système l'écrit en blanc quelle que soit la teinte :
    /// sur l'accent vif du sombre, cela ne donnerait que 1,9:1 ; `onAccent`
    /// tient 8,6:1 en sombre et 5,5:1 en clair.
    func sonicProminentButton() -> some View {
        buttonStyle(.borderedProminent)
            .foregroundStyle(Color.sonicOnAccent)
    }
}
