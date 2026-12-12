import SwiftUI

extension EnvironmentValues {
    /// Le compte connecté au serveur, posé par `RootView` (et la galerie)
    /// d'après la même connexion que le chargeur de pochettes : la pochette
    /// d'un morceau de la file ne se demande que sous le compte de la file.
    @Entry var catalogAccount: CatalogAccount? = nil
}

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
/// Un morceau d'un compte qui n'est plus connecté ne passe aucune empreinte
/// ([QueueTrack.serverArtworkHash(under:queueLeftItsAccount:)]) : elle
/// partirait vers le serveur du nouveau compte. Une file qui a quitté son
/// compte n'en passe plus non plus quand il revient
/// (`PlaybackController.queueLeftItsAccount`) : son morceau finit sans
/// pochette, comme à l'écran verrouillé, jusqu'au prochain lancement. Le compte vient de l'environnement plutôt que du
/// lecteur, qui l'apprend par un `onChange` : posé dans le même `body` que
/// la connexion qui change le titulaire du chargeur, il change avec lui,
/// et la vue ne voit pas de passe où le nouveau titulaire reçoit l'empreinte
/// de l'ancien compte. Ordre non éprouvé par un test, comme toute la vue.
///
/// Une seule structure pour les deux sources : un morceau local passe une
/// empreinte `nil`, qui ne demande rien. Basculer d'une source à l'autre ne
/// change donc pas l'identité de ce qui est dessiné dedans.
struct TrackArtwork<Content: View>: View {

    let track: QueueTrack?
    @ViewBuilder let content: (URL?) -> Content

    @Environment(\.catalogAccount) private var account
    @Environment(PlaybackController.self) private var player

    var body: some View {
        let hash = track?.serverArtworkHash(under: account, queueLeftItsAccount: player.queueLeftItsAccount)
        RemoteArtwork(hash: hash) { remote in
            content(track?.artworkURL ?? remote)
        }
    }
}
