import SwiftUI

/// Les durées de la minuterie de veille, le temps restant et « Annuler la
/// minuterie » : le contenu du menu, dans « Plus » comme dans la pastille
/// « Veille ». La feuille d'Android (`SleepTimerSheet.kt`) devient un menu
/// natif : un choix parmi cinq durées n'a pas besoin d'une page.
///
/// Le temps restant vient de la vue qui porte le menu, sous
/// [SleepTimerClock] : SwiftUI bâtit le menu quand cette vue se redessine,
/// pas à son ouverture, et un texte lu ici seul restait celui du dernier
/// dessin — « 14 minutes » quand la pastille disait déjà 13.
struct SleepTimerMenuContent: View {

    @Environment(PlaybackController.self) private var player

    /// Le temps restant, `nil` sans minuterie.
    let remaining: Duration?

    var body: some View {
        Section(SleepTimerText.status(remaining)) {
            ForEach(SleepTimer.choices, id: \.self) { minutes in
                Button(SleepTimerText.choice(minutes: minutes)) {
                    player.sleepTimer.start(minutes: minutes)
                }
            }
        }
        if remaining != nil {
            Button(SleepTimerText.cancel, systemImage: "xmark", role: .destructive) {
                player.sleepTimer.cancel()
            }
        }
    }
}

/// Redessine `content` chaque seconde tant qu'une minuterie court, avec le
/// temps restant ; une fois, sans elle. Le texte ne change qu'à la minute,
/// mais une horloge alignée sur l'échéance coûterait plus de code qu'elle
/// n'épargne : SwiftUI ne redessine que ce qui a changé.
struct SleepTimerClock<Content: View>: View {

    @Environment(PlaybackController.self) private var player

    @ViewBuilder let content: (Duration?) -> Content

    var body: some View {
        TimelineView(.animation(minimumInterval: 1, paused: player.sleepTimer.endsAt == nil)) { _ in
            content(player.sleepTimer.remaining())
        }
    }
}

/// La pastille « Veille · 12 min » du pont, quand une minuterie court : elle
/// ouvre le même menu que « Plus ».
struct SleepTimerPill: View {

    var body: some View {
        SleepTimerClock { remaining in
            Menu {
                SleepTimerMenuContent(remaining: remaining)
            } label: {
                PillLabel(title: SleepTimerText.pill(remaining), systemImage: "moon.zzz")
                    .foregroundStyle(Color.sonicAccent)
                    .background(Color.sonicSurface, in: .capsule)
                    .frame(minHeight: SonicSpacing.minTarget)
                    .contentShape(.capsule)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SleepTimerText.title)
                    .accessibilityValue(SleepTimerText.status(remaining))
            }
            .buttonStyle(.plain)
        }
    }
}
