import SwiftUI

extension EnvironmentValues {
    /// D'où les écrans du serveur tirent leurs pochettes : le chargeur de
    /// `WaveFlowApp`, ou le faux de la galerie. Sans lui, la pochette de
    /// secours.
    @Entry var serverArtwork: (any ServerArtworkSource)? = nil

    /// Le compte connecté au serveur, posé par `RootView` (et la galerie)
    /// d'après la même connexion que le chargeur de pochettes : la pochette
    /// d'un morceau de la file ne se demande que sous le compte de la file,
    /// et chaque pochette ne se télécharge que sous ce compte
    /// (`ServerArtworkSource.file(for:expecting:)`).
    @Entry var catalogAccount: CatalogAccount? = nil
}

/// Résout l'empreinte d'une pochette du serveur en fichier local, et le passe
/// au composant qui la montre — `AlbumTile`, `ArtistPortrait`, `TrackRow`,
/// `CollectionPage`, inchangés : ils lisent une URL de fichier comme pour la
/// bibliothèque, nappe de la pochette comprise (`ArtworkAccent`).
///
/// `nil` tant que rien n'est chargé, sans empreinte, en échec ou sous un autre
/// titulaire : le composant montre alors la pochette de secours. Une
/// pochette déjà sur disque est là dès la première image, sans tâche.
///
/// Le chargement vit avec la vue (`.task`) : une ligne qui sort de l'écran
/// annule le sien, et deux lignes de la même empreinte attendent le même
/// téléchargement (`SharedLoads`).
struct RemoteArtwork<Content: View>: View {

    let hash: String?
    @ViewBuilder let content: (URL?) -> Content

    @Environment(\.serverArtwork) private var source
    /// Le compte sous lequel l'écran a été dessiné : le chargeur ne télécharge
    /// rien si son titulaire n'est déjà plus celui-là.
    @Environment(\.catalogAccount) private var account
    /// Le fichier chargé, avec l'empreinte, le titulaire et le compte attendu
    /// pour lesquels il l'a été : une ligne recyclée pour un autre album, ou
    /// un compte qui change, ne montre pas la pochette d'avant le temps de
    /// charger la sienne.
    @State private var loaded: Loaded?

    var body: some View {
        let key = Loaded.Key(hash: hash, scope: source?.scope, account: account)
        let file = source?.cachedFile(for: hash) ?? loaded.flatMap { loaded in
            // Le système peut vider `Caches` pendant que la vue garde son
            // état : un chemin disparu laisse la tâche recharger à la
            // prochaine apparition, au lieu de rester sur une image absente.
            // Non éprouvé par un test, comme toute cette vue.
            loaded.key == key && FileManager.default.fileExists(atPath: loaded.file.path) ? loaded.file : nil
        }
        content(file)
            // Le compte attendu fait partie de la clé : le titulaire et le
            // compte de l'environnement viennent de la même connexion, mais
            // rien ne garantit qu'ils arrivent dans la même passe. Un titulaire
            // changé avant le compte fait refuser la demande par le chargeur ;
            // le compte arrivé ensuite relance le chargement, au lieu de
            // laisser la pochette de secours jusqu'à la prochaine apparition.
            // Ordre non éprouvé, comme toute cette vue.
            .task(id: key) {
                // Sans garde sur le `file` du dernier `body` : SwiftUI ne le
                // recalcule pas forcément quand la vue réapparaît, et la tâche
                // relancée lirait un fichier que le système a pu effacer
                // depuis. `file(for:)` regarde le disque d'abord : une pochette
                // déjà là ne coûte qu'un `fileExists`, sans requête.
                //
                // Un fichier chargé puis effacé est oublié avant le
                // rechargement : le cache le réécrit au même chemin, et un état
                // égal à l'ancien ne redessinerait pas la vue, restée sur la
                // pochette de secours.
                if let loaded, !FileManager.default.fileExists(atPath: loaded.file.path) {
                    self.loaded = nil
                }
                guard let source, let url = await source.file(for: hash, expecting: account) else { return }
                // La tâche annulée — la ligne est partie, ou l'empreinte a
                // changé — n'écrit rien : la suivante écrira la sienne.
                guard !Task.isCancelled else { return }
                let fresh = Loaded(key: key, file: url)
                // Le même fichier à chaque réapparition : rien à redessiner.
                if loaded != fresh { loaded = fresh }
            }
    }

    private struct Loaded: Equatable {
        struct Key: Hashable {
            let hash: String?
            let scope: ArtworkScope?
            let account: CatalogAccount?
        }

        let key: Key
        let file: URL
    }
}
