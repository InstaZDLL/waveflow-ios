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
        try expectCatalog("AccentColor", matches: .accent, style: style)
    }

    /// Le fond de l'écran de lancement est la toile de Sonic : sinon la couleur
    /// sauterait à l'ouverture de l'app.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func launchCanvasMatchesTheTokens(style: UIUserInterfaceStyle) throws {
        try expectCatalog("LaunchCanvas", matches: .canvas, style: style)
    }

    private func expectCatalog(_ name: String, matches token: SonicToken, style: UIUserInterfaceStyle) throws {
        let color = try #require(UIColor(named: name, in: .main, compatibleWith: nil))
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        let expected = SonicPalette.of(dark: style == .dark)[token]
        let measured = try #require(rgba(resolved))
        let appearance = style == .dark ? "sombre" : "clair"
        #expect(measured.hex == expected.hex, "\(appearance)")
        // L'opacité aussi : une couleur du catalogue à moitié transparent
        // aurait la bonne teinte et ne serait plus le jeton.
        #expect(abs(measured.alpha - expected.alpha) < 0.5 / 255, "\(appearance)")
    }

    /// Une couleur en `0xRRGGBB`, ses composantes sRGB arrondies à l'octet,
    /// et son opacité.
    private func rgba(_ color: UIColor) -> (hex: UInt32, alpha: Double)? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func byte(_ value: CGFloat) -> UInt32 { UInt32((value * 255).rounded()) }
        return (byte(red) << 16 | byte(green) << 8 | byte(blue), Double(alpha))
    }
}
