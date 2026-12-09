import Testing
import UIKit
@testable import WaveFlow

/// Ce que le système lit de Sonic sans passer par l'app.
///
/// Exige UIKit et l'app hôte (son catalogue compilé) : exclu du harnais Linux.
struct SonicThemeTests {

    /// L'accent global d'iOS (`AccentColor` dans l'asset catalog, que le
    /// système lit pour ce qu'il dessine sans l'app) est l'accent de Sonic,
    /// dans les deux apparences. Le catalog n'est pas la source : il doit
    /// suivre ces jetons, et c'est ce test qui le dit quand il ne les suit plus.
    ///
    /// La couleur est lue dans le catalogue **compilé** de l'app hôte, comme
    /// le système la lit — pas dans le `Contents.json` du dépôt : depuis le
    /// simulateur, l'arborescence source peut se trouver derrière une
    /// autorisation macOS (un dépôt rangé dans `~/Documents`), et le test
    /// restait alors suspendu à une invite que personne ne voyait.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func assetCatalogAccentMatchesTheTokens(style: UIUserInterfaceStyle) throws {
        let accent = try #require(UIColor(named: "AccentColor", in: .main, compatibleWith: nil))
        let resolved = accent.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        let expected = SonicPalette.of(dark: style == .dark).accent.hex
        #expect(hex(resolved) == expected, "\(style == .dark ? "sombre" : "clair")")
    }

    /// Une couleur en `0xRRGGBB`, ses composantes sRGB arrondies à l'octet.
    private func hex(_ color: UIColor) -> UInt32? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return byte(red) << 16 | byte(green) << 8 | byte(blue)
    }
}
