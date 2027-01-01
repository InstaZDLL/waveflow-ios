import Foundation
import Testing
@testable import WaveFlow

/// Le store du catalogue distant : les pages demandées, le changement de
/// compte, la recherche et les détails, sur le faux qui pagine comme le
/// serveur.
@MainActor
struct CatalogStoreTests {

    private typealias Fixture = RemoteCatalogFixture

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://autre.exemple.com")!, username: "mara")

    /// Un store dont chaque compte a sa propre source, fabriquée à la
    /// demande : un test voit ainsi ce que le store demande à chacune.
    private final class Sources {
        var byAccount: [CatalogAccount: InMemoryCatalogSource] = [:]
        var made: [CatalogAccount] = []

        func source(for account: CatalogAccount) -> InMemoryCatalogSource {
            made.append(account)
            return byAccount[account] ?? InMemoryCatalogSource()
        }
    }

    /// Sans attente de frappe par défaut : aucun test du store ne dépend
    /// d'une horloge. Celui du délai passe une attente qu'il libère lui-même.
    private func store(_ sources: Sources, typingPause: @escaping () async throws -> Void = {}) -> CatalogStore {
        CatalogStore(typingPause: typingPause, makeSource: sources.source(for:))
    }

    /// Attend la fin de tout ce qui est en vol. Une page sans rien de neuf en
    /// enchaîne une autre, qui remplace la tâche de sa liste : on attend
    /// jusqu'à ce qu'aucune ne soit remplacée.
    private func settle(_ store: CatalogStore) async {
        while true {
            let albums = store.albumsTask
            let artists = store.artistsTask
            await albums?.value
            await artists?.value
            if store.albumsTask == albums, store.artistsTask == artists { break }
        }
        await store.searchTask?.value
        for task in store.detailTasks.values { await task.value }
    }

    // MARK: - Compte

    @Test func asksNothingWithoutAccount() {
        let sources = Sources()
        let store = store(sources)

        store.loadMoreAlbums()
        store.openAlbum("a")

        #expect(sources.made.isEmpty)
        #expect(store.albumDetails.isEmpty)
    }

    @Test func readsTheFirstPagesOnceThereIsAnAccount() async {
        let source = InMemoryCatalogSource(
            albums: Fixture.numberedAlbums(3),
            artists: [Fixture.detail(Fixture.artist("mara"))],
        )
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)

        store.update(account: first)
        await settle(store)

        #expect(source.calls == [.albums(offset: 0, limit: 50), .artists(offset: 0, limit: 50)])
        #expect(store.albums.items.map(\.id) == ["album-000", "album-001", "album-002"])
        #expect(store.artists.items.map(\.id) == ["mara"])
    }

    /// Un jeton rafraîchi ne change pas de compte : rien ne se relit.
    @Test func sameAccountReloadsNothing() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)

        store.update(account: first)
        await settle(store)
        store.update(account: first)
        await settle(store)

        #expect(sources.made == [first])
        #expect(source.calls.count == 2)
    }

    /// Un autre compte vide tout et repart de la première page, chez lui.
    @Test func anotherAccountStartsOver() async {
        let sources = Sources()
        sources.byAccount[first] = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let other = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("ailleurs"))])
        sources.byAccount[second] = other
        let store = store(sources)
        store.update(account: first)
        await settle(store)
        store.openAlbum("album-000")
        await settle(store)

        store.update(account: second)
        #expect(store.albums.items.isEmpty)
        #expect(store.albumDetails.isEmpty)
        await settle(store)

        #expect(other.calls.prefix(2) == [.albums(offset: 0, limit: 50), .artists(offset: 0, limit: 50)])
        #expect(store.albums.items.map(\.id) == ["ailleurs"])
    }

    /// La page de l'ancien compte, arrivée après le changement, ne se mêle
    /// pas à la liste du nouveau.
    @Test func dropsAPageOfThePreviousAccount() async {
        let sources = Sources()
        let old = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        old.hold()
        sources.byAccount[first] = old
        sources.byAccount[second] = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("ailleurs"))])
        let store = store(sources)
        store.update(account: first)
        let stale = store.albumsTask
        await old.callReceived()

        store.update(account: second)
        await settle(store)
        old.releaseHeld()
        await stale?.value

        #expect(store.albums.items.map(\.id) == ["ailleurs"])
    }

    /// Une source qui abandonne d'elle-même (`CancellationError`) sans que le
    /// store ait rien annulé — le client, quand la session lui échappe sous
    /// le même compte. Chaque vue le dit en échec, et « Réessayer » relit :
    /// se taire laisserait une liste, une page et une recherche en attente
    /// sans fin.
    @Test func failsWhenTheSourceGivesUpOnItsOwn() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        source.failure = CancellationError()
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("album")
        store.openAlbum("album-000")
        await settle(store)

        let unexpected = "Une erreur inattendue est survenue."
        #expect(store.albums.body == .failed(unexpected))
        #expect(store.search.body == .failed(unexpected))
        #expect(remotePage(store.albumDetails["album-000"], account: store.account, origin: first.server)
            == .failed(unexpected, canRetry: true))

        source.failure = nil
        store.loadMoreAlbums()
        store.openAlbum("album-000")
        await settle(store)

        #expect(store.albums.items.count == 3)
        #expect(store.albumDetails["album-000"]?.value?.album.id == "album-000")
    }

    /// Un autre compte annule les tâches du store : leurs réponses, même
    /// levées en `CancellationError`, ne s'affichent pas en échec, et le
    /// nouveau compte relit tout.
    @Test func showsNoFailureWhenAnotherAccountCancels() async {
        let sources = Sources()
        let old = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        old.hold()
        sources.byAccount[first] = old
        sources.byAccount[second] = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("ailleurs"))])
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("album")
        store.openAlbum("album-000")
        // Les quatre appels — albums, artistes, recherche, album — en vol.
        while old.calls.count < 4 { await Task.yield() }
        let stale = [store.albumsTask, store.artistsTask, store.searchTask] + store.detailTasks.values.map { $0 }

        store.update(account: second)
        old.releaseHeld()
        for task in stale { await task?.value }
        await settle(store)

        #expect(store.albums.items.map(\.id) == ["ailleurs"])
        #expect(store.search.failure == nil)
        #expect(store.albumDetails.isEmpty)
    }

    @Test func forgetsEverythingWithoutSession() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("album")
        await settle(store)
        store.openAlbum("album-000")
        await settle(store)
        let callsBefore = source.calls.count

        store.update(account: nil)
        await settle(store)

        #expect(store.account == nil)
        #expect(store.albums.items.isEmpty)
        #expect(store.albumDetails.isEmpty)
        #expect(store.search.results.isEmpty)
        #expect(source.calls.count == callsBefore)
    }

    // MARK: - Pages

    @Test func readsThePagesInTurnUntilAShortOne() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(120))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)

        store.loadMoreAlbums()
        await settle(store)
        store.loadMoreAlbums()
        await settle(store)
        store.loadMoreAlbums()
        await settle(store)

        let albumCalls = source.calls.filter { if case .albums = $0 { true } else { false } }
        #expect(albumCalls == [
            .albums(offset: 0, limit: 50),
            .albums(offset: 50, limit: 50),
            .albums(offset: 100, limit: 50),
        ])
        #expect(store.albums.items.count == 120)
        #expect(store.albums.endReached)
    }

    /// Le défilement redemande sans attendre : une page à la fois.
    @Test func asksForOnePageAtATime() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(120))
        source.hold()
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)

        store.loadMoreAlbums()
        store.loadMoreAlbums()
        source.releaseHeld()
        await settle(store)

        #expect(source.calls.filter { if case .albums = $0 { true } else { false } }.count == 1)
    }

    /// « Réessayer » redemande la page qui a échoué, au même offset, sans rien
    /// perdre de ce qui est lu.
    @Test func retriesTheFailedPage() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(60))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)
        source.failure = ServerError.unavailable

        store.loadMoreAlbums()
        await settle(store)
        #expect(store.albums.footer == .failed("Le serveur n'a pas pu répondre."))
        source.failure = nil
        store.loadMoreAlbums()
        await settle(store)

        #expect(source.calls.suffix(2) == [.albums(offset: 50, limit: 50), .albums(offset: 50, limit: 50)])
        #expect(store.albums.items.count == 60)
        #expect(store.albums.footer == .none)
    }

    /// Une page faite de doublons — le serveur a inséré une page d'albums
    /// avant la zone lue — n'ajoute aucune rangée : la suivante part d'elle-
    /// même, sans attendre une rangée nouvelle qui ne viendrait pas.
    @Test func continuesPastAPageOfDuplicates() async {
        let source = ScriptedPagesSource(albums: { offset in
            switch offset {
            case 0, 50: Self.albums(0..<50)
            default: Self.albums(50..<60)
            }
        })
        let store = CatalogStore(typingPause: {}) { _ in source }
        store.update(account: first)
        await settle(store)

        store.loadMoreAlbums()
        await settle(store)

        #expect(source.albumOffsets == [0, 50, 100])
        #expect(store.albums.items.count == 60)
        #expect(store.albums.endReached)
    }

    /// La même règle vaut pour les artistes.
    @Test func continuesPastAPageOfDuplicateArtists() async {
        let source = ScriptedPagesSource(artists: { offset in
            offset < 100 ? (0..<50).map { Fixture.artist(String(format: "artist-%03d", $0)) } : []
        })
        let store = CatalogStore(typingPause: {}) { _ in source }
        store.update(account: first)
        await settle(store)

        store.loadMoreArtists()
        await settle(store)

        #expect(source.artistOffsets == [0, 50, 100])
        #expect(store.artists.items.count == 50)
        #expect(store.artists.endReached)
    }

    /// Un serveur qui rend toujours la même page ne fait pas tourner la
    /// suite sans fin : quatre pages sans nouveauté par demande, puis elle
    /// attend la demande suivante.
    @Test func stopsAfterFourPagesWithoutNews() async {
        let source = ScriptedPagesSource(albums: { offset in offset < 2000 ? Self.albums(0..<50) : [] })
        let store = CatalogStore(typingPause: {}) { _ in source }
        store.update(account: first)
        await settle(store)

        store.loadMoreAlbums()
        await settle(store)
        #expect(source.albumOffsets == [0, 50, 100, 150, 200])
        #expect(store.albums.isLoading == false)
        #expect(store.albums.endReached == false)

        store.loadMoreAlbums()
        await settle(store)
        #expect(source.albumOffsets == [0, 50, 100, 150, 200, 250, 300, 350, 400])
    }

    private static func albums(_ range: Range<Int>) -> [RemoteAlbum] {
        range.map { Fixture.album(String(format: "album-%03d", $0)) }
    }

    // MARK: - Recherche

    /// Taper vite ne lance qu'une requête : la dernière, une fois l'attente
    /// de frappe passée.
    ///
    /// L'attente est retenue par le test, pas par une horloge : rien ne part
    /// tant qu'il ne l'a pas libérée, quel que soit le rythme de l'exécuteur.
    /// Chaque frappe attend que sa recherche soit entrée dans l'attente :
    /// tapées dans le même tour, les trois seraient annulées avant même de
    /// démarrer, et le test passerait sans attente. Sans attente du tout, le
    /// rendez-vous ne viendrait jamais : la limite de temps le relâche, et
    /// le test tombe au lieu de rester pendu.
    @Test(.timeLimit(.minutes(1)))
    func searchesOnlyOnceTheTypingPauses() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let sources = Sources()
        sources.byAccount[first] = source
        let pause = HeldPause()
        let store = store(sources, typingPause: { try await pause.wait() })
        store.update(account: first)
        await settle(store)
        let searches = { source.calls.filter { if case .search = $0 { true } else { false } } }

        for (index, query) in ["a", "al", "album-001"].enumerated() {
            store.setSearchQuery(query)
            await pause.reached(index + 1)
        }
        #expect(pause.entered == 3)
        #expect(searches().isEmpty)
        #expect(store.search.body == .searching)
        pause.release()
        await settle(store)

        #expect(searches() == [.search(query: "album-001", offset: 0, limit: 50)])
        #expect(store.search.results.albums.map(\.id) == ["album-001"])
        #expect(store.search.isSearching == false)
    }

    /// Une espace de plus envoie la même requête : rien ne repart.
    @Test func ignoresASpaceMore() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("album")
        await settle(store)

        store.setSearchQuery("album ")
        await settle(store)

        #expect(source.calls.filter { if case .search = $0 { true } else { false } }.count == 1)
        #expect(store.search.query == "album ")
    }

    /// Effacer le champ vide l'écran tout de suite, sans appel.
    @Test func clearsAtOnceWhenTheFieldEmpties() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("album")
        await settle(store)

        store.setSearchQuery("")

        #expect(store.search.results.isEmpty)
        #expect(store.search.isSearching == false)
        #expect(store.search.isActive == false)
    }

    @Test func saysASearchFailed() async {
        let source = InMemoryCatalogSource(albums: Fixture.numberedAlbums(3))
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)
        source.failure = ServerError.unauthorized

        store.setSearchQuery("album")
        await settle(store)

        #expect(store.search.body == .failed("Session expirée. Reconnecte-toi."))
    }

    /// Une réponse lente à « a » arrivée après la frappe de « ab » n'écrase
    /// pas ses résultats — même d'une source qui ne s'arrête pas quand on
    /// l'annule.
    @Test func dropsTheAnswerToAnOlderQuery() async {
        let source = StubbornSearchSource()
        let store = CatalogStore(typingPause: {}) { _ in source }
        store.update(account: first)
        store.setSearchQuery("a")
        let older = store.searchTask
        await source.received("a")

        store.setSearchQuery("ab")
        await source.received("ab")
        source.answer("ab")
        await store.searchTask?.value
        source.answer("a")
        await older?.value

        #expect(store.search.results.albums.map(\.title) == ["ab"])
    }

    /// Sous un autre compte du même serveur, la requête du champ repart chez
    /// lui : c'est à ce serveur que l'utilisateur l'a tapée.
    @Test func searchesAgainUnderAnotherAccount() async {
        let sameServer = CatalogAccount(server: first.server, username: "mara")
        let sources = Sources()
        sources.byAccount[first] = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("écho ici"))])
        let other = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("écho là-bas"))])
        sources.byAccount[sameServer] = other
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("écho")
        await settle(store)

        store.update(account: sameServer)
        await settle(store)

        #expect(store.search.query == "écho")
        #expect(other.calls.contains(.search(query: "écho", offset: 0, limit: 50)))
        #expect(store.search.results.albums.map(\.title) == ["écho là-bas"])
    }

    /// Un autre serveur ne reçoit pas la requête tapée pour le précédent :
    /// le champ se vide, et rien ne part chez lui.
    @Test func forgetsTheQueryOnAnotherServer() async {
        let sources = Sources()
        sources.byAccount[first] = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("écho ici"))])
        let other = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("écho là-bas"))])
        sources.byAccount[second] = other
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("écho")
        await settle(store)

        store.update(account: second)
        await settle(store)

        #expect(store.search.query.isEmpty)
        #expect(store.search.isActive == false)
        #expect(!other.calls.contains { if case .search = $0 { true } else { false } })
    }

    /// Se déconnecter efface la requête : reconnecté, même au même serveur,
    /// le champ repart vide et rien ne se cherche tout seul.
    @Test func forgetsTheQueryWhenSigningOut() async {
        let source = InMemoryCatalogSource(albums: [Fixture.detail(Fixture.album("écho ici"))])
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        store.setSearchQuery("écho")
        await settle(store)

        store.update(account: nil)
        #expect(store.search.query.isEmpty)
        store.update(account: first)
        await settle(store)

        #expect(store.search.query.isEmpty)
        #expect(source.calls.filter { if case .search = $0 { true } else { false } }.count == 1)
    }

    // MARK: - Détails

    @Test func readsADetailOnce() async {
        let detail = Fixture.detail(Fixture.album("a"), songs: 2)
        let source = InMemoryCatalogSource(albums: [detail])
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)

        store.openAlbum("a")
        #expect(store.albumDetails["a"] == .loading)
        store.openAlbum("a")
        await settle(store)
        store.openAlbum("a")

        #expect(store.albumDetails["a"]?.value == detail)
        #expect(source.calls.filter { $0 == .album(id: "a") }.count == 1)
    }

    /// Un échec se redemande : c'est « Réessayer ».
    @Test func readsAFailedDetailAgain() async {
        let artist = Fixture.detail(Fixture.artist("mara"))
        let source = InMemoryCatalogSource(artists: [artist])
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)
        source.failure = URLError(.timedOut)

        store.openArtist("mara")
        await settle(store)
        #expect(store.artistDetails["mara"]?.failure == "Serveur injoignable.")
        source.failure = nil
        store.openArtist("mara")
        await settle(store)

        #expect(store.artistDetails["mara"]?.value == artist)
    }

    /// Un album absent du serveur (404) se dit comme tout refus du serveur,
    /// avec « Réessayer » — comme Android, qui ne distingue pas le 404.
    @Test func reportsAMissingAlbumAsAnUnansweredRequest() async {
        let sources = Sources()
        sources.byAccount[first] = InMemoryCatalogSource()
        let store = store(sources)
        store.update(account: first)
        await settle(store)

        store.openAlbum("absent")
        await settle(store)

        #expect(remotePage(store.albumDetails["absent"], account: store.account, origin: first.server)
            == .failed("Le serveur n'a pas pu répondre.", canRetry: true))
    }

    // MARK: - Fiches des favoris

    /// D27 : un détail ouvert range les fiches qu'il donne — l'album et ses
    /// pistes —, et la pastille Favoris ne les redemande pas.
    @Test func openedDetailGivesItsCards() async {
        let detail = Fixture.detail(Fixture.album("a"), songs: 2)
        let source = InMemoryCatalogSource(albums: [detail], holder: first)
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)

        store.openAlbum("a")
        await settle(store)
        await store.cards.load(ServerEntity(.track, id: "a-2"))

        #expect(store.cards.lookups[ServerEntity(.album, id: "a")] == .loaded(.album(detail.album)))
        #expect(store.cards.lookups[ServerEntity(.track, id: "a-2")] == .loaded(.track(detail.songs[1])))
        #expect(!source.calls.contains { if case .card = $0 { true } else { false } })
    }

    /// Les albums et les artistes des listes sont des fiches (D27) : un
    /// favori déjà vu dans sa grille ne se redemande pas.
    @Test func listedAlbumsAndArtistsGiveTheirCards() async {
        let detail = Fixture.detail(Fixture.album("a"), songs: 1)
        let artist = Fixture.detail(Fixture.artist("mara", albumCount: 3))
        let source = InMemoryCatalogSource(albums: [detail], artists: [artist], holder: first)
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        await settle(store)

        await store.cards.load(ServerEntity(.album, id: "a"))
        await store.cards.load(ServerEntity(.artist, id: "mara"))

        #expect(store.cards.lookups[ServerEntity(.album, id: "a")] == .loaded(.album(detail.album)))
        #expect(store.cards.lookups[ServerEntity(.artist, id: "mara")] == .loaded(.artist(artist.artist)))
        #expect(!source.calls.contains { if case .card = $0 { true } else { false } })
    }

    /// Les fiches suivent le compte du catalogue.
    @Test func cardsFollowTheAccount() async {
        let detail = Fixture.detail(Fixture.album("a"), songs: 1)
        let sources = Sources()
        sources.byAccount[first] = InMemoryCatalogSource(albums: [detail], holder: first)
        let store = store(sources)
        store.update(account: first)
        store.openAlbum("a")
        await settle(store)
        #expect(!store.cards.lookups.isEmpty)

        store.update(account: second)

        #expect(store.cards.lookups.isEmpty)
        #expect(store.cards.account == second)
    }

    /// Ouverte hors ligne, la pastille Playlists n'a ni intelligentes ni file
    /// laissée ailleurs ; « Réessayer » relit les deux.
    @Test func retryingPlaylistsReadsTheLeftQueueToo() async {
        let source = InMemoryCatalogSource(holder: first)
        source.leftQueue = LeftQueue(songs: [Fixture.song("a")], currentID: "a", positionMs: 0, client: "Pixel 8")
        source.failure = URLError(.notConnectedToInternet)
        let sources = Sources()
        sources.byAccount[first] = source
        let store = store(sources)
        store.update(account: first)
        store.refreshPlaylistExtras()
        await store.smartPlaylists.listTask?.value
        await store.leftQueue.task?.value
        #expect(store.smartPlaylists.list == .failed)
        #expect(store.leftQueue.queue == nil)

        source.failure = nil
        store.refreshPlaylistExtras()
        await store.smartPlaylists.listTask?.value
        await store.leftQueue.task?.value

        #expect(store.smartPlaylists.list == .playlists([]))
        #expect(store.leftQueue.queue == source.leftQueue)
    }

    /// Le partage suit le compte du catalogue (PL21) : un lien prêt s'oublie
    /// avec lui.
    @Test func sharesFollowTheAccount() async {
        let detail = Fixture.detail(Fixture.album("a"), songs: 1)
        let sources = Sources()
        sources.byAccount[first] = InMemoryCatalogSource(albums: [detail], holder: first)
        let store = store(sources)
        store.update(account: first)
        store.shares.share(detail.songs, named: "a", as: first)
        await store.shares.task?.value
        #expect(store.shares.link != nil)

        store.update(account: second)

        #expect(store.shares.link == nil)
    }
}

/// Une source dont la recherche ne répond que quand le test le dit, et qui
/// ignore l'annulation — comme une réponse déjà en route quand la frappe
/// suivante arrive. Le reste du catalogue est vide.
@MainActor
private final class StubbornSearchSource: CatalogSource {

    private var pending: [String: CheckedContinuation<Void, Never>] = [:]
    private var waiters: [String: CheckedContinuation<Void, Never>] = [:]

    func received(_ query: String) async {
        guard pending[query] == nil else { return }
        await withCheckedContinuation { waiters[query] = $0 }
    }

    func answer(_ query: String) {
        pending.removeValue(forKey: query)?.resume()
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults {
        await withCheckedContinuation { continuation in
            pending[query] = continuation
            waiters.removeValue(forKey: query)?.resume()
        }
        return RemoteSearchResults(artists: [], albums: [RemoteCatalogFixture.album(query)], songs: [])
    }

    func albums(offset: Int, limit: Int) async throws -> [RemoteAlbum] { [] }
    func artists(offset: Int, limit: Int) async throws -> [RemoteArtist] { [] }
    func album(id: String) async throws -> RemoteAlbumDetail { throw ServerError.notFound }
    func artist(id: String) async throws -> RemoteArtistDetail { throw ServerError.notFound }
    func streamTicket(trackID: String, for account: CatalogAccount) async throws -> StreamTicket {
        throw ServerError.notFound
    }

    func card(of entity: ServerEntity, for account: CatalogAccount) async throws -> RemoteCard {
        throw ServerError.notFound
    }

    func lyrics(trackID: String, for account: CatalogAccount) async throws -> Lyrics? { nil }

    func smartPlaylists(for account: CatalogAccount) async throws -> [ServerSmartPlaylist] { [] }

    func smartPlaylist(id: String, for account: CatalogAccount) async throws -> ServerSmartPlaylistDetail {
        throw ServerError.notFound
    }

    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue? { nil }

    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL {
        throw ServerError.notFound
    }
}

/// Une attente de frappe que le test libère lui-même : aucune horloge.
/// Comme `Task.sleep`, elle lève `CancellationError` quand sa tâche a été
/// annulée — à sa libération, la seule fin qu'elle connaisse ici.
@MainActor
private final class HeldPause {

    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [(id: Int, count: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var nextArrivalID = 0

    /// Les recherches entrées dans l'attente, annulées comprises.
    private(set) var entered = 0

    func wait() async throws {
        entered += 1
        let arrived = arrivals.filter { $0.count <= entered }
        arrivals.removeAll { $0.count <= entered }
        arrived.forEach { $0.continuation.resume() }
        await withCheckedContinuation { waiting.append($0) }
        try Task.checkCancellation()
    }

    /// Rend la main quand [count] recherches sont entrées dans l'attente.
    ///
    /// Relâché aussi quand la tâche du test est annulée — par sa limite de
    /// temps, qui ne reprend pas une continuation d'elle-même.
    func reached(_ count: Int) async {
        guard entered < count else { return }
        let id = nextArrivalID
        nextArrivalID += 1
        await withTaskCancellationHandler {
            await withCheckedContinuation { arrivals.append((id, count, $0)) }
        } onCancel: {
            // Hors du main actor, parfois avant que la continuation soit
            // posée : le saut vers lui passe après elle.
            Task { @MainActor in self.giveUp(id) }
        }
    }

    private func giveUp(_ id: Int) {
        guard let index = arrivals.firstIndex(where: { $0.id == id }) else { return }
        arrivals.remove(at: index).continuation.resume()
    }

    func release() {
        let released = waiting
        waiting = []
        released.forEach { $0.resume() }
    }
}

/// Des listes qu'un test écrit page par page, selon l'offset demandé : de
/// quoi rendre des doublons, comme un serveur qui insère pendant le
/// défilement. La recherche et les détails sont vides.
@MainActor
private final class ScriptedPagesSource: CatalogSource {

    private let albumPage: (Int) -> [RemoteAlbum]
    private let artistPage: (Int) -> [RemoteArtist]
    private(set) var albumOffsets: [Int] = []
    private(set) var artistOffsets: [Int] = []

    init(
        albums: @escaping (Int) -> [RemoteAlbum] = { _ in [] },
        artists: @escaping (Int) -> [RemoteArtist] = { _ in [] },
    ) {
        albumPage = albums
        artistPage = artists
    }

    func albums(offset: Int, limit: Int) async throws -> [RemoteAlbum] {
        albumOffsets.append(offset)
        return albumPage(offset)
    }

    func artists(offset: Int, limit: Int) async throws -> [RemoteArtist] {
        artistOffsets.append(offset)
        return artistPage(offset)
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults { .empty }
    func album(id: String) async throws -> RemoteAlbumDetail { throw ServerError.notFound }
    func artist(id: String) async throws -> RemoteArtistDetail { throw ServerError.notFound }
    func streamTicket(trackID: String, for account: CatalogAccount) async throws -> StreamTicket {
        throw ServerError.notFound
    }

    func card(of entity: ServerEntity, for account: CatalogAccount) async throws -> RemoteCard {
        throw ServerError.notFound
    }

    func lyrics(trackID: String, for account: CatalogAccount) async throws -> Lyrics? { nil }

    func smartPlaylists(for account: CatalogAccount) async throws -> [ServerSmartPlaylist] { [] }

    func smartPlaylist(id: String, for account: CatalogAccount) async throws -> ServerSmartPlaylistDetail {
        throw ServerError.notFound
    }

    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue? { nil }

    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL {
        throw ServerError.notFound
    }
}
