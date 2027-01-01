import Foundation
import Testing
@testable import WaveFlow

/// « Partager le lien » (PL19 à PL21) : un lien par geste, jamais deux pour
/// une réponse perdue, jamais montré sous un autre compte.
@MainActor
struct ShareLinksTests {

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private let a = RemoteCatalogFixture.song("a", title: "A")
    private let b = RemoteCatalogFixture.song("b", title: "B")

    private func opened(_ songs: [RemoteSong]? = nil) -> (ShareLinks, InMemoryCatalogSource) {
        let album = RemoteAlbumDetail(album: RemoteCatalogFixture.album("été"), songs: songs ?? [a, b])
        let source = InMemoryCatalogSource(albums: [album], holder: first)
        let shares = ShareLinks()
        shares.update(account: first, source: source)
        return (shares, source)
    }

    private func requests(_ source: InMemoryCatalogSource) -> [ShareRequest] {
        source.calls.compactMap { if case .share(let request) = $0 { request } else { nil } }
    }

    /// PL19 : les titres dans l'ordre affiché, doublons compris, et le nom en
    /// description.
    @Test func playlistIsSharedInItsShownOrder() async throws {
        let (shares, source) = opened()

        shares.share([b, a, b], named: "Été", as: first)
        #expect(shares.isCreating)
        await shares.task?.value

        #expect(shares.link == SharedLink(url: URL(string: "https://music.exemple.com/share/lien-1")!, name: "Été"))
        #expect(shares.failure == nil)
        let request = try #require(requests(source).first)
        #expect(request.trackIDs == ["b", "a", "b"])
        #expect(request.description == "Été")

        // La fin tardive d'une autre feuille ne ferme pas celle-ci.
        let link = try #require(shares.link)
        shares.closeLink(SharedLink(url: link.url.appending(path: "autre"), name: "Autre"))
        #expect(shares.link == link)
        shares.closeLink(link)
        #expect(shares.link == nil)
    }

    /// Un titre seul part sans description, comme Android ; la feuille le
    /// nomme quand même.
    @Test func songIsSharedWithoutADescription() async {
        let (shares, source) = opened()

        shares.share(a, as: first)
        await shares.task?.value

        #expect(shares.link?.name == "A")
        #expect(requests(source).map(\.description) == [nil])
    }

    /// PL20 : « Réessayer » reprend l'identifiant d'opération. Un nouveau
    /// geste, lui, en tire un autre.
    @Test func retryKeepsItsOperation() async {
        let (shares, source) = opened()
        source.failure = ServerError.unavailable
        shares.share([a], named: "Été", as: first)
        await shares.task?.value
        #expect(shares.failure == ShareFailure(
            message: "Le lien n'a pas pu être créé. Le serveur est momentanément indisponible.",
            canRetry: true,
        ))
        #expect(shares.link == nil)
        #expect(!shares.isCreating)

        // L'alerte se ferme avant l'action de son bouton.
        source.failure = nil
        shares.closeFailure()
        shares.retry()
        #expect(shares.isCreating)
        await shares.task?.value

        #expect(shares.failure == nil)
        #expect(shares.link?.name == "Été")
        #expect(Set(requests(source).map(\.operationID)).count == 1)

        // Feuille fermée, le même partage est un nouveau geste.
        if let link = shares.link { shares.closeLink(link) }
        shares.share([a], named: "Été", as: first)
        await shares.task?.value
        #expect(Set(requests(source).map(\.operationID)).count == 2)
    }

    /// PL21 : au-delà de 400, rien ne part ; 400 passent.
    @Test func tooManySongsNeverLeave() async {
        let (shares, source) = opened()

        shares.share(Array(repeating: a, count: 401), named: "Été", as: first)
        await shares.task?.value
        #expect(shares.failure == ShareFailure(message: "Trop de titres pour un partage (400 au plus).", canRetry: false))
        #expect(source.calls.isEmpty)

        shares.share(Array(repeating: a, count: 400), named: "Été", as: first)
        await shares.task?.value
        #expect(shares.failure == nil)
        #expect(shares.link != nil)
    }

    /// Un second appui pendant l'attente ne fait pas un second lien ; un autre
    /// partage remplace le premier.
    @Test func repeatedTapMakesOneLink() async {
        let (shares, source) = opened()
        source.hold()
        shares.share([a, b], named: "Été", as: first)
        await source.callsReceived(1)
        let pending = shares.task
        shares.share([a, b], named: "Été", as: first)
        #expect(shares.task == pending)

        shares.share(a, as: first)
        // La fin de la demande remplacée ne touche pas à la nouvelle.
        await pending?.value
        #expect(shares.isCreating)
        source.releaseHeld()
        await shares.task?.value

        #expect(requests(source).map(\.trackIDs) == [["a", "b"], ["a"]])
        #expect(shares.link?.name == "A")
    }

    /// Le lien prêt, sa feuille se prépare encore, des secondes au premier
    /// partage : le même appui n'en fait pas un second, et l'attente se voit
    /// jusqu'à ce qu'elle paraisse.
    @Test func repeatedTapBeforeTheSheetMakesOneLink() async throws {
        let (shares, source) = opened()
        shares.share([a, b], named: "Été", as: first)
        await shares.task?.value
        let link = try #require(shares.link)
        #expect(shares.isCreating)

        shares.share([a, b], named: "Été", as: first)
        await shares.task?.value
        #expect(requests(source).count == 1)
        #expect(shares.link == link)

        // La venue tardive d'une autre feuille ne finit pas cette attente.
        shares.sheetAppeared(for: SharedLink(url: link.url.appending(path: "autre"), name: "Autre"))
        #expect(shares.isCreating)
        shares.sheetAppeared(for: link)
        #expect(!shares.isCreating)
        #expect(shares.link == link)
    }

    /// Une feuille fermée sans s'être dite à l'écran finit aussi l'attente.
    @Test func closedSheetEndsTheWait() async throws {
        let (shares, _) = opened()
        shares.share(a, as: first)
        await shares.task?.value

        shares.closeLink(try #require(shares.link))
        #expect(!shares.isCreating)
    }

    /// Un lien demandé ou prêt sous un compte ne se donne pas sous un autre.
    @Test func anotherAccountForgetsTheLink() async {
        let (shares, source) = opened()
        shares.share(a, as: first)
        await shares.task?.value
        shares.update(account: second, source: source)
        #expect(shares.link == nil)

        shares.update(account: first, source: source)
        source.hold()
        shares.share(a, as: first)
        let pending = shares.task
        await source.callsReceived(2)
        shares.update(account: second, source: source)
        source.releaseHeld()
        await pending?.value
        #expect(shares.link == nil)
        #expect(!shares.isCreating)

        // Un écran resté sur l'ancien compte ne partage rien.
        shares.share(a, as: first)
        #expect(!shares.isCreating)
    }

    /// Remis à zéro pendant l'attente, comme en quittant l'écran du serveur : la
    /// réponse n'ouvre rien. Que l'écran quitté remette bien à zéro tient à la
    /// vue (`ShareSheet`), hors d'atteinte d'ici.
    @Test func resetForgetsTheDemandInFlight() async {
        let (shares, source) = opened()
        source.hold()
        shares.share(a, as: first)
        let pending = shares.task
        await source.callsReceived(1)

        shares.reset()
        source.releaseHeld()
        await pending?.value

        #expect(!shares.isCreating)
        #expect(shares.link == nil)
        #expect(shares.failure == nil)
    }

    /// Une connexion passée ailleurs n'est pas un échec à dire.
    @Test func cancelledDemandSaysNothing() async {
        let (shares, source) = opened()
        source.holder = second
        shares.share(a, as: first)
        await shares.task?.value

        #expect(!shares.isCreating)
        #expect(shares.failure == nil)
        #expect(shares.link == nil)
    }

    /// « Réessayer » ne s'offre pas quand la même demande serait refusée encore.
    @Test func failuresSayWhatToDo() {
        let none = ShareLinks.failure(for: ShareError.noPublicAddress)
        #expect(none == ShareFailure(
            message: "Le serveur n'a pas d'adresse publique : impossible de partager.",
            canRetry: false,
        ))
        let retriable: [any Error] = [
            URLError(.notConnectedToInternet), ServerError.unavailable, ServerError.redirected,
            SessionUnavailable(underlying: URLError(.timedOut)), ServerError.unexpected(status: 500, code: nil),
        ]
        #expect(retriable.allSatisfy { ShareLinks.failure(for: $0).canRetry })
        let final: [ServerError] = [
            .notFound, .forbidden, .validation(message: nil), .unauthorized, .operationConflict,
        ]
        #expect(final.allSatisfy { !ShareLinks.failure(for: $0).canRetry })
    }

    /// PL21 : l'adresse absolue telle quelle, le chemin sur le serveur du
    /// compte ; rien d'autre n'est un lien.
    @Test func linkIsAlwaysAbsolute() throws {
        let origin = first.server
        #expect(try SharePayload(url: "/share/x").link(origin: origin).absoluteString == "https://music.exemple.com/share/x")
        #expect(try SharePayload(url: "https://public.exemple.org/share/x").link(origin: origin).absoluteString
            == "https://public.exemple.org/share/x")
        for url in [nil, "", "share/x", "//ailleurs.exemple.net/x", "ftp://exemple.com/x", "javascript:alert(1)", "https://"] {
            #expect(throws: ShareError.noPublicAddress) { try SharePayload(url: url).link(origin: origin) }
        }
    }
}
