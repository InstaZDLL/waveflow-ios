import Foundation
import Testing
@testable import WaveFlow

/// Portage de `GroupingTest` (Android).
///
/// Les identifiants de regroupement sont posés à la main plutôt que dérivés :
/// ce qui est testé ici, c'est le regroupement lui-même, pas la lecture des
/// tags — celle-ci vit dans `LibraryScanner`, qui exige AVFoundation.
struct GroupingTests {

    // MARK: - Albums

    @Test func groupsSongsByAlbum() {
        let songs = [
            song(id: "1", title: "A", albumId: "album:ep", album: "EP"),
            song(id: "2", title: "B", albumId: "album:ep", album: "EP"),
            song(id: "3", title: "C", albumId: "album:autre", album: "Autre"),
        ]

        let albums = songs.toAlbums()

        #expect(albums.count == 2)
        #expect(albums.map(\.id).sorted() == ["album:autre", "album:ep"])
        #expect(albums.first { $0.id == "album:ep" }?.trackCount == 2)
    }

    /// Le cas qui motive tout `collectionArtist` : un EP dont une piste est
    /// créditée à plusieurs artistes reste **un** album, et la carte affiche
    /// l'artiste du regroupement, pas le crédit complet de la première piste
    /// rencontrée.
    @Test func showsTheCollectionArtistNotTheFullCredit() {
        let songs = [
            song(
                id: "1",
                title: "NO PROBLEM",
                albumId: "album:na",
                album: "NA",
                artist: "NAYEON, Felix of Stray Kids",
                collectionArtist: "NAYEON",
            ),
            song(
                id: "2",
                title: "ABCD",
                albumId: "album:na",
                album: "NA",
                artist: "NAYEON",
                collectionArtist: "NAYEON",
            ),
        ]

        let albums = songs.toAlbums()

        #expect(albums.count == 1)
        #expect(albums[0].artist == "NAYEON")
    }

    @Test func sumsAlbumDurations() {
        let songs = [
            song(id: "1", title: "A", albumId: "album:x", duration: 180),
            song(id: "2", title: "B", albumId: "album:x", duration: 240.5),
        ]

        #expect(songs.toAlbums()[0].duration == 420.5)
    }

    /// Beaucoup de fichiers n'embarquent pas de pochette : l'album prend la
    /// première disponible parmi ses morceaux plutôt que celle de la première
    /// piste, qui peut être nulle.
    @Test func keepsTheFirstAvailableArtwork() {
        let artwork = URL(fileURLWithPath: "/tmp/cover.artwork")
        let songs = [
            song(id: "1", title: "A", albumId: "album:x", artworkURL: nil),
            song(id: "2", title: "B", albumId: "album:x", artworkURL: artwork),
        ]

        #expect(songs.toAlbums()[0].artworkURL == artwork)
    }

    // MARK: - Ordre

    /// Le tri commun : ni la casse, ni les accents, ni l'article ne comptent,
    /// et un album sans titre passe après tous les autres au lieu de se ranger
    /// en A.
    @Test func sortsAlbumsByTheSharedOrder() {
        let songs = [
            song(id: "1", title: "A", albumId: "album:", album: " "),
            song(id: "2", title: "B", albumId: "album:zebra", album: "zebra"),
            song(id: "3", title: "C", albumId: "album:ete", album: "Été"),
            song(id: "4", title: "D", albumId: "album:beta", album: "The Beta"),
            song(id: "5", title: "E", albumId: "album:fin", album: "Fin"),
        ]

        #expect(songs.toAlbums().map(\.title) == ["The Beta", "Été", "Fin", "zebra", "Album inconnu"])
    }

    @Test func sortsArtistsByTheSharedOrder() {
        let songs = [
            song(id: "1", title: "A", artistId: "artist:", collectionArtist: nil),
            song(id: "2", title: "B", artistId: "artist:muse", collectionArtist: "Muse"),
            song(id: "3", title: "C", artistId: "artist:les rita", collectionArtist: "Les Rita Mitsouko"),
            song(id: "4", title: "D", artistId: "artist:emilie", collectionArtist: "Émilie"),
        ]

        #expect(songs.toArtists().map(\.name) == ["Émilie", "Muse", "Les Rita Mitsouko", "Artiste inconnu"])
    }

    /// Deux disques homonymes gardent un ordre fixe, celui de leur identifiant,
    /// d'une lecture à l'autre : le regroupement passe par un dictionnaire,
    /// dont l'ordre change à chaque lancement.
    @Test func breaksTiesByIdentifier() {
        let ids = (0..<20).map { String(format: "%02d", $0) }
        let songs = ids.shuffled().map {
            song(id: $0, title: "Intro", albumId: "album:\($0)", album: "Best Of", artistId: "artist:\($0)", collectionArtist: "Duo")
        }

        #expect(songs.sortedByTitle().map(\.id) == ids)
        #expect(songs.toAlbums().map(\.id) == ids.map { "album:\($0)" })
        #expect(songs.toArtists().map(\.id) == ids.map { "artist:\($0)" })
    }

    /// Les titres gardent leur article : seuls les noms d'albums et d'artistes
    /// l'écartent.
    @Test func sortsSongsByTitleKeepingTheirArticle() {
        let songs = [
            song(id: "1", title: "The Wall"),
            song(id: "2", title: "écho"),
            song(id: "3", title: "Uno"),
            song(id: "4", title: "Eau"),
        ]

        #expect(songs.sortedByTitle().map(\.title) == ["Eau", "écho", "The Wall", "Uno"])
    }

    @Test func sortsAlbumsCaseInsensitively() {
        let songs = [
            song(id: "1", title: "A", albumId: "album:zebra", album: "zebra"),
            song(id: "2", title: "B", albumId: "album:alpha", album: "Alpha"),
            song(id: "3", title: "C", albumId: "album:beta", album: "beta"),
        ]

        #expect(songs.toAlbums().map(\.title) == ["Alpha", "beta", "zebra"])
    }

    @Test func fallsBackToUnknownAlbumWithoutATag() {
        let albums = [song(id: "1", title: "A", albumId: "album:", album: nil)].toAlbums()

        #expect(albums[0].title == "Album inconnu")
    }

    // MARK: - Artistes

    /// `albumCount` compte les albums *distincts*, pas les morceaux : un
    /// artiste avec deux albums de trois titres affiche « 2 albums ».
    @Test func countsAnArtistsDistinctAlbums() {
        let songs = [
            song(id: "1", title: "A", albumId: "album:un", artistId: "artist:x", collectionArtist: "X"),
            song(id: "2", title: "B", albumId: "album:un", artistId: "artist:x", collectionArtist: "X"),
            song(id: "3", title: "C", albumId: "album:deux", artistId: "artist:x", collectionArtist: "X"),
        ]

        let artists = songs.toArtists()

        #expect(artists.count == 1)
        #expect(artists[0].albumCount == 2)
        #expect(artists[0].trackCount == 3)
    }

    @Test func sortsArtistsCaseInsensitively() {
        let songs = [
            song(id: "1", title: "A", artistId: "artist:zaz", collectionArtist: "zaz"),
            song(id: "2", title: "B", artistId: "artist:abba", collectionArtist: "ABBA"),
        ]

        #expect(songs.toArtists().map(\.name) == ["ABBA", "zaz"])
    }

    @Test func fallsBackToUnknownArtistWithoutATag() {
        let artists = [song(id: "1", title: "A", artistId: "artist:", collectionArtist: nil)].toArtists()

        #expect(artists[0].name == "Artiste inconnu")
    }

    // MARK: - Bibliothèque

    @Test func anEmptyLibraryProducesNoGrouping() {
        let library = Library(isLoading: false, songs: [])

        #expect(library.albums.isEmpty)
        #expect(library.artists.isEmpty)
        #expect(library.isEmpty)
    }

    /// `isEmpty` ne veut pas dire « aucun morceau » mais « chargement terminé,
    /// sans erreur, et rien trouvé » — c'est ce qui distingue l'écran d'accueil
    /// vide de l'écran de chargement.
    @Test func isNotEmptyWhileLoadingNorOnError() {
        #expect(!Library(isLoading: true, songs: []).isEmpty)
        #expect(!Library(isLoading: false, songs: [], errorMessage: "boum").isEmpty)
    }

    @Test func indexesSongsByIdentifier() {
        let songs = [
            song(id: "a/1.mp3", title: "A"),
            song(id: "b/2.mp3", title: "B"),
        ]
        let library = Library(isLoading: false, songs: songs)

        #expect(library.songsByID["a/1.mp3"]?.title == "A")
        #expect(library.songsByID["inconnu"] == nil)
    }

    @Test func filtersSongsOfAnAlbumAndOfAnArtist() {
        let songs = [
            song(id: "1", title: "A", albumId: "album:un", artistId: "artist:x"),
            song(id: "2", title: "B", albumId: "album:deux", artistId: "artist:x"),
            song(id: "3", title: "C", albumId: "album:deux", artistId: "artist:y"),
        ]
        let library = Library(isLoading: false, songs: songs)

        #expect(library.songsOfAlbum("album:deux").map(\.id) == ["2", "3"])
        #expect(library.songsOfArtist("artist:x").map(\.id) == ["1", "2"])
        #expect(library.songsOfAlbum("album:absent").isEmpty)
    }

    // MARK: - Fixture

    private func song(
        id: String,
        title: String,
        albumId: String = "album:defaut",
        album: String? = "Album",
        artistId: String = "artist:defaut",
        artist: String? = "Artiste",
        collectionArtist: String? = "Artiste",
        duration: TimeInterval = 0,
        artworkURL: URL? = nil,
        addedAt: Date? = nil,
    ) -> Song {
        Song(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(id)"),
            title: title,
            artist: artist,
            artistId: artistId,
            album: album,
            albumId: albumId,
            collectionArtist: collectionArtist,
            duration: duration,
            artworkURL: artworkURL,
            addedAt: addedAt,
        )
    }
}
