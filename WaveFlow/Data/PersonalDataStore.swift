import Foundation
import Observation

/// Les données personnelles du compte connecté — favoris, notes, historique,
/// signets et playlists —, pour les écrans et le lecteur : ce qu'ils montrent
/// ([state]) et ce qu'ils écrivent, mis en file sous le compte qui l'a fait.
///
/// Construit une fois par `WaveFlowApp`, posé dans l'environnement, et tenu
/// au courant du compte de la session par `RootView` ([update(account:)]),
/// comme `CatalogStore`. Les règles sont celles d'Android, D1 à D29 de
/// `../waveflow-android/docs/donnees-personnelles.md` ; ce qu'iOS en adapte
/// est dans `docs/donnees-personnelles-ios.md`.
///
/// Trois pièces, une seule boucle chacune :
///
/// - **la relève** ([refresh()]) : l'instantané si le compte n'a pas de
///   curseur, puis le journal page à page, puis l'accusé (D2 à D13). Une
///   seule à la fois ; les réveils reçus pendant l'une se fondent en une
///   seule suivante ; un échec attend le réveil suivant, sans boucle de
///   relance (D11) ;
/// - **la file d'écritures** ([flushWrites()]) : chaque écriture entre sur
///   disque avant son premier essai, part la plus ancienne d'abord, une à la
///   fois, et le premier échec arrête la tournée, qui reprend après une
///   attente de 30 s à 30 min (D14 à D21) ;
/// - **l'effacement d'un compte** ([eraseData(of:openings:)], D8 bis).
///
/// Tout vit sur le main actor, le stockage compris : vérifier l'époque d'un
/// compte puis écrire sa page se fait sans suspension entre les deux, ce que
/// le verrou d'Android garantissait. Seules les requêtes suspendent, et tout
/// ce qui suit une requête relit le stockage : une copie lue avant elle
/// ressusciterait ce qu'un effacement a retiré pendant.
///
/// Sans SwiftUI ni SwiftData : il s'éprouve dans le harnais Linux, sur
/// `InMemoryPersonalDataSource` et `InMemoryPersonalDataRepository` — les
/// aperçus et la galerie aussi.
@Observable
@MainActor
final class PersonalDataStore {

    /// Ce que montrent les écrans pour le compte ouvert.
    private(set) var state = PersonalDataState.loading

    /// Le compte de la session, `nil` sans session.
    private(set) var account: CatalogAccount?

    /// Vrai pendant une relève, quel que soit son compte.
    private(set) var isRefreshing = false

    /// Avance chaque fois que les titres rangés des playlists du compte ouvert
    /// ont pu changer. Une page les lit une fois ([songs(ofPlaylist:under:)]),
    /// et ne les relit que là-dessus : en décoder dix mille à chaque
    /// affichage se sentirait.
    private(set) var playlistSongsRevision = 0

    @ObservationIgnored private let source: any PersonalDataSource
    @ObservationIgnored private let repository: any PersonalDataRepository
    @ObservationIgnored private let catalogCopies: (any CatalogCopyRepository)?
    @ObservationIgnored private let retryPause: (Duration) async throws -> Void

    /// Ce que garde le compte ouvert, tel qu'il est sur disque : l'écran le
    /// relit à chaque changement sans repasser par le stockage.
    @ObservationIgnored private var current: PersonalAccountData?

    /// Vrai dès le premier [update(account:)] : avant lui, la session n'est
    /// pas encore relue, et l'absence de compte ne dit pas « sans session ».
    @ObservationIgnored private var knowsSession = false

    /// L'époque de chaque compte : le nombre de ses effacements depuis le
    /// démarrage (D8 bis). La mémoire suffit — le processus qui meurt emporte
    /// le lecteur qui l'avait lue.
    @ObservationIgnored private var epochs: [String: Int] = [:]

    /// Le nombre d'ouvertures de chaque compte depuis le démarrage : la marque
    /// d'une demande d'effacement (D8 bis).
    @ObservationIgnored private var openingCounts: [String: Int] = [:]

    // Les boucles en cours. Lues par les tests pour attendre leur fin sans
    // compter les `yield`.
    @ObservationIgnored private(set) var refreshTask: Task<Void, Never>?
    @ObservationIgnored private(set) var flushTask: Task<Void, Never>?
    @ObservationIgnored private(set) var retryTask: Task<Void, Never>?
    @ObservationIgnored private var refreshAgain = false
    @ObservationIgnored private var flushAgain = false

    /// Les comptes dont la prochaine relève doit reprendre un instantané,
    /// quel que soit leur curseur ([rereadPlaylists()]). Une marque à part :
    /// effacer le curseur rangé ne tiendrait pas, une relève en vol le récrit
    /// avec sa page. En mémoire seulement : l'app relancée, c'est un nouvel
    /// appui sur « Réessayer » qui la repose.
    @ObservationIgnored private var owedSnapshots: Set<String> = []

    /// Les playlists dont un geste a été abandonné depuis la dernière page
    /// reçue, par compte. Une lecture encore en vol peut dater d'avant le
    /// refus : elle ne les acquitte pas de `duePlaylists`, qui ne dit pas quand
    /// elles y sont entrées.
    @ObservationIgnored private var refusedSinceReading: [String: Set<String>] = [:]

    /// Les comptes dont le serveur ne compte pas les révisions de la file de
    /// lecture (PL34). Jusqu'à la fin du processus : l'apprendre demande de lire
    /// toute la file, titres compris, et un serveur se met à jour.
    @ObservationIgnored private var unversionedPlayQueues: Set<String> = []

    /// Les titres rangés des playlists du compte ouvert que sa file modifie,
    /// sans ces modifications : chaque affichage les rejoue, et les relire de
    /// la base à chaque cœur touché décoderait des mégaoctets.
    @ObservationIgnored private var editedPlaylistSongs: [String: [RemoteSong]] = [:]

    /// L'attente après le prochain échec de la file (D19).
    @ObservationIgnored private(set) var retryDelay = PersonalDataStore.minRetryDelay

    /// D3 : la plus grande page que le serveur accepte.
    static let pageSize = 500

    /// D19 : l'attente après un échec de la file double de 30 s à 30 min.
    static let minRetryDelay = Duration.seconds(30)
    static let maxRetryDelay = Duration.seconds(30 * 60)

    /// - Parameter catalogCopies: les copies du catalogue, qui ont leur propre
    ///   base ; celle d'un compte part avec ses données ([eraseData(of:openings:)]).
    /// - Parameter retryPause: l'attente d'avant une nouvelle tournée de la
    ///   file, après un échec. Elle doit lever `CancellationError` quand sa
    ///   tâche est annulée, comme `Task.sleep` : un réveil l'interrompt.
    init(
        source: any PersonalDataSource,
        repository: any PersonalDataRepository,
        catalogCopies: (any CatalogCopyRepository)? = nil,
        retryPause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    ) {
        self.source = source
        self.repository = repository
        self.catalogCopies = catalogCopies
        self.retryPause = retryPause
    }

    // MARK: - Compte

    /// Le compte de la session courante, ou `nil` sans session.
    ///
    /// Un autre compte montre ses propres données, et rien de celles d'avant
    /// (D1) ; son ouverture relance une relève et une tournée de la file
    /// (D10, D19). Le même compte ne fait rien : c'est ce qu'est un jeton
    /// rafraîchi. Une déconnexion garde les données du compte (D8 bis) : la
    /// reconnexion reprend à son curseur, et ses écritures en attente partent
    /// alors (D18).
    func update(account next: CatalogAccount?) {
        guard !knowsSession || next != account else { return }
        knowsSession = true
        account = next
        current = nil
        editedPlaylistSongs = [:]
        guard let next else {
            state = .signedOut
            return
        }
        openingCounts[next.storageKey, default: 0] += 1
        readOpenAccount()
        refresh()
        flushWrites()
    }

    // MARK: - Relève

    /// Relance une relève (D10) : à l'ouverture des pastilles Playlists et
    /// Favoris, au retour au premier plan. Si la vue était illisible, sa lecture repart
    /// aussi — c'est « Réessayer » (D26).
    func refresh() {
        if state == .unreadable { readOpenAccount() }
        guard account != nil else { return }
        if refreshTask != nil {
            refreshAgain = true
            return
        }
        // Dès maintenant, et non au départ de la tâche : un écran dessiné
        // entre les deux dirait « pas pu être lues » d'une lecture qui part.
        isRefreshing = true
        refreshTask = Task { await runRefreshes() }
    }

    private func runRefreshes() async {
        repeat {
            refreshAgain = false
            await refreshOnce()
        } while refreshAgain
        isRefreshing = false
        refreshTask = nil
    }

    /// Une relève du compte ouvert à son début. Elle écrit sous ce compte,
    /// même si la session a changé depuis (D6) — mais le client ne rend
    /// aucune réponse arrivée sous un autre titulaire : elle s'arrête alors,
    /// et celle du nouveau compte part sur son propre réveil.
    private func refreshOnce() async {
        guard let account else { return }
        let key = account.storageKey
        // L'époque se lit avant la première requête : un effacement qui passe
        // pendant l'une d'elles fait jeter sa réponse (D6).
        let epoch = epochs[key, default: 0]
        guard let start = try? stored(key) else { return }
        // Avant toute lecture : ce que le serveur avait reçu jusque-là, cette
        // relève le ramène (D16).
        let deliveredThrough = start.writes.lastDeliveredID
        // PL6 : une projection d'avant les playlists a fait avancer son curseur
        // sans elles, et leurs changements ne reviendront pas par le journal.
        // Elle reprend un instantané, et reste affichée jusqu'à lui.
        var cursor = start.projection.playlists == nil || owedSnapshots.contains(key) ? nil : start.cursor
        var lastWritten: Int64?
        var snapshotTaken = false

        do {
            pages: while true {
                guard let after = cursor else {
                    // Une seule fois par relève : un serveur qui expirerait
                    // aussitôt le curseur de son propre instantané ferait
                    // tourner la boucle.
                    guard !snapshotTaken else { break pages }
                    snapshotTaken = true
                    let snapshot = try await source.snapshot(for: account)
                    var playlistSongs = PlaylistSongsChange.all(snapshot.playlists)
                    // Comme une relecture laissée, plus bas ; mais des titres
                    // rangés qui ne se lisent plus ne valent pas mieux que
                    // ceux-ci.
                    var kept: Set<String> = []
                    let writes = try stored(key).writes
                    for id in playlistSongs.stored.keys
                    where writes.hasUncertainEdit(ofPlaylist: id, readAfter: deliveredThrough) {
                        guard let songs = (try? repository.playlistSongs(id, for: key)) ?? nil else { continue }
                        playlistSongs.stored[id] = songs
                        kept.insert(id)
                    }
                    let written = try write(key, epoch: epoch, playlistSongs: playlistSongs) { data in
                        data.cursor = snapshot.cursor
                        data.projection = PersonalProjection(snapshot: snapshot)
                        data.duePlaylists = kept.union(refusedSinceReading[key] ?? [])
                        if let deliveredThrough { data.writes.removeDelivered(through: deliveredThrough, keeping: kept) }
                    }
                    guard written else { break pages }
                    owedSnapshots.remove(key)
                    lastWritten = snapshot.cursor
                    cursor = snapshot.cursor
                    continue
                }

                let page: SyncChangesPage
                do {
                    page = try await source.changes(after: after, limit: Self.pageSize, for: account)
                } catch ServerError.cursorExpired {
                    // D5 : le journal ne remonte plus jusque-là. Jamais une
                    // reprise au plus ancien gardé, qui sauterait en silence
                    // ce que la purge a retiré : l'instantané remplace tout.
                    cursor = nil
                    continue
                }

                var changes: [PersonalProjection.Change] = []
                // Chaque playlist ne se relit qu'une fois par page : relue,
                // elle porte déjà ses changements suivants (PL5). Supprimée
                // ensuite, elle n'est plus à relire.
                let due = try stored(key).duePlaylists
                refusedSinceReading[key] = nil
                var changedPlaylists = due.sorted()
                var kept: Set<String> = []
                var playlistSongs = PlaylistSongsChange.none
                var deliveredBeforeReading: [String: Int64] = [:]
                var unreadable = false
                for raw in page.changes {
                    switch PersonalProjection.read(raw) {
                    case .change(let change):
                        changes.append(change)
                        if case .playlistRemoved(let id) = change {
                            changedPlaylists.removeAll { $0 == id }
                            playlistSongs.removed.insert(id)
                        }
                    case .playlistChanged(let id):
                        if !changedPlaylists.contains(id) { changedPlaylists.append(id) }
                    case .ignored: break
                    case .unreadable: unreadable = true
                    }
                }
                if unreadable {
                    // D4 : un type connu illisible fait reprendre un
                    // instantané, qui remplacera toute la projection.
                    cursor = nil
                    continue
                }
                // Un curseur qui n'avance pas, avec des pages annoncées
                // encore, relirait la même page sans fin.
                if page.hasMore, page.nextCursor <= after { break pages }

                // PL5 : relues avant d'écrire la page. Un échec autre qu'une
                // absence arrête la relève sans rien écrire : la suivante
                // reprend à cette page.
                for id in changedPlaylists {
                    // Ce que le serveur a reçu jusque-là, sa réponse le porte
                    // (PL13). D'un geste parti dont on n'a pas encore la
                    // réponse, avant ou pendant la lecture, rien ne dit s'il y
                    // est : rejoué par-dessus, un titre ajouté paraîtrait deux
                    // fois, et en retirer un retirerait le seul. Les titres
                    // rangés restent alors, avec les gestes qui s'y posent, et
                    // la playlist reste due.
                    let writes = try stored(key).writes
                    let delivered = writes.lastDeliveredID
                    guard !writes.hasUncertainEdit(ofPlaylist: id, readAfter: delivered) else {
                        kept.insert(id)
                        continue
                    }
                    do {
                        let detail = try await source.playlist(id: id, for: account)
                        guard try !stored(key).writes.hasUncertainEdit(ofPlaylist: id, readAfter: delivered) else {
                            kept.insert(id)
                            continue
                        }
                        deliveredBeforeReading[id] = delivered
                        changes.append(.playlistSet(detail.playlist))
                        playlistSongs.removed.remove(id)
                        playlistSongs.stored[id] = detail.songs
                    } catch ServerError.notFound {
                        changes.append(.playlistRemoved(id: id))
                        playlistSongs.removed.insert(id)
                    }
                }

                let written = try write(key, epoch: epoch, playlistSongs: playlistSongs) { data in
                    data.projection.apply(changes)
                    data.cursor = page.nextCursor
                    data.duePlaylists.subtract(due)
                    data.duePlaylists.formUnion(kept.union(refusedSinceReading[key] ?? []))
                    for (id, rank) in deliveredBeforeReading {
                        data.writes.removeDelivered(through: rank, ofPlaylist: id)
                    }
                    // Les écritures remises quittent l'affichage avec la
                    // dernière page seulement : avant, la projection ne les
                    // porte peut-être pas encore (D16). Une playlist encore
                    // due garde les siennes : ses titres sont ceux d'avant.
                    if !page.hasMore, let deliveredThrough {
                        data.writes.removeDelivered(through: deliveredThrough, keeping: data.duePlaylists)
                    }
                }
                guard written else { break pages }
                lastWritten = page.nextCursor
                cursor = page.nextCursor
                if !page.hasMore { break pages }
            }
        } catch {
            // Injoignable, panne, réponse illisible, base qui refuse : la
            // projection d'avant reste, et la relève attend le réveil suivant
            // (D11). Ce qu'elle a déjà écrit est accusé quand même (D13).
        }

        // L'accusé part après l'écriture durable, une fois, au mieux, pour le
        // dernier curseur écrit (D13) ; son échec ne défait rien. Jamais
        // depuis la base de repli en mémoire : ce qu'elle tient se perd avec
        // le processus. Ni pour un curseur qu'un effacement a retiré depuis
        // son écriture : le compte rouvert repart d'un instantané, et
        // l'appareil n'a plus ce qu'il accuserait.
        // L'époque se relit aussi juste avant chaque envoi : un 401
        // renouvelé rejoue l'accusé, et le compte a pu être effacé puis
        // rouvert pendant le renouvellement.
        if repository.keepsDataDurably, epochs[key, default: 0] == epoch,
           let lastWritten, lastWritten != start.cursor {
            try? await source.acknowledge(cursor: lastWritten, for: account) {
                self.epochs[key, default: 0] == epoch
            }
        }
    }

    // MARK: - Playlists

    /// Les titres gardés de la playlist `id` de `account`, dans l'ordre
    /// affiché par le serveur (PL3), les gestes en attente par-dessus (PL13) :
    /// ils se lisent hors ligne.
    ///
    /// - Returns: `nil` si `account` n'est pas le compte ouvert, ou si rien
    ///   n'est rangé pour cette playlist.
    /// - Throws: une base illisible.
    func songs(ofPlaylist id: String, under account: CatalogAccount) throws -> [RemoteSong]? {
        guard account == self.account else { return nil }
        guard let songs = try editedPlaylistSongs[id] ?? repository.playlistSongs(id, for: account.storageKey)
        else { return nil }
        return current?.writes.songs(songs, ofPlaylist: id) ?? songs
    }

    /// « Réessayer » sur une playlist dont les titres rangés manquent ou ne se
    /// lisent plus : ils se relisent, et une relève reprend un instantané, qui
    /// les remplace tous. Le journal seul ne les ramènerait pas tant que la
    /// playlist ne change pas.
    func rereadPlaylists() {
        guard let account else { return }
        owedSnapshots.insert(account.storageKey)
        playlistSongsRevision += 1
        refresh()
    }

    /// Crée une playlist sur le serveur, vide ou avec `song` (PL9, PL16). Elle
    /// se montre « En attente » jusqu'à ce qu'une relève la ramène.
    @discardableResult
    func createPlaylist(named name: String, with song: RemoteSong? = nil, as account: CatalogAccount) -> PlaylistEditResult {
        guard account == self.account else { return .refused }
        return edit(.create(name: name, song: song), under: account)
    }

    @discardableResult
    func renamePlaylist(_ id: String, to name: String, as account: CatalogAccount) -> PlaylistEditResult {
        guard account == self.account else { return .refused }
        guard let playlist = playlist(id) else { return .changed }
        // Le même nom ferait remonter la playlist en tête de la liste, pour
        // rien.
        guard PersonalWrite.playlistName(name) != playlist.name else { return .accepted }
        return edit(.rename(id, name: name), under: account)
    }

    /// Supprime la playlist du serveur, et donc de tous les appareils.
    @discardableResult
    func deletePlaylist(_ id: String, as account: CatalogAccount) -> PlaylistEditResult {
        guard account == self.account else { return .refused }
        guard playlist(id) != nil else { return .changed }
        return edit(.delete(id), under: account)
    }

    /// Ajoute `song` à la fin de la playlist (PL15). Le serveur admet les
    /// doublons : c'est l'écran qui n'en propose pas.
    @discardableResult
    func addSong(_ song: RemoteSong, toPlaylist id: String, as account: CatalogAccount) -> PlaylistEditResult {
        guard account == self.account else { return .refused }
        guard playlist(id) != nil else { return .changed }
        return edit(.add(id, song: song), under: account)
    }

    /// Retire le titre que l'écran montrait à `position`, `trackID`. Si la
    /// liste a bougé depuis — une relève pendant que la confirmation était
    /// ouverte —, rien ne part (PL10).
    @discardableResult
    func removeSong(
        at position: Int,
        expecting trackID: String,
        fromPlaylist id: String,
        as account: CatalogAccount,
    ) -> PlaylistEditResult {
        guard account == self.account else { return .refused }
        guard shows(trackID, at: position, inPlaylist: id) else { return .changed }
        return edit(.remove(id, position: position, trackID: trackID), under: account)
    }

    /// Déplace le titre que l'écran montrait à `from`, `trackID`, pour qu'il
    /// s'affiche à `to`, aux conditions d'un retrait.
    @discardableResult
    func moveSong(
        from: Int,
        to: Int,
        expecting trackID: String,
        inPlaylist id: String,
        as account: CatalogAccount,
    ) -> PlaylistEditResult {
        guard account == self.account else { return .refused }
        guard from != to else { return .accepted }
        guard let songs = shownSongs(ofPlaylist: id), songs.indices.contains(from), songs.indices.contains(to),
              songs[from].id == trackID
        else { return .changed }
        return edit(.move(id, from: from, to: to, trackID: trackID), under: account)
    }

    private func playlist(_ id: String) -> ServerPlaylist? {
        state.view?.playlists?.first { $0.id == id }
    }

    private func shownSongs(ofPlaylist id: String) -> [RemoteSong]? {
        guard let account, playlist(id) != nil else { return nil }
        return try? songs(ofPlaylist: id, under: account)
    }

    private func shows(_ trackID: String, at position: Int, inPlaylist id: String) -> Bool {
        guard let songs = shownSongs(ofPlaylist: id), songs.indices.contains(position) else { return false }
        return songs[position].id == trackID
    }

    private func edit(_ write: PlaylistWrite, under account: CatalogAccount) -> PlaylistEditResult {
        switch write {
        case .create(let name, _), .rename(_, let name):
            guard PersonalWrite.playlistName(name) != nil else { return .invalidName }
        case .add, .remove, .move, .delete:
            break
        }
        guard let write = PersonalWrite.playlist(editing: write) else { return .refused }
        return enqueue(write, under: account.storageKey) ? .accepted : .refused
    }

    // MARK: - Écritures

    /// Pose ou retire le favori `entity`, sous `account` — le compte que
    /// l'écran montrait au toucher.
    ///
    /// - Returns: `false` si `account` n'est plus le compte ouvert (l'action
    ///   ne passe pas au compte suivant, D24), pour un identifiant que le
    ///   serveur ne prendrait pas, ou si l'écriture n'a pas pu entrer en
    ///   file : rien n'est écrit.
    @discardableResult
    func setFavorite(_ entity: ServerEntity, _ isFavorite: Bool, as account: CatalogAccount) -> Bool {
        guard account == self.account, let write = PersonalWrite.favorite(entity, isFavorite) else { return false }
        return enqueue(write, under: account.storageKey)
    }

    /// Inverse le favori `entity` tel que l'affichage le montre (D16).
    @discardableResult
    func toggleFavorite(_ entity: ServerEntity, as account: CatalogAccount) -> Bool {
        guard account == self.account, let view = state.view else { return false }
        return setFavorite(entity, !view.isFavorite(entity), as: account)
    }

    /// Pose la note `stars` sur `entity` (0 l'efface), sous `account`, refusée
    /// comme [setFavorite(_:_:as:)] (D25).
    @discardableResult
    func rate(_ entity: ServerEntity, stars: Int, as account: CatalogAccount) -> Bool {
        guard account == self.account, let write = PersonalWrite.rating(entity, stars: stars) else { return false }
        return enqueue(write, under: account.storageKey)
    }

    /// L'époque de `account` : le lecteur la lit quand une piste commence, avec
    /// son compte, et la rend à chaque écriture de signet (D8 bis, D29).
    func epoch(of account: CatalogAccount) -> Int {
        epochs[account.storageKey, default: 0]
    }

    /// Pose le signet de la piste sous `account`, le compte de la piste, si
    /// ses données n'ont pas été effacées depuis `epoch` : une lecture
    /// commencée avant l'effacement ne recrée rien (D8 bis).
    ///
    /// Le compte n'a pas à être ouvert : une simple déconnexion ne change pas
    /// l'époque, et l'écriture attend la reconnexion du compte (D18).
    @discardableResult
    func setBookmark(trackID: String, at position: Duration, as account: CatalogAccount, epoch: Int) -> Bool {
        guard epoch == self.epoch(of: account),
              let write = PersonalWrite.bookmark(trackID: trackID, position: position)
        else { return false }
        return enqueue(write, under: account.storageKey)
    }

    /// Efface le signet de la piste, aux conditions de
    /// [setBookmark(trackID:at:as:epoch:)].
    @discardableResult
    func removeBookmark(trackID: String, as account: CatalogAccount, epoch: Int) -> Bool {
        guard epoch == self.epoch(of: account), let write = PersonalWrite.removeBookmark(trackID: trackID)
        else { return false }
        return enqueue(write, under: account.storageKey)
    }

    /// Envoie la file du lecteur, à la place de celle que le serveur garde
    /// (PL24), sous `account` et aux conditions de
    /// [setBookmark(trackID:at:as:epoch:)]. Hors ligne, elle remplace celle qui
    /// attend encore.
    @discardableResult
    func sendPlayQueue(_ queue: PlayQueueWrite, as account: CatalogAccount, epoch: Int) -> Bool {
        guard epoch == self.epoch(of: account) else { return false }
        return enqueue(.playQueue(queue), under: account.storageKey)
    }

    /// Le signet de la piste sous `account`, tel que l'affichage le montre ;
    /// `nil` sans signet, ou si `account` n'est pas le compte ouvert.
    func bookmark(trackID: String, under account: CatalogAccount) -> ServerBookmark? {
        guard account == self.account else { return nil }
        return state.view?.bookmark(trackID: trackID)
    }

    /// Met `write` en file sous `key`, sur disque avant tout essai (D14),
    /// puis réveille la file.
    private func enqueue(_ write: PersonalWrite, under key: String) -> Bool {
        // D21 bis : une file que la sauvegarde de l'appareil emporterait ne
        // prend rien — restaurée ailleurs, elle repartirait.
        guard repository.canKeepWrites() else { return false }
        do {
            var data = try stored(key)
            data.writes.enqueue(write)
            try commit(data, for: key)
        } catch {
            return false
        }
        flushWrites()
        return true
    }

    // MARK: - File d'écritures

    /// Relance une tournée de la file sans attendre (D19) : une écriture
    /// notée, une session ouverte, le retour au premier plan. Interrompt
    /// l'attente qui suit un échec.
    func flushWrites() {
        retryTask?.cancel()
        retryTask = nil
        if flushTask != nil {
            flushAgain = true
            return
        }
        flushTask = Task { await runFlushes() }
    }

    /// Comment finit une tournée.
    private enum FlushOutcome {

        /// Plus rien à remettre pour le compte ouvert.
        case emptied

        /// Pas de session, ou la session refuse : on attend qu'elle change.
        case blocked

        /// Le serveur n'a pas pris l'écriture de tête : nouvelle tournée
        /// après l'attente.
        case failed
    }

    private func runFlushes() async {
        var outcome = FlushOutcome.emptied
        repeat {
            flushAgain = false
            outcome = await flushRound()
        } while flushAgain
        flushTask = nil
        guard outcome == .failed else { return }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, Self.maxRetryDelay)
        retryTask = Task { [retryPause] in
            do {
                try await retryPause(delay)
            } catch {
                return
            }
            // Annulée entre la fin de l'attente et sa reprise : une tournée
            // l'a remplacée, et cette tâche n'a plus à toucher [retryTask],
            // qui peut déjà être la suivante. Garde non éprouvée : la course
            // tient entre deux tours du main actor.
            guard !Task.isCancelled else { return }
            self.retryTask = nil
            self.flushWrites()
        }
    }

    /// Remet les écritures du compte ouvert, la plus ancienne d'abord, jusqu'à
    /// vider sa file ou au premier échec (D19) ; puis réveille la relève si
    /// l'une d'elles a été remise (D10) — même si la marque de la remise a
    /// échoué ensuite —, ou si une playlist est à relire (PL11). Une file de
    /// lecture n'en réveille aucune : rien ne la ramènerait à l'affichage, et il
    /// en part une à chaque morceau.
    private func flushRound() async -> FlushOutcome {
        var wakesRefresh = false
        defer { if wakesRefresh { refresh() } }

        while true {
            // Une écriture ne part que vers le compte qui l'a faite (D18) :
            // celles des autres comptes attendent leur session.
            guard let account else { return .blocked }
            let key = account.storageKey
            guard let data = try? stored(key) else { return .failed }
            guard let pending = data.writes.next else { return .emptied }

            // Un effacement pendant l'envoi vide la file que celle-ci a lue :
            // son rang peut désigner, au retour, une écriture notée depuis, et
            // elle-même n'a plus à partir (D8 bis).
            let epoch = epochs[key, default: 0]
            var markRefused = false
            var write = pending.write
            let delivery: WriteDelivery
            do {
                write = try await prepared(pending, holding: data.playQueueRevision, for: account)
                delivery = try await source.deliver(write, operationID: pending.operationID, for: account) {
                    guard self.epochs[key, default: 0] == epoch else { return false }
                    // Juste avant l'envoi, la session obtenue : le serveur a
                    // pu l'appliquer même sans réponse, elle ne se remplace
                    // plus (D17). Remplacée ou retirée depuis sa lecture, elle
                    // ne part pas.
                    do {
                        return try self.modify(key) { $0.writes.markTried(pending.id, sending: write) }
                    } catch {
                        markRefused = true
                        return false
                    }
                }
            } catch {
                // Effacée pendant l'envoi : rien à noter dans une file qui
                // n'est plus la sienne ; la boucle relit celle d'aujourd'hui.
                guard epochs[key, default: 0] == epoch else { continue }
                switch Self.outcome(of: error, for: pending.write) {
                case .stays:
                    return .failed
                case .blocked:
                    return .blocked
                case .abandoned:
                    // D20 : 404 ou 422 ne changeront pas en renvoyant.
                    // L'écriture quitte la file, et l'affichage revient à la
                    // projection.
                    guard (try? modify(key, { (data: inout PersonalAccountData) -> Void in
                        data.writes.remove(pending.id)
                        data.owePlaylist(of: pending.write)
                    })) != nil else { return .failed }
                    wakesRefresh = noteAbandoned(pending.write, for: key) || wakesRefresh
                    retryDelay = Self.minRetryDelay
                    continue
                case .overtaken:
                    // PL33 : celles qui la suivent ont été décidées sur la même
                    // file, qui n'est plus là. Celle de l'autre appareil reste,
                    // et la prochaine relira la révision.
                    guard (try? modify(key, { (data: inout PersonalAccountData) -> Void in
                        data.writes.removePlayQueues()
                        data.playQueueRevision = nil
                    })) != nil else { return .failed }
                    retryDelay = Self.minRetryDelay
                    continue
                case .conflict:
                    wakesRefresh = count(pending, for: key) { $0.renewOperation(pending.id) } || wakesRefresh
                    return .failed
                case .counted:
                    wakesRefresh = count(pending, for: key) { $0.countFailure(pending.id) } || wakesRefresh
                    return .failed
                }
            }

            guard epochs[key, default: 0] == epoch else { continue }
            switch delivery {
            case .delivered where write.playQueue != nil:
                retryDelay = Self.minRetryDelay
                // PL32, d'un bloc : si la sauvegarde échoue, elle repart telle
                // quelle, et le serveur la reconnaît. Sans révision nommée, le
                // serveur a avancé depuis on ne sait où.
                guard (try? modify(key, { (data: inout PersonalAccountData) -> Void in
                    data.writes.remove(pending.id)
                    data.playQueueRevision = write.playQueue?.revision.map { $0 + 1 }
                })) != nil else { return .failed }
            case .delivered, .created:
                wakesRefresh = true
                retryDelay = Self.minRetryDelay
                // Elle reste sur l'affichage jusqu'à la relève qui la ramène
                // (D16). Si la marque échoue, elle repartira avec son
                // identifiant d'opération : le serveur la reconnaîtra (D15).
                let created = if case .created(let id) = delivery { id } else { String?.none }
                guard (try? modify(key, { $0.writes.markDelivered(pending.id, creating: created) })) != nil
                else { return .failed }
            case .withdrawn:
                // Remplacée ou retirée entre sa lecture et sa marque : celle
                // qui la suit passe ensuite. Une marque que la base refuse,
                // elle, arrête la tournée — sans quoi elle tournerait sur
                // place.
                if markRefused { return .failed }
            }
        }
    }

    /// Ce qui part pour `pending` : une file de lecture jamais essayée prend ici
    /// la révision qu'elle remplace — celle que cet appareil tient, sinon celle
    /// que le serveur rend à l'instant (PL29, PL31). Toute autre écriture part
    /// telle quelle.
    private func prepared(
        _ pending: PendingWrite,
        holding revision: Int64?,
        for account: CatalogAccount,
    ) async throws -> PersonalWrite {
        guard !pending.wasTried, let queue = pending.write.playQueue else { return pending.write }
        if let revision { return .playQueue(queue.replacing(revision: revision)) }
        let key = account.storageKey
        guard !unversionedPlayQueues.contains(key) else { return pending.write }
        let current = try await source.playQueueRevision(for: account)
        if current == nil { unversionedPlayQueues.insert(key) }
        return .playQueue(queue.replacing(revision: current))
    }

    /// Compte un échec de `pending`, par `failure`, qui dit s'il était le
    /// dernier.
    ///
    /// - Returns: `true` si une playlist est à relire : le geste est abandonné.
    private func count(_ pending: PendingWrite, for key: String, _ failure: (inout WriteQueue) -> Bool) -> Bool {
        let abandoned = try? modify(key) { data in
            let abandoned = failure(&data.writes)
            if abandoned { data.owePlaylist(of: pending.write) }
            return abandoned
        }
        return abandoned == true && noteAbandoned(pending.write, for: key)
    }

    /// Retient l'abandon de `write` pour la lecture en vol, s'il y en a une.
    ///
    /// - Returns: `true` si une playlist est à relire.
    private func noteAbandoned(_ write: PersonalWrite, for key: String) -> Bool {
        guard let id = write.playlistWrite?.playlistID else { return write.playlistWrite != nil }
        refusedSinceReading[key, default: []].insert(id)
        return true
    }

    /// Ce qu'un échec d'envoi décide de l'écriture : le tableau de D20.
    private enum FailureOutcome {

        /// Elle reste, sans essai compté, et la tournée reprendra après
        /// l'attente.
        case stays

        /// Elle reste, sans essai compté, jusqu'à ce que la session change.
        case blocked

        /// Elle sort de la file.
        case abandoned

        /// Une file de lecture décidée sur celle qu'un autre appareil a
        /// remplacée : elle sort, et celles d'après avec elle.
        case overtaken

        /// Un nouvel identifiant d'opération, et un essai compté.
        case conflict

        /// Elle reste, un essai compté.
        case counted
    }

    private static func outcome(of error: any Error, for write: PersonalWrite) -> FailureOutcome {
        switch error {
        // PL11 : un retrait ou un déplacement décidé sur une liste qui n'est
        // plus celle du serveur. Un nouvel identifiant ne le ferait pas passer,
        // et bloquerait la file derrière lui jusqu'à son dixième essai.
        case ServerError.operationConflict where write.playlistWrite?.isGuarded == true: .abandoned
        // Une autre session, une déconnexion, un renouvellement refusé pour
        // de bon, un second 401 : on attend que la session change (D18, D20).
        case is CancellationError: .blocked
        case ServerError.unauthorized, ServerError.forbidden: .blocked
        case ServerError.notFound, ServerError.validation: .abandoned
        case ServerError.queueRevisionMoved where write.playQueue != nil: .overtaken
        // Jamais sur le 409 seul : `cursor_expired` n'a rien à faire ici, et
        // tombe avec les échecs comptés.
        case ServerError.operationConflict: .conflict
        case let error as ServerError where error.isRetriable: .stays
        // Une redirection n'est jamais une écriture remise : un relais vers sa
        // page de connexion passerait sinon pour un succès. Le client la lève
        // en `redirected` ; un autre client pourrait rendre le 3xx tel quel.
        // Dans les deux cas l'écriture attend que le chemin se rouvre.
        case ServerError.redirected: .stays
        // La session n'a pas pu être obtenue sans être refusée : l'écriture
        // n'est pas partie, et le 404 ou le 500 du renouvellement n'est pas
        // une réponse de sa route (D17, D20).
        case is SessionUnavailable: .stays
        // Un 2xx qui n'est pas la réponse attendue, un 3xx rendu tel quel : rien ne
        // dit que la route l'a reçue.
        case ServerError.unexpected(let status, _) where (200..<400).contains(status): .stays
        case is URLError: .stays
        default: .counted
        }
    }

    // MARK: - Effacement

    /// Le nombre d'ouvertures de `account` depuis le démarrage : à lire au
    /// moment de la demande d'effacement, avant la déconnexion.
    func openings(of account: CatalogAccount) -> Int {
        openingCounts[account.storageKey, default: 0]
    }

    /// Efface tout ce que `account` garde sur l'appareil — la copie du
    /// catalogue, puis curseur, projection et écritures en attente —, et lui
    /// seul (D8 bis).
    ///
    /// La demande vaut pour la session fermée quand le compte avait été
    /// ouvert `openings` fois ([openings(of:)]). S'il est ouvert, ou s'est
    /// rouvert depuis, elle est abandonnée : ses données sont de nouveau
    /// celles d'une session, avec ses écritures pas encore envoyées.
    ///
    /// L'époque du compte avance d'abord, même si l'effacement échoue : une
    /// relève en vol jette ce qu'elle a lu, et un signet d'une lecture
    /// commencée avant n'entre plus en file.
    ///
    /// Deux bases, donc deux écritures, que l'application peut mourir entre :
    /// l'effacement entier se reprend alors (D8 ter), et effacer deux fois ne
    /// coûte rien. Si l'une refuse, l'autre s'efface quand même.
    func eraseData(of account: CatalogAccount, openings: Int) -> PersonalDataErasure {
        let key = account.storageKey
        guard account != self.account, openingCounts[key, default: 0] == openings else { return .abandoned }
        epochs[key, default: 0] += 1
        let copy = Result { try catalogCopies?.erase(key) }
        let data = Result { try repository.erase(key) }
        do {
            try copy.get()
            try data.get()
            return .erased
        } catch {
            return .failed
        }
    }

    // MARK: - Stockage

    /// Ce que garde `key`, tel qu'il est sur disque.
    private func stored(_ key: String) throws -> PersonalAccountData {
        if key == account?.storageKey, let current { return current }
        return try repository.load(key)
    }

    /// Écrit une page ou un instantané de la relève sous `key`, si le compte
    /// n'a pas été effacé depuis `epoch` (D6).
    ///
    /// - Returns: `false` si la réponse est jetée.
    private func write(
        _ key: String,
        epoch: Int,
        playlistSongs: PlaylistSongsChange,
        _ change: (inout PersonalAccountData) -> Void,
    ) throws -> Bool {
        guard epochs[key, default: 0] == epoch else { return false }
        var data = try stored(key)
        change(&data)
        try commit(data, playlistSongs: playlistSongs, for: key)
        return true
    }

    /// Relit `key`, le change et l'écrit s'il a changé.
    ///
    /// Relu à chaque fois : la copie d'avant une requête ressusciterait ce
    /// qu'un effacement a retiré pendant.
    @discardableResult
    private func modify<Result>(_ key: String, _ change: (inout PersonalAccountData) -> Result) throws -> Result {
        let before = try stored(key)
        var data = before
        let result = change(&data)
        if data != before { try commit(data, for: key) }
        return result
    }

    /// Sauvegarde `data`, puis le montre s'il est au compte ouvert.
    private func commit(
        _ data: PersonalAccountData,
        playlistSongs: PlaylistSongsChange = .none,
        for key: String,
    ) throws {
        try repository.save(data, playlistSongs: playlistSongs, for: key)
        guard let account, key == account.storageKey else { return }
        if playlistSongs != .none || data.writes.songEditIDs != current?.writes.songEditIDs {
            playlistSongsRevision += 1
        }
        if playlistSongs != .none { editedPlaylistSongs = [:] }
        show(data, for: account)
    }

    /// Montre `data`, le contenu rangé du compte ouvert.
    private func show(_ data: PersonalAccountData, for account: CatalogAccount) {
        current = data
        let edited = data.writes.editedPlaylistIDs
        editedPlaylistSongs = editedPlaylistSongs.filter { edited.contains($0.key) }
        for id in edited where editedPlaylistSongs[id] == nil {
            // Illisibles, ils laissent le compte du serveur ; la page de la
            // playlist, elle, le dit.
            editedPlaylistSongs[id] = (try? repository.playlistSongs(id, for: account.storageKey)) ?? nil
        }
        state = .ready(data.projection.view(for: account, with: data.writes, playlistSongs: editedPlaylistSongs))
    }

    /// Lit ce que garde le compte ouvert, et le montre ; une base illisible
    /// le dit (D26).
    private func readOpenAccount() {
        guard let account else { return }
        state = .loading
        playlistSongsRevision += 1
        editedPlaylistSongs = [:]
        do {
            let data = try repository.load(account.storageKey)
            show(data, for: account)
        } catch {
            current = nil
            state = .unreadable
        }
    }
}
