import Foundation

// Les règles de la page d'une collection — album, artiste, playlist — qui ne
// dessinent rien : sa ligne de description, la taille de sa pochette, le
// repli de l'en-tête au défilement. Mêmes chiffres que `CollectionScreen.kt`
// sur Android ; elles s'éprouvent dans le harnais Linux.

/// Ce qu'est une page de collection : elle le dit en tête de sa ligne
/// (« Album · 9 titres · 42 min ») et choisit sa pochette — un artiste est un
/// disque, partout.
nonisolated enum CollectionKind: Sendable {
    case album, artist, playlist

    var label: String {
        switch self {
        case .album: "Album"
        case .artist: "Artiste"
        case .playlist: "Playlist"
        }
    }
}

/// « Album · 9 titres · 42 min » : ce qu'est la page, et ce qu'elle tient.
/// `nil` sans titre — ni « Album · 0 titre », ni Lire : l'état vide dessous
/// le dit.
nonisolated func collectionMetaLine(_ kind: CollectionKind, songs: [Song]) -> String? {
    collectionMetaLine(kind, count: songs.count, duration: songs.reduce(0) { $0 + $1.duration })
}

/// La même ligne, à partir d'un compte et d'une durée totale : celle d'un
/// album du serveur, dont les pistes ne sont pas des `Song` (RFC-003).
nonisolated func collectionMetaLine(_ kind: CollectionKind, count: Int, duration: TimeInterval) -> String? {
    guard count > 0 else { return nil }
    return [kind.label, trackCountLabel(count), formatTotalDuration(duration)].joined(separator: " · ")
}

/// La géométrie du repli de l'en-tête.
nonisolated enum CollectionCollapse {

    /// Le côté de la pochette de l'en-tête : 62 % de la largeur, bornée par le
    /// tiers de la hauteur et par 260 pt — sur un iPhone, plusieurs pistes se
    /// voient dès l'ouverture, au-dessus du mini-lecteur.
    static func coverSide(width: Double, height: Double) -> Double {
        min(width * coverWidthShare, height * coverHeightShare, coverMax)
    }

    /// Où en est le repli, de 0 à 1, quand la page a défilé de [scrolled]
    /// points et que le repli se fait sur [range] points — le côté de la
    /// pochette. Un rebond en haut (défilement négatif) ne replie rien.
    static func progress(scrolled: Double, range: Double) -> Double {
        guard range > 0, scrolled.isFinite else { return 0 }
        return min(max(scrolled / range, 0), 1)
    }

    /// L'échelle de la pochette : elle recule de 12 % au bout du repli.
    static func coverScale(_ progress: Double) -> Double { 1 - coverScaleLoss * progress }

    /// L'opacité de la pochette : elle pâlit de moitié au bout du repli.
    static func coverOpacity(_ progress: Double) -> Double { 1 - coverFade * progress }

    /// L'opacité du nom dans la barre : nulle jusqu'à 65 % du repli, pleine au
    /// bout. Sur la fin, il se voit un instant en même temps que celui de
    /// l'en-tête, qui passe sous la barre — c'est voulu, comme sur Android :
    /// le nom ne disparaît jamais tout à fait de l'écran.
    static func titleOpacity(_ progress: Double) -> Double {
        min(max((progress - titleFrom) / (1 - titleFrom), 0), 1)
    }

    static let coverWidthShare = 0.62
    static let coverHeightShare = 0.32
    static let coverMax = 260.0
    static let coverScaleLoss = 0.12
    static let coverFade = 0.5
    static let titleFrom = 0.65
}
