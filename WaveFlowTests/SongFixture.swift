import Foundation
@testable import WaveFlow

/// Un morceau de test, regroupé comme `LibraryScanner` le ferait.
///
/// Partagé par les suites de l'accueil — historique, suggestion, ajouts
/// récents —, qui ont toutes besoin de morceaux dont l'album et l'artiste se
/// regroupent pour de vrai : des clés posées à la main laisseraient passer une
/// suggestion qui confondrait deux artistes que la bibliothèque distingue.
nonisolated enum SongFixture {

    static func song(
        _ id: String,
        title: String? = nil,
        artist: String? = "Artiste",
        album: String? = "Album",
        addedAt: Date? = nil,
    ) -> Song {
        let collectionArtist = artist?.primaryArtist
        return Song(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(id)"),
            title: title ?? id,
            artist: artist,
            artistId: "artist:\((collectionArtist ?? "").groupingKey)",
            album: album,
            albumId: "album:\((album ?? "").groupingKey)|\((collectionArtist ?? "").groupingKey)",
            collectionArtist: collectionArtist,
            duration: 180,
            artworkURL: nil,
            addedAt: addedAt,
        )
    }

    /// Une bibliothèque chargée de [songs].
    static func library(_ songs: [Song]) -> Library {
        Library(isLoading: false, songs: songs)
    }

    /// Une date à [days] jours de l'instant de référence des tests.
    static func day(_ days: Double, from reference: Date = now) -> Date {
        reference.addingTimeInterval(days * 86_400)
    }

    /// L'instant de référence : le 9 décembre 2026, midi UTC.
    static let now = Date(timeIntervalSince1970: 1_796_817_600)
}
