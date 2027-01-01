import SwiftUI

/// La page d'une playlist du compte (PL14) : ses titres gardés sur
/// l'appareil, dans l'ordre du serveur. Elle s'ouvre donc hors ligne ;
/// l'écouter demande le serveur.
///
/// Les titres se lisent à l'ouverture, puis seulement quand ils ont pu changer
/// (`PersonalDataStore.playlistSongsRevision`) : une relève qui ramène la
/// playlist modifiée ailleurs la met à jour sous les yeux, un geste d'ici
/// aussi.
struct ServerPlaylistScreen: View {

    let playlistId: String
    /// Le serveur d'où la page a été ouverte.
    let origin: URL

    @Environment(CatalogStore.self) private var catalog
    @Environment(PersonalDataStore.self) private var personalData

    @State private var songs = PlaylistSongsReading.pending

    var body: some View {
        // `ZStack` et non `Group` : ce qui la suit est posé sur une vue stable,
        // et non sur chaque état tour à tour, ce qui relancerait la lecture.
        ZStack {
            switch ServerPlaylistRules.page(
                playlistId,
                origin: origin,
                state: personalData.state,
                shownAccount: catalog.account,
                isRefreshing: personalData.isRefreshing,
                songs: songs,
            ) {
            case .loading:
                CollectionUnavailable(title: "Lecture de la playlist…", detail: "Un instant.")
                    .navigationTitle("Playlist")
            case .failed(let title, let detail, let canRetry):
                CollectionUnavailable(
                    title: title,
                    detail: detail,
                    onRetry: canRetry ? { personalData.rereadPlaylists() } : nil,
                )
                .navigationTitle("Playlist")
            case .ready(let playlist, let songs):
                EditablePlaylistPage(
                    playlist: playlist,
                    songs: songs,
                    account: ServerPlaylistRules.editingAccount(in: personalData.state, shownAccount: catalog.account),
                    // Relus sans attendre `onChange` : une ligne lâchée
                    // reviendrait à sa place le temps d'une image.
                    songsEdited: { self.songs = read() },
                )
            }
        }
        // `onChange` initial plutôt qu'une tâche : la lecture est synchrone,
        // et faite avant la première image, la page s'ouvre sur ses titres.
        .onChange(of: Reading(account: catalog.account, revision: personalData.playlistSongsRevision), initial: true) {
            songs = read()
        }
    }

    private func read() -> PlaylistSongsReading {
        guard let account = catalog.account else { return .pending }
        do {
            return try personalData.songs(ofPlaylist: playlistId, under: account).map(PlaylistSongsReading.songs)
                ?? .unreadable
        } catch {
            return .unreadable
        }
    }

    /// Ce qui fait relire les titres.
    private struct Reading: Equatable {
        let account: CatalogAccount?
        let revision: Int
    }
}

/// La page d'une playlist du compte, prête, et ce qui la modifie (PL14) :
/// « Partager le lien », « Renommer » et « Supprimer » dans sa barre, « Monter », « Descendre » et
/// « Retirer » dans le menu d'un titre, et le glisser d'iOS sous « Modifier »,
/// comme une playlist de l'appareil.
///
/// Ses dialogues vivent avec elle : partie avec une relève, la playlist les
/// emporte, et revenue, elle ne les rouvre pas sur une position dépassée.
private struct EditablePlaylistPage: View {

    let playlist: ServerPlaylist
    let songs: [RemoteSong]
    /// Le compte sous lequel modifier ; `nil`, la page se lit seulement.
    let account: CatalogAccount?
    let songsEdited: () -> Void

    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.playlistEditFailed) private var editFailed
    @Environment(\.dismiss) private var dismiss

    @State private var isRenaming = false
    @State private var newName = ""
    @State private var isDeleting = false
    /// Le titre que « Retirer… » a désigné. La position ne suffit pas : la
    /// liste peut changer pendant que la confirmation est ouverte, et le store
    /// refuse alors plutôt que d'en retirer un autre.
    @State private var removing: PlaylistEntry?

    var body: some View {
        PlaylistSongsPage(
            name: playlist.name,
            subtitle: nil,
            songs: songs,
            emptyTitle: "Playlist vide.",
            emptyDetail: "Ajoute-lui des titres depuis leur menu, dans le catalogue.",
            editing: account.map { account in
                PlaylistEditing(
                    move: { entry, destination in move(entry, to: destination, as: account) },
                    remove: { removing = $0 },
                )
            },
        )
        .toolbar {
            if let account {
                // iOS ne réordonne une liste qu'en mode édition. Gardé même
                // pour un titre seul : retirer l'avant-dernier pendant
                // l'édition emporterait sinon le bouton qui la termine.
                if !songs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { EditButton() }
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLinkButton(songs: songs, name: playlist.name, account: account)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Options de la playlist", systemImage: "ellipsis.circle") {
                        Button("Renommer", systemImage: "pencil") {
                            newName = playlist.name
                            isRenaming = true
                        }
                        Button("Supprimer", systemImage: "trash", role: .destructive) { isDeleting = true }
                    }
                }
            }
        }
        .playlistNameAlert(
            "Renommer la playlist",
            confirmLabel: "Renommer",
            isPresented: $isRenaming,
            name: $newName,
            onConfirm: { name in
                guard let account else { return }
                editFailed(personalData.renamePlaylist(playlist.id, to: name, as: account))
            },
        )
        // Des alertes : iOS 26 accroche un `confirmationDialog` à la vue qui le
        // porte, et sa bulle désignerait ici la pochette, pas le titre visé.
        .alert("Supprimer « \(playlist.name) » ?", isPresented: $isDeleting) {
            Button("Annuler", role: .cancel) {}
            Button("Supprimer", role: .destructive) {
                guard let account else { return }
                let result = personalData.deletePlaylist(playlist.id, as: account)
                // On quitte tout de suite : rester dirait « plus là ».
                if result == .accepted { dismiss() } else { editFailed(result) }
            }
        } message: {
            Text("Elle disparaîtra du serveur et de tous tes appareils. Les morceaux, eux, restent.")
        }
        .alert(
            "Retirer « \(removing?.song.title ?? "") » de « \(playlist.name) » ?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing,
        ) { entry in
            Button("Annuler", role: .cancel) {}
            Button("Retirer", role: .destructive) {
                guard let account else { return }
                finish(personalData.removeSong(
                    at: entry.position,
                    expecting: entry.song.id,
                    fromPlaylist: playlist.id,
                    as: account,
                ))
            }
        }
    }

    private func move(_ entry: PlaylistEntry, to destination: Int, as account: CatalogAccount) {
        finish(personalData.moveSong(
            from: entry.position,
            to: destination,
            expecting: entry.song.id,
            inPlaylist: playlist.id,
            as: account,
        ))
    }

    private func finish(_ result: PlaylistEditResult) {
        songsEdited()
        editFailed(result)
    }
}

/// Ce que la page d'une playlist fait de ses titres ; absent d'une
/// intelligente, que ses règles remplissent (PL18).
private struct PlaylistEditing {
    let move: (_ entry: PlaylistEntry, _ destination: Int) -> Void
    let remove: (PlaylistEntry) -> Void
}

/// La page d'une playlist intelligente (PL17) : évaluée par le serveur à
/// chaque ouverture, lue et jouée, jamais modifiée ici (PL18).
struct SmartPlaylistScreen: View {

    let playlistId: String
    let origin: URL

    @Environment(CatalogStore.self) private var catalog

    var body: some View {
        // `ZStack` et non `Group` : ce qui la suit est posé sur une vue stable,
        // et non sur chaque état tour à tour, ce qui relancerait la lecture.
        ZStack {
            switch remotePage(catalog.smartPlaylists.page(of: playlistId), account: catalog.account, origin: origin) {
            case .waiting:
                CollectionUnavailable(
                    title: "Évaluation de la playlist…",
                    detail: "Le serveur choisit ses titres selon ses règles.",
                )
                .navigationTitle("Playlist")
            case .failed(let message, let canRetry):
                CollectionUnavailable(
                    title: "Cette playlist n'a pas pu être évaluée.",
                    detail: message,
                    onRetry: canRetry ? { catalog.smartPlaylists.open(playlistId) } : nil,
                )
                .navigationTitle("Playlist")
            case .ready(let detail):
                PlaylistSongsPage(
                    name: detail.playlist.name,
                    subtitle: "Intelligente",
                    songs: detail.songs,
                    emptyTitle: "Rien à écouter ici.",
                    emptyDetail: "Aucun titre ne répond à ses règles pour l'instant.",
                )
            }
        }
        .task(id: catalog.account) {
            if catalog.account?.server == origin { catalog.smartPlaylists.open(playlistId) }
        }
    }
}

/// Ce que partagent les deux pages : les titres d'une playlist du serveur,
/// Lire, Aléatoire, et le toucher d'un titre qui lance la playlist entière à
/// partir de lui.
private struct PlaylistSongsPage: View {

    let name: String
    let subtitle: String?
    let songs: [RemoteSong]
    let emptyTitle: String
    let emptyDetail: String
    var editing: PlaylistEditing?

    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackController.self) private var player

    var body: some View {
        RemoteArtwork(hash: songs.first?.artworkHash) { page(artwork: $0) }
    }

    private func page(artwork: URL?) -> some View {
        let account = catalog.account
        return CollectionPage(
            kind: .playlist,
            title: name,
            subtitle: subtitle,
            artworkURL: artwork,
            seed: name,
            meta: ServerPlaylistRules.metaLine(songs),
            play: songs.isEmpty ? nil : account.map { account in
                (
                    play: { player.play(songs, startIndex: 0, account: account) },
                    shuffle: { player.playShuffled(songs, account: account) },
                )
            },
        ) { gutter in
            if songs.isEmpty {
                EmptyState(title: emptyTitle, detail: emptyDetail)
                    .padding(.horizontal, gutter)
                    .sonicListBlock()
            } else {
                // Un titre peut y être deux fois : le toucher lance celui-là,
                // pas le premier de ses doubles.
                let entries = ServerPlaylistRules.entries(songs)
                ForEach(entries) { entry in
                    let song = entry.song
                    RemoteArtwork(hash: song.artworkHash) { artwork in
                        RemoteTrackRow(
                            song: song,
                            shownAccount: account,
                            subtitle: song.artist.orUnknownArtist,
                            isCurrent: player.currentTrack?.isRemote(song.id, under: account) == true,
                            artwork: (url: artwork, seed: song.album?.nonBlank ?? song.title),
                            action: account.map { account in
                                { player.play(songs, startIndex: entry.position, account: account) }
                            },
                            playlistActions: editing.map { actions(of: entry, by: $0) },
                        )
                    }
                    .swipeActions(edge: .trailing) {
                        if let editing {
                            // Sans le rôle destructif : il ferait partir la
                            // ligne avant la confirmation. Sans icône : iOS
                            // n'écrit en blanc que le libellé, et elle
                            // prendrait l'encre de la page.
                            Button("Retirer") { editing.remove(entry) }
                                .tint(.sonicDestructiveUnderWhite)
                        }
                    }
                    .sonicListRow(gutter: gutter)
                }
                .onMove(perform: editing.map { editing in
                    { source, offset in
                        guard let from = source.first, source.count == 1 else { return }
                        editing.move(entries[from], ServerPlaylistRules.destination(movingFrom: from, toOffset: offset))
                    }
                })
            }
        }
    }

    private func actions(of entry: PlaylistEntry, by editing: PlaylistEditing) -> PlaylistEntryActions {
        PlaylistEntryActions(
            moveUp: entry.position > 0 ? { editing.move(entry, entry.position - 1) } : nil,
            moveDown: entry.position < songs.count - 1 ? { editing.move(entry, entry.position + 1) } : nil,
            remove: { editing.remove(entry) },
        )
    }
}
