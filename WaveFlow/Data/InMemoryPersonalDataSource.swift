import Foundation

/// Les données personnelles d'un serveur tenues en mémoire, qui se comportent
/// comme lui.
///
/// Le double des aperçus, de la galerie Debug et des tests. Un faux plus
/// permissif rendrait verts des tests qui décrivent une application qui
/// n'existe pas : celui-ci tient un vrai journal, et refuse comme le serveur.
///
/// Ce qu'il imite (lu dans `../waveflow-server`, `src/api/sync/`,
/// `src/storage/sync/`, `src/services/favorites.rs`, `bookmarks.rs`,
/// `playback.rs`) :
///
/// - un curseur **global**, partagé par tous les comptes ; l'instantané rend
///   le plus haut, et `changes` ne rend que les événements du compte, dans
///   l'ordre du curseur, avec `next_cursor` égal au dernier rendu (ou à
///   `after` pour une page vide) et `has_more` ;
/// - `after` négatif ou `limit` hors de 1 à 500 : `.validation` ; un curseur
///   sous le plancher du journal ([journalFloor]) : `.cursorExpired` ;
/// - les écritures : un identifiant d'opération déjà appliqué avec la même
///   intention ne réécrit rien et répond comme la première, avec une autre
///   intention `.operationConflict` — **reconnu avant la vérification de
///   l'entité**, comme le serveur ; une entité inconnue de [knownIDs] :
///   `.notFound` ; un retrait de signet absent réussit ;
/// - les corps des événements du journal, champ pour champ ;
/// - les écritures des playlists : les positions sont celles de la liste
///   affichée, une piste qui n'est pas à la sienne répond
///   `.operationConflict`, une position hors de la liste `.validation`, une
///   playlist absente `.notFound` ; chacune fait un événement qui donne la
///   liste gardée ;
/// - les playlists : relues sans leurs pistes cachées ([hiddenTrackIDs]), que
///   leur événement donne pourtant, et `.notFound` pour une absente ;
/// - le compte : rien ne part pour un compte qui n'est pas son [holder] —
///   `CancellationError`, sans appel noté, puisque le client réel n'envoie
///   rien —, ni ne revient s'il cesse de l'être pendant que l'appel attend.
///
/// Ce qu'il n'imite pas : la visibilité par bibliothèque, l'appareil de
/// l'accusé (accepté tel quel) et le renouvellement des jetons, qui est
/// l'affaire du client réel.
final class InMemoryPersonalDataSource: PersonalDataSource {

    /// Un appel reçu, pour qu'un test vérifie ce que le store a demandé.
    enum Call: Hashable, Sendable {
        case snapshot
        case changes(after: Int64, limit: Int)
        case playlist(id: String)
        case acknowledge(cursor: Int64)
        case playQueueRevision
        case deliver(target: String, operationID: UUID)
    }

    /// Les appels reçus, dans l'ordre, refusés compris.
    private(set) var calls: [Call] = []

    /// Le compte de la connexion, `nil` pour une déconnexion.
    var holder: CatalogAccount?

    /// Les identifiants que le serveur connaît, `nil` pour tous : une
    /// écriture sur un autre répond `.notFound`.
    var knownIDs: Set<String>?

    /// Les pistes que les playlists gardent sans les montrer : fichier disparu,
    /// bibliothèque dont le compte n'est pas membre.
    var hiddenTrackIDs: Set<String> = []

    /// Faux : un serveur d'avant la révision de la file de lecture. Il ne la
    /// rend pas, et ignore celle qu'on lui nomme.
    var hasPlayQueueRevisions = true

    /// Les curseurs sous ce plancher ont été purgés : `changes` depuis l'un
    /// d'eux répond `.cursorExpired`. Le serveur d'aujourd'hui ne purge pas,
    /// mais le contrat est écrit.
    var journalFloor: Int64?

    /// Quand elle est posée, chaque appel la lève au lieu de répondre — après
    /// avoir été noté.
    var failure: (any Error)?

    /// Réponses à venir, une par appel de la sorte donnée, avant [failure] :
    /// `nil` répond normalement.
    private var nextFailures: [CallKind: [(any Error)?]] = [:]

    /// Le temps que met le client réel à obtenir la session d'une écriture —
    /// un renouvellement, par exemple —, avant la marque et l'envoi : la
    /// fenêtre où une nouvelle écriture peut remplacer celle qui va partir
    /// (D17). `nil` l'obtient aussitôt. Ce qu'elle lève remonte tel quel,
    /// sans marque ni envoi, comme un renouvellement en échec.
    var obtainingSession: (() async throws -> Void)?

    /// [obtainingSession] pour l'accusé : le temps d'un renouvellement avant
    /// l'envoi, ou avant son rejeu après un 401, où le compte peut être
    /// effacé et rouvert.
    var obtainingAcknowledgementSession: (() async throws -> Void)?

    /// Les sortes d'appels, pour [fail(_:with:)].
    enum CallKind: Hashable, Sendable {
        case snapshot, changes, playlist, acknowledge, playQueueRevision, deliver
    }

    /// Les accusés reçus, par compte.
    private(set) var acknowledgements: [CatalogAccount: [Int64]] = [:]

    private var cursor: Int64 = 0
    private var states: [CatalogAccount: AccountState] = [:]
    private var journal: [Event] = []
    private let now: () -> Date

    private var isHolding = false
    private var held: [(id: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var nextHeldID = 0
    private var callWaiters: [CheckedContinuation<Void, Never>] = []

    init(holder: CatalogAccount? = nil, now: @escaping () -> Date = { Date() }) {
        self.holder = holder
        self.now = now
    }

    // MARK: - PersonalDataSource

    func snapshot(for account: CatalogAccount) async throws -> SyncSnapshot {
        try await answer(.snapshot, kind: .snapshot, for: account)
        let state = states[account] ?? AccountState()
        return SyncSnapshot(
            cursor: cursor,
            favorites: state.favorites.map {
                .init(entityType: $0.entity.kind.rawValue, entityID: $0.entity.id, starredAtMs: $0.at)
            },
            ratings: state.ratings.map {
                .init(entityType: $0.key.kind.rawValue, entityID: $0.key.id, rating: $0.value)
            }.sorted { $0.entityID < $1.entityID },
            // Comme la requête du serveur (`ORDER BY played_at DESC, id
            // DESC LIMIT 500`) : les plus récentes par leur date, pas par
            // leur arrivée, la dernière notée d'abord à égalité. Les signaux
            // « en cours » comptent dans le plafond, comme là-bas : c'est la
            // projection qui les écarte.
            history: state.history.enumerated()
                .sorted { $0.element.at != $1.element.at ? $0.element.at > $1.element.at : $0.offset < $1.offset }
                .prefix(PersonalProjection.historyLimit)
                .map { .init(trackID: $0.element.trackID, submission: $0.element.submission, playedAtMs: $0.element.at) },
            bookmarks: state.bookmarks.map {
                .init(trackID: $0.trackID, positionMs: $0.positionMs, comment: $0.comment, updatedAtMs: $0.at)
            },
            playlists: state.playlists
                .sorted { $0.at != $1.at ? $0.at > $1.at : $0.id < $1.id }
                .map(shown),
        )
    }

    func playlist(id: String, for account: CatalogAccount) async throws -> ServerPlaylistDetail {
        try await answer(.playlist(id: id), kind: .playlist, for: account)
        guard let playlist = states[account]?.playlists.first(where: { $0.id == id }) else { throw ServerError.notFound }
        return shown(playlist)
    }

    func changes(after: Int64, limit: Int, for account: CatalogAccount) async throws -> SyncChangesPage {
        try await answer(.changes(after: after, limit: limit), kind: .changes, for: account)
        guard after >= 0, (1...500).contains(limit) else { throw ServerError.validation(message: nil) }
        if let journalFloor, after < journalFloor - 1 { throw ServerError.cursorExpired }
        let events = journal.filter { $0.account == account && $0.cursor > after }
        let page = events.prefix(limit)
        return SyncChangesPage(
            changes: page.map(\.change),
            nextCursor: page.last?.cursor ?? after,
            hasMore: events.count > limit,
        )
    }

    func acknowledge(cursor: Int64, for account: CatalogAccount, beforeSending: () -> Bool) async throws {
        try ensureHeld(by: account)
        if let obtainingAcknowledgementSession {
            try await obtainingAcknowledgementSession()
            try ensureHeld(by: account)
        }
        guard beforeSending() else { return }
        try await answer(.acknowledge(cursor: cursor), kind: .acknowledge, for: account)
        acknowledgements[account, default: []].append(cursor)
    }

    func playQueueRevision(for account: CatalogAccount) async throws -> Int64? {
        try await answer(.playQueueRevision, kind: .playQueueRevision, for: account)
        guard let queue = states[account]?.playQueue else { return 0 }
        return hasPlayQueueRevisions ? queue.revision : nil
    }

    func deliver(
        _ write: PersonalWrite,
        operationID: UUID,
        for account: CatalogAccount,
        beforeSending: () -> Bool,
    ) async throws -> WriteDelivery {
        // Comme le client réel : la session d'abord, puis la marque, puis
        // l'envoi. Sans session du compte, rien n'est noté ni marqué.
        try ensureHeld(by: account)
        if let obtainingSession {
            try await obtainingSession()
            try ensureHeld(by: account)
        }
        guard beforeSending() else { return .withdrawn }
        try await answer(.deliver(target: write.target, operationID: operationID), kind: .deliver, for: account)
        try apply(write, operationID: operationID, for: account)
        if case .playlist(.create) = write, let id = states[account]?.operations[operationID]?.playlistID {
            return .created(playlistID: id)
        }
        return .delivered
    }

    /// Applique `write` comme un envoi dont la réponse s'est perdue.
    func applyUnanswered(_ write: PersonalWrite, operationID: UUID, for account: CatalogAccount) {
        try? apply(write, operationID: operationID, for: account)
    }

    // MARK: - Ce que font les autres appareils

    /// Pose ou retire un favori sous `account`, comme le bureau le ferait.
    func setFavorite(_ entity: ServerEntity, _ isFavorite: Bool, by account: CatalogAccount) {
        try? apply(.setFavorite(entity, isFavorite: isFavorite), operationID: UUID(), for: account)
    }

    /// Pose une note (0 l'efface) sous `account`.
    func setRating(_ entity: ServerEntity, stars: Int, by account: CatalogAccount) {
        try? apply(.setRating(entity, stars: stars), operationID: UUID(), for: account)
    }

    /// Pose ou efface (`nil`) un signet sous `account`.
    func setBookmark(trackID: String, positionMs: Int64?, comment: String? = nil, by account: CatalogAccount) {
        try? apply(
            .setBookmark(trackID: trackID, positionMs: positionMs),
            operationID: UUID(),
            for: account,
            comment: comment,
        )
    }

    /// Note une écoute sous `account` : terminée (`submission`) ou « en
    /// cours ».
    func recordListen(trackID: String, submission: Bool = true, at date: Date? = nil, by account: CatalogAccount) {
        let at = Self.milliseconds(date ?? now())
        states[account, default: AccountState()].history.insert(
            .init(trackID: trackID, submission: submission, at: at),
            at: 0,
        )
        record(
            account,
            entityType: "scrobble",
            entityID: trackID,
            action: submission ? "append" : "upsert",
            payload: ["track_id": .string(trackID), "submission": .bool(submission), "played_at": .integer(at)],
        )
    }

    /// Laisse une file de lecture sous `account`, sans nommer de révision : le
    /// serveur la prend toujours.
    func setPlayQueue(_ queue: PlayQueueWrite, by account: CatalogAccount) {
        try? apply(.playQueue(queue), operationID: UUID(), for: account)
    }

    /// La file de lecture que le serveur garde pour `account`, et sa révision.
    func playQueue(of account: CatalogAccount) -> (queue: PlayQueueWrite, revision: Int64)? {
        states[account]?.playQueue
    }

    /// Crée ou modifie la playlist `id` sous `account` : son événement donne
    /// la liste gardée, pistes cachées comprises, comme celui du serveur.
    func setPlaylist(
        id: String,
        name: String,
        comment: String? = nil,
        isPublic: Bool = false,
        songs: [RemoteSong],
        by account: CatalogAccount,
    ) {
        var state = states[account] ?? AccountState()
        var payload: [String: JSONValue] = [
            "id": .string(id),
            "name": .string(name),
            "track_ids": .array(songs.map { .string($0.id) }),
        ]
        if state.playlists.contains(where: { $0.id == id }) {
            // Le serveur ne les donne qu'à une modification.
            payload["comment"] = comment.map(JSONValue.string) ?? .null
            payload["public"] = .bool(isPublic)
        }
        state.playlists.removeAll { $0.id == id }
        state.playlists.append(Playlist(
            id: id,
            name: name,
            comment: comment,
            isPublic: isPublic,
            songs: songs,
            at: Self.milliseconds(now()),
        ))
        states[account] = state
        record(
            account,
            entityType: "playlist",
            entityID: id,
            action: "upsert",
            payload: payload,
        )
    }

    /// Supprime la playlist `id` sous `account`.
    func deletePlaylist(id: String, by account: CatalogAccount) {
        states[account]?.playlists.removeAll { $0.id == id }
        record(account, entityType: "playlist", entityID: id, action: "delete", payload: [:])
    }

    /// Ajoute au journal un événement brut, tel quel : un type inconnu, un
    /// corps illisible.
    func appendRawEvent(_ change: RawSyncChange, by account: CatalogAccount) {
        cursor += 1
        journal.append(Event(cursor: cursor, account: account, change: change))
    }

    /// Fait avancer le curseur global, comme les écritures des autres
    /// comptes de l'instance.
    func advanceCursor(by count: Int64) {
        cursor += count
    }

    // MARK: - Pilotage des tests

    /// Fait lever `error` à un appel de la sorte `kind`, après `successes`
    /// réponses normales, puis répondre normalement.
    func fail(_ kind: CallKind, with error: any Error, after successes: Int = 0) {
        nextFailures[kind, default: []].append(contentsOf: Array(repeating: nil, count: successes) + [error])
    }

    /// Retient chaque appel qui arrive, jusqu'à [releaseHeld()].
    func hold() { isHolding = true }

    /// Laisse repartir les appels retenus, dans l'ordre où ils sont arrivés.
    /// Un appel dont la tâche est annulée repart seul et lève
    /// `CancellationError`.
    func releaseHeld() {
        isHolding = false
        let waiting = held
        held = []
        waiting.forEach { $0.continuation.resume() }
    }

    /// Attend que `count` appels au moins soient arrivés.
    func callsReceived(_ count: Int) async {
        while calls.count < count {
            await withCheckedContinuation { callWaiters.append($0) }
        }
    }

    // MARK: - Interne

    private struct Favorite {
        let entity: ServerEntity
        let at: Int64
    }

    private struct Listen {
        let trackID: String
        let submission: Bool
        let at: Int64
    }

    private struct Bookmark {
        let trackID: String
        let positionMs: Int64
        let comment: String?
        let at: Int64
    }

    private struct Playlist {
        let id: String
        let name: String
        let comment: String?
        let isPublic: Bool
        let songs: [RemoteSong]
        let at: Int64
    }

    private struct AccountState {
        var favorites: [Favorite] = []
        var ratings: [ServerEntity: Int] = [:]
        var history: [Listen] = []
        var bookmarks: [Bookmark] = []
        var playlists: [Playlist] = []
        var playQueue: (queue: PlayQueueWrite, revision: Int64)?
        /// L'intention de chaque opération appliquée, et la playlist qu'elle a
        /// touchée.
        var operations: [UUID: (intent: String, playlistID: String?)] = [:]
    }

    private struct Event {
        let cursor: Int64
        let account: CatalogAccount
        let change: RawSyncChange
    }

    /// Note l'appel, le retient si besoin, puis lève l'échec posé.
    private func answer(_ call: Call, kind: CallKind, for account: CatalogAccount) async throws {
        try ensureHeld(by: account)
        calls.append(call)
        let waiting = callWaiters
        callWaiters = []
        waiting.forEach { $0.resume() }

        if isHolding {
            let id = nextHeldID
            nextHeldID += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { held.append((id, $0)) }
            } onCancel: {
                Task { @MainActor [weak self] in self?.resumeHeld(id) }
            }
        }
        try Task.checkCancellation()
        // Le compte a pu changer pendant l'attente : la réponse n'appartient
        // plus à personne.
        try ensureHeld(by: account)
        if var failures = nextFailures[kind], !failures.isEmpty {
            let error = failures.removeFirst()
            nextFailures[kind] = failures
            if let error { throw error }
            return
        }
        if let failure { throw failure }
    }

    /// La playlist telle que le serveur l'affiche : sans ses pistes cachées.
    private func shown(_ playlist: Playlist) -> ServerPlaylistDetail {
        let songs = playlist.songs.filter { !hiddenTrackIDs.contains($0.id) }
        return ServerPlaylistDetail(
            playlist: ServerPlaylist(
                id: playlist.id,
                name: playlist.name,
                comment: playlist.comment,
                isPublic: playlist.isPublic,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(playlist.at) / 1000),
                songCount: songs.count,
                duration: songs.reduce(0) { $0 + $1.duration },
                coverVersion: nil,
                artworkHash: songs.first?.artworkHash,
            ),
            songs: songs,
        )
    }

    private func ensureHeld(by account: CatalogAccount) throws {
        guard holder == account else { throw CancellationError() }
    }

    private func resumeHeld(_ id: Int) {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return }
        held.remove(at: index).continuation.resume()
    }

    /// Applique `write` comme le serveur : le rejeu d'abord, l'entité
    /// ensuite, puis l'événement du journal.
    private func apply(
        _ write: PersonalWrite,
        operationID: UUID,
        for account: CatalogAccount,
        comment: String? = nil,
    ) throws {
        let intent = "\(write.target)|\(write.request.method)|\(write.request.body ?? "")|\(comment ?? "")"
        if let known = states[account]?.operations[operationID] {
            guard known.intent == intent else { throw ServerError.operationConflict }
            // Le rejeu rend la playlist telle qu'elle est : supprimée depuis,
            // il ne la trouve plus.
            if case .playlist(.delete) = write { return }
            if let id = known.playlistID, !states[account, default: AccountState()].playlists.contains(where: { $0.id == id }) {
                throw ServerError.notFound
            }
            return
        }
        if case .playlist(let edit) = write {
            let id = try apply(edit, for: account)
            states[account, default: AccountState()].operations[operationID] = (intent, id)
            return
        }
        let at = Self.milliseconds(now())
        var state = states[account] ?? AccountState()
        switch write {
        case .setFavorite(let entity, let isFavorite):
            try ensureKnown(entity.id)
            state.favorites.removeAll { $0.entity == entity }
            if isFavorite { state.favorites.insert(Favorite(entity: entity, at: at), at: 0) }
            record(
                account,
                entityType: "favorite",
                entityID: entity.id,
                action: isFavorite ? "upsert" : "delete",
                payload: [
                    "entity_type": .string(entity.kind.rawValue),
                    "entity_id": .string(entity.id),
                    "starred": .bool(isFavorite),
                ],
            )
        case .setRating(let entity, let stars):
            try ensureKnown(entity.id)
            state.ratings[entity] = stars > 0 ? stars : nil
            record(
                account,
                entityType: "rating",
                entityID: entity.id,
                action: stars == 0 ? "delete" : "upsert",
                payload: [
                    "entity_type": .string(entity.kind.rawValue),
                    "entity_id": .string(entity.id),
                    "rating": .integer(Int64(stars)),
                ],
            )
        case .setBookmark(let trackID, let positionMs?):
            try ensureKnown(trackID)
            state.bookmarks.removeAll { $0.trackID == trackID }
            state.bookmarks.insert(Bookmark(trackID: trackID, positionMs: positionMs, comment: comment, at: at), at: 0)
            record(
                account,
                entityType: "bookmark",
                entityID: trackID,
                action: "upsert",
                payload: [
                    "track_id": .string(trackID),
                    "position_ms": .integer(positionMs),
                    "comment": comment.map(JSONValue.string) ?? .null,
                ],
            )
        case .setBookmark(let trackID, nil):
            try ensureKnown(trackID)
            state.bookmarks.removeAll { $0.trackID == trackID }
            record(account, entityType: "bookmark", entityID: trackID, action: "delete", payload: ["track_id": .string(trackID)])
        case .playQueue(let queue):
            let revision = state.playQueue?.revision ?? 0
            // Avant les pistes, comme le serveur ; un refus ne retient pas
            // l'opération.
            if hasPlayQueueRevisions, let replaced = queue.revision, replaced != revision {
                throw ServerError.queueRevisionMoved
            }
            try queue.trackIDs.forEach(ensureKnown)
            state.playQueue = (queue, revision + 1)
            record(
                account,
                entityType: "queue",
                entityID: account.username,
                action: "upsert",
                payload: [
                    "track_ids": .array(queue.trackIDs.map(JSONValue.string)),
                    "current": .string(queue.currentID),
                    "position_ms": .integer(queue.positionMs),
                    "client": queue.client.map(JSONValue.string) ?? .null,
                    "revision": .integer(revision + 1),
                ],
            )
        case .playlist:
            break
        }
        state.operations[operationID] = (intent, nil)
        states[account] = state
    }

    /// Applique un geste sur une playlist, et rend son identifiant.
    private func apply(_ edit: PlaylistWrite, for account: CatalogAccount) throws -> String {
        if case .create(let name, let song) = edit {
            if let song { try ensureVisible(song.id) }
            let id = UUID().uuidString.lowercased()
            setPlaylist(id: id, name: name, songs: [song].compactMap(\.self), by: account)
            return id
        }
        guard let id = edit.playlistID, let playlist = states[account]?.playlists.first(where: { $0.id == id })
        else { throw ServerError.notFound }

        var name = playlist.name
        var songs = playlist.songs
        // Le rang, dans la liste gardée, de chaque titre affiché.
        let shown = songs.indices.filter { !hiddenTrackIDs.contains(songs[$0].id) }
        switch edit {
        case .create:
            break
        case .rename(_, let newName):
            name = newName
        case .add(_, let song):
            try ensureVisible(song.id)
            songs.append(song)
        case .remove(_, let position, let trackID):
            guard shown.indices.contains(position) else { throw ServerError.validation(message: nil) }
            guard songs[shown[position]].id == trackID else { throw ServerError.operationConflict }
            songs.remove(at: shown[position])
        case .move(_, let from, let to, let trackID):
            guard shown.indices.contains(from), shown.indices.contains(to) else { throw ServerError.validation(message: nil) }
            guard songs[shown[from]].id == trackID else { throw ServerError.operationConflict }
            let song = songs.remove(at: shown[from])
            let remaining = songs.indices.filter { !hiddenTrackIDs.contains(songs[$0].id) }
            // Devant le titre désormais affiché à `to`, ou après le dernier.
            songs.insert(song, at: remaining.indices.contains(to) ? remaining[to] : (remaining.last.map { $0 + 1 } ?? shown[from]))
        case .delete:
            deletePlaylist(id: id, by: account)
            return id
        }
        setPlaylist(
            id: id,
            name: name,
            comment: playlist.comment,
            isPublic: playlist.isPublic,
            songs: songs,
            by: account,
        )
        return id
    }

    private func ensureKnown(_ id: String) throws {
        if let knownIDs, !knownIDs.contains(id) { throw ServerError.notFound }
    }

    /// Le serveur n'ajoute à une playlist qu'une piste qu'il montre.
    private func ensureVisible(_ id: String) throws {
        try ensureKnown(id)
        if hiddenTrackIDs.contains(id) { throw ServerError.notFound }
    }

    private func record(
        _ account: CatalogAccount,
        entityType: String,
        entityID: String,
        action: String,
        payload: [String: JSONValue],
    ) {
        cursor += 1
        journal.append(Event(
            cursor: cursor,
            account: account,
            change: RawSyncChange(
                entityType: entityType,
                entityID: entityID,
                action: action,
                payload: payload,
                changedAtMs: Self.milliseconds(now()),
            ),
        ))
    }

    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }
}
