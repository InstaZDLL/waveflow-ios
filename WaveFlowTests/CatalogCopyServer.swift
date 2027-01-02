import Foundation
@testable import WaveFlow

/// Un serveur et ses bibliothèques, vus de la relève de la copie, pour
/// `CatalogCopyStoreTests`.
///
/// Il se comporte comme le vrai là où la relève en dépend : listes triées et
/// paginées sans total, `limit` refusé au-delà de 500, un flux par
/// bibliothèque dont la tête survit à la purge, `409` sous elle, un album vide
/// qui disparaît sans s'annoncer, une relecture qui tait ce que le compte ne
/// voit pas.
final class CatalogCopyServer: CatalogCopySource {

    enum Request: Equatable {
        case libraries
        case page(CatalogList, offset: Int, library: String)
        case events(after: Int64, library: String)
        case records(CatalogRecordIDs)
    }

    struct Library {
        let id: String
        var name: String
        var songs: [CopiedSong] = []
        var albums: [CopiedAlbum] = []
        var artists: [CopiedArtist] = []
        var events: [LibraryEventsPage.Event] = []
        /// Les événements oubliés par la purge.
        var purged = 0

        var head: Int64 { Int64(purged + events.count) }
    }

    var holder: CatalogAccount
    var libraries: [Library] = []

    /// Passe avant chaque réponse, après l'enregistrement de la demande : de
    /// quoi changer le monde pendant qu'une requête court, ou la faire échouer.
    var onRequest: (Request) async throws -> Void = { _ in }

    /// Posé, il ajoute à chaque relecture des fiches que personne n'a
    /// demandées.
    var intrusion = CatalogRecords()

    /// Posées, ces lignes s'ajoutent à la première page de chaque liste, quelle
    /// que soit la bibliothèque demandée.
    var misfiled = CatalogRecords()

    /// Le nombre d'événements par page, pour en lire plusieurs sans en écrire
    /// cinq cents.
    var eventsPerPage = 500

    /// Posé, le flux annonce toujours une suite et rend le curseur reçu.
    var isEventsCursorStuck = false

    private(set) var requests: [Request] = []

    init(holder: CatalogAccount) { self.holder = holder }

    func clearRequests() { requests = [] }

    // MARK: - Écritures d'un administrateur

    func add(_ library: String, name: String? = nil) {
        libraries.append(Library(id: library, name: name ?? library))
    }

    /// Range `count` titres, `perAlbum` par album, chaque album ayant son
    /// artiste. Sans événement : comme lus au premier scan, avant la purge.
    func fill(_ library: String, songs count: Int, perAlbum: Int = 10) {
        edit(library) { kept in
            for number in 0..<count {
                let album = number / perAlbum
                if number % perAlbum == 0 {
                    kept.albums.append(CatalogCopyFixture.album("\(library)-al\(album)", in: library, artist: "\(library)-ar\(album)"))
                    kept.artists.append(CatalogCopyFixture.artist("\(library)-ar\(album)", in: library))
                }
                kept.songs.append(CatalogCopyFixture.song(
                    "\(library)-s\(number)",
                    in: library,
                    album: "\(library)-al\(album)",
                    artist: "\(library)-ar\(album)",
                ))
            }
        }
    }

    /// Ajoute ou remplace un titre, et ne nomme que lui dans le flux.
    func save(_ song: CopiedSong) {
        edit(song.libraryID) { library in
            library.songs.removeAll { $0.id == song.id }
            library.songs.append(song)
            library.events.append(.init(entity: ServerEntity(.track, id: song.id), isRemoval: false))
        }
    }

    /// Range un album ou un artiste sans l'annoncer.
    func store(_ album: CopiedAlbum) { edit(album.libraryID) { $0.albums.append(album) } }
    func store(_ artist: CopiedArtist) { edit(artist.libraryID) { $0.artists.append(artist) } }

    func removeSong(_ id: String, from library: String) {
        edit(library) { kept in
            kept.songs.removeAll { $0.id == id }
            kept.events.append(.init(entity: ServerEntity(.track, id: id), isRemoval: true))
        }
    }

    /// Annonce `entity` sans rien changer d'elle.
    func announce(_ entity: ServerEntity, in library: String) {
        edit(library) { $0.events.append(.init(entity: entity, isRemoval: false)) }
    }

    func purgeEvents(of library: String) {
        edit(library) { kept in
            kept.purged += kept.events.count
            kept.events = []
        }
    }

    func edit(_ library: String, _ change: (inout Library) -> Void) {
        guard let index = libraries.firstIndex(where: { $0.id == library }) else { return }
        change(&libraries[index])
    }

    // MARK: - CatalogCopySource

    func libraries(for account: CatalogAccount) async throws -> [RemoteLibrary] {
        try await answer(.libraries, for: account)
        return libraries.map { RemoteLibrary(id: $0.id, name: $0.name, head: $0.head) }
    }

    func page(
        of list: CatalogList,
        inLibrary id: String,
        offset: Int,
        limit: Int,
        for account: CatalogAccount,
    ) async throws -> CatalogRecordsPage {
        try await answer(.page(list, offset: offset, library: id), for: account)
        guard limit <= 500 else { throw ServerError.validation(message: nil) }
        guard let library = libraries.first(where: { $0.id == id }) else {
            return CatalogRecordsPage(records: CatalogRecords(), count: 0)
        }
        // Le serveur ne liste que les albums qui ont un titre.
        let filled = Set(library.songs.compactMap(\.song.albumId))
        let records = switch list {
        case .songs: CatalogRecords(songs: Self.slice(library.songs, by: \.id, offset, limit))
        case .albums:
            CatalogRecords(albums: Self.slice(library.albums.filter { filled.contains($0.id) }, by: \.id, offset, limit))
        case .artists: CatalogRecords(artists: Self.slice(library.artists, by: \.id, offset, limit))
        }
        return CatalogRecordsPage(
            records: offset == 0 ? records + misfiled : records,
            count: records.songs.count + records.albums.count + records.artists.count,
        )
    }

    func events(
        inLibrary id: String,
        after cursor: Int64,
        limit: Int,
        for account: CatalogAccount,
    ) async throws -> LibraryEventsPage {
        try await answer(.events(after: cursor, library: id), for: account)
        guard let library = libraries.first(where: { $0.id == id }) else { throw ServerError.notFound }
        guard cursor >= library.purged else { throw ServerError.operationConflict }
        if isEventsCursorStuck { return LibraryEventsPage(events: [], nextCursor: cursor, hasMore: true) }
        let later = library.events.dropFirst(Int(cursor) - library.purged)
        let page = later.prefix(min(limit, eventsPerPage))
        return LibraryEventsPage(
            events: Array(page),
            nextCursor: cursor + Int64(page.count),
            hasMore: later.count > page.count,
        )
    }

    func records(_ ids: CatalogRecordIDs, for account: CatalogAccount) async throws -> CatalogRecords {
        try await answer(.records(ids), for: account)
        guard [ids.songs, ids.albums, ids.artists].allSatisfy({ $0.count <= 500 }) else {
            throw ServerError.validation(message: nil)
        }
        let all = libraries.reduce(CatalogRecords()) {
            $0 + CatalogRecords(songs: $1.songs, albums: $1.albums, artists: $1.artists)
        }
        return all.named(in: ids) + intrusion
    }

    private func answer(_ request: Request, for account: CatalogAccount) async throws {
        try Task.checkCancellation()
        guard account == holder else { throw CancellationError() }
        requests.append(request)
        try await onRequest(request)
        // Le client ne rend pas une réponse arrivée sous un autre titulaire.
        guard account == holder else { throw CancellationError() }
    }

    private static func slice<Row>(_ rows: [Row], by id: (Row) -> String, _ offset: Int, _ limit: Int) -> [Row] {
        Array(rows.sorted { id($0) < id($1) }.dropFirst(offset).prefix(limit))
    }
}

/// Les lignes de la copie, pour ses suites.
nonisolated enum CatalogCopyFixture {

    static func song(
        _ id: String,
        in library: String = "lib",
        title: String? = nil,
        album: String? = nil,
        artist: String? = nil,
        guests: [String] = [],
        credits: [String] = [],
    ) -> CopiedSong {
        CopiedSong(
            song: RemoteSong(
                id: id,
                title: title ?? "Titre \(id)",
                artist: artist.map { "Nom \($0)" },
                artistId: artist,
                album: album.map { "Album \($0)" },
                albumId: album,
                year: 2024,
                trackNumber: 3,
                discNumber: 1,
                durationMs: 180_000,
                artworkHash: "abc",
            ),
            libraryID: library,
            artistIDs: [artist].compactMap(\.self) + guests,
            otherCreditIDs: credits,
            addedAtMs: 1_700_000_000_000,
            fullHash: "hash-\(id)",
        )
    }

    static func album(_ id: String, in library: String = "lib", artist: String? = nil) -> CopiedAlbum {
        CopiedAlbum(
            id: id,
            libraryID: library,
            title: "Album \(id)",
            artist: artist.map { "Nom \($0)" },
            artistId: artist,
            artistIDs: [artist].compactMap(\.self),
            year: 2024,
            releaseGroup: .ep,
            addedAtMs: 1_700_000_000_000,
            artworkHash: nil,
        )
    }

    static func artist(_ id: String, in library: String = "lib") -> CopiedArtist {
        CopiedArtist(id: id, libraryID: library, name: "Nom \(id)", artworkHash: "def")
    }
}

/// Un réseau que le test branche et débranche.
final class ManualNetworkLink: NetworkLinkWatch {

    private(set) var state: NetworkLinkState
    private(set) var isStarted = false
    private var onChange: ((NetworkLinkState) -> Void)?

    init(_ link: NetworkLink = .free) { state = NetworkLinkState(link: link) }

    func start(_ onChange: @escaping @MainActor (NetworkLinkState) -> Void) {
        isStarted = true
        self.onChange = onChange
        onChange(state)
    }

    func stop() {
        isStarted = false
        onChange = nil
    }

    /// Passe à `link` ; `another`, sur un autre réseau que le précédent.
    func change(to link: NetworkLink, another: Bool = true) {
        state.link = link
        if another { state.network += 1 }
        onChange?(state)
    }
}
