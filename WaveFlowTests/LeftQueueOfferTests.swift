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

    /// La réponse d'une ouverture dépassée ne remet pas une file vue partie.
    @Test func lateAnswerDoesNotComeBack() async {
        let source = InMemoryCatalogSource(holder: first)
        source.leftQueue = queue("a")
        let offer = LeftQueueOffer()
        offer.update(account: first, source: source)
        source.hold()
        offer.refresh()
        let stale = offer.task
        await source.callReceived()

        offer.update(account: second, source: InMemoryCatalogSource(holder: second))
        source.releaseHeld()
        await stale?.value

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
