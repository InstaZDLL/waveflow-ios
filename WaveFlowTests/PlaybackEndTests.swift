import AVFoundation
import Foundation
import Testing
@testable import WaveFlow

/// Ce que `PlaybackController` fait de la fin d'un morceau, signalée comme
/// `AVPlayer` la signale : par `didPlayToEndTimeNotification`.
///
/// Mac seulement (AVFoundation) : exclu du harnais Linux. Les règles de la fin
/// de file elles-mêmes sont dans `QueueEndTests` ; ici se vérifie que le
/// contrôleur les nourrit, et qu'il n'écoute que la fin de son item.
///
/// En série : la notification est commune à tous les lecteurs, celui de l'app
/// hôte compris. Les morceaux pointent dans un dossier que rien ne crée,
/// unique à chaque test : l'item échoue sans jouer, et rien ici n'attend le
/// son, seulement la notification. Pas `SongFixture.song`, dont les fichiers
/// sont dans `/tmp`, que le simulateur partage avec le Mac : un vrai `a.m4a`
/// posé là jouerait, et la file avancerait toute seule.
///
/// Les tests d'une pause qui devance la fin prennent un [ScriptedPlayer] : ils
/// comptent les lectures demandées et arrêtent le son comme `AVPlayer` à la
/// fin d'un morceau. Leurs items ne chargent jamais ([NeverLoading]), ou
/// portent l'état que le test leur donne ([ScriptedItem]).
@Suite(.serialized, .timeLimit(.minutes(1)))
final class PlaybackEndTests {

    /// Les demandes des items du test, lâchées à sa fin ([NeverLoading]).
    private let loading = NeverLoading()

    deinit { loading.release() }

    /// Un dossier par instance, donc par test, jamais créé.
    private let nowhere = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlaybackEndTests-\(UUID().uuidString)", isDirectory: true)

    private var songs: [Song] { [missing("a.m4a"), missing("b.m4a")] }

    /// Un morceau dont le fichier n'existe pas.
    private func missing(_ id: String, duration: TimeInterval = 1) -> Song {
        Song(
            id: id, url: nowhere.appendingPathComponent(id), title: id, artist: nil, artistId: "artist:",
            album: nil, albumId: "album:|", collectionArtist: nil, duration: duration,
            artworkURL: nil, addedAt: nil,
        )
    }

    private func makePlayer() -> PlaybackController {
        PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: InMemoryCatalogSource()),
        )
    }

    /// Signale la fin de [item]. L'observateur la traite sur la file
    /// principale, plus tard, et dans l'ordre des envois : un test attend
    /// l'effet par `waitUntil`, jamais un délai fixe, qu'une file chargée (la
    /// CI) dépasserait.
    private func finish(_ item: AVPlayerItem?) {
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
    }

    /// Signale la fin du dernier morceau et attend que la file soit au bout :
    /// le point de départ des tests qui en sortent.
    private func finishTheQueue(_ player: PlaybackController) async throws {
        finish(player.currentItem)
        try await waitUntil { player.reachedEnd }
    }

    /// Attend que [condition] devienne vraie, sans horloge à elle, comme dans
    /// les autres suites du lecteur : la limite de temps de la suite annule le
    /// test, et l'attente, qui l'écoute, en fait un échec nommé.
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

    /// Du silence encodé en AAC, comme `LibraryScannerTests` le fabrique : un
    /// fichier que le lecteur joue vraiment.
    private static func writeSilence(to url: URL, seconds: Double) throws {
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

    @Test func followsTheEndOfTheCurrentItem() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 0)

        finish(player.currentItem)
        try await waitUntil { player.currentSong?.id == "b.m4a" }

        #expect(player.currentSong?.id == "b.m4a")
    }

    /// Une fin livrée en retard, celle d'un item déjà remplacé, ne fait pas
    /// avancer la file depuis le nouveau.
    ///
    /// Rien à guetter pour une fin ignorée : la fin de l'item courant, envoyée
    /// juste après, sert de barrière. Les deux passent par la même file
    /// principale, dans l'ordre ; quand « b » paraît, la fin étrangère a donc
    /// été traitée. Écoutée à tort, elle aurait déjà porté la file sur « b »,
    /// et la seconde fin l'aurait menée au bout.
    @Test func ignoresTheEndOfAnotherItem() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 0)
        let first = player.currentItem

        finish(AVPlayerItem(url: nowhere.appendingPathComponent("autre.m4a")))
        finish(first)
        try await waitUntil { player.currentSong?.id == "b.m4a" }

        #expect(player.currentSong?.id == "b.m4a")
        #expect(!player.reachedEnd)
    }

    @Test func endsTheQueueWhenTheLastSongFinishes() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)

        finish(player.currentItem)
        try await waitUntil { player.reachedEnd }

        #expect(player.reachedEnd)
        #expect(player.currentSong?.id == "b.m4a")
    }

    /// Le retour au début que fait l'arrêt ne vaut pas un saut : « suivant »
    /// sur une file au bout l'y laisse.
    @Test func skippingOnAnEndedQueueKeepsItEnded() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)
        try await finishTheQueue(player)

        player.skipNext()

        #expect(player.reachedEnd)
    }

    @Test func loadingASongLeavesTheEnd() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)
        try await finishTheQueue(player)

        player.play(songs, startIndex: 0)

        #expect(!player.reachedEnd)
    }

    /// Relancé sans geste de file — bouton de lecture, écran verrouillé,
    /// casque —, le dernier morceau rejoue : la file n'est plus au bout. Il
    /// faut ici un vrai son, que le lecteur joue pour de bon.
    @Test func playingAgainLeavesTheEnd() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("PlaybackEndTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("silence.m4a")
        try Self.writeSilence(to: url, seconds: 10)
        let silence = Song(
            id: "silence.m4a", url: url, title: "Silence", artist: nil, artistId: "artist:",
            album: nil, albumId: "album:|", collectionArtist: nil, duration: 10,
            artworkURL: nil, addedAt: nil,
        )

        let player = makePlayer()
        player.play([silence], startIndex: 0)
        try await finishTheQueue(player)

        player.togglePlayPause()
        try await waitUntil { player.isPlaying }

        #expect(player.isPlaying)
        #expect(!player.reachedEnd)
    }

    @Test func seekingLeavesTheEnd() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)
        try await finishTheQueue(player)

        player.seek(to: 1)

        #expect(!player.reachedEnd)
    }

    // MARK: - Une pause juste avant la fin

    private static let account = CatalogAccount(server: URL(string: "https://192.0.2.1")!, username: "ana")

    private let album = RemoteCatalogFixture.detail(RemoteCatalogFixture.album("a"), songs: 3)
    private lazy var source = InMemoryCatalogSource(albums: [album], holder: Self.account)
    private let sound = ScriptedPlayer()
    private let time = ManualTime()
    /// Les événements du système que le test poste, qu'aucun lecteur d'une
    /// autre suite n'entend.
    private let systemEvents = NotificationCenter()

    /// Les pauses, par leurs trois chemins. Celle de l'écran verrouillé est
    /// celle du bouton (`pausePlayback`), mais sa commande est commune à tous
    /// les lecteurs du processus : elle n'est pas postée ici.
    enum Pause: CaseIterable { case button, sleepTimer, interruption, lostOutput }

    private func makeScriptedPlayer(items: ((URL) -> AVPlayerItem)? = nil) -> PlaybackController {
        let player = PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: source),
            player: sound,
            sleepTimer: time.sleepTimer(),
            makeItem: items ?? { [loading] url in loading.item(for: url) },
            systemEvents: systemEvents,
        )
        player.serverAccountChanged(to: Self.account)
        return player
    }

    /// Un lecteur dont on entend « a », premier de trois fichiers.
    private func hearingTheFirstSong() async throws -> PlaybackController {
        let player = makeScriptedPlayer()
        player.play(songs + [missing("c.m4a")], startIndex: 0)
        try await soundStarts(player)
        return player
    }

    /// Un lecteur dont on entend le premier morceau de l'album du serveur.
    private func hearingTheFirstTrack() async throws -> PlaybackController {
        let player = makeScriptedPlayer()
        player.play(album.songs, startIndex: 0, account: Self.account)
        await player.resolving?.value
        try await soundStarts(player)
        return player
    }

    /// Le son commence, et l'écran du lecteur montre la lecture — ce que vise
    /// l'appui sur le bouton.
    private func soundStarts(_ player: PlaybackController) async throws {
        sound.soundStarts()
        try await waitUntil { player.isPlaying }
    }

    /// Laisse passer ce qui attendait sur la file principale, dans l'ordre.
    private func mainQueueTurn() async {
        await withCheckedContinuation { done in
            OperationQueue.main.addOperation { done.resume() }
        }
    }

    /// Laisse l'écran lire le dernier état du lecteur : chaque notification
    /// KVO le relit dans une tâche du main actor, passée avant celle-ci.
    private func screenCatchesUp() async {
        await Task { @MainActor in }.value
        await mainQueueTurn()
    }

    /// Le morceau finit, et la pause passe avant que sa fin ne soit traitée.
    ///
    /// Bouton et système : la fin attend sur la file principale, la pause la
    /// devance dans le même tour. La minuterie se réveille dans une tâche, qui
    /// rend la main : la fin n'est postée qu'ensuite, et le lecteur voit la
    /// même suite, la pause puis la fin.
    private func pauseBeforeTheEndIsHandled(_ player: PlaybackController, by pause: Pause) async throws {
        switch pause {
        case .button:
            sound.reachesTheEndWithItsSignalQueued()
            player.togglePlayPause()
        case .sleepTimer:
            player.sleepTimer.start(minutes: 15)
            try await time.sleepRequested(1)
            let waiting = player.sleepTimer.waiting
            time.advance(to: .seconds(900))
            await waiting?.value
            sound.reachesTheEnd()
        case .interruption:
            sound.reachesTheEndWithItsSignalQueued()
            postInterruption()
        case .lostOutput:
            sound.reachesTheEndWithItsSignalQueued()
            systemEvents.post(
                name: AVAudioSession.routeChangeNotification,
                object: nil,
                userInfo: [
                    AVAudioSessionRouteChangeReasonKey:
                        AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue,
                ],
            )
        }
        await mainQueueTurn()
    }

    private func postInterruption() {
        systemEvents.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue],
        )
    }

    /// La file avance, mais rien ne se lance ; la reprise joue le suivant, et
    /// l'enchaînement repart.
    @Test(arguments: Pause.allCases)
    func pauseBeforeTheEndLoadsTheNextSongInPause(pause: Pause) async throws {
        let player = try await hearingTheFirstSong()
        sound.plays(through: 1)
        #expect(player.position == 1)

        try await pauseBeforeTheEndIsHandled(player, by: pause)

        #expect(player.currentSong?.id == "b.m4a")
        #expect(player.currentItem != nil)
        #expect(player.position == 0)
        #expect(!player.isPlaying)
        #expect(!player.reachedEnd)
        #expect(sound.timeControlStatus == .paused)
        #expect(sound.launches == 1)

        player.togglePlayPause()
        try await soundStarts(player)
        #expect(player.isPlaying)
        #expect(sound.launches == 2)
        sound.reachesTheEnd()
        #expect(player.currentSong?.id == "c.m4a")
        #expect(sound.launches == 3)
    }

    /// Le lecteur s'arrête au terme du morceau avant que sa fin ne soit
    /// traitée : le bouton montre toujours « Pause », et l'appui en est une.
    /// La fin, traitée ensuite, ne lance rien.
    @Test func pauseBetweenTheStopAndTheEndStillPauses() async throws {
        let player = makeScriptedPlayer { ScriptedItem(at: $0, status: .readyToPlay) }
        player.play([missing("a.m4a", duration: 60), missing("b.m4a")], startIndex: 0)
        try await soundStarts(player)
        sound.plays(through: 59.5)
        sound.stops()
        await screenCatchesUp()
        #expect(player.isPlaying)

        player.togglePlayPause()
        sound.signalsTheEnd()

        #expect(player.currentSong?.id == "b.m4a")
        #expect(!player.isPlaying)
        #expect(sound.launches == 1)
    }

    /// Le morceau enchaîné se charge, et `AVPlayer` repasse par l'arrêt le
    /// temps d'ouvrir son fichier : le bouton montre toujours « Pause »,
    /// l'appui en est une, le suivant une reprise.
    @Test func pauseWhileTheChainedSongLoadsPauses() async throws {
        let player = try await hearingTheFirstSong()
        sound.reachesTheEnd()
        #expect(player.currentSong?.id == "b.m4a")
        #expect(sound.launches == 2)
        await screenCatchesUp()
        sound.stops()
        await screenCatchesUp()
        #expect(player.isPlaying)

        player.togglePlayPause()
        #expect(!player.isPlaying)
        #expect(sound.launches == 2)

        player.togglePlayPause()
        #expect(sound.launches == 3)
    }

    /// Le morceau répété repart : son item est déjà prêt, à 0:00, et le lecteur
    /// repasse un instant par l'arrêt sans perdre son taux. Le bouton montre
    /// toujours « Pause », l'appui en est une, le suivant une reprise.
    @Test func pauseWhileARepeatedSongRestartsPauses() async throws {
        let player = makeScriptedPlayer { ScriptedItem(at: $0, status: .readyToPlay) }
        player.play([missing("a.m4a", duration: 60)], startIndex: 0)
        try await soundStarts(player)
        while player.repeatMode != .one { player.cycleRepeatMode() }
        sound.reachesTheEnd()
        #expect(sound.launches == 2)
        try await soundStarts(player)
        sound.dips()
        await screenCatchesUp()
        #expect(player.isPlaying)

        player.togglePlayPause()
        #expect(!player.isPlaying)
        #expect(sound.launches == 2)

        player.togglePlayPause()
        #expect(sound.launches == 3)
    }

    /// Le creux d'une répétition tourne à l'arrêt : seul le taux retombe, et
    /// l'écran cesse de montrer la lecture.
    @Test func losingTheRateDuringARestartShowsTheStop() async throws {
        let player = makeScriptedPlayer { ScriptedItem(at: $0, status: .readyToPlay) }
        player.play([missing("a.m4a", duration: 60)], startIndex: 0)
        try await soundStarts(player)
        sound.dips()
        await screenCatchesUp()
        #expect(player.isPlaying)

        sound.rate = 0
        try await waitUntil { !player.isPlaying }

        player.togglePlayPause()
        #expect(sound.launches == 2)
    }

    /// Un lecteur arrêté sans pause ailleurs qu'entre deux morceaux — au
    /// milieu d'un morceau, ou sur un fichier illisible — repart au premier
    /// appui.
    @Test(arguments: [AVPlayerItem.Status.readyToPlay, .failed])
    func tapOnAnUnexplainedStopPlays(status: AVPlayerItem.Status) async throws {
        let player = makeScriptedPlayer { ScriptedItem(at: $0, status: status) }
        player.play([missing("a.m4a", duration: 60), missing("b.m4a")], startIndex: 0)
        try await soundStarts(player)
        sound.plays(through: status == .failed ? 0 : 30)
        sound.stops()
        try await waitUntil { !player.isPlaying }

        player.togglePlayPause()

        #expect(player.currentSong?.id == "a.m4a")
        #expect(sound.launches == 2)
    }

    /// La minuterie refuse le fichier enchaîné, ou répété : l'écran le montre
    /// en pause dans le même tour, et un appui immédiat reprend la lecture.
    @Test(arguments: [false, true])
    func tapRightAfterARefusedChainPlays(repeats: Bool) async throws {
        let player = try await hearingTheFirstSong()
        if repeats {
            while player.repeatMode != .one { player.cycleRepeatMode() }
        }
        player.sleepTimer.start(minutes: 15)
        try await time.sleepRequested(1)
        #expect(player.isPlaying)

        time.now = .seconds(905)
        sound.reachesTheEnd()
        #expect(player.currentSong?.id == (repeats ? "a.m4a" : "b.m4a"))
        #expect(sound.launches == 1)
        #expect(!player.isPlaying)

        player.togglePlayPause()
        #expect(sound.launches == 2)
    }

    /// « Répéter le morceau » : il revient à 0:00 et y attend la reprise.
    @Test func pauseBeforeTheEndOfARepeatedSongWaitsAtItsStart() async throws {
        let player = try await hearingTheFirstSong()
        while player.repeatMode != .one { player.cycleRepeatMode() }
        sound.plays(through: 1)
        #expect(player.position == 1)

        try await pauseBeforeTheEndIsHandled(player, by: .button)
        try await waitUntil { player.position == 0 }

        #expect(player.currentSong?.id == "a.m4a")
        #expect(!player.isPlaying)
        #expect(sound.launches == 1)

        player.togglePlayPause()
        #expect(sound.launches == 2)
    }

    /// Au dernier morceau, la file est allée au bout : « Écoute terminée ».
    @Test func pauseBeforeTheEndOfTheLastSongEndsTheQueue() async throws {
        let player = makeScriptedPlayer()
        player.play(songs, startIndex: 1)
        try await soundStarts(player)

        try await pauseBeforeTheEndIsHandled(player, by: .button)

        #expect(player.reachedEnd)
        #expect(player.currentSong?.id == "b.m4a")
        #expect(!player.isPlaying)
        #expect(sound.launches == 1)
    }

    /// Le morceau suivant du serveur demande son ticket à son chargement,
    /// comme toujours, et attend en pause ; la reprise joue l'item qu'il a
    /// déjà, sans autre ticket.
    @Test(arguments: Pause.allCases)
    func pauseBeforeTheEndLoadsTheNextTrackInPause(pause: Pause) async throws {
        let player = try await hearingTheFirstTrack()

        try await pauseBeforeTheEndIsHandled(player, by: pause)
        await player.resolving?.value

        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.currentItem != nil)
        #expect(!player.isPlaying)
        #expect(sound.launches == 1)

        player.togglePlayPause()
        #expect(sound.launches == 2)
        #expect(source.calls == [.streamTicket(trackID: "a-1"), .streamTicket(trackID: "a-2")])
    }

    /// Le morceau a fini, le suivant attend son ticket : un appel tombe à ce
    /// moment-là, et l'arrivée du ticket ne lance rien.
    @Test func interruptionDuringTheNextTicketLoadsInPause() async throws {
        let player = try await hearingTheFirstTrack()
        source.hold()
        sound.reachesTheEnd()
        let ticket = player.resolving
        #expect(player.isPlaying)

        postInterruption()
        source.releaseHeld()
        await ticket?.value

        #expect(player.currentTrack?.remoteTrack?.song.id == "a-2")
        #expect(player.currentItem != nil)
        #expect(!player.isPlaying)
        #expect(sound.launches == 1)
    }

    /// Une file orpheline se vide à la fin de son morceau, en pause ou non.
    @Test func pauseBeforeTheEndOfAnOrphanedTrackClearsTheQueue() async throws {
        let player = try await hearingTheFirstTrack()
        player.serverAccountChanged(to: nil)

        try await pauseBeforeTheEndIsHandled(player, by: .button)

        #expect(player.currentTrack == nil)
        #expect(!player.isPlaying)
        #expect(sound.launches == 1)
        #expect(source.calls == [.streamTicket(trackID: "a-1")])
    }

    enum Launch: CaseIterable { case resume, next, jump, newQueue }

    /// Une pause ne vaut que jusqu'au lancement suivant, quel qu'il soit : le
    /// morceau relancé enchaîne à sa fin.
    @Test(arguments: Launch.allCases)
    func launchAfterAPauseChainsAgain(launch: Launch) async throws {
        let player = try await hearingTheFirstSong()
        postInterruption()
        #expect(!player.isPlaying)

        switch launch {
        case .resume: player.togglePlayPause()
        case .next: player.skipNext()
        case .jump: player.jump(toPosition: 2)
        case .newQueue: player.play(songs, startIndex: 0)
        }
        try await soundStarts(player)
        #expect(sound.launches == 2)
        sound.reachesTheEnd()

        #expect(player.currentSong?.id == (launch == .next || launch == .jump ? "c.m4a" : "b.m4a"))
        #expect(sound.launches == 3)
    }
}
