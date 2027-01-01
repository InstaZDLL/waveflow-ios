import Foundation

// Le tri commun de la bibliothèque (`docs/bibliotheque-unifiee.md` d'Android,
// U8 à U10) : les deux comparaisons du bureau, portées de `collation.rs` et de
// `name_match.rs` (`waveflow_core`), comme `TriCommun.kt` sur Android.
//
// Le bureau compare deux chaînes ; ici chaque chaîne devient d'abord une clé,
// calculée une seule fois, et ce sont les clés qui se comparent. Elles ne
// savent rien de l'élément rangé ni de sa source.
//
// Les clés sont des octets UTF-8, jamais des `String` : Swift tient « é »
// composé et « é » décomposé pour égaux, le bureau non. L'ordre des octets
// UTF-8 est celui des points de code, comme en Rust.

/// La clé `FOLD` d'un titre de morceau : casse et accents mis de côté, puis les
/// accents sans la casse (« Eric » avant « Éric »), puis le texte brut. Deux
/// textes différents ne sont jamais à égalité.
nonisolated struct TitleKey: Comparable, Sendable {

    private let folded: [UInt8]
    private let lowered: [UInt8]
    private let raw: [UInt8]

    init(_ text: String) {
        raw = Array(text.utf8)
        lowered = Array(text.loweredByScalar.utf8)
        // Un texte ASCII n'a pas d'accent : sa forme repliée est sa forme sans
        // casse.
        folded = raw.allSatisfy { $0 < asciiEnd } ? lowered : Array(text.foldedForSort.utf8)
    }

    static func < (lhs: TitleKey, rhs: TitleKey) -> Bool {
        if lhs.folded != rhs.folded { return lhs.folded.lexicographicallyPrecedes(rhs.folded) }
        if lhs.lowered != rhs.lowered { return lhs.lowered.lexicographicallyPrecedes(rhs.lowered) }
        return lhs.raw.lexicographicallyPrecedes(rhs.raw)
    }
}

/// La clé `NAME` d'un nom d'album ou d'artiste : la clé canonique du bureau
/// (`canonicalName`) privée de son article initial, puis la clé entière
/// (« Kills » avant « The Kills »). Deux graphies d'un même nom (« Björk »,
/// « bjork ») sont à égalité.
nonisolated struct NameKey: Comparable, Sendable {

    private let withoutArticle: TitleKey
    private let whole: TitleKey

    init(_ name: String) {
        let canonical = name.canonicalName
        let stripped = canonical.withoutLeadingArticle
        whole = TitleKey(canonical)
        withoutArticle = stripped.utf8.count == canonical.utf8.count ? whole : TitleKey(stripped)
    }

    static func < (lhs: NameKey, rhs: NameKey) -> Bool {
        lhs.withoutArticle == rhs.withoutArticle
            ? lhs.whole < rhs.whole
            : lhs.withoutArticle < rhs.withoutArticle
    }
}

nonisolated extension Sequence {

    /// Les éléments rangés par [key], une clé absente (`nil`) en dernier (U9).
    ///
    /// Chaque clé se calcule une fois par élément, jamais dans une comparaison.
    /// À clés égales, l'ordre reçu tient : c'est ainsi que se départagent les
    /// égalités (U10), la liste arrivant déjà rangée par ce qui départage, à
    /// commencer par l'identifiant. Le rang d'origine est le dernier critère
    /// parce que `sorted(by:)` ne promet pas d'être stable ; garde non
    /// éprouvée, comme dans `RecentlyAdded.swift`.
    func sortedByKey<Key: Comparable>(_ key: (Element) -> Key?) -> [Element] {
        enumerated()
            .map { (element: $0.element, offset: $0.offset, key: key($0.element)) }
            .sorted { lhs, rhs in
                switch (lhs.key, rhs.key) {
                case let (left?, right?) where left != right: left < right
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }
            .map(\.element)
    }
}

nonisolated extension String {

    /// `normalize_name` du bureau : en minuscules, « & » devenu « and », les
    /// accents courants repliés, la ponctuation et les blancs réduits à une
    /// seule espace. « A-ha » devient « a ha ».
    ///
    /// Un nom fait de seule ponctuation (« ??? ») a une clé vide, comme sur le
    /// bureau : il se range avant tous les autres.
    var canonicalName: String {
        var key = String.UnicodeScalarView()
        var atBoundary = false
        for scalar in loweredWithFinalSigma.unicodeScalars {
            // Ici et non par `replacing` : Swift cherche des caractères
            // entiers, et laisserait un « & » suivi d'un sélecteur de variante.
            if scalar == "&" {
                if !key.isEmpty { key.append(" ") }
                key.append(contentsOf: "and".unicodeScalars)
                atBoundary = true
                continue
            }
            // Une marque combinante n'est pas une limite de mot : un « ö »
            // décomposé donne la même clé que le composé.
            if scalar.isSortedCombiningMark { continue }
            let letter = scalar.withoutDiacritic
            if letter.isAlphanumeric {
                if atBoundary, !key.isEmpty { key.append(" ") }
                atBoundary = false
                key.append(letter)
            } else {
                atBoundary = true
            }
        }
        return String(key)
    }
}

// MARK: - Le détail des clés

private nonisolated let asciiEnd: UInt8 = 0x80

/// Les articles qu'un nom peut porter en tête. La liste est celle du bureau, à
/// garder alignée avec elle (`collation.rs`, `src/lib/sortName.ts`). Le « l »
/// est celui de « L'Impératrice », que la clé canonique écrit « l imperatrice ».
/// Le « de » néerlandais en est absent exprès : « De La Soul ».
private nonisolated let articles: Set<String> = [
    "the", "a", "an", "le", "la", "les", "l", "der", "die", "das", "het", "el", "los", "las", "il", "lo", "gli",
]

private nonisolated extension String {

    /// Une clé canonique sans son article initial, un seul au plus (« the the »
    /// devient « the »). Une clé qui n'est qu'un article reste entière : elle
    /// n'a pas d'espace.
    var withoutLeadingArticle: String {
        guard let space = firstIndex(of: " "), articles.contains(String(self[..<space])) else { return self }
        return String(self[index(after: space)...])
    }

    /// Décomposé (NFD), privé de ses marques, en minuscules, puis les lettres
    /// que NFD laisse entières.
    var foldedForSort: String {
        var folded = String.UnicodeScalarView()
        for scalar in decomposedStringWithCanonicalMapping.unicodeScalars where !scalar.isSortedCombiningMark {
            for lowered in scalar.properties.lowercaseMapping.unicodeScalars {
                folded.append(lowered.withoutDiacritic.withoutStroke)
            }
        }
        return String(folded)
    }

    /// En minuscules, lettre par lettre : un « Σ » devient toujours « σ », même
    /// en fin de mot, comme le fait la comparaison du bureau.
    var loweredByScalar: String {
        var lowered = String.UnicodeScalarView()
        for scalar in unicodeScalars {
            lowered.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
        }
        return String(lowered)
    }

    /// En minuscules comme `to_lowercase` de Rust, qui écrit « ς » le « Σ » qui
    /// finit un mot. `lowercased()` n'en fait rien : « ΝΙΚΟΣ » et « Νικος »
    /// seraient deux noms.
    var loweredWithFinalSigma: String {
        guard unicodeScalars.contains(capitalSigma) else { return loweredByScalar }
        let scalars = Array(unicodeScalars)
        var lowered = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            if scalar == capitalSigma, scalars.endsWord(at: index) {
                lowered.append("ς")
            } else {
                lowered.append(contentsOf: scalar.properties.lowercaseMapping.unicodeScalars)
            }
        }
        return String(lowered)
    }
}

private nonisolated let capitalSigma: Unicode.Scalar = "Σ"

private nonisolated extension [Unicode.Scalar] {

    /// La condition `Final_Sigma` d'Unicode : une lettre à casse avant, aucune
    /// après, ce qui n'a pas de casse à dire (apostrophe, accent) ne comptant
    /// pas.
    func endsWord(at index: Int) -> Bool {
        let before = self[..<index].last { !$0.properties.isCaseIgnorable }
        let after = self[(index + 1)...].first { !$0.properties.isCaseIgnorable }
        return before?.properties.isCased == true && after?.properties.isCased != true
    }
}

private nonisolated extension Unicode.Scalar {

    /// `is_alphanumeric` de Rust : les lettres, et tous les nombres (« ² »,
    /// « Ⅳ »), pas les seuls chiffres.
    var isAlphanumeric: Bool {
        if properties.isAlphabetic { return true }
        return switch properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    /// Les blocs de marques combinantes que le bureau retire
    /// (`is_combining_mark`).
    var isSortedCombiningMark: Bool {
        switch value {
        case 0x0300...0x036F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F: true
        default: false
        }
    }

    /// `fold_diacritic` : les accents courants d'une minuscule latine.
    var withoutDiacritic: Unicode.Scalar {
        guard !isASCII else { return self }
        return switch self {
        case "á", "à", "â", "ä", "ã", "å", "ā", "ą": "a"
        case "ç", "ć", "č": "c"
        case "é", "è", "ê", "ë", "ē", "ę", "ě": "e"
        case "í", "ì", "î", "ï", "ī": "i"
        case "ñ", "ń": "n"
        case "ó", "ò", "ô", "ö", "õ", "ø", "ō": "o"
        case "ś", "š": "s"
        case "ú", "ù", "û", "ü", "ū": "u"
        case "ý", "ÿ": "y"
        case "ź", "ż", "ž": "z"
        default: self
        }
    }

    /// `fold_stroke` : les lettres dont la barre ou l'absence de point fait
    /// partie du dessin.
    var withoutStroke: Unicode.Scalar {
        switch self {
        case "ł": "l"
        case "đ": "d"
        case "ħ": "h"
        case "ı": "i"
        case "ŧ": "t"
        default: self
        }
    }
}
