import SwiftUI

/// Les durées de la minuterie de veille, le temps restant et « Annuler la
/// minuterie » : le contenu du menu, dans « Plus » comme dans la pastille
/// « Veille ». La feuille d'Android (`SleepTimerSheet.kt`) devient un menu
/// natif : un choix parmi cinq durées n'a pas besoin d'une page.
///
/// Le temps restant vient de la vue qui porte le menu, sous
/// [SleepTimerClock] : SwiftUI bâtit le menu quand cette vue se redessine,
/// pas à son ouverture, et un texte lu ici seul restait celui du dernier
/// dessin — « 14 minutes » quand il en restait 13.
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

/// La pastille « Veille », entre les deux durées du sillage quand une
/// minuterie court, comme sur Android : elle ouvre le même menu que
/// « Plus », qui dit le temps restant, comme sa valeur pour VoiceOver.
///
/// Sans minuterie, elle garde sa place, vide : le sillage la mesure toujours
/// ([Sillage]), et rien ne bouge quand on l'allume ou l'éteint. Sa largeur ne
/// dépend pas du temps restant.
struct SleepTimerPill: View {

    @Environment(PlaybackController.self) private var player

    var body: some View {
        if player.sleepTimer.endsAt == nil {
            label
                .hidden()
                .accessibilityHidden(true)
        } else {
            SleepTimerClock { remaining in
                Menu {
                    SleepTimerMenuContent(remaining: remaining)
                } label: {
                    label
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(SleepTimerText.title)
                        .accessibilityValue(SleepTimerText.status(remaining))
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// Compacte — le rôle des durées qui l'entourent —, dans une cible de
    /// 44 pt. Jamais coupée : quand elle ne tient pas entre les durées, elle
    /// a toute la largeur en dessous.
    private var label: some View {
        HStack(spacing: 5) {
            Image(systemName: "moon.zzz")
                .font(.footnote)
                .imageScale(.small)
            Text(SleepTimerText.pillTitle)
                .sonicFont(.smallMeta)
        }
        .fixedSize()
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .foregroundStyle(Color.sonicAccent)
        .background(Color.sonicSurface, in: .capsule)
        // Aux tailles d'accessibilité, la capsule dépasse la cible et
        // toucherait le disque de lecture.
        .padding(.vertical, 4)
        .frame(minWidth: SonicSpacing.minTarget, minHeight: SonicSpacing.minTarget)
        .contentShape(.rect)
    }
}
