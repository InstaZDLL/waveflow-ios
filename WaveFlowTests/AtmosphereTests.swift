import Foundation
import Testing
@testable import WaveFlow

/// La nappe de la pochette : sa recette, et la lisibilité qu'elle promet.
/// Le pendant d'`AtmosphereTest` côté Android, sur les mêmes constantes.
struct AtmosphereTests {

    /// Sans pochette, la nappe par défaut de Sonic.
    @Test(arguments: [false, true])
    func aMissingArtworkGivesTheDefaultPool(dark: Bool) {
        #expect(Atmosphere.pool(dominant: nil, dark: dark) == SonicPalette.of(dark: dark).atmosphere)
    }

    /// La promesse de la spec : la seconde encre garde 4,5:1 au cœur de la
    /// nappe, là où le titre peut passer — quelle que soit la teinte, et pour
    /// la pochette la plus vive comme pour la plus terne.
    @Test(arguments: [false, true])
    func secondInkStaysReadableAtTheCoreOfEveryPool(dark: Bool) {
        let palette = SonicPalette.of(dark: dark)
        for hue in stride(from: 0, to: 360, by: 3) {
            for chroma in [0.02, 0.15, 0.37] {
                let dominant = SonicSeed.oklch(l: 0.6, c: chroma, h: Double(hue))
                let pool = Atmosphere.pool(dominant: dominant, dark: dark)
                let core = pool.opacity(Atmosphere.coreAlpha).over(palette.canvas)
                #expect(
                    SonicRGB.contrast(palette.ink2, core) >= 4.5,
                    "teinte \(hue), vivacité \(chroma)",
                )
            }
        }
    }

    /// Deux pochettes de même teinte, l'une sombre, l'autre éclatante, font la
    /// même nappe : la clarté est celle de l'apparence, pas de la pochette.
    @Test(arguments: [false, true])
    func thePoolLightnessIsFixedByTheAppearance(dark: Bool) {
        let deep = Atmosphere.pool(dominant: SonicRGB(hex: 0x3A0A0A), dark: dark)
        let bright = Atmosphere.pool(dominant: SonicRGB(hex: 0xFF6A6A), dark: dark)
        let expected = dark ? Atmosphere.darkLightness : Atmosphere.lightLightness

        #expect(abs(Atmosphere.oklch(of: deep).l - expected) < 0.005)
        #expect(abs(Atmosphere.oklch(of: bright).l - expected) < 0.005)
    }

    /// … et la nappe la tient pour toute teinte, y compris là où la gamme
    /// sRGB n'a pas la vivacité du plafond — un cyan ou un jaune profonds en
    /// sombre : la vivacité cède, la clarté reste.
    @Test(arguments: [false, true])
    func thePoolStaysInGamutAtItsLightnessForEveryHue(dark: Bool) {
        let expected = dark ? Atmosphere.darkLightness : Atmosphere.lightLightness
        for hue in stride(from: 0, to: 360, by: 5) {
            let vivid = SonicSeed.oklch(l: 0.65, c: 0.3, h: Double(hue))
            let pool = Atmosphere.oklch(of: Atmosphere.pool(dominant: vivid, dark: dark))
            #expect(abs(pool.l - expected) < 0.002, "teinte \(hue)")
        }
    }

    /// Une pochette criarde ne fait pas une nappe criarde.
    @Test(arguments: [false, true])
    func thePoolChromaIsCapped(dark: Bool) {
        let pool = Atmosphere.pool(dominant: SonicRGB(hex: 0x00FF40), dark: dark)
        let cap = dark ? Atmosphere.darkMaxChroma : Atmosphere.lightMaxChroma

        #expect(Atmosphere.oklch(of: pool).c <= cap + 0.002)
    }

    /// La nappe garde la teinte de la pochette : un bleu fait une nappe bleue.
    @Test func thePoolKeepsTheArtworkHue() {
        let blue = SonicSeed.oklch(l: 0.55, c: 0.15, h: 250)
        let pool = Atmosphere.pool(dominant: blue, dark: true)

        #expect(abs(Atmosphere.oklch(of: pool).h - 250) < 1)
    }

    /// `oklch(of:)` est l'inverse de `SonicSeed.oklch` dans la gamme.
    @Test func oklchRoundTrips() {
        let color = Atmosphere.oklch(of: SonicSeed.oklch(l: 0.62, c: 0.09, h: 147))

        #expect(abs(color.l - 0.62) < 1e-4)
        #expect(abs(color.c - 0.09) < 1e-4)
        #expect(abs(color.h - 147) < 0.01)
    }

    /// La borne de vivacité est celle de la gamme : à la clarté du sombre,
    /// un jaune n'en a presque pas, un bleu beaucoup plus. Juste en deçà, la
    /// couleur rendue est celle qu'on demande ; juste au-delà, elle ne l'est
    /// plus.
    @Test(arguments: [90.0, 145.0, 265.0])
    func maxChromaIsTheGamutBoundary(hue: Double) {
        let l = Atmosphere.darkLightness
        let bound = Atmosphere.maxChroma(l: l, h: hue)
        let inside = Atmosphere.oklch(of: SonicSeed.oklch(l: l, c: bound * 0.98, h: hue))
        let outside = Atmosphere.oklch(of: SonicSeed.oklch(l: l, c: bound * 1.1, h: hue))

        #expect(bound > 0)
        #expect(abs(inside.c - bound * 0.98) < 1e-3)
        #expect(abs(outside.c - bound * 1.1) > 1e-3 || abs(outside.l - l) > 1e-3)
    }
}
