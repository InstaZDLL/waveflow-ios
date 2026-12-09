import SwiftUI
import UniformTypeIdentifiers

/// Ouvre le sélecteur de fichiers. Porté par l'environnement plutôt que passé
/// de vue en vue : n'importe quel écran vide doit pouvoir proposer l'import.
extension EnvironmentValues {
    @Entry var requestImport = ImportAction.none
}

/// L'action d'import, appelée comme une fonction : `requestImport()`.
///
/// Une structure plutôt qu'une closure nue, sur le modèle d'`OpenURLAction` :
/// SwiftUI compare les valeurs d'environnement pour savoir quelles vues
/// relire, et deux closures ne se comparent pas. Chaque rendu de `RootView`
/// en fabrique une neuve — tous les écrans qui la lisent seraient invalidés à
/// chaque fois. L'égalité porte donc sur ce que fait l'action, pas sur sa
/// closure : il n'en existe que deux, celle que pose `RootView` et la valeur
/// par défaut, qui ne fait rien.
nonisolated struct ImportAction: Equatable {

    static let none = ImportAction(handler: nil)

    private let handler: (@MainActor () -> Void)?

    init(_ handler: @escaping @MainActor () -> Void) {
        self.handler = handler
    }

    private init(handler: (@MainActor () -> Void)?) {
        self.handler = handler
    }

    @MainActor func callAsFunction() {
        handler?()
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.handler == nil) == (rhs.handler == nil)
    }
}

/// Racine de l'application : les onglets, le mini-lecteur et le lecteur plein
/// écran. Équivalent du `Scaffold` + `NavHost` d'Android.
struct RootView: View {

    @Environment(LibraryStore.self) private var store
    @Environment(PlaybackController.self) private var player
    @Environment(PlaylistStore.self) private var playlistStore

    @State private var selectedTab = RootTab.library

    /// La source affichée. Ancrée ici : les deux catalogues ne se mêlent pas,
    /// et changer de source change tout l'écran, pas une liste.
    @State private var source = MusicSource.local

    // Les piles de navigation vivent ici, pas dans les écrans : poser
    // l'accessoire au premier morceau lancé change l'identité du `TabView` et
    // jetterait l'état des vues filles — on se retrouverait ramené à la
    // bibliothèque en appuyant sur « Lire » depuis un album.
    @State private var libraryPath = NavigationPath()
    @State private var searchPath = NavigationPath()

    // La pastille ouverte de la bibliothèque et ses tris, ici pour la même
    // raison : sans quoi le premier morceau lancé depuis « Titres » ramènerait
    // aux albums, dans l'ordre par défaut.
    @State private var libraryCategory = LibraryCategory.albums
    @State private var librarySorts = LibrarySortChoices()

    @State private var showPlayer = false
    @State private var importing = false
    @State private var importReport: String?

    /// Les onglets, comme Android : la bibliothèque, à pastilles, et la
    /// recherche. L'accueil viendra en tête — un cas de plus ici, et son `Tab`
    /// en premier dans [tabs].
    private enum RootTab { case library, search }

    var body: some View {
        Group {
            switch source {
            case .local:
                // Le modificateur est posé — et retiré — plutôt que de laisser
                // le mini-lecteur se vider : un accessoire au contenu vide
                // réserve quand même sa capsule au-dessus de la barre
                // d'onglets.
                if player.currentSong == nil {
                    tabs
                } else {
                    tabs.tabViewBottomAccessory {
                        MiniPlayer { showPlayer = true }
                    }
                }

            case .server:
                // Pas d'onglets côté serveur tant qu'il n'y a qu'un écran. Le
                // mini-lecteur non plus : ce qui joue vient forcément de
                // l'appareil pour l'instant, et l'afficher ici laisserait
                // croire le contraire.
                ServerScreen()
            }
        }
        .environment(\.musicSource, $source)
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(\.requestImport, ImportAction { importing = true })
        .fullScreenCover(isPresented: $showPlayer) {
            NowPlayingScreen()
        }
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: true,
            onCompletion: handleImport,
        )
        // Les deux liaisons effacent leur message à la fermeture plutôt que
        // d'être `.constant` : avec une liaison constante, seul le bouton
        // remettrait l'état à zéro, et toute autre fermeture laisserait
        // l'alerte se rouvrir aussitôt.
        .alert("Import", isPresented: Binding(
            get: { importReport != nil },
            set: { if !$0 { importReport = nil } },
        )) {
            Button("OK") { importReport = nil }
        } message: {
            Text(importReport ?? "")
        }
        // Le stockage des playlists n'a pas pu être ouvert normalement. Dit une
        // fois, au démarrage : l'application fonctionne, mais l'utilisateur doit
        // savoir ce qu'il a perdu — et ce qu'il n'a pas perdu.
        .alert("Playlists", isPresented: Binding(
            get: { playlistStore.storageNotice != nil },
            set: { if !$0 { playlistStore.dismissStorageNotice() } },
        )) {
            Button("OK") { playlistStore.dismissStorageNotice() }
        } message: {
            Text(playlistStore.storageNotice ?? "")
        }
        // Un seul consommateur pour tous les échecs d'écriture — création,
        // renommage, ajout, retrait, suppression — quel que soit l'écran d'où
        // ils viennent. Le store les confine déjà pour qu'ils ne fassent pas
        // tomber l'application ; sans cette alerte ils disparaissaient en
        // silence, et l'utilisateur voyait simplement son geste rester sans
        // effet.
        .alert("Playlists", isPresented: Binding(
            get: { playlistStore.writeFailure != nil },
            set: { if !$0 { playlistStore.dismissWriteFailure() } },
        )) {
            Button("OK") { playlistStore.dismissWriteFailure() }
        } message: {
            Text(playlistStore.writeFailure?.message ?? "")
        }
        #if DEBUG
        .screenLaunch(
            tab: { if $0 { selectedTab = .search } },
            category: $libraryCategory,
            path: $libraryPath,
        )
        #endif
        // Les deux observations démarrent ici, une fois : les écrans lisent les
        // stores, ils n'ouvrent jamais leur propre flux.
        .task {
            store.load()
            playlistStore.load()
        }
    }

    /// Les onglets, extraits pour être posés à l'identique dans les deux
    /// branches ci-dessus. La sélection est ancrée dans l'état : le
    /// changement d'identité provoqué par l'ajout de l'accessoire la
    /// réinitialiserait sinon au premier morceau lancé.
    private var tabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Bibliothèque", systemImage: "square.stack", value: RootTab.library) {
                LibraryScreen(path: $libraryPath, category: $libraryCategory, sortChoices: $librarySorts)
            }
            // `role: .search` plutôt qu'un onglet ordinaire : iOS 26 le
            // détache des autres et le laisse se réduire en champ quand la
            // barre se minimise au défilement.
            Tab("Recherche", systemImage: "magnifyingglass", value: RootTab.search, role: .search) {
                SearchScreen(path: $searchPath)
            }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            let outcome = MusicImporter.copy(urls)
            // La surveillance du dossier finirait par le voir, mais un rescan
            // immédiat évite la seconde d'attente après un import manuel.
            store.refresh()

            importReport = outcome.failed == 0
                ? "\(trackCountLabel(outcome.imported)) importé\(outcome.imported > 1 ? "s" : "")."
                : "\(outcome.imported) importé(s), \(outcome.failed) en échec."

        case .failure(let error):
            importReport = error.localizedDescription
        }
    }
}
