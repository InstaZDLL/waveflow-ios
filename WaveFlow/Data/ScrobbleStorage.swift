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

    init(url: URL) {
        self.url = url
    }

    /// Le fichier de l'application.
    static func standard() -> ScrobbleFile {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? AppPaths.documents
        return ScrobbleFile(url: base.appending(path: "Scrobbles", directoryHint: .isDirectory)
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
            // aucune écoute n'entrerait plus jamais.
            let aside = url.deletingPathExtension().appendingPathExtension("unreadable.json")
            try? FileManager.default.removeItem(at: aside)
            try FileManager.default.moveItem(at: url, to: aside)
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
