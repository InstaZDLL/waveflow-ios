import Foundation
import Observation

/// Le catalogue du serveur tel que l'écran serveur le montre : ses albums et
/// ses artistes page par page, la recherche, et les détails ouverts.
///
/// Porté au niveau de l'application comme les autres stores, et construit une
/// fois par `WaveFlowApp` : l'écran serveur quitte la hiérarchie à chaque
/// retour aux onglets locaux, et un store tenu par lui rechargerait tout le
/// catalogue à chaque aller-retour. Le portage de `CatalogViewModel`
/// d'Android, sans les radios.
///
/// Il ne connaît ni `ServerConnection` ni le client HTTP : il reçoit le
/// compte courant ([update(account:)]) et fabrique la source de ce compte par
/// [makeSource]. C'est ce qui le laisse tourner sur `InMemoryCatalogSource`
/// dans les tests et la galerie.
///
/// Les pages ne survivent pas à un changement de compte : elles lui
/// appartiennent, et l'écran suivant pourrait être celui d'un autre. Tout se
/// vide alors et repart de la première page. Un jeton renouvelé, lui, ne
/// change pas de compte et ne recharge rien.
///
/// Sans SwiftUI : ses règles (`CatalogRules.swift`) et lui s'éprouvent dans
/// le harnais Linux.
@Observable
@MainActor
final class CatalogStore {

    private(set) var albums = CatalogPaging<RemoteAlbum>()
    private(set) var artists = CatalogPaging<RemoteArtist>()
    private(set) var search = RemoteSearchState()

    /// Les détails demandés, par identifiant.
    ///
    /// Un par page plutôt qu'un seul par sorte, comme sur Android : une page
    /// poussée sous une autre reste vivante dans la pile de SwiftUI, et revenir
    /// à l'album A depuis l'album B, ouvert de l'artiste de A, la retrouve
    /// telle qu'elle était — sans rechargement qui lui ferait perdre sa
    /// position.
    private(set) var albumDetails: [String: RemoteDetail<RemoteAlbumDetail>] = [:]
    private(set) var artistDetails: [String: RemoteDetail<RemoteArtistDetail>] = [:]

    /// Le compte dont tout ce qui est tenu ici est tiré, `nil` sans session.
    private(set) var account: CatalogAccount?

    /// Les fiches des favoris de ce compte, que la pastille Favoris pose sur
    /// ses lignes (D27). Elles suivent le compte du catalogue, et prennent ce
    /// qu'il rend : un détail ouvert, une recherche.
    let cards = FavoriteCards()

    /// Les playlists intelligentes de ce compte (PL17), que la pastille
    /// Playlists relit à son ouverture. Celles du compte sont dans
    /// `PersonalDataStore`.
    let smartPlaylists = SmartPlaylists()

    /// La file que le serveur garde pour ce compte (PL22), que la pastille
    /// Playlists relit à son ouverture.
    let leftQueue = LeftQueueOffer()

    /// « Partager le lien » (PL19) : le lien en cours, et la feuille qu'il
    /// ouvre.
    let shares = ShareLinks()

    @ObservationIgnored private let makeSource: (CatalogAccount) -> any CatalogSource
    @ObservationIgnored private let typingPause: () async throws -> Void
    @ObservationIgnored private var source: (any CatalogSource)?

    // Les chargements en vol, à annuler quand le compte change. Lus par les
    // tests pour attendre une réponse sans compter les `yield`.
    @ObservationIgnored private(set) var albumsTask: Task<Void, Never>?
    @ObservationIgnored private(set) var artistsTask: Task<Void, Never>?
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    @ObservationIgnored private(set) var detailTasks: [DetailKey: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - typingPause: de quoi laisser finir un mot avant d'interroger le
    ///     serveur, 300 ms comme Android. Une attente et non une durée : les
    ///     tests la retiennent et la libèrent eux-mêmes, plutôt que de parier
    ///     sur ce que l'exécuteur fera pendant un vrai délai. Elle doit lever
    ///     `CancellationError` quand sa tâche est annulée, comme `Task.sleep`.
    ///   - makeSource: la source d'un compte, appelée à chaque compte reçu.
    init(
        typingPause: @escaping () async throws -> Void = { try await Task.sleep(for: .milliseconds(300)) },
        makeSource: @escaping (CatalogAccount) -> any CatalogSource,
    ) {
        self.typingPause = typingPause
        self.makeSource = makeSource
    }

    // MARK: - Pastille Playlists

    /// Ce que la pastille Playlists lit à part de la relève : les intelligentes
    /// (PL17) et la file laissée ailleurs (PL22). D'un seul appel, pour que son
    /// ouverture et « Réessayer » n'en oublient aucune.
    func refreshPlaylistExtras() {
        smartPlaylists.refresh()
        leftQueue.refresh()
    }

    // MARK: - Compte

    /// Le compte de la session courante, ou `nil` sans session.
    ///
    /// Un autre compte vide tout — listes, recherche, détails — et relit la
    /// première page des deux listes. Le même compte ne fait rien : c'est ce
    /// qu'est un jeton rafraîchi.
    ///
    /// La requête du champ ne survit qu'à un changement d'utilisateur sur le
    /// même serveur. Une déconnexion ou un autre serveur l'efface : relancée
    /// là-bas, elle enverrait à un serveur un texte que l'utilisateur ne lui
    /// a jamais adressé.
    ///
    /// Une page encore ouverte n'a rien à faire ici : elle redemande son
    /// détail quand le compte change, si elle vient de son serveur
    /// (`remotePage`). Les pages d'un autre serveur, elles, se ferment : un
    /// identifiant ne vaut que pour celui qui l'a donné.
    func update(account next: CatalogAccount?) {
        guard next != account else { return }
        let leavesServer = account != nil && next?.server != account?.server
        account = next
        dropEverything(forgettingQuery: leavesServer)
        source = next.map(makeSource)
        cards.update(account: next, source: source)
        smartPlaylists.update(account: next, source: source)
        leftQueue.update(account: next, source: source)
        shares.update(account: next, source: source)
        // Sur le même serveur, la requête reste dans le champ — c'est ce que
        // l'utilisateur a tapé pour lui —, mais ses résultats venaient de
        // l'autre compte : elle repart, sous celui-ci.
        runSearch()
        loadMoreAlbums()
        loadMoreArtists()
    }

    /// Arrête tout chargement en vol et oublie tout ce qui a été lu, et la
    /// requête du champ avec si [forgettingQuery].
    private func dropEverything(forgettingQuery: Bool) {
        albumsTask?.cancel()
        artistsTask?.cancel()
        searchTask?.cancel()
        detailTasks.values.forEach { $0.cancel() }
        albumsTask = nil
        artistsTask = nil
        searchTask = nil
        detailTasks = [:]
        albums.reset()
        artists.reset()
        albumDetails = [:]
        artistDetails = [:]
        search = RemoteSearchState(query: forgettingQuery ? "" : search.query)
    }

    // MARK: - Listes

    /// Demande la page suivante d'albums, s'il y a lieu : rien si une page est
    /// déjà en vol ou si la fin est atteinte. Après un échec, redemande la
    /// même page — c'est aussi « Réessayer », que la première page ou une
    /// suivante ait échoué.
    func loadMoreAlbums() {
        loadAlbums(afterPagesWithoutNews: 0)
    }

    /// Comme [loadMoreAlbums()], pour les artistes.
    func loadMoreArtists() {
        loadArtists(afterPagesWithoutNews: 0)
    }

    private func loadAlbums(afterPagesWithoutNews count: Int) {
        let task = loadNextPage(
            \.albums,
            afterPagesWithoutNews: count,
            fetch: { try await $0.albums(offset: $1.offset, limit: $1.limit) },
            cards: { $0.map(RemoteCard.album) },
            next: { $0.loadAlbums(afterPagesWithoutNews: $1) },
        )
        if let task { albumsTask = task }
    }

    private func loadArtists(afterPagesWithoutNews count: Int) {
        let task = loadNextPage(
            \.artists,
            afterPagesWithoutNews: count,
            fetch: { try await $0.artists(offset: $1.offset, limit: $1.limit) },
            cards: { $0.map(RemoteCard.artist) },
            next: { $0.loadArtists(afterPagesWithoutNews: $1) },
        )
        if let task { artistsTask = task }
    }

    /// Lance la page suivante de [list], et rend sa tâche ; `nil` s'il n'y a
    /// pas lieu.
    ///
    /// La réponse passe par `CatalogPaging`, qui ignore celle d'une demande
    /// d'avant un changement de compte : une page de l'ancien compte arrivée
    /// après coup ne se mêle pas à la liste du nouveau.
    ///
    /// Une page pleine qui n'apporte rien de neuf — que des doublons, quand le
    /// serveur a inséré au moins une page d'éléments avant la zone déjà lue —
    /// enchaîne d'elle-même sur la suivante par [next] : aucune rangée ne
    /// paraît, et c'est l'apparition d'une rangée qui redemande la suite ;
    /// sans cela, la liste resterait figée, sans pied ni fin. L'enchaînement
    /// s'arrête après `CatalogPrefetch.maxPagesWithoutNews` pages sans
    /// nouveauté d'affilée : au-delà, c'est un serveur qui rend toujours la
    /// même page, et la suite tournerait sans fin. Elle attend alors la
    /// demande suivante — une rangée qui reparaît en remontant un peu.
    ///
    /// Une `CancellationError` que le store n'a pas demandée — la source qui
    /// abandonne d'elle-même — devient un échec : `CatalogPaging` la tairait,
    /// et une première page vide resterait « en chargement », sans rien pour
    /// réessayer.
    ///
    /// Les éléments d'une page acceptée deviennent des fiches ([cards]) : un
    /// album ou un artiste déjà vu dans sa liste ne se redemande pas à
    /// l'ouverture des favoris (D27). Les artistes d'une liste portent leur
    /// nombre d'albums, comme la fiche ; ceux de la recherche, non.
    private func loadNextPage<Item>(
        _ list: ReferenceWritableKeyPath<CatalogStore, CatalogPaging<Item>>,
        afterPagesWithoutNews count: Int,
        fetch: @escaping (any CatalogSource, CatalogPageRequest) async throws -> [Item],
        cards: @escaping ([Item]) -> [RemoteCard],
        next: @escaping (CatalogStore, Int) -> Void,
    ) -> Task<Void, Never>? {
        guard let source, let request = self[keyPath: list].nextPage() else { return nil }
        return Task { [weak self] in
            do {
                let page = try await fetch(source, request)
                guard let self else { return }
                let known = self[keyPath: list].items.count
                guard self[keyPath: list].receive(page, for: request) else { return }
                self.cards.remember(cards(page))
                let paging = self[keyPath: list]
                if CatalogPrefetch.shouldContinue(
                    endReached: paging.endReached,
                    added: paging.items.count - known,
                    pagesWithoutNewsBefore: count,
                ) {
                    next(self, count + 1)
                }
            } catch is CancellationError where !Task.isCancelled {
                self?[keyPath: list].fail(CatalogInterruption(), for: request)
            } catch {
                self?[keyPath: list].fail(error, for: request)
            }
        }
    }

    // MARK: - Recherche

    /// Ce que l'utilisateur tape dans le champ.
    ///
    /// Contrairement à la recherche locale, qui filtre en mémoire à chaque
    /// frappe, celle-ci part sur le réseau : sans délai de grâce, taper
    /// « écho » lancerait quatre requêtes dont trois inutiles. Une espace de
    /// plus ne relance rien : la requête envoyée est la même.
    func setSearchQuery(_ query: String) {
        let changed = query.nonBlank != search.query.nonBlank
        search.query = query
        if changed { runSearch() }
    }

    /// Cherche la requête du champ, après le délai de grâce.
    ///
    /// Chaque appel annule l'attente **et** l'appel précédents : une réponse
    /// lente à « éc » ne peut pas écraser celle de « écho ». Une requête vide
    /// n'attend pas : effacer le champ vide l'écran tout de suite.
    private func runSearch() {
        searchTask?.cancel()
        searchTask = nil
        guard let query = search.query.nonBlank, let source else {
            search.results = .empty
            search.isSearching = false
            search.failure = nil
            return
        }

        search.isSearching = true
        search.failure = nil
        searchTask = Task { [weak self, typingPause] in
            let results: RemoteSearchResults
            let failure: String?
            do {
                try await typingPause()
                results = try await source.search(query, offset: 0, limit: CatalogPage.size)
                failure = nil
            } catch is CancellationError where Task.isCancelled {
                // Une frappe suivante, ou un autre compte : la suite est à eux.
                // Une annulation venue de la source seule, elle, est un échec
                // — sans quoi « Recherche sur le serveur… » resterait affiché.
                return
            } catch {
                results = .empty
                failure = catalogFailureMessage(error)
            }
            // Une réponse arrivée après une frappe suivante n'a plus de
            // requête à qui appartenir.
            guard !Task.isCancelled, let self else { return }
            self.cards.remember(results.cards)
            self.search.results = results
            self.search.failure = failure
            self.search.isSearching = false
        }
    }

    // MARK: - Détails

    /// Demande le détail de l'album [id], sauf s'il est déjà là ou en route :
    /// revenir sur sa page ne la vide pas le temps d'un appel. Un échec, lui,
    /// se redemande — c'est « Réessayer ».
    func openAlbum(_ id: String) {
        open(id, key: .album(id), in: \.albumDetails, cards: \.cards) { try await $0.album(id: id) }
    }

    /// Comme [openAlbum(_:)], pour la page d'un artiste.
    func openArtist(_ id: String) {
        open(id, key: .artist(id), in: \.artistDetails, cards: \.cards) { try await $0.artist(id: id) }
    }

    private func open<Value>(
        _ id: String,
        key: DetailKey,
        in details: ReferenceWritableKeyPath<CatalogStore, [String: RemoteDetail<Value>]>,
        cards: KeyPath<Value, [RemoteCard]>,
        fetch: @escaping (any CatalogSource) async throws -> Value,
    ) {
        let current = self[keyPath: details][id]
        guard let source, current?.value == nil, current?.isLoading != true else { return }
        self[keyPath: details][id] = .loading
        detailTasks[key] = Task { [weak self] in
            let outcome: RemoteDetail<Value>
            do {
                outcome = RemoteDetail(value: try await fetch(source))
            } catch is CancellationError where Task.isCancelled {
                // Un autre compte a tout vidé, cette tâche avec : il n'y a
                // plus rien à écrire. Une annulation venue de la source seule
                // est un échec : le détail resterait sinon « en chargement »,
                // et la garde d'entrée refuserait toute nouvelle demande.
                return
            } catch {
                outcome = RemoteDetail(failure: catalogFailureMessage(error))
            }
            guard !Task.isCancelled, let self else { return }
            if let value = outcome.value { self.cards.remember(value[keyPath: cards]) }
            self[keyPath: details][id] = outcome
            self.detailTasks[key] = nil
        }
    }

    /// La clé d'un chargement de détail en vol.
    enum DetailKey: Hashable {
        case album(String)
        case artist(String)
    }
}
