import Foundation

/// Les paroles embarquées dans les tags d'un fichier (P2), une fois lues par
/// AVFoundation — sans lui : ce qui se décide ici se vérifie sous Linux.
///
/// Mesuré au simulateur et sur macOS (`EmbeddedLyricsReaderTests`),
/// AVFoundation rend :
/// - `USLT` d'ID3 (`ULT` en ID3v2.2), `©lyr` d'un M4A ou d'un ALAC, et les
///   commentaires Vorbis `LYRICS` et `UNSYNCEDLYRICS` d'un FLAC **en texte**,
///   déjà décodé ;
/// - `SYLT` d'ID3 (`SLT` en ID3v2.2) **en octets bruts**, le corps du cadre,
///   que [decodeSylt(_:)] lit ici, comme Android lit le `BinaryFrame` de
///   Media3.
nonisolated enum EmbeddedLyrics {

    /// Une entrée de métadonnées qui porte des paroles.
    enum Carrier: Equatable, Sendable {
        /// Le corps d'un cadre `SYLT`.
        case sylt(Data)
        /// Un texte : LRC ou simple, la forme décide (P9, P10).
        case text(String)

        /// Ce qu'elle coûte au décodage : les octets d'un cadre, les
        /// caractères d'un texte — comptés comme Android, en unités UTF-16.
        var size: Int {
            switch self {
            case .sylt(let data): data.count
            case .text(let text): text.utf16.count
            }
        }
    }

    /// Ce qu'un fichier peut faire décoder de paroles, toutes entrées
    /// confondues : 1 Mio. Le plafond d'un cadre ne borne pas leur nombre, et
    /// un fichier fabriqué peut en porter des dizaines.
    static let budget = 1 << 20

    /// La taille au-delà de laquelle un cadre `SYLT` ne se décode pas : 1 Mio,
    /// comme le `.lrc` voisin. AVFoundation tient déjà ces octets ; le plafond
    /// borne ce que le décodage en ferait — une ligne par fragment de
    /// quelques octets —, pas leur lecture.
    static let frameMax = 1 << 20

    /// Le choix entre les paroles embarquées d'un fichier, offertes dans
    /// l'ordre du fichier : **des synchronisées passent devant des simples**
    /// (P2), quel que soit l'ordre des tags. Un texte qui se lit comme un LRC
    /// compte comme synchronisé. Le décodage s'arrête à la première feuille
    /// synchronisée : celles d'après ne changeraient rien.
    struct Choice {

        private var remaining = EmbeddedLyrics.budget
        private var firstPlain: Lyrics?

        /// Ce qui l'emporte jusqu'ici.
        private(set) var result: Lyrics?

        /// Une feuille synchronisée est trouvée : inutile d'offrir la suite.
        var isSettled: Bool {
            if case .synced = result { true } else { false }
        }

        /// Décode `carrier` s'il tient dans ce qui reste du budget ; sinon il
        /// est passé sans être décodé.
        mutating func offer(_ carrier: Carrier) {
            guard !isSettled, carrier.size <= remaining else { return }
            remaining -= carrier.size
            let lyrics: Lyrics? = switch carrier {
            case .sylt(let data): EmbeddedLyrics.decodeSylt(data).map(Lyrics.synced)
            case .text(let text): Lrc.parse(text)
            }
            switch lyrics {
            case .synced?: result = lyrics
            case .plain?:
                if firstPlain == nil { firstPlain = lyrics }
                result = firstPlain
            case nil: break
            }
        }
    }

    /// Les paroles de ces entrées, dans l'ordre du fichier — ce que fait la
    /// lecture des tags, entrée par entrée.
    static func lyrics(of carriers: [Carrier]) -> Lyrics? {
        var choice = Choice()
        for carrier in carriers where !choice.isSettled { choice.offer(carrier) }
        return choice.result
    }

    // MARK: - SYLT

    /// Les lignes d'un cadre ID3 `SYLT` : encodage (1 octet), langue (3),
    /// format des instants (1), type de contenu (1), descripteur terminé, puis
    /// des paires « texte terminé, instant sur 4 octets ».
    ///
    /// Seuls les instants en millisecondes (format 2) se lisent : en trames
    /// MPEG (format 1), il faudrait la cadence du flux. Seuls les paroles
    /// (type 1) et la transcription (type 2) en sont : des accords horodatés
    /// ne passent pas pour des paroles.
    ///
    /// Un `SYLT` peut horodater des syllabes plutôt que des lignes : le saut de
    /// ligne est alors porté en tête du fragment qui ouvre la ligne suivante.
    /// Les fragments se regroupent dans ce cas en lignes, chacune au début de
    /// son premier fragment ; sinon chaque fragment est une ligne. Les lignes
    /// sont rangées par instant ; `nil` si aucune n'a de texte.
    static func decodeSylt(_ data: Data) -> [SyncedLine]? {
        let bytes = [UInt8](data)
        guard (Self.syltHeader...frameMax).contains(bytes.count),
              bytes[4] == Self.milliseconds,
              Self.lyricContents.contains(bytes[5])
        else { return nil }
        let encoding = bytes[0]
        guard var position = endOfString(in: bytes, from: Self.syltHeader, encoding: encoding)?.next else { return nil }

        var fragments: [SyncedLine] = []
        while let end = endOfString(in: bytes, from: position, encoding: encoding), end.next + 4 <= bytes.count {
            let text = decode(bytes[position..<end.textEnd], encoding: encoding)
            let instant = bytes[end.next..<(end.next + 4)].reduce(0) { $0 << 8 | Int($1) }
            fragments.append(SyncedLine(start: instant, text: text))
            position = end.next + 4
        }
        let lines = Self.lines(of: fragments).enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
        return lines.contains { !$0.text.isEmpty } ? lines : nil
    }

    /// Des fragments `SYLT` aux lignes : regroupés quand un fragment après le
    /// premier ouvre sa ligne par un saut de ligne, un par ligne sinon.
    ///
    /// Regroupés, un fragment sans texte (ou fait de sauts de ligne seuls) est
    /// une ligne à lui seul, comme une ligne horodatée vide d'un LRC : il dit,
    /// à son instant, que la ligne précédente est finie. Le fragment qui le
    /// suit ouvre une nouvelle ligne, saut de ligne ou non.
    private static func lines(of fragments: [SyncedLine]) -> [SyncedLine] {
        let syllabic = fragments.dropFirst().contains { startsWithLineBreak($0.text) }
        guard syllabic else {
            return fragments.map { SyncedLine(start: $0.start, text: $0.text.trimmingWhitespace()) }
        }

        var lines: [(start: Int, text: String)] = []
        var closed = true
        for fragment in fragments {
            let marker = fragment.text.unicodeScalars.allSatisfy { $0 == "\n" || $0 == "\r" }
            if closed || marker || startsWithLineBreak(fragment.text) {
                lines.append((fragment.start, fragment.text))
            } else {
                lines[lines.count - 1].text += fragment.text
            }
            closed = marker
        }
        return lines.map { SyncedLine(start: $0.start, text: $0.text.trimmingWhitespace()) }
    }

    private static func startsWithLineBreak(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        return first == "\n" || first == "\r"
    }

    /// La fin de la chaîne qui commence à `start` : un octet nul en Latin-1 et
    /// en UTF-8, deux octets nuls alignés en UTF-16. `nil` sans terminaison.
    private static func endOfString(in bytes: [UInt8], from start: Int, encoding: UInt8) -> (textEnd: Int, next: Int)? {
        let width = encoding == Self.utf16 || encoding == Self.utf16BigEndian ? 2 : 1
        var index = start
        while index + width <= bytes.count {
            if bytes[index..<(index + width)].allSatisfy({ $0 == 0 }) { return (index, index + width) }
            index += width
        }
        return nil
    }

    private static func decode(_ bytes: ArraySlice<UInt8>, encoding: UInt8) -> String {
        let text: String
        switch encoding {
        case Self.utf16:
            // La marque d'ordre d'octets décide ; sans elle, gros-boutiste,
            // comme le veut la norme.
            if bytes.starts(with: [0xFF, 0xFE]) {
                text = utf16(bytes.dropFirst(2), bigEndian: false)
            } else if bytes.starts(with: [0xFE, 0xFF]) {
                text = utf16(bytes.dropFirst(2), bigEndian: true)
            } else {
                text = utf16(bytes, bigEndian: true)
            }
        case Self.utf16BigEndian: text = utf16(bytes, bigEndian: true)
        case Self.utf8: text = String(decoding: bytes, as: UTF8.self)
        default: text = String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) }))
        }
        return text.first == "\u{FEFF}" ? String(text.dropFirst()) : text
    }

    private static func utf16(_ bytes: ArraySlice<UInt8>, bigEndian: Bool) -> String {
        let units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { index -> UInt16 in
            let (high, low) = bigEndian ? (bytes[index], bytes[index + 1]) : (bytes[index + 1], bytes[index])
            return UInt16(high) << 8 | UInt16(low)
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// Encodage, langue, format des instants et type de contenu.
    private static let syltHeader = 6
    private static let milliseconds: UInt8 = 2
    /// Paroles (1) et transcription (2) : les autres types ne se chantent pas.
    private static let lyricContents: Set<UInt8> = [1, 2]
    private static let utf16: UInt8 = 1
    private static let utf16BigEndian: UInt8 = 2
    private static let utf8: UInt8 = 3
}
