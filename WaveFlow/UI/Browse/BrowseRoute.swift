import SwiftUI

/// Une page qu'on ouvre depuis une liste : un album, un artiste, une playlist.
///
/// Des identifiants plutôt que les valeurs : chaque page relit son store, et
/// suit ainsi un rescan ou un renommage pendant qu'elle est ouverte — comme
/// les routes paramétrées d'Android.
nonisolated enum BrowseRoute: Hashable, Sendable {
    case album(String)
    case artist(String)
    case playlist(Playlist.ID)
}

extension EnvironmentValues {
    /// Ouvre une page dans la pile courante : `openRoute(.album(id))`. Porté
    /// par l'environnement pour que le menu d'une ligne (« Voir l'album »),
    /// une tuile ou une page déjà poussée ouvrent une page sans recevoir la
    /// pile en paramètre.
    @Entry var openRoute = OpenRouteAction.none
}

/// L'action d'ouverture d'une page, appelée comme une fonction.
///
/// Même construction qu'`ImportAction`, pour la même raison : SwiftUI
/// compare les valeurs d'environnement, deux closures ne se comparent pas, et
/// une closure neuve à chaque rendu invaliderait toutes les vues qui la
/// lisent. L'égalité porte sur ce que fait l'action : celle d'une pile, ou
/// rien.
///
/// Générique sur la route : les pages de l'appareil (`BrowseRoute`) et celles
/// du serveur (`RemoteRoute`) ont chacune la leur, et aucune pile ne mêle les
/// deux (RFC-003).
nonisolated struct RouteAction<Route>: Equatable {

    /// Une propriété calculée plutôt qu'une constante : un type générique ne
    /// peut pas porter de propriété statique stockée.
    static var none: RouteAction { RouteAction(handler: nil) }

    private let handler: (@MainActor (Route) -> Void)?

    init(_ handler: @escaping @MainActor (Route) -> Void) {
        self.handler = handler
    }

    private init(handler: (@MainActor (Route) -> Void)?) {
        self.handler = handler
    }

    @MainActor func callAsFunction(_ route: Route) {
        handler?(route)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        (lhs.handler == nil) == (rhs.handler == nil)
    }
}

/// L'ouverture d'une page de l'appareil.
typealias OpenRouteAction = RouteAction<BrowseRoute>

/// La pile de navigation d'un onglet qui parcourt la musique : elle déclare
/// les pages d'album, d'artiste et de playlist, et pose `openRoute` pour tout
/// ce qu'elle contient — pages poussées comprises.
///
/// La pile ([path]) reste à `RootView` : poser le mini-lecteur change
/// l'identité du `TabView`, et une pile tenue ici serait perdue au premier
/// morceau lancé.
struct BrowseStack<Root: View>: View {

    @Binding var path: NavigationPath
    @ViewBuilder var root: () -> Root

    var body: some View {
        NavigationStack(path: $path) {
            root()
                .navigationDestination(for: BrowseRoute.self) { route in
                    switch route {
                    case .album(let id): AlbumDetailScreen(albumId: id)
                    case .artist(let id): ArtistDetailScreen(artistId: id)
                    case .playlist(let id): PlaylistDetailScreen(playlistId: id)
                    }
                }
        }
        // Sur la pile, pas sur sa racine : les pages poussées héritent de
        // l'environnement de la pile, pas de celui de la vue qui les a
        // ouvertes.
        .environment(\.openRoute, OpenRouteAction { path.append($0) })
    }
}
