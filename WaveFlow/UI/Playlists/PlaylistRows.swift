import SwiftUI

/// Les playlists de la bibliothèque, sous la pastille « Playlists » : une
/// ligne par playlist, la pochette de son premier titre, son nom, son compte.
///
/// Des lignes et non un écran : elles se posent dans la liste de la
/// bibliothèque, sous son titre et son sélecteur — une seule surface qui
/// défile. Les états (lecture, échec, aucune playlist) sont des lignes eux
/// aussi.
struct PlaylistRows: View {

    let editor: PlaylistEditor
    let gutter: CGFloat

    @Environment(PlaylistStore.self) private var store
    @Environment(LibraryStore.self) private var libraryStore
    @Environment(\.openRoute) private var openRoute

    var body: some View {
        // La même décision que le compte de la rangée du tri
        // (`PlaylistListing`) : la liste et son compte ne se contredisent pas.
        switch PlaylistListing(isLoading: store.isLoading, errorMessage: store.errorMessage, count: store.playlists.count) {
        case .loading:
            EmptyState(title: "Lecture des playlists…", detail: "Un instant.")
                .padding(.horizontal, gutter)
                .sonicListBlock()
        case .failed(let message):
            EmptyState(title: "Playlists illisibles", detail: message) {
                SonicPill(title: "Réessayer") { store.retry() }
            }
            .padding(.horizontal, gutter)
            .sonicListBlock()
        case .empty:
            EmptyState(
                title: "Aucune playlist",
                detail: "Crée-en une, puis ajoute-y des titres depuis leur menu.",
            ) {
                PrimaryPill(title: "Nouvelle playlist", systemImage: "plus", action: editor.startCreating)
            }
            .padding(.horizontal, gutter)
            .sonicListBlock()
        case .list:
            ForEach(store.playlists) { playlist in
                // Les morceaux résolus, pas les identifiants stockés : un
                // fichier disparu de `Documents` ne doit pas être compté, sinon
                // le nombre affiché ici ne correspond pas à ce qu'on voit en
                // ouvrant.
                let songs = playlist.songs(in: libraryStore.library)

                CollectionRow(
                    // La pochette du premier morceau tient lieu de visuel,
                    // faute d'image propre à la playlist.
                    picture: .artwork(songs.first?.artworkURL, seed: playlist.name),
                    title: playlist.name,
                    subtitle: trackCountLabel(songs.count),
                ) {
                    openRoute(.playlist(playlist.id))
                }
                // Balayage et appui long : les deux gestes iOS pour la même
                // paire d'actions, là où Android passe par un menu de barre de
                // titre.
                .swipeActions(edge: .trailing) {
                    Button("Supprimer", systemImage: "trash", role: .destructive) {
                        editor.deleting = playlist
                    }
                    Button("Renommer", systemImage: "pencil") { editor.startRenaming(playlist) }
                        // Le libellé d'une action de balayage est blanc quelle
                        // que soit l'apparence : l'accent qui porte le blanc.
                        .tint(.sonicAccentUnderWhite)
                }
                .contextMenu {
                    Button("Renommer", systemImage: "pencil") { editor.startRenaming(playlist) }
                    Button("Supprimer", systemImage: "trash", role: .destructive) {
                        editor.deleting = playlist
                    }
                }
                .sonicListRow(gutter: gutter)
            }
        }
    }
}

/// Ce que la bibliothèque est en train de faire d'une playlist : la créer, la
/// renommer, la supprimer.
///
/// Un objet partagé entre les lignes, qui lancent les gestes, et les alertes,
/// posées sur l'écran : une alerte attachée à une ligne vivrait aussi
/// longtemps que la liste la garde, et la liste recycle ses lignes.
@Observable
final class PlaylistEditor {

    var creating = false
    var newName = ""

    /// Playlist visée par le renommage ou la suppression en cours.
    var renaming: Playlist?
    var renamedName = ""
    var deleting: Playlist?

    func startCreating() {
        newName = ""
        creating = true
    }

    func startRenaming(_ playlist: Playlist) {
        renamedName = playlist.name
        renaming = playlist
    }
}

extension View {

    /// Les alertes de [editor] : nom d'une nouvelle playlist, renommage,
    /// confirmation de suppression.
    func playlistEditing(_ editor: PlaylistEditor) -> some View {
        modifier(PlaylistEditingModifier(editor: editor))
    }
}

private struct PlaylistEditingModifier: ViewModifier {

    @Bindable var editor: PlaylistEditor

    @Environment(PlaylistStore.self) private var store

    func body(content: Content) -> some View {
        content
            .playlistNameAlert(
                "Nouvelle playlist",
                confirmLabel: "Créer",
                isPresented: $editor.creating,
                name: $editor.newName,
                onConfirm: { store.create(name: $0) },
            )
            .playlistNameAlert(
                "Renommer la playlist",
                confirmLabel: "Renommer",
                isPresented: Binding(
                    get: { editor.renaming != nil },
                    set: { if !$0 { editor.renaming = nil } },
                ),
                name: $editor.renamedName,
                onConfirm: { newName in
                    guard let renaming = editor.renaming else { return }
                    store.rename(renaming.id, to: newName)
                },
            )
            .confirmationDialog(
                "Supprimer « \(editor.deleting?.name ?? "") » ?",
                isPresented: Binding(
                    get: { editor.deleting != nil },
                    set: { if !$0 { editor.deleting = nil } },
                ),
                titleVisibility: .visible,
            ) {
                Button("Supprimer", role: .destructive) {
                    guard let deleting = editor.deleting else { return }
                    store.delete(deleting.id)
                }
            } message: {
                // Le dire explicitement : supprimer une playlist ressemble assez
                // à supprimer des morceaux pour qu'on hésite sans cette phrase.
                Text("Les morceaux restent sur l'appareil.")
            }
    }
}
