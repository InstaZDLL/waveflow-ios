import Foundation
import SQLite3

/// La copie du catalogue dans sa propre base SQLite, `CatalogCopy.sqlite`.
///
/// SQLite plutôt que SwiftData, qui range le reste : la copie se vide et se
/// publie par dizaines de milliers de lignes, hors du fil principal, avec des
/// requêtes qui comparent deux tables. Ce sont celles d'Android.
///
/// Rien ici ne vient de l'utilisateur, tout se redemande au serveur (C1). La
/// base n'a donc pas de migration : un fichier illisible, ou dont les tables
/// ne sont pas exactement celles d'ici, se supprime et se recrée vide. Changer
/// une table suffit, sans numéro de version à avancer.
///
/// Elle s'ouvre au premier usage, et se rouvre à l'usage suivant si elle a
/// échoué : un disque plein au lancement ne la condamne pas pour la journée.
///
/// `@unchecked Sendable` : tout son état ne se touche que sous `lock`.
nonisolated final class SQLiteCatalogCopyRepository: CatalogCopyRepository, @unchecked Sendable {

    /// Le dossier de la base, à part du reste pour s'exclure d'un bloc des
    /// sauvegardes de l'appareil (C1). Pas `Caches`, que le système vide sans
    /// prévenir : il faudrait relire tout le catalogue.
    static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "CatalogCopy", directoryHint: .isDirectory)
    }

    static let fileName = "CatalogCopy.sqlite"

    /// La base et ses annexes : l'une ne va jamais sans les autres.
    private static let fileNames = [fileName, "\(fileName)-wal", "\(fileName)-shm"]

    private let directory: URL
    private let lock = NSLock()
    private var opened: SQLiteDatabase?
    private var epochs: [String: Int] = [:]

    init(directory: URL = defaultDirectory) {
        self.directory = directory
    }

    // MARK: - Bibliothèques

    func lease(for account: String) -> CatalogCopyLease {
        lock.withLock { CatalogCopyLease(account: account, epoch: epochs[account, default: 0]) }
    }

    func libraries(of account: String) throws -> [CopiedLibrary] {
        try reading { try Self.libraries(of: account, in: $0) }
    }

    func align(_ present: [RemoteLibrary], lease: CatalogCopyLease) throws {
        try writing(lease) { database in
            let known = try Self.libraries(of: lease.account, in: database)
            let ids = Set(present.map(\.id))
            for gone in known where !ids.contains(gone.id) {
                try Self.drop(gone.copy, in: database)
                try Self.drop(gone.draft, in: database)
                try database.run("DELETE FROM libraries WHERE account = ? AND id = ?", [lease.account, gone.id])
            }
            for library in present {
                let before = known.first { $0.id == library.id }
                if before?.name == library.name { continue }
                var kept = before ?? CopiedLibrary(account: lease.account, id: library.id, name: library.name)
                kept.name = library.name
                try Self.keep(kept, in: database)
            }
        }
    }

    // MARK: - Relevé complet

    func beginSurvey(of library: CopiedLibrary, head: Int64, lease: CatalogCopyLease) throws -> CopiedLibrary {
        try writing(lease) { database in
            try Self.drop(library.draft, in: database)
            var last: Int64 = 0
            try database.prepare("SELECT MAX(MAX(COALESCE(copy, 0), COALESCE(draft, 0))) FROM libraries").rows {
                last = $0.integer(0) ?? 0
            }
            var begun = library
            begun.clearDraft()
            begun.draft = last + 1
            begun.head = head
            try Self.keep(begun, in: database)
            return begun
        }
    }

    func abandonSurvey(of library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) { database in
            try Self.drop(library.draft, in: database)
            var left = library
            left.clearDraft()
            try Self.keep(left, in: database)
        }
    }

    func writePage(_ records: CatalogRecords, advancing library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) { database in
            guard let draft = library.draft else { return }
            try Self.insert(records, under: draft, in: database)
            try Self.keep(library, in: database)
        }
    }

    func publish(_ library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) { database in
            guard let draft = library.draft else { return }
            try Self.detachAbsent(draft, in: database)
            try Self.removeOrphans(draft, in: database)
            try Self.drop(library.copy, in: database)
            try Self.keep(library.published, in: database)
        }
    }

    // MARK: - Flux

    func markStale(_ library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) { database in
            var stale = library
            stale.isStale = true
            try Self.keep(stale, in: database)
        }
    }

    func apply(
        _ records: CatalogRecords,
        removing removed: CatalogRecordIDs,
        advancing library: CopiedLibrary,
        isLast: Bool,
        lease: CatalogCopyLease,
    ) throws {
        try writing(lease) { database in
            guard let copy = library.copy else { return }
            try Self.insert(records, under: copy, in: database)
            try Self.delete(removed.songs, from: "songs", copy, in: database)
            try Self.delete(removed.albums, from: "albums", copy, in: database)
            try Self.delete(removed.artists, from: "artists", copy, in: database)
            try Self.detachAbsent(copy, in: database)
            if isLast { try Self.removeOrphans(copy, in: database) }
            try Self.keep(library, in: database)
        }
    }

    func missing(_ ids: CatalogRecordIDs, in library: CopiedLibrary) throws -> CatalogRecordIDs {
        try reading { database in
            // Sans copie, aucun relevé ne porte ce numéro : tout manque.
            let copy = library.copy ?? 0
            let albums = try database.prepare("SELECT 1 FROM albums WHERE survey = ? AND id = ?")
            let artists = try database.prepare("SELECT 1 FROM artists WHERE survey = ? AND id = ?")
            return CatalogRecordIDs(
                albums: try ids.albums.filter { try !albums.hasRow([copy, $0]) },
                artists: try ids.artists.filter { try !artists.hasRow([copy, $0]) },
            )
        }
    }

    // MARK: - Lecture

    func copy(of account: String) throws -> CatalogCopy {
        try reading { database in
            let libraries = try Self.libraries(of: account, in: database)
            var records = CatalogRecords()
            for library in libraries {
                guard let copy = library.copy else { continue }
                try Self.read(copy, of: library.id, into: &records, in: database)
            }
            return CatalogCopy(libraries: libraries, records: records)
        }
    }

    // MARK: - Effacement

    func erase(_ account: String) throws {
        try lock.withLock {
            // D'abord, même si la suite échoue : ce qu'une relève en vol a lu
            // ne s'écrira plus.
            epochs[account, default: 0] += 1
            // Jamais ouverte sur cet appareil : ne pas la créer pour la vider.
            guard opened != nil || Self.fileNames.contains(where: { exists($0) }) else { return }
            let isEmpty = try withDatabase { database in
                try database.transaction {
                    for library in try Self.libraries(of: account, in: database) {
                        try Self.drop(library.copy, in: database)
                        try Self.drop(library.draft, in: database)
                    }
                    try database.run("DELETE FROM libraries WHERE account = ?", [account])
                    return try !database.prepare("SELECT 1 FROM libraries LIMIT 1").hasRow([])
                }
            }
            // Au mieux, les lignes étant déjà effacées : sans autre compte, le
            // fichier s'en va ; sinon le journal, qui porte encore ce qu'elles
            // étaient, se range dans la base et se vide.
            if isEmpty {
                try? removeFiles()
            } else {
                try? withDatabase { try $0.execute("PRAGMA wal_checkpoint(TRUNCATE)") }
            }
        }
    }

    // MARK: - Ouverture

    private func reading<Result>(_ work: (SQLiteDatabase) throws -> Result) throws -> Result {
        try lock.withLock { try withDatabase(work) }
    }

    private func writing<Result>(
        _ lease: CatalogCopyLease,
        _ work: (SQLiteDatabase) throws -> Result,
    ) throws -> Result {
        try lock.withLock {
            guard epochs[lease.account, default: 0] == lease.epoch else { throw CatalogCopyErased() }
            return try withDatabase { database in try database.transaction { try work(database) } }
        }
    }

    /// Passe la base à `work`, ouverte s'il le faut. Un fichier qui se révèle
    /// abîmé en chemin s'en va aussi : l'usage suivant repart d'une base vide.
    private func withDatabase<Result>(_ work: (SQLiteDatabase) throws -> Result) throws -> Result {
        let database = try openedDatabase()
        do {
            return try work(database)
        } catch let failure as SQLiteFailure where failure.isUnusableFile {
            try? removeFiles()
            throw failure
        }
    }

    private func openedDatabase() throws -> SQLiteDatabase {
        if let opened { return opened }
        let database: SQLiteDatabase
        do {
            database = try open()
        } catch let failure as SQLiteFailure where failure.isUnusableFile {
            try removeFiles()
            database = try open()
        }
        opened = database
        return database
    }

    private func open() throws -> SQLiteDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Avant le premier fichier. Au mieux, et reposée à chaque ouverture :
        // une copie restaurée d'une sauvegarde serait vieille, pas fausse, et
        // le flux la rattrape.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = directory
        try? excluded.setResourceValues(values)

        let database = try SQLiteDatabase(url: directory.appending(path: Self.fileName))
        // Une lecture ne gêne pas l'écriture, et une page écrite ne force pas
        // le disque à tout ranger : la perte des dernières pages ne coûterait
        // que de les relire.
        try database.execute("PRAGMA journal_mode = WAL")
        try database.execute("PRAGMA synchronous = NORMAL")
        // Ce qui s'efface s'écrase : le réglage d'iOS laisse des lignes
        // lisibles dans les pages libérées, et l'effacement d'un compte les
        // promet parties.
        try database.execute("PRAGMA secure_delete = ON")
        var tables: Set<String> = []
        try database.prepare("SELECT sql FROM sqlite_master WHERE type = 'table'").rows { row in
            if let sql = row.text(0) { tables.insert(sql) }
        }
        if tables.isEmpty {
            try database.transaction { for table in Self.tables { try database.execute(table) } }
        } else if tables != Set(Self.tables) {
            throw SQLiteFailure.unknownTables
        }
        return database
    }

    /// Ferme la base, puis la supprime avec ses annexes. La base d'abord :
    /// sans son journal, elle rendrait ce qu'il venait d'en effacer, alors que
    /// SQLite écarte de lui-même un journal sans base.
    private func removeFiles() throws {
        opened = nil
        for name in Self.fileNames where exists(name) {
            try FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appending(path: name).path(percentEncoded: false))
    }
}

private nonisolated extension SQLiteFailure {

    /// Une base lisible, mais d'une autre version de l'app : inutilisable au
    /// même titre qu'un fichier abîmé.
    static let unknownTables = SQLiteFailure(code: SQLITE_NOTADB)
}

// MARK: - Requêtes

private nonisolated extension SQLiteCatalogCopyRepository {

    /// Les tables, mot pour mot telles que SQLite les garde : c'est à ce texte
    /// qu'une base se reconnaît.
    ///
    /// Les lignes ne portent que leur numéro de relevé, unique dans la base ;
    /// le compte et la bibliothèque sont ceux de la ligne de `libraries` qui
    /// le montre. Les répéter sur 20 000 titres coûterait des mégaoctets.
    static let tables = [
        """
        CREATE TABLE libraries (account TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, \
        cursor INTEGER, copy INTEGER, is_stale INTEGER NOT NULL, draft INTEGER, head INTEGER, \
        songs_read INTEGER NOT NULL, songs_done INTEGER NOT NULL, \
        albums_read INTEGER NOT NULL, albums_done INTEGER NOT NULL, \
        artists_read INTEGER NOT NULL, artists_done INTEGER NOT NULL, \
        PRIMARY KEY (account, id)) WITHOUT ROWID
        """,
        """
        CREATE TABLE songs (survey INTEGER NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, \
        artist TEXT, artist_id TEXT, album TEXT, album_id TEXT, year INTEGER, track INTEGER, disc INTEGER, \
        duration_ms INTEGER NOT NULL, artwork_hash TEXT, artist_ids TEXT NOT NULL, other_credit_ids TEXT NOT NULL, \
        added_at INTEGER, full_hash TEXT, PRIMARY KEY (survey, id)) WITHOUT ROWID
        """,
        """
        CREATE TABLE albums (survey INTEGER NOT NULL, id TEXT NOT NULL, title TEXT NOT NULL, \
        artist TEXT, artist_id TEXT, artist_ids TEXT NOT NULL, year INTEGER, release_group TEXT NOT NULL, \
        added_at INTEGER, artwork_hash TEXT, PRIMARY KEY (survey, id)) WITHOUT ROWID
        """,
        """
        CREATE TABLE artists (survey INTEGER NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, \
        artwork_hash TEXT, PRIMARY KEY (survey, id)) WITHOUT ROWID
        """,
    ]

    static func libraries(of account: String, in database: SQLiteDatabase) throws -> [CopiedLibrary] {
        var libraries: [CopiedLibrary] = []
        try database.prepare("""
            SELECT id, name, cursor, copy, is_stale, draft, head, songs_read, songs_done, \
            albums_read, albums_done, artists_read, artists_done FROM libraries WHERE account = ? ORDER BY id
            """).rows([account]) { row in
            var library = CopiedLibrary(account: account, id: row.text(0) ?? "", name: row.text(1) ?? "")
            library.cursor = row.integer(2)
            library.copy = row.integer(3)
            library.isStale = row.flag(4)
            library.draft = row.integer(5)
            library.head = row.integer(6)
            for (list, column) in zip(CatalogList.allCases, [Int32(7), 9, 11]) {
                library[list] = CopiedLibrary.Progress(read: Int(row.integer(column) ?? 0), isDone: row.flag(column + 1))
            }
            libraries.append(library)
        }
        return libraries
    }

    static func keep(_ library: CopiedLibrary, in database: SQLiteDatabase) throws {
        try database.run("INSERT OR REPLACE INTO libraries VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", [
            library.account, library.id, library.name, library.cursor, library.copy, library.isStale,
            library.draft, library.head,
            library.songs.read, library.songs.isDone,
            library.albums.read, library.albums.isDone,
            library.artists.read, library.artists.isDone,
        ])
    }

    static func insert(_ records: CatalogRecords, under survey: Int64, in database: SQLiteDatabase) throws {
        let songs = try database.prepare(
            "INSERT OR REPLACE INTO songs VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
        )
        for copied in records.songs {
            let song = copied.song
            try songs.run([
                survey, song.id, song.title, song.artist, song.artistId, song.album, song.albumId,
                song.year, song.trackNumber, song.discNumber, song.durationMs, song.artworkHash,
                joined(copied.artistIDs), joined(copied.otherCreditIDs), copied.addedAtMs, copied.fullHash,
            ])
        }
        let albums = try database.prepare("INSERT OR REPLACE INTO albums VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)")
        for album in records.albums {
            try albums.run([
                survey, album.id, album.title, album.artist, album.artistId, joined(album.artistIDs),
                album.year, album.releaseGroup.rawValue, album.addedAtMs, album.artworkHash,
            ])
        }
        let artists = try database.prepare("INSERT OR REPLACE INTO artists VALUES (?, ?, ?, ?)")
        for artist in records.artists {
            try artists.run([survey, artist.id, artist.name, artist.artworkHash])
        }
    }

    /// - Parameter table: une des tables d'ici, jamais un texte venu d'ailleurs.
    static func delete(_ ids: Set<String>, from table: String, _ survey: Int64, in database: SQLiteDatabase) throws {
        let statement = try database.prepare("DELETE FROM \(table) WHERE survey = ? AND id = ?")
        for id in ids { try statement.run([survey, id]) }
    }

    static func drop(_ survey: Int64?, in database: SQLiteDatabase) throws {
        guard let survey else { return }
        for table in ["songs", "albums", "artists"] {
            try database.run("DELETE FROM \(table) WHERE survey = ?", [survey])
        }
    }

    /// Une ligne ne cite pas un album ou un artiste que la copie n'a pas ; son
    /// nom, lui, reste (C4).
    static func detachAbsent(_ survey: Int64, in database: SQLiteDatabase) throws {
        for (table, column, cited) in [
            ("songs", "album_id", "albums"), ("songs", "artist_id", "artists"), ("albums", "artist_id", "artists"),
        ] {
            try database.run("""
                UPDATE \(table) SET \(column) = NULL WHERE survey = ?1 AND \(column) IS NOT NULL \
                AND \(column) NOT IN (SELECT id FROM \(cited) WHERE survey = ?1)
                """, [survey])
        }
    }

    /// Retire les albums sans titre, puis les artistes que plus rien ne cite,
    /// dans cet ordre : un album vide ne retient pas son artiste (C3, C4).
    static func removeOrphans(_ survey: Int64, in database: SQLiteDatabase) throws {
        try database.run("""
            DELETE FROM albums WHERE survey = ?1 AND id NOT IN \
            (SELECT album_id FROM songs WHERE survey = ?1 AND album_id IS NOT NULL)
            """, [survey])
        var cited: Set<String> = []
        try database.prepare("SELECT DISTINCT artist_ids FROM albums WHERE survey = ?").rows([survey]) {
            cited.formUnion(split($0.text(0)))
        }
        try database.prepare("SELECT DISTINCT artist_ids, other_credit_ids FROM songs WHERE survey = ?")
            .rows([survey]) {
                cited.formUnion(split($0.text(0)))
                cited.formUnion(split($0.text(1)))
            }
        var artists: Set<String> = []
        try database.prepare("SELECT id FROM artists WHERE survey = ?").rows([survey]) { row in
            if let id = row.text(0) { artists.insert(id) }
        }
        try delete(artists.subtracting(cited), from: "artists", survey, in: database)
    }

    static func read(
        _ survey: Int64,
        of libraryID: String,
        into records: inout CatalogRecords,
        in database: SQLiteDatabase,
    ) throws {
        try database.prepare("SELECT * FROM songs WHERE survey = ? ORDER BY id").rows([survey]) { row in
            records.songs.append(CopiedSong(
                song: RemoteSong(
                    id: row.text(1) ?? "",
                    title: row.text(2) ?? "",
                    artist: row.text(3),
                    artistId: row.text(4),
                    album: row.text(5),
                    albumId: row.text(6),
                    year: row.integer(7).map(Int.init),
                    trackNumber: row.integer(8).map(Int.init),
                    discNumber: row.integer(9).map(Int.init),
                    durationMs: Int(row.integer(10) ?? 0),
                    artworkHash: row.text(11),
                ),
                libraryID: libraryID,
                artistIDs: split(row.text(12)),
                otherCreditIDs: split(row.text(13)),
                addedAtMs: row.integer(14),
                fullHash: row.text(15),
            ))
        }
        try database.prepare("SELECT * FROM albums WHERE survey = ? ORDER BY id").rows([survey]) { row in
            records.albums.append(CopiedAlbum(
                id: row.text(1) ?? "",
                libraryID: libraryID,
                title: row.text(2) ?? "",
                artist: row.text(3),
                artistId: row.text(4),
                artistIDs: split(row.text(5)),
                year: row.integer(6).map(Int.init),
                releaseGroup: row.text(7).flatMap(RemoteReleaseGroup.init(rawValue:)) ?? .album,
                addedAtMs: row.integer(8),
                artworkHash: row.text(9),
            ))
        }
        try database.prepare("SELECT * FROM artists WHERE survey = ? ORDER BY id").rows([survey]) { row in
            records.artists.append(CopiedArtist(
                id: row.text(1) ?? "",
                libraryID: libraryID,
                name: row.text(2) ?? "",
                artworkHash: row.text(3),
            ))
        }
    }

    /// Plusieurs identifiants dans une colonne, séparés par une espace : ce
    /// sont des UUID, qui n'en portent pas.
    static func joined(_ ids: [String]) -> String { ids.joined(separator: " ") }

    static func split(_ column: String?) -> [String] {
        column?.split(separator: " ").map(String.init) ?? []
    }
}
