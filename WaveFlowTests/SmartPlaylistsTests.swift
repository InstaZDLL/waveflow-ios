import Foundation
import Testing
@testable import WaveFlow

/// Les playlists intelligentes du compte (PL17) : relues et évaluées à chaque
/// ouverture, jamais montrées sous un autre compte ni sous une autre page.
@MainActor
struct SmartPlaylistsTests {

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private func detail(_ id: String, _ songs: String...) -> ServerSmartPlaylistDetail {
        ServerSmartPlaylistDetail(
            playlist: ServerSmartPlaylist(id: id, name: id, songCount: nil),
            songs: songs.map { RemoteCatalogFixture.song($0) },
        )
    }

    private func source(_ account: CatalogAccount, _ playlists: ServerSmartPlaylistDetail...) -> InMemoryCatalogSource {
        let source = InMemoryCatalogSource(holder: account)
        source.smartPlaylists = playlists
        return source
    }

    /// La liste n'évalue rien : le nombre de titres n'y vient qu'après une
    /// ouverture, à la relecture suivante.
    @Test func listIsReadAgainAtEachOpening() async {
        let source = source(first, detail("été", "a", "b"))
        let smart = SmartPlaylists()
        smart.update(account: first, source: source)
        #expect(smart.list == .pending)

        smart.refresh()
        await smart.listTask?.value
        #expect(smart.list == .playlists([ServerSmartPlaylist(id: "été", name: "été", songCount: nil)]))

        smart.open("été")
        await smart.evaluationTask?.value
        // L'ancienne reste montrée jusqu'à la réponse.
        smart.refresh()
        #expect(smart.list == .playlists([ServerSmartPlaylist(id: "été", name: "été", songCount: nil)]))
        await smart.listTask?.value
        #expect(smart.list == .playlists([ServerSmartPlaylist(id: "été", name: "été", songCount: 2)]))
        #expect(source.calls == [.smartPlaylists, .smartPlaylist(id: "été"), .smartPlaylists])
    }

    /// Un échec n'est ni « pas encore lue », ni « aucune » ; réessayé, il
    /// redevient une attente.
    @Test func failedListIsNotAnEmptyOne() async {
        let source = source(first, detail("été"))
        let smart = SmartPlaylists()
        smart.update(account: first, source: source)
        source.failure = URLError(.notConnectedToInternet)

        smart.refresh()
        await smart.listTask?.value

        #expect(smart.list == .failed)

        source.failure = nil
        smart.refresh()
        #expect(smart.list == .pending)
        await smart.listTask?.value
        #expect(smart.list == .playlists([ServerSmartPlaylist(id: "été", name: "été", songCount: nil)]))
    }

    /// La page est évaluée à chaque ouverture : le résultat d'avant ne se
    /// ressert pas le temps de la suivante.
    @Test func pageIsEvaluatedAtEachOpening() async {
        let source = source(first, detail("été", "a"))
        let smart = SmartPlaylists()
        smart.update(account: first, source: source)
        smart.open("été")
        #expect(smart.page(of: "été") == .loading)
        await smart.evaluationTask?.value
        #expect(smart.page(of: "été")?.value?.songs.map(\.id) == ["a"])

        source.smartPlaylists = [detail("été", "b")]
        smart.open("été")
        #expect(smart.page(of: "été") == .loading)
        await smart.evaluationTask?.value
        #expect(smart.page(of: "été")?.value?.songs.map(\.id) == ["b"])
    }

    /// Le résultat d'une playlist ne paraît pas sous une autre, même arrivé
    /// après son ouverture.
    @Test func pageNeverShowsAnotherPlaylist() async {
        let source = source(first, detail("été", "a"), detail("hiver", "b"))
        let smart = SmartPlaylists()
        smart.update(account: first, source: source)
        source.hold()
        smart.open("été")
        await source.callsReceived(1)
        let overtaken = smart.evaluationTask
        smart.open("hiver")
        #expect(smart.page(of: "été") == nil)
        await source.callsReceived(2)
        source.releaseLastHeld()
        await smart.evaluationTask?.value
        source.releaseHeld()
        await overtaken?.value

        #expect(smart.page(of: "été") == nil)
        #expect(smart.page(of: "hiver")?.value?.songs.map(\.id) == ["b"])
    }

    /// Un abandon que la page n'a pas demandé se dit, et se réessaie : elle
    /// resterait sinon en évaluation pour toujours.
    @Test func abandonedEvaluationCanBeRetried() async {
        let source = source(first, detail("été", "a"))
        let smart = SmartPlaylists()
        smart.update(account: first, source: source)
        source.failure = CancellationError()
        smart.open("été")
        await smart.evaluationTask?.value
        #expect(smart.page(of: "été")?.failure == "Le serveur n'a pas pu répondre.")

        source.failure = nil
        smart.open("été")
        await smart.evaluationTask?.value
        #expect(smart.page(of: "été")?.value != nil)
    }

    /// Un autre compte oublie tout, et la réponse partie sous l'ancien est
    /// jetée.
    @Test func anotherAccountForgetsEverything() async {
        let left = source(first, detail("été", "a"))
        let smart = SmartPlaylists()
        smart.update(account: first, source: left)
        left.hold()
        smart.refresh()
        smart.open("été")
        await left.callsReceived(2)
        let list = smart.listTask
        let evaluation = smart.evaluationTask

        smart.update(account: second, source: source(second))
        left.releaseHeld()
        await list?.value
        await evaluation?.value

        #expect(smart.list == .pending)
        #expect(smart.page(of: "été") == nil)
    }

    /// Le store du catalogue passe son compte et sa source.
    @Test func followsTheCatalogAccount() async {
        let source = source(first, detail("été"))
        let store = CatalogStore(typingPause: {}, makeSource: { _ in source })
        store.update(account: first)
        store.smartPlaylists.refresh()
        await store.smartPlaylists.listTask?.value
        #expect(store.smartPlaylists.list == .playlists([ServerSmartPlaylist(id: "été", name: "été", songCount: nil)]))

        store.update(account: nil)
        #expect(store.smartPlaylists.list == .pending)
    }
}
