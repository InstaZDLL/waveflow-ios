import SwiftUI

/// La page d'un album : sa pochette, son nom, ses pistes.
///
/// L'écran ne reçoit que l'identifiant et relit la bibliothèque, comme les
/// routes paramétrées d'Android : si un scan retire un fichier pendant qu'on
/// est dessus, l'affichage suit au lieu de montrer un instantané périmé.
///
/// Pas de numéro de piste ni d'année : le scanner ne les lit pas, et les
/// pistes sont dans l'ordre de la bibliothèque (par titre). La page ne les
/// invente pas.
struct AlbumDetailScreen: View {

    let albumId: String

    @Environment(LibraryStore.self) private var store
    @Environment(PlaybackController.self) private var player

    /// Morceau dont la feuille « ajouter à une playlist » est ouverte.
    @State private var songToAdd: Song?

    var body: some View {
        Group {
            if let album = store.library.album(albumId) {
                // Lu une fois par rendu, puis passé à l'en-tête et aux lignes.
                let songs = store.library.songsOfAlbum(albumId)
                CollectionPage(
                    kind: .album,
                    title: album.title,
                    subtitle: album.displayArtist,
                    artworkURL: album.artworkURL,
                    seed: album.title,
                    songs: songs,
                ) { gutter in
                    ForEach(songs) { song in
                        LibraryTrackRow(
                            song: song,
                            // L'artiste seulement s'il n'est pas celui de
                            // l'album : un featuring se dit, le reste se tait.
                            subtitle: song.displayArtist == album.displayArtist ? nil : song.displayArtist,
                            showsArtwork: false,
                            play: { player.play(song, in: songs) },
                        ) {
                            SongActions(song: song, songToAdd: $songToAdd, showsAlbum: false)
                        }
                        .sonicListRow(gutter: gutter)
                    }
                }
            } else {
                CollectionUnavailable.forLibrary(store, missing: "Album introuvable")
                    .navigationTitle("Album")
            }
        }
        .sheet(item: $songToAdd) { AddToPlaylistSheet(song: $0) }
    }
}
