import Foundation

// Les règles des favoris, des notes, de l'historique et des signets qui ne
// dessinent rien (D23 à D29 de
// `../waveflow-android/docs/donnees-personnelles.md`) : quand le cœur et
// « Noter… » s'offrent, ce qu'ils disent, ce que fait le toucher d'une
// étoile, et ce que montre la pastille Favoris. Le portage de
// `PersoRules.kt` d'Android ; elles s'éprouvent dans le harnais Linux, comme
// `CatalogRules`.

/// Le favori et la note d'une entité du serveur, tels qu'un écran les montre,
/// et le compte sous lequel ses gestes s'écrivent.
///
/// Le compte est celui que l'écran montre, pas celui qui serait ouvert au
/// moment d'écrire : `PersonalDataStore` refuse le geste si ce n'est plus le
/// compte ouvert, et il ne passe pas au suivant (D24).
nonisolated struct PersonalMarks: Equatable, Sendable {

    let entity: ServerEntity
    let isFavorite: Bool

    /// De 0 (sans note) à [PersonalRules.maxRating].
    let rating: Int

    let account: CatalogAccount

    /// L'entrée du menu d'une ligne, et ce que VoiceOver dit du cœur : le
    /// geste qu'il fera, pas l'état qu'il montre — comme Android.
    var favoriteActionLabel: String {
        isFavorite ? "Retirer des favoris" : "Ajouter aux favoris"
    }
}

/// Où en est la feuille « Noter… » ouverte sous un compte (D25).
nonisolated enum RatingSheetPresence: Equatable, Sendable {

    /// Elle montre la note du moment.
    case shown(rating: Int)

    /// Le temps d'un chargement — la vue qui se relit —, elle se cache, et
    /// revient avec lui.
    case hidden

    /// Une session fermée, ou un autre compte : elle se ferme pour de bon. Ses
    /// étoiles écriraient sinon sous un compte qui ne l'a pas ouverte, et une
    /// reconnexion ne la rouvre pas.
    case closed
}

nonisolated enum PersonalRules {

    /// La note la plus haute : cinq étoiles, comme le serveur.
    static let maxRating = 5

    /// Ce que l'écran offre pour `entity`, ou `nil` : sans vue prête — la
    /// session qui se relit, une base illisible, aucune session —, et pour la
    /// vue d'un autre compte que celui que l'écran montre (D23, D24). Une page
    /// d'un compte quitté n'offre donc rien au compte ouvert.
    static func marks(
        of entity: ServerEntity,
        in state: PersonalDataState,
        shownAccount: CatalogAccount?,
    ) -> PersonalMarks? {
        guard let view = state.view, let shownAccount, view.account == shownAccount else { return nil }
        return PersonalMarks(
            entity: entity,
            isFavorite: view.isFavorite(entity),
            rating: view.rating(of: entity),
            account: view.account,
        )
    }

    /// Ce que le lecteur offre pour le morceau qui joue (D24) : rien pour un
    /// fichier de l'appareil, ni pour un morceau du serveur lancé sous un
    /// autre compte que celui ouvert — un autre serveur, un autre utilisateur.
    ///
    /// Une file orpheline n'offre rien non plus, même si son compte est
    /// revenu ([queueLeftItsAccount], que tient `PlaybackController`) : elle
    /// finit son morceau puis se vide, et son compte n'est plus le sien.
    static func marks(
        ofPlaying track: QueueTrack?,
        queueLeftItsAccount: Bool,
        in state: PersonalDataState,
    ) -> PersonalMarks? {
        guard !queueLeftItsAccount, let remote = track?.remoteTrack else { return nil }
        return marks(of: ServerEntity(.track, id: remote.song.id), in: state, shownAccount: remote.account)
    }

    /// La note que pose le toucher de l'étoile `touched` quand la note en
    /// cours est `current` : toucher l'étoile de la note en cours l'efface
    /// (D25).
    static func rating(afterTouching touched: Int, current: Int) -> Int {
        precondition((1...maxRating).contains(touched), "Une étoile de 1 à \(maxRating)")
        return touched == current ? 0 : touched
    }

    /// Ce que dit une note, à VoiceOver comme sous le titre de la feuille.
    static func ratingLabel(_ stars: Int) -> String {
        switch stars {
        case 0: "Sans note"
        case 1: "1 étoile"
        default: "\(stars) étoiles"
        }
    }

    /// Ce que VoiceOver dit d'une étoile de la feuille : le geste qu'elle
    /// fera.
    static func starActionLabel(_ star: Int, current: Int) -> String {
        star == current ? "Effacer la note" : "Noter \(ratingLabel(star))"
    }

    /// La feuille « Noter… » de `entity`, ouverte sous `account`, devant
    /// `state` (D25).
    static func ratingSheet(
        for entity: ServerEntity,
        openedUnder account: CatalogAccount,
        in state: PersonalDataState,
    ) -> RatingSheetPresence {
        switch state {
        case .signedOut:
            .closed
        case .loading, .unreadable:
            .hidden
        case .ready(let view):
            view.account == account ? .shown(rating: view.rating(of: entity)) : .closed
        }
    }
}

// MARK: - La pastille Favoris

/// Ce qu'on sait de la fiche d'une entité (D27).
nonisolated enum CardLookup: Hashable, Sendable {

    case loaded(RemoteCard)

    /// Le serveur a répondu 404 : la ligne ne s'affiche pas, et l'entité
    /// reste en favori — il la cache peut-être seulement.
    case absent

    /// Une autre erreur : « Fiche indisponible », et la prochaine
    /// composition de la ligne redemande.
    case failed

    /// Rien à redemander : la fiche est là, ou le serveur ne la connaît pas.
    var isSettled: Bool {
        switch self {
        case .loaded, .absent: true
        case .failed: false
        }
    }
}

/// Une ligne de la pastille Favoris : une entité, et ce qu'on sait de sa
/// fiche — `nil` tant qu'elle n'est pas lue.
nonisolated struct FavoriteRow: Identifiable, Equatable, Sendable {

    let entity: ServerEntity
    let lookup: CardLookup?

    /// Unique dans sa section : une piste revient plusieurs fois dans
    /// l'historique (D28), chaque écoute y fait une ligne.
    let id: String

    /// La position du signet, pour une ligne de « Reprendre » (D29).
    let bookmarkPosition: Duration?

    init(entity: ServerEntity, lookup: CardLookup?, id: String? = nil, bookmarkPosition: Duration? = nil) {
        self.entity = entity
        self.lookup = lookup
        self.id = id ?? entity.id
        self.bookmarkPosition = bookmarkPosition
    }

    /// La fiche, quand elle est lue.
    var card: RemoteCard? {
        if case .loaded(let card) = lookup { card } else { nil }
    }

    /// La demande a échoué : la ligne le dit, et la toucher redemande.
    var isUnavailable: Bool { lookup == .failed }

    /// Le titre de la ligne : celui de la fiche, ou ce qu'on en sait.
    var title: String {
        title(of: card) ?? (isUnavailable ? "Fiche indisponible" : "Chargement…")
    }

    /// Le nom d'où la vignette tire sa teinte et ses initiales : celui de la
    /// fiche, jamais le libellé d'attente — « Fiche indisponible » ferait
    /// passer « FI » pour les initiales d'un artiste. Sans fiche, rien : le
    /// disque montre « ? », comme pour un artiste sans nom.
    var pictureName: String {
        title(of: card) ?? ""
    }

    private func title(of card: RemoteCard?) -> String? {
        switch card {
        case .track(let song): song.title
        case .album(let album): album.title
        case .artist(let artist): artist.name
        case nil: nil
        }
    }

    /// La seconde ligne : l'artiste d'une piste ou d'un album, et pour une
    /// piste indisponible ce que fait le toucher. Une ligne d'album ou
    /// d'artiste indisponible ouvre sa page, qui se charge d'elle-même : elle
    /// n'a rien à promettre de plus.
    ///
    /// Une ligne de « Reprendre » dit où elle reprendra, à la place de
    /// l'artiste, dès avant sa fiche — comme Android.
    var subtitle: String? {
        if isUnavailable, entity.kind == .track { return "Touche pour réessayer" }
        if let bookmarkPosition {
            return "Reprendre à \(formatDuration(TimeInterval(bookmarkPosition.wholeMilliseconds) / 1000))"
        }
        return switch card {
        case .track(let song): song.artist.orUnknownArtist
        case .album(let album): album.artist.orUnknownArtist
        case .artist: nil
        case nil: nil
        }
    }
}

/// Les sections de la pastille Favoris, dans leur ordre, comme Android :
/// « Reprendre » (les signets, D29), les titres, les albums et les artistes
/// favoris, chacun dans l'ordre de la vue — ceux posés sur l'appareil et pas
/// encore remis en tête, puis le plus récent d'abord (D26) —, puis
/// « Écouté récemment sur le serveur » (D28).
nonisolated struct FavoriteSections: Equatable, Sendable {

    let resume: [FavoriteRow]
    let tracks: [FavoriteRow]
    let albums: [FavoriteRow]
    let artists: [FavoriteRow]
    let history: [FavoriteRow]

    init(
        resume: [FavoriteRow] = [],
        tracks: [FavoriteRow],
        albums: [FavoriteRow],
        artists: [FavoriteRow],
        history: [FavoriteRow] = [],
    ) {
        self.resume = resume
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.history = history
    }

    var isEmpty: Bool {
        resume.isEmpty && tracks.isEmpty && albums.isEmpty && artists.isEmpty && history.isEmpty
    }

    /// Les pistes dont la fiche est lue, dans l'ordre : la file qu'une ligne
    /// de titre lance, à partir d'elle — comme une page d'album du serveur.
    var playableTracks: [RemoteSong] { Self.playable(tracks) }

    /// La file de « Reprendre », faite de la même façon : chaque piste y
    /// reprend à son signet, par la règle du lecteur. Une écoute de
    /// l'historique, elle, se lit seule — l'historique n'est pas une file.
    var resumableTracks: [RemoteSong] { Self.playable(resume) }

    private static func playable(_ rows: [FavoriteRow]) -> [RemoteSong] {
        rows.compactMap { row -> RemoteSong? in
            if case .track(let song) = row.card { song } else { nil }
        }
    }
}

/// Ce que montre la pastille Favoris (D26).
nonisolated enum FavoritesBody: Equatable, Sendable {

    /// La session se relit, ou la vue se lit : elle dit qu'elle lit, sans
    /// composer sa liste.
    case loading

    /// Aucune session ouverte.
    case signedOut

    /// La base n'a pas pu être lue : « Réessayer » relance sa lecture.
    case unreadable

    /// Aucun favori à montrer.
    case empty

    case sections(FavoriteSections)
}

extension PersonalRules {

    /// Les écoutes que montre « Écouté récemment sur le serveur » (D28) : la
    /// vue en garde 500, la page en montre les 50 plus récentes.
    static let historyLimit = 50

    /// La pastille Favoris de `state`, devant le compte que l'écran montre
    /// et les fiches lues sous lui (D26, D27).
    ///
    /// Une vue d'un autre compte que [shownAccount] se lit encore : c'est un
    /// compte qui n'est pas encore arrivé jusqu'à elle, et « sans session »
    /// ne se dit que s'il n'y en a aucune. Une entité dont le serveur a
    /// répondu 404 ne s'affiche pas ; si plus rien ne reste, la page est
    /// vide, comme sur Android.
    ///
    /// - Parameter cards: les fiches du compte montré, et de lui seul.
    static func favoritesBody(
        state: PersonalDataState,
        shownAccount: CatalogAccount?,
        cards: [ServerEntity: CardLookup],
    ) -> FavoritesBody {
        switch state {
        case .signedOut:
            return .signedOut
        case .unreadable:
            return .unreadable
        case .loading:
            return .loading
        case .ready(let view):
            guard let shownAccount else { return .signedOut }
            guard view.account == shownAccount else { return .loading }
            func rows(_ kind: ServerEntityKind) -> [FavoriteRow] {
                view.favorites
                    .filter { $0.entity.kind == kind }
                    .map { FavoriteRow(entity: $0.entity, lookup: cards[$0.entity]) }
                    .filter { $0.lookup != .absent }
            }
            let resume = view.bookmarks
                .map { bookmark -> FavoriteRow in
                    let entity = ServerEntity(.track, id: bookmark.trackID)
                    return FavoriteRow(entity: entity, lookup: cards[entity], bookmarkPosition: bookmark.position)
                }
                .filter { $0.lookup != .absent }
            // Les 50 dernières écoutes d'abord, puis celles que le serveur ne
            // connaît plus retirées : la section en montre moins plutôt que
            // d'aller chercher plus loin, comme Android, dont la requête
            // s'arrête à 50.
            let history = view.history.prefix(historyLimit)
                .map { listen -> FavoriteRow in
                    let entity = ServerEntity(.track, id: listen.trackID)
                    return FavoriteRow(
                        entity: entity,
                        lookup: cards[entity],
                        id: "\(listen.trackID)@\(listen.playedAt.timeIntervalSince1970)",
                    )
                }
                .filter { $0.lookup != .absent }
            let sections = FavoriteSections(
                resume: resume,
                tracks: rows(.track),
                albums: rows(.album),
                artists: rows(.artist),
                history: Array(history),
            )
            return sections.isEmpty ? .empty : .sections(sections)
        }
    }
}
