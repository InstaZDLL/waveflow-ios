import Foundation
import Testing
@testable import WaveFlow

/// La copie du catalogue dans son vrai fichier (C1) : le contrat de toute
/// base, puis ce que le fichier fait de lui-même.
///
/// - Note: exclue du harnais Linux — `SQLite3` n'y est pas.
struct SQLiteCatalogCopyRepositoryTests {

    private let directory = FileManager.default.temporaryDirectory
        .appending(path: "CatalogCopyTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var file: URL { directory.appending(path: SQLiteCatalogCopyRepository.fileName) }
    private let account = CatalogCopyContract.account

    @Test(arguments: CatalogCopyContract.allCases)
    func keepsTheContract(_ clause: CatalogCopyContract) throws {
        defer { removeDirectory() }
        try clause.check(SQLiteCatalogCopyRepository(directory: directory))
    }

    /// Chaque champ revient, absent ou portant un caractère nul compris : une colonne décalée ne se verrait
    /// pas sur des lignes toutes pareilles.
    @Test func reopensWithEveryField() throws {
        defer { removeDirectory() }
        let bare = CopiedSong(
            song: RemoteSong(
                id: "nu", title: "N\u{0}ü", artist: nil, artistId: nil, album: nil, albumId: nil,
                year: nil, trackNumber: nil, discNumber: nil, durationMs: 1, artworkHash: nil,
            ),
            libraryID: "lib", artistIDs: [], otherCreditIDs: [], addedAtMs: nil, fullHash: nil,
        )
        let records = CatalogCopyContract.sample + CatalogRecords(songs: [bare])
        do {
            let first = SQLiteCatalogCopyRepository(directory: directory)
            _ = try CatalogCopyContract.published(first, first.lease(for: account), records, head: 42)
        }

        let copy = try SQLiteCatalogCopyRepository(directory: directory).copy(of: account)

        #expect(copy.libraries.map(\.cursor) == [42])
        #expect(Set(copy.records.songs) == Set(records.songs))
        #expect(copy.records.albums == records.albums)
        #expect(copy.records.artists == records.artists)
    }

    @Test func unreadableFileStartsEmptyAgain() throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 0x5A, count: 4_096).write(to: file)

        let repository = SQLiteCatalogCopyRepository(directory: directory)

        #expect(try repository.copy(of: account) == CatalogCopy())
        try repository.align([CatalogCopyContract.remote("lib")], lease: repository.lease(for: account))
        #expect(try repository.libraries(of: account).map(\.id) == ["lib"])
    }

    /// Une base d'une autre version de l'app : lisible, mais pas la nôtre.
    @Test func unknownTablesStartEmptyAgain() throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let older = try SQLiteDatabase(url: file)
            try older.execute("CREATE TABLE libraries (account TEXT, id TEXT)")
            try older.execute("INSERT INTO libraries VALUES ('\(account)', 'vieille')")
        }

        #expect(try SQLiteCatalogCopyRepository(directory: directory).libraries(of: account).isEmpty)
    }

    @Test func staysOutOfBackups() throws {
        defer { removeDirectory() }

        _ = try SQLiteCatalogCopyRepository(directory: directory).libraries(of: account)

        // Relu sur une URL neuve : celle d'une première lecture garde sa valeur.
        let fresh = URL(filePath: directory.path(percentEncoded: false), directoryHint: .isDirectory)
        #expect(try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }

    /// Tant qu'un autre compte a sa copie, le fichier reste, mais plus rien n'y
    /// dit ce que l'effacé écoutait, journal compris.
    @Test func erasedRowsAreOverwritten() throws {
        defer { removeDirectory() }
        let repository = SQLiteCatalogCopyRepository(directory: directory)
        for (name, title) in [(account, "Secret"), (CatalogCopyContract.other, "Gardé")] {
            let songs = (0..<400).map { CatalogCopyFixture.song("s\($0)", title: "\(title) \($0)") }
            _ = try CatalogCopyContract.published(
                repository, repository.lease(for: name), CatalogRecords(songs: songs), head: 1,
            )
        }

        try repository.erase(account)

        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
        let bytes = try names.reduce(into: Data()) { $0 += try Data(contentsOf: directory.appending(path: $1)) }
        #expect(bytes.range(of: Data("Gardé 7".utf8)) != nil)
        #expect(bytes.range(of: Data("Secret".utf8)) == nil)
    }

    /// Le dernier compte effacé emporte le fichier.
    @Test func lastErasureRemovesTheFile() throws {
        defer { removeDirectory() }
        let repository = SQLiteCatalogCopyRepository(directory: directory)
        for name in [account, CatalogCopyContract.other] {
            _ = try CatalogCopyContract.published(repository, repository.lease(for: name), CatalogCopyContract.sample, head: 1)
        }

        try repository.erase(account)
        #expect(FileManager.default.fileExists(atPath: file.path(percentEncoded: false)))
        try repository.erase(CatalogCopyContract.other)

        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false)).isEmpty)
        // Et la base resert.
        try repository.align([CatalogCopyContract.remote("lib")], lease: repository.lease(for: account))
        #expect(try repository.libraries(of: account).count == 1)
    }

    /// Effacer un compte qui n'a jamais rien copié ne crée pas de base.
    @Test func erasingNothingCreatesNothing() throws {
        defer { removeDirectory() }

        try SQLiteCatalogCopyRepository(directory: directory).erase(account)

        #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
    }

    /// Un échec au milieu d'une écriture ne laisse rien d'elle.
    @Test func failedTransactionLeavesNothing() throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try SQLiteDatabase(url: file)
        try database.execute("CREATE TABLE t (id INTEGER PRIMARY KEY)")

        #expect(throws: SQLiteFailure.self) {
            try database.transaction {
                try database.run("INSERT INTO t VALUES (?)", [1])
                try database.run("INSERT INTO t VALUES (?)", [1])
            }
        }

        #expect(try !database.prepare("SELECT 1 FROM t").hasRow([]))
    }

    private func removeDirectory() { try? FileManager.default.removeItem(at: directory) }
}
