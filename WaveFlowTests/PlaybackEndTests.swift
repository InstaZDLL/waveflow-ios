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
@Suite(.serialized)
struct PlaybackEndTests {

    /// Un dossier par instance, donc par test, jamais créé.
    private let nowhere = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlaybackEndTests-\(UUID().uuidString)", isDirectory: true)

    private var songs: [Song] { [missing("a.m4a"), missing("b.m4a")] }

    /// Un morceau dont le fichier n'existe pas.
    private func missing(_ id: String) -> Song {
        Song(
            id: id, url: nowhere.appendingPathComponent(id), title: id, artist: nil, artistId: "artist:",
            album: nil, albumId: "album:|", collectionArtist: nil, duration: 1,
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
        try #require(player.reachedEnd)
    }

    /// Attend que [condition] devienne vraie, deux secondes au plus.
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<40 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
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
}
