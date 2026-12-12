import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce que `PlaybackController` fait d'une file du serveur : un ticket par
/// morceau chargé et aucun à la construction, une seule source à la fois, et
/// la file d'un compte parti qui finit son morceau puis se vide.
///
/// Mac seulement (AVFoundation) : exclu du harnais Linux. Les tickets viennent
/// d'`InMemoryCatalogSource`, sur l'origine du compte : TEST-NET-1
/// (`192.0.2.1`, RFC 5737), où aucune machine ne répond. Sur une machine en
/// ligne, l'item reste donc en chargement le temps d'un test, sans jouer ni
/// échouer. **Ces tests dépendent donc du réseau** : hors ligne, le système
/// peut faire échouer l'item aussitôt (`NSURLErrorNotConnectedToInternet`),
/// et ceux qui supposent un item en chargement (la pause sur le premier
/// morceau, la fin d'une file orpheline) liraient un autre état. Un item qui
/// ne répond jamais, sans réseau, demanderait au contrôleur un
/// `AVURLAsset` muni d'un `AVAssetResourceLoaderDelegate` : il fabrique ses
/// items lui-même, et ce n'est pas fait. Seuls les tests qui veulent un
/// échec s'en passent, sur une origine `file://` : l'URL du ticket y désigne
/// un fichier absent, et l'item échoue sans réseau.
///
/// En série, comme `PlaybackEndTests` : la notification de fin de morceau est
/// commune à tous les lecteurs.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct RemotePlaybackTests {

    private typealias Fixture = RemoteCatalogFixture

    private static let account = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")
    private static let other = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "bea")

    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
    private let album = Fixture.detail(Fixture.album("a"), songs: 3)

    private func makeSource(holder: CatalogAccount = Self.account) -> InMemoryCatalogSource {
        InMemoryCatalogSource(albums: [album], holder: holder, now: clock.read)
    }

    /// Un lecteur dont le compte connecté est `account`, comme `RootView` le
    /// lui dit.
    private func makePlayer(_ source: InMemoryCatalogSource, account: CatalogAccount = Self.account) -> PlaybackController {
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
        )
        player.serverAccountChanged(to: account)
        return player
    }

    /// Le ticket en route, attendu comme `AVPlayer` attendrait sa réponse.
    private func settle(_ player: PlaybackController) async {
        await player.resolving?.value
    }

    /// Attend que [condition] devienne vraie, [seconds] au plus ; au-delà,
    /// l'attente est un échec nommé, pas un retour qui laisserait les
    /// assertions suivantes juger un état qu'on n'a pas atteint.
    private func waitUntil(
        seconds: Double = 2,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool,
    ) async throws {
        for _ in 0..<Int(seconds * 20) where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
        if !condition() { Issue.record("Condition jamais atteinte.", sourceLocation: sourceLocation) }
    }

    private func local(_ id: String) -> Song {
        Song(
            id: id, url: URL(fileURLWithPath: "/nulle-part/\(id)"), title: id, artist: nil, artistId: "artist:",
            album: nil, albumId: "album:|", collectionArtist: nil, duration: 1,
            artworkURL: nil, addedAt: nil,
        )
    }

    // MARK: - Tickets

    /// Seul le morceau de départ demande un ticket : ceux de la suite se
    /// périmeraient avant d'être atteints. Pendant l'attente, l'écran montre
    /// la lecture demandée, et le morceau n'est pas un `Song`.
    @Test func asksOnlyTheStartingTrackForATicket() async {
        let source = makeSource()
        source.hold()
        let player = makePlayer(source)

        player.play(album.songs, startIndex: 1, account: Self.account)
        await source.callReceived()

        #expect(source.calls == [.streamTicket(trackID: "a-2")])
        #expect(player.isPlaying)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.currentSong == nil)
        #expect(player.currentItem == nil)

        source.releaseHeld()
        await settle(player)

        #expect(player.currentItem != nil)
        #expect(source.calls.count == 1)
    }

    /// Le suivant demande le sien à son chargement, pas avant.
    @Test func asksTheNextTrackForATicketWhenItLoads() async {
        let source = makeSource()
        let player = makePlayer(source)

        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        player.skipNext()
        await settle(player)

        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-2")])
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
    }

    /// Lancé, puis mis en pause, le morceau a un item et un ticket : le point
    /// de départ des tests d'échéance.
    private func pausedOnFirstTrack(_ source: InMemoryCatalogSource) async -> PlaybackController {
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        player.togglePlayPause()
        return player
    }

    /// Un ticket périmé ne sert pas à reprendre : la reprise en redemande un.
    @Test func asksForAFreshTicketBeforeResumingWithAStaleOne() async {
        let source = makeSource()
        let player = await pausedOnFirstTrack(source)

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.togglePlayPause()
        await settle(player)

        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-1")])
        #expect(player.currentItem != nil)
    }

    /// Encore valable, il resert : la reprise ne demande rien.
    @Test func resumesWithAValidTicketWithoutAsking() async {
        let source = makeSource()
        let player = await pausedOnFirstTrack(source)

        player.togglePlayPause()

        #expect(player.resolving == nil)
        #expect(source.calls.count == 1)
    }

    /// Un saut en pause sur un ticket périmé ne demande rien : l'item est
    /// laissé — il ne demanderait plus que des 404 —, et la reprise
    /// redemandera.
    @Test func dropsTheStaleItemOnASeekWhilePaused() async {
        let source = makeSource()
        let player = await pausedOnFirstTrack(source)

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)

        #expect(source.calls.count == 1)
        #expect(player.currentItem == nil)
        #expect(player.position == 42)
    }

    /// En lecture, le même saut redemande aussitôt, et recharge.
    @Test func reloadsAtTheTargetOnASeekWithAStaleTicketWhilePlaying() async {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)
        #expect(player.resolving != nil)
        await settle(player)

        #expect(source.calls.count == 2)
        #expect(player.currentItem != nil)
    }

    /// Mis en pause pendant que le ticket arrive : l'item arrive, et ne joue
    /// pas.
    @Test func keepsAPauseRequestedWhileTheTicketIsOnItsWay() async {
        let source = makeSource()
        source.hold()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await source.callReceived()

        player.togglePlayPause()
        #expect(!player.isPlaying)
        source.releaseHeld()
        await settle(player)

        #expect(player.currentItem != nil)
        #expect(!player.isPlaying)
    }

    /// Un ticket refusé laisse le morceau illisible, comme un fichier local
    /// absent : à l'arrêt, la file en place.
    @Test func showsATrackWhoseTicketIsRefusedAsStopped() async {
        let source = makeSource()
        source.failure = ServerError.notFound
        let player = makePlayer(source)

        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)

        #expect(!player.isPlaying)
        #expect(player.currentItem == nil)
        #expect(player.queue.count == 3)
    }

    /// Un item en échec est réessayé **une** fois avec un ticket neuf : un
    /// original illisible échouerait sans fin.
    @Test func retriesAFailedItemOnceWithAFreshTicket() async throws {
        let unreachable = CatalogAccount(
            server: URL(fileURLWithPath: "/RemotePlaybackTests-\(UUID().uuidString)"),
            username: "ana",
        )
        let source = makeSource(holder: unreachable)
        let player = makePlayer(source, account: unreachable)

        player.play(album.songs, startIndex: 0, account: unreachable)
        try await waitUntil(seconds: 5) {
            source.calls.count == 2 && player.currentItem?.status == .failed && !player.isPlaying
        }

        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-1")])
        // Le second échec est là ; une relance de plus suivrait sa
        // notification.
        try await Task.sleep(for: .milliseconds(500))
        #expect(source.calls.count == 2)
    }

    // MARK: - Une source à la fois

    /// Lancer l'appareil remplace la file du serveur, ticket en route compris.
    @Test func replacesARemoteQueueWithALocalOne() async {
        let source = makeSource()
        source.hold()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await source.callReceived()

        player.play([local("x.m4a"), local("y.m4a")], startIndex: 0)

        #expect(player.queue.allSatisfy { $0.localSong != nil })
        #expect(player.currentSong?.id == "x.m4a")
        #expect(player.resolving == nil)
    }

    /// Et l'inverse : rien de l'appareil ne reste dans une file du serveur.
    @Test func replacesALocalQueueWithARemoteOne() async {
        let source = makeSource()
        let player = makePlayer(source)
        player.play([local("x.m4a")], startIndex: 0)

        player.play(album.songs, startIndex: 0, account: Self.account)

        #expect(player.queue.count == 3)
        #expect(player.queue.allSatisfy { $0.remoteTrack != nil })
        #expect(player.currentSong == nil)
    }

    /// Une page lue sous un compte qui n'est plus celui de la connexion ne
    /// lance rien.
    @Test func ignoresTracksReadUnderAnotherAccount() {
        let source = makeSource()
        let player = makePlayer(source)

        player.play(album.songs, startIndex: 0, account: Self.other)
        player.playShuffled(album.songs, account: Self.other)

        #expect(player.currentTrack == nil)
        #expect(source.calls.isEmpty)
    }

    // MARK: - Compte parti

    /// Sans item qui puisse aller au bout, la file se vide tout de suite.
    @Test func clearsAQueueStillWaitingForItsTicketWhenTheAccountChanges() async {
        let source = makeSource()
        source.hold()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await source.callReceived()

        player.serverAccountChanged(to: Self.other)

        #expect(player.currentTrack == nil)
        #expect(player.queue.isEmpty)
        #expect(player.resolving == nil)
        #expect(!player.isPlaying)
    }

    /// Le morceau en cours va au bout — son ticket est scellé —, puis la file
    /// se vide, sans demander le ticket du suivant.
    @Test func letsTheCurrentTrackFinishThenClears() async throws {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)

        player.serverAccountChanged(to: nil)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-1")

        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.currentTrack == nil }

        #expect(player.currentTrack == nil)
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    /// Un morceau qui échoue après le départ du compte ne finira pas : la file
    /// se vide, sans relance sous le compte quitté.
    @Test func clearsWhenTheOrphanedTrackFails() async throws {
        let unreachable = CatalogAccount(
            server: URL(fileURLWithPath: "/RemotePlaybackTests-\(UUID().uuidString)"),
            username: "ana",
        )
        let source = makeSource(holder: unreachable)
        let player = makePlayer(source, account: unreachable)
        player.play(album.songs, startIndex: 0, account: unreachable)
        await settle(player)

        // L'item vient d'être posé : il charge encore, la file attend sa fin.
        // S'il avait déjà échoué, sa relance (sous le compte encore connecté)
        // serait en route, et le changement viderait la file aussitôt : rien
        // ne s'y juge à l'ordre d'arrivée, seulement à ce qui suit le départ.
        player.serverAccountChanged(to: Self.other)
        let asked = source.calls.count

        try await waitUntil(seconds: 5) { player.currentTrack == nil }
        try await waitUntil { player.resolving == nil }
        #expect(source.calls.count == asked)
    }

    /// « Suivant » ou « précédent » sur une file orpheline la vident aussitôt.
    @Test(arguments: [true, false])
    func clearsAnOrphanedQueueOnASkip(forward: Bool) async {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 1, account: Self.account)
        await settle(player)
        player.serverAccountChanged(to: Self.other)

        if forward { player.skipNext() } else { player.skipPrevious() }

        #expect(player.currentTrack == nil)
        #expect(source.calls == [.streamTicket(trackID: "a-2")])
    }

    /// La connexion a changé avant que `RootView` ne le dise au lecteur : le
    /// ticket suivant ne part pas sous le nouveau compte, et la file se vide.
    @Test func clearsWhenTheConnectionLeftBeforeTheLoad() async {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)

        source.holder = Self.other
        player.skipNext()
        await settle(player)

        #expect(player.currentTrack == nil)
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }
}
