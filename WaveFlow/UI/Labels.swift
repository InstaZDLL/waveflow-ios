import Foundation

/// Un compte écrit à la française : « 1 031 », les milliers séparés par une
/// espace insécable (U+00A0), qui ne laisse jamais le nombre se couper en fin
/// de ligne. Android écrit encore « 1031 titres » ; l'écart est à reporter
/// là-bas.
///
/// Pas l'espace *fine* insécable (U+202F) de la typographie française : DM
/// Sans n'en a pas le glyphe, et la police de repli de CoreText la rend sans
/// largeur — « 1 031 » s'affichait « 1031 » (vu au simulateur ; mesuré à
/// 17 pt, 28,4 pt avec ou sans elle, 32,2 pt avec U+00A0, que DM Sans a).
///
/// Écrit à la main plutôt que confié à `NumberFormatter` : le séparateur que
/// donne la locale `fr` a changé d'une version d'ICU à l'autre (U+00A0 puis
/// U+202F), et swift-corelibs-foundation n'a pas forcément celle d'iOS — le
/// libellé doit être le même partout, harnais Linux compris.
nonisolated func formatCount(_ count: Int) -> String {
    let digits = String(count.magnitude)
    var groups: [Substring] = []
    var end = digits.endIndex
    while end > digits.startIndex {
        let start = digits.index(end, offsetBy: -3, limitedBy: digits.startIndex) ?? digits.startIndex
        groups.insert(digits[start ..< end], at: 0)
        end = start
    }
    return (count < 0 ? "-" : "") + groups.joined(separator: "\u{00A0}")
}

/// Libellé de comptage de morceaux, partagé par les écrans de navigation.
nonisolated func trackCountLabel(_ count: Int) -> String {
    count <= 1 ? "\(formatCount(count)) titre" : "\(formatCount(count)) titres"
}

/// Libellé de comptage d'albums, affiché sous un artiste.
nonisolated func albumCountLabel(_ count: Int) -> String {
    count <= 1 ? "\(formatCount(count)) album" : "\(formatCount(count)) albums"
}
