import SwiftUI

/// Feuille d'ajout d'un morceau à une playlist, ouverte par appui long depuis
/// n'importe quelle liste de morceaux.
///
/// L'appui long est le geste d'Android ; sur iOS c'est un menu contextuel, mais
/// la feuille qu'il ouvre est la même.
///
/// La feuille garde la matière et la barre d'iOS ; ses lignes prennent les
/// rôles de texte de Sonic, comme celles des réglages — laissées au système,
/// elles étaient seules en SF Pro, au-dessus d'une liste en DM Sans (vu au
/// simulateur).
struct AddToPlaylistSheet: View {

    let song: Song

    @Environment(PlaylistStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        newName = ""
                        creating = true
                    } label: {
                        Label("Nouvelle playlist", systemImage: "plus")
                            .sonicFont(.trackTitle)
                    }
                }

                // Les états vides et en erreur sont des lignes de la liste, pas
                // un `overlay` : superposer une vue pleine hauteur au-dessus de
                // « Nouvelle playlist » reviendrait à parier sur son
                // comportement au toucher, alors que c'est la seule action
                // encore utile quand il n'y a rien à afficher.
                if let message = store.errorMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .sonicFont(.body)
                            .foregroundStyle(.secondary)
                        Button {
                            store.retry()
                        } label: {
                            Text("Réessayer")
                                .sonicFont(.trackTitle)
                        }
                    }
                } else if store.isEmpty {
                    Section {
                        Text("Aucune playlist. Crée-en une pour y ranger « \(song.title) ».")
                            .sonicFont(.body)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        ForEach(store.playlists) { playlist in
                            row(for: playlist)
                        }
                    }
                }
            }
            .navigationTitle("Ajouter à…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Annuler") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .playlistNameAlert(
            "Nouvelle playlist",
            confirmLabel: "Créer",
            isPresented: $creating,
            name: $newName,
            onConfirm: { name in
                // Créée avec le morceau dedans, en une seule opération : c'est
                // le contrat de `create(name:containing:)`, et une interruption
                // ne peut pas laisser une playlist vide derrière elle.
                store.create(name: name, containing: song.id)
                dismiss()
            },
        )
    }

    private func row(for playlist: Playlist) -> some View {
        // Le modèle ignore un ajout en double ; le dire évite un appui qui
        // semblerait sans effet.
        let alreadyThere = playlist.songIds.contains(song.id)

        return Button {
            store.add(song.id, to: playlist.id)
            dismiss()
        } label: {
            HStack {
                // `Color.primary`, l'encre du texte, et non le style
                // hiérarchique `.primary` : dans le libellé d'un bouton, ce
                // dernier désigne la teinte que le bouton pose, et le nom
                // s'écrivait dans l'accent (vu au simulateur), qui ne décore
                // jamais. Les réglages font de même. Une couleur explicite
                // ne grise plus d'elle-même : la ligne inactive (le morceau y
                // est déjà) prend la seconde encre.
                Text(playlist.name)
                    .sonicFont(.trackTitle)
                    .foregroundStyle(alreadyThere ? Color.secondary : Color.primary)
                Spacer()
                if alreadyThere {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.secondary)
                        .accessibilityLabel("Déjà dans cette playlist")
                }
            }
        }
        .disabled(alreadyThere)
    }
}
