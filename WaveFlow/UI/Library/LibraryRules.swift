import Foundation

// Les règles de la bibliothèque qui ne dessinent rien : les catégories du
// sélecteur, les tris, les comptes. Elles se calculent sans écran, et
// s'éprouvent dans le harnais Linux — même partage que `LibraryRules.kt` sur
// Android.

/// Les pastilles de la bibliothèque, dans l'ordre de Sonic Editorial.
///
/// Une catégorie est un état de l'écran, pas une route : iOS n'a pas la mort
/// de processus d'Android à traverser, et la pile de navigation reste celle
/// des pages qu'on ouvre depuis la catégorie.
nonisolated enum LibraryCategory: String, CaseIterable, Identifiable, Sendable {
    case albums, artists, songs, playlists

    var id: Self { self }

    var label: String {
        switch self {
        case .albums: "Albums"
        case .artists: "Artistes"
        case .songs: "Titres"
        case .playlists: "Playlists"
        }
    }

    /// Les ordres que propose la catégorie, le premier étant celui par défaut :
    /// l'ordre de la bibliothèque. Seuls ceux que les données permettent.
    /// Aucun pour les playlists, que l'utilisateur range lui-même.
    ///
    /// « Ajout récent » aux albums et aux titres, en troisième position comme
    /// sur Android (`sortOrdersFor`) ; pas aux artistes, qu'Android ne date
    /// pas non plus.
    var sortOrders: [LibrarySortOrder] {
        switch self {
        case .albums, .songs: [.title, .artist, .recentlyAdded]
        case .artists: [.name, .trackCount]
        case .playlists: []
        }
    }
}

/// Un ordre de tri de la bibliothèque.
nonisolated enum LibrarySortOrder: String, Sendable {
    case title, artist, recentlyAdded, name, trackCount

    var label: String {
        switch self {
        case .title: "Titre"
        case .artist: "Artiste"
        case .recentlyAdded: "Ajout récent"
        case .name: "Nom"
        case .trackCount: "Nombre de titres"
        }
    }
}

/// Le tri choisi, gardé **par catégorie** : passer des albums aux artistes et
/// revenir retrouve l'ordre laissé.
nonisolated struct LibrarySortChoices: Equatable, Sendable {

    private var chosen: [LibraryCategory: LibrarySortOrder] = [:]

    /// L'ordre retenu pour [category] : celui choisi, sinon celui par
    /// défaut ; `nil` pour une catégorie sans tri. Écrire un ordre qui
    /// n'appartient pas à la catégorie n'a pas d'effet : rien d'étranger
    /// n'est jamais retenu.
    subscript(category: LibraryCategory) -> LibrarySortOrder? {
        get { chosen[category] ?? category.sortOrders.first }
        set {
            guard let newValue, category.sortOrders.contains(newValue) else { return }
            chosen[category] = newValue
        }
    }
}

// MARK: - Tris

/// Le dernier tri d'une catégorie, rendu tel quel tant que ni ses éléments ni
/// l'ordre ne changent.
///
/// Le corps de la bibliothèque se relit plus souvent que la bibliothèque ne
/// change : `RootView` suit le morceau courant pour poser le mini-lecteur, et
/// ses liaisons neuves font relire l'écran à chaque morceau qui passe.
/// Retrier des milliers de titres à chaque fois n'apprendrait rien. La
/// comparaison, elle, s'arrête au premier pas quand le tableau est le même
/// (`==` sur `Array` compare d'abord le stockage).
final class SortMemo<Element: Equatable> {

    private var last: (elements: [Element], order: LibrarySortOrder, sorted: [Element])?

    func sorted(
        _ elements: [Element],
        by order: LibrarySortOrder,
        using sort: ([Element], LibrarySortOrder) -> [Element],
    ) -> [Element] {
        if let last, last.order == order, last.elements == elements {
            return last.sorted
        }
        let sorted = sort(elements, order)
        last = (elements, order, sorted)
        return sorted
    }
}

/// Deux chaînes dans l'ordre de la bibliothèque : insensible à la casse,
/// comme le regroupement (`Grouping.swift`).
private nonisolated func ascending(_ lhs: String, _ rhs: String) -> ComparisonResult {
    lhs.localizedCaseInsensitiveCompare(rhs)
}

nonisolated extension Array where Element == Album {

    /// Les albums dans l'ordre [order]. Par titre, l'ordre de la bibliothèque,
    /// rendu tel quel ; par artiste, les albums d'un même artiste par titre ;
    /// par ajout, le plus récent d'abord, celui de son dernier titre ajouté
    /// (`Grouping`), comme le `addedAtMs` d'un album Android.
    func sorted(by order: LibrarySortOrder) -> [Album] {
        switch order {
        case .artist:
            sorted {
                let byArtist = ascending($0.displayArtist, $1.displayArtist)
                return byArtist == .orderedSame
                    ? ascending($0.title, $1.title) == .orderedAscending
                    : byArtist == .orderedAscending
            }
        case .recentlyAdded:
            sortedByRecentlyAdded()
        case .title, .name, .trackCount:
            self
        }
    }
}

nonisolated extension Array where Element == Song {

    /// Les titres dans l'ordre [order] ; par titre, celui de la bibliothèque ;
    /// par ajout, le plus récent d'abord.
    func sorted(by order: LibrarySortOrder) -> [Song] {
        switch order {
        case .artist:
            sorted {
                let byArtist = ascending($0.displayArtist, $1.displayArtist)
                return byArtist == .orderedSame
                    ? ascending($0.title, $1.title) == .orderedAscending
                    : byArtist == .orderedAscending
            }
        case .recentlyAdded:
            sortedByRecentlyAdded()
        case .title, .name, .trackCount:
            self
        }
    }
}

nonisolated extension Array where Element == Artist {

    /// Les artistes dans l'ordre [order] ; par nom, celui de la bibliothèque.
    /// Par nombre de titres, les plus fournis d'abord, et à égalité par nom :
    /// le tri de Swift n'est pas garanti stable, l'ordre ne doit pas dépendre
    /// de lui.
    func sorted(by order: LibrarySortOrder) -> [Artist] {
        switch order {
        case .trackCount:
            sorted {
                $0.trackCount == $1.trackCount
                    ? ascending($0.name, $1.name) == .orderedAscending
                    : $0.trackCount > $1.trackCount
            }
        case .title, .artist, .recentlyAdded, .name:
            self
        }
    }
}

nonisolated extension Library {

    /// Les albums de la bibliothèque dans l'ordre [order]. « Ajout récent »
    /// reprend l'ordre que `Library` tient déjà pour l'accueil, calculé une
    /// fois à son `init`, plutôt que de retrier.
    func albums(sortedBy order: LibrarySortOrder) -> [Album] {
        order == .recentlyAdded ? albumsByRecentlyAdded : albums.sorted(by: order)
    }

    /// Les titres de la bibliothèque dans l'ordre [order], « ajout récent »
    /// repris de `Library` comme pour les albums.
    func songs(sortedBy order: LibrarySortOrder) -> [Song] {
        order == .recentlyAdded ? songsByRecentlyAdded : songs.sorted(by: order)
    }
}

// MARK: - Comptes

/// « 1 artiste », « 3 artistes ».
nonisolated func artistCountLabel(_ count: Int) -> String {
    count <= 1 ? "\(formatCount(count)) artiste" : "\(formatCount(count)) artistes"
}

/// « 1 playlist », « 2 playlists ».
nonisolated func playlistCountLabel(_ count: Int) -> String {
    count <= 1 ? "\(formatCount(count)) playlist" : "\(formatCount(count)) playlists"
}

/// « 2 albums · 9 titres » : la seconde ligne d'un artiste.
nonisolated func artistSummary(_ artist: Artist) -> String {
    "\(albumCountLabel(artist.albumCount)) · \(trackCountLabel(artist.trackCount))"
}

/// Ce que la pastille « Playlists » montre, tiré de l'état de leur stockage.
/// Une seule décision pour la liste (`PlaylistRows`) et pour son compte :
/// prises chacune de leur côté, la rangée annonçait « 2 playlists » au-dessus
/// de « Playlists illisibles », et disparaissait pendant une relecture qui
/// laisse la liste affichée.
nonisolated enum PlaylistListing: Equatable {
    case loading
    case failed(String)
    case empty
    case list(count: Int)

    init(isLoading: Bool, errorMessage: String?, count: Int) {
        // La première lecture seulement : une relecture (« Réessayer ») avec
        // des playlists déjà là garde la liste — et son compte.
        if isLoading && count == 0 {
            self = .loading
        } else if let errorMessage {
            self = .failed(errorMessage)
        } else if count == 0 {
            self = .empty
        } else {
            self = .list(count: count)
        }
    }

    /// Le nombre de playlists affichées, `nil` quand la pastille montre un
    /// état plutôt que la liste.
    var count: Int? {
        if case .list(let count) = self { count } else { nil }
    }
}

/// Le compte de la catégorie ouverte, pour la rangée du tri : rien tant que la
/// bibliothèque n'a aucun titre ou a échoué — l'état vide le dit déjà. Une
/// relecture (`isLoading` avec des titres déjà là, après « Réessayer ») garde
/// le compte : la liste reste affichée, son compte aussi.
///
/// Les playlists se comptent à part ([playlistCount], celui de
/// `PlaylistListing`, `nil` quand la pastille montre un état) : elles ne
/// viennent pas de la bibliothèque, et en ont même quand elle est vide.
nonisolated func countLabel(
    of category: LibraryCategory,
    in library: Library,
    playlistCount: Int?,
) -> String? {
    if category == .playlists {
        return playlistCount.flatMap { $0 > 0 ? playlistCountLabel($0) : nil }
    }
    // Un échec vide la bibliothèque (`LibraryStore`) : sans titre, rien à
    // compter, que la lecture ait échoué, tourne encore ou n'ait rien trouvé.
    guard !library.songs.isEmpty else { return nil }
    switch category {
    case .albums: return albumCountLabel(library.albums.count)
    case .artists: return artistCountLabel(library.artists.count)
    case .songs: return trackCountLabel(library.songs.count)
    case .playlists: return nil
    }
}

// MARK: - Grille

/// La grille d'albums : des tuiles de 150 pt au moins, deux colonnes au moins
/// — sauf aux tailles d'accessibilité de Dynamic Type.
nonisolated enum LibraryGrid {

    static let spacing = 12.0
    static let minTileWidth = 150.0

    /// La tuile la plus étroite aux tailles d'accessibilité : à deux colonnes
    /// de 150 pt, le nom d'un album se coupait au milieu d'un mot
    /// (« Dough / nut », vu au simulateur en
    /// `accessibility-extra-extra-extra-large`). Android garde deux colonnes,
    /// mais sa police plafonne à 2×, celle d'iOS va au-delà.
    static let minAccessibleTileWidth = 300.0

    /// Le nombre de colonnes pour [width] points utiles (la gouttière ôtée) :
    /// deux sur un iPhone, en portrait comme sous la plus grande gouttière ;
    /// davantage dès que des tuiles de 150 pt tiennent — en paysage, sur un
    /// iPad. Aux tailles d'accessibilité ([accessibilitySize]), une seule
    /// colonne sur un iPhone en portrait, davantage dès que des tuiles de
    /// 300 pt tiennent.
    static func columns(forWidth width: Double, accessibilitySize: Bool = false) -> Int {
        let tile = accessibilitySize ? minAccessibleTileWidth : minTileWidth
        return max(accessibilitySize ? 1 : 2, Int((width + spacing) / (tile + spacing)))
    }
}

// MARK: - Pochettes

nonisolated extension Song {

    /// La graine de la pochette de secours d'un titre : son album, comme
    /// Android (`coverSeed = song.album ?: song.title`). Sans pochette, la
    /// vignette d'un titre a ainsi la teinte de la tuile de son album ; sans
    /// album, son propre titre la distingue des autres.
    var artworkSeed: String { album?.nonBlank ?? title }
}
