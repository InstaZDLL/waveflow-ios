import SwiftUI

/// Les avis des signets (D29) : « Repris à 1:23:45 » avec « Depuis le
/// début », et « Le signet n'a pas pu être effacé. » avec « Réessayer ».
///
/// Android les dit dans une snackbar. iOS n'en a pas : l'avis est un bandeau
/// de Sonic — la surface `floating`, l'encre, l'action à l'accent —, posé
/// au-dessus du contenu, là où il ne cache aucune commande : au-dessus du
/// mini-lecteur dans les écrans, sous la barre du lecteur plein écran. Ce
/// n'est pas de la navigation : aucun verre recréé à la main.
///
/// Il part seul au bout de dix secondes, la durée « longue » d'une snackbar
/// d'Android, sauf sous VoiceOver, où il attend la fin de la lecture qu'il
/// annonce — ou son action « Fermer » : le temps de l'atteindre ne se mesure
/// pas.
struct BookmarkNoticeBar: View {

    let message: String
    let actionTitle: String
    let action: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .sonicFont(.body)
                .foregroundStyle(Color.sonicInk)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: action) {
                Text(actionTitle)
                    .sonicFont(.compactTitle)
                    .foregroundStyle(Color.sonicAccent)
                    .frame(minHeight: SonicSpacing.minTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(PressScaleButtonStyle())
        }
        .padding(.leading, 18)
        .padding(.trailing, 14)
        .padding(.vertical, 4)
        .background(Color.sonicFloating, in: .rect(cornerRadius: SonicRadius.surface))
        // Le blanc de `floating` sur la toile claire se lirait à peine : le
        // voile de Sonic en dessine le bord, dans les deux apparences.
        .overlay {
            RoundedRectangle(cornerRadius: SonicRadius.surface)
                .strokeBorder(Color.sonicHairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Fermer", onDismiss)
    }
}

extension View {

    /// Les avis des signets du lecteur, posés au bord `edge` de cette vue,
    /// dans sa zone sûre : au-dessus du mini-lecteur pour un écran qui le
    /// porte (son encart, ou l'accessoire des onglets), sous la barre pour
    /// le lecteur plein écran.
    ///
    /// Plusieurs hôtes vivent à la fois — chaque onglet, l'écran serveur, le
    /// lecteur plein écran — ; chacun montre le même avis, que le lecteur
    /// tient, et seul celui de devant se voit.
    func bookmarkNotices(at edge: VerticalEdge = .bottom) -> some View {
        modifier(BookmarkNotices(edge: edge))
    }

    /// VoiceOver annonce l'avis une fois, d'un seul endroit : `RootView`, qui
    /// reste monté sous le lecteur plein écran.
    func announcesBookmarkNotices() -> some View {
        modifier(BookmarkNoticeAnnouncer())
    }
}

private struct BookmarkNotices: ViewModifier {

    let edge: VerticalEdge

    @Environment(PlaybackController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    /// La durée « longue » d'une snackbar d'Android.
    private static let shownFor = Duration.seconds(10)

    func body(content: Content) -> some View {
        content
            .overlay(alignment: edge == .top ? .top : .bottom) {
                notice
                    .padding(.horizontal, SonicSpacing.gutter)
                    .padding(.vertical, 8)
                    .animation(.sonicShape(reduceMotion: reduceMotion) ?? .sonicTone, value: player.resumeNotice)
                    .animation(
                        .sonicShape(reduceMotion: reduceMotion) ?? .sonicTone,
                        value: player.bookmarkRemovalFailure,
                    )
            }
            .task(id: TimedNotice(notice: player.resumeNotice, voiceOver: voiceOver)) {
                guard let resume = player.resumeNotice, !voiceOver else { return }
                try? await Task.sleep(for: Self.shownFor)
                guard !Task.isCancelled else { return }
                player.dismissResumeNotice(resume)
            }
            .task(id: TimedNotice(notice: player.bookmarkRemovalFailure, voiceOver: voiceOver)) {
                guard let failure = player.bookmarkRemovalFailure, !voiceOver else { return }
                try? await Task.sleep(for: Self.shownFor)
                guard !Task.isCancelled else { return }
                player.dismissBookmarkRemovalFailure(failure)
            }
    }

    /// L'échec d'abord : il suit « Depuis le début », qui a retiré l'avis de
    /// reprise.
    @ViewBuilder private var notice: some View {
        if let failure = player.bookmarkRemovalFailure {
            BookmarkNoticeBar(
                message: "Le signet n'a pas pu être effacé.",
                actionTitle: "Réessayer",
                action: { player.retryBookmarkRemoval(failure) },
                onDismiss: { player.dismissBookmarkRemovalFailure(failure) },
            )
            .transition(transition)
        } else if let resume = player.resumeNotice {
            BookmarkNoticeBar(
                message: resume.message,
                actionTitle: "Depuis le début",
                action: { player.restartFromBeginning(resume) },
                onDismiss: { player.dismissResumeNotice(resume) },
            )
            .transition(transition)
        }
    }

    /// Un glissement depuis son bord, réduit à un fondu sous « Réduire les
    /// animations ».
    private var transition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge == .top ? .top : .bottom).combined(with: .opacity)
    }
}

/// La clé de la minuterie d'un avis : un autre avis la relance, et VoiceOver
/// allumé en route l'arrête.
private struct TimedNotice: Equatable {
    let notice: BookmarkResume?
    let voiceOver: Bool
}

private struct BookmarkNoticeAnnouncer: ViewModifier {

    @Environment(PlaybackController.self) private var player

    func body(content: Content) -> some View {
        content
            .onChange(of: player.resumeNotice) { _, resume in
                guard let resume else { return }
                AccessibilityNotification.Announcement(resume.message).post()
            }
            .onChange(of: player.bookmarkRemovalFailure) { _, failure in
                guard failure != nil else { return }
                AccessibilityNotification.Announcement("Le signet n'a pas pu être effacé.").post()
            }
    }
}
