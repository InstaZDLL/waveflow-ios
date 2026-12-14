import Foundation
import Testing
@testable import WaveFlow

/// La lecture d'un texte de paroles (P9, P10) — `LrcTest.kt` d'Android,
/// règle pour règle — et le décodage des octets d'un `.lrc` (P3).
struct LrcTests {

    private func synced(_ text: String) -> [SyncedLine]? {
        guard case .synced(let lines)? = Lrc.parse(text) else { return nil }
        return lines
    }

    @Test(arguments: [
        ("[01:02]x", 62_000),
        ("[01:02.5]x", 62_500),
        ("[01:02.50]x", 62_500),
        ("[01:02.500]x", 62_500),
        ("[01:02:50]x", 62_500),
        ("[120:00.07]x", 7_200_070),
    ])
    func readsEachTimestampForm(text: String, start: Int) {
        #expect(synced(text) == [SyncedLine(start: start, text: "x")])
    }

    /// Plusieurs horodatages en tête : la même ligne à chaque instant, rangée
    /// à sa place.
    @Test func repeatsALineAtEachOfItsTimestamps() {
        let lines = synced("[00:10.00][00:30.00] Refrain\n[00:20.00]Couplet")

        #expect(lines == [
            SyncedLine(start: 10_000, text: "Refrain"),
            SyncedLine(start: 20_000, text: "Couplet"),
            SyncedLine(start: 30_000, text: "Refrain"),
        ])
    }

    /// Deux lignes au même instant gardent l'ordre du texte.
    @Test func keepsTheTextOrderBetweenLinesAtTheSameInstant() {
        let lines = synced("[00:05]b\n[00:01]a\n[00:05]c")

        #expect(lines?.map(\.text) == ["a", "b", "c"])
    }

    /// Un décalage positif avance les paroles, sans passer sous zéro.
    @Test func appliesTheOffsetTag() {
        let lines = synced("[offset:+500]\n[00:00.20]a\n[00:02.00]b")

        #expect(lines == [SyncedLine(start: 0, text: "a"), SyncedLine(start: 1_500, text: "b")])
    }

    @Test func appliesANegativeOffset() {
        #expect(synced("[offset:-250]\n[00:01.00]a") == [SyncedLine(start: 1_250, text: "a")])
    }

    /// Un décalage démesuré, écrit à la main ou abîmé, ne fait pas déborder
    /// le calcul — ce qui arrêterait l'application — : il place les lignes
    /// comme le ferait le plus grand décalage utile.
    @Test func boundsAnOutsizedOffset() {
        #expect(synced("[offset:-9223372036854775808]\n[00:01]a") == [SyncedLine(start: 1_000 + Lrc.maxTimestamp, text: "a")])
        #expect(synced("[offset:9223372036854775807]\n[00:01]a\n[00:02]b")?.map(\.start) == [0, 0])
    }

    /// Les balises d'en-tête ne sont pas des paroles ; un texte qui n'a
    /// qu'elles n'en a pas.
    @Test func ignoresHeaderTags() {
        #expect(synced("[ar:Artiste]\n[ti:Titre]\n[length: 03:20]\n[00:01]a") == [SyncedLine(start: 1_000, text: "a")])
        #expect(Lrc.parse("[ar:Artiste]\n[ti:Titre]\n[#:note]") == nil)
    }

    /// `[Chorus: Kanye West]`, recopié de Genius, n'est pas une balise.
    @Test func keepsBracketedTextThatIsNotAHeaderTag() {
        #expect(Lrc.parse("[Chorus: Kanye West]\nYeah") == .plain(["[Chorus: Kanye West]", "Yeah"]))
    }

    /// Le LRC enrichi : la ligne seule est suivie.
    @Test func dropsWordTimestamps() {
        #expect(synced("[00:01.00]<00:01.00>Un <00:01.50>deux") == [SyncedLine(start: 1_000, text: "Un deux")])
    }

    /// Une ligne horodatée vide reste : elle dit, à son instant, que la
    /// précédente est finie.
    @Test func keepsEmptyTimedLines() {
        #expect(synced("[00:01]a\n[00:03]\n[00:05]b")?.map(\.text) == ["a", "", "b"])
    }

    /// Des horodatages sans aucun texte ne font pas des paroles
    /// synchronisées : le reste se lit en paroles simples.
    @Test func fallsBackToPlainWhenNoTimedLineHasText() {
        #expect(Lrc.parse("[00:01]\n[00:02]\nhello") == .plain(["hello"]))
    }

    @Test func readsPlainTextWithoutItsOuterBlankLines() {
        #expect(Lrc.parse("\n\n  Un  \n\nDeux\n \n") == .plain(["Un", "", "Deux"]))
    }

    /// `\n`, `\r\n` et `\r` coupent tous les trois.
    @Test func splitsOnEachLineBreak() {
        #expect(Lrc.parse("a\r\nb\rc\nd") == .plain(["a", "b", "c", "d"]))
    }

    @Test func dropsTheByteOrderMark() {
        #expect(synced("\u{FEFF}[00:01]a") == [SyncedLine(start: 1_000, text: "a")])
    }

    @Test func readsNothingInABlankText() {
        #expect(Lrc.parse("") == nil)
        #expect(Lrc.parse(" \n\t\n") == nil)
    }

    /// Un horodatage malformé est du texte : trop de chiffres, ou pas de
    /// crochet fermant.
    @Test(arguments: ["[00:001]a", "[00:01.0001]a", "[00:01a", "[a:01]b"])
    func readsAMalformedTimestampAsText(text: String) {
        #expect(Lrc.parse(text) == .plain([text]))
    }

    @Test func refusesATextOverTheLimit() {
        let line = "[00:01]" + String(repeating: "a", count: 100) + "\n"
        let text = String(repeating: line, count: Lrc.maxCharacters / line.utf16.count + 1)

        #expect(text.utf16.count > Lrc.maxCharacters)
        #expect(Lrc.parse(text) == nil)
        #expect(Lrc.parse(String(text.prefix(Lrc.maxCharacters))) != nil)
    }

    // MARK: - Octets

    @Test func decodesUtf8() {
        #expect(LyricsBytes.decode(Data("[00:01]Été".utf8)) == "[00:01]Été")
    }

    /// Ni UTF-8 ni marque : Windows-1252, où 0x80 est l'euro et où les
    /// octets que la page ne définit pas gardent leur valeur au lieu de
    /// faire taire tout le texte.
    @Test func decodesWindows1252WhenTheTextIsNotUtf8() {
        let bytes: [UInt8] = [0x45, 0x74, 0xE9, 0x20, 0x80, 0x20, 0x81, 0x92]

        #expect(LyricsBytes.decode(Data(bytes)) == "Eté € \u{81}’")
    }

    @Test func decodesUtf16AfterItsByteOrderMark() {
        let little: [UInt8] = [0xFF, 0xFE] + "Là".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        let big: [UInt8] = [0xFE, 0xFF] + "Là".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }

        #expect(LyricsBytes.decode(Data(little)) == "Là")
        #expect(LyricsBytes.decode(Data(big)) == "Là")
        // Un octet impair en queue tombe.
        #expect(LyricsBytes.decode(Data(little + [0x41])) == "Là")
    }

    /// La marque d'UTF-8 se décode, et la lecture la retire.
    @Test func leavesTheUtf8MarkToTheParser() {
        let text = LyricsBytes.decode(Data([0xEF, 0xBB, 0xBF] + Array("[00:01]a".utf8)))

        #expect(Lrc.parse(text) == .synced([SyncedLine(start: 1_000, text: "a")]))
    }
}
