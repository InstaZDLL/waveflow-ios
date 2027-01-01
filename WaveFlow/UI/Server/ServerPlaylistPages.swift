import SwiftUI

/// La page d'une playlist du compte (PL14) : ses titres gardés sur
/// l'appareil, dans l'ordre du serveur. Elle s'ouvre donc hors ligne ;
/// l'écouter demande le serveur.
///
/// Les titres se lisent à l'ouverture, puis seulement quand ils ont pu changer
/// (`PersonalDataStore.playlistSongsRevision`) : une relève qui ramène la
/// playlist modifiée ailleurs la met à jour sous les yeux.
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
                PlaylistSongsPage(
                    name: playlist.name,
                    subtitle: nil,
                    songs: songs,
                    emptyTitle: "Playlist vide.",
                    emptyDetail: "Ajoute-lui des titres depuis le serveur.",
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
                // La position fait l'identité : un titre peut y être deux fois,
                // et le toucher lance celui-là, pas le premier de ses doubles.
                ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                    RemoteArtwork(hash: song.artworkHash) { artwork in
                        RemoteTrackRow(
                            song: song,
                            shownAccount: account,
                            subtitle: song.artist.orUnknownArtist,
                            isCurrent: player.currentTrack?.isRemote(song.id, under: account) == true,
                            artwork: (url: artwork, seed: song.album?.nonBlank ?? song.title),
                            action: account.map { account in
                                { player.play(songs, startIndex: index, account: account) }
                            },
                        )
                    }
                    .sonicListRow(gutter: gutter)
                }
            }
        }
    }
}
