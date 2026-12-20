import Foundation

/// La lecture d'un texte de paroles : LRC s'il porte des horodatages, texte
/// simple sinon (P9, P10).
///
/// Le même lecteur sert au `.lrc` voisin, aux paroles embarquées — un tag
/// `USLT` ou `©lyr` contient souvent un LRC entier — et à tout texte venu
/// d'ailleurs : la forme du texte décide, pas sa provenance. C'est `Lrc.kt`
/// d'Android, règle pour règle.
///
/// Le texte se lit octet par octet (UTF-8) plutôt que par expressions
/// régulières : un seul passage, quel que soit le nombre d'horodatages d'une
/// ligne (P10).
nonisolated enum Lrc {

    /// Au-delà, un texte ne se lit pas : 1 Mi caractères, comptés comme
    /// Android (unités UTF-16). Un tag embarqué n'a pas de taille plafonnée,
    /// et le `.lrc` voisin s'arrête déjà à 1 Mio (P3).
    static let maxCharacters = 1 << 20

    /// Le plus grand horodatage qu'une ligne peut porter, en millisecondes :
    /// quatre chiffres de minutes, deux de secondes, trois de fraction.
    static let maxTimestamp = (9_999 * 60 + 99) * 1_000 + 999

    /// Les paroles que porte `text`, ou `nil` s'il n'en porte aucune — vide,
    /// blanc, fait de balises seulement, ou trop long.
    static func parse(_ text: String) -> Lyrics? {
        guard text.utf16.count <= maxCharacters else { return nil }
        var body = Substring(text)
        if body.first == "\u{FEFF}" { body = body.dropFirst() }

        var offset = 0
        var synced: [SyncedLine] = []
        var plain: [String] = []
        for raw in body.split(omittingEmptySubsequences: false, whereSeparator: isLineBreak) {
            switch read(raw.trimmingWhitespace()) {
            case .timed(let starts, let text):
                synced += starts.map { SyncedLine(start: $0, text: text) }
            case .tag(let tagOffset):
                if let tagOffset { offset = tagOffset }
            case .text(let text):
                plain.append(text)
            }
        }

        if synced.contains(where: { !$0.text.isEmpty }) {
            // Un décalage positif avance les paroles : chaque ligne commence
            // plus tôt. Le rang dans le texte départage les égalités.
            return .synced(
                synced.enumerated()
                    .map { (rank: $0.offset, line: SyncedLine(start: max($0.element.start - offset, 0), text: $0.element.text)) }
                    .sorted { ($0.line.start, $0.rank) < ($1.line.start, $1.rank) }
                    .map(\.line),
            )
        }

        let text = plain.drop(while: \.isEmpty).reversed().drop(while: \.isEmpty).reversed()
        return text.isEmpty ? nil : .plain(Array(text))
    }

    /// Ce qu'est une ligne du texte, une fois ses horodatages de tête lus.
    private enum Line {
        case timed([Int], String)
        /// Une balise d'en-tête ; seul `offset` compte.
        case tag(offset: Int?)
        case text(String)
    }

    /// Les sauts de ligne du format : `\n`, `\r` et `\r\n` — qui est un seul
    /// caractère pour Swift. Ni U+2028 ni les autres séparateurs d'Unicode,
    /// que `lines()` de Kotlin ne coupe pas non plus.
    private static func isLineBreak(_ character: Character) -> Bool {
        character == "\n" || character == "\r" || character == "\r\n"
    }

    private static func read(_ line: String) -> Line {
        let bytes = Array(line.utf8)
        var index = 0
        var starts: [Int] = []
        while let stamp = timestamp(in: bytes, at: index, open: UInt8(ascii: "["), close: UInt8(ascii: "]")) {
            starts.append(stamp.milliseconds)
            index = stamp.end
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
        }
        if !starts.isEmpty {
            return .timed(starts, withoutWordTimestamps(bytes[index...]).trimmingWhitespace())
        }
        return tag(bytes) ?? .text(line)
    }

    /// Un horodatage `[mm:ss]`, `[mm:ss.x]` à `[mm:ss.xxx]` — `:` au lieu du
    /// point — qui commence exactement à `start`, et où la lecture reprend
    /// après lui. Les minutes peuvent dépasser 59.
    private static func timestamp(
        in bytes: [UInt8],
        at start: Int,
        open: UInt8,
        close: UInt8,
    ) -> (milliseconds: Int, end: Int)? {
        guard start < bytes.count, bytes[start] == open else { return nil }
        var index = start + 1
        guard let minutes = digits(in: bytes, at: &index, atMost: 4), byte(in: bytes, at: index) == UInt8(ascii: ":")
        else { return nil }
        index += 1
        guard let seconds = digits(in: bytes, at: &index, atMost: 2) else { return nil }

        var fraction = 0
        if byte(in: bytes, at: index) == UInt8(ascii: ".") || byte(in: bytes, at: index) == UInt8(ascii: ":") {
            index += 1
            let first = index
            guard let value = digits(in: bytes, at: &index, atMost: 3) else { return nil }
            // En dixièmes, centièmes ou millièmes selon le nombre de chiffres.
            fraction = value * [100, 10, 1][index - first - 1]
        }
        guard byte(in: bytes, at: index) == close else { return nil }
        return ((minutes * 60 + seconds) * 1000 + fraction, index + 1)
    }

    private static func byte(in bytes: [UInt8], at index: Int) -> UInt8? {
        index < bytes.count ? bytes[index] : nil
    }

    /// Un à `limit` chiffres ASCII à partir de `index`, qui avance d'autant ;
    /// `nil` s'il n'y en a aucun ou s'il y en a davantage.
    private static func digits(in bytes: [UInt8], at index: inout Int, atMost limit: Int) -> Int? {
        var value = 0
        var count = 0
        while let byte = byte(in: bytes, at: index), (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
            guard count < limit else { return nil }
            value = value * 10 + Int(byte - UInt8(ascii: "0"))
            count += 1
            index += 1
        }
        return count == 0 ? nil : value
    }

    /// Le texte sans les horodatages de mot du LRC enrichi (`<mm:ss.xx>`) : la
    /// ligne seule est suivie (P9).
    private static func withoutWordTimestamps(_ bytes: ArraySlice<UInt8>) -> String {
        let line = Array(bytes)
        var kept: [UInt8] = []
        kept.reserveCapacity(line.count)
        var index = 0
        while index < line.count {
            if let stamp = timestamp(in: line, at: index, open: UInt8(ascii: "<"), close: UInt8(ascii: ">")) {
                index = stamp.end
            } else {
                kept.append(line[index])
                index += 1
            }
        }
        return String(decoding: kept, as: UTF8.self)
    }

    /// Une balise d'en-tête, seule sur sa ligne : `[ar:…]`, `[offset:+250]`…
    /// Seuls les noms du format comptent : `[Chorus: Kanye West]`, qu'on
    /// trouve dans des paroles recopiées de Genius, est du texte, et reste.
    private static func tag(_ bytes: [UInt8]) -> Line? {
        guard bytes.count >= 3, bytes.first == UInt8(ascii: "["), bytes.last == UInt8(ascii: "]"),
              let colon = bytes.firstIndex(of: UInt8(ascii: ":")), colon > 1
        else { return nil }
        let name = bytes[1..<colon]
        let value = bytes[(colon + 1)..<(bytes.count - 1)]
        guard name.allSatisfy(isTagNameByte), !value.contains(UInt8(ascii: "]")) else { return nil }
        let lowered = String(decoding: name, as: UTF8.self).lowercased()
        guard tagNames.contains(lowered) else { return nil }
        let text = String(decoding: value, as: UTF8.self).trimmingWhitespace()
        guard lowered == "offset" else { return .tag(offset: nil) }
        // Borné à ce qu'un horodatage peut valoir : au-delà, un décalage
        // place les lignes de la même façon — toutes à 0, ou jamais
        // atteintes —, et `[offset:-9223372036854775808]` ferait déborder
        // la soustraction, ce qui arrête l'application.
        return .tag(offset: Int(text).map { min(max($0, -maxTimestamp), maxTimestamp) })
    }

    private static func isTagNameByte(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || byte == UInt8(ascii: "#")
    }

    /// L'espace entre deux horodatages : celles de l'ASCII.
    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (0x09...0x0D).contains(byte)
    }

    /// Les balises d'en-tête du format LRC, en minuscules.
    private static let tagNames: Set<String> = [
        "ar", "ti", "al", "au", "by", "re", "ve", "la", "length", "offset", "tool", "id", "#",
    ]
}

/// Le texte d'un fichier de paroles (P3) : l'encodage que nomme sa marque
/// d'ordre d'octets (UTF-8, UTF-16), sinon UTF-8 s'il en est, sinon
/// Windows-1252 — l'encodage des `.lrc` écrits sous Windows, et qui sait
/// décoder n'importe quel octet.
nonisolated enum LyricsBytes {

    static func decode(_ data: Data) -> String {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFE, 0xFF]) { return utf16(bytes.dropFirst(2), bigEndian: true) }
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16(bytes.dropFirst(2), bigEndian: false) }
        // En UTF-8, la marque se décode en U+FEFF : `Lrc.parse` la retire.
        if let text = String(data: data, encoding: .utf8) { return text }
        return String(String.UnicodeScalarView(bytes.map(windows1252)))
    }

    /// Un octet impair en queue tombe ; un texte mal formé se répare plutôt
    /// que de faire taire tout le fichier.
    private static func utf16(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> String {
        let pairs = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { index -> UInt16 in
            let (high, low) = bigEndian ? (bytes[index], bytes[index + 1]) : (bytes[index + 1], bytes[index])
            return UInt16(high) << 8 | UInt16(low)
        }
        return String(decoding: pairs, as: UTF16.self)
    }

    /// Windows-1252 : Latin-1, sauf de 0x80 à 0x9F. Les cinq octets que la
    /// page ne définit pas gardent leur valeur, comme le fait le WHATWG,
    /// plutôt que de faire échouer la lecture. Une table écrite ici plutôt que
    /// `String.Encoding.windowsCP1252` : Foundation rend `nil` pour tout le
    /// texte dès qu'il en contient un (mesuré sur macOS, 0x81, 0x8D, 0x9D).
    private static func windows1252(_ byte: UInt8) -> Unicode.Scalar {
        guard (0x80...0x9F).contains(byte) else { return Unicode.Scalar(byte) }
        return Unicode.Scalar(cp1252High[Int(byte - 0x80)]) ?? Unicode.Scalar(byte)
    }

    private static let cp1252High: [UInt32] = [
        0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
        0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
    ]
}

extension StringProtocol {

    /// Sans les blancs de tête et de queue, au sens d'Unicode — le `trim()`
    /// de Kotlin.
    nonisolated func trimmingWhitespace() -> String {
        guard let first = firstIndex(where: { !$0.isWhitespace }),
              let last = lastIndex(where: { !$0.isWhitespace })
        else { return "" }
        return String(self[first...last])
    }
}
