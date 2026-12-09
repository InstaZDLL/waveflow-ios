import Foundation

/// La nappe de lumière que la pochette répand sur Now Playing : **une seule**,
/// et jamais l'accent — le disque de lecture reste vert.
///
/// Elle prend le ton d'ensemble de la pochette ramené à une clarté OKLCH
/// fixe, sombre en sombre et pâle en clair, pour que deux pochettes ne
/// changent pas l'équilibre de l'écran. Ces clartés et ces vivacités sont
/// celles d'Android (`Atmosphere.kt`), réglées pour que la seconde encre garde
/// 4,5:1 au cœur de la nappe quelle que soit la teinte (`AtmosphereTests`) :
/// la lisibilité tient à la recette, sans borne à calculer au dessin.
///
/// Foundation seule, à dessein : la recette et sa lisibilité se testent sous
/// Linux. Le dessin est dans `NowPlayingScreen`.
nonisolated enum Atmosphere {

    /// La clarté OKLCH de la nappe en sombre : un ton profond, jamais une
    /// lueur…
    static let darkLightness = 0.34
    /// … et en clair : un lavis.
    static let lightLightness = 0.90

    /// La vivacité au plus : une pochette saturée ne fait pas une nappe
    /// criarde.
    static let darkMaxChroma = 0.10
    static let lightMaxChroma = 0.05

    /// L'opacité de la nappe en son cœur.
    static let coreAlpha = 0.9

    /// La nappe tirée de [dominant], la couleur d'ensemble de la pochette,
    /// pour l'apparence [dark] ; la nappe par défaut de Sonic (`atmosphere`)
    /// quand la pochette n'en donne pas.
    static func pool(dominant: SonicRGB?, dark: Bool) -> SonicRGB {
        guard let dominant else { return SonicPalette.of(dark: dark).atmosphere }
        let color = oklch(of: dominant)
        let lightness = dark ? darkLightness : lightLightness
        let cap = dark ? darkMaxChroma : lightMaxChroma
        let chroma = min(color.c, cap, maxChroma(l: lightness, h: color.h))
        return SonicSeed.oklch(l: lightness, c: chroma, h: color.h)
    }

    /// Les coordonnées OKLCH d'une couleur sRGB : l'inverse de
    /// `SonicSeed.oklch`, avec les matrices d'OKLab (Björn Ottosson,
    /// 2020). La teinte est en degrés, dans `0..<360`.
    static func oklch(of rgb: SonicRGB) -> (l: Double, c: Double, h: Double) {
        func linear(_ v: Double) -> Double {
            v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let r = linear(rgb.red), g = linear(rgb.green), b = linear(rgb.blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let okL = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
        let okA = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let okB = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let hue = atan2(okB, okA) * 180 / .pi
        return (okL, hypot(okA, okB), hue < 0 ? hue + 360 : hue)
    }

    /// La plus forte vivacité que la clarté [l] et la teinte [h] gardent dans
    /// la gamme sRGB.
    ///
    /// `SonicSeed.oklch` ramène dans la gamme canal par canal : au-delà de
    /// cette borne, la couleur obtenue n'aurait plus la clarté demandée, et la
    /// lisibilité promise ne tiendrait plus. Cherchée par dichotomie, en
    /// relisant la couleur rendue : hors de la gamme, elle ne revient pas à
    /// ce qu'on avait demandé.
    static func maxChroma(l: Double, h: Double) -> Double {
        func fits(_ c: Double) -> Bool {
            let back = oklch(of: SonicSeed.oklch(l: l, c: c, h: h))
            return abs(back.l - l) < 1e-4 && abs(back.c - c) < 1e-4
        }
        var low = 0.0, high = 0.4
        for _ in 0..<24 {
            let middle = (low + high) / 2
            if fits(middle) { low = middle } else { high = middle }
        }
        return low
    }
}
