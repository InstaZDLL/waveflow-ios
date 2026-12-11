import SwiftUI

/// L'onglet Bibliothèque de Sonic Editorial : un vrai navigateur de musique
/// (spec Android, « Bibliothèque »).
///
/// Le titre d'écran, les pastilles Albums · Artistes · Titres · Playlists,
/// la rangée du compte et du tri, puis la catégorie ouverte : les albums en
/// grille, les artistes, les titres et les playlists en lignes de 56 pt. Une
/// seule surface qui défile — une `List`, pour ses lignes recyclées sur des
/// milliers de titres, ses balayages et ses menus — et des clés stables : les
/// identifiants des albums, artistes, titres et playlists.
///
/// La catégorie et les tris vivent dans `RootView`, comme la pile : poser le
/// mini-lecteur change l'identité du `TabView`, et un état tenu ici
/// ramènerait aux albums au premier morceau lancé.
struct LibraryScreen: View {

    /// Pile détenue par `RootView` — voir le commentaire là-bas.
    @Binding var path: NavigationPath
    @Binding var category: LibraryCategory
    @Binding var sortChoices: LibrarySortChoices

    /// Morceau dont la feuille « ajouter à une playlist » est ouverte.
    @State private var songToAdd: Song?
    @State private var playlistEditor = PlaylistEditor()

    var body: some View {
        // La page est une vue à part, posée *dans* la pile : c'est là que
        // `BrowseStack` met `openRoute`, que tuiles et lignes appellent.
        BrowseStack(path: $path) {
            LibraryPage(
                category: $category,
                sortChoices: $sortChoices,
                songToAdd: $songToAdd,
                playlistEditor: playlistEditor,
            )
        }
        .sheet(item: $songToAdd) { AddToPlaylistSheet(song: $0) }
        .playlistEditing(playlistEditor)
    }
}

/// Le contenu de l'onglet, sous la pile.
private struct LibraryPage: View {

    @Binding var category: LibraryCategory
    @Binding var sortChoices: LibrarySortChoices
    @Binding var songToAdd: Song?
    let playlistEditor: PlaylistEditor

    @Environment(LibraryStore.self) private var store
    @Environment(PlaylistStore.self) private var playlistStore
    @Environment(PlaybackController.self) private var player
    @Environment(\.requestImport) private var requestImport
    @Environment(\.openRoute) private var openRoute
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var scroll = ScrollCollapse()
    @State private var width = 0.0
    /// La hauteur du titre d'écran, marge du haut comprise : le nom entre
    /// dans la barre une fois ce titre passé dessous. Mesurée, parce qu'elle
    /// suit la taille du texte — plus de 70 pt, parfois deux lignes, aux
    /// tailles d'accessibilité.
    @State private var titleHeight = 48.0
    @State private var albumSort = SortMemo<Album>()
    @State private var artistSort = SortMemo<Artist>()
    @State private var songSort = SortMemo<Song>()

    var body: some View {
        list
            .sonicPage()
            .collapsingBarTitle("Bibliothèque", scroll: scroll)
            .navigationTitle("Bibliothèque")
            .navigationBarTitleDisplayMode(.inline)
            .sourcePicker()
            .toolbar { toolbar }
    }

    private var gutter: CGFloat { SonicSpacing.gutter(forWidth: width) }

    private var list: some View {
        List {
            Text("Bibliothèque")
                .sonicFont(.screenTitle)
                .foregroundStyle(Color.sonicInk)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { titleHeight = $0 }
                .padding(.horizontal, gutter)
                .sonicListBlock()

            CategorySelector(items: LibraryCategory.allCases, selection: $category, label: \.label, gutter: gutter)
                .padding(.vertical, 4)
                .sonicListBlock()

            if let count = countLabel(of: category, in: store.library, playlistCount: playlistCount) {
                sortRow(count)
                    .padding(.horizontal, gutter)
                    .sonicListBlock()
            }

            content
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 1)
        .onGeometryChange(for: Double.self) { $0.contentWidth } action: { width = $0 }
        // Le nom n'entre dans la barre qu'une fois le titre d'écran passé
        // dessous.
        .trackCollapse(scroll, over: titleHeight)
    }

    /// Le compte des playlists, s'il y a lieu. Le stockage n'est lu que sous
    /// leur pastille : ailleurs, ajouter un titre à une playlist ne relit
    /// pas la page.
    private var playlistCount: Int? {
        guard category == .playlists else { return nil }
        return PlaylistListing(
            isLoading: playlistStore.isLoading,
            errorMessage: playlistStore.errorMessage,
            count: playlistStore.playlists.count,
        ).count
    }

    // MARK: - Compte et tri

    /// La rangée sous le sélecteur : le compte de la catégorie à gauche, son
    /// tri à droite — un menu des ordres que les données permettent. Sous
    /// « Playlists », qui n'a pas de tri, la place sert à en créer une. Sans
    /// compte (rien à lister), pas de rangée : l'état vide dessous le dit, et
    /// propose lui-même ce qu'on peut faire.
    private func sortRow(_ count: String) -> some View {
        let label = Text(count)
            .sonicFont(.smallMeta)
            .foregroundStyle(Color.sonicInk3)
        // Côte à côte tant que les deux tiennent sur une ligne ; aux tailles
        // d'accessibilité, la commande passe sous le compte plutôt que de le
        // couper en plein mot. Côte à côte, elle se sert d'abord : le compte,
        // extensible, partagerait sinon la largeur et couperait « Nouvelle
        // playlist » avec de la place libre à côté.
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label.frame(maxWidth: .infinity, alignment: .leading)
                sortControl.layoutPriority(1)
            }
            VStack(alignment: .leading, spacing: 4) {
                label
                sortControl
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 40)
    }

    @ViewBuilder
    private var sortControl: some View {
        if let order = sortChoices[category], category.sortOrders.count > 1 {
            sortMenu(order)
        } else if category == .playlists {
            SonicPill(title: "Nouvelle playlist", systemImage: "plus", action: playlistEditor.startCreating)
        }
    }

    private func sortMenu(_ order: LibrarySortOrder) -> some View {
        Menu {
            Picker("Trier par", selection: Binding(
                get: { order },
                set: { sortChoices[category] = $0 },
            )) {
                ForEach(category.sortOrders, id: \.self) { order in
                    Text(order.label).tag(order)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .imageScale(.small)
                Text(order.label)
                    .sonicFont(.body)
            }
            .foregroundStyle(Color.sonicInk2)
            .frame(minHeight: SonicSpacing.minTarget)
            .contentShape(.rect)
        }
        .accessibilityLabel("Trier par")
        .accessibilityValue(order.label)
    }

    // MARK: - Catégories

    @ViewBuilder
    private var content: some View {
        let library = store.library
        if category == .playlists {
            // Les playlists ne viennent pas de la bibliothèque : elles se
            // montrent même quand elle est vide ou se lit encore.
            PlaylistRows(editor: playlistEditor, gutter: gutter)
        } else if let message = library.errorMessage {
            stateRow(EmptyState(title: "Bibliothèque illisible", detail: message) {
                SonicPill(title: "Réessayer") { store.retry() }
            })
        } else if library.isLoading && library.songs.isEmpty {
            stateRow(EmptyState(title: "Lecture de la bibliothèque…", detail: "Un instant : WaveFlow lit tes fichiers."))
        } else if library.isEmpty {
            // Sur Android, l'écran vide veut dire « aucun fichier audio sur
            // l'appareil ». Ici il faut expliquer *comment* en ajouter : rien
            // n'entre dans le dossier de l'app tant que l'utilisateur ne l'y
            // met pas.
            stateRow(EmptyState(
                title: "Aucune musique",
                detail: "Importe des fichiers, ou dépose-les dans Fichiers → Sur mon iPhone → WaveFlow.",
            ) {
                PrimaryPill(title: "Importer des fichiers", systemImage: "square.and.arrow.down") {
                    requestImport()
                }
            })
        } else {
            switch category {
            case .albums:
                albumRows(albumSort.sorted(library.albums, by: sortChoices[.albums] ?? .title) { library.albums(sortedBy: $1) })
            case .artists:
                artistRows(artistSort.sorted(library.artists, by: sortChoices[.artists] ?? .name) { $0.sorted(by: $1) })
            case .songs:
                songRows(songSort.sorted(library.songs, by: sortChoices[.songs] ?? .title) { library.songs(sortedBy: $1) })
            case .playlists: EmptyView()
            }
        }
    }

    private func stateRow(_ state: some View) -> some View {
        state
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }

    /// Les albums en grille : deux colonnes sur un iPhone, plus dès que des
    /// tuiles de 150 pt tiennent — une seule aux tailles d'accessibilité
    /// (`LibraryGrid`). La grille est découpée en rangées, une
    /// ligne de liste chacune : la liste garde ainsi son recyclage, et la
    /// rangée sa clé — l'identifiant de son premier album.
    private func albumRows(_ albums: [Album]) -> some View {
        let columns = LibraryGrid.columns(
            forWidth: width - gutter * 2,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
        )
        let rows = stride(from: 0, to: albums.count, by: columns).map { start in
            AlbumRow(albums: Array(albums[start ..< min(start + columns, albums.count)]))
        }
        return ForEach(rows) { row in
            HStack(alignment: .top, spacing: LibraryGrid.spacing) {
                ForEach(row.albums) { album in
                    Button {
                        openRoute(.album(album.id))
                    } label: {
                        AlbumTile(
                            title: album.title,
                            subtitle: album.displayArtist,
                            artworkURL: album.artworkURL,
                            seed: album.title,
                        )
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                // La dernière rangée garde la largeur de ses colonnes : ses
                // tuiles ne s'étirent pas sur la place des absentes.
                ForEach(row.albums.count ..< columns, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                }
            }
            .padding(.bottom, 16)
            .padding(.horizontal, gutter)
            .sonicListBlock()
        }
    }

    private func artistRows(_ artists: [Artist]) -> some View {
        ForEach(artists) { artist in
            CollectionRow(
                picture: .portrait(name: artist.name, artist.artworkURL),
                title: artist.name,
                subtitle: artistSummary(artist),
            ) {
                openRoute(.artist(artist.id))
            }
            .sonicListRow(gutter: gutter)
        }
    }

    /// Les titres, dans l'ordre affiché : un appui lit la liste qu'on voit,
    /// à partir du titre touché — même contrat que sur Android.
    private func songRows(_ songs: [Song]) -> some View {
        ForEach(songs) { song in
            LibraryTrackRow(song: song, subtitle: song.displayArtist, play: { player.play(song, in: songs) }) {
                SongActions(song: song, songToAdd: $songToAdd)
            }
            .sonicListRow(gutter: gutter)
        }
    }

    // MARK: - Barre

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Importer", systemImage: "plus") { requestImport() }
        }
        if category == .songs && !store.library.songs.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Aléatoire", systemImage: "shuffle") {
                    player.playShuffled(store.library.songs)
                }
            }
        }
    }

}

/// Une rangée de la grille d'albums, identifiée par son premier album.
private struct AlbumRow: Identifiable {
    let albums: [Album]
    var id: String { albums[0].id }
}
