import Foundation

/// Une écriture vers le serveur, telle que l'utilisateur l'a faite : un
/// favori posé ou retiré, une note, un signet posé ou effacé (D14), un geste
/// sur une playlist (PL9), la file de lecture (PL24).
///
/// L'intention plutôt que la requête : la file garde ce que l'utilisateur a
/// voulu, et [request] en tire le chemin et le corps au moment de partir.
/// L'affichage lit la même valeur (D16) : il montre exactement ce que le
/// serveur recevra.
///
/// Les fabriques refusent ce que le serveur refuserait à chaque essai — un
/// identifiant qui n'est pas un UUID (404), une note hors de 0 à 5 ou une
/// position négative (422) : une telle écriture n'entre jamais en file.
nonisolated enum PersonalWrite: Codable, Hashable, Sendable {

    case setFavorite(ServerEntity, isFavorite: Bool)

    /// 0 efface la note.
    case setRating(ServerEntity, stars: Int)

    /// `nil` efface le signet.
    case setBookmark(trackID: String, positionMs: Int64?)

    /// Par [playlist(editing:)], qui refuse ce que le serveur refuserait.
    case playlist(PlaylistWrite)

    /// La file du lecteur, qui remplace celle du serveur.
    case playQueue(PlayQueueWrite)

    /// Pose (`true`) ou retire un favori ; `nil` pour un identifiant que le
    /// serveur ne prendrait pas.
    static func favorite(_ entity: ServerEntity, _ isFavorite: Bool) -> PersonalWrite? {
        guard isServerID(entity.id) else { return nil }
        return .setFavorite(entity, isFavorite: isFavorite)
    }

    /// Pose une note de 1 à [maxStars], ou l'efface (0) ; `nil` hors bornes.
    static func rating(_ entity: ServerEntity, stars: Int) -> PersonalWrite? {
        guard isServerID(entity.id), (0...maxStars).contains(stars) else { return nil }
        return .setRating(entity, stars: stars)
    }

    /// Pose le signet de la piste, sans commentaire ; `nil` pour une position
    /// négative.
    static func bookmark(trackID: String, position: Duration) -> PersonalWrite? {
        // Le signe avant la conversion : tronquée vers zéro, une position de
        // -0,5 ms deviendrait un 0 valide.
        // Bornée aussi en haut : au-delà d'`Int64.max` millisecondes, la
        // conversion déborderait et arrêterait l'application.
        guard isServerID(trackID), position >= .zero, position < maxPosition else { return nil }
        return .setBookmark(trackID: trackID, positionMs: position.wholeMilliseconds)
    }

    /// `Int64.max` millisecondes : en dessous, `wholeMilliseconds` ne déborde
    /// pas.
    private static let maxPosition = Duration.milliseconds(Int64.max)

    /// Efface le signet de la piste ; le serveur répond 204 même sans signet.
    static func removeBookmark(trackID: String) -> PersonalWrite? {
        guard isServerID(trackID) else { return nil }
        return .setBookmark(trackID: trackID, positionMs: nil)
    }

    /// La plus haute note.
    static let maxStars = 5

    /// Ce que vise l'écriture : deux écritures de même cible se remplacent
    /// (D17), si [replacesEarlier]. `favorite:track:<id>`, `rating:album:<id>`, `bookmark:<id>`,
    /// comme les cibles d'Android.
    var target: String {
        switch self {
        case .setFavorite(let entity, _): "favorite:\(entity.kind.rawValue):\(entity.id)"
        case .setRating(let entity, _): "rating:\(entity.kind.rawValue):\(entity.id)"
        case .setBookmark(let trackID, _): "bookmark:\(trackID)"
        case .playlist(let write): write.target
        case .playQueue: "queue"
        }
    }

    /// Vrai : elle prend la place de l'écriture de même cible jamais partie
    /// (D17). Faux pour un geste sur une playlist qui s'ajoute au précédent
    /// (PL9).
    var replacesEarlier: Bool {
        switch self {
        case .setFavorite, .setRating, .setBookmark, .playQueue: true
        case .playlist(let write): write.replacesEarlier
        }
    }

    /// La requête qui l'applique, chemin relatif à `/api/v2`.
    var request: WriteRequest {
        switch self {
        case .setFavorite(let entity, let isFavorite):
            WriteRequest(
                method: isFavorite ? "PUT" : "DELETE",
                path: "favorites/\(entity.kind.rawValue)/\(entity.id)",
                body: nil,
            )
        case .setRating(let entity, let stars):
            WriteRequest(
                method: "PUT",
                path: "ratings/\(entity.kind.rawValue)/\(entity.id)",
                body: #"{"rating":\#(stars)}"#,
            )
        case .setBookmark(let trackID, let positionMs?):
            // Sans `comment` : le serveur remplace le signet, et un
            // commentaire omis efface celui d'avant. Ce client n'en écrit
            // aucun.
            WriteRequest(method: "PUT", path: "bookmarks/\(trackID)", body: #"{"position_ms":\#(positionMs)}"#)
        case .setBookmark(let trackID, nil):
            WriteRequest(method: "DELETE", path: "bookmarks/\(trackID)", body: nil)
        case .playlist(let write):
            write.request
        case .playQueue(let write):
            write.request
        }
    }

    /// Le serveur n'émet que des UUID ; tout autre identifiant répondrait 404
    /// ou 422 à chaque essai — et un `/` désignerait une autre route.
    static func isServerID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }
}

/// Une requête d'écriture : méthode, chemin relatif à `/api/v2`, corps JSON.
nonisolated struct WriteRequest: Hashable, Sendable {
    let method: String
    let path: String
    let body: String?

    /// Ce que le serveur répond quand il l'a appliquée.
    let answer: WriteAnswer

    init(method: String, path: String, body: String?, answer: WriteAnswer = .noContent) {
        self.method = method
        self.path = path
        self.body = body
        self.answer = answer
    }
}

/// La réponse qui vaut remise. Aucune autre ne la vaut, même un `2xx` : la page
/// qu'un relais sert à l'adresse même de l'écriture ne dit pas que le serveur
/// l'a reçue.
nonisolated enum WriteAnswer: Hashable, Sendable {

    /// Le `204`, sans corps.
    case noContent

    /// La playlist telle que l'écriture l'a laissée (`201` à la création,
    /// `200` ensuite) : celle d'identifiant `id`, ou une neuve (`nil`).
    case playlist(id: String?)
}

/// Une écriture en file, avec ce qu'il faut pour la remettre une fois et une
/// seule (D14, D15).
nonisolated struct PendingWrite: Codable, Hashable, Sendable, Identifiable {

    /// Le rang d'entrée dans la file du compte : la plus ancienne part
    /// d'abord (D19), et la relève retire les remises jusqu'à un rang (D16).
    let id: Int64

    /// Ne change plus une fois essayée ([WriteQueue.markTried(_:sending:)]).
    fileprivate(set) var write: PersonalWrite

    /// Tiré à l'entrée en file et envoyé à chaque essai : une écriture reçue
    /// sans que la réponse revienne ne s'applique pas deux fois (D15).
    /// Renouvelé seulement sur un 409 `conflict` (D20).
    var operationID: UUID

    /// Essais comptés (D20, D21).
    var attempts = 0

    /// Partie au moins une fois : le serveur a pu l'appliquer, elle ne se
    /// remplace plus (D17).
    var wasTried = false

    /// Reçue par le serveur : elle ne part plus, mais reste sur l'affichage
    /// jusqu'à la relève qui la ramène (D16).
    var isDelivered = false

    /// La playlist que le serveur a créée en la recevant, si c'en est une :
    /// de quoi ne plus la montrer « En attente » quand une page du journal l'a
    /// déjà ramenée.
    var createdPlaylistID: String?
}

/// La file d'écritures d'un compte (D14 à D21), sans stockage ni réseau.
///
/// Une valeur : `PersonalDataStore` la lit, la change et l'écrit d'un bloc
/// avec la projection du compte, dans une même sauvegarde — ce qui tient D16
/// (projection et file lues ensemble) sans transaction à part.
nonisolated struct WriteQueue: Codable, Equatable, Sendable {

    /// D21 : au-delà, la plus ancienne sort — sauf la tête essayée et pas
    /// encore remise, qui reste même hors des 1 000 plus récentes.
    static let capacity = 1000

    /// D21 : dix essais comptés, puis l'écriture est abandonnée.
    static let maxAttempts = 10

    /// Dans l'ordre d'entrée.
    private(set) var items: [PendingWrite] = []

    private var nextID: Int64 = 1

    init() {}

    var isEmpty: Bool { items.isEmpty }

    /// Met `write` en file avec un identifiant d'opération neuf (D15).
    ///
    /// Une écriture de même cible qui attend sans avoir jamais été essayée
    /// sort de la file, si `write` [replacesEarlier] : toucher dix fois le cœur
    /// hors ligne laisse une écriture, pas dix. Une écriture déjà essayée
    /// reste — le serveur a pu l'appliquer —, et la nouvelle la suit (D17).
    ///
    /// Au-delà de [capacity], les plus anciennes sortent, sauf une écriture
    /// essayée et pas encore remise (D21, comme `retirerAuDelaDe`
    /// d'Android) : le serveur a pu l'appliquer, et elle est peut-être en
    /// cours d'envoi. Elle ne sort que par sa réponse, ses dix essais ou
    /// l'effacement du compte. Comme la requête d'Android, les 1 000 plus
    /// récentes restent, la tête comprise si elle en est ; plus ancienne,
    /// elle reste en plus. La tournée s'arrête à la tête sur tout échec qui
    /// la garde : il n'y en a qu'une, et la file ne dépasse le plafond que
    /// d'elle.
    @discardableResult
    mutating func enqueue(_ write: PersonalWrite, operationID: UUID = UUID()) -> PendingWrite {
        if write.replacesEarlier {
            items.removeAll { $0.write.target == write.target && !$0.wasTried && !$0.isDelivered }
        }
        let pending = PendingWrite(id: nextID, write: write, operationID: operationID)
        nextID += 1
        items.append(pending)
        if items.count > Self.capacity {
            let older = items.dropLast(Self.capacity).filter { $0.wasTried && !$0.isDelivered }
            items = older + items.suffix(Self.capacity)
        }
        return pending
    }

    /// La prochaine à remettre : la plus ancienne qui n'est pas remise (D19).
    var next: PendingWrite? { items.first { !$0.isDelivered } }

    /// L'écriture `id`, si elle est encore en file.
    func item(_ id: Int64) -> PendingWrite? { items.first { $0.id == id } }

    /// La marque « essayée », posée juste avant l'envoi (D17).
    ///
    /// - Parameter write: ce qui part, si c'est plus que ce qui attendait : la
    ///   file de lecture, avec la révision qu'elle remplace (PL31).
    /// - Returns: `false` si elle a quitté la file — remplacée, abandonnée,
    ///   effacée avec son compte : elle ne part pas.
    mutating func markTried(_ id: Int64, sending write: PersonalWrite? = nil) -> Bool {
        guard let index = index(of: id) else { return false }
        items[index].wasTried = true
        if let write { items[index].write = write }
        return true
    }

    /// Le serveur l'a reçue : elle ne part plus, et reste affichée (D16).
    mutating func markDelivered(_ id: Int64, creating playlistID: String? = nil) {
        guard let index = index(of: id) else { return }
        items[index].isDelivered = true
        items[index].createdPlaylistID = playlistID
    }

    /// L'abandonne : elle quitte la file et l'affichage (D20).
    mutating func remove(_ id: Int64) {
        items.removeAll { $0.id == id }
    }

    /// Retire toutes les files de lecture : un autre appareil a remplacé
    /// celle sur laquelle elles ont été décidées (PL33).
    mutating func removePlayQueues() {
        items.removeAll { $0.write.playQueue != nil }
    }

    /// Un 409 `conflict` : un nouvel identifiant, et un essai compté (D20).
    ///
    /// - Returns: `true` si l'écriture est abandonnée, au bout de ses essais.
    mutating func renewOperation(_ id: Int64, to operationID: UUID = UUID()) -> Bool {
        guard let index = index(of: id) else { return false }
        items[index].operationID = operationID
        return countFailure(at: index)
    }

    /// Un échec compté (D20).
    ///
    /// - Returns: `true` si l'écriture est abandonnée, au bout de ses essais.
    mutating func countFailure(_ id: Int64) -> Bool {
        guard let index = index(of: id) else { return false }
        return countFailure(at: index)
    }

    /// Le rang de la dernière écriture remise, que la relève note avant sa
    /// première requête (D16).
    var lastDeliveredID: Int64? { items.last { $0.isDelivered }?.id }

    /// Retire les écritures remises jusqu'au rang `id` compris : la relève
    /// qui les a ramenées les porte désormais dans la projection (D16).
    ///
    /// Sauf celles des playlists `kept`, que cette relève n'a pas relues.
    mutating func removeDelivered(through id: Int64, keeping kept: Set<String> = []) {
        items.removeAll { item in
            guard item.isDelivered, item.id <= id else { return false }
            return item.write.playlistWrite?.playlistID.map { !kept.contains($0) } ?? true
        }
    }

    /// Retire les écritures remises de la playlist `playlistID` jusqu'au rang
    /// `id` compris : relue depuis, elle les porte déjà, et les rejouer
    /// par-dessus retirerait ou ajouterait deux fois (PL13).
    mutating func removeDelivered(through id: Int64, ofPlaylist playlistID: String) {
        items.removeAll { $0.isDelivered && $0.id <= id && $0.write.playlistWrite?.playlistID == playlistID }
    }

    private func index(of id: Int64) -> Int? { items.firstIndex { $0.id == id } }

    private mutating func countFailure(at index: Int) -> Bool {
        items[index].attempts += 1
        guard items[index].attempts >= Self.maxAttempts else { return false }
        items.remove(at: index)
        return true
    }
}

extension Duration {

    /// La durée en millisecondes entières, tronquée vers zéro.
    nonisolated var wholeMilliseconds: Int64 {
        let (seconds, attoseconds) = components
        return seconds * 1000 + attoseconds / 1_000_000_000_000_000
    }
}
