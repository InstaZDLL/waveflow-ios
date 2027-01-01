import Foundation
import Testing
@testable import WaveFlow

/// Les règles de l'écran serveur : ce que montre une liste paginée, quand
/// demander la suite, ce que dit une page distante, la recherche, les
/// messages.
struct CatalogRulesTests {

    private typealias Fixture = RemoteCatalogFixture

    private let server = URL(string: "https://music.exemple.com")!
    private var account: CatalogAccount { CatalogAccount(server: server, username: "nayeon") }

    // MARK: - Listes paginées

    /// `#require` ne sait pas appeler une méthode `mutating` : la demande est
    /// tirée d'abord, exigée ensuite.
    private func next(
        _ paging: inout CatalogPaging<RemoteAlbum>,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) throws -> CatalogPageRequest {
        let request = paging.nextPage()
        return try #require(request, sourceLocation: sourceLocation)
    }

    /// Une liste qui n'a encore rien demandé se dit en chargement, pas vide :
    /// le store demande sa première page dès qu'il a un compte.
    @Test func showsLoadingBeforeTheFirstPage() {
        var paging = CatalogPaging<RemoteAlbum>(pageSize: 2)
        #expect(paging.body == .loading)

        _ = paging.nextPage()
        #expect(paging.body == .loading)
        #expect(paging.footer == .none)
    }

    @Test func showsEmptyOnlyOnceTheServerSaidSo() throws {
        var paging = CatalogPaging<RemoteAlbum>(pageSize: 2)
        paging.receive([], for: try next(&paging))

        #expect(paging.body == .empty)
    }

    /// L'échec de la première page prend la place de la liste ; celui d'une
    /// page suivante va au pied, sous ce qui est déjà lu.
    @Test func placesAFailureWhereItBelongs() throws {
        var paging = CatalogPaging<RemoteAlbum>(pageSize: 2)
        paging.fail(ServerError.unavailable, for: try next(&paging))
        #expect(paging.body == .failed("Le serveur n'a pas pu répondre."))
        #expect(paging.footer == .none)

        paging.receive([Fixture.album("a"), Fixture.album("b")], for: try next(&paging))
        paging.fail(ServerError.unavailable, for: try next(&paging))
        #expect(paging.body == .items)
        #expect(paging.footer == .failed("Le serveur n'a pas pu répondre."))
    }

    @Test func showsTheNextPageInFlightAtTheFoot() throws {
        var paging = CatalogPaging<RemoteAlbum>(pageSize: 2)
        paging.receive([Fixture.album("a"), Fixture.album("b")], for: try next(&paging))
        #expect(paging.footer == .none)

        _ = paging.nextPage()
        #expect(paging.footer == .loading)
    }

    @Test func asksForMoreFiveItemsBeforeTheEnd() {
        #expect(CatalogPrefetch.shouldLoad(appearing: 44, of: 50) == false)
        #expect(CatalogPrefetch.shouldLoad(appearing: 45, of: 50))
        #expect(CatalogPrefetch.shouldLoad(appearing: 49, of: 50))
        // Une page trop courte pour remplir l'écran en appelle une autre.
        #expect(CatalogPrefetch.shouldLoad(appearing: 0, of: 3))
    }

    /// La première page appartient au store : une liste vide ne redemande
    /// rien d'elle-même.
    @Test func neverAsksForMoreWithoutItems() {
        #expect(CatalogPrefetch.shouldLoad(appearing: 0, of: 0) == false)
    }

    /// Une page sans rien de neuf enchaîne sur la suivante, sauf en fin de
    /// liste et au-delà de quatre d'affilée ; une page qui ajoute ne le fait
    /// jamais — c'est l'apparition de ses rangées qui redemandera.
    @Test func continuesOnlyPastPagesWithoutNews() {
        #expect(CatalogPrefetch.shouldContinue(endReached: false, added: 0, pagesWithoutNewsBefore: 0))
        #expect(CatalogPrefetch.shouldContinue(endReached: false, added: 0, pagesWithoutNewsBefore: 2))
        #expect(CatalogPrefetch.shouldContinue(endReached: false, added: 0, pagesWithoutNewsBefore: 3) == false)
        #expect(CatalogPrefetch.shouldContinue(endReached: false, added: 1, pagesWithoutNewsBefore: 0) == false)
        #expect(CatalogPrefetch.shouldContinue(endReached: true, added: 0, pagesWithoutNewsBefore: 0) == false)
    }

    // MARK: - Pages distantes

    @Test func closesAPageWithoutSession() {
        let page = remotePage(RemoteDetail(value: Fixture.album("a")), account: nil, origin: server)

        #expect(page == .failed(CatalogText.sessionClosed, canRetry: false))
    }

    /// Un identifiant ne vaut que pour le serveur qui l'a donné : même tenu,
    /// le détail ne se montre pas sous la session d'un autre.
    @Test func closesAPageOpenedFromAnotherServer() {
        let elsewhere = URL(string: "https://autre.exemple.com")!

        let page = remotePage(RemoteDetail(value: Fixture.album("a")), account: account, origin: elsewhere)

        #expect(page == .failed(CatalogText.otherServer, canRetry: false))
    }

    @Test func waitsForADetailNotYetThere() {
        let unasked: RemoteDetail<RemoteAlbum>? = nil

        #expect(remotePage(unasked, account: account, origin: server) == .waiting)
        #expect(remotePage(RemoteDetail<RemoteAlbum>.loading, account: account, origin: server) == .waiting)
    }

    @Test func showsTheDetailOrItsFailure() {
        let album = Fixture.album("a")

        #expect(remotePage(RemoteDetail(value: album), account: account, origin: server) == .ready(album))
        #expect(
            remotePage(RemoteDetail<RemoteAlbum>(failure: "Serveur injoignable."), account: account, origin: server)
                == .failed("Serveur injoignable.", canRetry: true),
        )
    }

    @Test func describesARemoteAlbumByItsTracks() {
        let detail = Fixture.detail(Fixture.album("a"), songs: 3)

        #expect(remoteAlbumMetaLine(detail.songs) == "Album · 3 titres · 9 min")
        #expect(remoteAlbumMetaLine([]) == nil)
    }

    /// Le compte du serveur d'abord ; à défaut, les albums rendus.
    @Test func countsTheAlbumsOfARemoteArtist() {
        let albums = [Fixture.album("a"), Fixture.album("b")]

        let counted = Fixture.detail(Fixture.artist("x", albumCount: 5), albums: albums)
        let uncounted = Fixture.detail(Fixture.artist("x", albumCount: nil), albums: albums)

        #expect(remoteArtistMetaLine(counted) == "Artiste · 5 albums")
        #expect(remoteArtistMetaLine(uncounted) == "Artiste · 2 albums")
    }

    @Test func creditsATrackOnlyWhenItIsNotTheAlbumArtist() {
        let album = Fixture.album("a", artist: "Mara")

        #expect(remoteTrackSubtitle(Fixture.song("1", artist: "Mara"), on: album) == nil)
        #expect(remoteTrackSubtitle(Fixture.song("2", artist: "Mara feat. Lenny"), on: album) == "Mara feat. Lenny")
        // Sans crédit des deux côtés, rien à dire : la page dit déjà
        // « Artiste inconnu ».
        let anonymous = Fixture.album("b", artist: nil)
        #expect(remoteTrackSubtitle(Fixture.song("3", artist: nil), on: anonymous) == nil)
    }

    // MARK: - Recherche

    @Test func searchesOnlyWhatIsNotBlank() {
        #expect(RemoteSearchState(query: "  ").isActive == false)
        #expect(RemoteSearchState(query: "écho").isActive)
    }

    /// Dès la frappe, la recherche se dit en cours — pas « aucun résultat »
    /// le temps du délai de grâce.
    @Test func saysItIsSearchingUntilTheAnswer() {
        let typing = RemoteSearchState(query: "é", isSearching: true)

        #expect(typing.body == .searching)
        #expect(RemoteSearchState(query: "é").body == .nothing)
    }

    /// Pendant une frappe suivante, les résultats précédents restent.
    @Test func keepsTheLastResultsWhileSearchingAgain() {
        let results = RemoteSearchResults(artists: [], albums: [Fixture.album("a")], songs: [])

        let state = RemoteSearchState(query: "éc", results: results, isSearching: true)

        #expect(state.body == .results)
    }

    @Test func saysASearchFailed() {
        let state = RemoteSearchState(query: "é", failure: "Serveur injoignable.")

        #expect(state.body == .failed("Serveur injoignable."))
    }

    // MARK: - Messages et pastilles

    @Test func tellsWhyTheServerDidNotAnswer() {
        #expect(catalogFailureMessage(ServerError.unauthorized) == "Session expirée. Reconnecte-toi.")
        #expect(catalogFailureMessage(ServerError.notFound) == "Le serveur n'a pas pu répondre.")
        #expect(catalogFailureMessage(URLError(.notConnectedToInternet)) == "Serveur injoignable.")
        #expect(catalogFailureMessage(CocoaError(.fileReadCorruptFile)) == "Une erreur inattendue est survenue.")
    }

    @Test func offersAlbumsArtistsPlaylistsThenFavorites() {
        #expect(CatalogView.allCases == [.albums, .artists, .playlists, .favorites])
        #expect(CatalogView.allCases.map(\.label) == ["Albums", "Artistes", "Playlists", "Favoris"])
    }
}
