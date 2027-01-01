import Foundation

/// La synchronisation des données personnelles avec le serveur (RFC-003) : le
/// journal, l'accusé et les écritures.
///
/// `PersonalDataStore` parle à ce protocole et jamais au client HTTP : c'est
/// ce qui le laisse tourner sur `InMemoryPersonalDataSource` dans les aperçus,
/// la galerie et les tests. Le client réel est `CatalogClient`, qui tient
/// déjà les règles de la session (`Server/SyncClient.swift`).
///
/// Chaque appel prend le **compte** pour lequel il part, et ne part que sous
/// lui, comme `CatalogSource.streamTicket(trackID:for:)` : une connexion
/// d'un autre compte, avant l'envoi comme pendant — déconnexion comprise —,
/// lève `CancellationError`. Une réponse arrivée sous un autre titulaire n'est
/// donc jamais rangée chez le nouveau (D6, D18).
///
/// Les refus sont des `ServerError`, lus selon le contrat : **jamais le 409
/// seul**. `.cursorExpired` fait reprendre un instantané (D5),
/// `.operationConflict` veut un nouvel identifiant d'opération (D20).
@MainActor
protocol PersonalDataSource: AnyObject {

    /// `GET /api/v2/sync/snapshot` : tout l'état du compte, et son curseur
    /// (D2).
    func snapshot(for account: CatalogAccount) async throws -> SyncSnapshot

    /// `GET /api/v2/sync/changes?after=&limit=` : une page du journal (D3).
    func changes(after cursor: Int64, limit: Int, for account: CatalogAccount) async throws -> SyncChangesPage

    /// `GET /api/v2/playlists/{id}` : la playlist telle que le serveur
    /// l'affiche, ses titres dans l'ordre (PL5).
    ///
    /// Lève `.notFound` quand **le serveur** dit qu'elle n'est plus au compte,
    /// et seulement alors : la relève la retire de la projection. Le 404 d'un
    /// relais, ou celui d'un renouvellement de session, lève autre chose.
    func playlist(id: String, for account: CatalogAccount) async throws -> ServerPlaylistDetail

    /// `PUT /api/v2/sync/ack`, avec l'appareil de la session (D13).
    ///
    /// - Parameter beforeSending: appelé juste avant chaque envoi — le rejeu
    ///   après un 401 compris, que le renouvellement peut faire partir après
    ///   un effacement du compte. `false` n'envoie rien, et rend la main
    ///   sans erreur : l'accusé ne part qu'au mieux.
    func acknowledge(cursor: Int64, for account: CatalogAccount, beforeSending: () -> Bool) async throws

    /// `GET /api/v2/queue`, pour la seule révision de la file de lecture que le
    /// serveur garde (PL29).
    ///
    /// - Returns: 0 s'il n'en garde aucune ; `nil` s'il en rend une sans
    ///   révision, un serveur d'avant elle (PL34).
    func playQueueRevision(for account: CatalogAccount) async throws -> Int64?

    /// Envoie `write` avec `operationID` dans `X-WaveFlow-Operation-Id` (D15),
    /// sans `X-WaveFlow-Device-Id` (D22).
    ///
    /// - Parameter beforeSending: appelé une fois la session obtenue, juste
    ///   avant chaque envoi — le rejeu après un 401 compris. Il marque
    ///   l'écriture « essayée » ; `false` (elle a quitté la file entre-temps)
    ///   arrête tout sans rien envoyer (D17). Une écriture qui n'a pas de
    ///   session pour partir n'atteint pas cet appel : elle reste
    ///   remplaçable.
    /// - Returns: `.withdrawn` si `beforeSending` a refusé.
    func deliver(
        _ write: PersonalWrite,
        operationID: UUID,
        for account: CatalogAccount,
        beforeSending: () -> Bool,
    ) async throws -> WriteDelivery
}

extension PersonalDataSource {

    /// L'accusé sans condition.
    func acknowledge(cursor: Int64, for account: CatalogAccount) async throws {
        try await acknowledge(cursor: cursor, for: account) { true }
    }
}

/// Ce qu'est devenue une écriture envoyée.
nonisolated enum WriteDelivery: Equatable, Sendable {

    /// Le serveur en a confirmé la remise, par la réponse qu'attend l'écriture
    /// ([WriteAnswer]) : un `204`, ou la playlist modifiée. Tout autre `2xx`
    /// lève `ServerError.unexpected`.
    case delivered

    /// Remise aussi : le serveur a créé cette playlist.
    case created(playlistID: String)

    /// Retirée de la file avant de partir : rien n'a été envoyé.
    case withdrawn
}

/// L'instantané du serveur, réduit à ce que ce client garde : ni partages, ni
/// file de lecture (PL7), qui se lit à part, pour la reprendre.
nonisolated struct SyncSnapshot: Equatable, Sendable {

    let cursor: Int64
    let favorites: [Favorite]
    let ratings: [Rating]
    let history: [Listen]
    let bookmarks: [Bookmark]

    /// Les playlists du compte seul, leurs titres avec elles (PL4).
    let playlists: [ServerPlaylistDetail]

    /// `entity_type` reste brut : une sorte inconnue s'ignore à la
    /// projection, elle ne rend pas l'instantané illisible (D4).
    struct Favorite: Equatable, Sendable {
        let entityType: String
        let entityID: String
        let starredAtMs: Int64
    }

    struct Rating: Equatable, Sendable {
        let entityType: String
        let entityID: String
        let rating: Int
    }

    /// Une ligne de l'historique, signaux « en cours » compris (D7).
    struct Listen: Equatable, Sendable {
        let trackID: String
        let submission: Bool
        let playedAtMs: Int64
    }

    /// Un signet ; le serveur y joint la piste entière, dont seul
    /// l'identifiant est gardé ici.
    struct Bookmark: Equatable, Sendable {
        let trackID: String
        let positionMs: Int64
        let comment: String?
        let updatedAtMs: Int64
    }

    init(
        cursor: Int64,
        favorites: [Favorite] = [],
        ratings: [Rating] = [],
        history: [Listen] = [],
        bookmarks: [Bookmark] = [],
        playlists: [ServerPlaylistDetail] = [],
    ) {
        self.cursor = cursor
        self.favorites = favorites
        self.ratings = ratings
        self.history = history
        self.bookmarks = bookmarks
        self.playlists = playlists
    }
}

/// Une page du journal (D3).
nonisolated struct SyncChangesPage: Equatable, Sendable {
    let changes: [RawSyncChange]
    let nextCursor: Int64
    let hasMore: Bool
}

/// Un changement tel que le journal le rend, avant d'être lu : son corps
/// reste brut, et c'est `PersonalProjection` qui décide s'il se comprend
/// (D4).
nonisolated struct RawSyncChange: Equatable, Sendable {

    let entityType: String
    let entityID: String
    let action: String

    /// Un corps qui n'est pas un objet JSON (`null`, un tableau) se lit comme
    /// un objet vide : c'est ce changement seul qui sera jugé, pas toute la
    /// page (D4).
    let payload: [String: JSONValue]

    let changedAtMs: Int64
}

/// Une valeur JSON, pour les corps du journal que le contrat laisse ouverts.
nonisolated enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)

    /// Un nombre écrit sans fraction ni exposant, lu exactement : en `Double`,
    /// une position ou une date au-delà de 2⁵³ s'arrondirait en silence.
    case integer(Int64)

    /// Tout autre nombre, ou un entier hors d'`Int64`.
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    var stringValue: String? {
        if case .string(let value) = self { value } else { nil }
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { value } else { nil }
    }

    /// Un entier exact : `2.5` ou `1e30` n'en sont pas.
    var int64Value: Int64? {
        switch self {
        case .integer(let value): value
        case .number(let value): Int64(exactly: value)
        default: nil
        }
    }
}
