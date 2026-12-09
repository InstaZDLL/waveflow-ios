import CoreText
import SwiftUI

/// Les rôles de texte de Sonic Editorial : **DM Sans seule**, Playfair Display
/// italique pour le seul salut de l'accueil.
///
/// Les tailles sont celles de la spec, en points pour des sp. Chaque rôle est
/// **indexé sur un style de texte du système** (`relativeTo`) : il grandit et
/// rétrécit avec Dynamic Type selon la courbe de ce style, jusqu'aux tailles
/// d'accessibilité. Le style choisi est celui dont la taille par défaut est la
/// plus proche, pour que la courbe soit celle qu'aurait le texte du système à
/// cette place.
nonisolated enum SonicTextRole: CaseIterable, Sendable {
    /// « Bibliothèque », le nom d'un album : 32, 640, −0,03 em.
    case screenTitle
    /// Le titre du lecteur, la reprise de l'accueil : 26, 620, −0,025 em.
    case feature
    /// « Ajouts récents » : 20, 600, −0,015 em.
    case section
    /// Une ligne de liste : 16, 560.
    case trackTitle
    /// Le titre du mini-lecteur : 15, 560.
    case compactTitle
    /// L'artiste, la seconde ligne : 14, 480.
    case body
    /// Durées, compteurs : 13, 500, chiffres tabulaires demandés — que le
    /// DM Sans embarqué n'a pas (voir `SonicFonts.dmSans`).
    case smallMeta
    /// « EN LECTURE » : 12, 620, +0,06 em, en capitales.
    case label
    /// Le salut de l'accueil, en Playfair Display italique : 30, 400,
    /// −0,01 em. La seule ligne éditoriale de l'application.
    case greeting

    var size: CGFloat {
        switch self {
        case .screenTitle: 32
        case .feature: 26
        case .section: 20
        case .trackTitle: 16
        case .compactTitle: 15
        case .body: 14
        case .smallMeta: 13
        case .label: 12
        case .greeting: 30
        }
    }

    /// La graisse sur l'axe `wght` (100 à 1000) : les graisses fines de la
    /// spec — 480, 560, 620 — n'existent que par l'axe de la police variable.
    var weight: CGFloat {
        switch self {
        case .screenTitle: 640
        case .feature: 620
        case .section: 600
        case .trackTitle, .compactTitle: 560
        case .body: 480
        case .smallMeta: 500
        case .label: 620
        case .greeting: 400
        }
    }

    /// L'interlettrage, en em.
    var tracking: CGFloat {
        switch self {
        case .screenTitle: -0.03
        case .feature: -0.025
        case .section: -0.015
        case .label: 0.06
        case .greeting: -0.01
        case .trackTitle, .compactTitle, .body, .smallMeta: 0
        }
    }

    /// Le style système dont le rôle suit la courbe Dynamic Type.
    var textStyle: Font.TextStyle {
        switch self {
        case .screenTitle: .largeTitle   // 34
        case .feature, .greeting: .title // 28
        case .section: .title3           // 20
        case .trackTitle: .callout        // 16
        case .compactTitle: .subheadline  // 15
        case .body: .subheadline          // 15
        case .smallMeta: .footnote        // 13
        case .label: .caption             // 12
        }
    }

    var usesTabularDigits: Bool { self == .smallMeta }

    var isUppercased: Bool { self == .label }
}

/// Fabrique les polices de Sonic.
///
/// SwiftUI n'expose pas les axes d'une police variable : `Font.custom` donne
/// l'instance par défaut (DM Sans 9 pt, graisse 400), et `.weight(_:)` ne
/// connaît que les neuf graisses nommées. Les axes passent donc par CoreText
/// (`kCTFontVariationAttribute`), et la police par `Font(CTFont)`.
/// `SonicTypographyTests` vérifie que la police obtenue porte bien les axes
/// demandés — et qu'elle est DM Sans, pas un repli silencieux du système.
nonisolated enum SonicFonts {

    /// Le nom PostScript de l'instance par défaut de DM Sans variable
    /// (`DMSans[opsz,wght].ttf`, déclarée dans `UIAppFonts`).
    static let dmSans = "DMSans-9ptRegular"

    /// Playfair Display italique, son instance régulière.
    static let playfairItalic = "PlayfairDisplay-Italic"

    /// Les axes, par leur étiquette OpenType lue comme un entier.
    static let weightAxis = 0x7767_6874 // 'wght'
    static let opticalSizeAxis = 0x6F70_737A // 'opsz'

    /// La plage de taille optique de DM Sans.
    static let opticalSizeRange: ClosedRange<CGFloat> = 9...40

    /// Ce que « Texte en gras » (Réglages ▸ Accessibilité) ajoute à la graisse :
    /// le système passe son régulier (400) à son demi-gras (600). Une police
    /// embarquée ne le fait pas seule.
    static let boldTextIncrement: CGFloat = 200

    /// DM Sans à [size] points, graisse [weight] sur l'axe, taille optique
    /// réglée sur la taille affichée — ce que le navigateur fait seul sur le
    /// bureau (`font-optical-sizing: auto`), et qu'iOS ne fait pas pour une
    /// police embarquée.
    static func dmSans(size: CGFloat, weight: CGFloat, tabularDigits: Bool = false) -> CTFont {
        let opsz = min(max(size, opticalSizeRange.lowerBound), opticalSizeRange.upperBound)
        var attributes: [CFString: Any] = [
            kCTFontNameAttribute: dmSans,
            kCTFontVariationAttribute: [weightAxis: weight, opticalSizeAxis: opsz],
        ]
        // `tnum`, comme Android (`Type.kt`) : sans effet aujourd'hui, le DM
        // Sans variable n'a pas cette fonction et CoreText l'ignore en
        // silence (`SonicTypographyTests` le fige). Gardé pour qu'une police
        // qui la porterait la donne sans toucher au code.
        if tabularDigits {
            attributes[kCTFontFeatureSettingsAttribute] = [[
                kCTFontOpenTypeFeatureTag: "tnum",
                kCTFontOpenTypeFeatureValue: 1,
            ]]
        }
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    /// Playfair Display italique à [size] points, graisse [weight].
    static func playfairItalic(size: CGFloat, weight: CGFloat) -> CTFont {
        let attributes: [CFString: Any] = [
            kCTFontNameAttribute: playfairItalic,
            kCTFontVariationAttribute: [weightAxis: weight],
        ]
        let descriptor = CTFontDescriptorCreateWithAttributes(attributes as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    /// La police d'un rôle à une taille déjà mise à l'échelle.
    static func font(for role: SonicTextRole, size: CGFloat, boldText: Bool) -> CTFont {
        let weight = min(role.weight + (boldText ? boldTextIncrement : 0), 1000)
        return role == .greeting
            ? playfairItalic(size: size, weight: min(weight, 900))
            : dmSans(size: size, weight: weight, tabularDigits: role.usesTabularDigits)
    }
}

/// Applique un rôle de texte : la police à la taille Dynamic Type du moment,
/// l'interlettrage proportionnel, les capitales de l'étiquette.
private struct SonicFontModifier: ViewModifier {

    let role: SonicTextRole

    /// La taille du rôle, mise à l'échelle par Dynamic Type selon la courbe de
    /// son style système. `@ScaledMetric` relit la préférence quand elle
    /// change, et la vue se redessine.
    @ScaledMetric private var size: CGFloat

    @Environment(\.legibilityWeight) private var legibilityWeight

    init(role: SonicTextRole) {
        self.role = role
        _size = ScaledMetric(wrappedValue: role.size, relativeTo: role.textStyle)
    }

    func body(content: Content) -> some View {
        content
            .font(Font(SonicFonts.font(for: role, size: size, boldText: legibilityWeight == .bold)))
            .tracking(role.tracking * size)
            // L'étiquette s'écrit en capitales à l'affichage seulement : le
            // texte reste en casse normale, et VoiceOver lit un mot, pas un
            // sigle.
            .textCase(role.isUppercased ? .uppercase : nil)
    }
}

/// Le nombre de lignes d'un texte qui tient sur une ligne à la taille par
/// défaut : une seule, comme sur Android, sauf aux tailles d'accessibilité de
/// Dynamic Type, où iOS veut qu'un libellé passe à la ligne plutôt que de
/// se couper au bout de trois lettres.
private struct SonicLineLimitModifier: ViewModifier {

    let lines: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content.lineLimit(dynamicTypeSize.isAccessibilitySize ? lines * 3 : lines)
    }
}

extension View {

    /// `lineLimit(lines)`, relâché aux tailles d'accessibilité.
    func sonicLineLimit(_ lines: Int = 1) -> some View {
        modifier(SonicLineLimitModifier(lines: lines))
    }

    /// Le rôle de texte de Sonic : `Text("Ajouts récents").sonicFont(.section)`.
    func sonicFont(_ role: SonicTextRole) -> some View {
        modifier(SonicFontModifier(role: role))
    }
}
