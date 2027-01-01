import Foundation
import Testing
@testable import WaveFlow

/// La file laissée sur un autre appareil (PL22) : relue à chaque ouverture,
/// jamais proposée périmée ni sous un autre compte.
@MainActor
struct LeftQueueOfferTests {

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private func queue(_ ids: String..., current: String? = nil, client: String? = "Pixel 8") -> LeftQueue? {
        LeftQueue(
            songs: ids.map { RemoteCatalogFixture.song($0) },
            currentID: current,
            positionMs: 65_500,
            client: client,
        )
    }

    /// Le temps de la relecture, celle d'avant ne se propose plus.
    @Test func queueIsReadAgainAtEachOpening() async {
        let source = InMemoryCatalogSource(holder: first)
        source.leftQueue = queue("a")
        let offer = LeftQueueOffer()
        offer.update(account: first, source: source)
        #expect(source.calls.isEmpty)

        offer.refresh()
        await offer.task?.value
        #expect(offer.queue == queue("a"))

        source.leftQueue = nil
        offer.refresh()
        #expect(offer.queue == nil)
        await offer.task?.value
        #expect(offer.queue == nil)
        #expect(source.calls == [.leftQueue, .leftQueue])
    }

    @Test func failureOffersNothing() async {
        let source = InMemoryCatalogSource(holder: first)
        source.leftQueue = queue("a")
        source.failure = URLError(.notConnectedToInternet)
        let offer = LeftQueueOffer()
        offer.update(account: first, source: source)

        offer.refresh()
        await offer.task?.value

        #expect(offer.queue == nil)
    }

    /// Le compte change : sa file ne se propose plus, et la réponse de l'ancien,
    /// arrivée malgré l'annulation, ne remplace pas celle du nouveau.
    @Test func lateAnswerDoesNotReplaceTheNewAccountsQueue() async {
        let old = StubbornQueueSource(queue: queue("a"))
        let offer = LeftQueueOffer()
        offer.update(account: first, source: old)
        offer.refresh()
        let stale = offer.task
        await old.received()

        let new = InMemoryCatalogSource(holder: second)
        new.leftQueue = queue("b")
        offer.update(account: second, source: new)
        offer.refresh()
        await offer.task?.value
        old.answer()
        await stale?.value

        #expect(offer.queue == queue("b"))
    }

    /// Un compte quitté emporte sa file, sans attendre de relecture.
    @Test func leavingTheAccountForgetsItsQueue() async {
        let source = InMemoryCatalogSource(holder: first)
        source.leftQueue = queue("a")
        let offer = LeftQueueOffer()
        offer.update(account: first, source: source)
        offer.refresh()
        await offer.task?.value

        offer.update(account: nil, source: nil)

        #expect(offer.queue == nil)
    }

    /// La piste en cours à sa première place, sa position avec elle ; partie,
    /// la file se reprend du début.
    @Test func resumesAtItsCurrentTrack() {
        #expect(queue("a", "b", "b", current: "b")?.startIndex == 1)
        #expect(queue("a", "b", current: "b")?.startPosition == 65.5)
        #expect(queue("a", "b", current: "z")?.startIndex == 0)
        #expect(queue("a", "b", current: "z")?.startPosition == 0)
        #expect(queue("a", "b")?.startPosition == 0)
        #expect(queue() == nil)
    }

    @Test func titleNamesTheDevice() throws {
        #expect(ServerPlaylistRules.title(of: try #require(queue("a"))) == "File laissée sur Pixel 8")
        #expect(ServerPlaylistRules.title(of: try #require(queue("a", client: " "))) == "File laissée sur un autre appareil")
    }
}

/// Une source dont la file ne répond que quand le test le dit, et qui ignore
/// l'annulation — comme une réponse déjà en route quand le compte change. Le
/// reste du catalogue est vide.
@MainActor
private final class StubbornQueueSource: CatalogSource {

    private let queue: LeftQueue?
    private var pending: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    init(queue: LeftQueue?) { self.queue = queue }

    func received() async {
        guard pending == nil else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func answer() {
        pending?.resume()
        pending = nil
    }

    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue? {
        await withCheckedContinuation { continuation in
            pending = continuation
            waiter?.resume()
            waiter = nil
        }
        return queue
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults {
        RemoteSearchResults(artists: [], albums: [], songs: [])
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

    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL {
        throw ServerError.notFound
    }
}
