//
//  WaveFlowApp.swift
//  WaveFlow
//
//  Created by Nayeon Im on 09.08.2026.
//

import SwiftUI

@main
struct WaveFlowApp: App {

    /// Conteneur d'injection manuel, comme l'`AppContainer` d'Android : la
    /// bibliothèque, le lecteur et les playlists vivent aussi longtemps que
    /// l'app, pas le temps d'un écran. Un vrai conteneur (Swinject, Factory…)
    /// plus tard, si le graphe le justifie.
    @State private var libraryStore = LibraryStore(repository: DocumentsMusicRepository())
    @State private var player = PlaybackController()
    @State private var playlistStore = makePlaylistStore()
    @State private var serverConnection = ServerConnection()

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // La galerie des fondations de Sonic : seulement par argument de
            // lancement, jamais depuis l'interface (voir `SonicGallery`).
            if SonicGallery.isRequested {
                SonicGallery(pages: SonicGallery.requestedPages)
                    .environment(player)
            } else {
                root
            }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        RootView()
            .sonicTheme()
            .environment(libraryStore)
            .environment(player)
            .environment(playlistStore)
            .environment(serverConnection)
    }

    /// Le stockage des playlists, ouvert au démarrage.
    ///
    /// L'ouverture ne peut pas échouer : [PlaylistPersistence] dégrade par
    /// paliers plutôt que d'empêcher le démarrage, et rédige ce qu'il faut en
    /// dire à l'utilisateur. Refuser de démarrer le forcerait à désinstaller —
    /// donc à perdre `Documents`, et avec lui toute sa musique importée.
    ///
    /// La galerie n'ouvre pas le vrai magasin : elle n'en lit rien, et une
    /// ouverture qui remplacerait un magasin illisible le ferait sans que
    /// l'avis de récupération soit jamais montré — `RootView` n'est pas monté.
    private static func makePlaylistStore() -> PlaylistStore {
        #if DEBUG
        if SonicGallery.isRequested {
            return PlaylistStore(repository: InMemoryPlaylistRepository())
        }
        #endif
        let opening = PlaylistPersistence.open()
        return PlaylistStore(repository: opening.repository, storageNotice: opening.outcome.notice)
    }
}
