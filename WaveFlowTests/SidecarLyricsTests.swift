import Foundation
import Testing
@testable import WaveFlow

/// Le `.lrc` posé à côté d'un fichier de l'appareil (P3), lu dans un dossier
/// temporaire propre à chaque test — jamais le vrai `Documents`.
struct SidecarLyricsTests {

    private let folder: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("SidecarLyricsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func audio(_ name: String) -> URL {
        folder.appendingPathComponent(name)
    }

    private func write(_ data: Data, as name: String) throws {
        try data.write(to: folder.appendingPathComponent(name))
    }

    @Test func looksForTheSameNameWithTheLrcExtension() {
        let candidates = SidecarLyrics.candidates(for: audio("Chanson.v2.m4a"))

        #expect(candidates.map(\.lastPathComponent) == ["Chanson.v2.lrc", "Chanson.v2.LRC"])
        #expect(candidates.allSatisfy { $0.deletingLastPathComponent().path == folder.path })
    }

    /// Sans extension, ou un nom caché, il n'y a pas de « même nom ».
    @Test(arguments: ["Chanson", ".m4a"])
    func looksForNothingWithoutAnExtension(name: String) {
        #expect(SidecarLyrics.candidates(for: audio(name)).isEmpty)
    }

    @Test func readsTheLrcNextToTheFile() async throws {
        try write(Data("[00:01.00]Été\n[00:02.00]Deux".utf8), as: "Chanson.lrc")

        let lyrics = await SidecarLyrics.read(nextTo: audio("Chanson.mp3"))

        #expect(lyrics == .synced([SyncedLine(start: 1_000, text: "Été"), SyncedLine(start: 2_000, text: "Deux")]))
    }

    /// Les `.lrc` écrits sous Windows : ni UTF-8, ni marque.
    @Test func readsAWindows1252File() async throws {
        try write(Data([0x5B, 0x30, 0x30, 0x3A, 0x30, 0x31, 0x5D, 0x45, 0x74, 0xE9]), as: "Chanson.lrc")

        #expect(await SidecarLyrics.read(nextTo: audio("Chanson.flac")) == .synced([SyncedLine(start: 1_000, text: "Eté")]))
    }

    @Test func readsAnUppercaseExtension() async throws {
        try write(Data("Paroles".utf8), as: "Chanson.LRC")

        #expect(await SidecarLyrics.read(nextTo: audio("Chanson.mp3")) == .plain(["Paroles"]))
    }

    @Test func findsNothingWithoutAFile() async {
        #expect(await SidecarLyrics.read(nextTo: audio("Chanson.mp3")) == nil)
    }

    /// Un dossier qui porte le nom n'est pas un fichier de paroles.
    @Test func ignoresADirectoryWithTheName() async throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Chanson.lrc"), withIntermediateDirectories: false)

        #expect(await SidecarLyrics.read(nextTo: audio("Chanson.mp3")) == nil)
    }

    /// 1 Mio se lit ; un octet de plus, ce ne sont pas des paroles.
    @Test func readsUpToTheLimitAndNothingBeyond() throws {
        let limit = Data(repeating: 0x61, count: SidecarLyrics.maxBytes)
        try write(limit, as: "Juste.lrc")
        try write(limit + Data([0x61]), as: "Trop.lrc")

        #expect(SidecarLyrics.readBounded(folder.appendingPathComponent("Juste.lrc"))?.count == SidecarLyrics.maxBytes)
        #expect(SidecarLyrics.readBounded(folder.appendingPathComponent("Trop.lrc")) == nil)
    }
}
