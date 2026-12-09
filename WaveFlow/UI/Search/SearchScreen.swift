import SwiftUI

/// Onglet Recherche : filtre la bibliothèque déjà chargée.
///
/// Aucun état à lui au-delà de la requête — `Library.search` est une fonction
/// pure, recalculée pendant l'évaluation du corps. Là où Android a besoin d'un
/// `SearchViewModel` pour croiser deux flux, il suffit ici de lire le store :
/// un rechargement de la bibliothèque rafraîchit les résultats tout seul.
///
/// Le champ est celui d'iOS (`searchable`, détaché par `Tab(role: .search)`) ;
/// la page est Sonic : titre d'écran, sections, lignes et états de la
/// bibliothèque.
struct SearchScreen: View {

    /// Pile détenue par `RootView` — voir le commentaire là-bas.
    @Binding var path: NavigationPath

    #if DEBUG
    @State private var query = ScreenLaunch.searchQuery
    #else
    @State private var query = ""
    #endif

    /// Morceau dont la feuille « ajouter à une playlist » est ouverte.
    @State private var songToAdd: Song?

    var body: some View {
        // La page est une vue à part, posée *dans* la pile : c'est là que
        // `BrowseStack` met `openRoute`, que les lignes appellent.
        BrowseStack(path: $path) {
            SearchPage(query: query, songToAdd: $songToAdd)
        }
        // Posé sur la pile, pas sur le contenu : celui-ci change d'identité à
        // la première lettre frappée — l'invite laisse place à la liste — et
        // le champ perdrait le focus au premier caractère s'il lui était
        // attaché.
        .searchable(text: $query, prompt: "Titres, albums, artistes")
        .sheet(item: $songToAdd) { AddToPlaylistSheet(song: $0) }
    }
}

/// Le contenu de l'onglet, sous la pile.
private struct SearchPage: View {

    let query: String
    @Binding var songToAdd: Song?

    @Environment(LibraryStore.self) private var store
    @Environment(PlaybackController.self) private var player
    @Environment(\.requestImport) private var requestImport
    @Environment(\.openRoute) private var openRoute

    @State private var scroll = ScrollCollapse()
    @State private var width = 0.0
    /// La hauteur du titre d'écran, marge du haut comprise — mesurée, comme
    /// dans la bibliothèque : elle suit la taille du texte.
    @State private var titleHeight = 48.0

    var body: some View {
        list
            .sonicPage()
            .collapsingBarTitle("Recherche", scroll: scroll)
            .navigationTitle("Recherche")
            .navigationBarTitleDisplayMode(.inline)
            .sourcePicker()
    }

    private var gutter: CGFloat { SonicSpacing.gutter(forWidth: width) }

    private var list: some View {
        List {
            Text("Recherche")
                .sonicFont(.screenTitle)
                .foregroundStyle(Color.sonicInk)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { titleHeight = $0 }
                .padding(.horizontal, gutter)
                .sonicListBlock()

            content
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 1)
        .onGeometryChange(for: Double.self) { $0.contentWidth } action: { width = $0 }
        // Le nom n'entre dans la barre qu'une fois le titre d'écran passé
        // dessous.
        .trackCollapse(scroll, over: titleHeight)
    }

    @ViewBuilder
    private var content: some View {
        let library = store.library
        if let message = library.errorMessage {
            stateRow(EmptyState(title: "Bibliothèque illisible", detail: message) {
                SonicPill(title: "Réessayer") { store.retry() }
            })
        } else if library.isLoading && library.songs.isEmpty {
            stateRow(EmptyState(title: "Lecture de la bibliothèque…", detail: "Un instant : WaveFlow lit tes fichiers."))
        } else if library.isEmpty {
            stateRow(EmptyState(
                title: "Aucune musique",
                detail: "Il n'y a rien à chercher pour l'instant. Importe des fichiers pour commencer.",
            ) {
                PrimaryPill(title: "Importer des fichiers", systemImage: "square.and.arrow.down") {
                    requestImport()
                }
            })
        } else if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            stateRow(EmptyState(title: "Cherche dans ta musique", detail: "Un titre, un album ou un artiste."))
        } else {
            // Filtré une fois par évaluation du corps, puis passé aux
            // sections : relu à chaque section, il referait le parcours de la
            // bibliothèque pour chacune d'elles.
            let results = library.search(query)
            if results.isEmpty {
                stateRow(EmptyState(title: "Aucun résultat", detail: "Rien ne correspond à « \(query) »."))
            } else {
                resultRows(results)
            }
        }
    }

    /// Les trois sections partagent une seule liste : un album qui n'apparaît
    /// qu'après trente titres reste atteignable en continuant de faire
    /// défiler, plutôt que caché derrière un onglet de plus.
    @ViewBuilder
    private func resultRows(_ results: SearchResults) -> some View {
        if !results.songs.isEmpty {
            sectionTitle("Titres")
            ForEach(results.songs) { song in
                // La file démarrée depuis la recherche est la liste des
                // résultats, pas la bibliothèque entière : ce qui suit le
                // morceau lancé est ce que l'écran montre.
                LibraryTrackRow(song: song, subtitle: song.displayArtist, play: { player.play(song, in: results.songs) }) {
                    SongActions(song: song, songToAdd: $songToAdd)
                }
                .sonicListRow(gutter: gutter)
            }
        }

        if !results.albums.isEmpty {
            sectionTitle("Albums")
            ForEach(results.albums) { album in
                CollectionRow(
                    picture: .artwork(album.artworkURL, seed: album.title),
                    title: album.title,
                    subtitle: album.displayArtist,
                ) {
                    openRoute(.album(album.id))
                }
                .sonicListRow(gutter: gutter)
            }
        }

        if !results.artists.isEmpty {
            sectionTitle("Artistes")
            ForEach(results.artists) { artist in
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
    }

    /// Le titre d'une section, en ligne de la liste plutôt qu'en en-tête de
    /// `Section` : celui d'une liste `.plain` reste collé en haut en
    /// défilant, sur un fond du système que Sonic n'a pas.
    private func sectionTitle(_ title: String) -> some View {
        SectionTitle(title)
            .padding(.top, SonicSpacing.inSection)
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }

    private func stateRow(_ state: some View) -> some View {
        state
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }
}
