import AVFoundation
import Foundation
import Testing
import UIKit
@testable import WaveFlow

/// Ce que `PlaybackController` fait des signets d'une file du serveur (D29) :
/// la reprise au démarrage par le seul chemin des sauts, l'écriture à la
/// pause, au changement de piste, à l'arrêt et à la fin de l'application,
/// l'effacement au terme de la piste, et « Depuis le début ».
///
/// Mac seulement (AVFoundation) : exclu du harnais Linux, où les règles et
/// leur suivi (`BookmarkRulesTests`, `PlayerBookmarksTests`) s'éprouvent
/// sans lecteur. Comme `RemotePlaybackTests`, aucun réseau : les tickets
/// viennent d'`InMemoryCatalogSource`, et chaque item est servi par
/// [NeverLoading], qui le laisse en chargement. Les données personnelles
/// sont un store en mémoire, ouvert sur le compte de la file.
///
/// En série : la notification de fin de morceau est commune à tous les
/// lecteurs. Les interruptions, les sorties perdues, l'arrière-plan et la fin
/// de l'application passent par un centre propre à chaque test
/// ([systemEvents]) : postés sur celui du système, ils atteindraient les
/// lecteurs des suites qui tournent en parallèle — une interruption y met en
/// pause et réarme le signal « en cours d'écoute » que `RemoteScrobbleTests`
/// compte.
@Suite(.serialized, .timeLimit(.minutes(1)))
final class RemoteBookmarkTests {

    /// Les demandes des items du test, lâchées à sa fin ([NeverLoading]).
    private let loading = NeverLoading()

    /// Les événements du système que le test poste, qu'aucun lecteur d'une
    /// autre suite n'entend.
    private let systemEvents = NotificationCenter()

    deinit { loading.release() }

    private typealias Fixture = RemoteCatalogFixture

    private static let ana = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")
    private static let bea = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "bea")

    private static let firstID = "6f1c1d2e-0000-4000-8000-000000000001"
    private static let secondID = "6f1c1d2e-0000-4000-8000-000000000002"

    /// Deux mixes d'une heure et demie.
    private let album = RemoteAlbumDetail(
        album: Fixture.album("mixes", songCount: 2),
        songs: [firstID, secondID].map { Fixture.song($0, durationMs: 5_400_000) },
    )

    private let clock = MutableClock(Date(timeIntervalSince1970: 1_000))
    private let repository = InMemoryPersonalDataRepository()

    private static let neverEnding: (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(1_000_000))
    }

    private func makeSource() -> InMemoryCatalogSource {
        InMemoryCatalogSource(albums: [album], holder: Self.ana, now: clock.read)
    }

    /// Les données personnelles, ouvertes sur le compte de la file.
    private func makeStore() -> PersonalDataStore {
        let store = PersonalDataStore(
            source: InMemoryPersonalDataSource(holder: Self.ana),
            repository: repository,
            retryPause: Self.neverEnding,
        )
        store.update(account: Self.ana)
        return store
    }

    private func makePlayer(_ source: InMemoryCatalogSource, _ store: PersonalDataStore) -> PlaybackController {
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
            personalData: store,
            makeItem: { [loading] in loading.item(for: $0) },
            systemEvents: systemEvents,
        )
        player.serverAccountChanged(to: Self.ana)
        return player
    }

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

    private func bookmarkMs(_ store: PersonalDataStore, _ trackID: String = RemoteBookmarkTests.firstID) -> Int64? {
        store.bookmark(trackID: trackID, under: Self.ana)?.positionMs
    }

    /// Une file d'une piste reprise à son signet, dont « Depuis le début »
    /// n'a pas pu effacer le signet : l'échec est à l'écran.
    private func failedRestartOnASingleTrack() async throws -> (PlaybackController, PersonalDataStore) {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play([album.songs[0]], startIndex: 0, account: Self.ana)
        await settle(player)
        let resume = try #require(player.resumeNotice)
        repository.keepsWrites = false
        player.restartFromBeginning(resume)
        try #require(player.bookmarkRemovalFailure == resume)
        #expect(!player.reachedEnd)
        return (player, store)
    }

    /// Lancé, son ticket retenu : la piste attend, et une position s'y pose
    /// sans attendre `AVPlayer` — le saut devient l'endroit où elle
    /// commencera.
    private func startedAndHeld(at seconds: TimeInterval? = nil) async -> (PlaybackController, PersonalDataStore, InMemoryCatalogSource) {
        let source = makeSource()
        let store = makeStore()
        let player = makePlayer(source, store)
        source.hold()
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await source.callReceived()
        if let seconds { player.seek(to: seconds) }
        return (player, store, source)
    }

    // MARK: - La reprise

    /// Le signet décide où la piste commence : le saut, demandé pendant que
    /// le ticket est en route, devient l'endroit où elle part, et l'item y
    /// saute à son arrivée.
    @Test func longTrackResumesAtItsBookmarkThroughTheTicket() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(5_025), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        source.hold()

        player.play(album.songs, startIndex: 0, account: Self.ana)
        await source.callReceived()

        #expect(player.position == 5_025)
        #expect(player.resumeNotice?.positionMs == 5_025_000)
        #expect(player.resumeNotice?.message == "Repris à 1:23:45")

        source.releaseHeld()
        await settle(player)
        #expect(player.currentItem != nil)
        #expect(player.position == 5_025)
    }

    /// Le saut de la reprise part à l'arrivée du ticket, sur un item tout
    /// juste créé — un `AVPlayerItem` naît `.unknown`, et `AVPlayer` le
    /// prépare ensuite — : il n'est pas perdu pour autant, comme le serait
    /// un saut dans la piste courante d'Android avant sa préparation (D29).
    /// Un vrai fichier joue à la place du flux.
    @Test func resumeSurvivesAnItemThatIsNotReadyYet() async throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "RemoteBookmarkTests-\(UUID().uuidString).m4a")
        try Self.writeSilence(to: file, seconds: 60)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(40), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source, now: clock.read),
            personalData: store,
            makeItem: { _ in AVPlayerItem(url: file) },
            systemEvents: systemEvents,
        )
        player.serverAccountChanged(to: Self.ana)

        // La pause, posée pendant que le ticket est en route, fait poser
        // l'item et son saut au signet sans jamais le lancer : sa position ne
        // bouge que par le saut. 40 ne peut donc venir que de lui — un saut
        // perdu laisse l'item à 0. L'attente n'a pas de borne, la charge de
        // la suite pouvant retarder la préparation de l'item.
        player.play(album.songs, startIndex: 0, account: Self.ana)
        player.togglePlayPause()
        await settle(player)
        #expect(!player.isPlaying)
        let item = try #require(player.currentItem)

        try await waitUntil { item.status == .readyToPlay && abs(item.currentTime().seconds - 40) < 0.5 }
    }

    /// Un saut demandé pendant que le ticket est en route reste à sa piste :
    /// « suivant » avant l'arrivée du ticket, la suivante part du début.
    @Test func aSeekWaitingForItsTicketStaysWithItsTrack() async throws {
        let (player, _, source) = await startedAndHeld(at: 1_800)

        player.skipNext()
        source.releaseHeld()
        await settle(player)

        #expect(player.currentTrack?.remoteTrack?.song.id == Self.secondID)
        #expect(player.position == 0)
    }

    // MARK: - L'écriture

    @Test func pauseWritesTheReachedPosition() async {
        let (player, store, _) = await startedAndHeld(at: 1_800)

        player.togglePlayPause()

        #expect(bookmarkMs(store) == 1_800_000)
    }

    /// La même piste touchée de nouveau remplace la file par elle-même :
    /// elle écrit d'abord sa position, puis reprend à ce qu'elle vient
    /// d'écrire, pas à un signet plus ancien.
    @Test func relaunchingTheSameTrackWritesThenResumesFromIt() async throws {
        let (player, store, _) = await startedAndHeld()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        player.play(album.songs, startIndex: 0, account: Self.ana)
        player.seek(to: 1_800)

        player.play(album.songs, startIndex: 0, account: Self.ana)

        #expect(bookmarkMs(store) == 1_800_000)
        #expect(player.position == 1_800)
        #expect(player.resumeNotice?.positionMs == 1_800_000)
    }

    @Test func leavingForAnotherTrackWritesItsPosition() async {
        let (player, store, _) = await startedAndHeld(at: 1_800)

        player.skipNext()

        #expect(bookmarkMs(store) == 1_800_000)
        #expect(bookmarkMs(store, Self.secondID) == nil)
    }

    /// L'application passe en arrière-plan ou va s'arrêter : la piste garde
    /// sa position, comme à l'arrêt du service d'Android. Le retour au
    /// premier plan, lui, n'écrit rien.
    @Test func leavingTheApplicationWritesThePosition() async {
        let (player, store, _) = await startedAndHeld(at: 1_200)

        systemEvents.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        #expect(bookmarkMs(store) == nil)
        systemEvents.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        #expect(bookmarkMs(store) == 1_200_000)

        player.seek(to: 2_400)
        systemEvents.post(name: UIApplication.willTerminateNotification, object: nil)
        #expect(bookmarkMs(store) == 2_400_000)
    }

    /// Un appel ou un casque débranché mettent `AVPlayer` en pause sans
    /// passer par la commande : la position atteinte devient le signet.
    @Test func systemPausesWriteThePosition() async {
        let (player, store, _) = await startedAndHeld(at: 1_200)

        systemEvents.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue],
        )
        #expect(bookmarkMs(store) == nil)
        systemEvents.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue],
        )
        #expect(bookmarkMs(store) == 1_200_000)

        player.seek(to: 1_500)
        systemEvents.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.newDeviceAvailable.rawValue],
        )
        #expect(bookmarkMs(store) == 1_200_000)
        systemEvents.post(
            name: AVAudioSession.routeChangeNotification,
            object: nil,
            userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue],
        )
        #expect(bookmarkMs(store) == 1_500_000)
    }

    /// Au terme de la piste, elle est écoutée : le signet de la reprise
    /// s'efface, et la suivante ne le réécrit pas.
    @Test func naturalEndRemovesTheBookmark() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await settle(player)
        #expect(player.resumeNotice != nil)

        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.currentTrack?.remoteTrack?.song.id == Self.secondID }

        #expect(bookmarkMs(store) == nil)
        #expect(player.resumeNotice == nil)
    }

    /// Mise en pause alors que sa fin attendait déjà, la piste est tout de
    /// même allée à son terme : la pause écrit sa position, la fin efface le
    /// signet, et la suivante attend en pause.
    @Test func naturalEndAfterAPauseRemovesTheBookmark() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await settle(player)

        player.togglePlayPause()
        #expect(bookmarkMs(store) == 600_000)
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.currentTrack?.remoteTrack?.song.id == Self.secondID }
        await settle(player)

        #expect(bookmarkMs(store) == nil)
        #expect(!player.isPlaying)
        #expect(player.position == 0)
    }

    /// Chargée en pause, la piste suivante attend à son propre signet, et
    /// l'écran l'annonce.
    @Test func nextTrackLoadedInPauseWaitsAtItsBookmark() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.secondID, at: .seconds(900), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await settle(player)
        #expect(player.position == 0)
        #expect(player.resumeNotice == nil)

        player.togglePlayPause()
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.currentTrack?.remoteTrack?.song.id == Self.secondID }
        await settle(player)

        #expect(player.position == 900)
        #expect(player.resumeNotice?.positionMs == 900_000)
        #expect(!player.isPlaying)
        #expect(bookmarkMs(store, Self.secondID) == 900_000)
    }

    /// « Répéter le morceau » : la base refuse d'effacer le signet au terme,
    /// et la répétition part pourtant du début, sans avis.
    @Test func repeatAfterARefusedRemovalStartsFromTheBeginning() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await settle(player)
        #expect(player.position == 600)
        while player.repeatMode != .one { player.cycleRepeatMode() }

        repository.keepsWrites = false
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.resumeNotice == nil }

        #expect(player.currentTrack?.remoteTrack?.song.id == Self.firstID)
        #expect(bookmarkMs(store) == 600_000)
        #expect(player.position == 0)
    }

    /// « Répéter la file » sur une file d'une seule piste : elle revient
    /// d'elle-même, c'est une répétition, et part du début.
    @Test func repeatingASingleTrackQueueStartsFromTheBeginning() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play([album.songs[0]], startIndex: 0, account: Self.ana)
        await settle(player)
        #expect(player.position == 600)
        while player.repeatMode != .all { player.cycleRepeatMode() }

        repository.keepsWrites = false
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.resumeNotice == nil }
        await settle(player)

        #expect(player.currentTrack?.remoteTrack?.song.id == Self.firstID)
        #expect(bookmarkMs(store) == 600_000)
        #expect(player.position == 0)
    }

    /// La file d'une piste va à son terme et s'arrête, l'effacement refusé :
    /// relancée explicitement, la piste reprend au signet resté, comme sur
    /// Android — seule la répétition part du début.
    @Test func explicitLaunchAfterTheEndResumesAtTheBookmarkLeft() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        let single = [album.songs[0]]
        player.play(single, startIndex: 0, account: Self.ana)
        await settle(player)
        #expect(player.position == 600)

        repository.keepsWrites = false
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.position == 0 }
        #expect(bookmarkMs(store) == 600_000)

        player.play(single, startIndex: 0, account: Self.ana)
        #expect(player.resumeNotice?.positionMs == 600_000)
        #expect(player.position == 600)
    }

    /// Une file orpheline — son compte quitté — écrit encore, sous le compte
    /// du début de sa piste : l'arrêt qui la vide garde la position, qui
    /// attend le retour de ce compte (D18), comme sur Android (N3).
    @Test func orphanedQueueWritesUnderItsOwnAccount() async throws {
        let (player, store, source) = await startedAndHeld(at: 1_800)
        source.releaseHeld()
        await settle(player)
        try await waitUntil { player.position == 1_800 }

        player.serverAccountChanged(to: Self.bea)
        store.update(account: Self.bea)
        player.skipNext()
        #expect(player.currentTrack == nil)
        #expect(store.bookmark(trackID: Self.firstID, under: Self.bea) == nil)

        store.update(account: Self.ana)
        #expect(bookmarkMs(store) == 1_800_000)
    }

    // MARK: - « Depuis le début »

    @Test func fromTheBeginningSeeksToZeroAndRemovesTheBookmark() async throws {
        let (player, store, _) = await startedAndHeld()
        // Le signet posé avant que la piste commence : relancée, elle reprend.
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let resume = try #require(player.resumeNotice)
        #expect(player.position == 600)

        player.restartFromBeginning(resume)

        #expect(player.position == 0)
        #expect(bookmarkMs(store) == nil)
        #expect(player.resumeNotice == nil)
        #expect(player.bookmarkRemovalFailure == nil)
    }

    /// L'avis d'une lecture passée — le même titre relancé depuis — ne
    /// ramène rien au début et n'efface rien ; une nouvelle lecture retire
    /// l'avis.
    @Test func fromTheBeginningOfAnotherReadingDoesNothing() async throws {
        let (player, store, _) = await startedAndHeld()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let first = try #require(player.resumeNotice)

        player.play(album.songs, startIndex: 0, account: Self.ana)
        let second = try #require(player.resumeNotice)
        #expect(second != first)

        player.restartFromBeginning(first)

        #expect(player.position == 600)
        #expect(bookmarkMs(store) == 600_000)

        player.skipNext()
        #expect(player.resumeNotice == nil)
    }

    /// La base refuse l'effacement : le lecteur le dit, « Réessayer » le
    /// refait — tant que la lecture reprise est en cours.
    @Test func refusedRemovalIsSaidAndRetried() async throws {
        let (player, store, _) = await startedAndHeld()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let resume = try #require(player.resumeNotice)

        repository.keepsWrites = false
        player.restartFromBeginning(resume)
        #expect(player.position == 0)
        #expect(player.bookmarkRemovalFailure == resume)
        #expect(bookmarkMs(store) == 600_000)

        repository.keepsWrites = true
        player.retryBookmarkRemoval(resume)
        #expect(player.bookmarkRemovalFailure == nil)
        #expect(bookmarkMs(store) == nil)
    }

    /// Le compte quitté emporte l'avis de reprise, et « Depuis le début »
    /// touché en route ne ramène rien au début ni n'efface : la file
    /// orpheline finit son morceau, sans geste sous un compte fermé.
    @Test func leavingTheAccountDropsTheResumeNotice() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await settle(player)
        let resume = try #require(player.resumeNotice)

        player.serverAccountChanged(to: Self.bea)
        #expect(player.currentTrack != nil)
        #expect(player.resumeNotice == nil)

        player.restartFromBeginning(resume)
        #expect(player.position == 600)
        #expect(bookmarkMs(store) == 600_000)
    }

    /// Le compte quitté emporte aussi l'échec d'un effacement, et
    /// « Réessayer » touché en route n'efface rien sous ce compte.
    @Test func leavingTheAccountDropsTheRemovalFailure() async throws {
        let source = makeSource()
        let store = makeStore()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        let player = makePlayer(source, store)
        player.play(album.songs, startIndex: 0, account: Self.ana)
        await settle(player)
        let resume = try #require(player.resumeNotice)
        repository.keepsWrites = false
        player.restartFromBeginning(resume)
        #expect(player.bookmarkRemovalFailure == resume)
        repository.keepsWrites = true

        player.serverAccountChanged(to: Self.bea)
        #expect(player.currentTrack != nil)
        #expect(player.bookmarkRemovalFailure == nil)

        player.retryBookmarkRemoval(resume)
        #expect(bookmarkMs(store) == 600_000)
    }

    /// Un signet écrit après l'échec — la base rétablie, une pause plus
    /// loin — rend « Réessayer » caduc : la nouvelle progression reste.
    @Test func aBookmarkWrittenAfterTheFailureDropsTheRetry() async throws {
        let (player, store, _) = await startedAndHeld()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let resume = try #require(player.resumeNotice)
        repository.keepsWrites = false
        player.restartFromBeginning(resume)
        #expect(player.bookmarkRemovalFailure == resume)

        repository.keepsWrites = true
        player.seek(to: 900)
        player.togglePlayPause()
        #expect(player.bookmarkRemovalFailure == nil)
        #expect(bookmarkMs(store) == 900_000)

        player.retryBookmarkRemoval(resume)
        #expect(bookmarkMs(store) == 900_000)
    }

    /// La piste allée à son terme efface son signet : l'échec de « Depuis le
    /// début » encore affiché ne vaut plus, « Réessayer » n'a plus rien à
    /// effacer. Sur une file d'une piste, le terme arrête la file sans
    /// recommencer de lecture qui retirerait l'avis d'elle-même.
    @Test func aRemovalAtTheEndDropsTheRetry() async throws {
        let (player, store) = try await failedRestartOnASingleTrack()

        repository.keepsWrites = true
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.reachedEnd }

        #expect(bookmarkMs(store) == nil)
        #expect(player.bookmarkRemovalFailure == nil)
    }

    /// Un effacement du terme que la base refuse laisse l'échec à l'écran :
    /// le signet est toujours là, « Réessayer » a encore un sens.
    @Test func aRefusedRemovalAtTheEndKeepsTheRetry() async throws {
        let (player, store) = try await failedRestartOnASingleTrack()
        let failure = player.bookmarkRemovalFailure

        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem)
        try await waitUntil { player.reachedEnd }

        #expect(bookmarkMs(store) == 600_000)
        #expect(player.bookmarkRemovalFailure == failure)
    }

    /// Le réessai d'une lecture passée ne fait rien, et retire l'avis.
    @Test func retryAfterAnotherReadingIsDropped() async throws {
        let (player, store, _) = await startedAndHeld()
        store.setBookmark(trackID: Self.firstID, at: .seconds(600), as: Self.ana, epoch: store.epoch(of: Self.ana))
        player.play(album.songs, startIndex: 0, account: Self.ana)
        let resume = try #require(player.resumeNotice)
        repository.keepsWrites = false
        player.restartFromBeginning(resume)
        #expect(player.bookmarkRemovalFailure == resume)

        player.skipNext()
        #expect(player.bookmarkRemovalFailure == nil)
        repository.keepsWrites = true
        player.retryBookmarkRemoval(resume)

        #expect(player.bookmarkRemovalFailure == nil)
        #expect(bookmarkMs(store) == 600_000)
    }
}

extension RemoteBookmarkTests {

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
}
