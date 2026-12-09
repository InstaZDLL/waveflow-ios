import SwiftUI

/// La page d'un artiste, dans la grammaire de celle d'un album : son disque,
/// son nom, tous ses titres, chacun avec son album.
struct ArtistDetailScreen: View {

    let artistId: String

    @Environment(LibraryStore.self) private var store
    @Environment(PlaybackController.self) private var player

    /// Morceau dont la feuille « ajouter à une playlist » est ouverte.
    @State private var songToAdd: Song?

    var body: some View {
        Group {
            if let artist = store.library.artist(artistId) {
                let songs = store.library.songsOfArtist(artistId)
                CollectionPage(
                    kind: .artist,
                    title: artist.name,
                    artworkURL: artist.artworkURL,
                    seed: artist.name,
                    songs: songs,
                ) { gutter in
                    ForEach(songs) { song in
                        LibraryTrackRow(
                            song: song,
                            // Le crédit complet et l'album, comme Android : un
                            // featuring se lit ici, que le nom de la page tait.
                            subtitle: "\(song.displayArtist) · \(song.displayAlbum)",
                            play: { player.play(song, in: songs) },
                        ) {
                            SongActions(song: song, songToAdd: $songToAdd, showsArtist: false)
                        }
                        .sonicListRow(gutter: gutter)
                    }
                }
            } else {
                CollectionUnavailable.forLibrary(store, missing: "Artiste introuvable")
                    .navigationTitle("Artiste")
            }
        }
        .sheet(item: $songToAdd) { AddToPlaylistSheet(song: $0) }
    }
}
