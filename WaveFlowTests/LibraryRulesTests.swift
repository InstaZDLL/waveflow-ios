import Foundation
import Testing
@testable import WaveFlow

/// Les règles de la bibliothèque de Sonic : les tris que chaque catégorie
/// propose, le choix gardé par catégorie, les ordres eux-mêmes et les comptes.
/// Portage de `LibraryRulesTest` (Android).
struct LibraryRulesTests {

    // MARK: - Tris proposés

    @Test func offersOnlyTheSortsTheDataAllows() {
        #expect(LibraryCategory.albums.sortOrders == [.title, .artist, .recentlyAdded])
        #expect(LibraryCategory.songs.sortOrders == [.title, .artist, .recentlyAdded])
        #expect(LibraryCategory.artists.sortOrders == [.name, .trackCount])
        #expect(LibraryCategory.playlists.sortOrders.isEmpty)
    }

    @Test func listsTheCategoriesInSonicOrder() {
        #expect(LibraryCategory.allCases.map(\.label) == ["Albums", "Artistes", "Titres", "Playlists"])
    }

    // MARK: - Choix gardé par catégorie

    @Test func defaultsToTheLibraryOrder() {
        let choices = LibrarySortChoices()

        #expect(choices[.albums] == .title)
        #expect(choices[.artists] == .name)
        #expect(choices[.playlists] == nil)
    }

    /// Choisir l'ordre des albums ne touche ni aux titres, qui proposent les
    /// mêmes ordres, ni aux artistes.
    @Test func keepsTheChoicePerCategory() {
        var choices = LibrarySortChoices()

        choices[.albums] = .artist
        choices[.artists] = .trackCount

        #expect(choices[.albums] == .artist)
        #expect(choices[.songs] == .title)
        #expect(choices[.artists] == .trackCount)
    }

    /// « Ajout récent » se retient comme les autres, catégorie par catégorie.
    @Test func keepsTheRecentlyAddedChoice() {
        var choices = LibrarySortChoices()

        choices[.songs] = .recentlyAdded

        #expect(choices[.songs] == .recentlyAdded)
        #expect(choices[.albums] == .title)
    }

    /// Un ordre d'une autre catégorie ne s'écrit pas : les artistes n'ont pas
    /// d'ordre « Titre », les playlists aucun.
    @Test func ignoresAnOrderTheCategoryDoesNotOffer() {
        var choices = LibrarySortChoices()

        choices[.artists] = .title
        choices[.artists] = .recentlyAdded
        choices[.playlists] = .name

        #expect(choices[.artists] == .name)
        #expect(choices[.playlists] == nil)
    }

    // MARK: - Ordres

    /// « beta » et « Beta » sont le même artiste pour l'ordre : leurs albums se
    /// rangent entre eux par titre. Son article ne compte pas, et un album sans
    /// artiste passe après les autres.
    @Test func sortsAlbumsByArtistThenTitle() {
        let library = Library(isLoading: false, songs: [
            song("1", title: "x", album: "Zeta", albumId: "album:zeta", artist: "beta"),
            song("2", title: "x", album: "Aucun", albumId: "album:aucun", artist: nil),
            song("3", title: "x", album: "Alpha", albumId: "album:alpha", artist: "Gamma"),
            song("4", title: "x", album: "Omega", albumId: "album:omega", artist: "Beta"),
            song("5", title: "x", album: "Mu", albumId: "album:mu", artist: "The Aces"),
        ])

        #expect(library.albums(sortedBy: .artist).map(\.title) == ["Mu", "Omega", "Zeta", "Alpha", "Aucun"])
    }

    @Test func sortsSongsByArtistThenTitle() {
        let library = Library(isLoading: false, songs: [
            song("1", title: "Nuit", artist: "Bravo"),
            song("2", title: "aube", artist: "The Alpha"),
            song("3", title: "Aube", artist: "bravo"),
            song("4", title: "Zénith", artist: "Alpha"),
            song("5", title: "Avant", artist: "  "),
        ].sortedByTitle())

        // « The Alpha » suit « Alpha » : le nom entier départage avant le titre.
        #expect(library.songs(sortedBy: .artist).map(\.id) == ["4", "2", "3", "1", "5"])
    }

    /// Les plus récemment ajoutés d'abord, les titres non datés en fin.
    @Test func sortsSongsByRecentAddition() {
        let songs = [
            SongFixture.song("ancien", addedAt: SongFixture.day(-30)),
            SongFixture.song("sans date"),
            SongFixture.song("récent", addedAt: SongFixture.day(-1)),
        ]

        let library = SongFixture.library(songs)

        #expect(library.songs(sortedBy: .recentlyAdded).map(\.id) == ["récent", "ancien", "sans date"])
    }

    /// Un album se date de son dernier titre ajouté : un titre ajouté hier à
    /// un vieil album le fait remonter.
    @Test func sortsAlbumsByTheirLatestAddition() {
        let library = SongFixture.library([
            SongFixture.song("1", album: "Alpha", addedAt: SongFixture.day(-30)),
            SongFixture.song("2", album: "Brume"),
            SongFixture.song("3", album: "Milieu", addedAt: SongFixture.day(-10)),
            SongFixture.song("4", album: "Zénith", addedAt: SongFixture.day(-40)),
            SongFixture.song("5", album: "Zénith", addedAt: SongFixture.day(-1)),
        ])

        #expect(library.albums.map(\.title) == ["Alpha", "Brume", "Milieu", "Zénith"])
        #expect(library.albums(sortedBy: .recentlyAdded).map(\.title) == ["Zénith", "Milieu", "Alpha", "Brume"])
    }

    /// La bibliothèque rend ses listes dans l'ordre choisi, « ajout récent »
    /// compris.
    @Test func sortsTheLibraryListsByRecentAddition() {
        let library = SongFixture.library([
            SongFixture.song("a", album: "Alpha", addedAt: SongFixture.day(-30)),
            SongFixture.song("z", album: "Zénith", addedAt: SongFixture.day(-1)),
        ])

        #expect(library.songs(sortedBy: .recentlyAdded).map(\.id) == ["z", "a"])
        #expect(library.albums(sortedBy: .recentlyAdded).map(\.title) == ["Zénith", "Alpha"])
        #expect(library.songs(sortedBy: .title).map(\.id) == ["a", "z"])
        #expect(library.albums(sortedBy: .title).map(\.title) == ["Alpha", "Zénith"])
    }

    /// Les plus fournis d'abord ; à égalité, par nom. Les morceaux sans artiste
    /// passent après tous les autres, même les plus nombreux, mais pas un
    /// artiste dont le vrai tag dit « Artiste inconnu ».
    @Test func sortsArtistsByTrackCountThenName() {
        let library = Library(isLoading: false, songs: [
            song("1", title: "a", artist: "Céline", artistId: "artist:celine"),
            song("2", title: "b", artist: "bob", artistId: "artist:bob"),
            song("3", title: "c", artist: "bob", artistId: "artist:bob"),
            song("4", title: "d", artist: "Anna", artistId: "artist:anna"),
            song("5", title: "e", artist: nil, artistId: "artist:"),
            song("6", title: "f", artist: nil, artistId: "artist:"),
            song("7", title: "g", artist: nil, artistId: "artist:"),
            song("8", title: "h", artist: "Artiste inconnu", artistId: "artist:tag"),
        ])

        #expect(library.artists(sortedBy: .trackCount).map(\.id)
            == ["artist:bob", "artist:anna", "artist:tag", "artist:celine", "artist:"])
        #expect(library.artists(sortedBy: .name).map(\.id)
            == ["artist:anna", "artist:tag", "artist:bob", "artist:celine", "artist:"])
    }

    // MARK: - Comptes

    @Test func countsTheOpenCategory() {
        let library = Library(isLoading: false, songs: [
            song("1", title: "a", album: "A", albumId: "album:a", artist: "X", artistId: "artist:x"),
            song("2", title: "b", album: "B", albumId: "album:b", artist: "X", artistId: "artist:x"),
            song("3", title: "c", album: "B", albumId: "album:b", artist: "X", artistId: "artist:x"),
        ])

        #expect(countLabel(of: .albums, in: library, playlistCount: nil) == "2 albums")
        #expect(countLabel(of: .artists, in: library, playlistCount: nil) == "1 artiste")
        #expect(countLabel(of: .songs, in: library, playlistCount: nil) == "3 titres")
    }

    /// Rien à compter tant que la bibliothèque n'a pas de titre ou a échoué :
    /// l'état vide le dit déjà.
    @Test func saysNoCountWithoutSongs() {
        let loading = Library()
        let empty = Library(isLoading: false)
        let failed = Library(isLoading: false, errorMessage: "Illisible")

        for library in [loading, empty, failed] {
            #expect(countLabel(of: .albums, in: library, playlistCount: nil) == nil)
        }
    }

    /// Une relecture garde ses titres affichés pendant qu'elle tourne : le
    /// compte reste avec eux.
    @Test func keepsTheCountWhileRereading() {
        let rereading = Library(isLoading: true, songs: [song("1", title: "a")])

        #expect(countLabel(of: .songs, in: rereading, playlistCount: nil) == "1 titre")
    }

    /// Les playlists se comptent à part : elles existent même quand la
    /// bibliothèque est vide, et ne se disent pas tant qu'il n'y en a aucune.
    @Test func countsPlaylistsApartFromTheLibrary() {
        let empty = Library(isLoading: false)

        #expect(countLabel(of: .playlists, in: empty, playlistCount: 2) == "2 playlists")
        #expect(countLabel(of: .playlists, in: empty, playlistCount: 1) == "1 playlist")
        #expect(countLabel(of: .playlists, in: empty, playlistCount: 0) == nil)
        #expect(countLabel(of: .playlists, in: empty, playlistCount: nil) == nil)
    }

    @Test func listsPlaylistsOnlyOnceRead() {
        #expect(PlaylistListing(isLoading: true, errorMessage: nil, count: 0) == .loading)
        #expect(PlaylistListing(isLoading: false, errorMessage: nil, count: 0) == .empty)
        #expect(PlaylistListing(isLoading: false, errorMessage: nil, count: 2) == .list(count: 2))
        #expect(PlaylistListing(isLoading: false, errorMessage: nil, count: 2).count == 2)
        #expect(PlaylistListing(isLoading: true, errorMessage: nil, count: 0).count == nil)
        #expect(PlaylistListing(isLoading: false, errorMessage: nil, count: 0).count == nil)
    }

    @Test func showsTheFailureRatherThanStalePlaylists() {
        let listing = PlaylistListing(isLoading: false, errorMessage: "Disque plein", count: 2)

        #expect(listing == .failed("Disque plein"))
        #expect(listing.count == nil)
    }

    @Test func keepsThePlaylistsWhileRereading() {
        let listing = PlaylistListing(isLoading: true, errorMessage: nil, count: 2)

        #expect(listing == .list(count: 2))
        #expect(listing.count == 2)
    }

    @Test func summarisesAnArtist() {
        let artist = Artist(id: "a", name: "A", albumCount: 2, trackCount: 9, artworkURL: nil, isUnknown: false)

        #expect(artistSummary(artist) == "2 albums · 9 titres")
    }

    /// Les milliers séparés par une espace insécable : « 1 031 titres », pas
    /// « 1031 titres » — ni la fine (U+202F), que DM Sans n'a pas et qui
    /// s'affichait sans largeur.
    @Test func groupsThousandsWithANoBreakSpace() {
        #expect(formatCount(0) == "0")
        #expect(formatCount(999) == "999")
        #expect(formatCount(1_000) == "1\u{00A0}000")
        #expect(formatCount(1_031) == "1\u{00A0}031")
        #expect(formatCount(1_234_567) == "1\u{00A0}234\u{00A0}567")
        #expect(formatCount(-12_345) == "-12\u{00A0}345")
    }

    /// Les quatre libellés de compte de la bibliothèque — titres, albums,
    /// artistes, playlists — passent par ce formateur.
    @Test func groupsThousandsInEveryCountLabel() {
        #expect(trackCountLabel(1_031) == "1\u{00A0}031 titres")
        #expect(albumCountLabel(1_000) == "1\u{00A0}000 albums")
        #expect(artistCountLabel(2_500) == "2\u{00A0}500 artistes")
        #expect(playlistCountLabel(1_200) == "1\u{00A0}200 playlists")
    }

    // MARK: - Grille

    /// Deux colonnes sur un iPhone (353 pt utiles sur un 17 Pro) ; trois dès
    /// que trois tuiles de 150 pt et leurs deux écarts tiennent (474 pt).
    @Test func laysAlbumsInTwoColumnsOnAPhone() {
        #expect(LibraryGrid.columns(forWidth: 353) == 2)
        #expect(LibraryGrid.columns(forWidth: 473) == 2)
        #expect(LibraryGrid.columns(forWidth: 474) == 3)
    }

    /// Jamais moins de deux, même sur une largeur pas encore mesurée.
    @Test func neverDropsBelowTwoColumns() {
        #expect(LibraryGrid.columns(forWidth: 100) == 2)
        #expect(LibraryGrid.columns(forWidth: 0) == 2)
    }

    /// Aux tailles d'accessibilité, une colonne sur un iPhone, même le plus
    /// large (393 pt utiles sur un 17 Pro Max) ; deux dès que deux tuiles de
    /// 300 pt et leur écart tiennent (612 pt), jamais zéro.
    @Test func laysAlbumsInOneColumnAtAccessibilitySizes() {
        #expect(LibraryGrid.columns(forWidth: 353, accessibilitySize: true) == 1)
        #expect(LibraryGrid.columns(forWidth: 393, accessibilitySize: true) == 1)
        #expect(LibraryGrid.columns(forWidth: 611, accessibilitySize: true) == 1)
        #expect(LibraryGrid.columns(forWidth: 612, accessibilitySize: true) == 2)
        #expect(LibraryGrid.columns(forWidth: 0, accessibilitySize: true) == 1)
    }

    // MARK: - Pochettes

    /// La vignette d'un titre sans pochette prend la teinte de son album ;
    /// sans album (ou un album blanc), celle de son propre titre.
    @Test func seedsASongArtworkWithItsAlbum() {
        #expect(song("1", title: "Nuit", album: "Cœur").artworkSeed == "Cœur")
        #expect(song("2", title: "Nuit", album: nil).artworkSeed == "Nuit")
        #expect(song("3", title: "Nuit", album: "  ").artworkSeed == "Nuit")
    }

    // MARK: - Fixture

    private func song(
        _ id: String,
        title: String,
        album: String? = "Album",
        albumId: String = "album:defaut",
        artist: String? = "Artiste",
        artistId: String = "artist:defaut",
        duration: TimeInterval = 0,
    ) -> Song {
        Song(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(id)"),
            title: title,
            artist: artist,
            artistId: artistId,
            album: album,
            albumId: albumId,
            collectionArtist: artist,
            duration: duration,
            artworkURL: nil,
            addedAt: nil,
        )
    }
}
