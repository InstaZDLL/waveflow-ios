import Foundation
import Testing
@testable import WaveFlow

/// La relève de la copie du catalogue : ce qui part, sur quel réseau, et ce
/// qui reste quand une requête échoue (U13 à U15, C1 à C7).
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct CatalogCopyStoreTests {

    typealias Fixture = CatalogCopyFixture

    private let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "nayeon")
    private let other = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "mina")
    private let server: CatalogCopyServer
    private let repository = InMemoryCatalogCopyRepository()

    init() {
        server = CatalogCopyServer(holder: account)
        server.add("lib")
    }

    // MARK: - Relevé complet

    /// Les trois listes par pages de 500, et le curseur de la tête lue avant.
    @Test func firstSurveyCopiesTheThreeLists() async throws {
        server.fill("lib", songs: 1_001)
        server.announce(ServerEntity(.track, id: "lib-s0"), in: "lib")
        let store = makeStore()

        await open(store)

        #expect(server.requests == [
            .libraries, // la relève de l'ouverture
            .libraries, // la tête, avant
            .page(.songs, offset: 0, library: "lib"),
            .page(.songs, offset: 500, library: "lib"),
            .page(.songs, offset: 1_000, library: "lib"),
            .page(.albums, offset: 0, library: "lib"),
            .page(.artists, offset: 0, library: "lib"),
            .libraries, // la tête, après
        ])
        let copy = try copy()
        #expect(copy.records.songs.count == 1_001)
        #expect(copy.records.albums.count == 101)
        #expect(copy.records.artists.count == 101)
        #expect(copy.libraries.map(\.cursor) == [1])
        #expect(store.state.libraries == [.init(id: "lib", name: "lib", hasCopy: true, needsSurvey: false, isPaused: false)])
        #expect(store.state.activity == .idle)
        #expect(store.state.failure == nil)
    }

    /// Une page pleine n'est pas la fin : il faut la suivante, vide.
    @Test func fullLastPageAsksForTheNext() async throws {
        server.fill("lib", songs: 500, perAlbum: 500)

        await open(makeStore())

        #expect(server.requests.contains(.page(.songs, offset: 500, library: "lib")))
        #expect(try copy().records.songs.count == 500)
    }

    @Test func surveyWaitsForAFreeNetwork() async throws {
        server.fill("lib", songs: 3)
        let network = ManualNetworkLink(.metered)
        let store = makeStore(network: network)

        await open(store)
        // La liste des bibliothèques coûte quelques octets, et nomme celle qui
        // attend.
        #expect(server.requests == [.libraries])
        #expect(store.state.libraries?.map(\.needsSurvey) == [true])
        #expect(store.state.link == .metered)

        network.change(to: .free)
        await settle(store)

        #expect(try copy().records.songs.count == 3)
        #expect(store.state.libraries?.map(\.hasCopy) == [true])
    }

    /// Coupé entre deux pages, le relevé ne montre rien, et reprend à la
    /// première ligne qu'il n'a pas écrite.
    @Test func interruptedSurveyResumes() async throws {
        server.fill("lib", songs: 1_200)
        let network = ManualNetworkLink(.free)
        server.onRequest = { request in
            if request == .page(.songs, offset: 500, library: "lib") { network.change(to: .metered) }
        }
        let store = makeStore(network: network)

        await open(store)
        #expect(try copy().records == CatalogRecords())
        #expect(store.state.failure == nil)

        server.onRequest = { _ in }
        server.clearRequests()
        network.change(to: .free)
        await settle(store)

        #expect(server.requests.filter { if case .page = $0 { true } else { false } } == [
            .page(.songs, offset: 1_000, library: "lib"),
            .page(.albums, offset: 0, library: "lib"),
            .page(.artists, offset: 0, library: "lib"),
        ])
        #expect(try copy().records.songs.count == 1_200)
    }

    /// Le même après la mort de l'app : tout est dans la base.
    @Test func surveyResumesInAnotherLaunch() async throws {
        server.fill("lib", songs: 600)
        server.onRequest = { request in
            if case .page(.albums, _, _) = request { throw URLError(.networkConnectionLost) }
        }
        await open(makeStore())
        server.onRequest = { _ in }
        server.clearRequests()

        await open(makeStore())

        #expect(!server.requests.contains { if case .page(.songs, _, _) = $0 { true } else { false } })
        #expect(try copy().records.songs.count == 600)
    }

    @Test func interruptedSurveyStartsOverIfTheCatalogMoved() async throws {
        server.fill("lib", songs: 600)
        let network = ManualNetworkLink(.free)
        server.onRequest = { request in
            if request == .page(.songs, offset: 500, library: "lib") { network.change(to: .metered) }
        }
        let store = makeStore(network: network)
        await open(store)
        server.onRequest = { _ in }
        server.removeSong("lib-s0", from: "lib")
        server.clearRequests()

        network.change(to: .free)
        await settle(store)

        #expect(server.requests.contains(.page(.songs, offset: 0, library: "lib")))
        #expect(try copy().records.songs.count == 599)
        // Un seul relevé gardé : l'abandonné est parti.
        #expect(repository.surveyCount == 1)
    }

    /// Un titre retiré pendant la lecture décale les suivants : la page
    /// d'après en saute un. La tête a bougé, tout se relit.
    @Test func movingCatalogIsReadAgain() async throws {
        server.fill("lib", songs: 1_000)
        var moved = false
        server.onRequest = { [server] request in
            if request == .page(.songs, offset: 500, library: "lib"), !moved {
                moved = true
                server.removeSong("lib-s0", from: "lib")
            }
        }

        await open(makeStore())

        #expect(server.requests.filter { $0 == .page(.songs, offset: 0, library: "lib") }.count == 2)
        #expect(try copy().records.songs.count == 999)
        #expect(try copy().libraries.map(\.cursor) == [1])
    }

    /// Trois essais au plus, puis le relevé attend la relève suivante sans se
    /// relancer, ce qu'il avait lu parti.
    @Test func surveyPausesAfterThreeShiftedAttempts() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { [server] request in
            if case .page(.artists, _, _) = request { server.announce(ServerEntity(.track, id: "lib-s0"), in: "lib") }
        }
        let store = makeStore()

        await open(store)

        #expect(server.requests.filter { $0 == .page(.songs, offset: 0, library: "lib") }.count == 3)
        #expect(store.state.libraries?.map(\.isPaused) == [true])
        #expect(store.state.failure == nil)
        #expect(repository.surveyCount == 0)

        // Un réseau qui change n'en est pas l'occasion.
        server.onRequest = { _ in }
        server.clearRequests()
        comeBack(store)
        await settle(store)
        #expect(server.requests.isEmpty)

        store.retry()
        await settle(store)
        #expect(store.state.libraries?.map(\.isPaused) == [false])
        #expect(try copy().records.songs.count == 3)
    }

    /// Un renommage ne passe pas par le flux : la tête ne bouge pas, et la
    /// publication ne remet pas l'ancien nom.
    @Test func libraryRenamedDuringItsSurveyKeepsItsNewName() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { [server] request in
            if case .page(.artists, _, _) = request { server.edit("lib") { $0.name = "Renommée" } }
        }
        let store = makeStore()

        await open(store)

        #expect(store.state.libraries?.map(\.name) == ["Renommée"])
        #expect(store.state.libraries?.map(\.hasCopy) == [true])
    }

    @Test func libraryLeftDuringItsSurveyLeavesNothing() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { [server] request in
            if case .page(.artists, _, _) = request { server.libraries = [] }
        }
        let store = makeStore()

        await open(store)

        #expect(store.state.libraries == [])
        #expect(repository.surveyCount == 0)
        #expect(store.state.failure == nil)
    }

    /// Une ligne d'une autre bibliothèque n'entre pas dans cette copie, qu'elle
    /// vienne d'une page ou de la relecture d'un événement.
    @Test func recordsOfAnotherLibraryStayOut() async throws {
        server.fill("lib", songs: 1)
        server.misfiled = CatalogRecords(songs: [Fixture.song("ailleurs", in: "zig", album: "lib-al0", artist: "lib-ar0")])
        await open(makeStore())
        #expect(try copy().records.songs.map(\.id) == ["lib-s0"])

        server.misfiled = CatalogRecords()
        server.intrusion = CatalogRecords(songs: [Fixture.song("parti", in: "zig")])
        server.announce(ServerEntity(.track, id: "parti"), in: "lib")
        await open(makeStore())
        #expect(try copy().records.songs.map(\.id) == ["lib-s0"])
    }

    @Test func eachLibraryHasItsOwnCopy() async throws {
        server.add("zig", name: "Jazz")
        server.fill("lib", songs: 2)
        server.fill("zig", songs: 3)

        let store = makeStore()
        await open(store)

        #expect(try copy().records.songs.filter { $0.libraryID == "zig" }.count == 3)
        #expect(store.state.libraries?.map(\.name) == ["lib", "Jazz"])
    }

    // MARK: - Réseau et pannes

    /// Le système a refusé la page parce que le réseau est devenu facturé,
    /// avant que le suivi le dise : rien n'est en panne.
    @Test func meteredRefusalIsNotAFailure() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { if case .page = $0 { throw MeteredNetworkRefused() } }
        let store = makeStore()

        await open(store)

        #expect(store.state.failure == nil)
        #expect(server.requests.count == 3)
    }

    /// Une page perdue avec le réseau se redemande au retour, sans panne.
    @Test func lostNetworkIsNotAFailure() async throws {
        server.fill("lib", songs: 3)
        let network = ManualNetworkLink(.free)
        server.onRequest = { request in
            guard case .page(.albums, _, _) = request else { return }
            network.change(to: .absent)
            throw URLError(.networkConnectionLost)
        }
        let store = makeStore(network: network)

        await open(store)
        #expect(store.state.failure == nil)
        #expect(store.state.link == .absent)

        server.onRequest = { _ in }
        network.change(to: .free)
        await settle(store)
        #expect(try copy().records.songs.count == 3)
    }

    /// Une panne ne se retente pas sur son réseau, mais sur un autre.
    @Test func failureWaitsForAnotherNetwork() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { if case .page = $0 { throw ServerError.unavailable } }
        let network = ManualNetworkLink(.free)
        let store = makeStore(network: network)

        await open(store)
        #expect(store.state.failure == .server)
        let asked = server.requests.count

        network.change(to: .free, another: false)
        await settle(store)
        #expect(server.requests.count == asked)

        server.onRequest = { _ in }
        network.change(to: .free)
        await settle(store)
        #expect(store.state.failure == nil)
        #expect(try copy().records.songs.count == 3)
    }

    /// Une panne reçue après un changement de réseau est celle d'avant : elle
    /// se retente aussitôt sur le nouveau.
    @Test func failureOfTheFormerNetworkIsRetriedAtOnce() async throws {
        server.fill("lib", songs: 3)
        let network = ManualNetworkLink(.free)
        var failed = false
        server.onRequest = { request in
            guard case .page = request, !failed else { return }
            failed = true
            network.change(to: .free)
            throw ServerError.unavailable
        }
        let store = makeStore(network: network)

        await open(store)

        #expect(failed)
        #expect(store.state.failure == nil)
        #expect(try copy().records.songs.count == 3)
    }

    /// Une panne du nouveau réseau, elle, l'attend : le réveil que son arrivée
    /// avait laissé ne la redemande pas.
    @Test func failureOfTheNewNetworkIsNotRetriedAtOnce() async throws {
        server.fill("lib", songs: 3)
        let network = ManualNetworkLink(.free)
        server.onRequest = { request in
            if case .page(.songs, _, _) = request { network.change(to: .free) }
            if case .page(.albums, _, _) = request { throw ServerError.unavailable }
        }
        let store = makeStore(network: network)

        await open(store)

        #expect(server.requests.filter { $0 == .page(.albums, offset: 0, library: "lib") }.count == 1)
        #expect(store.state.failure == .server)
    }

    /// iOS suspend l'app et coupe ses requêtes : au retour, elles reprennent
    /// sur le même réseau, l'échec n'étant pas celui du serveur.
    @Test func suspensionIsNotAFailure() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        var cut = false
        server.onRequest = { request in
            guard case .page(.albums, _, _) = request, !cut else { return }
            cut = true
            comeBack(store)
            throw URLError(.networkConnectionLost)
        }

        await open(store)

        #expect(cut)
        #expect(store.state.failure == nil)
        #expect(try copy().records.songs.count == 3)
    }

    /// Une panne notée avant la suspension se retente au retour.
    @Test func foregroundRetriesAFailure() async throws {
        server.onRequest = { _ in throw URLError(.timedOut) }
        let store = makeStore()
        await open(store)
        #expect(store.state.failure == .server)

        // Le centre de contrôle refermé ne suspend rien : pas un retour.
        server.clearRequests()
        store.returnedToForeground()
        await settle(store)
        #expect(server.requests.isEmpty)

        server.onRequest = { _ in }
        comeBack(store)
        await settle(store)

        #expect(store.state.failure == nil)
        #expect(store.state.libraries?.map(\.hasCopy) == [true])
    }

    @Test func openingWaitsForANetwork() async throws {
        let network = ManualNetworkLink(.absent)
        let store = makeStore(network: network)

        await open(store)
        #expect(server.requests.isEmpty)
        #expect(store.state.failure == nil)

        network.change(to: .metered)
        await settle(store)
        #expect(server.requests == [.libraries])
    }

    /// La base refuse : c'est l'appareil, pas le serveur, et « Réessayer »
    /// repart.
    @Test func refusedStorageIsTheDevice() async throws {
        server.fill("lib", songs: 3)
        repository.failure = CocoaError(.fileWriteOutOfSpace)
        let store = makeStore()

        await open(store)
        #expect(store.state.failure == .device)
        #expect(server.requests.isEmpty)

        repository.failure = nil
        store.retry()
        await settle(store)
        #expect(store.state.failure == nil)
        #expect(try copy().records.songs.count == 3)
    }

    /// Une base abîmée pendant un relevé repart vide : ses bibliothèques
    /// reviennent par la relève, que la panne redemande.
    @Test func lostBaseIsFilledAgain() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { [repository] request in
            if case .page(.albums, _, _) = request { repository.failure = CocoaError(.fileReadCorruptFile) }
        }
        let store = makeStore()
        await open(store)
        #expect(store.state.failure == .device)
        server.onRequest = { _ in }
        repository.failure = nil
        try repository.erase(account.storageKey)

        comeBack(store)
        await settle(store)

        #expect(try copy().records.songs.count == 3)
    }

    // MARK: - Flux d'événements

    @Test func upToDateCopyOnlyCostsTheLibraries() async throws {
        server.fill("lib", songs: 3)
        await open(makeStore())
        server.clearRequests()

        await open(makeStore())

        #expect(server.requests == [.libraries])
    }

    /// Ajouté, changé, supprimé : le flux rattrape la copie, même sur le
    /// forfait.
    @Test func eventsCatchUpOnAMeteredNetwork() async throws {
        server.fill("lib", songs: 3)
        await open(makeStore())
        server.save(Fixture.song("lib-s0", in: "lib", title: "Retitré", album: "lib-al0", artist: "lib-ar0"))
        server.save(Fixture.song("neuf", in: "lib", album: "lib-al0", artist: "lib-ar0"))
        server.removeSong("lib-s1", from: "lib")
        // Annoncé, puis supprimé : seule la dernière action compte.
        server.save(Fixture.song("bref", in: "lib"))
        server.removeSong("bref", from: "lib")
        server.clearRequests()

        await open(makeStore(network: ManualNetworkLink(.metered)))

        #expect(server.requests == [
            .libraries,
            .events(after: 0, library: "lib"),
            .records(CatalogRecordIDs(songs: ["lib-s0", "neuf"])),
        ])
        let copy = try copy()
        #expect(copy.records.songs.map(\.id) == ["lib-s0", "lib-s2", "neuf"])
        #expect(copy.records.songs.first?.song.title == "Retitré")
        #expect(copy.libraries.map(\.cursor) == [5])
    }

    /// Chaque page du flux s'écrit avec son curseur : l'échec de la suivante ne
    /// la défait pas.
    @Test func writtenEventsPageStays() async throws {
        server.fill("lib", songs: 3)
        await open(makeStore())
        server.eventsPerPage = 1
        server.removeSong("lib-s0", from: "lib")
        server.removeSong("lib-s1", from: "lib")
        server.onRequest = { if $0 == .events(after: 1, library: "lib") { throw ServerError.unavailable } }

        let store = makeStore()
        await open(store)

        #expect(store.state.failure == .server)
        #expect(try copy().records.songs.map(\.id) == ["lib-s1", "lib-s2"])
        #expect(try copy().libraries.map(\.cursor) == [1])

        server.onRequest = { _ in }
        store.retry()
        await settle(store)
        #expect(try copy().records.songs.map(\.id) == ["lib-s2"])
    }

    /// Un flux qui annonce une suite sans avancer se relirait sans fin.
    @Test func stuckEventsCursorIsAFailure() async throws {
        server.fill("lib", songs: 1)
        await open(makeStore())
        server.removeSong("lib-s0", from: "lib")
        server.isEventsCursorStuck = true
        // Sans la garde, la boucle ne finirait pas : le faux l'arrête.
        server.onRequest = { [server] _ in
            if server.requests.count > 20 { throw CancellationError() }
        }
        server.clearRequests()
        let store = makeStore()

        await open(store)

        #expect(server.requests == [.libraries, .events(after: 0, library: "lib")])
        #expect(store.state.failure == .server)
        #expect(try copy().records.songs.count == 1)
    }

    /// Le réseau part pendant une page du flux que le serveur rend quand même :
    /// elle reste, la suivante ne se demande pas, et rien n'est en panne.
    @Test func eventsWaitForTheNetworkBetweenPages() async throws {
        server.fill("lib", songs: 3)
        await open(makeStore())
        server.eventsPerPage = 1
        server.removeSong("lib-s0", from: "lib")
        server.removeSong("lib-s1", from: "lib")
        let network = ManualNetworkLink(.metered)
        server.onRequest = { request in
            if network.state.link == .absent { throw URLError(.notConnectedToInternet) }
            if request == .events(after: 0, library: "lib") { network.change(to: .absent) }
        }
        let store = makeStore(network: network)

        await open(store)

        #expect(store.state.failure == nil)
        #expect(!server.requests.contains(.events(after: 1, library: "lib")))
        #expect(try copy().records.songs.map(\.id) == ["lib-s1", "lib-s2"])

        network.change(to: .metered)
        await settle(store)
        #expect(try copy().records.songs.map(\.id) == ["lib-s2"])
    }

    /// Le même à la fin d'un relevé, avant de relire la tête : tout est lu, il
    /// ne reste qu'à publier au retour du réseau.
    @Test func surveyWaitsForTheNetworkToReadTheHeadAgain() async throws {
        server.fill("lib", songs: 3)
        let network = ManualNetworkLink(.free)
        server.onRequest = { request in
            if network.state.link == .absent { throw URLError(.notConnectedToInternet) }
            if case .page(.artists, _, _) = request { network.change(to: .absent) }
        }
        let store = makeStore(network: network)

        await open(store)
        #expect(store.state.failure == nil)
        #expect(try copy().records == CatalogRecords())
        server.clearRequests()

        network.change(to: .free)
        await settle(store)
        #expect(server.requests == [.libraries, .libraries])
        #expect(try copy().records.songs.count == 3)
    }

    /// Annoncé, mais sa fiche ne revient pas : devenu un autre fichier d'un
    /// autre titre, ou hors de vue (C2).
    @Test func songWithoutARecordLeaves() async throws {
        server.fill("lib", songs: 2)
        await open(makeStore())
        server.edit("lib") { $0.songs.removeAll { $0.id == "lib-s1" } }
        server.announce(ServerEntity(.track, id: "lib-s1"), in: "lib")

        await open(makeStore())

        #expect(try copy().records.songs.map(\.id) == ["lib-s0"])
    }

    /// Le flux n'annonce pas qu'un album s'est vidé, ni qu'il revient : il sort
    /// avec son dernier titre, et un titre qui le cite le fait relire (C4).
    @Test func emptiedAlbumLeavesAndComesBackWithItsSong() async throws {
        server.fill("lib", songs: 2, perAlbum: 1)
        let song = Fixture.song("lib-s1", in: "lib", album: "lib-al1", artist: "lib-ar1", credits: ["compositeur"])
        server.store(Fixture.artist("compositeur", in: "lib"))
        await open(makeStore())
        #expect(try copy().records.artists.map(\.id) == ["lib-ar0", "lib-ar1"])
        server.removeSong("lib-s1", from: "lib")
        await open(makeStore())
        #expect(try copy().records.albums.map(\.id) == ["lib-al0"])
        #expect(try copy().records.artists.map(\.id) == ["lib-ar0"])

        server.save(song)
        server.clearRequests()
        await open(makeStore())

        #expect(server.requests.suffix(2) == [
            .records(CatalogRecordIDs(songs: ["lib-s1"])),
            .records(CatalogRecordIDs(albums: ["lib-al1"], artists: ["lib-ar1", "compositeur"])),
        ])
        let records = try copy().records
        #expect(records.albums.map(\.id) == ["lib-al0", "lib-al1"])
        #expect(records.artists.map(\.id) == ["compositeur", "lib-ar0", "lib-ar1"])
        #expect(records.songs.last?.song.albumId == "lib-al1")
    }

    @Test func songOfAnUnknownAlbumIsWrittenWithoutIt() async throws {
        server.fill("lib", songs: 1)
        await open(makeStore())
        server.save(Fixture.song("zut", in: "lib", album: "fantôme"))

        await open(makeStore())

        let song = try #require(try copy().records.songs.last)
        #expect(song.id == "zut")
        #expect(song.song.albumId == nil)
        #expect(song.song.album == "Album fantôme")
    }

    /// Une fiche que personne n'a demandée ne s'écrit pas, et n'en fait pas
    /// relire d'autres.
    @Test func unaskedRecordsAreIgnored() async throws {
        server.fill("lib", songs: 1)
        await open(makeStore())
        server.save(Fixture.song("neuf", in: "lib", album: "lib-al0", artist: "lib-ar0"))
        server.intrusion = CatalogRecords(songs: [Fixture.song("intrus", in: "lib", album: "suite")])
        server.clearRequests()

        await open(makeStore())

        #expect(server.requests.count == 3)
        #expect(try copy().records.songs.map(\.id) == ["lib-s0", "neuf"])
    }

    /// Trop vieux pour le flux : la copie reste, et attend un réseau libre.
    @Test func expiredCursorAsksForASurvey() async throws {
        server.fill("lib", songs: 3)
        await open(makeStore())
        server.removeSong("lib-s0", from: "lib")
        server.purgeEvents(of: "lib")
        let network = ManualNetworkLink(.metered)
        let store = makeStore(network: network)

        await open(store)
        #expect(store.state.libraries?.map(\.needsSurvey) == [true])
        #expect(store.state.libraries?.map(\.hasCopy) == [true])
        #expect(store.state.failure == nil)
        #expect(try copy().records.songs.count == 3)

        network.change(to: .free)
        await settle(store)
        #expect(try copy().records.songs.count == 2)
        #expect(store.state.libraries?.map(\.needsSurvey) == [false])
    }

    /// Un serveur restauré d'une sauvegarde repart derrière la copie (C6).
    @Test func headBehindTheCursorAsksForASurvey() async throws {
        server.fill("lib", songs: 3)
        server.announce(ServerEntity(.track, id: "lib-s0"), in: "lib")
        await open(makeStore())
        server.edit("lib") { library in
            library.events = []
            library.songs.removeAll { $0.id == "lib-s2" }
        }
        server.clearRequests()

        await open(makeStore())

        #expect(!server.requests.contains { if case .events = $0 { true } else { false } })
        #expect(try copy().records.songs.count == 2)
        #expect(try copy().libraries.map(\.cursor) == [0])
    }

    /// Une bibliothèque rejointe attend son réseau sans arrêter le flux des
    /// autres (U14).
    @Test func joinedLibraryDoesNotHoldTheOthers() async throws {
        server.fill("lib", songs: 2)
        await open(makeStore())
        server.add("abc")
        server.removeSong("lib-s0", from: "lib")

        let store = makeStore(network: ManualNetworkLink(.metered))
        await open(store)

        #expect(try copy().records.songs.map(\.id) == ["lib-s1"])
        #expect(store.state.libraries?.map(\.needsSurvey) == [true, false])
    }

    // MARK: - Compte et réveils

    /// Le compte se ferme pendant une page : elle ne s'écrit pas.
    @Test func changingAccountStopsTheSurvey() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        server.onRequest = { [server, other] request in
            guard case .page(.songs, _, _) = request, server.holder != other else { return }
            server.holder = other
            store.update(account: other)
        }

        await open(store)

        #expect(try repository.copy(of: account.storageKey).records == CatalogRecords())
        #expect(try repository.copy(of: account.storageKey).libraries.map(\.songs.read) == [0])
        #expect(try repository.copy(of: other.storageKey).records.songs.count == 3)
        #expect(store.state.account == other)
        #expect(store.state.failure == nil)
    }

    /// La session se ferme pendant une page que le serveur rend quand même :
    /// elle ne s'écrit pas non plus.
    @Test func signingOutDuringAPageDropsIt() async throws {
        server.fill("lib", songs: 3)
        let store = makeStore()
        server.onRequest = { if case .page(.songs, _, _) = $0 { store.update(account: nil) } }

        await open(store)

        #expect(try copy().libraries.map(\.songs.read) == [0])
        #expect(store.state == CatalogCopyState())
    }

    /// Effacé pendant une page, le compte ne reçoit plus rien.
    @Test func erasedAccountReceivesNothing() async throws {
        server.fill("lib", songs: 3)
        server.onRequest = { [repository, account] request in
            if case .page(.songs, _, _) = request { try repository.erase(account.storageKey) }
        }
        let store = makeStore()

        await open(store)

        #expect(try repository.libraries(of: account.storageKey).isEmpty)
        #expect(repository.surveyCount == 0)
        #expect(store.state.failure == nil)
    }

    /// Une déconnexion garde la copie pour le retour du compte (C1), et cesse
    /// de suivre le réseau.
    @Test func signingOutKeepsTheCopy() async throws {
        server.fill("lib", songs: 3)
        let network = ManualNetworkLink(.free)
        let store = makeStore(network: network)
        await open(store)

        store.update(account: nil)
        await settle(store)
        #expect(store.state == CatalogCopyState())
        #expect(!network.isStarted)
        #expect(try copy().records.songs.count == 3)

        server.clearRequests()
        await open(store)
        #expect(server.requests == [.libraries])
    }

    /// Les réveils reçus pendant une tournée se fondent en une seule suivante.
    @Test func wakesDuringARoundMergeIntoOne() async throws {
        await open(makeStore())
        server.clearRequests()
        let store = makeStore()
        var woken = false
        server.onRequest = { _ in
            guard !woken else { return }
            woken = true
            store.retry()
            store.retry()
        }

        await open(store)

        #expect(server.requests == [.libraries, .libraries])
    }

    /// Ouvrir la Bibliothèque ne relève qu'après quinze minutes (U14).
    @Test func openingTheLibraryIsFreshForFifteenMinutes() async throws {
        var now = Duration.zero
        let store = makeStore(now: { now })
        await open(store)
        server.clearRequests()

        now = .seconds(15 * 60)
        store.libraryOpened()
        await settle(store)
        #expect(server.requests.isEmpty)

        now = .seconds(15 * 60 + 1)
        store.libraryOpened()
        await settle(store)
        #expect(server.requests == [.libraries])
    }

    /// Sans session, aucun geste n'appelle le serveur.
    @Test func nothingLeavesWithoutASession() async throws {
        let store = makeStore()

        store.update(account: nil)
        store.libraryOpened()
        comeBack(store)
        store.retry()
        await settle(store)

        #expect(server.requests.isEmpty)
        #expect(store.state == CatalogCopyState())
    }

    // MARK: - Fixtures

    private func makeStore(
        network: ManualNetworkLink? = nil,
        now: @escaping () -> Duration = { .zero },
    ) -> CatalogCopyStore {
        let network = network ?? ManualNetworkLink()
        server.network = network
        return CatalogCopyStore(
            source: server,
            repository: repository,
            network: network,
            now: now,
        )
    }

    private func open(_ store: CatalogCopyStore) async {
        store.update(account: account)
        await settle(store)
    }

    /// Un aller-retour par l'arrière-plan.
    private func comeBack(_ store: CatalogCopyStore) {
        store.enteredBackground()
        store.returnedToForeground()
    }

    private func settle(_ store: CatalogCopyStore) async {
        while let task = store.roundTask { await task.value }
    }

    private func copy() throws -> CatalogCopy { try repository.copy(of: account.storageKey) }
}
