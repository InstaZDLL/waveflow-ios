import SwiftUI

extension EnvironmentValues {
    /// D'où les écrans du serveur tirent leurs pochettes : le chargeur de
    /// `WaveFlowApp`, ou le faux de la galerie. Sans lui, la pochette de
    /// secours.
    @Entry var serverArtwork: (any ServerArtworkSource)? = nil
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
    /// Le fichier chargé, avec l'empreinte et le titulaire pour lesquels il
    /// l'a été : une ligne recyclée pour un autre album, ou un compte qui
    /// change, ne montre pas la pochette d'avant le temps de charger la
    /// sienne.
    @State private var loaded: Loaded?

    var body: some View {
        let scope = source?.scope
        let file = source?.cachedFile(for: hash)
            ?? loaded.flatMap { $0.hash == hash && $0.scope == scope ? $0.file : nil }
        content(file)
            .task(id: Loaded.Key(hash: hash, scope: scope)) {
                guard let source, file == nil, let url = await source.file(for: hash) else { return }
                // La tâche annulée — la ligne est partie, ou l'empreinte a
                // changé — n'écrit rien : la suivante écrira la sienne.
                guard !Task.isCancelled else { return }
                loaded = Loaded(hash: hash, scope: scope, file: url)
            }
    }

    private struct Loaded {
        struct Key: Hashable {
            let hash: String?
            let scope: ArtworkScope?
        }

        let hash: String?
        let scope: ArtworkScope?
        let file: URL
    }
}
