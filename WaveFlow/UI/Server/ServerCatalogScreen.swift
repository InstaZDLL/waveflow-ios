import SwiftUI

/// Une page du serveur qu'on ouvre depuis une liste : un album, un artiste,
/// une playlist, ou le compte.
///
/// Une route à part plutôt que des cas de plus dans `BrowseRoute` : les pages
/// de l'appareil relisent la `Library`, celles-ci le catalogue du serveur, et
/// aucune pile ne mêle les deux (RFC-003).
///
/// Une page d'album, d'artiste ou de playlist porte le serveur d'où elle a été ouverte : un
/// identifiant ne vaut que pour lui, et la page se ferme plutôt que de le
/// redemander à un autre (`remotePage`).
nonisolated enum RemoteRoute: Hashable, Sendable {
    case album(String, from: URL)
    case artist(String, from: URL)
    case playlist(String, from: URL)
    case smartPlaylist(String, from: URL)
    case account
}

extension EnvironmentValues {
    /// Ouvre une page dans la pile du serveur, comme `openRoute` dans celles
    /// des onglets locaux.
    @Entry var openRemoteRoute = RouteAction<RemoteRoute>.none
}

/// Le compte affiché sur sa page : où l'on est connecté, sous quel nom, et de
/// quoi se déconnecter — en gardant ses données sur l'appareil, ou en les
/// effaçant (D8 bis). Des valeurs plutôt que `ServerConnection` : la galerie
/// montre l'écran sans ouvrir le trousseau.
struct ServerAccount {
    let server: String
    let username: String
    let signOut: @MainActor () async -> Void
    let signOutErasingData: @MainActor () async -> Void
}

/// L'écran serveur une fois connecté : le catalogue distant dans la grammaire
/// de Sonic Editorial (spec Android, « Bibliothèque », vue Serveur).
///
/// Le titre d'écran, le champ qui cherche **sur le serveur**, les pastilles
/// Albums · Artistes · Playlists · Favoris ; dessous, les albums en grille ou
/// les artistes en lignes, page par page, les playlists du compte
/// (`ServerPlaylistsList`) ou ses favoris (`FavoritesList`). Une recherche remplace la liste par ses résultats :
/// titres, albums, artistes. Le compte est une page de la pile, ouverte par
/// la barre — l'icône de compte d'Android.
///
/// La pile et la pastille ouverte vivent dans `RootView`, comme celles des
/// onglets : revenir aux onglets locaux retire cet écran de la hiérarchie,
/// et le retour le ramènerait sinon à sa racine.
struct ServerCatalogScreen: View {

    @Binding var path: [RemoteRoute]
    @Binding var view: CatalogView
    let account: ServerAccount

    var body: some View {
        NavigationStack(path: $path) {
            CatalogHome(view: $view)
                .navigationDestination(for: RemoteRoute.self) { route in
                    switch route {
                    case .album(let id, let origin): RemoteAlbumScreen(albumId: id, origin: origin)
                    case .artist(let id, let origin): RemoteArtistScreen(artistId: id, origin: origin)
                    case .playlist(let id, let origin): ServerPlaylistScreen(playlistId: id, origin: origin)
                    case .smartPlaylist(let id, let origin): SmartPlaylistScreen(playlistId: id, origin: origin)
                    case .account: ServerAccountPage(account: account)
                    }
                }
        }
        // Sur la pile, pas sur sa racine : les pages poussées héritent de
        // l'environnement de la pile — `openRating` compris.
        .environment(\.openRemoteRoute, RouteAction { path.append($0) })
        .ratingSheetHost()
        .serverPlaylistHost()
        .shareLinkHost()
    }
}

/// La racine de la pile du serveur.
private struct CatalogHome: View {

    @Binding var view: CatalogView

    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackController.self) private var player
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.openRemoteRoute) private var openRoute
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var scroll = ScrollCollapse()
    @State private var width = 0.0
    /// La hauteur du titre d'écran — mesurée, comme dans la bibliothèque :
    /// elle suit la taille du texte.
    @State private var titleHeight = 48.0

    var body: some View {
        list
            // Le champ natif d'iOS, dans la barre : celui de Sonic sur
            // Android est une surface de la page, mais sur iOS la barre de
            // recherche est de la navigation (spec iOS, § 1). Toujours
            // visible : on vient ici parcourir le catalogue, pas forcément
            // chercher, mais il ne doit pas se cacher au défilement. Posé sur
            // la liste, qui ne change jamais d'identité : le champ garde le
            // clavier quand la première lettre remplace les listes par les
            // résultats.
            .searchable(
                text: Binding(get: { catalog.search.query }, set: { catalog.setSearchQuery($0) }),
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Chercher sur le serveur",
            )
            .sonicPage()
            .collapsingBarTitle("Serveur", scroll: scroll)
            .navigationTitle("Serveur")
            .navigationBarTitleDisplayMode(.inline)
            .sourcePicker()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Compte", systemImage: "person.crop.circle") { openRoute(.account) }
                }
            }
            // Les pastilles Playlists et Favoris relancent une relève à leur
            // ouverture (D10), et à chaque apparition de l'écran serveur où elle est restée
            // ouverte (retour du mode appareil) ; le retour d'une page
            // poussée n'en relance pas.
            .onChange(of: view, initial: true) { _, view in
                if view == .playlists || view == .favorites { personalData.refresh() }
            }
            // Les intelligentes et la file laissée ailleurs se lisent à part, à
            // chaque ouverture de leur pastille (PL17, PL22) ; et sous un nouveau
            // compte, qui les a oubliées pendant qu'elle est ouverte.
            .onChange(of: SmartListOpening(view: view, account: catalog.account), initial: true) {
                guard view == .playlists else { return }
                catalog.smartPlaylists.refresh()
                catalog.leftQueue.refresh()
            }
            // La file aussi au retour de l'arrière-plan : un autre appareil a pu
            // jouer entre-temps, et celle d'avant la remplacerait au serveur.
            .onChange(of: scenePhase) { old, _ in
                if old == .background, view == .playlists { catalog.leftQueue.refresh() }
            }
    }

    private var gutter: CGFloat { SonicSpacing.gutter(forWidth: width) }

    private var list: some View {
        ScrollViewReader { proxy in
            List {
                Text("Serveur")
                    .sonicFont(.screenTitle)
                    .foregroundStyle(Color.sonicInk)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 8)
                    .onGeometryChange(for: Double.self) { $0.size.height } action: { titleHeight = $0 }
                    .padding(.horizontal, gutter)
                    .sonicListBlock()

                if catalog.search.isActive {
                    searchContent
                } else {
                    CategorySelector(items: CatalogView.allCases, selection: $view, label: \.label, gutter: gutter)
                        .padding(.vertical, 4)
                        .sonicListBlock()

                    switch view {
                    case .albums: albumsContent
                    case .artists: artistsContent
                    case .playlists: ServerPlaylistsList(gutter: gutter)
                    case .favorites: FavoritesList(gutter: gutter)
                    }
                }
            }
            .listStyle(.plain)
            .environment(\.defaultMinListRowHeight, 1)
            .onGeometryChange(for: Double.self) { $0.contentWidth } action: { width = $0 }
            .trackCollapse(scroll, over: titleHeight)
            #if DEBUG
            // La galerie (`end`) descend au bout de la grille à chaque page
            // reçue : la dernière rangée paraît, et demande la suite comme sous
            // le doigt. De quoi voir la pagination sans toucher l'écran.
            .onChange(of: catalog.albums.items.count) {
                guard ServerGalleryPage.followsEnd, let last = catalog.albums.items.indices.last else { return }
                let columns = LibraryGrid.columns(forWidth: width - gutter * 2, accessibilitySize: dynamicTypeSize.isAccessibilitySize)
                let id = catalog.albums.items[last / columns * columns].id
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    proxy.scrollTo(id, anchor: .bottom)
                }
            }
            #endif
        }
    }

    // MARK: - Albums

    @ViewBuilder
    private var albumsContent: some View {
        let albums = catalog.albums
        switch albums.body {
        case .loading:
            stateRow(EmptyState(title: "Chargement des albums…", detail: "Le serveur envoie son catalogue page par page."))
        case .failed(let message):
            stateRow(EmptyState(title: "Le catalogue n'a pas pu être lu.", detail: message) {
                SonicPill(title: "Réessayer") { catalog.loadMoreAlbums() }
            })
        case .empty:
            stateRow(EmptyState(title: "Ce serveur n'a aucun album.", detail: "Lance une analyse depuis son administration."))
        case .items:
            albumRows(albums.items)
            footer(albums.footer) { catalog.loadMoreAlbums() }
        }
    }

    /// Les albums en grille, découpée en rangées comme celle de la
    /// bibliothèque (`LibraryGrid`) : deux colonnes sur un iPhone, une aux
    /// tailles d'accessibilité. Chaque rangée qui paraît près de la fin
    /// demande la page suivante — `LoadMoreOnApproachingEnd` d'Android, lu
    /// sur le dernier album de la rangée.
    private func albumRows(_ albums: [RemoteAlbum]) -> some View {
        let columns = LibraryGrid.columns(
            forWidth: width - gutter * 2,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
        )
        let rows = stride(from: 0, to: albums.count, by: columns).map { start in
            RemoteAlbumRow(albums: Array(albums[start ..< min(start + columns, albums.count)]), lastIndex: min(start + columns, albums.count) - 1)
        }
        return ForEach(rows) { row in
            HStack(alignment: .top, spacing: LibraryGrid.spacing) {
                ForEach(row.albums) { album in
                    Button {
                        open { .album(album.id, from: $0) }
                    } label: {
                        RemoteAlbumTile(album: album, subtitle: album.artist.orUnknownArtist)
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                ForEach(row.albums.count ..< columns, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                }
            }
            .padding(.bottom, 16)
            .padding(.horizontal, gutter)
            .sonicListBlock()
            .onAppear {
                if CatalogPrefetch.shouldLoad(appearing: row.lastIndex, of: albums.count) {
                    catalog.loadMoreAlbums()
                }
            }
        }
    }

    // MARK: - Artistes

    @ViewBuilder
    private var artistsContent: some View {
        let artists = catalog.artists
        switch artists.body {
        case .loading:
            stateRow(EmptyState(title: "Chargement des artistes…", detail: "Le serveur envoie son catalogue page par page."))
        case .failed(let message):
            stateRow(EmptyState(title: "Le catalogue n'a pas pu être lu.", detail: message) {
                SonicPill(title: "Réessayer") { catalog.loadMoreArtists() }
            })
        case .empty:
            stateRow(EmptyState(title: "Ce serveur n'a aucun artiste.", detail: "Lance une analyse depuis son administration."))
        case .items:
            let items = artists.items
            ForEach(Array(items.enumerated()), id: \.element.id) { index, artist in
                artistRow(artist)
                    .onAppear {
                        if CatalogPrefetch.shouldLoad(appearing: index, of: items.count) {
                            catalog.loadMoreArtists()
                        }
                    }
            }
            footer(artists.footer) { catalog.loadMoreArtists() }
        }
    }

    /// Un artiste : son disque, son nom, ses albums quand le serveur les
    /// compte — une recherche ne les compte pas, et « 0 album » serait faux.
    private func artistRow(_ artist: RemoteArtist) -> some View {
        RemoteArtwork(hash: artist.artworkHash) { artwork in
            CollectionRow(
                picture: .portrait(name: artist.name, artwork),
                title: artist.name,
                subtitle: artist.albumCount.map(albumCountLabel),
            ) {
                open { .artist(artist.id, from: $0) }
            }
        }
        .sonicListRow(gutter: gutter)
    }

    // MARK: - Recherche

    @ViewBuilder
    private var searchContent: some View {
        let search = catalog.search
        let query = search.query.nonBlank ?? ""
        switch search.body {
        case .failed(let message):
            stateRow(EmptyState(title: "La recherche n'a pas abouti.", detail: message))
        case .searching:
            stateRow(EmptyState(title: "Recherche sur le serveur…", detail: "« \(query) »"))
        case .nothing:
            stateRow(EmptyState(
                title: "Aucun résultat sur le serveur",
                detail: "Rien ne correspond à « \(query) ». Essaie un autre mot, ou une partie du nom.",
            ))
        case .results:
            searchResults(search.results)
        }
    }

    /// Les trois sections dans une seule liste, comme la recherche de
    /// l'appareil. Le serveur les a classées par pertinence : rien n'est
    /// retrié ici. Un titre touché se joue **seul**, comme sur Android : la
    /// recherche n'est pas une file, et enchaîner sur le résultat suivant
    /// jouerait un morceau que rien ne lie au premier.
    @ViewBuilder
    private func searchResults(_ results: RemoteSearchResults) -> some View {
        if !results.songs.isEmpty {
            sectionTitle("Titres")
            ForEach(results.songs) { song in
                RemoteArtwork(hash: song.artworkHash) { artwork in
                    RemoteTrackRow(
                        song: song,
                        shownAccount: catalog.account,
                        subtitle: song.artist.orUnknownArtist,
                        isCurrent: player.currentTrack?.isRemote(song.id, under: catalog.account) == true,
                        artwork: (url: artwork, seed: song.album?.nonBlank ?? song.title),
                        action: catalog.account.map { account in
                            { player.play([song], startIndex: 0, account: account) }
                        },
                    )
                }
                .sonicListRow(gutter: gutter)
            }
        }

        if !results.albums.isEmpty {
            sectionTitle("Albums")
            ForEach(results.albums) { album in
                RemoteArtwork(hash: album.artworkHash) { artwork in
                    CollectionRow(
                        picture: .artwork(artwork, seed: album.title),
                        title: album.title,
                        subtitle: album.artist.orUnknownArtist,
                    ) {
                        open { .album(album.id, from: $0) }
                    }
                }
                .sonicListRow(gutter: gutter)
            }
        }

        if !results.artists.isEmpty {
            sectionTitle("Artistes")
            ForEach(results.artists) { artistRow($0) }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        SectionTitle(title)
            .padding(.top, SonicSpacing.inSection)
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }

    // MARK: - Commun

    /// Le pied d'une liste qui a déjà des éléments : la page suivante en
    /// route, ou son échec.
    @ViewBuilder
    private func footer(_ footer: CatalogListFooter, retry: @escaping () -> Void) -> some View {
        switch footer {
        case .none:
            EmptyView()
        case .loading:
            ProgressView()
                .tint(Color.sonicAccent)
                .frame(maxWidth: .infinity, minHeight: SonicSpacing.minTarget)
                .padding(.vertical, 8)
                .accessibilityLabel("Chargement de la suite")
                .sonicListBlock()
        case .failed(let message):
            stateRow(EmptyState(title: "La suite n'a pas pu être lue.", detail: message) {
                SonicPill(title: "Réessayer", action: retry)
            })
        }
    }

    private func stateRow(_ state: some View) -> some View {
        state
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }

    /// Ouvre la page d'un album ou d'un artiste, marquée du serveur courant.
    private func open(_ route: (URL) -> RemoteRoute) {
        guard let server = catalog.account?.server else { return }
        openRoute(route(server))
    }
}

/// Ce qui fait relire les playlists intelligentes.
private struct SmartListOpening: Equatable {
    let view: CatalogView
    let account: CatalogAccount?
}

/// Une rangée de la grille d'albums, identifiée par son premier album, et
/// l'indice de son dernier dans la liste — ce que lit la demande de la suite.
private struct RemoteAlbumRow: Identifiable {
    let albums: [RemoteAlbum]
    let lastIndex: Int
    var id: String { albums[0].id }
}

/// La tuile d'un album du serveur : sa pochette (`/artwork/{hash}`), et sans
/// elle la pochette de secours tirée de son titre comme sur Android
/// (`coverSeed = title`) — un album sans pochette a la même teinte sur les
/// deux téléphones.
struct RemoteAlbumTile: View {

    let album: RemoteAlbum
    let subtitle: String

    var body: some View {
        RemoteArtwork(hash: album.artworkHash) { artwork in
            AlbumTile(title: album.title, subtitle: subtitle, artworkURL: artwork, seed: album.title)
        }
    }
}
