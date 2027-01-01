import Foundation

// Les règles des playlists du serveur qui ne dessinent rien (PL2, PL14 et
// PL17 de `../waveflow-android/docs/playlists-du-serveur.md`) : ce que montre
// la pastille Playlists, ce que dit chaque ligne, et ce que montre la page
// d'une playlist. Elles s'éprouvent dans le harnais Linux, comme
// `PersonalRules`.

/// Ce que montre la pastille Playlists (PL2).
nonisolated enum ServerPlaylistsBody: Equatable, Sendable {

    /// La session se relit, ou rien n'est encore lu.
    case loading

    /// Aucune session ouverte.
    case signedOut

    /// Ni playlist du compte, ni intelligente.
    case empty

    /// Les playlists du compte, puis les intelligentes sous leur intitulé.
    case lists(OwnPlaylists, smart: [ServerSmartPlaylist])
}

/// Les playlists du compte, à leur place dans la liste. À part des
/// intelligentes, qui se lisent autrement : celles-ci se montrent même quand
/// celles du compte ne se lisent pas, et l'échec se dit quand même.
nonisolated enum OwnPlaylists: Equatable, Sendable {
    case loading

    /// La base de l'appareil a refusé la lecture.
    case unreadable

    /// Le serveur ne les a pas toutes données, et plus rien ne court : soit
    /// aucune relève n'a abouti, soit le compte n'en a pas à lui et la lecture
    /// de ses intelligentes a échoué. Rien ne dit qu'il n'en a aucune.
    case neverReceived

    case playlists([ServerPlaylist])
}

/// Les titres rangés d'une playlist, tels que la page les a lus.
nonisolated enum PlaylistSongsReading: Equatable, Sendable {
    /// Pas encore lus.
    case pending
    /// L'enregistrement manque, ou ne se lit plus.
    case unreadable
    case songs([RemoteSong])
}

/// Ce que montre la page d'une playlist du compte (PL14).
nonisolated enum ServerPlaylistPage: Equatable, Sendable {
    case loading
    case failed(title: String, detail: String, canRetry: Bool)
    case ready(ServerPlaylist, [RemoteSong])
}

nonisolated enum ServerPlaylistRules {

    // MARK: - La pastille

    /// La pastille Playlists, devant le compte que l'écran montre.
    ///
    /// Une vue d'un autre compte que `shownAccount` se lit encore, comme pour
    /// les favoris.
    ///
    /// - Parameters:
    ///   - isRefreshing: une relève court ; celle qui donnera les playlists
    ///     d'un compte neuf, peut-être.
    ///   - smart: la lecture des intelligentes. Son échec ne se dit que si rien
    ///     d'autre ne se montre.
    static func list(
        state: PersonalDataState,
        shownAccount: CatalogAccount?,
        isRefreshing: Bool,
        smart: SmartPlaylistsReading,
    ) -> ServerPlaylistsBody {
        guard let shownAccount else { return state == .loading ? .loading : .signedOut }
        let own: OwnPlaylists
        switch state {
        case .signedOut: return .signedOut
        case .loading: own = .loading
        case .unreadable: own = .unreadable
        case .ready(let view):
            if view.account != shownAccount {
                own = .loading
            } else if let playlists = view.playlists {
                own = .playlists(playlists)
            } else {
                own = isRefreshing ? .loading : .neverReceived
            }
        }
        if case .playlists(let smart) = smart, !smart.isEmpty { return .lists(own, smart: smart) }
        if own == .loading { return .loading }
        guard own == .playlists([]) else { return .lists(own, smart: []) }
        // « Aucune » demande les deux réponses : les intelligentes
        // paraîtraient sinon juste après, sous un compte dit vide.
        return switch smart {
        case .pending: .loading
        case .failed: .lists(.neverReceived, smart: [])
        case .playlists: .empty
        }
    }

    /// « Intelligente · 12 titres », ou « Intelligente » tant que le serveur
    /// ne l'a pas évaluée pour ce compte.
    static func subtitle(of playlist: ServerSmartPlaylist) -> String {
        ["Intelligente", playlist.songCount.map(trackCountLabel)].compactMap(\.self).joined(separator: " · ")
    }

    // MARK: - Les pages

    /// « Playlist · 12 titres · 48 min », comptée sur les titres que la page
    /// montre ; rien sans titre.
    static func metaLine(_ songs: [RemoteSong]) -> String? {
        collectionMetaLine(.playlist, count: songs.count, duration: songs.reduce(0) { $0 + $1.duration })
    }

    /// La page de la playlist `id`, ouverte depuis le serveur `origin`.
    ///
    /// La session et la provenance d'abord, comme `remotePage`. Une playlist
    /// qui n'est plus dans la liste n'est plus là, même si ses titres se lisent
    /// encore : supprimée ailleurs, ou d'un autre compte du même serveur.
    static func page(
        _ id: String,
        origin: URL,
        state: PersonalDataState,
        shownAccount: CatalogAccount?,
        isRefreshing: Bool,
        songs: PlaylistSongsReading,
    ) -> ServerPlaylistPage {
        guard let shownAccount else {
            return .failed(title: notRead, detail: CatalogText.sessionClosed, canRetry: false)
        }
        guard shownAccount.server == origin else {
            return .failed(title: notRead, detail: CatalogText.otherServer, canRetry: false)
        }
        switch state {
        case .signedOut:
            return .failed(title: notRead, detail: CatalogText.sessionClosed, canRetry: false)
        case .loading:
            return .loading
        case .unreadable:
            return .failed(title: notRead, detail: databaseRefused, canRetry: true)
        case .ready(let view):
            guard view.account == shownAccount else { return .loading }
            guard let playlists = view.playlists else {
                return isRefreshing ? .loading : .failed(
                    title: notRead,
                    detail: "Le serveur ne l'a pas encore donnée. Vérifie ta connexion.",
                    canRetry: true,
                )
            }
            guard let playlist = playlists.first(where: { $0.id == id }) else {
                return .failed(
                    title: "Cette playlist n'est plus là.",
                    detail: "Elle a été supprimée, ou appartient à un autre compte.",
                    canRetry: false,
                )
            }
            switch songs {
            case .pending:
                return .loading
            case .unreadable:
                return isRefreshing
                    ? .loading
                    : .failed(
                        title: "Les titres de cette playlist n'ont pas pu être lus.",
                        detail: "Réessayer les redemande au serveur.",
                        canRetry: true,
                    )
            case .songs(let songs):
                return .ready(playlist, songs)
            }
        }
    }

    /// Ce que dit une évaluation qui n'a pas abouti (PL17).
    static func evaluationFailureMessage(_ error: any Error) -> String {
        switch error {
        case ServerError.notFound: "Cette playlist n'existe plus sur le serveur."
        case ServerError.unavailable: "Le serveur n'a pas pu l'évaluer à temps."
        case ServerError.unauthorized: "Session expirée. Reconnecte-toi."
        case is URLError, is SessionUnavailable: "Le serveur est injoignable."
        default: "Le serveur n'a pas pu répondre."
        }
    }

    static let databaseRefused = "La base de l'appareil a refusé la lecture."
    static let serverSilent = "Le serveur ne les a pas encore données. Vérifie ta connexion."

    private static let notRead = "Cette playlist n'a pas pu être lue."
}
