import Foundation
import Testing
@testable import WaveFlow

/// Les jetons de Sonic Editorial tiennent ce que la spec annonce.
///
/// Les contrastes de la spec (`sonic-editorial.md`, waveflow-android) sont
/// donnés au dixième : chacun est recalculé ici depuis les valeurs que l'app
/// affiche, et doit tomber sur le même dixième. Un jeton retouché sans que la
/// spec le soit fait tomber le test.
struct SonicPaletteTests {

    private typealias Pair = (ink: SonicToken, on: SonicToken, announced: Double)

    // MARK: - Contrastes annoncés

    @Test func darkContrastsMatchTheSpec() {
        let pairs: [Pair] = [
            (.ink, .canvas, 17.3),
            (.ink, .floating, 12.0),
            (.ink2, .canvas, 8.7),
            (.ink2, .surface, 7.0),
            (.ink2, .floating, 6.0),
            (.ink3, .canvas, 6.6),
            (.ink3, .surface, 5.3),
            (.accent, .canvas, 9.8),
            (.accent, .surface, 7.9),
            (.onAccent, .accent, 8.6),
        ]
        expectAnnounced(pairs, in: .dark)
    }

    @Test func lightContrastsMatchTheSpec() {
        let pairs: [Pair] = [
            // Annoncé 15,4 ; mesuré 15,347 — le dixième est 15,3. Voir
            // `lightInkOnCanvasIsMeasuredAt15Point35`.
            (.ink, .canvas, 15.3),
            (.ink2, .canvas, 6.9),
            (.ink2, .surface, 6.3),
            (.ink3, .canvas, 5.2),
            (.ink3, .surface, 4.8),
            (.accent, .canvas, 5.1),
            (.accent, .surface, 4.6),
            (.onAccent, .accent, 5.5),
        ]
        expectAnnounced(pairs, in: .light)
    }

    /// La spec écrit « `ink3` ne se pose jamais sur `floating` en sombre
    /// (4,0:1) ». La règle reste ; le chiffre ne correspond pas aux jetons :
    /// mesuré, c'est 4,6:1. Ce test fixe la mesure, pour que l'écart reste
    /// visible jusqu'à ce que la spec soit corrigée.
    @Test func darkInk3OnFloatingIsMeasuredAt4Point6NotTheAnnounced4() {
        let ratio = SonicRGB.contrast(SonicPalette.dark.ink3, SonicPalette.dark.floating)
        #expect(tenths(ratio) == 4.6)
    }

    /// La spec annonce 15,4:1 pour l'encre des titres sur la page claire ; le
    /// calcul donne 15,347, qui s'arrondit à 15,3. Un écart d'arrondi, sans
    /// conséquence sur la règle (le niveau AAA est atteint de loin), mais le
    /// chiffre de la spec est à corriger.
    @Test func lightInkOnCanvasIsMeasuredAt15Point35() {
        let ratio = SonicRGB.contrast(SonicPalette.light.ink, SonicPalette.light.canvas)
        #expect(abs(ratio - 15.347) < 0.001)
    }

    /// Toute encre de texte tient le niveau AA du WCAG (4,5:1) sur la page
    /// et sur une surface de contenu, dans les deux apparences.
    @Test func everyTextInkPassesAAOnCanvasAndSurface() {
        for palette in [SonicPalette.dark, .light] {
            for ink in [SonicToken.ink, .ink2, .ink3, .accent] {
                for ground in [SonicToken.canvas, .surface] {
                    let ratio = SonicRGB.contrast(palette[ink], palette[ground])
                    #expect(ratio >= 4.5, "\(ink) sur \(ground) : \(ratio)")
                }
            }
        }
    }

    // MARK: - Le calcul lui-même

    /// Les bornes du WCAG : 21:1 du noir au blanc, 1:1 d'une couleur à elle-même.
    @Test func contrastSpansOneToTwentyOne() {
        let black = SonicRGB(hex: 0x000000)
        let white = SonicRGB(hex: 0xFFFFFF)
        #expect(abs(SonicRGB.contrast(black, white) - 21) < 1e-9)
        #expect(abs(SonicRGB.contrast(white, black) - 21) < 1e-9)
        #expect(SonicRGB.contrast(SonicPalette.dark.accent, SonicPalette.dark.accent) == 1)
    }

    /// Le libellé blanc d'un balayage, sur son rouge comme sur l'accent.
    @Test func swipeActionsCarryWhiteLabels() {
        let white = SonicRGB(hex: 0xFFFFFF)
        #expect(SonicRGB.contrast(white, SonicPalette.destructiveUnderWhite) >= 4.5)
        #expect(SonicRGB.contrast(white, SonicPalette.light.accent) >= 4.5)
    }

    /// Un voile de 8 % de blanc sur la page sombre : la couleur composée est
    /// celle que l'écran montre, à un octet près par canal.
    @Test func veilComposesOverItsBackground() {
        let composed = SonicPalette.dark.hairline.over(SonicPalette.dark.canvas)
        // 0x0B + (0xFF − 0x0B) × 0,08 = 30,52 → 0x1F ; idem pour les autres canaux.
        #expect(composed.hex == 0x1F2527)
        #expect(composed.alpha == 1)
    }

    /// Le W de la file, dans l'accent, sur une pochette voilée : 3:1 au moins
    /// (WCAG, un signe graphique), de la pochette noire à la blanche en passant
    /// par les couleurs franches.
    @Test func symbolStaysReadableOnAnyVeiledArtwork() {
        let steps = [0, 0.25, 0.5, 0.75, 1]
        for palette in [SonicPalette.dark, .light] {
            let veil = palette.canvas.opacity(SonicPalette.artworkVeil)
            for red in steps {
                for green in steps {
                    for blue in steps {
                        let ground = veil.over(SonicRGB(red: red, green: green, blue: blue))
                        #expect(SonicRGB.contrast(palette.accent, ground) >= 3, "\(red) \(green) \(blue)")
                    }
                }
            }
        }
    }

    @Test func hexRoundTrips() {
        for palette in [SonicPalette.dark, .light] {
            for token in SonicToken.allCases {
                let color = palette[token]
                #expect(SonicRGB(hex: color.hex, alpha: color.alpha) == color)
            }
        }
    }

    // MARK: - Aides

    private func expectAnnounced(_ pairs: [Pair], in palette: SonicPalette) {
        for pair in pairs {
            let ratio = SonicRGB.contrast(palette[pair.ink], palette[pair.on])
            #expect(
                tenths(ratio) == pair.announced,
                "\(pair.ink) sur \(pair.on) : mesuré \(ratio), annoncé \(pair.announced)",
            )
        }
    }

    /// Arrondi au dixième, comme la spec écrit ses rapports.
    private func tenths(_ value: Double) -> Double {
        (value * 10).rounded() / 10
    }
}

/// Les visages de repli — pochette absente, artiste sans image — tirent leur
/// teinte d'un nom, et la même à chaque fois.
struct SonicSeedTests {

    /// Les valeurs de `java.lang.String.hashCode`, connues : « abc » vaut
    /// 96354 dans toute JVM. C'est ce qui garantit qu'Android et iOS donnent
    /// la même teinte au même album.
    @Test func hashMatchesJavaStringHashCode() {
        #expect(SonicSeed.javaHash("") == 0)
        #expect(SonicSeed.javaHash("abc") == 96354)
        #expect(SonicSeed.javaHash("Doughnut") == 1_428_620_322)
        // Débordement : le hachage passe en négatif comme en Java.
        #expect(SonicSeed.javaHash("Blissful Dreams") == -1_573_306_862)
        // Hors du plan de base, Java compte les deux unités UTF-16 du caractère.
        #expect(SonicSeed.javaHash("🎵") == 1_773_305)
    }

    @Test func hueIsAlwaysInZeroToThreeSixty() {
        #expect(SonicSeed.hue("abc") == 234)
        // Un hachage négatif ne donne pas une teinte négative.
        #expect(SonicSeed.hue("Blissful Dreams") == 58)
        #expect(SonicSeed.hue("") == 0)
    }

    /// La teinte d'un nom est figée : une valeur relevée une fois, qui ne doit
    /// pas bouger d'un lancement — ni d'une version — à l'autre.
    @Test func tintIsPinned() {
        #expect(SonicSeed.tint("Doughnut", dark: true).hex == 0x38395C)
        #expect(SonicSeed.tint("Doughnut", dark: false).hex == 0xD2D4F8)
    }

    @Test func sameSeedSameTintDifferentSeedsDiffer() {
        #expect(SonicSeed.tint("Blissful Dreams", dark: true) == SonicSeed.tint("Blissful Dreams", dark: true))
        #expect(SonicSeed.tint("Doughnut", dark: true) != SonicSeed.tint("Blissful Dreams", dark: true))
    }

    /// L'encre des titres se lit sur un fond de repli, quelle que soit la
    /// teinte tirée : c'est sur eux que les initiales d'un artiste s'écrivent.
    @Test func inkReadsOnEveryTint() {
        for hue in 0..<360 {
            let dark = SonicSeed.tint(hue: hue, dark: true)
            let light = SonicSeed.tint(hue: hue, dark: false)
            #expect(SonicRGB.contrast(SonicPalette.dark.ink, dark) >= 4.5, "sombre, teinte \(hue)")
            #expect(SonicRGB.contrast(SonicPalette.light.ink, light) >= 4.5, "clair, teinte \(hue)")
        }
    }

    // MARK: - Initiales

    @Test func initialsTakeTheFirstTwoWords() {
        #expect(SonicSeed.initials("Simon & Garfunkel") == "SG")
        #expect(SonicSeed.initials("NAYEON") == "N")
        #expect(SonicSeed.initials("lenny loops") == "LL")
        #expect(SonicSeed.initials("Jean-Michel Jarre") == "JM")
        #expect(SonicSeed.initials("96 Zeus") == "9Z")
    }

    @Test func initialsSkipWordsThatDoNotStartWithALetter() {
        // « & » n'est pas un mot : « Simon & Garfunkel » ne donne pas « S& ».
        #expect(SonicSeed.initials("& Friends") == "F")
        // Rien qui commence par une lettre : la première lettre du nom.
        #expect(SonicSeed.initials("!!!") == "!")
    }

    @Test func unknownOrBlankArtistIsAQuestionMark() {
        #expect(SonicSeed.initials("Artiste inconnu") == "?")
        #expect(SonicSeed.initials("   ") == "?")
        #expect(SonicSeed.initials("") == "?")
    }
}
