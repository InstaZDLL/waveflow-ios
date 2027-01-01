import Foundation

/// La copie locale des données personnelles d'un compte, telle que le serveur
/// les a rendues (D1 à D9), sans les écritures en attente.
///
/// Une valeur sans stockage ni réseau : l'instantané la remplace d'un bloc
/// (D2), chaque page du journal s'y applique (D3, D4). Elle se jette et se
/// reconstruit — ce n'est qu'une copie du serveur —, d'où sa base à part,
/// loin des playlists et de l'historique local.
nonisolated struct PersonalProjection: Codable, Equatable, Sendable {

    /// D7 : au plus les 500 écoutes terminées les plus récentes, la borne de
    /// l'instantané lui-même.
    static let historyLimit = 500

    /// Le plus récemment posé d'abord.
    private(set) var favorites: [ServerFavorite] = []

    private(set) var ratings: [ServerEntity: Int] = [:]

    /// La plus récente d'abord, sans doublon.
    private(set) var history: [ServerListen] = []

    /// Le plus récemment posé d'abord, un par piste (D8).
    private(set) var bookmarks: [ServerBookmark] = []

    /// Les playlists du compte, la plus récemment modifiée d'abord (PL2) ;
    /// leurs titres sont rangés à part (`PersonalDataRepository`).
    ///
    /// `nil` tant qu'aucun instantané ne les a données : c'est aussi ce que
    /// dit une projection écrite avant elles, dont le curseur a avancé sans
    /// elles. La relève reprend alors un instantané (PL6).
    private(set) var playlists: [ServerPlaylist]?

    /// Le nom du champ des playlists dit ce qu'elles portent : sous `playlists`,
    /// elles n'avaient pas la pochette de leur première piste. Ce champ-là
    /// n'est plus lu, et la relève reprend un instantané, comme pour une
    /// projection d'avant elles (PL6) ; le reste de la projection demeure.
    private enum CodingKeys: String, CodingKey {
        case favorites, ratings, history, bookmarks
        case playlists = "playlistsWithArtwork"
    }

    init() {}

    /// La projection qu'un instantané remplace d'un tenant (D2) : ce que ce
    /// client ne garde pas en est retiré comme [read(_:)] l'ignore — sortes
    /// inconnues, notes hors bornes, signaux « en cours » (D7).
    init(snapshot: SyncSnapshot) {
        favorites = snapshot.favorites.compactMap { favorite in
            ServerEntityKind(rawValue: favorite.entityType).map {
                ServerFavorite(
                    entity: ServerEntity($0, id: favorite.entityID),
                    starredAt: Self.date(favorite.starredAtMs),
                    isPending: false,
                )
            }
        }
        // Le serveur les rend déjà ainsi ; trié quand même, à égalité dans
        // l'ordre reçu : l'ordre affiché ne doit pas dépendre de la requête.
        favorites = Self.stableSorted(favorites) { ($0.starredAt ?? .distantPast) > ($1.starredAt ?? .distantPast) }
        for rating in snapshot.ratings {
            guard let kind = ServerEntityKind(rawValue: rating.entityType),
                  (1...PersonalWrite.maxStars).contains(rating.rating)
            else { continue }
            ratings[ServerEntity(kind, id: rating.entityID)] = rating.rating
        }
        for listen in snapshot.history where listen.submission {
            insert(ServerListen(trackID: listen.trackID, playedAt: Self.date(listen.playedAtMs)))
        }
        for bookmark in snapshot.bookmarks {
            bookmarks.append(ServerBookmark(
                trackID: bookmark.trackID,
                positionMs: max(bookmark.positionMs, 0),
                comment: bookmark.comment,
                updatedAt: Self.date(bookmark.updatedAtMs),
                isPending: false,
            ))
        }
        bookmarks = Self.stableSorted(bookmarks) { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        playlists = snapshot.playlists.map(\.playlist).sorted(by: Self.areInDisplayOrder)
    }

    // MARK: - Le journal

    /// Un changement du journal, lu.
    enum Change: Equatable, Sendable {
        case favoriteSet(ServerEntity, at: Date)
        case favoriteRemoved(ServerEntity)
        case ratingSet(ServerEntity, stars: Int)
        case ratingCleared(ServerEntity)
        case listened(ServerListen)
        case bookmarkSet(trackID: String, positionMs: Int64, comment: String?, at: Date)
        case bookmarkRemoved(trackID: String)

        /// La playlist telle que le serveur la rend une fois relue (PL5).
        case playlistSet(ServerPlaylist)
        case playlistRemoved(id: String)
    }

    /// Ce que dit un changement brut à ce client (D4).
    enum Reading: Equatable, Sendable {
        case change(Change)

        /// La playlist `id` a changé : elle est à relire au serveur (PL5). Le
        /// corps du journal donne la liste **gardée**, pistes invisibles
        /// comprises et sans fiche : ses positions ne sont pas celles de la
        /// liste affichée, que comprennent les écritures.
        case playlistChanged(id: String)

        /// Un type, une action ou une sorte que ce client ne garde pas : le
        /// curseur avance sans lui.
        case ignored

        /// Un type connu dont le corps ne se lit pas : la projection du compte
        /// est à reprendre d'un instantané (RFC-003).
        case unreadable
    }

    /// Lit `raw` comme le journal le décrit (tableau de
    /// `docs/donnees-personnelles-ios.md`, repris du code du serveur).
    static func read(_ raw: RawSyncChange) -> Reading {
        switch raw.entityType {
        case "favorite": readFavorite(raw)
        case "rating": readRating(raw)
        case "scrobble": readListen(raw)
        case "bookmark": readBookmark(raw)
        case "playlist": readPlaylist(raw)
        // Partages et file de lecture s'ignorent (PL7). Un lot qui les
        // garderait devra faire reprendre un instantané : ce qui passe ici ne
        // reviendra jamais par le journal (PL6).
        default: .ignored
        }
    }

    /// Applique une page du journal. Idempotent : recevoir deux fois la même
    /// page ne change rien (D4).
    mutating func apply(_ changes: [Change]) {
        changes.forEach { apply($0) }
    }

    mutating func apply(_ change: Change) {
        switch change {
        case .favoriteSet(let entity, let date):
            // À sa place par la date, et non en tête : comme Android, qui
            // trie à la lecture, une date du journal plus ancienne qu'une
            // autre déjà là — horloges du serveur — ne la double pas. À
            // égalité, la plus récemment reçue d'abord.
            favorites.removeAll { $0.entity == entity }
            let index = favorites.firstIndex { ($0.starredAt ?? .distantPast) <= date } ?? favorites.endIndex
            favorites.insert(ServerFavorite(entity: entity, starredAt: date, isPending: false), at: index)
        case .favoriteRemoved(let entity):
            favorites.removeAll { $0.entity == entity }
        case .ratingSet(let entity, let stars):
            ratings[entity] = stars
        case .ratingCleared(let entity):
            ratings[entity] = nil
        case .listened(let listen):
            // Reçue après les autres, elle est plus récente que celles du
            // même instant : le serveur range à égalité par rang décroissant.
            insert(listen, aheadOfSameInstant: true)
        case .bookmarkSet(let trackID, let positionMs, let comment, let date):
            // Comme un favori : l'ancien retiré, puis à sa place par la date.
            bookmarks.removeAll { $0.trackID == trackID }
            let index = bookmarks.firstIndex { ($0.updatedAt ?? .distantPast) <= date } ?? bookmarks.endIndex
            bookmarks.insert(
                ServerBookmark(trackID: trackID, positionMs: positionMs, comment: comment, updatedAt: date, isPending: false),
                at: index,
            )
        case .bookmarkRemoved(let trackID):
            bookmarks.removeAll { $0.trackID == trackID }
        case .playlistSet(let playlist):
            var others = (playlists ?? []).filter { $0.id != playlist.id }
            let index = others.firstIndex { Self.areInDisplayOrder(playlist, $0) } ?? others.endIndex
            others.insert(playlist, at: index)
            playlists = others
        case .playlistRemoved(let id):
            playlists?.removeAll { $0.id == id }
        }
    }

    // MARK: - L'affichage

    /// Ce que montrent les écrans : la projection, puis `writes` par-dessus,
    /// dans l'ordre de la file (D16). Un changement du serveur sur la même
    /// cible ne défait pas une écriture en attente ; une écriture remise reste
    /// posée jusqu'à la relève qui la ramène.
    ///
    /// - Parameter playlistSongs: les titres rangés des playlists que la file
    ///   modifie ([WriteQueue.editedPlaylistIDs]), qui ne sont pas dans la
    ///   projection. Une playlist qui y manque garde le compte du serveur.
    func view(
        for account: CatalogAccount,
        with writes: WriteQueue,
        playlistSongs: [String: [RemoteSong]] = [:],
    ) -> PersonalDataView {
        var ratings = ratings
        var pendingFavorites: [ServerFavorite] = []
        var pendingBookmarks: [ServerBookmark] = []
        var favoriteTargets: Set<ServerEntity> = []
        var ratingTargets: Set<ServerEntity> = []
        var bookmarkTargets: Set<String> = []
        var pendingPlaylists: [PendingServerPlaylist] = []
        var playlistNames: [String: String] = [:]
        var deletedPlaylists: Set<String> = []

        // De la plus récente à la plus ancienne : la première écriture vue
        // sur une cible est sa dernière intention, et les autres ne comptent
        // plus. Le même affichage qu'en rejouant la file dans l'ordre, sans
        // reparcourir les listes à chaque écriture : mille écritures sur
        // trois mille favoris coûtaient 13 ms par affichage (mesuré sur un
        // Mac M2, en release), refait à chaque mise en file ; 2 ms ainsi.
        for pending in writes.items.reversed() {
            switch pending.write {
            case .setFavorite(let entity, let isFavorite):
                guard favoriteTargets.insert(entity).inserted, isFavorite else { continue }
                pendingFavorites.append(ServerFavorite(entity: entity, starredAt: nil, isPending: !pending.isDelivered))
            case .setRating(let entity, let stars):
                guard ratingTargets.insert(entity).inserted else { continue }
                ratings[entity] = stars > 0 ? stars : nil
            case .setBookmark(let trackID, let positionMs):
                guard bookmarkTargets.insert(trackID).inserted, let positionMs else { continue }
                pendingBookmarks.append(
                    ServerBookmark(
                        trackID: trackID,
                        positionMs: positionMs,
                        comment: nil,
                        updatedAt: nil,
                        isPending: !pending.isDelivered,
                    ),
                )
            case .playlist(.create(let name, let song)):
                // Ramenée par une page avant la fin de la relève : la vraie
                // suffit.
                if let id = pending.createdPlaylistID, playlists?.contains(where: { $0.id == id }) == true { continue }
                pendingPlaylists.append(PendingServerPlaylist(
                    id: pending.id,
                    name: name,
                    songCount: song == nil ? 0 : 1,
                    artworkHash: song?.artworkHash,
                ))
            case .playlist(.rename(let id, let name)):
                if playlistNames[id] == nil { playlistNames[id] = name }
            case .playlist(.delete(let id)):
                deletedPlaylists.insert(id)
            case .playlist(.add), .playlist(.remove), .playlist(.move):
                // Dans l'ordre de la file, par [WriteQueue.songs(_:ofPlaylist:)].
                break
            case .playQueue:
                // Rien ne la montre : elle n'est lue que pour la reprendre.
                break
            }
        }
        let edited = writes.editedPlaylistIDs
        return PersonalDataView(
            account: account,
            favorites: pendingFavorites + favorites.filter { !favoriteTargets.contains($0.entity) },
            ratings: ratings,
            bookmarks: pendingBookmarks + bookmarks.filter { !bookmarkTargets.contains($0.trackID) },
            history: history,
            playlists: playlists?.filter { !deletedPlaylists.contains($0.id) }.map { playlist in
                let songs = edited.contains(playlist.id)
                    ? playlistSongs[playlist.id].map { writes.songs($0, ofPlaylist: playlist.id) }
                    : nil
                guard songs != nil || playlistNames[playlist.id] != nil else { return playlist }
                return playlist.showing(name: playlistNames[playlist.id] ?? playlist.name, songs: songs)
            },
            pendingPlaylists: pendingPlaylists,
        )
    }

    // MARK: - Interne

    /// La plus récemment modifiée d'abord, puis par identifiant : l'ordre du
    /// serveur (`ORDER BY updated_at DESC, id`).
    private static func areInDisplayOrder(_ lhs: ServerPlaylist, _ rhs: ServerPlaylist) -> Bool {
        lhs.updatedAt != rhs.updatedAt ? lhs.updatedAt > rhs.updatedAt : lhs.id < rhs.id
    }

    /// Range `listen` à sa place, la plus récente d'abord, et borne
    /// l'historique (D7). La même écoute reçue deux fois ne fait qu'une
    /// ligne — le serveur ne lui donne pas d'identifiant : la piste et
    /// l'instant la désignent, comme la clé de la table d'Android.
    ///
    /// À égalité d'instant, l'instantané garde l'ordre du serveur (après
    /// celles déjà rangées) ; le journal, qui rend plus tard une écoute plus
    /// récente, la met devant (`aheadOfSameInstant`).
    private mutating func insert(_ listen: ServerListen, aheadOfSameInstant: Bool = false) {
        guard !history.contains(listen) else { return }
        let index = history.firstIndex {
            aheadOfSameInstant ? $0.playedAt <= listen.playedAt : $0.playedAt < listen.playedAt
        } ?? history.endIndex
        history.insert(listen, at: index)
        if history.count > Self.historyLimit {
            history.removeLast(history.count - Self.historyLimit)
        }
    }

    private static func readFavorite(_ raw: RawSyncChange) -> Reading {
        guard raw.action == "upsert" || raw.action == "delete" else { return .ignored }
        guard let entity = targetedEntity(raw) else { return .unreadable }
        guard let kind = ServerEntityKind(rawValue: entity.type) else {
            // Une sorte que ce client n'affiche pas (D23) n'est pas
            // illisible : il ne la garde pas, c'est tout.
            return .ignored
        }
        let target = ServerEntity(kind, id: entity.id)
        return raw.action == "upsert"
            ? .change(.favoriteSet(target, at: date(raw.changedAtMs)))
            : .change(.favoriteRemoved(target))
    }

    private static func readRating(_ raw: RawSyncChange) -> Reading {
        guard raw.action == "upsert" || raw.action == "delete" else { return .ignored }
        guard let entity = targetedEntity(raw) else { return .unreadable }
        guard let kind = ServerEntityKind(rawValue: entity.type) else { return .ignored }
        let target = ServerEntity(kind, id: entity.id)
        // Un retrait efface la note, quel que soit son corps ; `rating: 0`
        // aussi.
        if raw.action == "delete" { return .change(.ratingCleared(target)) }
        switch raw.payload["rating"]?.int64Value {
        case 0?: return .change(.ratingCleared(target))
        case let stars? where (1...Int64(PersonalWrite.maxStars)).contains(stars):
            return .change(.ratingSet(target, stars: Int(stars)))
        default: return .unreadable
        }
    }

    /// Seule une écoute terminée entre dans l'historique ; le signal « en
    /// cours » (`upsert`, `submission: false`) passe (D7).
    private static func readListen(_ raw: RawSyncChange) -> Reading {
        let submission = raw.payload["submission"]?.boolValue
        guard raw.action == "append", submission != false else { return .ignored }
        // Sans `submission`, rien ne dit que l'écoute est terminée.
        guard submission == true, let playedAt = raw.payload["played_at"]?.int64Value else { return .unreadable }
        let trackID = raw.payload["track_id"]?.stringValue ?? raw.entityID
        return .change(.listened(ServerListen(trackID: trackID, playedAt: date(playedAt))))
    }

    private static func readBookmark(_ raw: RawSyncChange) -> Reading {
        let trackID = raw.payload["track_id"]?.stringValue ?? raw.entityID
        switch raw.action {
        case "delete":
            return .change(.bookmarkRemoved(trackID: trackID))
        case "upsert":
            guard let position = raw.payload["position_ms"]?.int64Value, position >= 0 else { return .unreadable }
            return .change(.bookmarkSet(
                trackID: trackID,
                positionMs: position,
                comment: raw.payload["comment"]?.stringValue,
                at: date(raw.changedAtMs),
            ))
        default:
            return .ignored
        }
    }

    /// Seul compte l'identifiant de l'entité : le corps, même illisible, ne
    /// décide de rien (PL5).
    private static func readPlaylist(_ raw: RawSyncChange) -> Reading {
        switch raw.action {
        case "upsert": .playlistChanged(id: raw.entityID)
        case "delete": .change(.playlistRemoved(id: raw.entityID))
        default: .ignored
        }
    }

    /// La sorte et l'identifiant qu'un favori ou une note visent. Le
    /// serveur les met dans le corps ; l'identifiant de l'événement est le
    /// même, et sert de repli. Sans sorte, rien ne dit ce qui est visé.
    private static func targetedEntity(_ raw: RawSyncChange) -> (type: String, id: String)? {
        guard let type = raw.payload["entity_type"]?.stringValue else { return nil }
        return (type, raw.payload["entity_id"]?.stringValue ?? raw.entityID)
    }

    private static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000)
    }

    private static func stableSorted<Element>(
        _ elements: [Element],
        by areInIncreasingOrder: (Element, Element) -> Bool,
    ) -> [Element] {
        elements.enumerated()
            .sorted { areInIncreasingOrder($0.element, $1.element) || (!areInIncreasingOrder($1.element, $0.element) && $0.offset < $1.offset) }
            .map(\.element)
    }
}
