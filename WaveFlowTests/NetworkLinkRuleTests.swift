import Foundation
import Testing
@testable import WaveFlow

/// Ce que la relève de la copie lit d'un chemin du réseau (U14, C7).
struct NetworkLinkRuleTests {

    private let wifi = NetworkPathState(usable: true) { $0 == .wifi }
    private let cellular = NetworkPathState(usable: true) { $0 == .cellular }
    private let none = NetworkPathState(usable: false) { _ in false }

    @Test func linkFollowsThePath() {
        var rule = NetworkLinkRule()
        #expect(rule.state.link == .absent)
        #expect(rule.receive(wifi, isMetered: false).link == .free)
        // Un partage de connexion, ou le mode données réduites : du Wi-Fi, mais
        // facturé.
        #expect(rule.receive(wifi, isMetered: true).link == .metered)
        #expect(rule.receive(cellular, isMetered: true).link == .metered)
        #expect(rule.receive(none, isMetered: false).link == .absent)
    }

    /// D'un Wi-Fi à un autre, seul le numéro le dit.
    @Test func returningNetworkIsAnotherOne() {
        var rule = NetworkLinkRule()
        let first = rule.receive(wifi, isMetered: false)
        #expect(rule.receive(wifi, isMetered: false) == first)
        #expect(rule.receive(none, isMetered: false).network == first.network)

        let second = rule.receive(wifi, isMetered: false)

        #expect(second.link == first.link)
        #expect(second != first)
    }
}
