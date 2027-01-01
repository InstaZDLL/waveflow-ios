import SwiftUI

/// Une ligne de titre branchée sur le lecteur : `TrackRow`, le morceau courant
/// lu ici.
///
/// La lecture de `currentSong` vit dans la ligne et non dans l'écran : c'est
/// la ligne qui suit le morceau courant. L'écran se relit quand même à chaque
/// morceau, par `RootView` qui pose le mini-lecteur ; ses listes, déjà rangées
/// dans `Library`, ne se retrient pas pour autant.
///
/// Le même menu ([menu]) sert au « ⋯ » et à l'appui long (`contextMenu`) :
/// deux chemins vers les mêmes actions, comme le veut la spec iOS (§ 6).
struct LibraryTrackRow<MenuItems: View>: View {

    let song: Song
    /// La seconde ligne ; `nil` quand elle répéterait l'en-tête de la page.
    var subtitle: String?
    /// La vignette ; masquée sur la page d'un album, où elle se répéterait.
    var showsArtwork = true
    let play: () -> Void
    @ViewBuilder var menu: () -> MenuItems

    @Environment(PlaybackController.self) private var player

    var body: some View {
        TrackRow(
            title: song.title,
            subtitle: subtitle,
            duration: song.duration,
            isCurrent: player.currentSong?.id == song.id,
            artwork: showsArtwork ? (url: song.artworkURL, seed: song.artworkSeed) : nil,
            action: play,
            menu: menu,
        )
        .contextMenu(menuItems: menu)
    }
}

/// Une ligne de collection : la vignette (une pochette, ou le disque d'un
/// artiste), le nom, une seconde ligne — l'artiste d'un album, « 2 albums ·
/// 9 titres », le compte d'une playlist ; aucune quand il n'y a rien à dire,
/// comme pour un artiste trouvé sur le serveur, dont la recherche ne compte
/// pas les albums. 56 pt au moins, comme `TrackRow`.
///
/// Un bouton plutôt qu'un `NavigationLink` : le lien de `List` ajoute son
/// chevron, que Sonic n'a pas, et la ligne s'ouvre par `openRoute` comme une
/// tuile.
struct CollectionRow: View {

    enum Picture {
        case artwork(URL?, seed: String)
        case portrait(name: String, URL?)
    }

    let picture: Picture
    let title: String
    let subtitle: String?
    /// `nil` pour une ligne inerte : une playlist que le serveur n'a pas
    /// encore rendue.
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { summary }
                .buttonStyle(.plain)
        } else {
            summary
                .accessibilityElement(children: .combine)
        }
    }

    private var summary: some View {
        HStack(spacing: 12) {
            switch picture {
            case .artwork(let url, let seed):
                Artwork(url: url, seed: seed)
                    .frame(width: SonicSpacing.rowThumbnail, height: SonicSpacing.rowThumbnail)
            case .portrait(let name, let url):
                ArtistPortrait(name: name, artworkURL: url)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .sonicFont(.trackTitle)
                    .foregroundStyle(Color.sonicInk)
                    .sonicLineLimit()
                if let subtitle {
                    Text(subtitle)
                        .sonicFont(.body)
                        .foregroundStyle(Color.sonicInk2)
                        .sonicLineLimit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            // Le séparateur de `List` s'aligne sur le premier texte de la
            // ligne : ici, l'initiale du disque d'un artiste, ou rien
            // pour une pochette. Ancré sur le nom, il tombe au même
            // endroit sur chaque ligne, comme sous `TrackRow`.
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .frame(minHeight: SonicSpacing.rowHeight)
        .contentShape(.rect)
    }
}

extension View {

    /// Une ligne de liste de Sonic : la toile dessous (`sonicRow()`), et la
    /// gouttière de la page de part et d'autre.
    func sonicListRow(gutter: CGFloat) -> some View {
        listRowInsets(EdgeInsets(top: 0, leading: gutter, bottom: 0, trailing: gutter))
            .sonicRow()
    }

    /// Une ligne de liste qui n'est pas une ligne : un titre, un sélecteur,
    /// une grille. Ni séparateur, ni marge de liste — elle pose les siennes.
    func sonicListBlock() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

extension GeometryProxy {

    /// La largeur offerte au contenu : celle de la vue, moins les marges de
    /// sécurité latérales. En paysage, une `List` s'étend sous l'encoche et
    /// le coin arrondi mais y retient ses lignes : compter ces marges
    /// donnerait une colonne de trop à la grille d'albums, et des tuiles sous
    /// leurs 150 pt.
    var contentWidth: Double {
        size.width - safeAreaInsets.leading - safeAreaInsets.trailing
    }
}
