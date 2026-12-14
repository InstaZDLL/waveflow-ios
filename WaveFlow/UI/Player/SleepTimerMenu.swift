import SwiftUI

/// Les durées de la minuterie de veille, le temps restant et « Annuler la
/// minuterie » : le contenu du menu, dans « Plus » comme dans la pastille
/// « Veille ». La feuille d'Android (`SleepTimerSheet.kt`) devient un menu
/// natif : un choix parmi cinq durées n'a pas besoin d'une page.
///
/// Le temps restant est lu à l'ouverture du menu : il ne se met pas à jour
/// pendant qu'il est ouvert, comme tout menu du système.
struct SleepTimerMenuContent: View {

    @Environment(PlaybackController.self) private var player

    var body: some View {
        Section(SleepTimerText.status(player.sleepTimer.remaining())) {
            ForEach(SleepTimer.choices, id: \.self) { minutes in
                Button(SleepTimerText.choice(minutes: minutes)) {
                    player.sleepTimer.start(minutes: minutes)
                }
            }
        }
        if player.sleepTimer.endsAt != nil {
            Button(SleepTimerText.cancel, systemImage: "xmark", role: .destructive) {
                player.sleepTimer.cancel()
            }
        }
    }
}

/// La pastille « Veille · 12 min » du pont, quand une minuterie court : elle
/// ouvre le même menu que « Plus ».
///
/// Le décompte se redessine chaque seconde, la pastille seule : il ne change
/// qu'à la minute, mais une horloge alignée sur l'échéance coûterait plus de
/// code qu'elle n'épargne.
struct SleepTimerPill: View {

    @Environment(PlaybackController.self) private var player

    var body: some View {
        Menu {
            SleepTimerMenuContent()
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let remaining = player.sleepTimer.remaining()
                PillLabel(title: SleepTimerText.pill(remaining), systemImage: "moon.zzz")
                    .foregroundStyle(Color.sonicAccent)
                    .background(Color.sonicSurface, in: .capsule)
                    .frame(minHeight: SonicSpacing.minTarget)
                    .contentShape(.capsule)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(SleepTimerText.title)
                    .accessibilityValue(SleepTimerText.status(remaining))
            }
        }
        .buttonStyle(.plain)
    }
}
