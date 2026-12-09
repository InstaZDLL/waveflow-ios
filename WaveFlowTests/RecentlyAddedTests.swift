import Foundation
import Testing
@testable import WaveFlow

/// Le tri « ajout récent » et la date d'ajout d'un album.
struct RecentlyAddedTests {

    private func song(_ id: String, album: String? = "Album", addedAt: Date? = nil) -> Song {
        SongFixture.song(id, album: album, addedAt: addedAt)
    }

    private func day(_ days: Double) -> Date { SongFixture.day(days) }

    @Test func sortsSongsMostRecentlyAddedFirst() {
        let songs = [
            song("ancien", addedAt: day(-30)),
            song("récent", addedAt: day(-1)),
            song("moyen", addedAt: day(-10)),
        ]

        #expect(songs.sortedByRecentlyAdded().map(\.id) == ["récent", "moyen", "ancien"])
    }

    /// Un morceau non daté n'est pas « le plus récent » : il passe après tous
    /// les autres, comme le `0` d'Android.
    @Test func putsUndatedSongsLast() {
        let songs = [
            song("sans date", addedAt: nil),
            song("daté", addedAt: day(-400)),
        ]

        #expect(songs.sortedByRecentlyAdded().map(\.id) == ["daté", "sans date"])
    }

    /// À date égale, l'ordre de la bibliothèque (par titre) reste : un album
    /// importé d'un coup ne doit pas se mélanger.
    @Test func keepsTheLibraryOrderOnTies() {
        let same = day(-2)
        let ids = (0..<40).map { String(format: "%02d", $0) }
        let songs = ids.map { song($0, addedAt: same) } + [song("sans date A"), song("sans date B")]

        #expect(songs.sortedByRecentlyAdded().map(\.id) == ids + ["sans date A", "sans date B"])
    }

    /// Un album prend la plus récente des dates de ses morceaux : un vieil
    /// album qu'on complète remonte.
    @Test func datesAnAlbumByItsMostRecentSong() throws {
        let library = SongFixture.library([
            song("a1", album: "A", addedAt: day(-100)),
            song("a2", album: "A", addedAt: day(-1)),
            song("a3", album: "A", addedAt: nil),
            song("b1", album: "B", addedAt: day(-50)),
        ])

        let albumA = try #require(library.albums.first { $0.title == "A" })
        #expect(albumA.addedAt == day(-1))
        #expect(library.albumsByRecentlyAdded.map(\.title) == ["A", "B"])
    }

    @Test func leavesAnAlbumUndatedWhenNoneOfItsSongsIs() throws {
        let library = SongFixture.library([song("x", album: "X", addedAt: nil)])

        #expect(try #require(library.albums.first).addedAt == nil)
    }

    /// La bibliothèque tient les deux ordres prêts : l'accueil les lit à
    /// chaque rendu.
    ///
    /// Le plus récent vient en dernier dans l'ordre d'arrivée comme dans
    /// l'ordre alphabétique : sans le tri par date, aucun des deux ordres
    /// n'en ferait le premier.
    @Test func libraryPrecomputesBothOrders() {
        let library = SongFixture.library([
            song("a", album: "Ancien", addedAt: day(-9)),
            song("b", album: "Nouveau", addedAt: day(-1)),
        ])

        #expect(library.songsByRecentlyAdded.map(\.id) == ["b", "a"])
        #expect(library.albumsByRecentlyAdded.map(\.title) == ["Nouveau", "Ancien"])
    }
}
