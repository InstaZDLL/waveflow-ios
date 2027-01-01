import AVFoundation
import Foundation
import Testing
import UIKit
@testable import WaveFlow

/// Ce que `PlaybackController` fait d'une file du serveur : un ticket par
/// morceau chargé et aucun à la construction, une seule source à la fois, et
/// la file d'un compte parti qui finit son morceau puis se vide.
///
/// Mac seulement (AVFoundation) : exclu du harnais Linux. Les tickets viennent
/// d'`InMemoryCatalogSource`, sur l'origine du compte. Aucun item ne touche
/// le réseau : le lecteur reçoit une fabrique d'items qui donne à l'URL d'un
/// ticket un schéma à elle, servi par un chargeur de ressources qui ne répond
/// pas tant que le test court ([NeverLoading], un par test, lâché à sa fin)
/// — l'item reste en chargement, sans jouer ni échouer. Un test qui veut un échec à un instant choisi prend
/// [FailingOnDemand] ; celui qui veut seulement un échec, une origine
/// `file://` : l'URL du ticket y désigne un fichier absent, que la fabrique
/// passe tel quel, et l'item échoue.
///
/// En série, comme `PlaybackEndTests` : la notification de fin de morceau est
/// commune à tous les lecteurs.
@Suite(.serialized, .timeLimit(.minutes(1)))
final class RemotePlaybackTests {

    /// Les demandes des items du test, lâchées à sa fin ([NeverLoading]).
    private let loading = NeverLoading()

    deinit { loading.release() }

    private typealias Fixture = RemoteCatalogFixture

    private static let account = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")
    private static let other = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "bea")

    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
    private let album = Fixture.detail(Fixture.album("a"), songs: 3)

    private func makeSource(holder: CatalogAccount = RemotePlaybackTests.account) -> InMemoryCatalogSource {
        InMemoryCatalogSource(albums: [album], holder: holder, now: clock.read)
    }

    /// Un lecteur dont le compte connecté est `account`, comme `RootView` le
    /// lui dit.
    private func makePlayer(
        _ source: InMemoryCatalogSource,
        account: CatalogAccount = RemotePlaybackTests.account,
        artwork: (any ServerArtworkSource)? = nil,
        engine: AVPlayer = AVPlayer(),
        items: ((URL) -> AVPlayerItem)? = nil,
    ) -> PlaybackController {
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
            artwork: artwork,
            player: engine,
            makeItem: items ?? Self.makeItem(holdingWith: loading),
        )
        player.serverAccountChanged(to: account)
        return player
    }

    /// Un fichier — absent : l'item échoue — tel quel ; toute autre URL
    /// servie par [NeverLoading], qui laisse l'item en chargement.
    private nonisolated static func makeItem(holdingWith loading: NeverLoading) -> (URL) -> AVPlayerItem {
        { url in url.isFileURL ? AVPlayerItem(url: url) : loading.item(for: url) }
    }

    /// Le ticket en route, attendu comme `AVPlayer` attendrait sa réponse.
    private func settle(_ player: PlaybackController) async {
        await player.resolving?.value
    }

    /// Attend que [condition] devienne vraie, sans horloge à elle : sous la
    /// charge de la suite entière, AVFoundation livre l'état d'un item bien
    /// après les quelques secondes qu'une borne locale lui laissait (5,3 s
    /// sur la CI). La limite de temps de la suite annule le test ; l'attente,
    /// qui l'écoute, en fait un échec nommé, pas un retour qui laisserait les
    /// assertions suivantes juger un état qu'on n'a pas atteint.
    private func waitUntil(
        sourceLocation: SourceLocation = #_sourceLocation,
        _ condition: () -> Bool,
    ) async throws {
        while !condition() {
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                Issue.record("Condition jamais atteinte.", sourceLocation: sourceLocation)
                throw error
            }
        }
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
    /// de départ des tests d'échéance. L'item charge encore, et ne fera rien
    /// d'autre ([NeverLoading]) : c'est bien une pause que l'appui demande.
    private func pausedOnFirstTrack(_ source: InMemoryCatalogSource) async -> PlaybackController {
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        #expect(player.currentItem?.status == .unknown)
        #expect(player.isPlaying)
        player.togglePlayPause()
        #expect(!player.isPlaying)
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

    /// Un saut direct encore en vol, puis un saut différé en pause : la
    /// reprise part de la seconde cible. L'achèvement du premier — abandonné
    /// quand l'item est retiré — ne repose pas la sienne.
    ///
    /// Un vrai son, servi pour chaque ticket : sur un item qui charge encore
    /// ([NeverLoading]), le saut s'achève aussitôt, sans rester en vol
    /// (mesuré), et le défaut ne se montrerait pas.
    @Test func resumesFromTheDeferredSeekAfterADirectOneInFlight() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RemotePlaybackTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let silence = folder.appendingPathComponent("silence.m4a")
        try Self.writeSilence(to: silence, seconds: 60)

        let source = makeSource()
        let player = makePlayer(source, items: { _ in AVPlayerItem(url: silence) })
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        player.togglePlayPause()
        try await waitUntil { player.currentItem?.status == .readyToPlay }

        player.seek(to: 10)
        // En vol : sa cible n'est pas encore posée.
        #expect(player.position != 10)
        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)
        // Une fenêtre d'observation, pas une synchronisation : aucune
        // barrière ne signale l'achèvement d'un saut d'`AVPlayer`, et le bon
        // résultat est justement que rien ne change. Le test couvre un
        // achèvement livré dans ces 300 ms — c'est le cas mesuré : le retrait
        // de la garde le fait tomber. Il ne couvre pas un rappel plus tardif,
        // qui reposerait l'ancienne cible après l'assertion.
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.position == 42)

        // La reprise recharge au saut différé ; la pause, posée pendant que
        // le ticket est en route, fait poser l'item neuf et son saut sans
        // jamais le lancer : sa position ne bouge que par le saut. 42 ne peut
        // donc venir que de lui — un saut perdu laisse l'item à 0, l'ancienne
        // cible à 10. L'attente n'a pas de borne, la charge de la suite
        // pouvant retarder la préparation de l'item.
        player.togglePlayPause()
        player.togglePlayPause()
        await settle(player)
        #expect(!player.isPlaying)
        let item = try #require(player.currentItem)
        try await waitUntil { item.status == .readyToPlay && abs(item.currentTime().seconds - 42) < 0.5 }
    }

    /// En lecture, le même saut redemande aussitôt, et recharge.
    @Test func reloadsAtTheTargetOnASeekWithAStaleTicketWhilePlaying() async {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        let first = player.currentItem

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)
        #expect(player.resolving != nil)
        await settle(player)

        #expect(source.calls.count == 2)
        #expect(player.currentItem != nil)
        #expect(player.currentItem !== first)
        #expect(player.position == 42)
        #expect(player.currentItem?.currentTime().seconds == 42)
    }

    /// Le même saut quand `AVPlayer` s'est arrêté de lui-même, sans pause : le
    /// ticket périmé l'a coupé, et l'écran le montre déjà. Il redemande et
    /// relance, au lieu de laisser la musique arrêtée.
    @Test func reloadsOnASeekWithAStaleTicketAfterAnUnaskedStop() async throws {
        let source = makeSource()
        let sound = ScriptedPlayer()
        // Prêt : à l'arrêt, un item qui se charge encore compte comme un
        // enchaînement, et l'écran montrerait toujours la lecture.
        let player = makePlayer(source, engine: sound) { [loading] url in
            loading.scriptedItem(for: url, status: .readyToPlay)
        }
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        sound.soundStarts()
        try await waitUntil { player.isPlaying }
        sound.stops()
        try await waitUntil { !player.isPlaying }

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)
        await settle(player)

        #expect(source.calls.count == 2)
        #expect(player.currentItem != nil)
        #expect(player.position == 42)
        #expect(sound.launches == 2)
    }

    /// La reprise après un saut en pause qui a laissé l'item périmé redemande
    /// un ticket, et repart de la cible du saut.
    @Test func resumesAtTheTargetAfterASeekThatDroppedTheStaleItem() async {
        let source = makeSource()
        let player = await pausedOnFirstTrack(source)
        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)

        player.togglePlayPause()
        #expect(player.isPlaying)
        await settle(player)

        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-1")])
        #expect(player.currentItem != nil)
        #expect(player.position == 42)
        #expect(player.currentItem?.currentTime().seconds == 42)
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
        try await waitUntil {
            source.calls.count == 2 && player.currentItem?.status == .failed && !player.isPlaying
        }

        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-1")])
        // Le second échec est là ; une relance de plus suivrait sa
        // notification.
        try await Task.sleep(for: .milliseconds(500))
        #expect(source.calls.count == 2)
    }

    /// La relance d'un item en échec suit l'intention, pas l'écran : `AVPlayer`
    /// s'est arrêté sur l'échec, et l'écran le montre déjà, avant que l'item
    /// ne le dise. En lecture, le ticket neuf relance ; après une pause, il se
    /// charge sans rien lancer.
    @Test(arguments: [false, true])
    func retryFollowsTheIntentNotTheScreen(paused: Bool) async throws {
        let sound = ScriptedPlayer()
        let source = makeSource()
        var heard: ScriptedItem?
        let player = makePlayer(source, engine: sound) { [loading] url in
            guard heard == nil else { return loading.item(for: url) }
            let item = loading.scriptedItem(for: url, status: .readyToPlay)
            heard = item
            return item
        }
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        sound.soundStarts()
        try await waitUntil { player.isPlaying }
        if paused { player.togglePlayPause() } else { sound.stops() }
        try await waitUntil { !player.isPlaying }
        #expect(sound.launches == 1)

        heard?.fails()
        try await waitUntil { source.calls.count == 2 }
        await settle(player)

        #expect(player.currentItem != nil)
        #expect(sound.launches == (paused ? 1 : 2))
    }

    // MARK: - Chargeur qui retient

    /// Une demande lâchée rend son fil à AVFoundation : quarante items
    /// retenus puis lâchés l'un après l'autre — plus que n'en tient le
    /// réservoir — laissent encore un fichier absent échouer. Sans
    /// `release()`, ils le remplissaient : l'échec n'arrivait plus, et la
    /// CI, où les suites tournent en parallèle, attendait jusqu'à la limite.
    @Test func releasedHoldsLeaveOtherItemsLoading() async throws {
        for index in 0..<40 {
            let held = NeverLoading()
            let item = held.item(for: URL(string: "https://example.com/retenu-\(index)")!)
            let player = AVPlayer(playerItem: item)
            try await waitUntil { held.heldCount > 0 }
            held.release()
            player.replaceCurrentItem(with: nil)
        }

        let missing = AVPlayerItem(url: URL(fileURLWithPath: "/RemotePlaybackTests-\(UUID().uuidString).m4a"))
        let player = AVPlayer(playerItem: missing)
        try await waitUntil { missing.status == .failed }
        player.replaceCurrentItem(with: nil)
    }

    // MARK: - Pochette de l'écran verrouillé

    /// Une pochette déjà sur disque est posée avec le reste, sans attendre.
    @Test func showsACachedArtworkOfARemoteTrackAtOnce() async throws {
        let artwork = HeldArtwork(holder: Self.account)
        let file = try Self.imageFile()
        artwork.cached["h1"] = file
        let player = makePlayer(makeSource(), artwork: artwork)

        player.play([Fixture.song("a-1", artworkHash: "h1")], startIndex: 0, account: Self.account)

        #expect(player.nowPlayingArtwork == file)
        #expect(artwork.asked.isEmpty)
    }

    /// Une pochette arrivée après un « suivant » ne couvre pas le morceau
    /// d'après : seule la sienne s'y pose.
    @Test func dropsTheArtworkOfATrackLeftBehind() async throws {
        let artwork = HeldArtwork(holder: Self.account)
        let first = try Self.imageFile()
        let second = try Self.imageFile()
        let player = makePlayer(makeSource(), artwork: artwork)
        let songs = [Fixture.song("a-1", artworkHash: "h1"), Fixture.song("a-2", artworkHash: "h2")]

        player.play(songs, startIndex: 0, account: Self.account)
        let firstLoad = player.artworkLoad
        player.skipNext()
        try await waitUntil { artwork.asked.count == 2 }
        #expect(Set(artwork.asked) == ["h1", "h2"])
        #expect(player.nowPlayingArtwork == nil)

        artwork.release("h2", with: second)
        try await waitUntil { player.nowPlayingArtwork == second }
        // Le chargeur d'ici ignore l'annulation : la garde testée est celle
        // du morceau courant, pas le contrat du vrai.
        artwork.release("h1", with: first)
        await firstLoad?.value
        #expect(player.nowPlayingArtwork == second)
    }

    /// Le compte de la file quitté, son morceau finit sans pochette à l'écran
    /// verrouillé, comme dans l'app.
    @Test func dropsTheArtworkWhenTheAccountOfTheQueueIsLeft() async throws {
        let artwork = HeldArtwork(holder: Self.account)
        let file = try Self.imageFile()
        artwork.cached["h1"] = file
        let player = makePlayer(makeSource(), artwork: artwork)
        player.play([Fixture.song("a-1", artworkHash: "h1")], startIndex: 0, account: Self.account)
        await settle(player)
        #expect(player.nowPlayingArtwork == file)

        player.serverAccountChanged(to: nil)

        #expect(player.currentTrack?.remoteTrack?.song.id == "a-1")
        #expect(player.nowPlayingArtwork == nil)
    }

    /// Le compte change entre la création du chargement et son départ : la
    /// tâche ne demande rien sous le nouveau compte.
    @Test func asksNoArtworkOnceTheAccountChangedBeforeTheLoadStarts() async {
        let artwork = HeldArtwork(holder: Self.account)
        // Une demande partie rend la main tout de suite : la tâche finit, et
        // l'attente ci-dessous aussi, que la garde soit là ou non.
        artwork.answersAtOnce = true
        let player = makePlayer(makeSource(), artwork: artwork)

        // Rien ne cède le main actor entre ces trois lignes : la tâche du
        // chargement est créée par `play`, et ne démarre qu'au premier
        // `await`, une fois le compte changé.
        player.play([Fixture.song("a-1", artworkHash: "h1")], startIndex: 0, account: Self.account)
        let load = player.artworkLoad
        player.serverAccountChanged(to: Self.other)

        #expect(load != nil)
        await load?.value
        #expect(artwork.asked.isEmpty)
    }

    /// La connexion a changé, mais `RootView` ne l'a pas encore dit au
    /// lecteur : la pochette du morceau qu'on lance ne part pas chez le
    /// nouveau titulaire.
    @Test func asksNoArtworkOfTheQueueFromANewHolderNotYetAnnounced() async {
        let artwork = HeldArtwork(holder: Self.account)
        artwork.answersAtOnce = true
        let player = makePlayer(makeSource(), artwork: artwork)

        artwork.holder = Self.other
        player.play([Fixture.song("a-1", artworkHash: "h1")], startIndex: 0, account: Self.account)
        let load = player.artworkLoad

        #expect(load != nil)
        await load?.value
        #expect(artwork.asked.isEmpty)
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
        let loading = FailingOnDemand()
        let source = makeSource()
        let player = makePlayer(source, items: loading.item(for:))
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)

        // L'item charge encore : le départ du compte le laisse finir.
        player.serverAccountChanged(to: Self.other)
        #expect(player.currentItem != nil)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-1")

        loading.fail()
        try await waitUntil { player.currentTrack == nil }
        #expect(player.resolving == nil)
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    /// Revenu au compte de la file avant la fin du morceau, la file reste
    /// orpheline : le morceau va au bout — ou « suivant » l'interrompt —, puis
    /// elle se vide, sans demander le ticket du suivant.
    @Test(arguments: [true, false])
    func staysOrphanedWhenTheAccountComesBack(naturalEnd: Bool) async throws {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)

        player.serverAccountChanged(to: nil)
        player.serverAccountChanged(to: Self.account)
        #expect(player.currentTrack?.remoteTrack?.song.id == "a-1")

        if naturalEnd {
            NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        } else {
            player.skipNext()
        }
        try await waitUntil { player.currentTrack == nil }
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    /// Une file orpheline dont le ticket est entré dans sa marge ne le
    /// renouvelle pas — ni revenue au compte de la file, ni sans lui — : la
    /// reprise rejoue l'item qu'elle a, et le morceau va au bout.
    @Test(arguments: [true, false])
    func resumesAnOrphanedTrackWithItsItemOnceItsTicketIsDue(accountComesBack: Bool) async {
        let source = makeSource()
        let player = await pausedOnFirstTrack(source)
        let item = player.currentItem
        player.serverAccountChanged(to: nil)
        if accountComesBack { player.serverAccountChanged(to: Self.account) }

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.togglePlayPause()

        #expect(player.currentTrack?.remoteTrack?.song.id == "a-1")
        #expect(player.currentItem === item)
        #expect(player.resolving == nil)
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    /// De même, un saut dans une file orpheline se fait dans son item.
    @Test func seeksWithinTheItemOfAnOrphanedTrackOnceItsTicketIsDue() async {
        let source = makeSource()
        let player = await pausedOnFirstTrack(source)
        let item = player.currentItem
        player.serverAccountChanged(to: nil)

        clock.set(Date(timeIntervalSince1970: 1_000 + 3600))
        player.seek(to: 42)

        #expect(player.currentItem === item)
        #expect(player.resolving == nil)
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    /// Un nouveau lancement n'hérite pas du compte quitté par la file d'avant :
    /// la nouvelle passe au suivant comme toute file.
    @Test func startsAFreshQueueAfterAnOrphanedOne() async {
        let source = makeSource()
        let player = makePlayer(source)
        player.play(album.songs, startIndex: 0, account: Self.account)
        await settle(player)
        player.serverAccountChanged(to: nil)
        player.serverAccountChanged(to: Self.account)

        player.play(album.songs, startIndex: 1, account: Self.account)
        await settle(player)
        player.skipNext()
        await settle(player)

        #expect(player.currentTrack?.remoteTrack?.song.id == "a-3")
        #expect(source.calls.last == .streamTicket(trackID: "a-3"))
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

/// Un chargeur de ressources qui garde chaque demande sans y répondre tant
/// que le test court : l'item reste en chargement, sans réseau ni échec. Le
/// schéma est à lui — AVFoundation ne consulte le délégué que pour un schéma
/// qu'il ne sait pas servir.
///
/// Une demande sans réponse tient un fil d'AVFoundation, bloqué dans
/// l'ouverture du flux de l'asset, et le garde après la fin du test, l'item
/// libéré compris. Ces fils viennent d'un réservoir borné du processus
/// (mesuré : 20 demandes retenues laissent un fichier absent échouer, 60 non
/// — 32 fils bloqués relevés pendant un blocage) : plein, plus aucun asset ne
/// se charge, et un test qui attend l'échec d'un item ne le voit jamais.
/// D'où un chargeur par test, que la suite lâche à sa fin (`release()`) :
/// chaque demande gardée échoue, et son fil revient. Les suites tournent en
/// parallèle en CI ; en série, elles auraient fini par l'atteindre aussi.
nonisolated final class NeverLoading: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {

    // Le délégué est appelé sur sa file, la suite le lâche depuis son
    // `deinit` : l'état passe sous un verrou.
    private let lock = NSLock()
    private var held: [AVAssetResourceLoadingRequest] = []
    private var released = false
    private let queue = DispatchQueue(label: "RemotePlaybackTests.NeverLoading")

    /// Les demandes gardées sans réponse.
    var heldCount: Int { lock.withLock { held.count } }

    /// Le délégué d'un `AVAssetResourceLoader` est faible : la suite garde
    /// celui-ci jusqu'à la fin du test.
    func item(for url: URL) -> AVPlayerItem { AVPlayerItem(asset: asset(for: url)) }

    /// Le même item, dont le test tient l'état : l'URL d'un ticket n'est
    /// jamais demandée au réseau.
    func scriptedItem(for url: URL, status: AVPlayerItem.Status) -> ScriptedItem {
        ScriptedItem(asset: asset(for: url), status: status)
    }

    private func asset(for url: URL) -> AVURLAsset {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = "waveflow-test-hold"
        let asset = AVURLAsset(url: parts.url!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return asset
    }

    /// Fait échouer chaque demande gardée, et celles qui arriveraient encore :
    /// leurs fils reviennent au réservoir.
    func release() {
        let pending = lock.withLock {
            released = true
            defer { held = [] }
            return held
        }
        queue.async { pending.forEach { $0.finishLoading(with: Self.error) } }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest,
    ) -> Bool {
        let late = lock.withLock {
            if !released { held.append(loadingRequest) }
            return released
        }
        if late { loadingRequest.finishLoading(with: Self.error) }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        lock.withLock { held.removeAll { $0 === loadingRequest } }
    }

    private static let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
}

/// Un chargeur de ressources qui garde chaque demande, comme [NeverLoading],
/// jusqu'à ce que le test le fasse échouer : l'item passe alors en échec à
/// l'instant choisi, et non au gré du système.
private nonisolated final class FailingOnDemand: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {

    // Le délégué est appelé sur sa file, le test sur le main actor : l'état
    // passe sous un verrou.
    private let lock = NSLock()
    private var held: [AVAssetResourceLoadingRequest] = []
    private var failed = false
    private let queue = DispatchQueue(label: "RemotePlaybackTests.FailingOnDemand")

    /// Le délégué d'un `AVAssetResourceLoader` est faible : le test garde
    /// celui-ci jusqu'au bout.
    func item(for url: URL) -> AVPlayerItem {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        parts.scheme = "waveflow-test-fail"
        let asset = AVURLAsset(url: parts.url!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        return AVPlayerItem(asset: asset)
    }

    /// Fait échouer les demandes gardées, et toutes celles qui suivront.
    func fail() {
        let pending = lock.withLock {
            failed = true
            defer { held = [] }
            return held
        }
        queue.async { pending.forEach { $0.finishLoading(with: Self.error) } }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest,
    ) -> Bool {
        let failsNow = lock.withLock {
            if !failed { held.append(loadingRequest) }
            return failed
        }
        if failsNow { loadingRequest.finishLoading(with: Self.error) }
        return true
    }

    private static let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotOpenFile)
}

/// Un chargeur de pochettes qui garde chaque demande jusqu'à ce que le test
/// la libère, et rend un fichier même à une tâche annulée — plus permissif
/// que le vrai, exprès : ce que le lecteur garde, il le garde de lui-même.
private final class HeldArtwork: ServerArtworkSource {

    /// Le titulaire du chargeur. Comme le vrai, une demande attendue sous un
    /// autre compte ne part pas : elle n'entre pas dans [asked].
    var holder: CatalogAccount?

    init(holder: CatalogAccount?) {
        self.holder = holder
    }

    var cached: [String: URL] = [:]
    /// Rendre `nil` aussitôt au lieu de garder la demande.
    var answersAtOnce = false
    private(set) var asked: [String] = []
    private var waiting: [String: CheckedContinuation<URL?, Never>] = [:]

    var scope: ArtworkScope? { nil }

    func cachedFile(for hash: String?) -> URL? { hash.flatMap { cached[$0] } }

    func file(for hash: String?, expecting account: CatalogAccount?) async -> URL? {
        guard let hash else { return nil }
        if let account, account != holder { return nil }
        asked.append(hash)
        if answersAtOnce { return nil }
        return await withCheckedContinuation { waiting[hash] = $0 }
    }

    func release(_ hash: String, with file: URL?) {
        waiting.removeValue(forKey: hash)?.resume(returning: file)
    }
}

extension RemotePlaybackTests {

    /// Du silence encodé en AAC, comme `LibraryScannerTests` le fabrique : un
    /// fichier que le lecteur joue vraiment.
    fileprivate static func writeSilence(to url: URL, seconds: Double) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
        ])
        let format = file.processingFormat
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
    }

    /// Une petite image sur disque, comme celles qu'écrit le chargeur.
    fileprivate static func imageFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "RemotePlaybackTests-\(UUID().uuidString).png")
        let data = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        try data.write(to: url)
        return url
    }
}
