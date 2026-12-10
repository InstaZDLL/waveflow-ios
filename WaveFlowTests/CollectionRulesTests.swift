import Foundation
import Testing
@testable import WaveFlow

/// La page d'une collection : sa ligne de description, la taille de sa
/// pochette et le repli de son en-tête. Mêmes chiffres qu'Android
/// (`CollectionScreen.kt`).
struct CollectionRulesTests {

    // MARK: - Ligne de description

    @Test func describesTheCollection() {
        let songs = [song("1", duration: 1_500), song("2", duration: 1_020)]

        #expect(collectionMetaLine(.album, songs: songs) == "Album · 2 titres · 42 min")
        #expect(collectionMetaLine(.artist, songs: songs) == "Artiste · 2 titres · 42 min")
        #expect(collectionMetaLine(.playlist, songs: [song("1", duration: 60)]) == "Playlist · 1 titre · 1 min")
    }

    /// Sans titre, pas de « Album · 0 titre » : l'état vide de la page le dit.
    @Test func saysNothingWithoutSongs() {
        #expect(collectionMetaLine(.playlist, songs: []) == nil)
    }

    // MARK: - Pochette

    /// Sur un iPhone en portrait, c'est la largeur qui borne : 62 %.
    @Test func sizesTheCoverByWidthOnAPhone() {
        #expect(CollectionCollapse.coverSide(width: 300, height: 800) == 186)
    }

    /// En paysage, le tiers de la hauteur ; sur un grand écran, 260 pt au plus.
    @Test func boundsTheCoverByHeightThenByMaximum() {
        #expect(CollectionCollapse.coverSide(width: 800, height: 400) == 128)
        #expect(CollectionCollapse.coverSide(width: 1_000, height: 1_300) == 260)
    }

    // MARK: - Repli

    @Test func collapsesOverTheCoverSide() {
        #expect(CollectionCollapse.progress(scrolled: 0, range: 200) == 0)
        #expect(CollectionCollapse.progress(scrolled: 50, range: 200) == 0.25)
        #expect(CollectionCollapse.progress(scrolled: 500, range: 200) == 1)
    }

    /// Le rebond en haut de la liste tire le contenu vers le bas : il ne
    /// replie rien, et une page pas encore mesurée non plus.
    @Test func ignoresTheTopBounceAndAnUnmeasuredPage() {
        #expect(CollectionCollapse.progress(scrolled: -40, range: 200) == 0)
        #expect(CollectionCollapse.progress(scrolled: 80, range: 0) == 0)
        #expect(CollectionCollapse.progress(scrolled: .nan, range: 200) == 0)
    }

    @Test func recedesAndFadesTheCover() {
        #expect(CollectionCollapse.coverScale(0) == 1)
        #expect(abs(CollectionCollapse.coverScale(1) - 0.88) < 1e-9)
        #expect(CollectionCollapse.coverOpacity(1) == 0.5)
    }

    /// Le nom n'entre dans la barre qu'à partir de 65 % du repli.
    @Test func showsTheBarTitleOnlyAtTheEnd() {
        #expect(CollectionCollapse.titleOpacity(0.5) == 0)
        #expect(CollectionCollapse.titleOpacity(0.65) == 0)
        #expect(abs(CollectionCollapse.titleOpacity(0.825) - 0.5) < 1e-9)
        #expect(CollectionCollapse.titleOpacity(1) == 1)
    }

    // MARK: - Fixture

    private func song(_ id: String, duration: TimeInterval) -> Song {
        Song(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(id)"),
            title: id,
            artist: "Artiste",
            artistId: "artist:a",
            album: "Album",
            albumId: "album:a",
            collectionArtist: "Artiste",
            duration: duration,
            artworkURL: nil,
            addedAt: nil,
        )
    }
}
