import LinkPresentation
import SwiftUI

// « Partager le lien » (PL19) : le bouton d'une page, et ce que la pile du
// serveur tient pour tous — la feuille de partage d'iOS et l'alerte d'un lien
// qui n'a pas pu être créé. Ce qui se passe entre les deux est dans
// `ShareLinks`.

extension View {

    /// Tient la feuille de partage et l'alerte des vues qu'il enveloppe. Une
    /// fois, sur la pile du serveur.
    func shareLinkHost() -> some View {
        modifier(ShareLinkHost())
    }
}

/// Le bouton de la barre d'une page d'album ou de playlist ; une attente à sa
/// place tant qu'un lien se crée et que sa feuille se prépare, celui d'un titre
/// de la page compris.
struct ShareLinkButton: View {

    let songs: [RemoteSong]
    let name: String
    let account: CatalogAccount

    @Environment(CatalogStore.self) private var catalog

    var body: some View {
        if catalog.shares.isCreating {
            ProgressView()
                .accessibilityLabel("Création du lien…")
        } else {
            Button("Partager le lien", systemImage: "square.and.arrow.up") {
                catalog.shares.share(songs, named: name, as: account)
            }
        }
    }
}

private struct ShareLinkHost: ViewModifier {

    @Environment(CatalogStore.self) private var catalog

    func body(content: Content) -> some View {
        let shares = catalog.shares
        content
            .alert(
                "Partage",
                isPresented: Binding(get: { shares.failure != nil }, set: { if !$0 { shares.closeFailure() } }),
                presenting: shares.failure,
            ) { failure in
                if failure.canRetry {
                    Button("Annuler", role: .cancel) {}
                    Button("Réessayer") { shares.retry() }
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { failure in
                Text(failure.message)
            }
            .background {
                ShareSheet(link: shares.link, onAppear: shares.sheetAppeared, onFinish: shares.closeLink)
                    .accessibilityHidden(true)
            }
            // De retour aux onglets de l'appareil, la feuille n'a plus d'écran,
            // et s'ouvrirait d'elle-même au suivant. Le lecteur plein écran,
            // lui, recouvre la page sans la faire disparaître (mesuré).
            .onDisappear { shares.reset() }
    }
}

/// La feuille de partage d'iOS. `ShareLink` demande l'adresse avant l'appui,
/// et celle-ci n'existe qu'une fois le lien créé : un lien par page ouverte
/// serait un partage public que personne n'a demandé.
///
/// Présentée par UIKit depuis une vue vide, jamais logée dans une `.sheet` : la
/// première ouverture après le démarrage de l'appareil y tombait du haut de
/// l'écran (filmé au simulateur).
private struct ShareSheet: UIViewControllerRepresentable {

    let link: SharedLink?
    let onAppear: (SharedLink) -> Void
    let onFinish: (SharedLink) -> Void

    final class Coordinator {
        var sheet: UIActivityViewController?
        var shown: SharedLink?
        var onAppear: (SharedLink) -> Void = { _ in }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        let coordinator = context.coordinator
        guard link != coordinator.shown else { return }
        coordinator.shown = link
        coordinator.onAppear = onAppear
        Self.close(coordinator.sheet)
        coordinator.sheet = nil
        guard let link else { return }
        let sheet = UIActivityViewController(activityItems: [SharedLinkItem(link)], applicationActivities: nil)
        // Une activité annulée ramène à la feuille, qui reste ouverte.
        sheet.completionWithItemsHandler = { activity, completed, _, _ in
            if completed || activity == nil { onFinish(link) }
        }
        coordinator.sheet = sheet
        Self.present(sheet, from: host, coordinator)
    }

    static func dismantleUIViewController(_ host: UIViewController, coordinator: Coordinator) {
        close(coordinator.sheet)
        coordinator.sheet = nil
    }

    /// Ferme la feuille d'un lien oublié (autre compte, autre partage) ; celle
    /// que l'utilisateur vient de fermer s'en va déjà.
    private static func close(_ sheet: UIActivityViewController?) {
        guard let sheet, !sheet.isBeingDismissed else { return }
        sheet.presentingViewController?.dismiss(animated: true)
    }

    /// Ouvre la feuille par-dessus ce qui est à l'écran : le lecteur ou un menu
    /// a pu s'ouvrir pendant l'attente. UIKit ignore une présentation demandée
    /// pendant une autre, et la réponse à « Réessayer » peut devancer la
    /// fermeture de l'alerte : la feuille attend alors la fin du mouvement.
    private static func present(
        _ sheet: UIActivityViewController,
        from host: UIViewController,
        _ coordinator: Coordinator,
    ) {
        // Un autre lien a pris sa place, ou elle est déjà là.
        guard coordinator.sheet === sheet, sheet.presentingViewController == nil else { return }
        var presenter = host
        while let next = presenter.presentedViewController {
            if next.isBeingDismissed || next.isBeingPresented, let transition = next.transitionCoordinator {
                transition.animate(alongsideTransition: nil) { _ in
                    // Au tour suivant : ici, l'ancienne présentation se défait encore.
                    Task { @MainActor in present(sheet, from: host, coordinator) }
                }
                return
            }
            presenter = next
        }
        presenter.present(sheet, animated: true) {
            // iOS prépare la feuille avant de la montrer, des secondes au
            // premier partage, et ne la dit présentée qu'ensuite : rien ne
            // pouvait la fermer. Son lien oublié ou remplacé entre-temps, elle
            // laisse la place à la suivante, que sa venue a pu faire ignorer.
            guard coordinator.sheet !== sheet else {
                if let link = coordinator.shown { coordinator.onAppear(link) }
                return
            }
            sheet.presentingViewController?.dismiss(animated: true) {
                if let next = coordinator.sheet { present(next, from: host, coordinator) }
            }
        }
    }
}

/// Le lien et son nom : sans lui, iOS irait lire la page du partage pour titrer
/// la feuille.
private final class SharedLinkItem: NSObject, UIActivityItemSource {

    private let link: SharedLink

    init(_ link: SharedLink) { self.link = link }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { link.url }

    func activityViewController(
        _ controller: UIActivityViewController,
        itemForActivityType activityType: UIActivity.ActivityType?,
    ) -> Any? {
        link.url
    }

    func activityViewController(
        _ controller: UIActivityViewController,
        subjectForActivityType activityType: UIActivity.ActivityType?,
    ) -> String {
        link.name
    }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.originalURL = link.url
        metadata.url = link.url
        metadata.title = link.name
        return metadata
    }
}
