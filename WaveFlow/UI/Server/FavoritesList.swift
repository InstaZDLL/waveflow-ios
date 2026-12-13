import SwiftUI

/// La pastille « Favoris » de l'écran serveur (D26 à D29) : « Reprendre »
/// (les signets), les titres, les albums et les artistes favoris du compte,
/// chacun dans l'ordre de la vue — ceux posés sur l'appareil et pas encore
/// remis en tête, puis le plus récent d'abord —, puis « Écouté récemment sur
/// le serveur », ses 50 dernières écoutes terminées.
///
/// Des lignes de la liste du catalogue, pas une liste à elle : le titre
/// d'écran et les pastilles restent au-dessus, comme pour les albums et les
/// artistes. Ce qu'elle montre est décidé par `PersonalRules.favoritesBody` ;
/// l'écran appelle `PersonalDataStore.refresh()` à son ouverture (D10).
///
/// Chaque ligne demande sa fiche quand elle paraît, et seulement alors (D27) :
/// la liste ne compose que ce qui est à l'écran, et la tâche de la ligne
/// s'annule quand elle en sort. Une piste s'y joue comme dans une page
/// d'album du serveur : les titres lus de sa section forment la file, à
/// partir d'elle — et une piste longue y reprend à son signet, par la règle
/// du lecteur. Une écoute de l'historique se lit seule, comme Android :
/// l'historique n'est pas une file.
struct FavoritesList: View {

    let gutter: CGFloat

    @Environment(CatalogStore.self) private var catalog
    @Environment(PersonalDataStore.self) private var personalData

    var body: some View {
        switch PersonalRules.favoritesBody(
            state: personalData.state,
            shownAccount: catalog.account,
            cards: catalog.cards.lookups,
        ) {
        case .loading:
            stateRow(EmptyState(title: "Lecture des favoris…", detail: "Un instant."))
        case .signedOut:
            stateRow(EmptyState(
                title: "Aucune session.",
                detail: "Les favoris sont ceux du serveur : connecte-toi pour les retrouver.",
            ))
        case .unreadable:
            stateRow(EmptyState(
                title: "Les favoris n'ont pas pu être lus.",
                detail: "La base de l'appareil a refusé la lecture.",
            ) {
                // Relance la lecture de la base, comme la réouverture de la
                // pastille (D26).
                SonicPill(title: "Réessayer") { personalData.refresh() }
            })
        case .empty:
            stateRow(EmptyState(
                title: "Aucun favori.",
                detail: "Touche le cœur d'une piste, d'un album ou d'un artiste du serveur.",
            ))
        case .sections(let sections):
            content(sections)
        }
    }

    @ViewBuilder
    private func content(_ sections: FavoriteSections) -> some View {
        if !sections.resume.isEmpty {
            sectionTitle("Reprendre")
            let queue = sections.resumableTracks
            ForEach(sections.resume) { row in
                FavoriteTrackRow(row: row, queue: queue)
                    .sonicListRow(gutter: gutter)
            }
        }
        if !sections.tracks.isEmpty {
            sectionTitle("Titres")
            // Une file par section, faite une fois : chaque ligne la partage.
            let queue = sections.playableTracks
            ForEach(sections.tracks) { row in
                FavoriteTrackRow(row: row, queue: queue)
                    .sonicListRow(gutter: gutter)
            }
        }
        if !sections.albums.isEmpty {
            sectionTitle("Albums")
            ForEach(sections.albums) { row in
                FavoriteCollectionRow(row: row)
                    .sonicListRow(gutter: gutter)
            }
        }
        if !sections.artists.isEmpty {
            sectionTitle("Artistes")
            ForEach(sections.artists) { row in
                FavoriteCollectionRow(row: row)
                    .sonicListRow(gutter: gutter)
            }
        }
        if !sections.history.isEmpty {
            sectionTitle("Écouté récemment sur le serveur")
            ForEach(sections.history) { row in
                FavoriteTrackRow(row: row, queue: nil)
                    .sonicListRow(gutter: gutter)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        SectionTitle(title)
            .padding(.top, SonicSpacing.inSection)
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }

    private func stateRow(_ state: some View) -> some View {
        state
            .padding(.horizontal, gutter)
            .sonicListBlock()
    }
}

/// Une ligne de titre favori. Sans fiche, elle attend (« Chargement… ») ; en
/// échec, elle le dit, et la toucher redemande. Lue, elle se joue, avec le
/// menu de toute piste du serveur.
private struct FavoriteTrackRow: View {

    let row: FavoriteRow
    /// Les titres lus de la section, dans l'ordre : la file qu'elle lance ;
    /// `nil` pour une écoute de l'historique, qui se lit seule.
    let queue: [RemoteSong]?

    @Environment(CatalogStore.self) private var catalog
    @Environment(PlaybackController.self) private var player

    /// Avance à chaque « Touche pour réessayer » : la tâche de la ligne
    /// repart, et redemande la fiche.
    @State private var attempt = 0

    var body: some View {
        Group {
            if case .track(let song) = row.card {
                RemoteArtwork(hash: song.artworkHash) { artwork in
                    RemoteTrackRow(
                        song: song,
                        shownAccount: catalog.account,
                        subtitle: row.subtitle,
                        isCurrent: player.currentTrack?.isRemote(song.id, under: catalog.account) == true,
                        artwork: (url: artwork, seed: song.album?.nonBlank ?? song.title),
                        action: catalog.account.map { account in
                            {
                                let songs = queue.flatMap { $0.contains(song) ? $0 : nil } ?? [song]
                                player.play(songs, startIndex: songs.firstIndex(of: song) ?? 0, account: account)
                            }
                        },
                    )
                }
            } else {
                TrackRow(
                    title: row.title,
                    subtitle: row.subtitle,
                    artwork: (url: nil, seed: row.pictureName),
                    action: row.isUnavailable ? { attempt += 1 } : nil,
                )
            }
        }
        // Le compte fait partie de la clé : sous un autre compte qui a le même
        // favori, la ligne peut survivre au changement (la vue du nouveau
        // compte se lit dans le même rendu) et doit redemander sa fiche.
        .task(id: CardRequest(account: catalog.account, attempt: attempt)) {
            await catalog.cards.load(row.entity)
        }
    }
}

/// Une ligne d'album ou d'artiste favori : elle ouvre sa page, fiche ou pas —
/// la page se charge d'elle-même. En échec, le toucher redemande aussi la
/// fiche, pour le retour.
private struct FavoriteCollectionRow: View {

    let row: FavoriteRow

    @Environment(CatalogStore.self) private var catalog
    @Environment(\.openRemoteRoute) private var openRoute

    @State private var attempt = 0

    var body: some View {
        RemoteArtwork(hash: artworkHash) { artwork in
            CollectionRow(picture: picture(artwork), title: row.title, subtitle: subtitle) {
                if row.isUnavailable { attempt += 1 }
                guard let server = catalog.account?.server else { return }
                switch row.entity.kind {
                case .album: openRoute(.album(row.entity.id, from: server))
                case .artist: openRoute(.artist(row.entity.id, from: server))
                case .track: break
                }
            }
        }
        // Le compte fait partie de la clé : sous un autre compte qui a le même
        // favori, la ligne peut survivre au changement (la vue du nouveau
        // compte se lit dans le même rendu) et doit redemander sa fiche.
        .task(id: CardRequest(account: catalog.account, attempt: attempt)) {
            await catalog.cards.load(row.entity)
        }
    }

    private var artworkHash: String? {
        switch row.card {
        case .album(let album): album.artworkHash
        case .artist(let artist): artist.artworkHash
        case .track, nil: nil
        }
    }

    /// Un artiste est un disque, partout ; un album, sa pochette.
    private func picture(_ artwork: URL?) -> CollectionRow.Picture {
        row.entity.kind == .artist
            ? .portrait(name: row.pictureName, artwork)
            : .artwork(artwork, seed: row.pictureName)
    }

    /// Le nombre d'albums d'un artiste, quand sa fiche le porte.
    private var subtitle: String? {
        if case .artist(let artist) = row.card { return artist.albumCount.map(albumCountLabel) }
        return row.subtitle
    }
}

/// La clé de la tâche d'une ligne : un nouvel essai, ou un autre compte,
/// relance sa demande.
private struct CardRequest: Equatable {
    let account: CatalogAccount?
    let attempt: Int
}
