import Foundation

/// La réponse de `GET /api/v2/tracks/{id}/lyrics` : toutes les feuilles du
/// morceau, déjà rangées par le serveur (RFC-012, décision 6 : les
/// synchronisées avant les simples, et dans chaque sorte ce qui a été
/// envoyé avant ce que l'analyse a trouvé — `.lrc` voisin, puis tags).
///
/// Les noms sont en camelCase, contrairement au reste de l'API : c'est la
/// forme de la réponse Subsonic `getLyricsBySongId`, reprise telle quelle
/// (`LyricsList`, `StructuredLyrics`, `LyricsLine` dans
/// `src/library/lyrics/mod.rs` du serveur, lus dans son code). Un champ
/// absent prend la valeur vide, comme sur Android : le contrat dit d'ignorer
/// ce qu'on ne sait pas lire. Rien que Foundation : la lecture se vérifie
/// dans le harnais Linux.
nonisolated struct LyricsListPayload: Decodable, Sendable {

    /// La plus grosse réponse lue, en octets de JSON.
    ///
    /// Le serveur borne un fichier de paroles à 1 Mio, ce qui donne, en lignes
    /// ordinaires, 1,3 à 1,6 Mio de JSON : une telle feuille passe. Il rend
    /// pourtant toutes celles du morceau, et des horodatages répétés en
    /// étendent une jusqu'à 8 Mio : en théorie, une réponse honnête peut être
    /// refusée. Une chanson, elle, tient en 5 à 25 Kio.
    static let maxBytes = 2 << 20

    let sheets: [Sheet]

    struct Sheet: Decodable, Sendable {
        let synced: Bool
        let lines: [Line]

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            synced = try container.decodeIfPresent(Bool.self, forKey: .synced) ?? false
            lines = try container.decodeIfPresent([Line].self, forKey: .line) ?? []
        }

        private enum CodingKeys: String, CodingKey {
            case synced, line
        }
    }

    /// Une ligne : son début en millisecondes, absent pour des paroles
    /// simples.
    struct Line: Decodable, Sendable {
        let start: Int64?
        let value: String

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            start = try container.decodeIfPresent(Int64.self, forKey: .start)
            value = try container.decodeIfPresent(String.self, forKey: .value) ?? ""
        }

        private enum CodingKeys: String, CodingKey {
            case start, value
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sheets = try container.decodeIfPresent([Sheet].self, forKey: .structuredLyrics) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case structuredLyrics
    }

    /// La feuille à montrer, ou `nil` si le morceau n'en a pas (P4) : la
    /// première qui porte du texte, sans la rejuger. Une feuille dite
    /// synchronisée dont une ligne n'a pas de début se montre en paroles
    /// simples : suivre la position supposerait d'inventer l'instant qui
    /// manque. Un début est ramené à ce qu'un `.lrc` peut porter
    /// ([Lrc.maxTimestamp]) : un appui sur la ligne y envoie le lecteur.
    var lyrics: Lyrics? {
        guard let sheet = sheets.first(where: { $0.lines.contains { !$0.value.trimmingWhitespace().isEmpty } })
        else { return nil }
        let starts = sheet.lines.compactMap(\.start)
        if sheet.synced, starts.count == sheet.lines.count {
            return .synced(
                zip(sheet.lines, starts).enumerated()
                    .map { (rank: $0.offset, line: SyncedLine(
                        start: Int(min(max($0.element.1, 0), Int64(Lrc.maxTimestamp))),
                        text: $0.element.0.value.trimmingWhitespace(),
                    )) }
                    .sorted { ($0.line.start, $0.rank) < ($1.line.start, $1.rank) }
                    .map(\.line),
            )
        }
        let text = sheet.lines.map { $0.value.trimmingTrailingWhitespace() }
        let blank: (String) -> Bool = { $0.isEmpty }
        return .plain(Array(text.drop(while: blank).reversed().drop(while: blank).reversed()))
    }
}

extension String {

    /// Sans les blancs de queue : l'indentation d'une ligne de paroles
    /// simples reste, comme sur Android (`trimEnd`).
    nonisolated func trimmingTrailingWhitespace() -> String {
        guard let last = lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(self[...last])
    }
}
