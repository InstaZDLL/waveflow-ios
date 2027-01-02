import Foundation

// La copie du catalogue du serveur sur l'appareil : ce qu'elle garde, et ce
// qu'une relève en lit et en écrit (U13 à U15, C1 à C7 de
// `../waveflow-android/docs/bibliotheque-unifiee.md` ; ce qu'iOS adapte est
// dans `docs/bibliotheque-unifiee-ios.md`).
//
// Du domaine pur : ni les noms de champs du contrat (`CatalogCopyPayload`), ni
// SQLite (`SQLiteCatalogCopyRepository`).

/// Les trois listes que lit un relevé complet, dans l'ordre où il les lit.
nonisolated enum CatalogList: CaseIterable, Hashable, Sendable {
    case songs, albums, artists
}

/// Un titre de la copie : ce que les écrans montrent ou trient, et ce qui le
/// relie au reste.
nonisolated struct CopiedSong: Hashable, Sendable {

    let song: RemoteSong
    let libraryID: String

    /// Tous ses artistes, [RemoteSong.artistId] compris : ce que compte le
    /// nombre de titres d'un artiste (C3).
    let artistIDs: [String]

    /// Ses autres crédits — artistes d'album, compositeurs, producteurs… Ils
    /// gardent un artiste dans la copie, sans compter pour lui (C3).
    let otherCreditIDs: [String]

    /// En millisecondes depuis l'époque Unix, comme toutes les dates du
    /// serveur.
    let addedAtMs: Int64?

    /// L'empreinte du fichier préféré, pour rapprocher un jour ce titre d'un
    /// fichier de l'appareil (RFC-004, C2).
    let fullHash: String?

    var id: String { song.id }
}

/// Un album de la copie. Ses titres et sa durée se comptent dans la copie :
/// ceux du serveur vieilliraient, le flux n'annonçant pas qu'ils changent.
nonisolated struct CopiedAlbum: Hashable, Sendable {
    let id: String
    let libraryID: String
    let title: String
    let artist: String?
    let artistId: String?
    /// Tous ses artistes, [artistId] compris.
    let artistIDs: [String]
    let year: Int?
    let releaseGroup: RemoteReleaseGroup
    let addedAtMs: Int64?
    let artworkHash: String?
}

/// Un artiste de la copie ; ses albums et ses titres s'y comptent.
nonisolated struct CopiedArtist: Hashable, Sendable {
    let id: String
    let libraryID: String
    let name: String
    let artworkHash: String?
}

/// Des fiches lues ou rangées ensemble.
nonisolated struct CatalogRecords: Equatable, Sendable {

    var songs: [CopiedSong] = []
    var albums: [CopiedAlbum] = []
    var artists: [CopiedArtist] = []

    /// Celles de la bibliothèque `id` : chaque bibliothèque a sa copie.
    func inLibrary(_ id: String) -> CatalogRecords {
        CatalogRecords(
            songs: songs.filter { $0.libraryID == id },
            albums: albums.filter { $0.libraryID == id },
            artists: artists.filter { $0.libraryID == id },
        )
    }

    /// Celles que `ids` nomme, et elles seules.
    func named(in ids: CatalogRecordIDs) -> CatalogRecords {
        CatalogRecords(
            songs: songs.filter { ids.songs.contains($0.id) },
            albums: albums.filter { ids.albums.contains($0.id) },
            artists: artists.filter { ids.artists.contains($0.id) },
        )
    }

    /// Les identifiants de ces fiches.
    var ids: CatalogRecordIDs {
        CatalogRecordIDs(
            songs: Set(songs.map(\.id)),
            albums: Set(albums.map(\.id)),
            artists: Set(artists.map(\.id)),
        )
    }

    /// Les albums et les artistes que ces fiches citent.
    var cited: CatalogRecordIDs {
        CatalogRecordIDs(
            albums: Set(songs.compactMap(\.song.albumId)),
            artists: Set(songs.flatMap { $0.artistIDs + $0.otherCreditIDs } + albums.flatMap(\.artistIDs)),
        )
    }

    static func + (lhs: CatalogRecords, rhs: CatalogRecords) -> CatalogRecords {
        CatalogRecords(
            songs: lhs.songs + rhs.songs,
            albums: lhs.albums + rhs.albums,
            artists: lhs.artists + rhs.artists,
        )
    }
}

/// Des identifiants du catalogue, par sorte.
nonisolated struct CatalogRecordIDs: Equatable, Sendable {

    var songs: Set<String> = []
    var albums: Set<String> = []
    var artists: Set<String> = []

    var isEmpty: Bool { songs.isEmpty && albums.isEmpty && artists.isEmpty }

    func subtracting(_ other: CatalogRecordIDs) -> CatalogRecordIDs {
        CatalogRecordIDs(
            songs: songs.subtracting(other.songs),
            albums: albums.subtracting(other.albums),
            artists: artists.subtracting(other.artists),
        )
    }

    func union(_ other: CatalogRecordIDs) -> CatalogRecordIDs {
        CatalogRecordIDs(
            songs: songs.union(other.songs),
            albums: albums.union(other.albums),
            artists: artists.union(other.artists),
        )
    }

    /// Ces identifiants en paquets de `size` par sorte au plus.
    func chunks(of size: Int) -> [CatalogRecordIDs] {
        let songs = songs.sorted(), albums = albums.sorted(), artists = artists.sorted()
        func slice(_ ids: [String], _ start: Int) -> Set<String> {
            Set(ids.dropFirst(start).prefix(size))
        }
        return stride(from: 0, to: max(songs.count, albums.count, artists.count), by: size).map {
            CatalogRecordIDs(songs: slice(songs, $0), albums: slice(albums, $0), artists: slice(artists, $0))
        }
    }
}

// MARK: - Ce que le serveur dit de ses bibliothèques

/// Une bibliothèque du compte, et la tête de son flux d'événements : le
/// curseur le plus loin où un client peut se tenir. Zéro est une tête valable,
/// celle d'une bibliothèque qui n'a rien annoncé.
nonisolated struct RemoteLibrary: Hashable, Sendable {
    let id: String
    let name: String
    let head: Int64
}

/// Une page d'une liste. `count` compte les lignes **reçues**, celles que la
/// copie ne garde pas comprises : c'est lui qui avance l'`offset`, et qui dit
/// la fin. `weight` les compte toutes aussi.
nonisolated struct CatalogRecordsPage: Equatable, Sendable {
    let records: CatalogRecords
    let count: Int
    let weight: CatalogPageWeight
}

/// Une page du flux d'événements d'une bibliothèque.
nonisolated struct LibraryEventsPage: Equatable, Sendable {

    struct Event: Equatable, Sendable {
        let entity: ServerEntity
        let isRemoval: Bool
    }

    let events: [Event]
    let nextCursor: Int64
    let hasMore: Bool
}

// MARK: - Une bibliothèque sur l'appareil

/// Une bibliothèque du compte, sa copie et son relevé en cours.
///
/// Les lignes portent un numéro de relevé. Celles qui se montrent portent
/// [copy] ; celles du relevé en cours, [draft], et rien ne les lit avant sa
/// publication (C5).
nonisolated struct CopiedLibrary: Equatable, Sendable {

    /// Où en est la lecture d'une liste par un relevé (U15).
    struct Progress: Equatable, Sendable {
        /// L'`offset` de la première ligne pas encore écrite.
        var read = 0
        /// Vrai quand le serveur a rendu une page plus courte que demandé.
        var isDone = false
    }

    /// [CatalogAccount.storageKey].
    let account: String
    let id: String
    var name: String

    /// Le curseur du flux jusqu'où la copie est à jour.
    var cursor: Int64?

    /// Le numéro du relevé montré ; `nil` tant qu'aucun n'a abouti (U13).
    var copy: Int64?

    /// Vrai si le flux ne peut plus rattraper la copie (C6) : elle reste
    /// montrée, et un relevé complet la remplacera.
    var isStale = false

    /// Le numéro du relevé en cours ou interrompu.
    var draft: Int64?

    /// La tête du flux lue avant la première page de ce relevé.
    var head: Int64?

    var songs = Progress()
    var albums = Progress()
    var artists = Progress()

    init(account: String, id: String, name: String) {
        self.account = account
        self.id = id
        self.name = name
    }

    /// Vrai si seul un relevé complet peut donner ou redonner une copie juste
    /// (U14).
    var needsSurvey: Bool { copy == nil || isStale }

    subscript(list: CatalogList) -> Progress {
        get {
            switch list {
            case .songs: songs
            case .albums: albums
            case .artists: artists
            }
        }
        set {
            switch list {
            case .songs: songs = newValue
            case .albums: albums = newValue
            case .artists: artists = newValue
            }
        }
    }

    /// Oublie le relevé en cours ; la copie reste.
    mutating func clearDraft() {
        draft = nil
        head = nil
        songs = Progress()
        albums = Progress()
        artists = Progress()
    }

    /// Ce qu'elle devient quand son relevé se montre. Les relèves partiront de
    /// la tête lue avant sa première page : ce qui a changé pendant y revient.
    var published: CopiedLibrary {
        var library = self
        library.copy = draft
        library.cursor = head
        library.isStale = false
        library.clearDraft()
        return library
    }
}

/// Toute la copie montrée d'un compte, lue d'un seul instant.
nonisolated struct CatalogCopy: Equatable, Sendable {
    var libraries: [CopiedLibrary] = []
    var records = CatalogRecords()
}

// MARK: - Le serveur, vu de la relève

/// Les lectures de la copie du catalogue.
///
/// Mêmes règles que `CatalogSource` : les refus sont des `ServerError`, une
/// panne de réseau reste une `URLError`, et une session qui n'est plus celle de
/// `account` lève `CancellationError`, qu'elle ait changé avant ou pendant la
/// requête.
///
/// Une lecture à qui l'on donne un `CatalogTransfer` y ajoute ce qu'elle reçoit,
/// échec compris, et lève `CatalogTransfer.Exceeded` si sa réponse passe le
/// budget.
@MainActor
protocol CatalogCopySource: AnyObject {

    /// `GET /api/v2/libraries` : les bibliothèques du compte et leur tête.
    func libraries(for account: CatalogAccount, metering transfer: CatalogTransfer?) async throws -> [RemoteLibrary]

    /// `GET /api/v2/libraries/{id}/folders` : le nombre exact de titres que
    /// rendra la liste de cette bibliothèque. Aucune autre route ne le donne.
    func songCount(
        inLibrary id: String,
        for account: CatalogAccount,
        metering transfer: CatalogTransfer?,
    ) async throws -> Int

    /// Une page d'une liste d'une bibliothèque, ou de toutes celles du compte
    /// si `id` est `nil` : l'échantillon de l'estimation.
    ///
    /// - Parameter transfer: `nil`, la page refuse un réseau facturé. En donner
    ///   un, c'est accepter de le payer.
    /// - Throws: [MeteredNetworkRefused] si seul un réseau facturé porterait
    ///   une page qui le refuse (U14) : le système tient la règle au moment de
    ///   l'envoi, pas seulement le dernier état vu du réseau.
    func page(
        of list: CatalogList,
        inLibrary id: String?,
        offset: Int,
        limit: Int,
        for account: CatalogAccount,
        metering transfer: CatalogTransfer?,
    ) async throws -> CatalogRecordsPage

    /// `GET /api/v2/libraries/{id}/events`, après `cursor`.
    ///
    /// - Throws: `ServerError.operationConflict` si le curseur est trop ancien :
    ///   cette route répond `409` `conflict`, et non `cursor_expired` comme le
    ///   journal des données personnelles. `.notFound` si le compte n'est plus
    ///   de la bibliothèque.
    func events(
        inLibrary id: String,
        after cursor: Int64,
        limit: Int,
        for account: CatalogAccount,
    ) async throws -> LibraryEventsPage

    /// `POST /api/v2/catalog/lookup` : les fiches de `ids`,
    /// [CatalogPage.maxSize] par sorte au plus. Ce que le compte ne voit pas
    /// manque à la réponse, comme un titre devenu un autre fichier d'un autre
    /// (`version_of`, C2).
    func records(_ ids: CatalogRecordIDs, for account: CatalogAccount) async throws -> CatalogRecords
}

/// Une page d'un relevé complet n'est pas partie, ou s'est coupée : seul un
/// réseau facturé la porterait (U14). Ce n'est pas une panne.
nonisolated struct MeteredNetworkRefused: Error {}
