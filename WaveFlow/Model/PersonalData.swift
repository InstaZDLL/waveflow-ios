import Foundation

// Les données personnelles d'un compte du serveur : ses favoris, ses notes,
// son historique et ses signets, synchronisés par RFC-003.
//
// Les règles qui font foi sont celles d'Android (D1 à D29 de
// `../waveflow-android/docs/donnees-personnelles.md`) ; ce qu'iOS en adapte
// est dans `docs/donnees-personnelles-ios.md`. Du domaine pur : ni réseau, ni
// SwiftData, ni noms de champs du contrat — la lecture du JSON vit côté
// `Server/`, le stockage côté `Data/`.
//
// Les playlists du compte sont gardées avec elles (`ServerPlaylists.swift`) ;
// ses partages et sa file de lecture ne le sont pas (PL7). Un lot qui garderait
// une sorte de plus devra faire **reprendre un instantané** à chaque compte,
// comme `PersonalDataStore` le fait pour les playlists : le curseur a avancé
// sans elle, et ses changements passés ne reviendraient jamais par le journal
// (PL6).

/// Les sortes d'entités du serveur qu'un favori ou une note peuvent viser
/// (D23). Une piste de l'appareil n'en est pas : elle n'a pas d'identifiant
/// côté serveur.
nonisolated enum ServerEntityKind: String, Codable, Hashable, Sendable, CaseIterable {
    case track
    case album
    case artist
}

/// Une entité du serveur, telle qu'un favori ou une note la vise.
nonisolated struct ServerEntity: Codable, Hashable, Sendable {

    let kind: ServerEntityKind

    /// L'UUID du serveur, gardé en chaîne comme dans `RemoteCatalog.swift`.
    let id: String

    init(_ kind: ServerEntityKind, id: String) {
        self.kind = kind
        self.id = id
    }
}

/// Un favori tel qu'il s'affiche.
nonisolated struct ServerFavorite: Codable, Hashable, Sendable {

    let entity: ServerEntity

    /// Quand le serveur l'a posé ; `nil` pour un favori posé sur l'appareil
    /// et pas encore revenu par la relève.
    let starredAt: Date?

    /// Posé sur l'appareil, pas encore remis au serveur : il vient en tête
    /// (D26). Remis, il reste affiché jusqu'à la relève qui le ramène, sans
    /// être en attente (D16).
    let isPending: Bool
}

/// Une écoute terminée, telle que le serveur la garde (D7).
nonisolated struct ServerListen: Codable, Hashable, Sendable {
    let trackID: String
    let playedAt: Date
}

/// Le signet d'une piste du serveur : un par piste et par compte (D8).
nonisolated struct ServerBookmark: Codable, Hashable, Sendable {

    let trackID: String

    /// Depuis le début du fichier, à la milliseconde comme le serveur.
    let positionMs: Int64

    /// Le commentaire du serveur. Ce client n'en écrit jamais : un signet
    /// posé ici efface celui d'avant (le serveur remplace sans fusionner).
    let comment: String?

    /// Quand il a été posé, `nil` pour un signet en attente.
    let updatedAt: Date?

    /// Posé ou effacé sur l'appareil, pas encore remis (D16).
    let isPending: Bool

    var position: Duration { .milliseconds(positionMs) }
}

/// Ce que montrent les écrans pour le compte ouvert : la projection du
/// serveur, puis les écritures en attente du compte par-dessus (D16).
nonisolated struct PersonalDataView: Equatable, Sendable {

    let account: CatalogAccount

    /// Le plus récent d'abord, ceux posés sur l'appareil en tête.
    let favorites: [ServerFavorite]

    /// De 1 à 5 étoiles ; une entité sans note n'y figure pas.
    let ratings: [ServerEntity: Int]

    /// Le plus récemment posé d'abord, ceux en attente en tête.
    let bookmarks: [ServerBookmark]

    /// Les dernières écoutes terminées, la plus récente d'abord, au plus
    /// [PersonalProjection.historyLimit]. L'écran en montre moins (D28).
    let history: [ServerListen]

    /// Les playlists du compte, la plus récemment modifiée d'abord (PL2).
    /// `nil` tant qu'aucun instantané ne les a données : « pas encore lues »
    /// n'est pas « aucune ».
    /// Les écritures en attente y sont déjà (PL13).
    let playlists: [ServerPlaylist]?

    /// Les playlists créées sur l'appareil et pas encore ramenées, la plus
    /// récente d'abord (PL13).
    let pendingPlaylists: [PendingServerPlaylist]

    private let favoriteSet: Set<ServerEntity>

    init(
        account: CatalogAccount,
        favorites: [ServerFavorite] = [],
        ratings: [ServerEntity: Int] = [:],
        bookmarks: [ServerBookmark] = [],
        history: [ServerListen] = [],
        playlists: [ServerPlaylist]? = nil,
        pendingPlaylists: [PendingServerPlaylist] = [],
    ) {
        self.account = account
        self.favorites = favorites
        self.ratings = ratings
        self.bookmarks = bookmarks
        self.history = history
        self.playlists = playlists
        self.pendingPlaylists = pendingPlaylists
        self.favoriteSet = Set(favorites.map(\.entity))
    }

    func isFavorite(_ entity: ServerEntity) -> Bool { favoriteSet.contains(entity) }

    /// La note de `entity`, 0 sans note.
    func rating(of entity: ServerEntity) -> Int { ratings[entity] ?? 0 }

    /// Le signet de la piste, `nil` sans signet.
    func bookmark(trackID: String) -> ServerBookmark? {
        bookmarks.first { $0.trackID == trackID }
    }
}

/// Ce que les écrans peuvent montrer des données personnelles (D26).
nonisolated enum PersonalDataState: Equatable, Sendable {

    /// La session n'est pas encore relue, ou la vue du compte se lit.
    case loading

    /// Aucune session ouverte.
    case signedOut

    /// La base n'a pas pu être lue ; `PersonalDataStore.refresh()` relance
    /// sa lecture, comme « Réessayer ».
    case unreadable

    case ready(PersonalDataView)

    /// La vue, quand elle est prête.
    var view: PersonalDataView? {
        if case .ready(let view) = self { view } else { nil }
    }
}

/// L'issue d'une demande d'effacement des données d'un compte (D8 bis).
nonisolated enum PersonalDataErasure: Equatable, Sendable {

    /// Curseur, projection et écritures en attente du compte retirés.
    case erased

    /// Le compte est ouvert, ou s'est rouvert depuis la demande : ses données
    /// sont de nouveau celles d'une session, rien n'est effacé.
    case abandoned

    /// La base a refusé : à dire, avec « Réessayer » (D8 bis).
    case failed
}

extension CatalogAccount {

    /// La clé sous laquelle tout ce que ce compte garde sur l'appareil se
    /// range (D1) : l'origine du serveur, « # », puis le nom d'utilisateur,
    /// comme la `cleDuCompte` d'Android.
    ///
    /// `ServerAddress` normalise l'origine à la saisie (schéma et hôte en
    /// minuscules, sans chemin) mais garde le port tapé : `https://hôte:443`
    /// et `https://hôte` y restent deux origines. La clé, elle, retire le port
    /// par défaut du schéma, sinon une reconnexion tapée autrement rangerait
    /// le compte sous une autre clé, et sa file attendrait pour toujours un
    /// compte qui ne revient pas (D18). Un autre port reste dans la clé.
    nonisolated var storageKey: String {
        var origin = server.absoluteString
        if var components = URLComponents(url: server, resolvingAgainstBaseURL: false),
           let port = components.port,
           port == (components.scheme == "https" ? 443 : components.scheme == "http" ? 80 : nil) {
            components.port = nil
            origin = components.url?.absoluteString ?? origin
        }
        return "\(origin)#\(username)"
    }
}
