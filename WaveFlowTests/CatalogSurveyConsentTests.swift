import Foundation
import Testing
@testable import WaveFlow

/// « Relever maintenant » : l'estimation, la demande, l'accord et son plafond
/// sur un réseau facturé (U14, Q8 à Q14).
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CatalogSurveyConsentTests {

    private let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "nayeon")
    private let server: CatalogCopyServer
    private let repository = InMemoryCatalogCopyRepository()
    private let network = ManualNetworkLink(.metered)

    init() {
        server = CatalogCopyServer(holder: account)
        server.network = network
        server.add("lib")
    }

    // MARK: - Estimation

    @Test func estimateCountsAndWeighsWithoutWriting() async throws {
        server.fill("lib", songs: 30)
        let store = makeStore()
        await open(store)
        #expect(store.state.canSurveyNow)
        server.clearRequests()

        store.surveyNow()
        await settle(store)

        #expect(server.requests == [
            .libraries, .songCount(library: "lib"), .sample(.songs), .sample(.albums), .sample(.artists),
        ])
        let request = try #require(store.state.surveyRequest)
        #expect(request.songs == 30)
        // Chaque titre compte pour une ligne de chaque liste.
        #expect(request.volume == weight(songs: 30, albums: 30, artists: 30))
        #expect(request.cap == 5_000_000)
        #expect(request.alreadyReceived == 0)
        #expect(!store.state.canSurveyNow)
        #expect(store.state.activity == .idle)
        #expect(try library().draft == nil)
    }

    @Test func estimateLeavesOutTheRowsAlreadyWritten() async throws {
        server.fill("lib", songs: 600)
        network.change(to: .free)
        server.onRequest = { [network] in
            if $0 == .page(.songs, offset: 0, library: "lib") { network.change(to: .metered) }
        }
        let store = makeStore()
        await open(store)
        server.onRequest = { _ in }

        let request = try await ask(store)

        #expect(request.songs == 600)
        #expect(request.volume == weight(songs: 100, albums: 600, artists: 600))

        // La tête bouge : tout est à relire.
        store.decline(request)
        server.removeSong("lib-s0", from: "lib")
        #expect(try await ask(store).volume == weight(songs: 599, albums: 599, artists: 599))
    }

    @Test func tooHeavySamplesLeaveTheVolumeUnknown() async throws {
        server.fill("lib", songs: 30)
        server.rowWeights[.albums] = 400_000
        let store = makeStore()
        await open(store)

        let request = try await ask(store)

        #expect(request.songs == 30)
        #expect(request.volume == nil)
        #expect(request.cap == 5_000_000)
        #expect(!server.requests.contains(.sample(.artists)))
    }

    @Test func tooHeavyFoldersLeaveOnlyTheCap() async throws {
        server.fill("lib", songs: 30)
        server.foldersWeight = 999_701 // avec les 300 octets des bibliothèques
        let store = makeStore()
        await open(store)

        let request = try await ask(store)

        #expect(request.songs == nil)
        #expect(request.volume == nil)
        #expect(request.cap == 5_000_000)
        #expect(!server.requests.contains(.sample(.songs)))

        // Rien de pesé : la première page de chaque liste n'en demande qu'une.
        server.clearRequests()
        store.accept(request)
        await settle(store)
        #expect(server.limits.first == 1)
        #expect(try copy().records.songs.count == 30)
    }

    @Test func secondTapDoesNotEstimateTwice() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        server.onRequest = { if $0 == .songCount(library: "lib") { store.surveyNow() } }

        store.surveyNow()
        await settle(store)
        store.surveyNow()
        await settle(store)

        #expect(server.requests.filter { $0 == .songCount(library: "lib") }.count == 1)
        #expect(store.state.surveyRequest != nil)
    }

    @Test func nothingDueAsksNothing() async throws {
        server.fill("lib", songs: 3)
        network.change(to: .free)
        let store = makeStore()
        await open(store)
        network.change(to: .metered)
        await settle(store)
        #expect(!store.state.canSurveyNow)

        store.surveyNow()
        await settle(store)

        #expect(store.state.surveyRequest == nil)
        #expect(!server.requests.contains(.songCount(library: "lib")))
    }

    /// Seul « Réessayer » relance une estimation en échec, et il ne relance
    /// qu'elle.
    @Test func failedEstimateWaitsForRetry() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        server.onRequest = { if case .songCount = $0 { throw ServerError.unavailable } }

        store.surveyNow()
        await settle(store)
        #expect(store.state.failure == .server)
        #expect(store.state.surveyRequest == nil)

        server.onRequest = { _ in }
        server.clearRequests()
        network.change(to: .metered)
        await settle(store)
        #expect(server.requests.isEmpty)
        #expect(store.state.failure == .server)

        store.retry()
        await settle(store)
        #expect(server.requests.filter { $0 == .libraries }.count == 1)
        #expect(store.state.failure == nil)
        #expect(store.state.surveyRequest?.songs == 3)
    }

    /// Sa panne ne retient pas le relevé qu'un réseau libre permet.
    @Test func failedEstimateDoesNotHoldAFreeNetwork() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        server.onRequest = { if case .songCount = $0 { throw ServerError.unavailable } }
        store.surveyNow()
        await settle(store)

        network.change(to: .free)
        await settle(store)

        #expect(try copy().records.songs.count == 3)
        #expect(store.state.failure == nil)
    }

    @Test func networkLostDuringTheEstimateIsSaid() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        server.onRequest = { [network] in if case .songCount = $0 { network.change(to: .absent) } }

        store.surveyNow()
        await settle(store)
        #expect(store.state.failure == .server)

        server.onRequest = { _ in }
        network.change(to: .metered)
        await settle(store)
        #expect(store.state.surveyRequest == nil)
        #expect(!server.requests.contains(.sample(.songs)))
    }

    /// Le réseau n'est plus facturé au tour de l'estimation : le relevé part
    /// sans elle. Un appui reçu pendant ce relevé en vaut un autre.
    @Test func freeNetworkSkipsTheEstimate() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        server.onRequest = { [network] request in
            guard request == .page(.songs, offset: 0, library: "lib") else { return }
            network.change(to: .metered)
            store.surveyNow()
        }

        store.surveyNow()
        network.change(to: .free)
        await settle(store)

        let estimates = server.requests.filter { $0 == .songCount(library: "lib") }.count
        #expect(estimates == 1)
        #expect(store.state.surveyRequest?.volume == weight(songs: 0, albums: 3, artists: 3))
    }

    /// Une estimation remplacée par son relevé est faite : elle ne revient pas
    /// plus tard, sans appui.
    @Test func skippedEstimateDoesNotComeBack() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        store.surveyNow()
        network.change(to: .free)
        await settle(store)
        #expect(try copy().records.songs.count == 3)

        server.add("new")
        network.change(to: .metered)
        store.retry()
        await settle(store)

        #expect(store.state.canSurveyNow)
        #expect(!server.requests.contains(.songCount(library: "new")))
    }

    /// Perdu pendant la relève qui précède l'estimation, le réseau se dit aussi.
    @Test func networkLostBeforeTheEstimateIsSaid() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        server.onRequest = { [network] _ in network.change(to: .absent) }

        store.retry()
        store.surveyNow()
        await settle(store)

        #expect(store.state.failure == .server)
    }

    /// Un flux en panne ne bloque pas « Relever maintenant », et n'est pas
    /// oublié pour autant.
    @Test func brokenEventsDoNotBlockTheEstimate() async throws {
        server.fill("lib", songs: 3)
        network.change(to: .free)
        let store = makeStore()
        await open(store)
        server.add("new")
        server.fill("new", songs: 3)
        server.announce(ServerEntity(.track, id: "lib-s0"), in: "lib")
        server.onRequest = { if case .events = $0 { throw ServerError.unavailable } }
        network.change(to: .metered)
        await settle(store)
        store.retry()
        await settle(store)
        #expect(store.state.failure == .server)

        #expect(try await ask(store).libraries == ["new"])

        server.onRequest = { _ in }
        store.libraryOpened()
        await settle(store)
        #expect(try copy().libraries.first { $0.id == "lib" }?.cursor == 1)
    }

    // MARK: - Réponse

    @Test func agreementSurveysAndServesOnce() async throws {
        server.fill("lib", songs: 30)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)

        #expect(store.accept(request))
        #expect(store.state.isUnderAgreement)
        #expect(store.state.surveyRequest == nil)
        await settle(store)

        #expect(try copy().records.songs.count == 30)
        #expect(!store.state.isUnderAgreement)
        #expect(!store.accept(request))

        // Une bibliothèque rejointe ensuite n'a pas été acceptée.
        server.add("new")
        server.fill("new", songs: 3)
        server.clearRequests()
        store.retry()
        await settle(store)
        #expect(server.limits.isEmpty)
        #expect(store.state.canSurveyNow)
    }

    @Test func declineLeavesTheSurveyWaiting() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)

        store.decline(request)
        await settle(store)

        #expect(store.state.surveyRequest == nil)
        #expect(!store.accept(request))
        #expect(server.limits.isEmpty)
        #expect(store.state.canSurveyNow)
    }

    @Test func requestOfAClosedSessionGivesNothing() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)

        store.update(account: nil)
        #expect(store.state.surveyRequest == nil)
        store.update(account: account)
        await settle(store)

        #expect(!store.accept(request))
        #expect(server.limits.isEmpty)
    }

    /// La tournée d'une session fermée tient encore son accord : il ne sert pas
    /// à la session rouverte.
    @Test func agreementDiesWithItsSession() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.onRequest = { [account] in
            guard case .page = $0 else { return }
            store.update(account: nil)
            store.update(account: account)
        }

        store.accept(request)
        await settle(store)

        #expect(server.limits.count == 1)
        #expect(!store.state.isUnderAgreement)
    }

    /// Une demande sans réponse suit ce qu'un réseau libre a relevé entre-temps,
    /// et se retire avec son dernier relevé.
    @Test func requestFollowsWhatAFreeNetworkSurveyed() async throws {
        server.fill("lib", songs: 3)
        server.add("new")
        server.fill("new", songs: 5)
        let store = makeStore()
        await open(store)
        let first = try await ask(store)
        #expect(first.songs == 8)
        server.onRequest = { [network] in
            if $0 == .page(.artists, offset: 0, library: "lib") { network.change(to: .metered) }
        }

        network.change(to: .free)
        await settle(store)

        let second = try #require(store.state.surveyRequest)
        #expect(second.libraries == ["new"])
        #expect(second.songs == 5)
        #expect(!store.accept(first))

        server.onRequest = { _ in }
        network.change(to: .free)
        await settle(store)
        #expect(store.state.surveyRequest == nil)
    }

    /// Les lignes qu'un réseau libre a écrites depuis sortent de la demande.
    @Test func requestLeavesOutTheRowsWrittenSince() async throws {
        server.fill("lib", songs: 600)
        let store = makeStore()
        await open(store)
        _ = try await ask(store)
        server.onRequest = { [network] in
            if $0 == .page(.songs, offset: 0, library: "lib") { network.change(to: .metered) }
        }

        network.change(to: .free)
        await settle(store)

        #expect(store.state.surveyRequest?.volume == weight(songs: 100, albums: 600, artists: 600))
    }

    /// Ce qui n'a rien changé laisse la demande que l'écran montre.
    @Test func unchangedRequestStaysTheSame() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)

        store.retry()
        await settle(store)

        #expect(store.state.surveyRequest?.id == request.id)
    }

    @Test func requestOfALeftLibraryGoes() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        _ = try await ask(store)

        server.libraries = []
        store.retry()
        await settle(store)
        network.change(to: .metered)
        await settle(store)

        #expect(store.state.surveyRequest == nil)
    }

    // MARK: - Sous l'accord

    /// La page suivante se taille sur ce qui reste et la ligne la plus lourde
    /// vue, et la fin d'une liste est une page plus courte que demandé.
    @Test func pagesShrinkWithWhatIsLeft() async throws {
        server.fill("lib", songs: 700)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.clearRequests()
        server.rowWeights[.songs] = 6_000

        store.accept(request)
        await settle(store)

        // 5 Mo moins la tête (300) et la première page (3 Mo), puis deux fois
        // six mille octets par ligne.
        #expect(server.limits.prefix(2) == [500, 166])
        #expect(try copy().records.songs.count == 700)
        #expect(try copy().records.albums.count == 70)
    }

    /// La page qui passe le plafond va au bout et s'écrit ; la suivante ne part
    /// pas.
    @Test func capStopsBetweenPagesAndAsksAgain() async throws {
        server.fill("lib", songs: 600)
        let store = makeStore()
        await open(store)
        let first = try await ask(store)
        server.clearRequests()
        server.rowWeights[.songs] = 12_000

        store.accept(first)
        await settle(store)

        #expect(server.limits == [500])
        #expect(try library().songs.read == 500)
        #expect(!store.state.isUnderAgreement)
        let second = try #require(store.state.surveyRequest)
        #expect(second.id != first.id)
        #expect(second.songs == 600)
        #expect(second.volume == weight(songs: 100, albums: 600, artists: 600))
        // La page, et la tête lue avant elle puis au plafond.
        #expect(second.alreadyReceived == 6_000_600)

        // Un nouvel accord reprend où le premier s'est arrêté.
        server.rowWeights[.songs] = 400
        server.clearRequests()
        store.accept(second)
        await settle(store)
        #expect(server.requests.contains(.page(.songs, offset: 500, library: "lib")))
        #expect(!server.requests.contains(.page(.songs, offset: 0, library: "lib")))
        #expect(try copy().records.songs.count == 600)
    }

    /// Atteint juste, le plafond arrête aussi.
    @Test func capReachedExactlyStops() async throws {
        server.fill("lib", songs: 600)
        server.librariesWeight = 0
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.rowWeights[.songs] = 10_000

        store.accept(request)
        await settle(store)

        #expect(server.limits == [500])
        #expect(store.state.surveyRequest?.alreadyReceived == 5_000_000)
    }

    /// Chaque demande dit tout ce que les accords d'avant ont reçu.
    @Test func secondCapAddsUp() async throws {
        server.fill("lib", songs: 1_100)
        let store = makeStore()
        await open(store)
        let first = try await ask(store)
        server.rowWeights[.songs] = 12_000
        store.accept(first)
        await settle(store)
        let second = try #require(store.state.surveyRequest)
        #expect(second.alreadyReceived == 6_000_600)

        server.clearRequests()
        server.rowWeights[.songs] = 60_000
        store.accept(second)
        await settle(store)

        // Taillée sur douze mille octets par ligne, la page en pèse cinq fois
        // plus.
        #expect(server.limits == [208])
        #expect(store.state.surveyRequest?.alreadyReceived == 18_481_200)
    }

    @Test func movedHeadAtTheCapLeavesEverything() async throws {
        server.fill("lib", songs: 600)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.rowWeights[.songs] = 12_000
        server.onRequest = { [server] in
            if case .page = $0 { server.announce(ServerEntity(.track, id: "lib-s0"), in: "lib") }
        }

        store.accept(request)
        await settle(store)

        #expect(store.state.surveyRequest?.volume == weight(songs: 600, albums: 600, artists: 600))
    }

    @Test func libraryLeftAtTheCapIsNotAskedAgain() async throws {
        server.fill("lib", songs: 600)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.rowWeights[.songs] = 12_000
        server.onRequest = { [server] in
            if $0 == .libraries, !server.limits.isEmpty { server.libraries = [] }
        }

        store.accept(request)
        await settle(store)

        #expect(server.limits == [500])
        #expect(store.state.surveyRequest == nil)
        #expect(!store.state.isUnderAgreement)
    }

    /// Une panne ne rend pas l'accord : il reprend, avec ce qu'il a déjà reçu.
    @Test func agreementOutlivesAFailure() async throws {
        server.fill("lib", songs: 600)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.rowWeights[.songs] = 6_000 // 3 Mo la première page
        server.onRequest = {
            if $0 == .page(.songs, offset: 500, library: "lib") { throw ServerError.unavailable }
        }
        store.accept(request)
        await settle(store)
        #expect(store.state.failure == .server)
        #expect(store.state.isUnderAgreement)

        server.onRequest = { _ in }
        server.rowWeights[.songs] = 25_000 // les 100 lignes qui restent passent le plafond
        store.retry()
        await settle(store)

        let again = try #require(store.state.surveyRequest)
        #expect(again.alreadyReceived > 5_000_000)
        #expect(try library().songs.isDone)
    }

    @Test func threeShiftedAttemptsEndTheAgreement() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.onRequest = { [server] in
            if $0 == .page(.songs, offset: 0, library: "lib") {
                server.announce(ServerEntity(.track, id: "lib-s0"), in: "lib")
            }
        }

        store.accept(request)
        await settle(store)

        #expect(server.requests.filter { $0 == .page(.songs, offset: 0, library: "lib") }.count == 3)
        #expect(!store.state.isUnderAgreement)
        #expect(store.state.libraries?.map(\.isPaused) == [true])

        // « Relever maintenant » la reprend : l'accord relance ses essais.
        server.onRequest = { _ in }
        store.accept(try await ask(store))
        await settle(store)
        #expect(try copy().records.songs.count == 3)
        #expect(store.state.libraries?.map(\.isPaused) == [false])
    }

    /// Sur un réseau libre, l'accord ne compte rien et les pages sont pleines ;
    /// il sert encore quand le réseau redevient facturé.
    @Test func agreementCostsNothingOnAFreeNetwork() async throws {
        server.fill("lib", songs: 1_200)
        server.rowWeights[.songs] = 6_000
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        #expect(request.cap > 11_000_000)
        server.onRequest = { [network] in
            if $0 == .page(.songs, offset: 500, library: "lib") { network.change(to: .metered) }
        }
        server.clearRequests()

        store.accept(request)
        network.change(to: .free)
        await settle(store)

        #expect(server.limits.prefix(2) == [500, 500])
        #expect(server.limits[2] < 1_200)
        // 200 titres à 6 000 octets, puis 120 albums et 120 artistes.
        #expect(server.meteredPages == 1_236_000)
        #expect(try copy().records.songs.count == 1_200)
        #expect(!store.state.isUnderAgreement)
    }

    /// Ce qu'un réseau libre a porté ne prend rien au plafond.
    @Test func freeBytesDoNotReachTheCap() async throws {
        server.fill("lib", songs: 1_100)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.rowWeights[.songs] = 12_000 // 6 Mo la page : le plafond est à 5
        server.onRequest = { [network] in
            if $0 == .page(.songs, offset: 500, library: "lib") { network.change(to: .metered) }
        }

        store.accept(request)
        network.change(to: .free)
        await settle(store)

        #expect(try copy().records.songs.count == 1_100)
        #expect(store.state.surveyRequest == nil)
    }

    /// Ni la tête lue sur un réseau libre : le plafond n'a vu que la page et la
    /// tête parties sur le forfait.
    @Test func freeHeadIsNotCounted() async throws {
        server.fill("lib", songs: 1_100)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.onRequest = { [network, server] in
            if $0 == .page(.songs, offset: 0, library: "lib") { network.change(to: .metered) }
            if $0 == .page(.songs, offset: 500, library: "lib") { server.rowWeights[.songs] = 12_000 }
        }

        store.accept(request)
        network.change(to: .free)
        await settle(store)

        #expect(store.state.surveyRequest?.alreadyReceived == 6_000_300)
    }

    /// Une bibliothèque que l'accord ne nomme pas, commencée sur un réseau
    /// libre, s'arrête avec lui.
    @Test func agreementDoesNotServeAnotherLibrary() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        await open(store)
        let request = try await ask(store)
        server.add("aaa")
        server.fill("aaa", songs: 600)
        server.libraries.reverse()
        server.onRequest = { [network] in
            if $0 == .page(.songs, offset: 0, library: "aaa") { network.change(to: .metered) }
        }
        network.change(to: .free)
        store.accept(request)
        store.retry()
        await settle(store)

        #expect(server.requests.contains(.page(.songs, offset: 0, library: "aaa")))
        #expect(!server.requests.contains(.page(.songs, offset: 500, library: "aaa")))
        #expect(try copy().records.songs.count == 3)
    }

    // MARK: - Fixtures

    private func makeStore() -> CatalogCopyStore {
        CatalogCopyStore(source: server, repository: repository, network: network, now: { .zero })
    }

    private func open(_ store: CatalogCopyStore) async {
        store.update(account: account)
        await settle(store)
    }

    private func settle(_ store: CatalogCopyStore) async {
        while let task = store.roundTask { await task.value }
    }

    private func ask(_ store: CatalogCopyStore) async throws -> CatalogSurveyRequest {
        store.surveyNow()
        await settle(store)
        return try #require(store.state.surveyRequest)
    }

    /// Ce que pèsent des lignes aux poids de départ du serveur.
    private func weight(songs: Int, albums: Int, artists: Int) -> Int64 {
        let songs = songs * 400, albums = albums * 200, artists = artists * 100
        return Int64(songs + albums + artists)
    }

    private func copy() throws -> CatalogCopy { try repository.copy(of: account.storageKey) }

    private func library() throws -> CopiedLibrary {
        try #require(try repository.libraries(of: account.storageKey).first { $0.id == "lib" })
    }
}
