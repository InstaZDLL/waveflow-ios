import Foundation
import Testing
@testable import WaveFlow

/// « Reprendre » et « Écoutés récemment », tirés de l'historique et relus dans
/// la bibliothèque.
struct ResumeTests {

    private func song(_ id: String, album: String) -> Song { SongFixture.song(id, album: album) }

    /// Une écoute par morceau, la première de la liste étant la plus récente.
    private func history(_ ids: [String]) -> [PlayHistoryEntry] {
        ids.enumerated().map { index, id in
            PlayHistoryEntry(songID: id, lastPlayedAt: SongFixture.day(-Double(index)), playCount: 1)
        }
    }

    private let library = SongFixture.library([
        SongFixture.song("a1", album: "A"),
        SongFixture.song("a2", album: "A"),
        SongFixture.song("b1", album: "B"),
        SongFixture.song("c1", album: "C"),
    ])

    @Test func resumesTheLastPlayedSongInItsAlbum() throws {
        let resume = try #require(library.resume(from: history(["b1", "a1"])))

        #expect(resume.song.id == "b1")
        #expect(resume.album?.title == "B")
    }

    /// Un fichier effacé depuis ne se relance pas : la reprise passe à
    /// l'écoute d'avant.
    @Test func skipsSongsNoLongerInTheLibrary() {
        #expect(library.resume(from: history(["effacé", "c1"]))?.song.id == "c1")
    }

    @Test func hasNothingToResumeWithoutHistory() {
        #expect(library.resume(from: []) == nil)
        #expect(library.resume(from: history(["effacé"])) == nil)
    }

    /// Les albums de l'historique, dans l'ordre d'écoute, chacun une fois.
    @Test func listsEachRecentlyPlayedAlbumOnce() {
        let albums = library.recentlyPlayedAlbums(from: history(["a1", "b1", "a2", "c1"]))

        #expect(albums.map(\.title) == ["A", "B", "C"])
    }

    /// L'album de la reprise, déjà sur sa carte, ne revient pas dans la rangée
    /// — et la rangée garde sa borne malgré lui.
    @Test func leavesOutTheResumedAlbum() {
        let entries = history(["a1", "b1", "c1"])
        let resumed = library.resume(from: entries)?.album?.id

        let albums = library.recentlyPlayedAlbums(from: entries, excluding: resumed, limit: 2)

        #expect(albums.map(\.title) == ["B", "C"])
    }

    @Test func stopsAtTheLimit() {
        #expect(library.recentlyPlayedAlbums(from: history(["a1", "b1", "c1"]), limit: 2).map(\.title) == ["A", "B"])
    }

    /// Comme sur Android, seules les 21 dernières écoutes comptent, même quand
    /// la rangée n'est pas pleine : au-delà, ce n'est plus « récemment ».
    @Test func looksOnlyAtTheTwentyOneLastPlays() {
        let forgotten = (1...19).map { "effacé \($0)" }
        let entries = history(["a1", "a2"] + forgotten + ["c1"])
        #expect(entries.count == 22)

        #expect(library.recentlyPlayedAlbums(from: entries).map(\.title) == ["A"])
    }

    @Test func ignoresSongsNoLongerInTheLibrary() {
        #expect(library.recentlyPlayedAlbums(from: history(["effacé", "c1"])).map(\.title) == ["C"])
    }
}
