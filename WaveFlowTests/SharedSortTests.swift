import Foundation
import Testing
@testable import WaveFlow

/// Les deux comparaisons du bureau, sur ses propres cas : ceux de
/// `collation/tests.rs`, puis ceux de la règle U8. Portage de `TriCommunTest`
/// (Android).
///
/// Les clés canoniques se comparent par leurs octets : `==` sur `String` tient
/// pour égaux deux textes qui ne diffèrent que par leur composition.
struct SharedSortTests {

    private func byTitle(_ texts: String...) -> [String] { texts.sortedByKey(TitleKey.init) }

    private func byName(_ names: String?...) -> [String?] { names.sortedByKey { $0.map(NameKey.init) } }

    // MARK: - Titres

    @Test func filesAnAccentedInitialUnderItsLetter() {
        #expect(byTitle("Zoé", "Émilie", "eric", "Alain", "Ödland", "Oasis")
            == ["Alain", "Émilie", "eric", "Oasis", "Ödland", "Zoé"])
    }

    @Test func foldsTheLettersOutsideTheTable() {
        #expect(byTitle("Zeta", "Řeka", "Rosa", "Ştefan", "Łódź", "Lima", "Sara")
            == ["Lima", "Łódź", "Řeka", "Rosa", "Sara", "Ştefan", "Zeta"])
        // Ce que NFD laisse entier : ø vient d'une table, đ, ħ, ı et ŧ de l'autre.
        #expect(byTitle("ŧb", "øb", "ıb", "ħb", "đb", "tc", "oc", "ic", "hc", "dc", "ta", "oa", "ia", "ha", "da")
            == ["da", "đb", "dc", "ha", "ħb", "hc", "ia", "ıb", "ic", "oa", "øb", "oc", "ta", "ŧb", "tc"])
    }

    @Test func breaksAFoldTieByAccentThenByRawText() {
        #expect(TitleKey("Eric") < TitleKey("Éric"))
        // L'accent compte avant la casse, puis la capitale passe devant.
        #expect(TitleKey("eric") < TitleKey("Éric"))
        #expect(TitleKey("è") < TitleKey("É"))
        #expect(TitleKey("Eric") < TitleKey("eric"))
        #expect(TitleKey("Éric") == TitleKey("Éric"))
        // Deux écritures du même « É » : égales pour Swift, pas pour l'ordre.
        #expect(TitleKey("E\u{301}ric") != TitleKey("\u{C9}ric"))
        #expect(byTitle("Erin", "E\u{301}ric") == ["E\u{301}ric", "Erin"])
    }

    @Test func keepsOtherScriptsInCodePointOrder() {
        #expect(byTitle("東京", "Abba", "Ябеда") == ["Abba", "Ябеда", "東京"])
        // Hors du plan de base : après « Ａ » pleine chasse, malgré l'UTF-16.
        #expect(byTitle("😀", "Ａ") == ["Ａ", "😀"])
    }

    @Test func lowersATitleLetterByLetter() {
        // Un sigma final écrit « Σ » reste un « σ », qui suit « ς » : en
        // regardant le contexte, les deux seraient à égalité de pli.
        #expect(TitleKey("ας") < TitleKey("ΑΣ"))
        #expect(TitleKey("αςα") < TitleKey("ΑΣ"))
        // « İ » a pour minuscule un i suivi d'un point combinant, qui passe
        // après « á » : un simple « i » rangerait « İa » avant.
        #expect(TitleKey("iá") < TitleKey("İa"))
    }

    // MARK: - La clé canonique

    @Test(arguments: [
        ("Boney M.", "boney m"),
        ("Bob Marley & The Wailers", "bob marley and the wailers"),
        ("Tom &\u{FE0E} Jerry", "tom and jerry"),
        ("R&B", "r and b"),
        ("& Co", "and co"),
        ("Beyoncé", "beyonce"),
        ("Bjo\u{308}rk", "bjork"),
        ("A-ha", "a ha"),
        ("  L\u{2019}Impératrice ", "l imperatrice"),
        ("東京・事変", "東京 事変"),
        ("E = mc²", "e mc²"),
        ("???", ""),
    ])
    func writesTheDesktopCanonicalName(name: String, key: String) {
        #expect(Array(name.canonicalName.utf8) == Array(key.utf8))
    }

    /// Un nom se met en minuscules d'un bloc, comme `to_lowercase` : le « Σ »
    /// qui finit un mot y devient « ς », pas celui qui le commence, ni celui
    /// qui est seul, ni celui qu'une lettre suit après un accent.
    @Test(arguments: [
        ("ΝΙΚΟΣ", "νικος"),
        ("ΝΙΚΟΣ ΣΑΣ", "νικος σας"),
        ("Σ", "σ"),
        ("ΑΣ\u{301}Α", "ασα"),
    ])
    func writesTheFinalSigmaOfAName(name: String, key: String) {
        #expect(Array(name.canonicalName.utf8) == Array(key.utf8))
    }

    // MARK: - Noms

    @Test func setsTheLeadingArticleAside() {
        #expect(byName("The Beatles", "Air", "Les Rita Mitsouko", "L'Impératrice", "Blur", "Muse")
            == ["Air", "The Beatles", "Blur", "L'Impératrice", "Muse", "Les Rita Mitsouko"])
        #expect(byName("A-ha", "Abba") == ["Abba", "A-ha"])
    }

    @Test(arguments: [
        "The", "A", "An", "Le", "La", "Les", "L'", "Der", "Die", "Das", "Het", "El", "Los", "Las", "Il", "Lo", "Gli",
    ])
    func setsEveryDesktopArticleAside(article: String) {
        #expect(byName("Mc", "\(article) Mb", "Ma") == ["Ma", "\(article) Mb", "Mc"])
    }

    /// Un mot qui commence comme un article, un nom qui n'en est qu'un, le
    /// « de » écarté de la liste, et un article au plus.
    @Test func keepsWhatIsNotAnArticle() {
        #expect(byName("Ugo", "Theory of a Deadman", "The The", "The", "Sade", "Lana Del Rey", "De La Soul")
            == ["De La Soul", "Lana Del Rey", "Sade", "The", "The The", "Theory of a Deadman", "Ugo"])
    }

    @Test func breaksANameTieByTheWholeName() {
        #expect(NameKey("Kills") < NameKey("The Kills"))
        #expect(NameKey("The Kills") == NameKey("The Kills"))
    }

    @Test func tiesTwoSpellingsOfANameAndKeepsTheirOrder() {
        #expect(NameKey("Björk") == NameKey("bjork"))
        #expect(byName("Blur", "bjork", "Björk") == ["bjork", "Björk", "Blur"])
        #expect(byName("Blur", "Björk", "bjork") == ["Björk", "bjork", "Blur"])
    }

    // MARK: - Les absences et le coût

    @Test func putsAMissingValueLast() {
        #expect(byName(nil, "東京", nil, "Abba") == ["Abba", "東京", nil, nil])
    }

    @Test func computesEachKeyOnce() {
        var computed = 0
        let sorted = (1...500).shuffled().sortedByKey {
            computed += 1
            return $0
        }

        #expect(sorted == Array(1...500))
        #expect(computed == 500)
    }
}
