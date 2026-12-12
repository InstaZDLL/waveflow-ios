import Foundation
import Testing
@testable import WaveFlow

/// Le cache disque des pochettes du serveur : quelles empreintes il accepte,
/// où il range chaque fichier, et ce qu'il relit.
struct ArtworkDiskCacheTests {

    private let server = URL(string: "https://music.example.com")!
    private let hash = "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"

    // MARK: - Empreintes

    @Test func acceptsTheServersHexadecimalHash() {
        #expect(ArtworkDiskCache.validHash(hash) == hash)
        #expect(ArtworkDiskCache.validHash("Abc_09-z") == "Abc_09-z")
    }

    /// Pas d'empreinte, pas de pochette : ni requête ni fichier.
    @Test func refusesAMissingHash() {
        #expect(ArtworkDiskCache.validHash(nil) == nil)
        #expect(ArtworkDiskCache.validHash("") == nil)
    }

    /// L'empreinte devient un segment de chemin et un nom de fichier : rien
    /// qui puisse en sortir.
    @Test func refusesAHashThatWouldLeaveItsSegment() {
        for hostile in ["../albums", "a/b", "a%2Fb", "..", ".", "a b", "é", "a?b", "a#b"] {
            #expect(ArtworkDiskCache.validHash(hostile) == nil, "\(hostile)")
        }
    }

    @Test func refusesAnOverlongHash() {
        #expect(ArtworkDiskCache.validHash(String(repeating: "a", count: 128)) != nil)
        #expect(ArtworkDiskCache.validHash(String(repeating: "a", count: 129)) == nil)
    }

    // MARK: - Emplacements

    /// Un dossier par serveur : une empreinte annoncée par un serveur ne fait
    /// pas afficher le fichier d'un autre — même hôte en HTTP, autre port, ou
    /// ponctuation qui se confondrait une fois remplacée.
    @Test func keepsEachServerInItsOwnFolder() {
        let cache = ArtworkDiskCache(directory: URL(fileURLWithPath: "/cache"))
        let servers = [
            "https://music.example.com",
            "http://music.example.com",
            "https://music.example.com:8443",
            "https://a-b.example.com",
            "https://a_b.example.com",
        ].map { URL(string: $0)! }

        let folders = servers.map { cache.fileURL(hash: hash, server: $0).deletingLastPathComponent() }

        #expect(Set(folders).count == servers.count)
        for folder in folders {
            #expect(folder.deletingLastPathComponent().path == "/cache")
        }
    }

    /// Les noms qui tenaient restent ceux d'avant : aucun cache existant
    /// n'est perdu par la borne de longueur.
    @Test func keepsTheEscapedFolderOfAnOrdinaryServer() {
        let cache = ArtworkDiskCache(directory: URL(fileURLWithPath: "/cache"))

        #expect(folderName(cache, server) == "https%3A%2F%2Fmusic%2Eexample%2Ecom")
    }

    /// Le nom échappé qui tient tout juste en 255 octets est gardé tel quel ;
    /// un octet de plus et il passe à la forme fixe.
    @Test func keepsTheEscapedFolderUpTo255Bytes() {
        let cache = ArtworkDiskCache(directory: URL(fileURLWithPath: "/cache"))
        let fitting = folderName(cache, Self.longServer(lastLabel: 43))
        let overflowing = folderName(cache, Self.longServer(lastLabel: 44))

        #expect(fitting.utf8.count == 255)
        #expect(fitting.hasPrefix("https%3A%2F%2F"))
        #expect(overflowing.utf8.count <= 255)
        #expect(overflowing.hasPrefix("_"))
    }

    /// Deux origines démesurées gardent chacune leur dossier.
    @Test func keepsTwoOverlongServersApart() {
        let cache = ArtworkDiskCache(directory: URL(fileURLWithPath: "/cache"))

        #expect(folderName(cache, Self.longServer(lastLabel: 53)) != folderName(cache, Self.longServer(lastLabel: 52)))
    }

    @Test func namesTheFileAfterTheHash() {
        let cache = ArtworkDiskCache(directory: URL(fileURLWithPath: "/cache"))

        #expect(cache.fileURL(hash: hash, server: server).lastPathComponent == hash)
    }

    // MARK: - Lecture et écriture

    @Test func findsNothingBeforeTheFirstWrite() throws {
        try withTemporaryCache { cache in
            #expect(cache.existingFile(hash: hash, server: server) == nil)
        }
    }

    @Test func readsBackWhatItStored() throws {
        try withTemporaryCache { cache in
            let written = try cache.store(Data("image".utf8), hash: hash, server: server)

            #expect(cache.existingFile(hash: hash, server: server) == written)
            #expect(try Data(contentsOf: written) == Data("image".utf8))
        }
    }

    /// Le fichier d'un serveur ne répond pas pour un autre.
    @Test func doesNotFindAnotherServersFile() throws {
        try withTemporaryCache { cache in
            try cache.store(Data("image".utf8), hash: hash, server: server)

            #expect(cache.existingFile(hash: hash, server: URL(string: "https://autre.example.com")!) == nil)
        }
    }

    /// Un hôte valide dont l'origine échappée dépasse 255 octets — libellés
    /// de 63, 63, 63 et 53 signes, 265 octets en https — s'écrit et se relit.
    @Test func storesTheArtworkOfAServerWithAnOverlongHost() throws {
        try withTemporaryCache { cache in
            let longServer = Self.longServer(lastLabel: 53)
            let written = try cache.store(Data("image".utf8), hash: hash, server: longServer)

            #expect(cache.existingFile(hash: hash, server: longServer) == written)
            #expect(try Data(contentsOf: written) == Data("image".utf8))
            #expect(folderName(cache, longServer).utf8.count <= 255)
        }
    }

    /// `https://` puis trois libellés de 63 signes et un dernier de
    /// `lastLabel` : 14 octets d'échappement pour le schéma, 3 par point.
    private static func longServer(lastLabel: Int) -> URL {
        let labels = ["a", "b", "c"].map { String(repeating: $0, count: 63) }
            + [String(repeating: "d", count: lastLabel)]
        return URL(string: "https://" + labels.joined(separator: "."))!
    }

    private func folderName(_ cache: ArtworkDiskCache, _ server: URL) -> String {
        cache.fileURL(hash: hash, server: server).deletingLastPathComponent().lastPathComponent
    }

    /// Un cache dans un dossier temporaire à lui, effacé après le test.
    private func withTemporaryCache(_ body: (ArtworkDiskCache) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ArtworkDiskCacheTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(ArtworkDiskCache(directory: directory))
    }
}
