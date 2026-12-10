import Foundation
import SwiftData

/// La base locale de l'application : playlists et historique d'écoute.
///
/// Un seul conteneur pour les deux, ouvert une fois par [PlaylistPersistence].
/// Deux bases se dégraderaient chacune de son côté, avec deux avis à montrer
/// et deux archives à expliquer ; une seule se relit, s'écarte et se recrée
/// d'un bloc.
///
/// Le schéma n'est pas versionné : SwiftData migre seul un changement léger,
/// et ajouter une entité en est un — `PlaylistPersistenceTests` ouvre une base
/// écrite avec les seules playlists et vérifie qu'elles y sont toujours. Un
/// changement qui ne serait pas léger devra passer par un `VersionedSchema`,
/// sans quoi l'ouverture échouerait et [PlaylistPersistence] écarterait la
/// base : les playlists seraient perdues.
nonisolated enum LocalDatabase {

    /// Calculé plutôt que stocké : une propriété statique stockée d'un type
    /// non `Sendable` serait un état global partagé aux yeux du compilateur.
    static var schema: Schema { Schema([PlaylistEntity.self, PlayHistoryEntity.self]) }

    /// Conteneur sur disque.
    ///
    /// - Parameter directory: dossier du fichier de stockage, créé s'il manque.
    ///
    /// Le dossier est créé explicitement : `Application Support` n'existe pas
    /// dans le conteneur d'une application fraîchement installée, contrairement
    /// à `Documents` et `Library/Caches`. SwiftData y dépose son fichier par
    /// défaut mais ne crée pas le chemin — sans cette ligne, la toute première
    /// ouverture échoue, et l'application ne démarre pas.
    static func makeContainer(in directory: URL = .applicationSupportDirectory) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        return try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(url: directory.appending(path: storeName)),
        )
    }

    /// Conteneur sans fichier — ce que veulent les tests, chacun partant d'une
    /// base vierge sans avoir à nettoyer derrière lui.
    static func makeInMemoryContainer() throws -> ModelContainer {
        try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true),
        )
    }

    /// Le nom d'avant l'historique, gardé : le changer laisserait derrière
    /// lui la base existante, et toutes les playlists avec elle.
    ///
    /// Nommé plutôt que laissé au défaut de SwiftData (`default.store`) : deux
    /// fichiers « default » ne se distingueraient pas.
    private static let storeName = "Playlists.store"

    /// La base et ses annexes SQLite, dans l'ordre où elles se déplacent.
    ///
    /// Exposé pour [PlaylistPersistence], qui doit pouvoir écarter l'ensemble :
    /// laisser un `-wal` derrière ferait reprendre un journal périmé à la base
    /// recréée.
    static var storeFileNames: [String] {
        [storeName, "\(storeName)-wal", "\(storeName)-shm"]
    }
}
