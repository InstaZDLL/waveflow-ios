#if DEBUG
import SwiftUI

/// Ouvre un écran au lancement, pour le capturer au simulateur sans y taper :
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicScreen artists
///
/// Cibles : `albums`, `artists`, `songs`, `playlists` (la pastille ouverte),
/// `search:<requête>`, `album:<titre>`, `artist:<nom>`, `playlist:<nom>`,
/// `settings` (les réglages, empilés sur l'accueil), `player` (le lecteur
/// plein écran, sur le premier titre) et `import` (le sélecteur de fichiers) —
/// ces deux-là pour voir une présentation suivre le thème.
/// Une playlist absente est créée avec les quatre premiers titres de la
/// bibliothèque (ou moins, s'il n'y en a pas autant, et vide si elle est
/// vide) : le simulateur n'a pas d'autre moyen d'en avoir une. Une playlist
/// existante s'ouvre telle quelle.
///
/// **Debug uniquement**, comme la galerie : aucun geste de l'app ne pose cet
/// argument.
nonisolated enum ScreenLaunch {

    static let argument = "-SonicScreen"

    /// La cible demandée : son genre et sa valeur (`album`, `Doughnut`).
    static var target: (kind: String, value: String)? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        let raw = arguments[index + 1]
        guard let colon = raw.firstIndex(of: ":") else { return (raw, "") }
        return (String(raw[..<colon]), String(raw[raw.index(after: colon)...]))
    }

    /// La requête d'une cible `search:<requête>`.
    static var searchQuery: String {
        guard let target, target.kind == "search" else { return "" }
        return target.value
    }
}

extension View {

    /// Applique la cible de `-SonicScreen`, une fois ce qu'elle désigne lu.
    ///
    /// - Parameter tab: reçoit le genre de la cible (`search`, `settings`,
    ///   `album`…), pour choisir l'onglet où elle s'ouvre.
    func screenLaunch(
        tab: @escaping (String) -> Void,
        category: Binding<LibraryCategory>,
        path: Binding<NavigationPath>,
    ) -> some View {
        modifier(ScreenLaunchModifier(showTab: tab, category: category, path: path))
    }
}

private struct ScreenLaunchModifier: ViewModifier {

    let showTab: (String) -> Void
    @Binding var category: LibraryCategory
    @Binding var path: NavigationPath

    @Environment(LibraryStore.self) private var store
    @Environment(PlaylistStore.self) private var playlists

    @State private var done = false
    /// Vrai si la playlist de la cible vient d'être créée ici : seule
    /// celle-là se complète, une playlist existante s'ouvre telle quelle.
    @State private var createdPlaylist = false

    func body(content: Content) -> some View {
        // Les fins de chargement font partie de la clé : une lecture qui
        // s'achève vide ne change ni le nombre de titres ni les playlists,
        // et la cible ne repasserait jamais.
        content.task(id: launchKey) {
            apply()
        }
    }

    private var launchKey: String {
        "\(store.library.isLoading)-\(store.library.songs.count)-"
            + "\(playlists.isLoading)-\(playlists.playlists.map(\.songIds.count))"
    }

    private func apply() {
        guard !done, let target = ScreenLaunch.target else { return }
        let library = store.library
        // L'onglet d'abord : l'application s'ouvre sur l'accueil, et la cible
        // est ailleurs, sauf les réglages.
        showTab(target.kind)
        switch target.kind {
        case "search", "settings", "import":
            done = true
        case "player":
            done = !library.isLoading && !library.songs.isEmpty
        case "album", "artist":
            category = target.kind == "album" ? .albums : .artists
            if target.kind == "album", let album = library.albums.first(where: { $0.title == target.value }) {
                path.append(BrowseRoute.album(album.id))
                done = true
            } else if target.kind == "artist", let artist = library.artists.first(where: { $0.name == target.value }) {
                path.append(BrowseRoute.artist(artist.id))
                done = true
            }
        case "playlist":
            category = .playlists
            // Les deux lectures d'abord : décider avant la fin de celle des
            // titres créerait une playlist vide dans une bibliothèque pleine.
            guard !playlists.isLoading, !library.isLoading else { return }
            // La création ne prend qu'un titre : la playlist se complète aux
            // passages suivants, jusqu'à quatre titres — ou moins, si la
            // bibliothèque n'en a pas autant. Une bibliothèque vide donne
            // une playlist vide, qui s'ouvre sur son état vide.
            let wanted = library.songs.prefix(4).map(\.id)
            guard let playlist = playlists.playlists.first(where: { $0.name == target.value }) else {
                // La création est asynchrone : un passage qui la devance ne
                // doit pas en lancer une seconde.
                if !createdPlaylist {
                    playlists.create(name: target.value, containing: library.songs.first?.id)
                    createdPlaylist = true
                }
                return
            }
            if createdPlaylist, playlist.songIds.count < wanted.count {
                for id in wanted where !playlist.songIds.contains(id) {
                    playlists.add(id, to: playlist.id)
                }
                return
            }
            path.append(BrowseRoute.playlist(playlist.id))
            done = true
        default:
            if let chosen = LibraryCategory(rawValue: target.kind) { category = chosen }
            done = true
        }
    }
}
#endif
