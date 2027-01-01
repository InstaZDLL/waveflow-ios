import Foundation

/// Tout ce qu'un compte du serveur garde sur l'appareil (D1) : son curseur,
/// sa projection et ses écritures en attente.
///
/// D'un bloc : une page du journal s'écrit avec son curseur (D3), un
/// instantané remplace projection et curseur (D2), et l'affichage lit
/// projection et file ensemble (D16). Une seule valeur écrite d'un coup tient
/// ces trois règles sans transaction à part.
nonisolated struct PersonalAccountData: Codable, Equatable, Sendable {

    /// `nil` : compte jamais relevé, ou dont la projection est à reprendre ;
    /// la prochaine relève prend un instantané (D2, D5).
    var cursor: Int64?

    var projection = PersonalProjection()

    var writes = WriteQueue()

    /// Les playlists à relire à la prochaine relève, que le journal en parle
    /// ou non : un geste y a été abandonné (PL11), ou leur relecture a été
    /// laissée parce que le serveur tenait peut-être déjà un geste sans réponse
    /// ([WriteQueue.hasUncertainEdit(ofPlaylist:readAfter:)]). Rangées avec le
    /// curseur, qui avance sans elles : oubliées, rien ne les ramènerait.
    var duePlaylists: Set<String> = []

    /// La révision de la file de lecture que cet appareil a laissée au serveur
    /// (PL29) ; `nil` s'il n'en sait rien. Rangée avec la file d'écritures :
    /// une remise retire l'une et avance l'autre d'un bloc (PL32, PL36).
    var playQueueRevision: Int64?

    init(cursor: Int64? = nil, projection: PersonalProjection = PersonalProjection(), writes: WriteQueue = WriteQueue()) {
        self.cursor = cursor
        self.projection = projection
        self.writes = writes
    }

    /// Un enregistrement d'avant [duePlaylists] se relit : rien n'y est dû.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cursor = try container.decodeIfPresent(Int64.self, forKey: .cursor)
        projection = try container.decode(PersonalProjection.self, forKey: .projection)
        writes = try container.decode(WriteQueue.self, forKey: .writes)
        duePlaylists = try container.decodeIfPresent(Set<String>.self, forKey: .duePlaylists) ?? []
        playQueueRevision = try container.decodeIfPresent(Int64.self, forKey: .playQueueRevision)
    }

    /// Rend due la playlist de `write`, un geste abandonné : elle n'est plus
    /// celle que l'écran montre, quelle qu'en soit la raison.
    mutating func owePlaylist(of write: PersonalWrite) {
        if let id = write.playlistWrite?.playlistID { duePlaylists.insert(id) }
    }

    /// Rien de rangé : ce que rend un compte inconnu.
    static let empty = PersonalAccountData()

    /// Lit un enregistrement rangé en JSON.
    ///
    /// Une projection qui ne se décode plus — un format changé, une base
    /// abîmée — n'est qu'une copie : elle est jetée avec son curseur, et la
    /// relève suivante reprend un instantané (D2). La file, elle, n'existe
    /// nulle part ailleurs : lue à part, elle est gardée ; illisible elle
    /// aussi, l'enregistrement entier lève, et le compte se dit illisible
    /// plutôt que de perdre ses écritures sans le dire.
    static func decoded(from payload: Data) throws -> PersonalAccountData {
        let decoder = JSONDecoder()
        do {
            return try decoder.decode(PersonalAccountData.self, from: payload)
        } catch {
            let queue = try decoder.decode(QueueOnly.self, from: payload)
            var data = PersonalAccountData(writes: queue.writes)
            data.playQueueRevision = queue.playQueueRevision
            return data
        }
    }

    private struct QueueOnly: Decodable {
        let writes: WriteQueue
        let playQueueRevision: Int64?
    }
}

/// Le stockage des données personnelles, un enregistrement par compte, rangé
/// sous [CatalogAccount.storageKey], et les titres de ses playlists à côté,
/// un enregistrement par playlist (PL3).
///
/// À côté, et non dans l'enregistrement du compte : il se récrit en entier à
/// chaque cœur touché, et les titres de quelques grandes playlists pèsent
/// des mégaoctets. Une même sauvegarde écrit les deux, ou rien.
///
/// Synchrone et sur le main actor, comme `PersonalDataStore` qui le tient :
/// lire l'époque d'un compte puis écrire sa page, sans suspension entre les
/// deux, tient le verrou d'Android (D6, D8 bis) sans verrou. Les volumes de
/// l'enregistrement du compte sont bornés — 500 écoutes, 1 000 écritures,
/// quelques milliers de favoris au plus — et s'écrivent en quelques
/// millisecondes.
///
/// Implémenté par `SwiftDataPersonalDataRepository` (une base à part,
/// `PersonalData.store`) et `InMemoryPersonalDataRepository` (aperçus,
/// galerie, tests, et repli d'une base qui ne s'ouvre pas).
@MainActor
protocol PersonalDataRepository: AnyObject {

    /// Ce que le compte garde ; [PersonalAccountData.empty] s'il n'a rien.
    ///
    /// - Throws: une base illisible.
    func load(_ key: String) throws -> PersonalAccountData

    /// Remplace d'un bloc ce que le compte garde, et change les titres de ses
    /// playlists avec : tout s'écrit, ou rien.
    func save(_ data: PersonalAccountData, playlistSongs: PlaylistSongsChange, for key: String) throws

    /// Les titres rangés de la playlist `id` du compte, dans l'ordre ; `nil`
    /// si rien n'est rangé pour elle.
    ///
    /// - Throws: une base ou un enregistrement illisible.
    func playlistSongs(_ id: String, for key: String) throws -> [RemoteSong]?

    /// Retire tout ce que le compte garde, titres de ses playlists compris, et
    /// lui seul (D8 bis) : tout, ou rien.
    func erase(_ key: String) throws

    /// Vrai quand une écriture peut entrer en file : ce qui est rangé ici ne
    /// part pas avec une sauvegarde de l'appareil (D21 bis). Une écriture
    /// restaurée sur un autre appareil — ou par-dessus une file effacée
    /// depuis — repartirait avec un identifiant d'opération que le serveur
    /// n'a jamais vu. Retenté à chaque appel : faux, la file refuse ce
    /// qu'on lui donne tant que la garde ne se pose pas.
    func canKeepWrites() -> Bool

    /// Vrai quand une sauvegarde réussie survit au processus. Faux pour la
    /// base de repli en mémoire : la relève y écrit pour l'affichage, mais
    /// n'accuse rien — l'accusé dit au serveur ce que l'appareil a écrit
    /// pour de bon (D13).
    var keepsDataDurably: Bool { get }
}

extension PersonalDataRepository {
    var keepsDataDurably: Bool { true }

    /// Une sauvegarde qui ne touche pas aux titres des playlists.
    func save(_ data: PersonalAccountData, for key: String) throws {
        try save(data, playlistSongs: .none, for: key)
    }
}

/// Les données personnelles tenues en mémoire, qui se comportent comme la
/// base : une sauvegarde refusée ne change rien, une lecture refusée ne rend
/// rien, et chaque compte est rangé à part.
final class InMemoryPersonalDataRepository: PersonalDataRepository {

    private var records: [String: PersonalAccountData]

    /// Les titres des playlists, par compte puis par playlist.
    private var songs: [String: [String: [RemoteSong]]] = [:]

    /// Quand elle est posée, chaque lecture la lève : une base illisible.
    var readFailure: (any Error)?

    /// Quand elle est posée, la lecture des titres d'une playlist la lève, et
    /// elle seule : un enregistrement abîmé, dans une base qui se lit. Une
    /// sauvegarde qui récrit ces titres la retire.
    var playlistSongsFailure: (any Error)?

    /// Quand elle est posée, chaque sauvegarde et chaque effacement la
    /// lèvent, sans rien changer : une base qui refuse d'écrire.
    var writeFailure: (any Error)?

    /// Faux : la base ne peut pas se tenir hors des sauvegardes, et la file
    /// refuse toute écriture (D21 bis).
    var keepsWrites = true

    /// Les sauvegardes faites, pour qu'un test compte ce qu'une relève a
    /// écrit.
    private(set) var saveCount = 0

    init(records: [String: PersonalAccountData] = [:]) {
        self.records = records
    }

    func load(_ key: String) throws -> PersonalAccountData {
        if let readFailure { throw readFailure }
        return records[key] ?? .empty
    }

    func save(_ data: PersonalAccountData, playlistSongs change: PlaylistSongsChange, for key: String) throws {
        if let writeFailure { throw writeFailure }
        records[key] = data
        if change != .none { playlistSongsFailure = nil }
        var kept = change.replacesAll ? [:] : songs[key] ?? [:]
        kept.merge(change.stored) { _, new in new }
        change.removed.forEach { kept[$0] = nil }
        songs[key] = kept
        saveCount += 1
    }

    func playlistSongs(_ id: String, for key: String) throws -> [RemoteSong]? {
        if let failure = readFailure ?? playlistSongsFailure { throw failure }
        return songs[key]?[id]
    }

    /// Quand elle est posée, chaque effacement la lève, sans rien changer :
    /// la base de repli, qui ne peut pas effacer celle restée sur le disque.
    var eraseFailure: (any Error)?

    func erase(_ key: String) throws {
        if let writeFailure = writeFailure ?? eraseFailure { throw writeFailure }
        records[key] = nil
        songs[key] = nil
    }

    func canKeepWrites() -> Bool { keepsWrites }

    /// Faux : la base de repli, perdue avec le processus.
    var keepsDataDurably = true

    /// Ce qui est rangé sous `key`, sans passer par [readFailure] : ce que
    /// la base contient vraiment.
    func stored(_ key: String) -> PersonalAccountData? { records[key] }
}
