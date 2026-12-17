import Foundation

/// Où dort la file des écoutes à envoyer (N5) : relue au lancement, réécrite
/// d'un bloc à chaque changement.
///
/// Synchrone et sur le main actor, comme le dépôt des données personnelles :
/// `ScrobbleStore` écrit puis envoie sans suspension entre les deux.
@MainActor
protocol ScrobbleStorage: AnyObject {

    /// La file telle qu'elle est sur disque ; vide si rien n'a jamais été
    /// écrit. Lève si elle ne se lit pas pour l'instant — elle n'est alors
    /// jamais réécrite à l'aveugle.
    func load() throws -> [PendingScrobble]

    func save(_ scrobbles: [PendingScrobble]) throws
}

/// La file dans un fichier JSON à elle,
/// `Application Support/Scrobbles/PendingScrobbles.json`.
///
/// Ni dans `PersonalData.store` ni dans `Playlists.store`, pour trois raisons :
///
/// - **elle suit les sauvegardes**, comme la table d'Android dans
///   `waveflow.db`. Une écoute en attente est un fait, pas une intention qui
///   périme comme un favori (D21 bis) : restaurée, elle repart avec son
///   identifiant d'opération, et le serveur reconnaît un renvoi avant même
///   de chercher la piste. `PersonalData.store` est exclu des sauvegardes, et
///   sa file refuse d'écrire tant que l'exclusion ne se pose pas : les écoutes
///   s'y perdraient pour une règle qui ne les concerne pas ;
/// - **« Se déconnecter et effacer ses données » ne la touche pas** : ce sont
///   des écoutes faites, pas une copie du serveur (D8 bis d'Android), et elles
///   repartent au retour du compte. L'effacement retire l'enregistrement
///   entier du compte dans `PersonalData.store` ;
/// - `Playlists.store` ne change pas de schéma : une migration de plus de la
///   base des playlists, pour une file sans relation, ne vaut pas le risque.
///
/// Et elle ne dépend que de Foundation : le vrai stockage s'éprouve dans le
/// harnais Linux, pas seulement un faux. Mille écoutes au plus font environ
/// 200 Ko, réécrits à chaque écoute notée — une toutes les vingt secondes au
/// mieux.
final class ScrobbleFile: ScrobbleStorage {

    private let url: URL

    /// Le déplacement d'un fichier illisible : `FileManager.moveItem`, qui
    /// n'écrase jamais une destination existante ; les tests y mettent un
    /// déplacement qui échoue.
    private let move: (URL, URL) throws -> Void

    init(url: URL, move: @escaping (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }) {
        self.url = url
        self.move = move
    }

    /// Le fichier de l'application, dans `Application Support` comme les
    /// bases (`SwiftDataPersonalDataRepository.directory`), sans repli :
    /// `Documents` se montre dans l'app Fichiers, et la file n'a rien à y
    /// faire.
    static func standard() -> ScrobbleFile {
        ScrobbleFile(url: URL.applicationSupportDirectory.appending(path: "Scrobbles", directoryHint: .isDirectory)
            .appending(path: "PendingScrobbles.json"))
    }

    func load() throws -> [PendingScrobble] {
        // Absent : rien n'a encore été écrit. Tout autre échec de lecture —
        // un fichier protégé tant que l'appareil n'est pas déverrouillé, un
        // dossier qui ne s'ouvre pas — lève, et le fichier reste tel quel.
        // Lu d'abord, et non `fileExists`, qui répond aussi « absent » quand
        // il ne peut pas savoir : la file prise pour vide serait réécrite
        // par-dessus celle qui attend.
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        do {
            return try JSONDecoder().decode([PendingScrobble].self, from: data)
        } catch {
            // Lu mais illisible : jamais réécrit par-dessus. Il est mis de
            // côté, à côté de la file, et la file repart vide — sans quoi
            // aucune écoute n'entrerait plus jamais. Chaque mise de côté a son
            // nom (`PendingScrobbles.unreadable-<horodatage>-<tirage>.json`,
            // comme les `Damaged-…` des bases) et aucune copie n'est jamais
            // supprimée : une seconde file illisible garde la première. Un
            // déplacement qui échoue — collision de noms comprise, que
            // `moveItem` refuse au lieu d'écraser — lève, et le fichier reste
            // tel quel, comme une lecture refusée.
            let name = url.deletingPathExtension().lastPathComponent
            let stamp = Int(Date().timeIntervalSince1970)
            let aside = url.deletingLastPathComponent()
                .appending(path: "\(name).unreadable-\(stamp)-\(UUID().uuidString.prefix(8)).json")
            try move(url, aside)
            return []
        }
    }

    func save(_ scrobbles: [PendingScrobble]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Atomique : une écriture coupée laisse la file d'avant, jamais une
        // moitié de fichier.
        try JSONEncoder().encode(scrobbles).write(to: url, options: .atomic)
    }
}

/// La file en mémoire : la galerie, et les tests qui veulent un disque qui
/// refuse.
final class InMemoryScrobbleStorage: ScrobbleStorage {

    private(set) var scrobbles: [PendingScrobble]

    /// Vrai : la prochaine lecture lève.
    var failsToLoad = false

    /// Vrai : chaque écriture lève, et ne garde rien.
    var failsToSave = false

    /// Le nombre d'écritures prises.
    private(set) var saves = 0

    init(_ scrobbles: [PendingScrobble] = []) {
        self.scrobbles = scrobbles
    }

    func load() throws -> [PendingScrobble] {
        if failsToLoad { throw CocoaError(.fileReadUnknown) }
        return scrobbles
    }

    func save(_ scrobbles: [PendingScrobble]) throws {
        if failsToSave { throw CocoaError(.fileWriteOutOfSpace) }
        self.scrobbles = scrobbles
        saves += 1
    }
}
