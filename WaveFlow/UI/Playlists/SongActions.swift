import SwiftUI

/// Les actions d'une ligne de titre : *Ajouter à une playlist*, *Voir
/// l'album*, *Voir l'artiste* — le menu de la spec Sonic.
///
/// Posées deux fois sur chaque ligne : dans le menu « ⋯ » de `TrackRow`, le
/// chemin visible, et dans l'appui long (`contextMenu`), le geste d'iOS. Une
/// page n'offre pas d'aller vers elle-même : la page d'un album masque « Voir
/// l'album » ([showsAlbum]), celle d'un artiste « Voir l'artiste ».
///
/// La sélection appartient à l'écran, pas à la ligne ([songToAdd]) : une
/// seule feuille d'ajout pour toute la liste. Une feuille par ligne serait
/// attachée à une vue que la liste peut recycler en défilant.
struct SongActions: View {

    let song: Song
    @Binding var songToAdd: Song?
    var showsAlbum = true
    var showsArtist = true

    @Environment(\.openRoute) private var openRoute

    var body: some View {
        Button("Ajouter à une playlist…", systemImage: "text.badge.plus") {
            songToAdd = song
        }
        if showsAlbum {
            Button("Voir l'album", systemImage: "square.stack") {
                openRoute(.album(song.albumId))
            }
        }
        if showsArtist {
            Button("Voir l'artiste", systemImage: "music.microphone") {
                openRoute(.artist(song.artistId))
            }
        }
    }
}
