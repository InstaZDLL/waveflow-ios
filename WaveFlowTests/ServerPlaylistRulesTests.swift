import Foundation
import Testing
@testable import WaveFlow

/// Ce que montrent la pastille Playlists et la page d'une playlist du serveur
/// (PL2, PL14, PL17).
@MainActor
struct ServerPlaylistRulesTests {

    private let account = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let other = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")
    private let elsewhere = URL(string: "https://autre.exemple.com")!

    private let smart = ServerSmartPlaylist(id: "s", name: "Les plus écoutées", songCount: 12)

    private func playlist(_ id: String, songCount: Int = 1) -> ServerPlaylist {
        ServerPlaylist(
            id: id,
            name: id,
            comment: nil,
            isPublic: false,
            updatedAt: Date(timeIntervalSince1970: 0),
            songCount: songCount,
            duration: 180,
            coverVersion: nil,
            artworkHash: nil,
        )
    }

    private func ready(_ playlists: [ServerPlaylist]?, under account: CatalogAccount? = nil) -> PersonalDataState {
        .ready(PersonalDataView(account: account ?? self.account, playlists: playlists))
    }

    private func list(
        _ state: PersonalDataState,
        smart: SmartPlaylistsReading = .playlists([]),
        isRefreshing: Bool = false,
    ) -> ServerPlaylistsBody {
        ServerPlaylistRules.list(state: state, shownAccount: account, isRefreshing: isRefreshing, smart: smart)
    }

    private func page(
        _ state: PersonalDataState,
        songs: PlaylistSongsReading = .songs([]),
        shownAccount: CatalogAccount?,
        origin: URL? = nil,
        isRefreshing: Bool = false,
    ) -> ServerPlaylistPage {
        ServerPlaylistRules.page(
            "p",
            origin: origin ?? account.server,
            state: state,
            shownAccount: shownAccount,
            isRefreshing: isRefreshing,
            songs: songs,
        )
    }

    private func canRetry(_ page: ServerPlaylistPage) -> Bool? {
        if case .failed(_, _, let canRetry) = page { canRetry } else { nil }
    }

    // MARK: - La pastille

    @Test func showsAccountPlaylistsThenSmartOnes() {
        #expect(list(ready([playlist("a"), playlist("b")]), smart: .playlists([smart]))
            == .lists(.playlists([playlist("a"), playlist("b")]), smart: [smart]))
        // Les intelligentes, encore attendues, ne retiennent pas les autres.
        #expect(list(ready([playlist("a")]), smart: .pending) == .lists(.playlists([playlist("a")]), smart: []))
        #expect(list(ready([]), smart: .playlists([smart])) == .lists(.playlists([]), smart: [smart]))
    }

    /// « Aucune playlist » attend les deux réponses.
    @Test func saysEmptyOnlyOnceBothAreRead() {
        #expect(list(ready([]), smart: .pending) == .loading)
        #expect(list(ready([]), smart: .playlists([])) == .empty)
    }

    /// L'échec des intelligentes se tait à côté des playlists du compte ; sans
    /// elles, il se dit : le compte n'est pas vide pour autant.
    @Test func failedSmartPlaylistsAreNotNone() {
        #expect(list(ready([playlist("a")]), smart: .failed) == .lists(.playlists([playlist("a")]), smart: []))
        #expect(list(ready([]), smart: .failed) == .lists(.neverReceived, smart: []))
        #expect(list(ready(nil), smart: .failed, isRefreshing: true) == .loading)
    }

    /// PL2 : une projection illisible se dit, intelligentes montrées ou non,
    /// et ne passe jamais pour un compte vide.
    @Test func unreadablePlaylistsAreNeverAnEmptyAccount() {
        #expect(list(.unreadable) == .lists(.unreadable, smart: []))
        #expect(list(.unreadable, smart: .playlists([smart])) == .lists(.unreadable, smart: [smart]))
    }

    /// Jamais données par le serveur : en lecture tant que la relève court,
    /// puis un échec, et non « aucune ».
    @Test func neverReceivedPlaylistsAreNotNone() {
        #expect(list(ready(nil), isRefreshing: true) == .loading)
        #expect(list(ready(nil)) == .lists(.neverReceived, smart: []))
        #expect(list(ready(nil), smart: .playlists([smart]), isRefreshing: true) == .lists(.loading, smart: [smart]))
    }

    @Test func showsNothingOfAnotherAccount() {
        #expect(list(ready([playlist("a")], under: other)) == .loading)
        #expect(list(.signedOut) == .signedOut)
        #expect(ServerPlaylistRules.list(state: ready([playlist("a")]), shownAccount: nil, isRefreshing: false, smart: .playlists([]))
            == .signedOut)
    }

    @Test func subtitleCountsSmartTracksOnlyWhenKnown() {
        #expect(ServerPlaylistRules.subtitle(of: smart) == "Intelligente · 12 titres")
        #expect(ServerPlaylistRules.subtitle(of: ServerSmartPlaylist(id: "s", name: "S", songCount: nil)) == "Intelligente")
    }

    /// PL13 : une création en attente se montre avec ce qui se lit déjà, et
    /// suffit à dire que le compte n'est pas vide.
    @Test func pendingCreationsAreShown() {
        let created = PendingServerPlaylist(id: 1, name: "Neuve", songCount: 1, artworkHash: nil)
        func state(_ playlists: [ServerPlaylist]?) -> PersonalDataState {
            .ready(PersonalDataView(account: account, playlists: playlists, pendingPlaylists: [created]))
        }
        #expect(list(state([])) == .lists(.playlists([]), pending: [created], smart: []))
        #expect(list(state([]), smart: .failed) == .lists(.playlists([]), pending: [created], smart: []))
        #expect(list(state([playlist("a")]), smart: .playlists([smart]))
            == .lists(.playlists([playlist("a")]), pending: [created], smart: [smart]))
        #expect(list(state(nil)) == .lists(.neverReceived, pending: [created], smart: []))
        #expect(ServerPlaylistRules.subtitle(of: created) == "En attente · 1 titre")
    }

    // MARK: - Modifier

    /// Rien ne s'offre sans vue prête du compte montré.
    @Test func editingNeedsTheShownAccount() {
        #expect(ServerPlaylistRules.editingAccount(in: ready([]), shownAccount: account) == account)
        #expect(ServerPlaylistRules.editingAccount(in: ready([]), shownAccount: other) == nil)
        #expect(ServerPlaylistRules.editingAccount(in: ready([]), shownAccount: nil) == nil)
        #expect(ServerPlaylistRules.editingAccount(in: .unreadable, shownAccount: account) == nil)
    }

    /// La feuille se cache le temps d'un chargement, et se ferme avec la
    /// session ou sous un autre compte.
    @Test func pickerFollowsItsAccount() {
        #expect(ServerPlaylistRules.picker(openedUnder: account, in: ready([playlist("a")])) == .shown([playlist("a")]))
        #expect(ServerPlaylistRules.picker(openedUnder: account, in: ready(nil)) == .shown(nil))
        #expect(ServerPlaylistRules.picker(openedUnder: account, in: .loading) == .hidden)
        #expect(ServerPlaylistRules.picker(openedUnder: account, in: .signedOut) == .closed)
        #expect(ServerPlaylistRules.picker(openedUnder: account, in: ready([], under: other)) == .closed)
    }

    /// Chaque ligne a son identité, doublons compris, et la garde quand elle
    /// change de place.
    @Test func entriesKeepTheirIdentity() {
        let (a, b) = (RemoteCatalogFixture.song("a"), RemoteCatalogFixture.song("b"))
        let entries = ServerPlaylistRules.entries([a, b, a])
        #expect(Set(entries.map(\.id)).count == 3)
        #expect(entries.map(\.position) == [0, 1, 2])
        #expect(ServerPlaylistRules.entries([b, a, a]).first?.id == entries[1].id)
    }

    /// `onMove` compte la place avant le retrait, le serveur après.
    @Test func droppedRowLandsWhereItShows() {
        for from in 0..<4 {
            for offset in 0...4 {
                var moved = [0, 1, 2, 3]
                moved.insert(from, at: offset)
                moved.remove(at: offset <= from ? from + 1 : from)
                let to = ServerPlaylistRules.destination(movingFrom: from, toOffset: offset)
                #expect(moved.firstIndex(of: from) == to, "\(from) → \(offset)")
            }
        }
    }

    @Test func onlyAnEditThatWroteNothingSpeaks() {
        #expect(ServerPlaylistRules.message(for: .accepted) == nil)
        #expect(ServerPlaylistRules.message(for: .changed) != nil)
        #expect(ServerPlaylistRules.message(for: .refused) != nil)
        #expect(ServerPlaylistRules.message(for: .invalidName)?.contains("200") == true)
    }

    // MARK: - La page

    @Test func pageShowsTheSongsItRead() {
        let songs = [RemoteCatalogFixture.song("a"), RemoteCatalogFixture.song("a")]
        #expect(page(ready([playlist("p")]), songs: .songs(songs), shownAccount: account) == .ready(playlist("p"), songs))
        #expect(ServerPlaylistRules.metaLine(songs) == "Playlist · 2 titres · 6 min")
        #expect(ServerPlaylistRules.metaLine([]) == nil)
    }

    /// Supprimée, ou d'un autre compte : plus là, même si ses titres se lisent.
    @Test func missingPlaylistIsGoneWithoutRetry() {
        let gone = page(ready([playlist("q")]), songs: .songs([RemoteCatalogFixture.song("a")]), shownAccount: account)
        #expect(gone == .failed(
            title: "Cette playlist n'est plus là.",
            detail: "Elle a été supprimée, ou appartient à un autre compte.",
            canRetry: false,
        ))
    }

    /// Des titres qui ne se lisent plus se disent, et se redemandent ; pendant
    /// la relève qui les ramène, la page attend.
    @Test func unreadableSongsCanBeRetried() {
        let state = ready([playlist("p")])
        #expect(canRetry(page(state, songs: .unreadable, shownAccount: account)) == true)
        #expect(page(state, songs: .unreadable, shownAccount: account, isRefreshing: true) == .loading)
        #expect(page(state, songs: .pending, shownAccount: account) == .loading)
    }

    @Test func unreadDataCanBeRetried() {
        #expect(canRetry(page(.unreadable, shownAccount: account)) == true)
        #expect(canRetry(page(ready(nil), shownAccount: account)) == true)
        #expect(page(ready(nil), shownAccount: account, isRefreshing: true) == .loading)
    }

    /// Sans session ou sous un autre serveur, rien à réessayer.
    @Test func pageClosesWithoutItsServer() {
        let state = ready([playlist("p")])
        #expect(canRetry(page(state, shownAccount: nil)) == false)
        #expect(canRetry(page(state, shownAccount: account, origin: elsewhere)) == false)
        #expect(canRetry(page(.signedOut, shownAccount: account)) == false)
        #expect(page(ready([playlist("p")], under: other), shownAccount: account) == .loading)
    }

    @Test func tellsWhyTheEvaluationFailed() {
        let message = ServerPlaylistRules.evaluationFailureMessage
        #expect(message(ServerError.notFound) == "Cette playlist n'existe plus sur le serveur.")
        #expect(message(ServerError.unavailable) == "Le serveur n'a pas pu l'évaluer à temps.")
        #expect(message(ServerError.unauthorized) == "Session expirée. Reconnecte-toi.")
        #expect(message(ServerError.redirected) == "Le serveur n'a pas pu répondre.")
        #expect(message(URLError(.timedOut)) == "Le serveur est injoignable.")
        // Le renouvellement en panne n'a rien dit de la playlist.
        #expect(message(SessionUnavailable(underlying: ServerError.notFound)) == "Le serveur est injoignable.")
    }
}
