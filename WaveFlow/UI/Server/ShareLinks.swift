import Foundation
import Observation

/// Un lien créé, prêt pour la feuille de partage.
nonisolated struct SharedLink: Hashable, Sendable {
    let url: URL
    /// Ce qu'il partage : le titre, l'album ou la playlist.
    let name: String
}

/// Un lien qui n'a pas pu être créé, et ce que l'écran en dit (PL21).
nonisolated struct ShareFailure: Hashable, Sendable {
    let message: String
    let canRetry: Bool
}

/// « Partager le lien » (PL19 à PL21) : crée le lien en direct et le donne à la
/// feuille de partage d'iOS. Un lien à la fois ; rien n'en est gardé.
///
/// Tenu par `CatalogStore`, dont il suit le compte, comme `SmartPlaylists` : un
/// autre compte oublie tout, lien prêt compris, et la réponse d'une demande
/// partie sous l'ancien est jetée.
///
/// Sans SwiftUI : il s'éprouve dans le harnais Linux, sur
/// `InMemoryCatalogSource`.
@Observable
@MainActor
final class ShareLinks {

    /// Le lien à partager : la feuille est ouverte tant qu'il est là.
    private(set) var link: SharedLink?

    private(set) var failure: ShareFailure?

    /// Vrai tant que le serveur crée un lien, puis qu'iOS en prépare la feuille.
    var isCreating: Bool { creating != nil }

    /// La demande en cours, gardée jusqu'à ce que sa feuille paraisse : iOS met
    /// des secondes à préparer la première, et un second appui ferait entre-temps
    /// un second lien public. Puis celle que « Réessayer » reprend.
    private var creating: Demand?
    @ObservationIgnored private var failed: Demand?

    @ObservationIgnored private(set) var account: CatalogAccount?
    @ObservationIgnored private var source: (any CatalogSource)?

    /// La création en vol, que les tests attendent.
    @ObservationIgnored private(set) var task: Task<Void, Never>?

    private struct Demand {
        let request: ShareRequest
        let name: String
    }

    /// Le compte de la session et sa source.
    func update(account next: CatalogAccount?, source: (any CatalogSource)?) {
        guard next != account else { return }
        reset()
        account = next
        self.source = source
    }

    /// Oublie la demande en vol, le lien et l'échec : un autre compte, ou
    /// l'écran du serveur quitté, où la feuille n'a plus à s'ouvrir.
    func reset() {
        task?.cancel()
        task = nil
        creating = nil
        failed = nil
        link = nil
        failure = nil
    }

    /// Crée le lien d'un titre seul, sans description, comme Android.
    func share(_ song: RemoteSong, as account: CatalogAccount) {
        start([song], name: song.title, description: nil, as: account)
    }

    /// Crée le lien de l'album ou de la playlist `name` : ses `songs`, dans
    /// l'ordre affiché.
    func share(_ songs: [RemoteSong], named name: String, as account: CatalogAccount) {
        start(songs, name: name, description: name, as: account)
    }

    private func start(_ songs: [RemoteSong], name: String, description: String?, as account: CatalogAccount) {
        guard account == self.account, !songs.isEmpty else { return }
        let request = ShareRequest(trackIDs: songs.map(\.id), description: description)
        // Un second appui pendant l'attente ferait un second lien.
        if let pending = creating?.request, pending.trackIDs == request.trackIDs,
           pending.description == request.description { return }
        reset()
        guard songs.count <= ShareRequest.maxTracks else {
            failure = ShareFailure(
                message: "Trop de titres pour un partage (\(ShareRequest.maxTracks) au plus).",
                canRetry: false,
            )
            return
        }
        create(Demand(request: request, name: name))
    }

    /// « Réessayer » : la même demande, sous le même identifiant d'opération.
    func retry() {
        guard let failed else { return }
        reset()
        create(failed)
    }

    /// La feuille de `shown` est à l'écran : l'attente est finie, sauf si un
    /// autre partage a commencé depuis.
    func sheetAppeared(for shown: SharedLink) {
        if link == shown { creating = nil }
    }

    /// La feuille de `closed` s'est fermée. Un autre lien a pu arriver depuis,
    /// dont la feuille doit s'ouvrir.
    func closeLink(_ closed: SharedLink) {
        guard link == closed else { return }
        link = nil
        creating = nil
    }

    /// L'alerte s'est fermée. « Réessayer » la ferme aussi, et rien ne dit
    /// lequel passe en premier : la demande reste reprenable.
    func closeFailure() { failure = nil }

    private func create(_ demand: Demand) {
        guard let source, let account else { return }
        creating = demand
        task = Task { [weak self] in
            let outcome: Result<URL, any Error>
            do {
                outcome = .success(try await source.share(demand.request, for: account))
            } catch {
                outcome = .failure(error)
            }
            guard !Task.isCancelled, let self else { return }
            switch outcome {
            case .success(let url):
                self.link = SharedLink(url: url, name: demand.name)
            // La connexion n'est plus celle du compte : il va changer ici
            // aussi, et personne n'a rien refusé.
            case .failure(is CancellationError):
                self.creating = nil
            case .failure(let error):
                self.creating = nil
                self.failed = demand
                self.failure = Self.failure(for: error)
            }
        }
    }

    /// Ce que dit un lien qui n'a pas pu être créé (PL21). « Réessayer », qui
    /// renvoie la même demande sous le même identifiant, ne s'offre pas quand
    /// le serveur la refuserait encore.
    static func failure(for error: any Error) -> ShareFailure {
        if case ShareError.noPublicAddress = error {
            return ShareFailure(
                message: "Le serveur n'a pas d'adresse publique : impossible de partager.",
                canRetry: false,
            )
        }
        let (reason, canRetry) = switch error {
        case ServerError.unavailable: ("Le serveur est momentanément indisponible.", true)
        case ServerError.notFound: ("Un des titres n'est plus sur le serveur.", false)
        case ServerError.forbidden, ServerError.validation, ServerError.operationConflict: ("Le serveur a refusé la demande.", false)
        case ServerError.unauthorized: ("Session expirée. Reconnecte-toi.", false)
        case is URLError, is SessionUnavailable: ("Le serveur est injoignable.", true)
        default: ("Le serveur n'a pas pu répondre.", true)
        }
        return ShareFailure(message: "Le lien n'a pas pu être créé. \(reason)", canRetry: canRetry)
    }
}
