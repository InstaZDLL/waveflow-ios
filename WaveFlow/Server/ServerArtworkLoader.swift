import Foundation
import ImageIO

/// Le titulaire d'une pochette chargée : le serveur et le compte sous
/// lesquels elle a été demandée.
///
/// Un écran ne montre une pochette que sous le titulaire qui l'a obtenue :
/// passé à un autre serveur, à un autre compte, ou déconnecté, ce qu'il avait
/// chargé n'est plus à lui.
nonisolated struct ArtworkScope: Hashable, Sendable {
    let server: URL
    let userId: UUID
}

/// Ce que les écrans du serveur — et le lecteur — demandent pour une
/// pochette : un **fichier local**, lu comme les pochettes de la
/// bibliothèque (`Artwork`, `ArtworkAccent`, et `MPMediaItemArtwork` pour
/// l'écran verrouillé).
///
/// Le vrai est [ServerArtworkLoader] ; la galerie Debug en a un faux, sans
/// réseau.
protocol ServerArtworkSource: AnyObject {

    /// Le titulaire courant, `nil` sans connexion. Observable : un écran qui
    /// le lit se redessine quand il change.
    var scope: ArtworkScope? { get }

    /// Le fichier de la pochette `hash` s'il est déjà sur disque pour le
    /// titulaire courant, sans attendre ni rien demander.
    func cachedFile(for hash: String?) -> URL?

    /// Le fichier de la pochette `hash`, téléchargé au besoin, sous le compte
    /// `account`.
    ///
    /// `nil` sans empreinte, sans connexion ou sous un autre titulaire que
    /// `account` (sans requête), en échec — réseau, refus, corps qui n'est
    /// pas une image —, quand la tâche est annulée, ou quand le titulaire a
    /// changé pendant le chargement : la pochette de secours reste, sans
    /// message.
    ///
    /// - Parameter account: le compte dont vient l'empreinte — celui de la
    ///   file du lecteur, ou celui que `RootView` pose dans l'environnement.
    ///   La connexion change avant que ceux qui la suivent l'apprennent :
    ///   comparer ici, au moment même où le titulaire est lu, est le seul
    ///   point où l'empreinte d'un compte ne peut pas partir chez un autre.
    ///   `nil` : aucun contrôle, pour une vue qui ne connaît aucun compte.
    func file(for hash: String?, expecting account: CatalogAccount?) async -> URL?
}

/// Les pochettes du serveur WaveFlow : `GET /api/v2/artwork/{hash}`, avec la
/// session de `ServerConnection`, gardées sur disque par [ArtworkDiskCache].
///
/// Toujours par **empreinte**, jamais par l'identifiant de l'entité : le
/// serveur sert la première en `immutable` — un fichier écrit n'a jamais à
/// être revalidé —, la seconde en `no-cache`, avec un aller-retour à chaque
/// chargement. Et un album et ses pistes portent la même empreinte : un seul
/// fichier, un seul téléchargement (`SharedLoads`).
///
/// Pas de cache mémoire d'images : on rend une URL de fichier, que
/// `AsyncImage` décode hors du fil principal comme les pochettes locales, et
/// `ArtworkAccent` garde déjà la couleur de celles qu'il a lues. Ce qui reste
/// au fil principal à chaque ligne affichée est un `fileExists`.
///
/// Les règles de `CatalogClient` valent ici : le jeton et l'adresse se lisent
/// ensemble (`validConnection()`), un refus périme le jeton et rejoue **une**
/// fois après renouvellement, et une réponse arrivée sous un autre titulaire
/// — autre serveur, autre compte, déconnexion — n'est pas rendue. Sauf qu'ici
/// tout échec est silencieux : une pochette qui manque n'a rien à dire.
final class ServerArtworkLoader: ServerArtworkSource {

    private let connection: ServerConnection
    private let session: URLSession
    private let cache: ArtworkDiskCache
    private let isImage: @Sendable (Data) -> Bool
    private let loads = SharedLoads<LoadKey, URL>()

    /// - Parameter isImage: ce qui distingue une image d'un corps qu'on ne
    ///   saurait pas afficher. Par défaut, ImageIO doit y reconnaître une
    ///   image.
    init(
        connection: ServerConnection,
        session: URLSession = .shared,
        cache: ArtworkDiskCache = .standard,
        isImage: @escaping @Sendable (Data) -> Bool = ServerArtworkLoader.isDecodableImage,
    ) {
        self.connection = connection
        self.session = session
        self.cache = cache
        self.isImage = isImage
    }

    /// Les téléchargements en vol, pour les tests.
    var downloadsInFlight: Int { loads.inFlight }

    /// Appelé à chaque demande qui attend un téléchargement, pour les tests
    /// (`SharedLoads.waiterAdded`).
    var downloadWaiterAdded: (() -> Void)? {
        get { loads.waiterAdded }
        set { loads.waiterAdded = newValue }
    }

    /// Attendu entre la fin d'un téléchargement et la reprise de ceux qui
    /// l'attendent, pour les tests (`SharedLoads.loadReturned`).
    var downloadReturned: (() async -> Void)? {
        get { loads.loadReturned }
        set { loads.loadReturned = newValue }
    }

    // MARK: - ServerArtworkSource

    var scope: ArtworkScope? {
        connection.connection.map(Self.scope(of:))
    }

    func cachedFile(for hash: String?) -> URL? {
        guard let hash = ArtworkDiskCache.validHash(hash), let scope else { return nil }
        return cache.existingFile(hash: hash, server: scope.server)
    }

    func file(for hash: String?, expecting account: CatalogAccount?) async -> URL? {
        guard let hash = ArtworkDiskCache.validHash(hash), let current = connection.connection else { return nil }
        // Le titulaire et le compte attendu, lus et comparés d'un seul tenant,
        // avant le disque et avant toute requête : l'empreinte d'un autre
        // compte ne part pas.
        if let account, Self.account(of: current) != account { return nil }
        let scope = Self.scope(of: current)
        // Une tâche déjà annulée n'a rien à recevoir, même du disque : le
        // contrat est `nil` dès l'annulation, quel que soit le chemin.
        if let file = cache.existingFile(hash: hash, server: scope.server) {
            return Task.isCancelled ? nil : file
        }
        // Par titulaire : deux comptes du même serveur partagent le dossier,
        // mais un téléchargement lancé pour l'un n'est pas rendu à l'autre.
        let file = await loads.value(for: LoadKey(scope: scope, hash: hash)) { [weak self] in
            await self?.download(hash, for: scope)
        }
        // `download` vérifie le titulaire avant de rendre, mais la reprise de
        // cette attente passe après : une déconnexion ou un autre compte mis
        // en file sur le main actor entre les deux trouverait sinon la
        // pochette rendue à un écran qui n'est plus le sien. Le fichier, lui,
        // reste écrit sous le dossier de son serveur.
        guard !Task.isCancelled, self.scope == scope else { return nil }
        return file
    }

    // MARK: - Téléchargement

    private nonisolated struct LoadKey: Hashable, Sendable {
        let scope: ArtworkScope
        let hash: String
    }

    /// Télécharge, vérifie et écrit la pochette ; `nil` à la moindre
    /// anicroche.
    private func download(_ hash: String, for scope: ArtworkScope) async -> URL? {
        do {
            let first = try await connection.validConnection()
            // Le titulaire a pu changer entre la demande et le départ du
            // téléchargement : la pochette demandée pour l'un ne se demande
            // pas avec la session de l'autre. Garde non éprouvée : un
            // changement pendant un rafraîchissement lève déjà une annulation
            // (`ServerConnection`), et seul reste le saut vers la tâche du
            // téléchargement, qu'aucun test ne peut viser.
            guard Self.scope(of: first) == scope else { return nil }
            guard let data = try await sendRenewing(hash, from: first) else { return nil }
            let file = try await Self.store(data, hash: hash, server: scope.server, in: cache, isImage: isImage)
            // Arrivée sous un autre titulaire ou après une déconnexion, elle
            // n'est pas rendue. Le fichier, lui, est juste sous le dossier de
            // son serveur — l'empreinte est le contenu — et servira à la
            // prochaine visite.
            guard let file, isHeld(by: first), !Task.isCancelled else { return nil }
            return file
        } catch {
            return nil
        }
    }

    /// Le corps de la pochette, ou `nil` si le serveur ne la rend pas.
    ///
    /// Un refus périme le jeton et rejoue une fois avec la session renouvelée,
    /// comme `CatalogClient` : l'horloge peut croire bon un jeton déjà
    /// révoqué. Un second refus, ou un renouvellement refusé — la connexion
    /// s'oublie alors d'elle-même —, laissent la pochette de secours.
    private func sendRenewing(_ hash: String, from first: StoredConnection) async throws -> Data? {
        switch try await send(hash, with: first) {
        case .image(let data):
            return data
        case .missing:
            return nil
        case .refused:
            // Un refus tardif, arrivé sous un autre titulaire ou après une
            // déconnexion, porte sur la session d'avant : renouveler
            // maintenant lancerait le rafraîchissement du nouveau compte pour
            // une pochette qui ne le concerne pas.
            guard isHeld(by: first) else { return nil }
            connection.expireAccessToken(first.session.accessToken)
            let renewed = try await connection.validConnection()
            // La génération de `ServerConnection` fait déjà échouer un
            // renouvellement pendant lequel le titulaire change : garde
            // défensive, qu'aucun test ne peut atteindre — comme celle de
            // `CatalogClient`.
            guard Self.scope(of: renewed) == Self.scope(of: first) else { return nil }
            if case .image(let data) = try await send(hash, with: renewed) { return data }
            return nil
        }
    }

    private nonisolated enum Answer {
        case image(Data)
        case missing
        case refused
    }

    private func send(_ hash: String, with connection: StoredConnection) async throws -> Answer {
        // `hash` est passé par `validHash` : un seul segment, sans `/` ni
        // `..`, qui ne peut désigner que cette route.
        var request = URLRequest(url: connection.address.api("artwork").appending(path: hash))
        request.setValue("Bearer \(connection.session.accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data.isEmpty ? .missing : .image(data)
        case 401: return .refused
        default: return .missing
        }
    }

    private func isHeld(by first: StoredConnection) -> Bool {
        connection.connection.map(Self.scope(of:)) == Self.scope(of: first)
    }

    /// Le compte d'une connexion, tel que `RootView` le passe au lecteur et
    /// au catalogue : le serveur et l'utilisateur.
    private nonisolated static func account(of connection: StoredConnection) -> CatalogAccount {
        CatalogAccount(server: connection.address.origin, username: connection.session.username)
    }

    private nonisolated static func scope(of connection: StoredConnection) -> ArtworkScope {
        ArtworkScope(server: connection.address.origin, userId: connection.session.userId)
    }

    /// Vérifie et écrit hors du fil principal : une grille demande une
    /// vingtaine de pochettes à la fois. Ce qui n'est pas une image n'est pas
    /// gardé — ce serait relu, et refusé, à chaque affichage.
    @concurrent
    private nonisolated static func store(
        _ data: Data,
        hash: String,
        server: URL,
        in cache: ArtworkDiskCache,
        isImage: @Sendable (Data) -> Bool,
    ) async throws -> URL? {
        guard isImage(data) else { return nil }
        return try cache.store(data, hash: hash, server: server)
    }

    /// Un corps qu'ImageIO reconnaît comme une image. Une page d'erreur
    /// servie en 200 — un portail captif, un mandataire — ne passe pas : cet
    /// échec-là est passager, et le garder figerait la pochette de secours.
    ///
    /// Ce n'est pas une garde contre une image coupée en route : avec des
    /// données en mémoire, ImageIO la dit complète, et un JPEG amputé de
    /// moitié se décode encore, le manque comblé (mesuré). Le serveur annonce
    /// toujours la longueur : la route rend le fichier entier d'un bloc, hors
    /// de la couche de compression (`media/artwork.rs`, `app/router.rs`).
    /// Une connexion fermée avant cette longueur est en principe une erreur
    /// d'`URLSession`, qui n'arrive pas jusqu'ici — non éprouvé. Ni une garde
    /// contre une image corrompue au-dedans : le serveur la rendrait à
    /// l'identique à chaque demande — le contenu derrière une empreinte ne
    /// change jamais —, et la refuser ne coûterait qu'un téléchargement de
    /// plus à chaque affichage.
    nonisolated static func isDecodableImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetType(source) != nil && CGImageSourceGetCount(source) > 0
    }
}
