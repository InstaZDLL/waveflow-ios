import Foundation
import SwiftData
import Testing
@testable import WaveFlow

/// Le dépôt SwiftData des données personnelles : ce que `PersonalDataStore`
/// attend de lui (un enregistrement par compte, relu tel qu'écrit), et ce qui
/// n'a de sens que sur disque — l'exclusion des sauvegardes et la base
/// illisible qui se recrée.
///
/// - Note: exclue du harnais Linux, SwiftData n'y existant pas.
struct SwiftDataPersonalDataRepositoryTests {

    private let listener = "https://music.example.com#listener"
    private let other = "https://music.example.com#autre"
    private let trackID = "11111111-2222-4333-8444-555555555555"

    /// Un dossier neuf par test, effacé à la fin : jamais le vrai
    /// `Application Support` de l'hôte.
    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "PersonalDataTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    private func sample(cursor: Int64) throws -> PersonalAccountData {
        var writes = WriteQueue()
        _ = writes.enqueue(try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true)))
        return PersonalAccountData(
            cursor: cursor,
            projection: PersonalProjection(snapshot: SyncSnapshot(
                cursor: cursor,
                ratings: [.init(entityType: "album", entityID: trackID, rating: 4)],
            )),
            writes: writes,
        )
    }

    private func repository() throws -> SwiftDataPersonalDataRepository {
        try SwiftDataPersonalDataRepository(
            container: PersonalDatabase.makeInMemoryContainer(),
            backupExclusion: BackupExclusion(directory: FileManager.default.temporaryDirectory),
        )
    }

    // MARK: - Contrat

    @Test func unknownAccountIsEmpty() throws {
        #expect(try repository().load(listener) == .empty)
    }

    /// Curseur, projection et file ensemble : relus comme écrits.
    @Test func readsBackWhatItSaved() throws {
        let repository = try repository()
        let data = try sample(cursor: 42)

        try repository.save(data, for: listener)

        #expect(try repository.load(listener) == data)
    }

    /// Une seconde sauvegarde remplace la première, sans second
    /// enregistrement.
    @Test func replacesTheAccountsRecord() throws {
        let container = try PersonalDatabase.makeInMemoryContainer()
        let repository = SwiftDataPersonalDataRepository(
            container: container,
            backupExclusion: BackupExclusion(directory: FileManager.default.temporaryDirectory),
        )

        try repository.save(try sample(cursor: 1), for: listener)
        try repository.save(try sample(cursor: 2), for: listener)

        #expect(try repository.load(listener).cursor == 2)
        #expect(try ModelContext(container).fetchCount(FetchDescriptor<PersonalAccountRecord>()) == 1)
    }

    @Test func erasesThatAccountOnly() throws {
        let repository = try repository()
        let songs = PlaylistSongsChange(stored: ["été": [RemoteCatalogFixture.song("a")]])
        try repository.save(try sample(cursor: 1), playlistSongs: songs, for: listener)
        try repository.save(try sample(cursor: 2), playlistSongs: songs, for: other)

        try repository.erase(listener)

        #expect(try repository.load(listener) == .empty)
        #expect(try repository.playlistSongs("été", for: listener) == nil)
        #expect(try repository.load(other).cursor == 2)
        #expect(try repository.playlistSongs("été", for: other)?.map(\.id) == ["a"])
    }

    // MARK: - Titres des playlists

    /// PL4, PL5 : un changement ne touche que les playlists qu'il nomme, un
    /// remplacement retire les autres, et chaque playlist garde un seul
    /// enregistrement.
    @Test func storesReplacesAndRemovesPlaylistSongs() throws {
        let container = try PersonalDatabase.makeInMemoryContainer()
        let repository = SwiftDataPersonalDataRepository(
            container: container,
            backupExclusion: BackupExclusion(directory: FileManager.default.temporaryDirectory),
        )
        let (a, b) = (RemoteCatalogFixture.song("a", album: "Album", track: 3), RemoteCatalogFixture.song("b"))
        func save(_ change: PlaylistSongsChange) throws {
            try repository.save(try sample(cursor: 1), playlistSongs: change, for: listener)
        }
        func count() throws -> Int {
            try ModelContext(container).fetchCount(FetchDescriptor<PersonalPlaylistRecord>())
        }

        try save(PlaylistSongsChange(stored: ["été": [a, b, a], "hiver": [b]]))
        #expect(try repository.playlistSongs("été", for: listener) == [a, b, a])
        #expect(try repository.playlistSongs("été", for: other) == nil)

        try save(PlaylistSongsChange(stored: ["été": [b]]))
        try save(.none)
        #expect(try repository.playlistSongs("été", for: listener) == [b])
        #expect(try repository.playlistSongs("hiver", for: listener) == [b])
        #expect(try count() == 2)

        try save(PlaylistSongsChange(removed: ["hiver", "jamais vue"]))
        #expect(try repository.playlistSongs("hiver", for: listener) == nil)
        #expect(try count() == 1)

        try save(PlaylistSongsChange(stored: ["hiver": [a]]))
        try save(PlaylistSongsChange(replacesAll: true, stored: ["été": [a], "automne": []]))
        #expect(try repository.playlistSongs("été", for: listener) == [a])
        #expect(try repository.playlistSongs("automne", for: listener) == [])
        #expect(try repository.playlistSongs("hiver", for: listener) == nil)
        #expect(try count() == 2)
    }

    /// Une base écrite avant les playlists gagne leur table à l'ouverture, et
    /// garde son enregistrement : ni écartée, ni vidée de sa file d'écritures.
    @Test func storeFromBeforePlaylistsKeepsItsQueue() throws {
        try withDirectory { directory in
            let data = try sample(cursor: 7)
            var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as? [String: Any])
            var projection = try #require(object["projection"] as? [String: Any])
            #expect(projection.removeValue(forKey: "playlistsWithArtwork") != nil)
            object["projection"] = projection
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            do {
                let old = try ModelContainer(
                    for: Schema([PersonalAccountRecord.self]),
                    configurations: ModelConfiguration(url: directory.appending(path: "PersonalData.store")),
                )
                let context = ModelContext(old)
                context.insert(PersonalAccountRecord(key: listener, payload: try JSONSerialization.data(withJSONObject: object)))
                try context.save()
            }

            let repository = PersonalDatabase.open(in: directory)

            #expect(repository is SwiftDataPersonalDataRepository)
            let loaded = try repository.load(listener)
            #expect(loaded.writes == data.writes)
            #expect(loaded.cursor == 7)
            #expect(loaded.projection.ratings == data.projection.ratings)
            #expect(loaded.projection.playlists == nil)
            try repository.save(data, playlistSongs: PlaylistSongsChange(stored: ["été": []]), for: listener)
            #expect(try PersonalDatabase.open(in: directory).playlistSongs("été", for: listener) == [])
            let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
                .filter { $0.hasPrefix("Damaged-") }
            #expect(aside.isEmpty)
        }
    }

    /// Un enregistrement qui ne se décode plus du tout lève : le store le dit
    /// illisible, il ne le prend pas pour un compte vide dont la file
    /// d'écritures serait perdue sans le dire. Une projection seule
    /// illisible, elle, est jetée et la file gardée
    /// (`unreadableProjectionIsDroppedButTheQueueKept`, et le test suivant).
    @Test func unreadableRecordThrows() throws {
        let container = try PersonalDatabase.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(PersonalAccountRecord(key: listener, payload: Data("pas du JSON".utf8)))
        try context.save()
        let repository = SwiftDataPersonalDataRepository(
            container: container,
            backupExclusion: BackupExclusion(directory: FileManager.default.temporaryDirectory),
        )

        #expect(throws: (any Error).self) { try repository.load(listener) }
    }

    /// La base lit ses enregistrements par `PersonalAccountData.decoded` :
    /// une projection illisible repart d'un instantané, la file reste.
    @Test func unreadableProjectionLoadsAsAQueueToResnapshot() throws {
        let data = try sample(cursor: 3)
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(data)) as? [String: Any])
        object["projection"] = "abîmé"
        let container = try PersonalDatabase.makeInMemoryContainer()
        let context = ModelContext(container)
        context.insert(PersonalAccountRecord(key: listener, payload: try JSONSerialization.data(withJSONObject: object)))
        try context.save()
        let repository = SwiftDataPersonalDataRepository(
            container: container,
            backupExclusion: BackupExclusion(directory: FileManager.default.temporaryDirectory),
        )

        let loaded = try repository.load(listener)
        #expect(loaded.cursor == nil)
        #expect(loaded.writes == data.writes)
    }

    // MARK: - Sur disque

    @Test func survivesReopening() throws {
        try withDirectory { directory in
            let data = try sample(cursor: 7)
            try PersonalDatabase.open(in: directory).save(data, for: listener)

            let reread = try PersonalDatabase.open(in: directory).load(listener)
            #expect(reread == data)
        }
    }

    /// L'exclusion des sauvegardes est réellement posée sur le dossier, relue
    /// sur l'URL — pas seulement demandée. Une vraie restauration, elle, ne
    /// se teste pas.
    @Test func directoryIsExcludedFromBackup() throws {
        try withDirectory { directory in
            let repository = PersonalDatabase.open(in: directory)

            #expect(repository is SwiftDataPersonalDataRepository)
            #expect(repository.canKeepWrites())
            // Une URL neuve : `URL` garde en cache les valeurs qu'elle a lues
            // ou posées, et relirait sinon sa propre demande.
            let fresh = URL(filePath: directory.path(percentEncoded: false), directoryHint: .isDirectory)
            let values = try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(values.isExcludedFromBackup == true)
        }
    }

    /// Rien d'ouvrable — ici, un fichier à la place du dossier — : une base en
    /// mémoire, qui refuse les écritures, perdues sinon avec le processus,
    /// l'effacement d'un compte, qui laisserait intacte la base du disque, et
    /// ne se dit pas durable : la relève n'accuse rien depuis elle (D13).
    @Test func memoryFallbackRefusesWrites() throws {
        try withDirectory { directory in
            try Data().write(to: directory)

            let repository = PersonalDatabase.open(in: directory)

            #expect(repository is InMemoryPersonalDataRepository)
            #expect(repository.canKeepWrites() == false)
            #expect(repository.keepsDataDurably == false)
            #expect(throws: (any Error).self) { try repository.erase(listener) }
        }
    }

    /// Sans exclusion possible — ici, un dossier qui n'existe pas —, la file
    /// refuse les écritures.
    @Test func refusesWritesWhenTheExclusionCannotBeSet() throws {
        let missing = FileManager.default.temporaryDirectory
            .appending(path: "Absent-\(UUID().uuidString)", directoryHint: .isDirectory)
        let repository = SwiftDataPersonalDataRepository(
            container: try PersonalDatabase.makeInMemoryContainer(),
            backupExclusion: BackupExclusion(directory: missing),
        )

        #expect(repository.canKeepWrites() == false)
    }

    /// Une base illisible qui ne peut pas quitter sa place — ici, verrouillée
    /// — garde son journal `-wal` à côté d'elle : jamais l'un écarté sans
    /// l'autre, et le dépôt se replie en mémoire plutôt que de rouvrir la
    /// base privée de son journal.
    @Test func storeThatCannotMoveKeepsItsJournal() throws {
        try withDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let store = directory.appending(path: "PersonalData.store")
            let journal = directory.appending(path: "PersonalData.store-wal")
            try Data("pas une base".utf8).write(to: store)
            let journalBytes = Data("pas un journal".utf8)
            try journalBytes.write(to: journal)
            let storePath = store.path(percentEncoded: false)
            try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: storePath)
            defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: storePath) }

            let repository = PersonalDatabase.open(in: directory)

            #expect(repository is InMemoryPersonalDataRepository)
            #expect(try Data(contentsOf: journal) == journalBytes)
            let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
                .filter { $0.hasPrefix("Damaged-") }
            #expect(aside.isEmpty)
        }
    }

    /// Un déplacement qui échoue en route — ici `-shm` —, puis le retour du
    /// journal qui échoue lui aussi : la base reste écartée avec son journal,
    /// jamais remise seule à sa place.
    @Test func storeNeverReturnsWithoutItsJournal() throws {
        try withDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in ["PersonalData.store", "PersonalData.store-wal", "PersonalData.store-shm"] {
                try Data(name.utf8).write(to: directory.appending(path: name))
            }

            let displaced = PersonalDatabase.displaceStore(in: directory, now: Date.init) { source, target in
                let name = source.lastPathComponent
                let returning = source.path(percentEncoded: false).contains("/Damaged-")
                if name == "PersonalData.store-shm" || (returning && name == "PersonalData.store-wal") {
                    throw CocoaError(.fileWriteNoPermission)
                }
                try FileManager.default.moveItem(at: source, to: target)
            }

            #expect(!displaced)
            let here = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
            #expect(!here.contains("PersonalData.store"))
            let aside = try #require(here.first { $0.hasPrefix("Damaged-") })
            let kept = try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: aside).path(percentEncoded: false))
            #expect(Set(kept) == ["PersonalData.store", "PersonalData.store-wal"])
        }
    }

    /// Un journal resté sans sa base — la base qui n'est pas revenue après
    /// lui — part à l'écart avant que la base neuve ne s'ouvre : SQLite y
    /// relirait les pages d'une autre.
    @Test func orphanJournalIsSetAsideBeforeANewStore() throws {
        try withDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let journal = Data("journal d'une autre base".utf8)
            try journal.write(to: directory.appending(path: "PersonalData.store-wal"))
            try Data("index".utf8).write(to: directory.appending(path: "PersonalData.store-shm"))

            let repository = PersonalDatabase.open(in: directory)

            let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
                .filter { $0.hasPrefix("Damaged-") }
            #expect(aside.count == 1)
            let kept = try aside.first.map {
                try Data(contentsOf: directory.appending(path: $0).appending(path: "PersonalData.store-wal"))
            }
            #expect(kept == journal)
            #expect(repository is SwiftDataPersonalDataRepository)
            try repository.save(try sample(cursor: 3), for: listener)
            #expect(try repository.load(listener).cursor == 3)
        }
    }

    /// Une base qui ne s'ouvre plus s'écarte et se recrée : la relève
    /// suivante reconstruit la projection, et l'ancienne base reste sur le
    /// disque, sa file comprise.
    @Test func unreadableStoreIsSetAsideAndRecreated() throws {
        try withDirectory { directory in
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let unreadable = Data("pas une base".utf8)
            try unreadable.write(to: directory.appending(path: "PersonalData.store"))

            let repository = PersonalDatabase.open(in: directory)

            let aside = try FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))
                .filter { $0.hasPrefix("Damaged-") }
            #expect(aside.count == 1)
            let kept = try aside.first.map { try Data(contentsOf: directory.appending(path: $0).appending(path: "PersonalData.store")) }
            #expect(kept == unreadable)

            #expect(repository is SwiftDataPersonalDataRepository)
            let recreated = try repository.load(listener)
            #expect(recreated == .empty)
            try repository.save(try sample(cursor: 3), for: listener)
            let reread = try PersonalDatabase.open(in: directory).load(listener)
            #expect(reread.cursor == 3)
        }
    }
}
