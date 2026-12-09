#if DEBUG
import SwiftUI

/// Ouvre un écran au lancement, pour le capturer au simulateur sans y taper :
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicScreen artists
///
/// Cibles : `albums`, `artists`, `songs`, `playlists` (la pastille ouverte),
/// `search:<requête>`, `album:<titre>`, `artist:<nom>`, `playlist:<nom>`.
/// Une playlist absente est créée avec les quatre premiers titres de la
/// bibliothèque : le simulateur n'a pas d'autre moyen d'en avoir une.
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
    func screenLaunch(
        tab: @escaping (Bool) -> Void,
        category: Binding<LibraryCategory>,
        path: Binding<NavigationPath>,
    ) -> some View {
        modifier(ScreenLaunchModifier(showSearch: tab, category: category, path: path))
    }
}

private struct ScreenLaunchModifier: ViewModifier {

    let showSearch: (Bool) -> Void
    @Binding var category: LibraryCategory
    @Binding var path: NavigationPath

    @Environment(LibraryStore.self) private var store
    @Environment(PlaylistStore.self) private var playlists

    @State private var done = false

    func body(content: Content) -> some View {
        content.task(id: "\(store.library.songs.count)-\(playlists.playlists.map(\.songIds.count))") {
            apply()
        }
    }

    private func apply() {
        guard !done, let target = ScreenLaunch.target else { return }
        let library = store.library
        switch target.kind {
        case "search":
            showSearch(true)
            done = true
        case "album", "artist":
            category = target.kind == "album" ? .albums : .artists
            if target.kind == "album", let album = library.albums.first(where: { $0.title == target.value }) {
                path.append(BrowseRoute.album(album.id))
                done = true
            } else if let artist = library.artists.first(where: { $0.name == target.value }) {
                path.append(BrowseRoute.artist(artist.id))
                done = true
            }
        case "playlist":
            category = .playlists
            guard !playlists.isLoading, library.songs.count >= 4 else { return }
            guard let playlist = playlists.playlists.first(where: { $0.name == target.value }) else {
                playlists.create(name: target.value, containing: library.songs[0].id)
                return
            }
            if playlist.songIds.count < 4 {
                for song in library.songs.prefix(4) where !playlist.songIds.contains(song.id) {
                    playlists.add(song.id, to: playlist.id)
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
