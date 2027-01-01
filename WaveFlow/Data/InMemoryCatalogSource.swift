import Foundation

/// Un catalogue distant tenu en mémoire, qui se comporte comme le serveur.
///
/// Le double des aperçus, de la galerie Debug et des tests de l'écran
/// serveur. Il pagine pour de vrai — mêmes tris, mêmes bornes, mêmes refus
/// que `/api/v2` — parce qu'un faux plus permissif rendrait verts des tests
/// qui décrivent une application qui n'existe pas : un écran qui oublierait de
/// demander la page suivante verrait ici tout le catalogue d'un coup.
///
/// Ce qu'il imite :
///
/// - les albums et les morceaux triés par titre, les artistes par nom, à
///   égalité par identifiant — le `ORDER BY … COLLATE NOCASE, id` du serveur,
///   listes comme recherche. `NOCASE` ne replie que l'ASCII : « Éz » passe
///   avant « éa », dont l'octet UTF-8 est plus grand ;
/// - `offset` négatif, `limit` nul ou au-delà de [CatalogPage.maxSize] :
///   `ServerError.validation`, comme le 422 du serveur ;
/// - un album ou un artiste inconnu : `ServerError.notFound` ;
/// - la recherche : un offset et une limite pour chaque sorte, rien pour une
///   requête blanche, et des artistes sans nombre d'albums — le serveur y rend
///   des `ArtistItem` nus, sans le `album_count` de la liste ;
/// - le ticket de flux : un chemin relatif résolu contre l'origine du compte,
///   valable [ticketLifetime] selon son horloge, `.notFound` pour un morceau
///   inconnu, et `CancellationError` pour un compte qui n'est pas son
///   [holder] — sans noter d'appel, puisque le client réel n'envoie rien —,
///   ou qui cesse de l'être pendant que l'appel attend ;
/// - la fiche d'une entité (D27) : la piste, l'album ou l'artiste seuls,
///   `.notFound` pour un inconnu, et le même refus que le ticket sous un
///   autre compte que [holder] ;
/// - les paroles d'un morceau (P4) : celles de [lyrics], `nil` pour un
///   morceau qui n'en a pas **ou** que le catalogue ne connaît pas — le 404
///   que le client réel lit comme une absence —, et le même refus que le
///   ticket sous un autre compte que [holder] ;
/// - les playlists intelligentes (PL17) : une liste qui ne compte les titres
///   que de celles déjà évaluées, comme le serveur, et `.notFound` pour une
///   inconnue ;
/// - les partages (PL20) : de 1 à 400 titres, `.notFound` si l'un d'eux est
///   inconnu, et le même lien pour la même opération.
///
/// Ce qu'il n'imite pas : l'index plein texte du serveur, qui cherche des
/// préfixes de mots. La recherche retient ici ce qui *contient* la requête,
/// sans casse ni accents ; l'ordre, lui, est celui du serveur.
final class InMemoryCatalogSource: CatalogSource {

    /// Un appel reçu, pour qu'un test vérifie ce que l'écran a demandé — et
    /// combien de fois.
    enum Call: Hashable, Sendable {
        case albums(offset: Int, limit: Int)
        case artists(offset: Int, limit: Int)
        case album(id: String)
        case artist(id: String)
        case search(query: String, offset: Int, limit: Int)
        case streamTicket(trackID: String)
        case card(ServerEntity)
        case lyrics(trackID: String)
        case smartPlaylists
        case smartPlaylist(id: String)
        case leftQueue
        case share(ShareRequest)
    }

    /// Les appels reçus, dans l'ordre, refusés compris.
    private(set) var calls: [Call] = []

    /// Quand elle est posée, chaque appel la lève au lieu de répondre — après
    /// avoir été noté. Le moyen de montrer l'état d'erreur d'un écran.
    var failure: (any Error)?

    /// Le compte de la connexion, que le client réel lit dans
    /// `ServerConnection` : `nil` pour une déconnexion. Seul compte pour
    /// lequel un ticket de flux est rendu ; le changer pendant qu'un appel
    /// attend, c'est changer de compte pendant la requête.
    var holder: CatalogAccount?

    /// La fiche d'une autre entité, rendue à la place de celle demandée : un
    /// serveur qui se trompe, ce que `FavoriteCards` ne doit pas poser sur la
    /// ligne demandée.
    var cardSubstitutes: [ServerEntity: ServerEntity] = [:]

    /// Les paroles des morceaux, par identifiant : la première feuille que le
    /// serveur rendrait, déjà lue.
    var lyrics: [String: Lyrics] = [:]

    /// Les playlists intelligentes du compte, dans l'ordre du serveur, avec ce
    /// que leurs règles retiennent. Leur `songCount` ne se donne qu'une fois
    /// évaluées : celui posé ici est ignoré.
    var smartPlaylists: [ServerSmartPlaylistDetail] = []
    private var evaluatedSmartPlaylists: Set<String> = []

    /// La file que le serveur garde pour le compte.
    var leftQueue: LeftQueue?

    /// Faux : le serveur n'a pas d'adresse à donner à un partage.
    var hasShareAddress = true

    /// Les liens créés, par opération.
    private(set) var shares: [UUID: URL] = [:]

    /// La durée de vie d'un ticket, celle du serveur par défaut.
    var ticketLifetime: TimeInterval = 3600

    private let now: () -> Date
    private var ticketsIssued = 0

    private let albumsByTitle: [RemoteAlbum]
    private let artistsByName: [RemoteArtist]
    private let songsByTitle: [RemoteSong]
    private let albumDetails: [String: RemoteAlbumDetail]
    private let artistDetails: [String: RemoteArtistDetail]
    private let songsByID: [String: RemoteSong]

    private var isHolding = false
    private var held: [(id: Int, continuation: CheckedContinuation<Void, Never>)] = []
    private var nextHeldID = 0
    private var callWaiters: [CheckedContinuation<Void, Never>] = []

    /// - Parameters:
    ///   - albums: les détails d'album ; la liste des albums en est tirée.
    ///   - artists: les détails d'artiste ; la liste des artistes en est
    ///     tirée.
    ///   - holder: le compte connecté, voir [holder].
    ///   - now: l'horloge des échéances de ticket.
    init(
        albums: [RemoteAlbumDetail] = [],
        artists: [RemoteArtistDetail] = [],
        holder: CatalogAccount? = nil,
        now: @escaping () -> Date = Date.init,
    ) {
        self.holder = holder
        self.now = now
        songsByID = Dictionary(albums.flatMap(\.songs).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        albumsByTitle = albums.map(\.album).sorted(by: Self.byNoCase(\.title))
        artistsByName = artists.map(\.artist).sorted(by: Self.byNoCase(\.name))
        songsByTitle = albums.flatMap(\.songs).sorted(by: Self.byNoCase(\.title))
        albumDetails = Dictionary(albums.map { ($0.album.id, $0) }, uniquingKeysWith: { first, _ in first })
        artistDetails = Dictionary(artists.map { ($0.artist.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - CatalogSource

    func albums(offset: Int, limit: Int) async throws -> [RemoteAlbum] {
        try await answer(.albums(offset: offset, limit: limit))
        return try Self.page(albumsByTitle, offset: offset, limit: limit)
    }

    func artists(offset: Int, limit: Int) async throws -> [RemoteArtist] {
        try await answer(.artists(offset: offset, limit: limit))
        return try Self.page(artistsByName, offset: offset, limit: limit)
    }

    func album(id: String) async throws -> RemoteAlbumDetail {
        try await answer(.album(id: id))
        guard let detail = albumDetails[id] else { throw ServerError.notFound }
        return detail
    }

    func artist(id: String) async throws -> RemoteArtistDetail {
        try await answer(.artist(id: id))
        guard let detail = artistDetails[id] else { throw ServerError.notFound }
        return detail
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults {
        // Comme le client réel : une requête blanche ne part pas, et n'est donc
        // pas notée.
        guard let needle = query.nonBlank else { return .empty }
        try await answer(.search(query: query, offset: offset, limit: limit))

        return try RemoteSearchResults(
            artists: Self.page(
                artistsByName.filter { Self.matches(needle, $0.name) }.map(Self.withoutAlbumCount),
                offset: offset,
                limit: limit,
            ),
            albums: Self.page(
                albumsByTitle.filter { Self.matches(needle, $0.title, $0.artist) },
                offset: offset,
                limit: limit,
            ),
            songs: Self.page(
                songsByTitle.filter { Self.matches(needle, $0.title, $0.artist, $0.album) },
                offset: offset,
                limit: limit,
            ),
        )
    }

    func streamTicket(trackID: String, for account: CatalogAccount) async throws -> StreamTicket {
        try Task.checkCancellation()
        guard holder == account else { throw CancellationError() }
        do {
            try await answer(.streamTicket(trackID: trackID))
        } catch {
            // Comme le client réel : sous un autre titulaire, l'issue — refus
            // compris — n'appartient plus à personne.
            guard holder == account else { throw CancellationError() }
            throw error
        }
        guard holder == account else { throw CancellationError() }
        guard songsByID[trackID] != nil else { throw ServerError.notFound }

        ticketsIssued += 1
        let expiresAt = now().addingTimeInterval(ticketLifetime)
        // Par la lecture du client réel : la même résolution, les mêmes refus.
        return try StreamTicketPayload(
            url: "/api/v2/stream/ticket-\(ticketsIssued)",
            expiresAt: Int64((expiresAt.timeIntervalSince1970 * 1000).rounded()),
        ).ticket(origin: account.server)
    }

    func card(of entity: ServerEntity, for account: CatalogAccount) async throws -> RemoteCard {
        try Task.checkCancellation()
        // Les gardes du ticket de flux, pour les mêmes raisons : le client
        // réel n'envoie rien sous un autre compte, et rien de ce qui revient
        // après un changement de titulaire n'est à personne.
        guard holder == account else { throw CancellationError() }
        do {
            try await answer(.card(entity))
        } catch {
            guard holder == account else { throw CancellationError() }
            throw error
        }
        guard holder == account else { throw CancellationError() }

        let served = cardSubstitutes[entity] ?? entity
        let card: RemoteCard? = switch served.kind {
        case .track: songsByID[served.id].map(RemoteCard.track)
        case .album: albumDetails[served.id].map { .album($0.album) }
        case .artist: artistDetails[served.id].map { .artist($0.artist) }
        }
        guard let card else { throw ServerError.notFound }
        return card
    }

    func lyrics(trackID: String, for account: CatalogAccount) async throws -> Lyrics? {
        try Task.checkCancellation()
        // Les gardes du ticket de flux : rien ne part sous un autre compte, et
        // rien de ce qui revient après un changement de titulaire n'est à
        // personne.
        guard holder == account else { throw CancellationError() }
        do {
            try await answer(.lyrics(trackID: trackID))
        } catch {
            guard holder == account else { throw CancellationError() }
            throw error
        }
        guard holder == account else { throw CancellationError() }
        return lyrics[trackID]
    }

    func smartPlaylists(for account: CatalogAccount) async throws -> [ServerSmartPlaylist] {
        try await answer(.smartPlaylists, heldBy: account)
        return smartPlaylists.map { detail in
            let isKnown = evaluatedSmartPlaylists.contains(detail.playlist.id)
            return ServerSmartPlaylist(
                id: detail.playlist.id,
                name: detail.playlist.name,
                songCount: isKnown ? detail.songs.count : nil,
            )
        }
    }

    func smartPlaylist(id: String, for account: CatalogAccount) async throws -> ServerSmartPlaylistDetail {
        try await answer(.smartPlaylist(id: id), heldBy: account)
        guard let detail = smartPlaylists.first(where: { $0.playlist.id == id }) else { throw ServerError.notFound }
        evaluatedSmartPlaylists.insert(id)
        return ServerSmartPlaylistDetail(
            playlist: ServerSmartPlaylist(id: id, name: detail.playlist.name, songCount: detail.songs.count),
            songs: detail.songs,
        )
    }

    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue? {
        try await answer(.leftQueue, heldBy: account)
        return leftQueue
    }

    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL {
        try await answer(.share(share), heldBy: account)
        guard hasShareAddress else { throw ShareError.noPublicAddress }
        if let existing = shares[share.operationID] { return existing }
        guard (1...ShareRequest.maxTracks).contains(share.trackIDs.count) else {
            throw ServerError.validation(message: nil)
        }
        guard share.trackIDs.allSatisfy({ songsByID[$0] != nil }) else { throw ServerError.notFound }
        // Par la lecture du client réel.
        let link = try SharePayload(url: "/share/lien-\(shares.count + 1)").link(origin: account.server)
        shares[share.operationID] = link
        return link
    }

    // MARK: - Retenue

    /// Retient les réponses jusqu'à [releaseHeld] : ce qu'il faut à un test
    /// qui veut agir *pendant* un chargement — remettre la liste à zéro, ou
    /// redemander la page en vol.
    func hold() { isHolding = true }

    /// Laisse repartir les appels retenus, dans l'ordre où ils sont arrivés.
    ///
    /// Un appel dont la tâche est annulée repart seul, sans attendre ce
    /// signal, et lève `CancellationError` : comme une requête annulée, qui
    /// n'attend pas la réponse du serveur. Sans quoi un test qui quitte un
    /// écran pendant un chargement resterait pendu.
    func releaseHeld() {
        isHolding = false
        let waiting = held
        held = []
        waiting.forEach { $0.continuation.resume() }
    }

    /// Laisse repartir le dernier appel retenu, et lui seul : une réponse qui
    /// double celle d'un appel parti avant.
    func releaseLastHeld() {
        held.popLast()?.continuation.resume()
    }

    /// Attend qu'un appel soit arrivé. Rend la main tout de suite s'il y en a
    /// déjà un.
    func callReceived() async {
        guard calls.isEmpty else { return }
        await withCheckedContinuation { callWaiters.append($0) }
    }

    /// Attend que `count` appels soient arrivés en tout. Rend la main tout de
    /// suite s'ils y sont déjà.
    func callsReceived(_ count: Int) async {
        while calls.count < count {
            await withCheckedContinuation { callWaiters.append($0) }
        }
    }

    // MARK: - Interne

    /// Note l'appel, le retient si besoin, puis lève l'échec posé.
    ///
    /// L'échec est lu **après** la retenue : un test peut ainsi poser l'échec
    /// pendant que l'appel attend, comme un serveur qui tomberait en cours de
    /// route.
    private func answer(_ call: Call) async throws {
        calls.append(call)
        let waiting = callWaiters
        callWaiters = []
        waiting.forEach { $0.resume() }

        if isHolding {
            let id = nextHeldID
            nextHeldID += 1
            await withTaskCancellationHandler {
                await withCheckedContinuation { held.append((id, $0)) }
            } onCancel: {
                // Appelé hors du main actor, parfois avant même que la
                // continuation soit posée — si la tâche était déjà annulée.
                // Le saut vers le main actor passe après elle, et retirer par
                // identifiant ne reprend qu'une fois : `releaseHeld()` a pu la
                // reprendre entre-temps, et elle n'est alors plus là.
                Task { @MainActor [weak self] in self?.resumeHeld(id) }
            }
        }
        try Task.checkCancellation()
        if let failure { throw failure }
    }

    /// [answer(_:)] sous les gardes du ticket de flux : rien ne part sous un
    /// autre compte que [holder], et rien de ce qui revient après un
    /// changement de titulaire n'est à personne.
    private func answer(_ call: Call, heldBy account: CatalogAccount) async throws {
        try Task.checkCancellation()
        guard holder == account else { throw CancellationError() }
        do {
            try await answer(call)
        } catch {
            guard holder == account else { throw CancellationError() }
            throw error
        }
        guard holder == account else { throw CancellationError() }
    }

    private func resumeHeld(_ id: Int) {
        guard let index = held.firstIndex(where: { $0.id == id }) else { return }
        held.remove(at: index).continuation.resume()
    }

    private static func withoutAlbumCount(_ artist: RemoteArtist) -> RemoteArtist {
        RemoteArtist(id: artist.id, name: artist.name, albumCount: nil, artworkHash: artist.artworkHash)
    }

    private static func page<Item>(_ items: [Item], offset: Int, limit: Int) throws -> [Item] {
        guard offset >= 0, limit > 0, limit <= CatalogPage.maxSize else {
            throw ServerError.validation(message: "The request is invalid")
        }
        guard offset < items.count else { return [] }
        return Array(items[offset..<min(offset + limit, items.count)])
    }

    /// L'ordre de `COLLATE NOCASE, id` : les octets UTF-8, A à Z repliés sur
    /// a à z et rien d'autre, puis l'identifiant à égalité.
    private static func byNoCase<Item: Identifiable>(
        _ key: KeyPath<Item, String>,
    ) -> (Item, Item) -> Bool where Item.ID == String {
        { lhs, rhs in
            let left = noCase(lhs[keyPath: key])
            let right = noCase(rhs[keyPath: key])
            guard left == right else { return left.lexicographicallyPrecedes(right) }
            return lhs.id.utf8.lexicographicallyPrecedes(rhs.id.utf8)
        }
    }

    private static func noCase(_ text: String) -> [UInt8] {
        text.utf8.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
    }

    private static func matches(_ needle: String, _ fields: String?...) -> Bool {
        fields.contains { field in
            field?.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}
