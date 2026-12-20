import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce qu'AVFoundation rend des paroles embarquées, mesuré sur des fichiers
/// fabriqués par le test (P2) : ID3 en v2.2, v2.3 et v2.4 — `USLT`/`ULT`
/// en texte, `SYLT`/`SLT` en octets bruts —, `©lyr` d'un M4A en AAC et en
/// ALAC, commentaires Vorbis d'un FLAC.
///
/// Comme `LibraryScannerTests`, rien de binaire dans le dépôt : les MP3 sont
/// un en-tête ID3 écrit ici devant des trames MPEG de silence, les M4A du
/// silence d'`AVAudioFile` remuxé avec ses tags, le FLAC un silence
/// d'`AVAudioFile` dont le bloc de commentaires est réécrit ici.
///
/// - Note: exclue du harnais Linux, AVFoundation n'y existant pas.
struct EmbeddedLyricsReaderTests {

    private let folder: URL

    init() throws {
        folder = URL.temporaryDirectory.appending(path: "EmbeddedLyricsReaderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: - MP3

    /// Un `SYLT` passe devant un `USLT`, même placé après lui.
    @Test func prefersTheSyltFrameOfAnId3v24Tag() async throws {
        let url = try writeMP3(version: 4, frames: [
            ID3.frame("USLT", version: 4, ID3.uslt("Ligne une\nLigne deux")),
            ID3.frame("SYLT", version: 4, ID3.sylt([("Un", 1_000), ("Deux", 2_500)])),
        ])

        #expect(await EmbeddedLyricsReader.read(url) == .synced([
            SyncedLine(start: 1_000, text: "Un"),
            SyncedLine(start: 2_500, text: "Deux"),
        ]))
    }

    @Test func readsTheUsltFrameAsText() async throws {
        let url = try writeMP3(version: 4, frames: [ID3.frame("USLT", version: 4, ID3.uslt("Ligne une\n\nLigne deux"))])

        #expect(await EmbeddedLyricsReader.read(url) == .plain(["Ligne une", "", "Ligne deux"]))
    }

    /// Un `USLT` qui porte un LRC entier compte comme synchronisé.
    @Test func readsAnLrcStoredInTheUsltFrame() async throws {
        let url = try writeMP3(version: 4, frames: [ID3.frame("USLT", version: 4, ID3.uslt("[00:01.00]Une\n[00:02.50]Deux"))])

        #expect(await EmbeddedLyricsReader.read(url) == .synced([
            SyncedLine(start: 1_000, text: "Une"),
            SyncedLine(start: 2_500, text: "Deux"),
        ]))
    }

    /// ID3v2.3, en UTF-16 avec marque : le texte d'`USLT` comme les octets
    /// de `SYLT`.
    @Test func readsUtf16FramesOfAnId3v23Tag() async throws {
        let plain = try writeMP3(version: 3, frames: [ID3.frame("USLT", version: 3, ID3.uslt("Été", utf16: true))])
        let synced = try writeMP3(version: 3, frames: [
            ID3.frame("SYLT", version: 3, ID3.sylt([("Été", 1_000), ("Deux", 2_500)], utf16: true)),
        ])

        #expect(await EmbeddedLyricsReader.read(plain) == .plain(["Été"]))
        #expect(await EmbeddedLyricsReader.read(synced) == .synced([
            SyncedLine(start: 1_000, text: "Été"),
            SyncedLine(start: 2_500, text: "Deux"),
        ]))
    }

    /// ID3v2.2 nomme ses cadres en trois lettres : `ULT` et `SLT`, et ne
    /// connaît que Latin-1 et UTF-16. iOS 26.5 rend ces cadres sans
    /// identifiant, dans les deux encodages : seule la clé les désigne.
    @Test(arguments: [false, true])
    func readsTheThreeLetterFramesOfAnId3v22Tag(utf16: Bool) async throws {
        let text = ID3.uslt("Vieux tag", utf16: utf16)
        let timed = ID3.sylt([("Vieux", 500)], utf16: utf16)
        let plain = try writeMP3(version: 2, frames: [ID3.frame("ULT", version: 2, utf16 ? text : ID3.latin1(text))])
        let synced = try writeMP3(version: 2, frames: [ID3.frame("SLT", version: 2, utf16 ? timed : ID3.latin1(timed))])

        #expect(await EmbeddedLyricsReader.read(plain) == .plain(["Vieux tag"]))
        #expect(await EmbeddedLyricsReader.read(synced) == .synced([SyncedLine(start: 500, text: "Vieux")]))
    }

    @Test func findsNothingInAnMp3WithoutLyrics() async throws {
        let url = try writeMP3(version: 4, frames: [ID3.frame("TIT2", version: 4, [3] + Array("Titre".utf8))])

        #expect(await EmbeddedLyricsReader.read(url) == nil)
    }

    // MARK: - M4A

    @Test func readsTheLyricsAtomOfAnAacFile() async throws {
        let url = try await writeM4A(format: kAudioFormatMPEG4AAC, lyrics: "[00:01.00]Une\n[00:02.50]Deux")

        #expect(await EmbeddedLyricsReader.read(url) == .synced([
            SyncedLine(start: 1_000, text: "Une"),
            SyncedLine(start: 2_500, text: "Deux"),
        ]))
    }

    @Test func readsTheLyricsAtomOfAnAlacFile() async throws {
        let url = try await writeM4A(format: kAudioFormatAppleLossless, lyrics: "Sans perte\nDeux")

        #expect(await EmbeddedLyricsReader.read(url) == .plain(["Sans perte", "Deux"]))
    }

    // MARK: - FLAC

    /// La clé `lyrics` en minuscules : la norme Vorbis ne fixe pas la casse.
    @Test func readsTheLyricsCommentOfAFlacFile() async throws {
        let url = try writeFLAC(comments: ["TITLE=Titre", "lyrics=[00:01.00]Une\n[00:02.50]Deux"])

        #expect(await EmbeddedLyricsReader.read(url) == .synced([
            SyncedLine(start: 1_000, text: "Une"),
            SyncedLine(start: 2_500, text: "Deux"),
        ]))
    }

    @Test func readsTheUnsyncedLyricsCommentOfAFlacFile() async throws {
        let url = try writeFLAC(comments: ["UNSYNCEDLYRICS=Simple\nDeux"])

        #expect(await EmbeddedLyricsReader.read(url) == .plain(["Simple", "Deux"]))
    }

    /// Un autre commentaire ne passe pas pour des paroles.
    @Test func ignoresOtherFlacComments() async throws {
        let url = try writeFLAC(comments: ["TITLE=Pas des paroles", "COMMENT=Non plus"])

        #expect(await EmbeddedLyricsReader.read(url) == nil)
    }

    // MARK: - Illisible

    @Test func findsNothingInAnUnreadableFile() async throws {
        let url = folder.appending(path: "menteur.mp3")
        try Data("ceci n'est pas de l'audio".utf8).write(to: url)

        #expect(await EmbeddedLyricsReader.read(url) == nil)
        #expect(await EmbeddedLyricsReader.read(folder.appending(path: "absent.mp3")) == nil)
    }

    // MARK: - Fabrication

    private func writeMP3(version: UInt8, frames: [[UInt8]]) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).mp3")
        let body = frames.flatMap(\.self)
        let tag = Array("ID3".utf8) + [version, 0, 0] + ID3.syncsafe(body.count) + body
        try Data(tag + ID3.silentFrames(60)).write(to: url)
        return url
    }

    private func writeM4A(format: AudioFormatID, lyrics: String) async throws -> URL {
        let source = folder.appending(path: "\(UUID().uuidString)-source.m4a")
        try Self.writeSilence(to: source, format: format)
        let url = folder.appending(path: "\(UUID().uuidString).m4a")
        let item = AVMutableMetadataItem()
        item.identifier = .iTunesMetadataLyrics
        item.value = lyrics as NSString
        item.extendedLanguageTag = "und"
        let session = try #require(
            AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough),
        )
        session.metadata = [item]
        try await session.export(to: url, as: .m4a)
        return url
    }

    /// Un FLAC de silence, dont le bloc de commentaires Vorbis est remplacé
    /// par `comments` — `AVAudioFile` n'en écrit pas.
    private func writeFLAC(comments: [String]) throws -> URL {
        let url = folder.appending(path: "\(UUID().uuidString).flac")
        try Self.writeSilence(to: url, format: kAudioFormatFLAC)
        let bytes = [UInt8](try Data(contentsOf: url))
        try #require(Array(bytes.prefix(4)) == Array("fLaC".utf8))

        var blocks: [(type: UInt8, body: [UInt8])] = []
        var index = 4
        var last = false
        while !last {
            let header = bytes[index]
            last = header & 0x80 != 0
            let length = Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            blocks.append((header & 0x7F, Array(bytes[(index + 4)..<(index + 4 + length)])))
            index += 4 + length
        }
        let audio = bytes[index...]

        var vorbis = Self.littleEndian(4) + Array("test".utf8) + Self.littleEndian(comments.count)
        for comment in comments { vorbis += Self.littleEndian(comment.utf8.count) + Array(comment.utf8) }
        blocks.removeAll { $0.type == 4 }
        // Après STREAMINFO, qui doit rester le premier bloc.
        blocks.insert((4, vorbis), at: 1)

        var out = Array("fLaC".utf8)
        for (rank, block) in blocks.enumerated() {
            out.append(block.type | (rank == blocks.count - 1 ? 0x80 : 0))
            out += [16, 8, 0].map { UInt8(truncatingIfNeeded: block.body.count >> $0) } + block.body
        }
        try Data(out + audio).write(to: url)
        return url
    }

    private static func littleEndian(_ value: Int) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    private static func writeSilence(to url: URL, format: AudioFormatID) throws {
        var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 1]
        if format != kAudioFormatMPEG4AAC { settings[AVEncoderBitDepthHintKey] = 16 }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(0.4 * file.processingFormat.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
    }
}

/// L'écriture d'un tag ID3, juste ce qu'il faut aux tests.
private enum ID3 {

    /// Un cadre : identifiant, taille, drapeaux (v2.3, v2.4), corps. La
    /// taille est « synchsafe » en v2.4, sur quatre octets en v2.3, sur trois
    /// en v2.2, qui n'a pas de drapeaux.
    static func frame(_ id: String, version: UInt8, _ body: [UInt8]) -> [UInt8] {
        switch version {
        case 2: Array(id.utf8) + [16, 8, 0].map { UInt8(truncatingIfNeeded: body.count >> $0) } + body
        case 3: Array(id.utf8) + bigEndian(body.count) + [0, 0] + body
        default: Array(id.utf8) + syncsafe(body.count) + [0, 0] + body
        }
    }

    /// Un `USLT` : encodage, langue, descripteur vide, texte.
    static func uslt(_ text: String, utf16: Bool = false) -> [UInt8] {
        utf16
            ? [1] + Array("fra".utf8) + encodeUtf16("") + [0, 0] + encodeUtf16(text)
            : [3] + Array("fra".utf8) + [0] + Array(text.utf8)
    }

    /// Un `SYLT` en millisecondes, de paroles.
    static func sylt(_ lines: [(String, Int)], utf16: Bool = false) -> [UInt8] {
        var body: [UInt8] = [utf16 ? 1 : 3] + Array("fra".utf8) + [2, 1]
        body += utf16 ? encodeUtf16("") + [0, 0] : [0]
        for (text, start) in lines {
            body += utf16 ? encodeUtf16(text) + [0, 0] : Array(text.utf8) + [0]
            body += bigEndian(start)
        }
        return body
    }

    /// Le même corps, annoncé en Latin-1 plutôt qu'en UTF-8 : les octets d'un
    /// texte ASCII ne changent pas.
    static func latin1(_ body: [UInt8]) -> [UInt8] { [0] + body.dropFirst() }

    static func syncsafe(_ value: Int) -> [UInt8] {
        [21, 14, 7, 0].map { UInt8(truncatingIfNeeded: value >> $0) & 0x7F }
    }

    static func bigEndian(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    /// UTF-16 petit-boutiste, marque en tête.
    static func encodeUtf16(_ text: String) -> [UInt8] {
        [0xFF, 0xFE] + text.utf16.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)] }
    }

    /// Des trames MPEG-1 Layer III de 128 kbit/s à 44,1 kHz, mono, à zéro :
    /// du silence qu'AVFoundation ouvre comme un MP3.
    static func silentFrames(_ count: Int) -> [UInt8] {
        let frame: [UInt8] = [0xFF, 0xFB, 0x90, 0xC4] + [UInt8](repeating: 0, count: 417 - 4)
        return (0..<count).flatMap { _ in frame }
    }
}
