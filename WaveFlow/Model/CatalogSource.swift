import Foundation

/// La lecture du catalogue d'un serveur WaveFlow.
///
/// Les écrans parlent à ce protocole et jamais au client HTTP : c'est ce qui
/// laisse les aperçus, la galerie Debug et les tests tourner sur
/// `InMemoryCatalogSource`, sans réseau ni session. Le client réel est
/// `CatalogClient`.
///
/// Les listes sont **paginées par le serveur** (`offset`/`limit`) et triées
/// par lui ; il ne dit pas combien il en reste. Une page plus courte que
/// `limit` est le seul signal de fin — c'est la règle de [CatalogPaging].
///
/// Les refus du serveur sont des `ServerError`, lus selon le contrat : un
/// album ou un artiste absent **ou** inaccessible lève `.notFound`, une
/// session refusée pour de bon `.unauthorized`, une page hors bornes (`limit`
/// au-delà de [CatalogPage.maxSize]) `.validation`. Le client réel laisse
/// passer le reste tel quel : une panne de réseau en `URLError`, une réponse
/// illisible en `DecodingError`. Une tâche annulée lève `CancellationError`,
/// à ne pas montrer comme un échec — de même qu'une requête dont la connexion
/// a changé (autre serveur, autre compte, déconnexion) pendant qu'elle
/// courait : ni ses données ni son erreur n'appartiennent au compte courant.
///
/// Isolé sur le main actor, comme les écrans et les stores qui l'appellent :
/// le client réel lit la session de `ServerConnection`, qui y vit.
/// `@MainActor` est écrit bien que l'isolation par défaut du projet le pose
/// déjà : déduite, une violation n'est qu'un avertissement en mode de
/// langage 5 ; écrite, c'est une erreur.
@MainActor
protocol CatalogSource: AnyObject {

    /// `GET /api/v2/albums`, dans l'ordre par défaut du serveur : par titre,
    /// sans tenir compte de la casse.
    func albums(offset: Int, limit: Int) async throws -> [RemoteAlbum]

    /// `GET /api/v2/artists`, par nom, sans tenir compte de la casse. Chaque
    /// artiste porte son nombre d'albums.
    func artists(offset: Int, limit: Int) async throws -> [RemoteArtist]

    /// `GET /api/v2/albums/{id}` : l'album et ses morceaux d'un seul coup.
    func album(id: String) async throws -> RemoteAlbumDetail

    /// `GET /api/v2/artists/{id}` : l'artiste, ses albums et ses apparitions.
    func artist(id: String) async throws -> RemoteArtistDetail

    /// `GET /api/v2/search`, sur les trois sortes à la fois.
    ///
    /// `offset` et `limit` valent **pour chaque sorte** : la page 2 rend
    /// jusqu'à `limit` artistes, `limit` albums et `limit` morceaux de plus.
    /// Chaque sorte est triée par le serveur, par titre ou par nom sans tenir
    /// compte de la casse — pas par pertinence. Les artistes n'y portent pas
    /// leur nombre d'albums (`albumCount` vaut `nil`), contrairement à
    /// [artists(offset:limit:)]. Une requête vide ou blanche
    /// rend des résultats vides sans appel : le serveur n'en rendrait pas
    /// davantage.
    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults

    /// `POST /api/v2/tracks/{id}/stream-ticket` : de quoi lire le morceau
    /// `trackID` sans en-tête, plages comprises — `AVPlayer` n'en pose pas.
    ///
    /// L'URL rendue est **absolue**, résolue contre l'origine du serveur qui
    /// l'a émise ; elle ne vit que jusqu'à [StreamTicket.expiresAt], une heure
    /// par défaut. Aucun `format` n'est demandé : le serveur rend l'original,
    /// sans transcodage. Un morceau absent ou devenu inaccessible lève
    /// `.notFound`.
    ///
    /// `account` est le compte sous lequel la file a été lancée : **aucune
    /// demande ne part sous un autre**. Si la connexion n'est plus la sienne
    /// — autre serveur, autre compte, déconnexion —, avant l'envoi comme
    /// pendant, l'appel lève `CancellationError` : rien n'a été refusé, la
    /// file appartient à un compte qui n'est plus là. Un ticket demandé pour
    /// le compte A et livré au compte B ouvrirait au second un morceau que
    /// rien ne lui garantit de voir.
    func streamTicket(trackID: String, for account: CatalogAccount) async throws -> StreamTicket

    /// La fiche de `entity` : `GET /api/v2/tracks/{id}`, `/albums/{id}` ou
    /// `/artists/{id}` selon sa sorte (D27). Une entité absente ou devenue
    /// inaccessible lève `.notFound` — le serveur la cache peut-être
    /// seulement, et elle reste en favori. Un renouvellement de session qui
    /// échoue sans refus n'en est pas un : il lève `SessionUnavailable`, que
    /// la pastille réessaie. Une redirection, suivie comme pour toute lecture
    /// du catalogue, rend en revanche le statut de sa destination.
    ///
    /// `account` est le compte de la page des favoris : comme pour
    /// [streamTicket(trackID:for:)], **aucune demande ne part sous un
    /// autre**, et une connexion qui change pendant l'appel le change en
    /// `CancellationError`. L'identifiant d'un favori ne vaut que pour le
    /// serveur qui l'a rendu ; l'envoyer à un autre lui apprendrait le
    /// catalogue du premier.
    func card(of entity: ServerEntity, for account: CatalogAccount) async throws -> RemoteCard

    /// `GET /api/v2/tracks/{id}/lyrics` : les paroles du morceau `trackID`,
    /// la première feuille du serveur (P4), ou `nil` s'il n'en a pas — liste
    /// vide, morceau inconnu ou inaccessible (404), ou réponse trop grosse
    /// pour être des paroles (`LyricsListPayload.maxBytes`). Tout autre refus
    /// lève son erreur, un `429` compris : ce n'est pas une absence, et il ne
    /// doit pas se garder comme telle.
    ///
    /// `account` est le compte de la file : comme pour
    /// [streamTicket(trackID:for:)], **aucune demande ne part sous un
    /// autre**, et une connexion qui change pendant l'appel le change en
    /// `CancellationError`. Un renouvellement de session qui échoue sans
    /// refus lève `SessionUnavailable` — son 404 n'est pas celui de la route,
    /// et ferait croire le morceau sans paroles. Une redirection n'est jamais
    /// suivie : elle lève `ServerError.redirected`.
    func lyrics(trackID: String, for account: CatalogAccount) async throws -> Lyrics?

    /// `GET /api/v2/smart-playlists` : les playlists intelligentes du compte,
    /// la plus récemment modifiée d'abord, sans leurs titres (PL17). Celles,
    /// publiques, des autres comptes ne sont pas demandées (PL2).
    ///
    /// `account`, la session et les redirections : comme
    /// [lyrics(trackID:for:)].
    func smartPlaylists(for account: CatalogAccount) async throws -> [ServerSmartPlaylist]

    /// `GET /api/v2/smart-playlists/{id}` : la playlist intelligente `id`,
    /// **évaluée par cet appel**, et ses titres, 1 000 au plus. Disparue ou
    /// inaccessible, `.notFound` ; des règles trop longues à évaluer,
    /// `.unavailable`.
    ///
    /// `.notFound` vient du serveur lui-même (code `not_found`) : la page dit
    /// « n'existe plus », ce qu'un relais en panne ne sait pas.
    func smartPlaylist(id: String, for account: CatalogAccount) async throws -> ServerSmartPlaylistDetail

    /// `GET /api/v2/queue` : la file que le serveur garde pour le compte, le
    /// plus souvent laissée par un autre appareil (PL22) ; `nil` s'il n'en garde
    /// pas, ou une file vide.
    ///
    /// `account`, la session et les redirections : comme
    /// [lyrics(trackID:for:)].
    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue?

    /// `POST /api/v2/shares` : crée un lien de partage, et rend son adresse,
    /// toujours **absolue** (PL20, PL21). Rejouée avec le même identifiant
    /// d'opération, la demande rend le même lien.
    ///
    /// Un serveur qui n'a pas d'adresse à donner lève
    /// `ShareError.noPublicAddress` ; un titre qui n'est plus lisible,
    /// `.notFound`, du serveur lui-même (code `not_found`). `account`, la
    /// session et les redirections : comme [lyrics(trackID:for:)].
    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL
}

/// Ce qui distingue un compte d'un autre : le serveur et l'utilisateur. Le
/// jeton n'en est pas : renouvelé, il ne change pas de compte, et le
/// catalogue ne doit pas se recharger à chaque rafraîchissement.
///
/// Dans `Model/` plutôt qu'avec les règles de l'écran : la file de lecture
/// le retient pour chaque morceau du serveur, et le ticket de flux ne se
/// demande que sous lui.
nonisolated struct CatalogAccount: Hashable, Sendable {

    /// L'origine du serveur, celle que `ServerAddress` enregistre.
    let server: URL
    let username: String
}

/// Les tailles de page du catalogue.
nonisolated enum CatalogPage {

    /// Éléments demandés par page, comme `CATALOG_PAGE_SIZE` d'Android : une
    /// page doit arriver assez vite pour que le défilement ne marque pas
    /// d'arrêt, et assez grosse pour remplir plusieurs écrans.
    static let size = 50

    /// Au-delà, le serveur répond 422.
    static let maxSize = 500
}
