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

    /// Celles créées ici et pas encore ramenées (PL13), les playlists du
    /// compte, puis les intelligentes sous leur intitulé.
    case lists(OwnPlaylists, pending: [PendingServerPlaylist] = [], smart: [ServerSmartPlaylist])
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

/// Un titre d'une playlist, à sa place. Son identité le suit quand la liste
/// bouge : la position seule ferait changer le contenu des lignes sous le
/// doigt, l'identifiant seul se répéterait avec un doublon. C'est donc son
/// rang parmi ses doubles.
nonisolated struct PlaylistEntry: Hashable, Sendable, Identifiable {

    struct ID: Hashable, Sendable {
        let trackID: String
        let occurrence: Int
    }

    let id: ID
    let position: Int
    let song: RemoteSong
}

/// Ce que montre la feuille « Ajouter à une playlist » (PL15).
nonisolated enum PlaylistPicker: Equatable, Sendable {

    /// Les playlists où ajouter ; `nil` tant que le serveur n'en a donné
    /// aucune : en créer une reste possible.
    case shown([ServerPlaylist]?)

    /// Le temps d'un chargement, elle se cache, et revient avec lui.
    case hidden

    /// Session fermée ou autre compte : elle se ferme pour de bon, comme
    /// « Noter… ».
    case closed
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
        var pending: [PendingServerPlaylist] = []
        switch state {
        case .signedOut: return .signedOut
        case .loading: own = .loading
        case .unreadable: own = .unreadable
        case .ready(let view):
            if view.account != shownAccount {
                own = .loading
            } else {
                pending = view.pendingPlaylists
                own = view.playlists.map(OwnPlaylists.playlists) ?? (isRefreshing ? .loading : .neverReceived)
            }
        }
        if case .playlists(let smart) = smart, !smart.isEmpty { return .lists(own, pending: pending, smart: smart) }
        // Une création en attente dit déjà que le compte n'est pas vide.
        if !pending.isEmpty { return .lists(own, pending: pending, smart: []) }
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

    /// Le compte sous lequel créer ou modifier une playlist : celui que l'écran
    /// montre, sa vue prête ; `nil` sinon, et rien ne s'offre.
    static func editingAccount(in state: PersonalDataState, shownAccount: CatalogAccount?) -> CatalogAccount? {
        guard let shownAccount, state.view?.account == shownAccount else { return nil }
        return shownAccount
    }

    /// « En attente · 1 titre » : créée ici, le serveur ne l'a pas encore
    /// rendue.
    static func subtitle(of playlist: PendingServerPlaylist) -> String {
        "En attente · \(trackCountLabel(playlist.songCount))"
    }

    /// « Intelligente · 12 titres », ou « Intelligente » tant que le serveur
    /// ne l'a pas évaluée pour ce compte.
    static func subtitle(of playlist: ServerSmartPlaylist) -> String {
        ["Intelligente", playlist.songCount.map(trackCountLabel)].compactMap(\.self).joined(separator: " · ")
    }

    /// « File laissée sur Pixel 8 » (PL22).
    static func title(of queue: LeftQueue) -> String {
        "File laissée sur \(queue.client ?? "un autre appareil")"
    }

    // MARK: - Modifier

    /// La feuille d'ajout ouverte sous `account`, devant `state`.
    static func picker(openedUnder account: CatalogAccount, in state: PersonalDataState) -> PlaylistPicker {
        switch state {
        case .signedOut: .closed
        case .loading, .unreadable: .hidden
        case .ready(let view): view.account == account ? .shown(view.playlists) : .closed
        }
    }

    /// Les lignes d'une playlist, chacune avec son identité.
    static func entries(_ songs: [RemoteSong]) -> [PlaylistEntry] {
        var seen: [String: Int] = [:]
        return songs.enumerated().map { position, song in
            let occurrence = seen[song.id, default: 0]
            seen[song.id] = occurrence + 1
            return PlaylistEntry(id: .init(trackID: song.id, occurrence: occurrence), position: position, song: song)
        }
    }

    /// Où s'affichera la ligne `from` lâchée devant la ligne `offset`, comme le
    /// donne `onMove` : il compte avant le retrait, le serveur après.
    static func destination(movingFrom from: Int, toOffset offset: Int) -> Int {
        offset > from ? offset - 1 : offset
    }

    /// Ce que dit un geste qui n'a rien écrit ; `nil` s'il a été pris.
    static func message(for result: PlaylistEditResult) -> String? {
        switch result {
        case .accepted: nil
        case .changed: "La playlist vient de changer. Vérifie-la, puis recommence."
        case .invalidName: "Ce nom est trop long : \(PersonalWrite.maxPlaylistNameLength) caractères au plus."
        case .refused: "La modification n'a pas pu être enregistrée."
        }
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
