import SwiftUI

/// La pastille « Playlists » de l'écran serveur (PL1, PL2) : les playlists du
/// compte, la plus récemment modifiée d'abord, puis ses playlists
/// intelligentes, sous leur propre intitulé. « Nouvelle playlist » les précède
/// (PL16), et celles qui viennent d'être créées suivent, « En attente ».
///
/// Des lignes de la liste du catalogue, pas une liste à elle, comme
/// `FavoritesList`. En tête, la file laissée sur un autre appareil (PL22). Ce
/// qu'elle montre est décidé par `ServerPlaylistRules` ;
/// l'écran relance la relève et la lecture des intelligentes à son ouverture.
struct ServerPlaylistsList: View {

    let gutter: CGFloat

    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackController.self) private var player
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.openRemoteRoute) private var openRoute
    @Environment(\.createServerPlaylist) private var createPlaylist

    var body: some View {
        if let account = catalog.account, let queue = catalog.leftQueue.queue { queueRow(queue, under: account) }
        let editingAccount = ServerPlaylistRules.editingAccount(in: personalData.state, shownAccount: catalog.account)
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
                detail: "Crées-en une, puis ajoute-lui des titres depuis leur menu.",
            ) {
                if let editingAccount {
                    PrimaryPill(title: "Nouvelle playlist", systemImage: "plus") { createPlaylist(editingAccount) }
                }
            })
        case .lists(let own, let pending, let smart):
            if let editingAccount {
                SonicPill(title: "Nouvelle playlist", systemImage: "plus") { createPlaylist(editingAccount) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .padding(.horizontal, gutter)
                    .sonicListBlock()
            }
            ForEach(pending) { pendingRow($0) }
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

    /// La toucher la reprend (PL23) : elle remplace celle du lecteur, comme tout
    /// lancement. La pochette est celle du titre où elle en était.
    private func queueRow(_ queue: LeftQueue, under account: CatalogAccount) -> some View {
        RemoteArtwork(hash: queue.songs[queue.startIndex].artworkHash) { artwork in
            CollectionRow(
                picture: .artwork(artwork, seed: queue.songs[queue.startIndex].title),
                title: ServerPlaylistRules.title(of: queue),
                subtitle: trackCountLabel(queue.songs.count),
            ) {
                player.resume(queue, account: account)
            }
        }
        .accessibilityHint("Reprend la lecture")
        .sonicListRow(gutter: gutter)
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

    /// Sans geste : le serveur ne l'a pas encore nommée, rien ne l'ouvrirait
    /// (PL13).
    private func pendingRow(_ playlist: PendingServerPlaylist) -> some View {
        RemoteArtwork(hash: playlist.artworkHash) { artwork in
            CollectionRow(
                picture: .artwork(artwork, seed: playlist.name),
                title: playlist.name,
                subtitle: ServerPlaylistRules.subtitle(of: playlist),
            )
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
            // Toutes les lectures de la pastille : ouverte hors ligne, chacune a
            // pu manquer.
            SonicPill(title: "Réessayer") {
                personalData.refresh()
                catalog.refreshPlaylistExtras()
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
