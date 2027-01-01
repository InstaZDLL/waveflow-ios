import SwiftUI

/// La pastille « Playlists » de l'écran serveur (PL1, PL2) : les playlists du
/// compte, la plus récemment modifiée d'abord, puis ses playlists
/// intelligentes, sous leur propre intitulé.
///
/// Des lignes de la liste du catalogue, pas une liste à elle, comme
/// `FavoritesList`. Ce qu'elle montre est décidé par `ServerPlaylistRules` ;
/// l'écran relance la relève et la lecture des intelligentes à son ouverture.
struct ServerPlaylistsList: View {

    let gutter: CGFloat

    @Environment(CatalogStore.self) private var catalog
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.openRemoteRoute) private var openRoute

    var body: some View {
        switch ServerPlaylistRules.list(
            state: personalData.state,
            shownAccount: catalog.account,
            isRefreshing: personalData.isRefreshing,
            smart: catalog.smartPlaylists.list,
        ) {
        case .loading:
            loading
        case .signedOut:
            stateRow(EmptyState(
                title: "Aucune session.",
                detail: "Ces playlists sont celles du serveur : connecte-toi pour les retrouver.",
            ))
        case .empty:
            stateRow(EmptyState(
                title: "Aucune playlist sur ce compte.",
                detail: "Celles que tu crées sur le serveur paraîtront ici.",
            ))
        case .lists(let own, let smart):
            ownContent(own)
            if !smart.isEmpty {
                SectionTitle("Playlists intelligentes")
                    .padding(.top, SonicSpacing.inSection)
                    .padding(.horizontal, gutter)
                    .sonicListBlock()
                ForEach(smart) { smartRow($0) }
            }
        }
    }

    @ViewBuilder
    private func ownContent(_ own: OwnPlaylists) -> some View {
        switch own {
        case .loading:
            loading
        case .unreadable:
            unread(ServerPlaylistRules.databaseRefused)
        case .neverReceived:
            unread(ServerPlaylistRules.serverSilent)
        case .playlists(let playlists):
            ForEach(playlists) { ownRow($0) }
        }
    }

    /// La pochette est celle du premier titre, comme sur Android ; sans elle,
    /// la pochette de secours tire sa teinte du nom.
    private func ownRow(_ playlist: ServerPlaylist) -> some View {
        RemoteArtwork(hash: playlist.artworkHash) { artwork in
            CollectionRow(
                picture: .artwork(artwork, seed: playlist.name),
                title: playlist.name,
                subtitle: trackCountLabel(playlist.songCount),
            ) {
                open { .playlist(playlist.id, from: $0) }
            }
        }
        .sonicListRow(gutter: gutter)
    }

    /// Sans pochette : le serveur n'évalue rien pour une liste, et n'a donc
    /// pas de premier titre à montrer.
    private func smartRow(_ playlist: ServerSmartPlaylist) -> some View {
        CollectionRow(
            picture: .artwork(nil, seed: playlist.name),
            title: playlist.name,
            subtitle: ServerPlaylistRules.subtitle(of: playlist),
        ) {
            open { .smartPlaylist(playlist.id, from: $0) }
        }
        .sonicListRow(gutter: gutter)
    }

    private var loading: some View {
        stateRow(EmptyState(title: "Lecture des playlists…", detail: "Un instant."))
    }

    private func unread(_ detail: String) -> some View {
        stateRow(EmptyState(title: "Les playlists du serveur n'ont pas pu être lues.", detail: detail) {
            // Les deux lectures : l'une ou l'autre a pu manquer.
            SonicPill(title: "Réessayer") {
                personalData.refresh()
                catalog.smartPlaylists.refresh()
            }
        })
    }

    private func stateRow(_ state: some View) -> some View {
        state
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }

    private func open(_ route: (URL) -> RemoteRoute) {
        guard let server = catalog.account?.server else { return }
        openRoute(route(server))
    }
}
