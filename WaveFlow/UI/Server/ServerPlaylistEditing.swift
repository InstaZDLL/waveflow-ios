import SwiftUI

// Ce qui modifie les playlists du serveur depuis n'importe quelle page de sa
// pile (PL14 à PL16) : la feuille « Ajouter à une playlist », le nom d'une
// nouvelle, et l'alerte d'un geste qui n'a rien écrit. Une fois par pile, comme
// « Noter… » : posées sur une ligne, elles partiraient avec elle quand la liste
// la recycle.

/// Ce que « Monter », « Descendre » et « Retirer » font d'un titre de playlist.
/// Le premier ne monte pas, le dernier ne descend pas.
struct PlaylistEntryActions {
    let moveUp: (() -> Void)?
    let moveDown: (() -> Void)?
    let remove: () -> Void
}

/// Le titre à ranger dans une playlist, et le compte que l'écran montrait
/// quand la feuille s'est ouverte.
struct PlaylistPickTarget {
    let song: RemoteSong
    let account: CatalogAccount
}

extension EnvironmentValues {

    /// Ouvre la feuille « Ajouter à une playlist » (PL15).
    @Entry var pickServerPlaylist = RouteAction<PlaylistPickTarget>.none

    /// Demande le nom d'une nouvelle playlist, vide (PL16).
    @Entry var createServerPlaylist = RouteAction<CatalogAccount>.none

    /// Reçoit l'issue d'un geste, et la dit s'il n'a rien écrit.
    @Entry var playlistEditFailed = RouteAction<PlaylistEditResult>.none
}

extension View {

    /// Tient ce qui modifie les playlists du serveur pour les vues qu'il
    /// enveloppe. Posé par `serverPlaylistHost()` sur la pile du serveur.
    func serverPlaylistHost() -> some View {
        modifier(ServerPlaylistHost())
    }
}

private struct ServerPlaylistHost: ViewModifier {

    @Environment(PersonalDataStore.self) private var personalData

    @State private var target: PlaylistPickTarget?
    @State private var isCreating = false
    /// Le compte de la création, à part de la présentation : rien ne dit si
    /// l'alerte se ferme avant ou après l'action de son bouton.
    @State private var creatingUnder: CatalogAccount?
    @State private var newName = ""
    @State private var failure: String?

    func body(content: Content) -> some View {
        let picker = target.map { ServerPlaylistRules.picker(openedUnder: $0.account, in: personalData.state) }
        let isShown = if case .shown = picker { true } else { false }
        content
            .environment(\.pickServerPlaylist, RouteAction { target = $0 })
            .environment(\.createServerPlaylist, RouteAction {
                newName = ""
                creatingUnder = $0
                isCreating = true
            })
            .environment(\.playlistEditFailed, RouteAction { failure = ServerPlaylistRules.message(for: $0) })
            .playlistNameAlert(
                "Nouvelle playlist",
                confirmLabel: "Créer",
                isPresented: $isCreating,
                name: $newName,
                onConfirm: { name in
                    guard let account = creatingUnder else { return }
                    failure = ServerPlaylistRules.message(for: personalData.createPlaylist(named: name, as: account))
                },
            )
            .alert("Playlist", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(failure ?? "")
            }
            .sheet(isPresented: Binding(
                get: { isShown },
                // Cachée par un chargement, la feuille garde sa cible et
                // revient avec lui ; seul le geste la ferme.
                set: { if !$0, isShown { target = nil } },
            )) {
                if let target, case .shown(let playlists) = picker {
                    ServerPlaylistPicker(target: target, playlists: playlists)
                }
            }
            .onChange(of: picker) { _, picker in
                if picker == .closed { target = nil }
            }
            #if DEBUG
            // La galerie (`pick`) ouvre la feuille sans toucher l'écran.
            .task {
                if let requested = ServerGalleryPage.requestedPlaylistPick { target = requested }
            }
            #endif
    }
}

/// « Ajouter à… » : les playlists du compte, et « Nouvelle playlist », qui la
/// crée avec le titre. La feuille d'une playlist de l'appareil
/// (`AddToPlaylistSheet`), sur les données du serveur.
///
/// Les créations en attente n'y sont pas : sans identifiant du serveur, rien ne
/// s'y ajoute (PL15). Un geste refusé laisse la feuille ouverte, et le dit.
private struct ServerPlaylistPicker: View {

    let target: PlaylistPickTarget
    /// `nil` : le serveur n'en a encore donné aucune.
    let playlists: [ServerPlaylist]?

    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.dismiss) private var dismiss

    @State private var isCreating = false
    @State private var newName = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        newName = ""
                        isCreating = true
                    } label: {
                        Label("Nouvelle playlist", systemImage: "plus")
                            .sonicFont(.trackTitle)
                    }
                }

                if let failure {
                    Section {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .sonicFont(.body)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    if let playlists, !playlists.isEmpty {
                        ForEach(playlists) { playlist in
                            PickerRow(playlist: playlist, target: target) {
                                finish(personalData.addSong(target.song, toPlaylist: playlist.id, as: target.account))
                            }
                        }
                    } else {
                        Text(playlists == nil
                            ? "Le serveur n'a pas encore donné tes playlists."
                            : "Aucune playlist. Crée-en une pour y ranger « \(target.song.title) ».")
                            .sonicFont(.body)
                            .foregroundStyle(.secondary)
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
            isPresented: $isCreating,
            name: $newName,
            onConfirm: { name in
                finish(personalData.createPlaylist(named: name, with: target.song, as: target.account))
            },
        )
    }

    private func finish(_ result: PlaylistEditResult) {
        failure = ServerPlaylistRules.message(for: result)
        if failure == nil { dismiss() }
    }
}

/// Une playlist où ajouter le titre. Elle lit ses titres quand elle paraît :
/// les décoder toutes à l'ouverture de la feuille se sentirait, et seules
/// celles qu'on voit ont à dire si le titre y est déjà.
private struct PickerRow: View {

    let playlist: ServerPlaylist
    let target: PlaylistPickTarget
    let add: () -> Void

    @Environment(PersonalDataStore.self) private var personalData
    @State private var alreadyThere = false

    var body: some View {
        Button(action: add) {
            HStack {
                // `Color.primary` et non `.primary`, qui serait l'accent du
                // bouton : voir `AddToPlaylistSheet`.
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .sonicFont(.trackTitle)
                        .foregroundStyle(alreadyThere ? Color.secondary : Color.primary)
                    Text(alreadyThere ? "Déjà dans la playlist" : trackCountLabel(playlist.songCount))
                        .sonicFont(.body)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                if alreadyThere {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.secondary)
                        .accessibilityHidden(true)
                }
            }
        }
        .disabled(alreadyThere)
        .onChange(of: personalData.playlistSongsRevision, initial: true) {
            // Illisibles, ils ne disent rien : l'ajout reste permis, et le
            // serveur admet un doublon.
            let songs = (try? personalData.songs(ofPlaylist: playlist.id, under: target.account)) ?? nil
            alreadyThere = songs?.contains { $0.id == target.song.id } == true
        }
    }
}
