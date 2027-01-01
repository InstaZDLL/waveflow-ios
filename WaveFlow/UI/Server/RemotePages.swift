import SwiftUI

/// La page d'un album du serveur : la page de collection de Sonic
/// (`CollectionPage`) sur un détail chargé par le réseau.
///
/// Lire, Aléatoire et le toucher d'une piste lancent l'album comme file du
/// serveur — à partir de cette piste pour un toucher —, sous le compte qui a
/// lu la page. Une page d'un autre serveur ne montre pas son détail : elle n'a
/// rien à lancer.
///
/// Chargée, sa barre porte le cœur de l'album et « Noter… », et chaque piste
/// les siens dans son menu (D24, D25), puis « Partager le lien » (PL19) ; en
/// attente ou en échec, rien.
///
/// La page demande son détail à son ouverture, puis chaque fois que le compte
/// change : un autre compte vide le store, et la page, encore dans la pile,
/// attendrait sinon pour toujours. Elle ne le demande qu'au serveur d'où elle
/// a été ouverte (`remotePage`).
struct RemoteAlbumScreen: View {

    let albumId: String
    /// Le serveur d'où la page a été ouverte.
    let origin: URL

    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackController.self) private var player

    var body: some View {
        Group {
            switch remotePage(catalog.albumDetails[albumId], account: catalog.account, origin: origin) {
            case .waiting:
                CollectionUnavailable(title: "Chargement de l'album…", detail: "Le serveur envoie ses pistes.")
                    .navigationTitle("Album")
            case .failed(let message, let canRetry):
                CollectionUnavailable(
                    title: "Cette page n'a pas pu être lue.",
                    detail: message,
                    onRetry: canRetry ? { catalog.openAlbum(albumId) } : nil,
                )
                .navigationTitle("Album")
            case .ready(let detail):
                RemoteArtwork(hash: detail.album.artworkHash) { page(detail, artwork: $0) }
            }
        }
        .task(id: catalog.account) {
            if catalog.account?.server == origin { catalog.openAlbum(albumId) }
        }
    }

    private func page(_ detail: RemoteAlbumDetail, artwork: URL?) -> some View {
        let album = detail.album
        // `remotePage` ne rend `.ready` que sous un compte du serveur
        // d'origine : il est là, mais rien ne l'oblige au compilateur.
        let account = catalog.account
        let songs = detail.songs
        return CollectionPage(
            kind: .album,
            title: album.title,
            subtitle: album.artist.orUnknownArtist,
            artworkURL: artwork,
            seed: album.title,
            meta: remoteAlbumMetaLine(songs),
            play: songs.isEmpty ? nil : account.map { account in
                (
                    play: { player.play(songs, startIndex: 0, account: account) },
                    shuffle: { player.playShuffled(songs, account: account) },
                )
            },
        ) { gutter in
            if detail.songs.isEmpty {
                EmptyState(title: "Rien à écouter ici.", detail: "Le serveur ne connaît aucune piste de cet album.")
                    .padding(.horizontal, gutter)
                    .sonicListBlock()
            } else {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    RemoteTrackRow(
                        song: song,
                        shownAccount: account,
                        subtitle: remoteTrackSubtitle(song, on: album),
                        isCurrent: player.currentTrack?.isRemote(song.id, under: account) == true,
                        action: account.map { account in
                            { player.play(songs, startIndex: index, account: account) }
                        },
                    )
                    .sonicListRow(gutter: gutter)
                }
            }
        }
        .personalToolbar(for: ServerEntity(.album, id: album.id), title: album.title, shownAccount: account)
        .toolbar {
            // Sans titre, rien à partager (PL21).
            if let account, !songs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLinkButton(songs: songs, name: album.title, account: account)
                }
            }
        }
    }
}

/// La page d'un artiste du serveur : son disque, son nom, puis ses albums en
/// tuiles, comme la grille de la bibliothèque.
///
/// Sans Lire ni Aléatoire, comme sur Android : le serveur rend ses albums, pas
/// ses pistes. Chargée, sa barre porte son cœur et « Noter… » (D24). Ses apparitions sur les albums des autres (`appearsOn`) ne
/// sont pas montrées : Android ne les montre pas, et c'est une décision à
/// prendre avec lui.
struct RemoteArtistScreen: View {

    let artistId: String
    let origin: URL

    @Environment(CatalogStore.self) private var catalog

    var body: some View {
        Group {
            switch remotePage(catalog.artistDetails[artistId], account: catalog.account, origin: origin) {
            case .waiting:
                CollectionUnavailable(title: "Chargement de l'artiste…", detail: "Le serveur envoie ses albums.")
                    .navigationTitle("Artiste")
            case .failed(let message, let canRetry):
                CollectionUnavailable(
                    title: "Cette page n'a pas pu être lue.",
                    detail: message,
                    onRetry: canRetry ? { catalog.openArtist(artistId) } : nil,
                )
                .navigationTitle("Artiste")
            case .ready(let detail):
                RemoteArtwork(hash: detail.artist.artworkHash) { page(detail, artwork: $0) }
            }
        }
        .task(id: catalog.account) {
            if catalog.account?.server == origin { catalog.openArtist(artistId) }
        }
    }

    private func page(_ detail: RemoteArtistDetail, artwork: URL?) -> some View {
        CollectionPage(
            kind: .artist,
            title: detail.artist.name,
            artworkURL: artwork,
            seed: detail.artist.name,
            meta: remoteArtistMetaLine(detail),
        ) { gutter in
            if detail.albums.isEmpty {
                EmptyState(title: "Aucun album ici.", detail: "Le serveur ne connaît aucun album de cet artiste.")
                    .padding(.horizontal, gutter)
                    .sonicListBlock()
            } else {
                ArtistAlbumGrid(albums: detail.albums, gutter: gutter, origin: origin)
            }
        }
        .personalToolbar(
            for: ServerEntity(.artist, id: detail.artist.id),
            title: detail.artist.name,
            shownAccount: catalog.account,
        )
    }
}

/// Les albums d'un artiste, en rangées de tuiles : l'année sous le titre,
/// comme sur Android — l'artiste est déjà le nom de la page.
///
/// Un écart les sépare de l'en-tête : une piste porte sa propre marge, pas
/// une tuile, dont la pochette toucherait sinon la ligne du compte.
private struct ArtistAlbumGrid: View {

    let albums: [RemoteAlbum]
    let gutter: CGFloat
    let origin: URL

    @Environment(\.openRemoteRoute) private var openRoute
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var width = 0.0

    var body: some View {
        let columns = LibraryGrid.columns(
            forWidth: width - gutter * 2,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
        )
        let rows = stride(from: 0, to: albums.count, by: columns).map { start in
            Array(albums[start ..< min(start + columns, albums.count)])
        }
        Color.clear
            .frame(height: 16)
            .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
            .sonicListBlock()
        ForEach(rows, id: \.first?.id) { row in
            HStack(alignment: .top, spacing: LibraryGrid.spacing) {
                ForEach(row) { album in
                    Button {
                        openRoute(.album(album.id, from: origin))
                    } label: {
                        RemoteAlbumTile(album: album, subtitle: album.year.map(String.init) ?? "")
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                ForEach(row.count ..< columns, id: \.self) { _ in
                    Color.clear.frame(maxWidth: .infinity, maxHeight: 0)
                }
            }
            .padding(.bottom, 16)
            .padding(.horizontal, gutter)
            .sonicListBlock()
        }
    }
}
