import Foundation
import SwiftData

/// Ce qu'un compte du serveur garde sur l'appareil, un enregistrement par
/// compte ([PersonalAccountData], encodé).
///
/// D'un bloc plutôt qu'une table par sorte : la projection et la file se
/// lisent et s'écrivent toujours ensemble, compte par compte (D2, D3, D16),
/// et une seule ligne écrite par une seule sauvegarde est la transaction
/// qu'Android ouvrait à la main. Les règles vivent dans des types Foundation
/// éprouvés sous Linux (`PersonalProjection`, `WriteQueue`) ; SwiftData ne
/// fait que ranger.
@Model
final class PersonalAccountRecord {

    /// [CatalogAccount.storageKey].
    @Attribute(.unique) var key: String

    /// [PersonalAccountData], encodé en JSON.
    var payload: Data

    init(key: String, payload: Data) {
        self.key = key
        self.payload = payload
    }
}

/// Les titres d'une playlist du serveur, un enregistrement par playlist et par
/// compte ([RemoteSong] encodés, dans l'ordre affiché).
///
/// À part de [PersonalAccountRecord], qui se récrit à chaque cœur touché : une
/// playlist tient jusqu'à 10 000 titres (PL3). Ce que la liste en montre (nom,
/// compte, durée) est dans la projection du compte.
@Model
final class PersonalPlaylistRecord {

    #Unique<PersonalPlaylistRecord>([\.account, \.playlistID])

    /// [CatalogAccount.storageKey].
    var account: String

    var playlistID: String

    /// Les titres, encodés en JSON.
    var songs: Data

    init(account: String, playlistID: String, songs: Data) {
        self.account = account
        self.playlistID = playlistID
        self.songs = songs
    }
}

/// Les données personnelles dans leur propre base, `PersonalData.store`.
///
/// À part de `Playlists.store` ([LocalDatabase]) : la projection n'est
/// qu'une copie du serveur, qui se jette et se reconstruit, et ne doit jamais
/// mettre en danger les playlists ni l'historique local. Une base illisible
/// s'écarte et se recrée sans rien toucher d'autre.
///
/// Sur le main actor, comme `PersonalDataStore` qui la tient : son contexte
/// est celui du fil principal, et une sauvegarde ne suspend pas.
final class SwiftDataPersonalDataRepository: PersonalDataRepository {

    private let context: ModelContext
    private let backupExclusion: BackupExclusion

    init(container: ModelContainer, backupExclusion: BackupExclusion) {
        context = ModelContext(container)
        // Rien ne s'écrit hors de [save] : une sauvegarde automatique pourrait
        // écrire une page sans son curseur.
        context.autosaveEnabled = false
        self.backupExclusion = backupExclusion
    }

    func load(_ key: String) throws -> PersonalAccountData {
        guard let record = try record(key) else { return .empty }
        return try PersonalAccountData.decoded(from: record.payload)
    }

    func save(_ data: PersonalAccountData, playlistSongs change: PlaylistSongsChange, for key: String) throws {
        let encoder = JSONEncoder()
        let payload = try encoder.encode(data)
        let songs = try change.stored.mapValues { try encoder.encode($0) }
        do {
            if let record = try record(key) {
                record.payload = payload
            } else {
                context.insert(PersonalAccountRecord(key: key, payload: payload))
            }
            try store(songs, change, for: key)
            try context.save()
        } catch {
            // Rien ne reste en attente dans le contexte : la sauvegarde
            // suivante écrirait sinon, avec la sienne, celle qui a échoué.
            context.rollback()
            throw error
        }
    }

    func playlistSongs(_ id: String, for key: String) throws -> [RemoteSong]? {
        try playlistRecord(id, for: key).map { try JSONDecoder().decode([RemoteSong].self, from: $0.songs) }
    }

    /// Un enregistrement après l'autre plutôt que `delete(model:where:)`, une
    /// requête par table : les deux tables partent dans la même sauvegarde. Un
    /// compte rouvert sur son curseur, ses titres partis sans lui, ne les
    /// reverrait jamais par le journal.
    func erase(_ key: String) throws {
        do {
            if let record = try record(key) { context.delete(record) }
            for record in try playlistRecords(of: key) { context.delete(record) }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
    }

    func canKeepWrites() -> Bool {
        backupExclusion.ensure()
    }

    /// Range `songs`, les titres encodés de `change`, sans sauvegarder.
    private func store(_ songs: [String: Data], _ change: PlaylistSongsChange, for key: String) throws {
        var remaining = songs
        if change.replacesAll {
            for record in try playlistRecords(of: key) {
                if let data = remaining.removeValue(forKey: record.playlistID) {
                    record.songs = data
                } else {
                    context.delete(record)
                }
            }
        } else {
            for (id, data) in songs {
                guard let record = try playlistRecord(id, for: key) else { continue }
                record.songs = data
                remaining[id] = nil
            }
            for id in change.removed {
                if let record = try playlistRecord(id, for: key) { context.delete(record) }
            }
        }
        for (id, data) in remaining {
            context.insert(PersonalPlaylistRecord(account: key, playlistID: id, songs: data))
        }
    }

    private func playlistRecords(of key: String) throws -> [PersonalPlaylistRecord] {
        try context.fetch(FetchDescriptor<PersonalPlaylistRecord>(predicate: #Predicate { $0.account == key }))
    }

    private func playlistRecord(_ id: String, for key: String) throws -> PersonalPlaylistRecord? {
        var descriptor = FetchDescriptor<PersonalPlaylistRecord>(
            predicate: #Predicate { $0.account == key && $0.playlistID == id },
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func record(_ key: String) throws -> PersonalAccountRecord? {
        var descriptor = FetchDescriptor<PersonalAccountRecord>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}

/// Le dossier de la base tenu hors des sauvegardes de l'appareil (D21 bis).
///
/// Une sauvegarde restaurée ramènerait sinon une file d'écritures que
/// l'utilisateur a pu abandonner depuis — par l'effacement de son compte —,
/// et ses identifiants d'opération ne la feraient pas reconnaître comme un
/// rejeu si elle n'avait jamais atteint le serveur. Le trousseau, lui, suit
/// les sauvegardes chiffrées (`SessionStorage` n'est pas `ThisDeviceOnly`) :
/// la session reviendrait avec elle et la file partirait. Hors des
/// sauvegardes, la base ne revient jamais : la première relève reprend un
/// instantané (D2), et rien de restauré ne part ni ne s'affiche.
///
/// Là où Android pose une marque dans `noBackupFilesDir` et purge la file
/// d'une installation sans marque, iOS exclut le dossier entier : le même
/// effet, sans purge à l'ouverture.
@MainActor
final class BackupExclusion {

    private let directory: URL
    private var isSet = false

    init(directory: URL) {
        self.directory = directory
    }

    /// Pose l'exclusion si elle ne l'est pas encore.
    ///
    /// - Returns: `false` si elle ne se pose pas : la file refuse alors
    ///   toute écriture, et réessaie à la suivante.
    func ensure() -> Bool {
        if isSet { return true }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        isSet = (try? url.setResourceValues(values)) != nil
        return isSet
    }
}

/// Ouverture de la base des données personnelles, par paliers comme
/// [PlaylistPersistence], sans jamais empêcher le démarrage.
enum PersonalDatabase {

    /// Le dossier de la base, dans `Application Support`, à part du reste
    /// pour être exclu des sauvegardes d'un bloc.
    static var directory: URL { URL.applicationSupportDirectory.appending(path: "PersonalData", directoryHint: .isDirectory) }

    private static let storeName = "PersonalData.store"

    /// [PersonalPlaylistRecord] est venu après : une base d'avant gagne sa
    /// table à l'ouverture, par la migration légère de SwiftData, et garde
    /// ses enregistrements — la file d'écritures comprise.
    static var schema: Schema { Schema([PersonalAccountRecord.self, PersonalPlaylistRecord.self]) }

    /// La base sur disque ; à défaut, une base neuve, l'ancienne écartée ; à
    /// défaut, une base en mémoire, le temps du lancement.
    ///
    /// Écartée comme les playlists, jamais effacée : la projection n'est
    /// qu'une copie du serveur, que la relève suivante reconstruit, mais la
    /// file tient des écritures pas encore remises, et un échec passager —
    /// un disque plein — n'est pas une base morte. Ses fichiers, journal
    /// `-wal` compris, restent dans `Damaged-<horodatage>-<tirage>/`, toujours
    /// hors des sauvegardes.
    ///
    /// La base en mémoire refuse toute écriture : l'utilisateur la croirait
    /// en file, et elle se perdrait avec le processus (D14). Elle refuse aussi
    /// d'effacer un compte : la base restée sur le disque, qui se rouvrira
    /// peut-être au lancement suivant, garderait ses données et sa file. La
    /// relève y écrit pour l'affichage, sans rien accuser (D13).
    static func open(in directory: URL = directory, now: () -> Date = Date.init) -> any PersonalDataRepository {
        let exclusion = BackupExclusion(directory: directory)
        if !hasOrphanAnnexes(in: directory), let container = try? makeContainer(in: directory, exclusion: exclusion) {
            return SwiftDataPersonalDataRepository(container: container, backupExclusion: exclusion)
        }
        if displaceStore(in: directory, now: now), let container = try? makeContainer(in: directory, exclusion: exclusion) {
            return SwiftDataPersonalDataRepository(container: container, backupExclusion: exclusion)
        }
        let memory = InMemoryPersonalDataRepository()
        memory.keepsWrites = false
        memory.eraseFailure = CocoaError(.fileWriteUnknown)
        memory.keepsDataDurably = false
        return memory
    }

    /// Déplace la base et ses annexes dans un dossier neuf, toutes ou
    /// aucune. `false` si rien n'a bougé : rouvrir à l'identique échouerait
    /// pareil.
    ///
    /// Toutes ou aucune : la base sans son journal `-wal` perdrait ce qui
    /// n'a pas encore été reporté dedans — la file comprise —, et une base
    /// neuve ouverte à côté du journal d'une autre le relirait. Un
    /// déplacement qui échoue en route remet en place ceux déjà faits, et
    /// l'ouverture se replie en mémoire.
    ///
    /// Le retour se fait à rebours et s'arrête au premier échec : la base,
    /// déplacée la première, ne revient qu'après toutes ses annexes, et
    /// jamais sans elles. La base qui ne revient pas après ses annexes laisse
    /// leur journal à côté d'une base absente : l'ouverture suivante le
    /// reconnaît ([hasOrphanAnnexes(in:)]) et l'écarte avant d'en créer une.
    ///
    /// Horodatage et tirage, comme `PlaylistPersistence` : deux reprises dans
    /// la même seconde ne visent pas le même dossier, et aucune n'écrase
    /// l'autre.
    ///
    /// - Parameter move: le déplacement d'un fichier ; un test y fait échouer
    ///   celui qu'il choisit.
    static func displaceStore(
        in directory: URL,
        now: () -> Date,
        move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) },
    ) -> Bool {
        let destination = directory.appending(
            path: "Damaged-\(Int(now().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))",
            directoryHint: .isDirectory,
        )
        guard (try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)) != nil
        else { return false }

        var moved: [String] = []
        var complete = true
        for name in [storeName, "\(storeName)-wal", "\(storeName)-shm"] {
            let source = directory.appending(path: name)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            do {
                try move(source, destination.appending(path: name))
                moved.append(name)
            } catch {
                complete = false
                break
            }
        }
        if !complete {
            // Un retour qui échoue laisse son fichier, et ceux déplacés avant
            // lui, dans le dossier écarté : jamais effacés avec lui.
            while let name = moved.last,
                  (try? move(destination.appending(path: name), directory.appending(path: name))) != nil {
                moved.removeLast()
            }
        }
        if moved.isEmpty { try? FileManager.default.removeItem(at: destination) }
        return complete && !moved.isEmpty
    }

    /// Une annexe sans sa base : SQLite ouvrirait une base neuve à côté, et
    /// relirait dans un journal `-wal` les pages d'une autre. Elle part donc
    /// à l'écart, comme une base qui ne s'ouvre pas ; si elle ne bouge pas,
    /// le lancement continue en mémoire. SQLite ne laisse jamais un journal
    /// sans sa base : seul le double échec de [displaceStore(in:now:move:)]
    /// la produit.
    static func hasOrphanAnnexes(in directory: URL) -> Bool {
        let exists = { (name: String) in FileManager.default.fileExists(atPath: directory.appending(path: name).path) }
        return !exists(storeName) && (exists("\(storeName)-wal") || exists("\(storeName)-shm"))
    }

    /// Une base sans fichier, pour les tests.
    static func makeInMemoryContainer() throws -> ModelContainer {
        try ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private static func makeContainer(in directory: URL, exclusion: BackupExclusion) throws -> ModelContainer {
        // Le dossier n'existe pas dans une installation neuve (voir
        // [LocalDatabase.makeContainer(in:)]) ; l'exclusion se pose avant le
        // premier fichier.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        _ = exclusion.ensure()
        return try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(url: directory.appending(path: storeName)),
        )
    }
}
