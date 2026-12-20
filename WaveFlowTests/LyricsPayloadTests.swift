import Foundation
import Testing
@testable import WaveFlow

/// La réponse de `GET /api/v2/tracks/{id}/lyrics` (P4), champ pour champ ce
/// que le serveur sérialise (`LyricsList` de `src/library/lyrics/mod.rs`),
/// y compris ce qu'on ignore.
struct LyricsPayloadTests {

    private func lyrics(_ json: String) throws -> Lyrics? {
        try JSONDecoder().decode(LyricsListPayload.self, from: Data(json.utf8)).lyrics
    }

    @Test func readsASyncedSheet() throws {
        let json = """
        {"trackId":"t1","structuredLyrics":[{"displayArtist":"A","displayTitle":"T","lang":"fra",
         "synced":true,"source":"embedded",
         "line":[{"start":2000,"value":" Deux "},{"start":1000,"value":"Un"},{"start":2000,"value":""}]}]}
        """

        #expect(try lyrics(json) == .synced([
            SyncedLine(start: 1_000, text: "Un"),
            SyncedLine(start: 2_000, text: "Deux"),
            SyncedLine(start: 2_000, text: ""),
        ]))
    }

    /// Des paroles simples gardent l'indentation et les lignes vides du
    /// milieu, sans celles de tête et de queue.
    @Test func readsAPlainSheet() throws {
        let json = """
        {"trackId":"t1","structuredLyrics":[{"lang":"xxx","synced":false,
         "line":[{"value":""},{"value":"  Un  "},{"value":""},{"value":"Deux"},{"value":" "}]}]}
        """

        #expect(try lyrics(json) == .plain(["  Un", "", "Deux"]))
    }

    /// La première feuille qui porte du texte, sans la rejuger : le serveur
    /// les a déjà rangées.
    @Test func takesTheFirstSheetWithText() throws {
        let json = """
        {"trackId":"t1","structuredLyrics":[
         {"synced":true,"line":[{"start":0,"value":"  "}]},
         {"synced":false,"line":[{"value":"Simple"}]},
         {"synced":true,"line":[{"start":0,"value":"Synchronisée"}]}]}
        """

        #expect(try lyrics(json) == .plain(["Simple"]))
    }

    /// Une ligne sans début : la feuille se montre en paroles simples plutôt
    /// que d'inventer l'instant qui manque.
    @Test func readsASyncedSheetWithAMissingStartAsPlain() throws {
        let json = """
        {"trackId":"t1","structuredLyrics":[{"synced":true,"line":[{"start":0,"value":"Un"},{"value":"Deux"}]}]}
        """

        #expect(try lyrics(json) == .plain(["Un", "Deux"]))
    }

    /// Un début négatif tombe à zéro ; un début démesuré, au plus grand qu'un
    /// `.lrc` puisse porter.
    @Test func clampsOutOfRangeStarts() throws {
        let json = """
        {"trackId":"t1","structuredLyrics":[{"synced":true,"line":[{"start":-5,"value":"Un"},{"start":9223372036854775807,"value":"Fin"}]}]}
        """

        #expect(try lyrics(json) == .synced([SyncedLine(start: 0, text: "Un"), SyncedLine(start: Lrc.maxTimestamp, text: "Fin")]))
    }

    @Test(arguments: [
        #"{"trackId":"t1","structuredLyrics":[]}"#,
        #"{"trackId":"t1"}"#,
        #"{"trackId":"t1","structuredLyrics":[{"synced":false,"line":[]},{"line":[{"value":" "}]}]}"#,
    ])
    func findsNothingWithoutText(json: String) throws {
        #expect(try lyrics(json) == nil)
    }
}
