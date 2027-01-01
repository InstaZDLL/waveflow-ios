import SwiftUI

/// La file d'attente, ouverte depuis la suite du lecteur (« Ensuite · titre »)
/// en **feuille native** : détentes et glisser pour fermer, son verre gardé.
/// Le lecteur reste dessous, la pochette n'est pas remplacée.
///
/// Trois parties, dans l'ordre réel de lecture, aléatoire compris — celles
/// d'Android (`QueueScreen.kt`) : les précédents, repliés ; le morceau en
/// cours ; ce qui suit, avec ce que l'aléatoire ou la répétition changent à
/// l'ordre. Un appui sur une ligne la joue.
///
/// Ni réordonner ni retirer : la file d'iOS ne le sait pas encore.
struct QueueSheet: View {

    @Environment(PlaybackController.self) private var player
    @Environment(\.dismiss) private var dismiss

    @State private var showsPrevious = false

    var body: some View {
        let previous = player.previousInOrder
        let upcoming = player.upcoming
        // Les places dans l'ordre de lecture, à partir de 1 : l'identité des
        // lignes, et ce que `jump(toPosition:)` attend. Une playlist peut
        // tenir deux fois le même morceau, son identifiant ne suffit pas.
        let currentPosition = previous.count + 1

        NavigationStack {
            List {
                if !previous.isEmpty {
                    Section {
                        DisclosureGroup(isExpanded: $showsPrevious) {
                            ForEach(Array(previous.enumerated()), id: \.offset) { offset, song in
                                row(for: song, position: offset + 1)
                            }
                        } label: {
                            sectionLabel("Précédents · \(formatCount(previous.count))")
                        }
                        .sonicRow()
                    }
                }

                if let current = player.currentTrack {
                    Section {
                        row(for: current, position: currentPosition, isCurrent: true)
                    } header: {
                        sectionLabel("En cours")
                    }
                }

                Section {
                    ForEach(Array(upcoming.enumerated()), id: \.offset) { offset, song in
                        row(for: song, position: currentPosition + 1 + offset)
                    }
                } header: {
                    sectionLabel(QueueText.upcomingNote(
                        count: upcoming.count,
                        shuffled: player.shuffleEnabled,
                        repeatMode: player.repeatMode,
                    ))
                } footer: {
                    Text(QueueText.endNote(repeatMode: player.repeatMode))
                        .sonicFont(.body)
                        .foregroundStyle(Color.sonicInk2)
                }
            }
            .listStyle(.plain)
            // La feuille garde son verre : la liste ne le repeint pas.
            .scrollContentBackground(.hidden)
            .navigationTitle("File d'attente")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(for song: QueueTrack, position: Int, isCurrent: Bool = false) -> some View {
        TrackArtwork(track: song) { url in
            TrackRow(
                title: song.title,
                subtitle: song.displayArtist,
                duration: song.duration,
                isCurrent: isCurrent,
                symbolOnArtwork: isCurrent,
                artwork: (url, song.album?.nonBlank ?? song.title),
                // Le morceau en cours ne se relance pas d'un appui.
                action: isCurrent ? nil : { player.jump(toPosition: position) },
            )
        }
        .sonicRow()
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .sonicFont(.label)
            .foregroundStyle(Color.sonicInk2)
            .accessibilityAddTraits(.isHeader)
    }
}
