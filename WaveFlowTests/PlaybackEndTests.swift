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
        PlaybackController(history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()))
    }

    /// Signale la fin de [item], puis laisse la file principale, où
    /// l'observateur est posé, la traiter.
    private func finish(_ item: AVPlayerItem?) async throws {
        NotificationCenter.default.post(name: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        try await Task.sleep(for: .milliseconds(200))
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

        try await finish(player.currentItem)

        #expect(player.currentSong?.id == "b.m4a")
    }

    /// Une fin livrée en retard, celle d'un item déjà remplacé, ne fait pas
    /// avancer la file depuis le nouveau.
    @Test func ignoresTheEndOfAnotherItem() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 0)

        try await finish(AVPlayerItem(url: nowhere.appendingPathComponent("autre.m4a")))

        #expect(player.currentSong?.id == "a.m4a")
        #expect(!player.reachedEnd)
    }

    @Test func endsTheQueueWhenTheLastSongFinishes() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)

        try await finish(player.currentItem)

        #expect(player.reachedEnd)
        #expect(player.currentSong?.id == "b.m4a")
    }

    /// Le retour au début que fait l'arrêt ne vaut pas un saut : « suivant »
    /// sur une file au bout l'y laisse.
    @Test func skippingOnAnEndedQueueKeepsItEnded() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)
        try await finish(player.currentItem)

        player.skipNext()

        #expect(player.reachedEnd)
    }

    @Test func loadingASongLeavesTheEnd() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)
        try await finish(player.currentItem)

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
        try await finish(player.currentItem)
        #expect(player.reachedEnd)

        player.togglePlayPause()
        try await waitUntil { player.isPlaying }

        #expect(player.isPlaying)
        #expect(!player.reachedEnd)
    }

    @Test func seekingLeavesTheEnd() async throws {
        let player = makePlayer()
        player.play(songs, startIndex: 1)
        try await finish(player.currentItem)

        player.seek(to: 1)

        #expect(!player.reachedEnd)
    }
}
