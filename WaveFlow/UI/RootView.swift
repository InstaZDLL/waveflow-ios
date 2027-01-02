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
    @Environment(PlayHistoryStore.self) private var playHistoryStore
    @Environment(DailySuggestionStore.self) private var suggestions
    @Environment(ServerConnection.self) private var serverConnection
    @Environment(CatalogStore.self) private var catalog
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(CatalogCopyStore.self) private var catalogCopy
    @Environment(ScrobbleStore.self) private var scrobbles
    @Environment(\.scenePhase) private var scenePhase

    /// Le thème choisi dans les réglages, posé sur toute la fenêtre.
    @AppStorage(ThemeChoice.storageKey) private var theme = ThemeChoice.system

    /// L'accueil au lancement, comme sur Android.
    @State private var selectedTab = RootTab.home

    /// La source affichée. Ancrée ici : les deux catalogues ne se mêlent pas,
    /// et changer de source change tout l'écran, pas une liste.
    @State private var source = MusicSource.local

    // Les piles de navigation vivent ici, pas dans les écrans : passer côté
    // serveur retire les onglets de la hiérarchie, et en revenir ramènerait
    // sinon chaque onglet à sa racine.
    @State private var homePath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var searchPath = NavigationPath()
    /// Un tableau plutôt qu'un `NavigationPath` : la pile du serveur n'a
    /// qu'une sorte de route, et la ligne « Compte » des réglages doit savoir
    /// si la page du compte est déjà au sommet.
    @State private var serverPath: [RemoteRoute] = []

    // La pastille ouverte de la bibliothèque et ses tris, ici pour la même
    // raison : sans quoi l'aller-retour par le serveur ramènerait aux albums,
    // dans l'ordre par défaut.
    @State private var libraryCategory = LibraryCategory.albums
    @State private var librarySorts = LibrarySortChoices()
    /// La pastille ouverte du catalogue du serveur, pour la même raison.
    @State private var catalogView = CatalogView.albums

    @State private var showPlayer = false
    @State private var importing = false
    @State private var importReport: String?

    /// Les onglets, comme Android : l'accueil, la bibliothèque, à pastilles,
    /// et la recherche.
    private enum RootTab { case home, library, search }

    var body: some View {
        Group {
            switch source {
            case .local:
                // L'accessoire est éteint, pas retiré, tant que rien n'est
                // chargé. Un accessoire au contenu vide réserve quand même sa
                // capsule au-dessus de la barre d'onglets ; mais poser le
                // modificateur au premier morceau, dans une autre branche,
                // changeait l'identité du `TabView` : la requête de la
                // recherche et le défilement de la bibliothèque, tenus par les
                // écrans, repartaient de zéro (relevé au simulateur). Une seule
                // construction garde la même identité dans les deux cas.
                tabs.tabViewBottomAccessory(isEnabled: player.currentTrack != nil) {
                    MiniPlayer { showPlayer = true }
                }
                // La ligne « Compte » des réglages : la page du compte est
                // dans la pile du serveur, on y passe et on l'ouvre, sans
                // l'empiler deux fois si on l'y avait laissée.
                .environment(\.openRemoteRoute, RouteAction { route in
                    if serverPath.last != route { serverPath.append(route) }
                    source = .server
                })

            case .server:
                // Pas d'onglets côté serveur tant qu'il n'y a qu'un écran. Le
                // mini-lecteur, lui, reste : ce qui joue vient de l'appareil,
                // et le cacher ici obligerait à revenir aux onglets locaux
                // pour mettre en pause. Sans barre d'onglets pour le porter,
                // il se pose en bas de l'écran, dans le même verre natif.
                ServerScreen(path: $serverPath, catalogView: $catalogView)
                    // Avant le mini-lecteur : l'avis se pose au-dessus de lui.
                    .bookmarkNotices()
                    .floatingMiniPlayer(isEnabled: player.currentTrack != nil) { showPlayer = true }
            }
        }
        .environment(\.musicSource, $source)
        .announcesBookmarkNotices()
        // Le choix vaut pour la fenêtre entière — le lecteur plein écran et
        // les sheets compris. Posé dès l'apparition, `initial` : chaque
        // fenêtre a sa `RootView`, et le reçoit donc en naissant.
        .onChange(of: theme, initial: true) { _, theme in theme.applyToWindows() }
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
            tab: { kind in
                switch kind {
                case "search": selectedTab = .search
                case "settings": homePath.append(HomeRoute.settings)
                case "player":
                    // Rien tant que la bibliothèque n'a pas de titre : le
                    // modificateur rappelle à chaque lecture achevée.
                    guard player.currentTrack == nil, let first = store.library.songs.first else { return }
                    player.play(first, in: store.library.songs)
                    showPlayer = true
                case "import": importing = true
                default: selectedTab = .library
                }
            },
            category: $libraryCategory,
            path: $libraryPath,
        )
        #endif
        // Les observations démarrent ici, une fois : les écrans lisent les
        // stores, ils n'ouvrent jamais leur propre flux.
        .task {
            store.load()
            playlistStore.load()
            playHistoryStore.load()
        }
        // Une application laissée en arrière-plan la veille revient sur un
        // autre jour : le système ne poste pas toujours le changement de jour
        // à une application suspendue. La relance vit ici et non dans
        // l'accueil : revenue sur un autre onglet, l'application montrerait
        // sinon la suggestion de la veille en rouvrant l'accueil.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { catalogCopy.enteredBackground() }
            guard phase == .active else { return }
            suggestions.refresh()
            // Au retour au premier plan, une relève (D10) et une tournée de la
            // file : iOS ne suit pas le retour du réseau pendant que la file
            // attend après un échec, c'est le premier plan qui la relance.
            personalData.refresh()
            personalData.flushWrites()
            // Les écoutes aussi : iOS a pu suspendre l'application pendant
            // l'attente qui suit un échec (N12).
            scrobbles.flush()
            // La copie du catalogue reprend ce que la suspension a coupé ; et
            // revenir sur la Bibliothèque, c'est l'ouvrir (U14).
            catalogCopy.returnedToForeground()
            if showsLibrary { catalogCopy.libraryOpened() }
        }
        .onChange(of: showsLibrary) { _, shown in
            if shown { catalogCopy.libraryOpened() }
        }
        // Le tirage se refait quand la bibliothèque ou l'historique changent —
        // une écoute notée peut changer ce qui se suggère (S9). Ici et non dans
        // l'accueil, hors du basculement de source : en mode serveur, l'accueil
        // quitte l'écran, et le store garderait sinon la bibliothèque d'avant ;
        // la relance de minuit ou du premier plan y épinglerait le tirage du
        // lendemain.
        .onChange(of: suggestionInputs, initial: true) { _, inputs in
            suggestions.update(library: store.library, history: inputs.history)
        }
        // Le catalogue suit le compte de la session, ici et non dans l'écran
        // serveur : une session refusée pendant qu'on est sur les onglets
        // locaux doit vider le catalogue avant qu'on y revienne. Sans session,
        // la pile du serveur revient à sa racine — le formulaire de
        // connexion — plutôt que de garder des pages d'un compte quitté.
        // Le lecteur l'apprend au même moment : une file du serveur lancée
        // sous un autre compte finit son morceau, puis se vide.
        .onChange(of: catalogAccount, initial: true) { _, account in
            catalog.update(account: account)
            player.serverAccountChanged(to: account)
            // Les données personnelles suivent le même compte : son ouverture
            // relance une relève et la file de ses écritures (D10, D19).
            personalData.update(account: account)
            // Les écoutes de ce compte partent à son ouverture (N12) ; celles
            // des autres attendent le leur (N3).
            scrobbles.update(account: account)
            // La copie du catalogue aussi : son ouverture demande une relève
            // (U14), sa fermeture garde la copie pour son retour (C1).
            catalogCopy.update(account: account)
            if account == nil { serverPath = [] }
        }
        // Après `fullScreenCover` : le lecteur plein écran le reçoit aussi.
        .environment(\.catalogAccount, catalogAccount)
    }

    /// La Bibliothèque est à l'écran.
    private var showsLibrary: Bool { source == .local && selectedTab == .library }

    /// Le compte de la session : le serveur et l'utilisateur, sans le jeton,
    /// qu'un rafraîchissement change sans changer de compte.
    private var catalogAccount: CatalogAccount? {
        serverConnection.connection.map {
            CatalogAccount(server: $0.address.origin, username: $0.session.username)
        }
    }

    private var suggestionInputs: SuggestionInputs {
        SuggestionInputs(
            library: store.library,
            history: playHistoryStore.entries,
            historyIsLoading: playHistoryStore.isLoading,
        )
    }

    /// Les onglets. La sélection est ancrée dans l'état : l'aller-retour par
    /// le serveur la réinitialiserait sinon, comme les piles.
    private var tabs: some View {
        TabView(selection: $selectedTab) {
            Tab("Accueil", systemImage: "house", value: RootTab.home) {
                HomeScreen(path: $homePath, openCategory: openLibrary) {
                    showPlayer = true
                }
                // Dans l'onglet et non sur le `TabView` : la zone sûre d'un
                // onglet s'arrête au-dessus du mini-lecteur, et l'avis aussi.
                .bookmarkNotices()
            }
            Tab("Bibliothèque", systemImage: "square.stack", value: RootTab.library) {
                LibraryScreen(path: $libraryPath, category: $libraryCategory, sortChoices: $librarySorts)
                    .bookmarkNotices()
            }
            // `role: .search` plutôt qu'un onglet ordinaire : iOS 26 le
            // détache des autres et le laisse se réduire en champ quand la
            // barre se minimise au défilement.
            Tab("Recherche", systemImage: "magnifyingglass", value: RootTab.search, role: .search) {
                SearchScreen(path: $searchPath)
                    .bookmarkNotices()
            }
        }
    }

    /// Ouvre la bibliothèque sur [category], depuis une étagère de l'accueil ou
    /// *Tout voir*. La pile revient à sa racine : on vient voir la catégorie,
    /// pas l'album qu'on y avait laissé ouvert.
    private func openLibrary(on category: LibraryCategory) {
        libraryCategory = category
        libraryPath = NavigationPath()
        selectedTab = .library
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
                : "\(formatCount(outcome.imported)) importé(s), \(formatCount(outcome.failed)) en échec."

        case .failure(let error):
            importReport = error.localizedDescription
        }
    }
}
