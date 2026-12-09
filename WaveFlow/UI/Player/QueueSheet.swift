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
                            sectionLabel("Précédents · \(previous.count)")
                        }
                        .sonicRow()
                    }
                }

                if let current = player.currentSong {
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

    private func row(for song: Song, position: Int, isCurrent: Bool = false) -> some View {
        TrackRow(
            title: song.title,
            subtitle: song.displayArtist,
            duration: song.duration,
            isCurrent: isCurrent,
            artwork: (song.artworkURL, song.album?.nonBlank ?? song.title),
            // Le morceau en cours ne se relance pas d'un appui.
            action: isCurrent ? nil : { player.jump(toPosition: position) },
        )
        .sonicRow()
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .sonicFont(.label)
            .foregroundStyle(Color.sonicInk2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Ce que le lecteur et la feuille disent de la file — les libellés
/// d'Android (`PlaybackRules.kt`), au mot près.
nonisolated enum QueueText {

    /// L'en-tête de ce qui suit : le compte, et ce que l'aléatoire ou la
    /// répétition changent à l'ordre.
    static func upcomingNote(count: Int, shuffled: Bool, repeatMode: RepeatMode) -> String {
        let label = "À suivre · " + countOf(count, "morceau", "morceaux")
        switch repeatMode {
        case .one: return label + " · ce titre se répète"
        case _ where shuffled: return label + " · ordre aléatoire"
        case .all: return label + " · puis la file reprend"
        case .off: return label
        }
    }

    /// Ce qui vient quand plus rien n'est à suivre.
    static func endNote(repeatMode: RepeatMode) -> String {
        switch repeatMode {
        case .one: "Ce titre se répète ensuite."
        case .all: "La file reprend ensuite au début."
        case .off: "Fin de la file."
        }
    }

    /// Ce que le bouton de la suite dit à VoiceOver : combien de morceaux
    /// suivent, puis le prochain. La file finie, en répétition, le prochain
    /// ne vient pas « ensuite » d'un compte nul : la file reprend avec lui.
    static func buttonDescription(upcoming: Int, next: String?) -> String {
        if upcoming == 0, let next { return "Voir la file — la file reprend avec \(next)" }
        return "Voir la file — " + countOf(upcoming, "morceau", "morceaux") + " ensuite"
            + (next.map { " ; ensuite : \($0)" } ?? "")
    }

    /// « 1 morceau », « 3 morceaux » : zéro et un au singulier.
    private static func countOf(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(count) \(count > 1 ? plural : singular)"
    }
}
