import SwiftUI

/// La pochette d'un morceau de la file, en fichier : celle du fichier de
/// l'appareil, ou celle du serveur, résolue par son empreinte comme dans les
/// écrans du catalogue.
///
/// Le lecteur — mini-lecteur, plein écran et sa nappe, file — passe par ici
/// plutôt que par [QueueTrack.artworkURL], qui ne connaît que la pochette
/// locale : il montrerait sinon la pochette de secours sous un morceau du
/// serveur dont la ligne de recherche montre la vraie. Toute la garde —
/// fichier déjà sur disque d'abord, rien sous un autre titulaire ni pour une
/// autre empreinte, chargement lié à la vue — est celle de [RemoteArtwork],
/// pas recopiée.
///
/// Une seule structure pour les deux sources : un morceau local passe une
/// empreinte `nil`, qui ne demande rien. Basculer d'une source à l'autre ne
/// change donc pas l'identité de ce qui est dessiné dedans.
struct TrackArtwork<Content: View>: View {

    let track: QueueTrack?
    @ViewBuilder let content: (URL?) -> Content

    var body: some View {
        RemoteArtwork(hash: track?.remoteTrack?.song.artworkHash) { remote in
            content(track?.artworkURL ?? remote)
        }
    }
}
