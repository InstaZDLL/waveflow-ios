import Foundation
import Testing
@testable import WaveFlow

/// *S'il faut* demander un ticket de flux : un par morceau chargé, gardé
/// jusqu'à son échéance, jamais sous un autre compte que celui du morceau.
/// *Quand* le demander est l'affaire de `PlaybackController`.
struct StreamResolverTests {

    private typealias Fixture = RemoteCatalogFixture

    private static let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")

    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
    private let source: InMemoryCatalogSource
    private let resolver: StreamResolver

    init() {
        source = InMemoryCatalogSource(
            albums: [Fixture.detail(Fixture.album("a"), songs: 3)],
            holder: Self.account,
            now: clock.read,
        )
        resolver = StreamResolver(source: source, now: clock.read)
    }

    private func track(_ number: Int, account: CatalogAccount = Self.account) -> RemoteTrack {
        RemoteTrack(song: Fixture.song("a-\(number)"), account: account)
    }

    @Test func asksForATicketTheFirstTime() async throws {
        let url = try await resolver.url(for: track(1))

        #expect(url.host() == "music.example.com")
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    /// Une reprise ou un saut sur le même morceau ne redemandent rien tant
    /// que le ticket a de la marge : une minute avant son échéance, la valeur
    /// du contrat, écrite ici en dur pour qu'un changement de
    /// `StreamTicket.margin` se voie.
    @Test func reusesTheTicketOfTheSameTrackUntilItGrowsStale() async throws {
        let first = try await resolver.url(for: track(1))
        clock.set(Date(timeIntervalSince1970: 1_000 + 3600 - 61))
        let again = try await resolver.url(for: track(1))

        #expect(again == first)
        #expect(!resolver.needsTicket(for: track(1)))
        #expect(source.calls.count == 1)

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600 - 60))
        #expect(resolver.needsTicket(for: track(1)))
        let renewed = try await resolver.url(for: track(1))

        #expect(renewed != first)
        #expect(source.calls.count == 2)
    }

    /// Un ticket périmé dès son arrivée (horloge de l'appareil en avance,
    /// tickets courts) sert encore la minute qui suit : le saut qui rétablit
    /// la position d'une reprise ne redemande pas sans fin.
    @Test func servesATicketStaleOnArrivalForAMinute() async throws {
        source.ticketLifetime = 30
        let first = try await resolver.url(for: track(1))

        #expect(!resolver.needsTicket(for: track(1)))
        #expect(try await resolver.url(for: track(1)) == first)

        clock.set(Date(timeIntervalSince1970: 1_000 + 59))
        #expect(!resolver.needsTicket(for: track(1)))
        #expect(try await resolver.url(for: track(1)) == first)
        #expect(source.calls.count == 1)

        clock.set(Date(timeIntervalSince1970: 1_000 + 60))
        #expect(resolver.needsTicket(for: track(1)))
    }

    /// Un seul ticket retenu : celui du morceau d'avant n'ouvre pas le
    /// suivant.
    @Test func asksAgainForAnotherTrack() async throws {
        _ = try await resolver.url(for: track(1))
        #expect(resolver.needsTicket(for: track(2)))
        _ = try await resolver.url(for: track(2))

        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-2")])
    }

    /// Après une plage refusée, le ticket retenu ne vaut plus rien, même
    /// avant son échéance.
    @Test func asksAgainOnceForgotten() async throws {
        _ = try await resolver.url(for: track(1))
        resolver.forget()

        #expect(resolver.needsTicket(for: track(1)))
        _ = try await resolver.url(for: track(1))
        #expect(source.calls.count == 2)
    }

    /// Le ticket retenu d'un compte n'ouvre pas le même morceau sous un
    /// autre : le compte fait partie de la clé, et le second compte demande
    /// le sien. C'est le seul chemin où le résolveur, et non la source,
    /// pourrait servir une URL à un compte qui ne l'a pas obtenue.
    @Test func neverServesTheTicketOfAnotherAccount() async throws {
        let other = CatalogAccount(server: Self.account.server, username: "bea")
        let first = try await resolver.url(for: track(1))

        source.holder = other
        #expect(resolver.needsTicket(for: track(1, account: other)))
        let second = try await resolver.url(for: track(1, account: other))

        #expect(second != first)
        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-1")])
    }

    /// Le morceau d'un compte qui n'est plus connecté : la source annule sans
    /// rien envoyer, et le résolveur le laisse passer tel quel.
    @Test func passesOnTheCancellationOfAnotherAccount() async {
        let other = CatalogAccount(server: Self.account.server, username: "bea")

        await #expect(throws: CancellationError.self) {
            try await resolver.url(for: track(1, account: other))
        }
        #expect(source.calls.isEmpty)
    }

    /// Un refus ne laisse pas de ticket derrière lui.
    @Test func keepsNoTicketAfterARefusal() async {
        source.failure = ServerError.notFound

        await #expect(throws: ServerError.notFound) { try await resolver.url(for: track(1)) }
        #expect(resolver.needsTicket(for: track(1)))
    }
}
