import CoreText
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import WaveFlow

/// Les polices de Sonic sont chargées, et portent les axes que la spec
/// demande.
///
/// Ces tests exigent CoreText et l'app hôte (qui déclare `UIAppFonts`) : ils
/// sont exclus du harnais Linux. Une police introuvable ne fait pas d'erreur —
/// CoreText rend en silence une police du système à la place —, d'où la
/// vérification du nom de famille.
struct SonicTypographyTests {

    @Test func dmSansIsBundledAndRegistered() {
        let font = SonicFonts.dmSans(size: 16, weight: 560)
        #expect(CTFontCopyFamilyName(font) as String == "DM Sans")
    }

    @Test func playfairItalicIsBundledAndRegistered() {
        let font = SonicFonts.playfairItalic(size: 30, weight: 400)
        #expect(CTFontCopyFamilyName(font) as String == "Playfair Display")
        #expect(CTFontGetSymbolicTraits(font).contains(.traitItalic))
    }

    /// Les graisses de la spec sont posées sur l'axe, y compris celles qui
    /// n'ont pas d'instance nommée (560, 620, 640).
    @Test func eachRoleGetsItsWeightOnTheAxis() throws {
        for role in SonicTextRole.allCases {
            let font = SonicFonts.font(for: role, size: role.size, boldText: false)
            #expect(try axis(SonicFonts.weightAxis, of: font) == role.weight, "\(role)")
        }
    }

    /// La taille optique suit la taille affichée, bornée à la plage de la
    /// police (9 à 40) : un titre agrandi par Dynamic Type ne la dépasse pas.
    @Test func opticalSizeFollowsTheDisplayedSize() throws {
        func opsz(_ size: CGFloat) throws -> CGFloat {
            try axis(SonicFonts.opticalSizeAxis, of: SonicFonts.dmSans(size: size, weight: 480))
        }
        #expect(try opsz(5) == 9)
        #expect(try opsz(14) == 14)
        #expect(try opsz(32) == 32)
        #expect(try opsz(53) == 40)
    }

    /// Playfair porte lui aussi sa graisse sur l'axe : « Texte en gras »
    /// passe le salut de 400 à 600. Le seul rôle à 400 ne prouve rien seul —
    /// c'est le défaut de l'axe, qu'une police sans variation donne aussi.
    @Test func greetingTakesBoldTextOnTheAxis() throws {
        let font = SonicFonts.font(for: .greeting, size: 30, boldText: true)
        #expect(CTFontCopyFamilyName(font) as String == "Playfair Display")
        #expect(try axis(SonicFonts.weightAxis, of: font) == 600)
    }

    /// « Texte en gras » épaissit le texte de Sonic comme celui du système.
    @Test func boldTextAddsWeight() throws {
        let font = SonicFonts.font(for: .body, size: 14, boldText: true)
        #expect(try axis(SonicFonts.weightAxis, of: font) == 680)
    }

    /// L'OFL veut le texte de la licence dans chaque copie distribuée de la
    /// police : il voyage dans le bundle, à côté d'elle, avec son copyright.
    @Test(arguments: [
        ("OFL-DMSans", "Copyright 2014 The DM Sans Project Authors"),
        ("OFL-PlayfairDisplay", "Copyright 2017 The Playfair Display Project Authors"),
    ])
    func fontLicenceShipsInTheBundle(resource: String, copyright: String) throws {
        let url = try #require(Bundle.main.url(forResource: resource, withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.hasPrefix(copyright))
        #expect(text.contains("SIL OPEN FONT LICENSE Version 1.1"))
        // Le texte entier, pas son seul titre : sa dernière clause y est.
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines)
            .hasSuffix("OTHER DEALINGS IN THE FONT SOFTWARE."))
    }

    /// La spec veut des chiffres tabulaires pour les durées et compteurs, et
    /// `smallMeta` les demande (`tnum`) — mais le DM Sans variable embarqué,
    /// le même fichier qu'Android, n'a pas cette fonction OpenType
    /// (`CTFontCopyFeatures` ne la liste pas, ni aucun jeu stylistique à
    /// chasse fixe). CoreText ignore la demande sans rien dire, comme
    /// Compose.
    ///
    /// Ce test fige le constat pour que la doc reste vraie : s'il tombe, la
    /// police a gagné `tnum` — inverser alors l'attente, et retirer l'écart
    /// de `docs/design/sonic-editorial-ios.md`. La mesure est celle d'une
    /// ligne composée et non l'avance du glyphe lu dans la table `cmap` :
    /// `tnum` est une substitution que seule la mise en forme applique.
    @Test func bundledDMSansHasNoTabularDigits() {
        func width(_ font: CTFont, _ text: String) -> Double {
            let attributed = NSAttributedString(
                string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font],
            )
            return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil)
        }
        let smallMeta = SonicFonts.font(for: .smallMeta, size: 13, boldText: false)
        #expect(CTFontCopyFamilyName(smallMeta) as String == "DM Sans")
        #expect(width(smallMeta, "1111") < width(smallMeta, "0000") * 0.6)
    }

    /// `.monospacedDigit()` de SwiftUI ne fait que **demander** `tnum` : sur
    /// le DM Sans embarqué, il ne change rien, et « 1111 » reste à peine plus
    /// large que la moitié de « 0000 ». D'où [SonicCounter]. Mesuré sur la
    /// vue SwiftUI elle-même, telle qu'un écran la poserait.
    @Test func monospacedDigitLeavesDMSansDigitsProportional() {
        let font = Font(SonicFonts.font(for: .smallMeta, size: 13, boldText: false))
        let ones = width(of: Text("1111").font(font).monospacedDigit())
        let zeros = width(of: Text("0000").font(font).monospacedDigit())
        #expect(ones < zeros * 0.6)
    }

    /// Le compteur de Sonic pose chaque chiffre dans la même cellule : deux
    /// durées de même forme ont la même largeur, quels que soient leurs
    /// chiffres — un temps qui défile ne fait plus bouger ce qui le suit.
    @Test(arguments: [("1:11", "0:00"), ("11:11", "48:08"), ("\u{2212}1:11", "\u{2212}0:00")])
    func counterDigitsShareOneWidth(narrow: String, wide: String) {
        let narrowWidth = width(of: SonicCounter(narrow))
        #expect(narrowWidth > 0)
        #expect(abs(narrowWidth - width(of: SonicCounter(wide))) < 0.01)
    }

    /// La cellule est celle du chiffre le plus large : aucun ne déborde de la
    /// sienne, et le « 1 » n'impose pas sa maigreur aux autres.
    ///
    /// Mesuré par CoreText, comme la cellule : SwiftUI arrondit ses tailles
    /// au pixel, et l'écart d'arrondi dépasserait la tolérance.
    @Test func digitCellIsTheWidestDigit() {
        let font = SonicFonts.font(for: .smallMeta, size: 13, boldText: false)
        let cell = SonicFonts.digitCell(of: font)
        let widths = (0...9).map { digit in
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "\(digit)",
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font],
            ))
            return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        }
        #expect(abs(cell - (widths.max() ?? 0)) < 0.01)
        #expect(cell > (widths.min() ?? 0) + 1)
    }

    /// La largeur que SwiftUI donne à [view], sans contrainte.
    private func width(of view: some View) -> CGFloat {
        UIHostingController(rootView: view.fixedSize())
            .sizeThatFits(in: CGSize(width: 1000, height: 1000))
            .width
    }

    /// La valeur de l'axe [tag] dans [font].
    ///
    /// `CTFontCopyVariation` **omet** un axe posé sur sa valeur par défaut :
    /// Playfair à 400 (son défaut) rend `[:]`, à 600 il rend `[wght: 600]`.
    /// Un axe absent vaut donc son défaut, lu dans la description des axes —
    /// à condition que la police porte bien cet axe.
    private func axis(_ tag: Int, of font: CTFont) throws -> CGFloat {
        if let value = (CTFontCopyVariation(font) as? [Int: CGFloat])?[tag] { return value }
        let axes = try #require(CTFontCopyVariationAxes(font) as? [[String: Any]])
        let described = try #require(
            axes.first { ($0[kCTFontVariationAxisIdentifierKey as String] as? Int) == tag },
            "la police n'a pas l'axe \(tag)",
        )
        return try #require(described[kCTFontVariationAxisDefaultValueKey as String] as? CGFloat)
    }
}
