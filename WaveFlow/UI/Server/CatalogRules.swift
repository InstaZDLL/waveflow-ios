import Foundation

// Les règles de l'écran serveur qui ne dessinent rien : ce que montre une
// liste paginée, quand demander la suite, ce que dit une page d'album ou
// d'artiste, ce que dit la recherche, et le message d'un échec. Le portage de
// `CatalogRules.kt` et de `CatalogUiState.kt` d'Android ; elles s'éprouvent
// dans le harnais Linux, comme `LibraryRules` et `CollectionRules`.

/// Ce que regarde le catalogue sous ses pastilles : ses albums ou ses
/// artistes. Pas de « Titres » : le serveur en a des dizaines de milliers, et
/// Android ne les liste pas non plus. Pas de radios dans cette tranche.
nonisolated enum CatalogView: String, CaseIterable, Sendable {
    case albums, artists

    var label: String {
        switch self {
        case .albums: "Albums"
        case .artists: "Artistes"
        }
    }
}

/// Ce qui distingue un compte d'un autre : le serveur et l'utilisateur. Le
/// jeton n'en est pas : renouvelé, il ne change pas de compte, et le
/// catalogue ne doit pas se recharger à chaque rafraîchissement.
nonisolated struct CatalogAccount: Hashable, Sendable {

    /// L'origine du serveur, celle que `ServerAddress` enregistre.
    let server: URL
    let username: String
}

// MARK: - Listes paginées

/// Ce qu'une liste paginée montre à la place de ses éléments, ou `.items`
/// quand elle en a.
nonisolated enum CatalogListBody: Equatable, Sendable {
    /// La première page est en route, ou va l'être : la liste vient de naître.
    case loading
    /// La première page a échoué ; « Réessayer » la redemande.
    case failed(String)
    /// Le serveur a tout rendu, et c'était rien.
    case empty
    case items
}

/// Le pied d'une liste qui a déjà des éléments : la page suivante en route,
/// ou son échec.
nonisolated enum CatalogListFooter: Equatable, Sendable {
    case none
    case loading
    /// « Réessayer » ne redemande que la page manquante : repartir de la
    /// première effacerait ce qui est lu, et ramènerait la liste en haut.
    case failed(String)
}

nonisolated extension CatalogPaging {

    /// Ce que la liste montre tant qu'elle n'a rien : elle se charge, elle a
    /// échoué, ou elle est vide.
    ///
    /// Une liste qui n'a encore rien demandé se dit « en chargement » : le
    /// store demande la première page dès qu'il a un compte, et dire « vide »
    /// avant qu'elle arrive serait faux.
    var body: CatalogListBody {
        if !items.isEmpty { return .items }
        if let failure { return .failed(catalogFailureMessage(failure)) }
        if isEmptyCatalog { return .empty }
        return .loading
    }

    /// Le pied, seulement sous des éléments : sans eux, le chargement et
    /// l'échec se disent à leur place ([body]).
    var footer: CatalogListFooter {
        guard !items.isEmpty else { return .none }
        if isLoading { return .loading }
        if let failure { return .failed(catalogFailureMessage(failure)) }
        return .none
    }
}

/// Quand demander la page suivante.
nonisolated enum CatalogPrefetch {

    /// Éléments d'avance, comme `PREFETCH_DISTANCE` d'Android : la page arrive
    /// avant que le doigt n'atteigne le vide.
    static let distance = 5

    /// Vrai quand l'élément d'indice [index], qui vient de paraître, est
    /// assez près de la fin des [count] éléments lus.
    ///
    /// Jamais sans élément : la première page appartient au store. Sans cette
    /// garde, l'échec de la première page, qui tient dans l'écran, la ferait
    /// redemander aussitôt, et sans fin.
    static func shouldLoad(appearing index: Int, of count: Int) -> Bool {
        count > 0 && index >= count - distance
    }

    /// Pages pleines sans rien de neuf qu'une même demande enchaîne au plus.
    ///
    /// Quatre, soit deux cents éléments insérés par le serveur avant la zone
    /// lue pendant un seul défilement : au-delà, ce n'est plus un catalogue
    /// qui grandit mais un serveur qui rend toujours la même page.
    static let maxPagesWithoutNews = 4

    /// Vrai quand la page qui vient d'arriver n'a rien ajouté sans être la
    /// dernière, et que la borne laisse encore demander la suivante.
    ///
    /// Une telle page ne fait paraître aucune rangée, et rien d'autre ne
    /// redemanderait la suite ([shouldLoad(appearing:of:)] attend une rangée
    /// nouvelle).
    ///
    /// - Parameter pagesWithoutNewsBefore: les pages sans nouveauté reçues
    ///   d'affilée pour la même demande, avant celle-ci.
    static func shouldContinue(endReached: Bool, added: Int, pagesWithoutNewsBefore: Int) -> Bool {
        !endReached && added == 0 && pagesWithoutNewsBefore + 1 < maxPagesWithoutNews
    }
}

// MARK: - Pages d'album et d'artiste

/// Le détail d'un album ou d'un artiste, tel que le store le tient pour une
/// page.
nonisolated struct RemoteDetail<Value> {

    var value: Value?
    var isLoading = false
    /// Le message de l'échec, déjà rédigé.
    var failure: String?

    static var loading: RemoteDetail { RemoteDetail(isLoading: true) }
}

extension RemoteDetail: Sendable where Value: Sendable {}
extension RemoteDetail: Equatable where Value: Equatable {}

/// Ce que montre la page d'un album ou d'un artiste du serveur.
nonisolated enum RemotePage<Value> {
    /// Le détail se charge, ou n'a pas encore été demandé.
    case waiting
    /// Rien à montrer ; « Réessayer » seulement si [canRetry].
    case failed(String, canRetry: Bool)
    case ready(Value)
}

extension RemotePage: Equatable where Value: Equatable {}

/// Ce que montre la page ouverte depuis [origin], d'après le détail que le
/// store tient pour elle.
///
/// La session d'abord : sans compte, la page le dit, sans proposer de
/// réessayer — il n'y a personne à qui le redemander. Puis la provenance : un
/// identifiant ne vaut que pour le serveur qui l'a donné, et le relire sur un
/// autre rendrait une erreur, ou une ressource étrangère qui porterait le
/// même. La page le dit aussi, sans réessayer.
///
/// - Parameters:
///   - detail: le détail tenu pour la page, `nil` s'il n'a pas été demandé.
///   - origin: le serveur d'où la page a été ouverte, porté par sa route.
nonisolated func remotePage<Value>(
    _ detail: RemoteDetail<Value>?,
    account: CatalogAccount?,
    origin: URL,
) -> RemotePage<Value> {
    guard let account else { return .failed(CatalogText.sessionClosed, canRetry: false) }
    guard account.server == origin else { return .failed(CatalogText.otherServer, canRetry: false) }
    guard let detail else { return .waiting }
    if let value = detail.value { return .ready(value) }
    if detail.isLoading { return .waiting }
    return .failed(detail.failure ?? "Introuvable sur le serveur.", canRetry: true)
}

/// « Album · 9 titres · 42 min », pour un album du serveur ; rien sans piste.
/// Compté sur les pistes reçues, comme la page d'un album de l'appareil :
/// la ligne dit ce que la page montre.
nonisolated func remoteAlbumMetaLine(_ songs: [RemoteSong]) -> String? {
    collectionMetaLine(.album, count: songs.count, duration: songs.reduce(0) { $0 + $1.duration })
}

/// « Artiste · 4 albums ». Le compte du serveur quand il le donne ; sinon
/// celui des albums rendus.
nonisolated func remoteArtistMetaLine(_ detail: RemoteArtistDetail) -> String {
    "\(CollectionKind.artist.label) · \(albumCountLabel(detail.artist.albumCount ?? detail.albums.count))"
}

/// La seconde ligne d'une piste sur la page de son album : son crédit,
/// seulement s'il n'est pas celui de l'album — un featuring se dit, le reste
/// se tait. Même règle que la page d'un album de l'appareil.
nonisolated func remoteTrackSubtitle(_ song: RemoteSong, on album: RemoteAlbum) -> String? {
    let credit = song.artist.orUnknownArtist
    return credit == album.artist.orUnknownArtist ? nil : credit
}

// MARK: - Recherche

/// La recherche sur le serveur.
///
/// Distincte de la recherche locale, qui filtre en mémoire : celle-ci part
/// sur le réseau, peut échouer, et met du temps. L'écran doit pouvoir le
/// montrer.
nonisolated struct RemoteSearchState: Equatable, Sendable {

    /// Ce que l'utilisateur tape, tel quel.
    var query = ""
    /// Les résultats de la dernière recherche aboutie, gardés pendant la
    /// suivante.
    var results = RemoteSearchResults.empty
    /// Vrai dès la frappe, délai de grâce compris, et jusqu'à la réponse.
    var isSearching = false
    var failure: String?

    /// Vrai dès qu'il y a quelque chose à chercher : les résultats prennent
    /// alors la place des listes.
    var isActive: Bool { query.nonBlank != nil }

    var body: RemoteSearchBody {
        if let failure { return .failed(failure) }
        // Pendant une frappe suivante, les résultats précédents restent
        // lisibles plutôt que de clignoter.
        if !results.isEmpty { return .results }
        // Vrai dès la frappe, et non au départ de la requête : Android ne
        // passe en recherche qu'au bout du délai de grâce, et dit « aucun
        // résultat » le temps de ce délai à la première lettre tapée.
        return isSearching ? .searching : .nothing
    }
}

/// Ce que la recherche montre.
nonisolated enum RemoteSearchBody: Equatable, Sendable {
    case failed(String)
    case searching
    case nothing
    case results
}

/// Une requête que la source a abandonnée d'elle-même (`CancellationError`)
/// sans que le store l'ait annulée : un échec réessayable, et non le silence
/// qu'on doit à une annulation voulue. Il se dit comme un échec inattendu.
nonisolated struct CatalogInterruption: Error {}

// MARK: - Textes

/// Ce que dit le catalogue quand le serveur ne rend pas ce qu'on lui demande.
///
/// Les mots d'Android, au tutoiement de l'interface iOS. Un `ServerError` dit
/// le refus du serveur ; une `URLError`, qu'il n'a pas été joint.
nonisolated func catalogFailureMessage(_ error: any Error) -> String {
    switch error {
    case ServerError.unauthorized: "Session expirée. Reconnecte-toi."
    case is ServerError: "Le serveur n'a pas pu répondre."
    case is URLError: "Serveur injoignable."
    default: "Une erreur inattendue est survenue."
    }
}

nonisolated enum CatalogText {

    /// Ce que dit une page du serveur quand il n'y a plus de session.
    static let sessionClosed = "Session fermée. Reconnecte-toi depuis l'écran Serveur."

    /// Ce que dit une page ouverte depuis un autre serveur que celui de la
    /// session : son identifiant ne vaut rien sur celui-ci.
    static let otherServer = "Cette page venait d'un autre serveur. Rouvre-la depuis l'écran Serveur."
}
