import Foundation
import Testing
@testable import WaveFlow

/// Les paroles cherchées seulement quand on les regarde (P6), jamais
/// montrées sous un autre morceau (P8) — `LyricsFeedTest.kt` d'Android. Le
/// serveur est le faux catalogue, qui retient ses réponses à la demande.
@Suite(.timeLimit(.minutes(1)))
struct LyricsFeedTests {

    private static let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")

    private let server = InMemoryCatalogSource(holder: LyricsFeedTests.account)
    private let feed: LyricsFeed

    init() {
        feed = LyricsFeed(repository: LyricsRepository(
            embedded: { _ in nil },
            sidecar: { _ in nil },
            server: server,
        ))
        server.lyrics = ["s1": .plain(["Un"]), "s2": .plain(["Deux"])]
    }

    private func track(_ id: String) -> QueueTrack {
        .remote(RemoteTrack(song: RemoteCatalogFixture.song(id), account: Self.account))
    }

    /// Attend la fin de la recherche en cours, s'il y en a une.
    private func settle() async {
        await feed.search?.value
    }

    /// Rien ne se cherche tant que les trois ne sont pas réunis : le choix,
    /// la zone à l'écran et un morceau.
    @Test func searchesOnlyWhenShownOnScreenWithATrack() async {
        feed.update(track: track("s1"))
        feed.toggle()
        #expect(feed.search == nil)
        feed.toggle()
        feed.setOnScreen(true)
        #expect(feed.search == nil)
        #expect(server.calls.isEmpty)

        feed.toggle()
        await settle()

        #expect(server.calls == [.lyrics(trackID: "s1")])
        #expect(feed.result(for: track("s1")) == .found(.plain(["Un"])))
    }

    @Test func searchesNothingWithoutATrack() {
        feed.setOnScreen(true)
        feed.toggle()

        #expect(feed.search == nil)
    }

    /// Le résultat n'appartient qu'à son morceau.
    @Test func showsAResultOnlyForItsTrack() async {
        feed.setOnScreen(true)
        feed.toggle()
        feed.update(track: track("s1"))
        await settle()

        #expect(feed.result(for: track("s2")) == nil)
    }

    /// Une réponse tardive ne s'affiche pas sous le morceau suivant (P8).
    @Test func dropsALateAnswerForThePreviousTrack() async {
        feed.setOnScreen(true)
        feed.toggle()
        server.hold()
        feed.update(track: track("s1"))
        await server.callReceived()
        let first = feed.search

        feed.update(track: track("s2"))
        await first?.value
        server.releaseHeld()
        await settle()

        #expect(feed.result(for: track("s1")) == nil)
        #expect(feed.result(for: track("s2")) == .found(.plain(["Deux"])))
    }

    /// La zone quitte l'écran : la recherche s'arrête, et repart à son
    /// retour.
    @Test func stopsSearchingWhenTheAreaLeavesTheScreen() async {
        feed.setOnScreen(true)
        feed.toggle()
        server.hold()
        feed.update(track: track("s1"))
        await server.callReceived()
        let first = feed.search

        feed.setOnScreen(false)
        await first?.value
        #expect(feed.result(for: track("s1")) == nil)

        server.releaseHeld()
        feed.setOnScreen(true)
        await settle()
        #expect(feed.result(for: track("s1")) == .found(.plain(["Un"])))
        #expect(server.calls.count == 2)
    }

    /// Le choix tient d'un morceau à l'autre.
    @Test func keepsTheChoiceAcrossTracks() async {
        feed.setOnScreen(true)
        feed.toggle()
        feed.update(track: track("s1"))
        await settle()

        feed.update(track: track("s2"))
        await settle()

        #expect(feed.isShown)
        #expect(feed.result(for: track("s2")) == .found(.plain(["Deux"])))
    }

    /// Rouvrir les paroles du même morceau ne cherche pas de nouveau, et
    /// les montre aussitôt, sans repasser par « Recherche… ».
    @Test func reopensWithoutSearchingAgain() async {
        feed.setOnScreen(true)
        feed.toggle()
        feed.update(track: track("s1"))
        await settle()

        feed.toggle()
        feed.toggle()

        #expect(feed.search == nil)
        #expect(feed.result(for: track("s1")) == .found(.plain(["Un"])))
    }

    @Test func hidesOnRequest() {
        feed.toggle()
        feed.hide()

        #expect(!feed.isShown)
    }

    /// « Réessayer » après un serveur qui n'a pas répondu (P17).
    @Test func retriesAfterAFailure() async {
        feed.setOnScreen(true)
        feed.toggle()
        server.failure = ServerError.rateLimited
        feed.update(track: track("s1"))
        await settle()
        #expect(feed.result(for: track("s1")) == .unavailable)

        server.failure = nil
        feed.retry()
        await settle()

        #expect(feed.result(for: track("s1")) == .found(.plain(["Un"])))
    }

    /// Une absence est définitive : « Réessayer » ne s'offre pas, et ne
    /// relance rien.
    @Test func doesNotRetryAnAbsence() async {
        feed.setOnScreen(true)
        feed.toggle()
        feed.update(track: track("absent"))
        await settle()

        feed.retry()

        #expect(feed.search == nil)
        #expect(feed.result(for: track("absent")) == .absent)
        #expect(server.calls.count == 1)
    }

    // MARK: - Absence du serveur et file orpheline

    /// L'absence d'un morceau du serveur se redemande au prochain affichage
    /// des paroles : le serveur a pu les trouver depuis.
    @Test func asksAgainForAServerAbsenceWhenShownAgain() async {
        server.lyrics = [:]
        feed.update(track: track("s1"))
        feed.setOnScreen(true)
        feed.toggle()
        await settle()
        #expect(feed.result(for: track("s1")) == .absent)

        server.lyrics["s1"] = .plain(["Trouvées depuis"])
        feed.toggle()
        feed.toggle()
        await settle()

        #expect(feed.result(for: track("s1")) == .found(.plain(["Trouvées depuis"])))
        #expect(server.calls.count == 2)
    }

    /// Une file qui a quitté son compte ne demande rien, même si le compte
    /// est revenu — comme son ticket et sa pochette.
    @Test func asksNothingForAWithheldTrack() async {
        feed.update(track: track("s1"), withheld: true)
        feed.setOnScreen(true)
        feed.toggle()

        #expect(feed.search == nil)
        #expect(feed.isWithheld(track("s1")))
        await settle()
        #expect(server.calls.isEmpty)
    }

    /// Le morceau suivant d'une nouvelle file, lui, se cherche.
    @Test func searchesAgainOnceNoLongerWithheld() async {
        feed.update(track: track("s1"), withheld: true)
        feed.setOnScreen(true)
        feed.toggle()
        feed.update(track: track("s2"))
        await settle()

        #expect(!feed.isWithheld(track("s2")))
        #expect(server.calls == [.lyrics(trackID: "s2")])
    }
}
