import Foundation
import Testing
@testable import WaveFlow

/// Le choix entre les paroles embarquées d'un fichier et la lecture d'un
/// cadre `SYLT` (P2), sans AVFoundation : ce qu'il rend, la suite
/// `EmbeddedLyricsReaderTests` le mesure sur des fichiers fabriqués.
struct EmbeddedLyricsTests {

    // MARK: - Cadres SYLT

    /// Un cadre `SYLT` : encodage, langue, format, type, descripteur, puis
    /// les fragments.
    private func sylt(
        encoding: UInt8 = 3,
        format: UInt8 = 2,
        content: UInt8 = 1,
        descriptor: [UInt8] = [],
        _ fragments: [(String, UInt32)],
    ) -> Data {
        var bytes: [UInt8] = [encoding] + Array("fra".utf8) + [format, content]
        bytes += descriptor + terminator(encoding)
        for (text, instant) in fragments {
            bytes += encode(text, encoding) + terminator(encoding)
            bytes += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: instant >> $0) }
        }
        return Data(bytes)
    }

    private func terminator(_ encoding: UInt8) -> [UInt8] {
        encoding == 1 || encoding == 2 ? [0, 0] : [0]
    }

    private func encode(_ text: String, _ encoding: UInt8) -> [UInt8] {
        switch encoding {
        case 0: text.unicodeScalars.map { UInt8($0.value) }
        case 1: [0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        case 2: text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
        default: Array(text.utf8)
        }
    }

    @Test(arguments: [UInt8(0), 1, 2, 3])
    func decodesAFrameInEachEncoding(encoding: UInt8) {
        let frame = sylt(encoding: encoding, descriptor: encode("d", encoding), [("Été", 1_000), ("Deux", 2_500)])

        #expect(EmbeddedLyrics.decodeSylt(frame) == [
            SyncedLine(start: 1_000, text: "Été"),
            SyncedLine(start: 2_500, text: "Deux"),
        ])
    }

    /// UTF-16 sans marque : gros-boutiste, comme le veut la norme.
    @Test func readsUtf16WithoutAMarkAsBigEndian() {
        var bytes: [UInt8] = [1] + Array("fra".utf8) + [2, 1, 0, 0]
        bytes += "Là".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } + [0, 0, 0, 0, 0x03, 0xE8]

        #expect(EmbeddedLyrics.decodeSylt(Data(bytes)) == [SyncedLine(start: 1_000, text: "Là")])
    }

    /// Des syllabes horodatées : le saut de ligne en tête d'un fragment ouvre
    /// la ligne suivante, qui commence avec lui.
    @Test func groupsSyllablesIntoLines() {
        let frame = sylt([("Un ", 1_000), ("deux", 1_400), ("\nTrois ", 2_000), ("quatre", 2_300)])

        #expect(EmbeddedLyrics.decodeSylt(frame) == [
            SyncedLine(start: 1_000, text: "Un deux"),
            SyncedLine(start: 2_000, text: "Trois quatre"),
        ])
    }

    /// Regroupé, un fragment fait de sauts de ligne seuls est une ligne vide
    /// à lui seul, et le suivant ouvre une nouvelle ligne.
    @Test func keepsALineBreakFragmentAsAnEmptyLine() {
        let frame = sylt([("Un", 1_000), ("\n", 1_500), ("Deux", 2_000), ("\nTrois", 3_000)])

        #expect(EmbeddedLyrics.decodeSylt(frame)?.map(\.text) == ["Un", "", "Deux", "Trois"])
    }

    @Test func sortsLinesByInstant() {
        let frame = sylt([("b", 2_000), ("a", 1_000), ("c", 2_000)])

        #expect(EmbeddedLyrics.decodeSylt(frame)?.map(\.text) == ["a", "b", "c"])
    }

    /// Des trames MPEG au lieu de millisecondes, des accords au lieu de
    /// paroles, un cadre tronqué ou sans texte : rien.
    @Test func refusesWhatIsNotReadableLyrics() {
        #expect(EmbeddedLyrics.decodeSylt(sylt(format: 1, [("a", 1)])) == nil)
        #expect(EmbeddedLyrics.decodeSylt(sylt(content: 5, [("a", 1)])) == nil)
        #expect(EmbeddedLyrics.decodeSylt(sylt([("", 1)])) == nil)
        #expect(EmbeddedLyrics.decodeSylt(Data([3, 0x66, 0x72, 0x61, 2])) == nil)
        #expect(EmbeddedLyrics.decodeSylt(sylt(content: 2, [("a", 1)])) == [SyncedLine(start: 1, text: "a")])
    }

    /// Un fragment dont l'instant est coupé ne compte pas.
    @Test func dropsATruncatedFragment() {
        let frame = sylt([("a", 1_000)]) + Data([0x62, 0, 0, 0])

        #expect(EmbeddedLyrics.decodeSylt(frame) == [SyncedLine(start: 1_000, text: "a")])
    }

    @Test func refusesAFrameOverTheLimit() {
        let fragment = String(repeating: "a", count: 1_000)
        let count = EmbeddedLyrics.frameMax / 1_005 + 1
        let frame = sylt(Array(repeating: (fragment, UInt32(1)), count: count))

        #expect(frame.count > EmbeddedLyrics.frameMax)
        #expect(EmbeddedLyrics.decodeSylt(frame) == nil)
    }

    // MARK: - Choix

    /// Des synchronisées passent devant des simples, quel que soit l'ordre
    /// des tags ; un texte LRC compte comme synchronisé.
    @Test func prefersSyncedLyricsWhateverTheTagOrder() {
        let syltFrame = sylt([("Sylt", 1_000)])

        #expect(EmbeddedLyrics.lyrics(of: [.text("Simple"), .sylt(syltFrame)])
            == .synced([SyncedLine(start: 1_000, text: "Sylt")]))
        #expect(EmbeddedLyrics.lyrics(of: [.text("Simple"), .text("[00:02]Lrc")])
            == .synced([SyncedLine(start: 2_000, text: "Lrc")]))
    }

    /// La première feuille synchronisée l'emporte ; entre des simples, la
    /// première aussi.
    @Test func keepsTheFirstOfEachKind() {
        #expect(EmbeddedLyrics.lyrics(of: [.text("[00:01]a"), .text("[00:02]b")])
            == .synced([SyncedLine(start: 1_000, text: "a")]))
        #expect(EmbeddedLyrics.lyrics(of: [.text("Un"), .text(" "), .text("Deux")]) == .plain(["Un"]))
    }

    @Test func findsNothingInBlankCarriers() {
        #expect(EmbeddedLyrics.lyrics(of: []) == nil)
        #expect(EmbeddedLyrics.lyrics(of: [.text(""), .sylt(Data())]) == nil)
    }

    /// Le budget borne ce que décode un fichier, toutes entrées confondues :
    /// une entrée qui ne tient plus dans ce qui reste est passée sans être
    /// décodée, même si une plus petite après elle passe encore.
    @Test func skipsCarriersOverTheRemainingBudget() {
        let big = String(repeating: "a", count: EmbeddedLyrics.budget - 10)
        let overflow = "[00:01]" + String(repeating: "b", count: 20)

        #expect(EmbeddedLyrics.lyrics(of: [.text(big), .text(overflow), .text("[00:03]c")])
            == .synced([SyncedLine(start: 3_000, text: "c")]))
    }

    /// Une fois une feuille synchronisée trouvée, rien d'autre ne se décode.
    @Test func stopsAtTheFirstSyncedSheet() {
        var choice = EmbeddedLyrics.Choice()
        choice.offer(.text("[00:01]a"))
        #expect(choice.isSettled)

        choice.offer(.sylt(sylt([("b", 0)])))
        #expect(choice.result == .synced([SyncedLine(start: 1_000, text: "a")]))
    }
}
