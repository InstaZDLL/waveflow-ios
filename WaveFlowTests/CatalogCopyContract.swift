import Foundation
import Testing
@testable import WaveFlow

/// Ce que toute base de la copie du catalogue tient, éprouvé sur les deux :
/// `InMemoryCatalogCopyRepositoryTests` au harnais, et
/// `SQLiteCatalogCopyRepositoryTests` sur un Mac. Le faux ne peut donc pas être
/// plus permissif que la vraie.
nonisolated enum CatalogCopyContract: CaseIterable, Sendable {

    typealias Fixture = CatalogCopyFixture

    static let account = "https://music.example.com#nayeon"
    static let other = "https://music.example.com#mina"

    case draftStaysHidden
    case publicationReplacesTheCopy
    case orphansLeave
    case absentsAreDetached
    case progressIsKept
    case abandonedSurveyLeavesNothing
    case leftLibraryGoes
    case erasureSparesTheOtherAccount
    case erasedLeaseCannotWrite
    case eventsApply
    case emptyAlbumWaitsForTheLastPage
    case missingIsWhatTheCopyLacks
    case staleCopyStaysShown
    case thousandsAreRemoved

    func check(_ repository: any CatalogCopyRepository) throws {
        switch self {
        case .draftStaysHidden: try Self.checkDraftStaysHidden(repository)
        case .publicationReplacesTheCopy: try Self.checkPublicationReplacesTheCopy(repository)
        case .orphansLeave: try Self.checkOrphansLeave(repository)
        case .absentsAreDetached: try Self.checkAbsentsAreDetached(repository)
        case .progressIsKept: try Self.checkProgressIsKept(repository)
        case .abandonedSurveyLeavesNothing: try Self.checkAbandonedSurveyLeavesNothing(repository)
        case .leftLibraryGoes: try Self.checkLeftLibraryGoes(repository)
        case .erasureSparesTheOtherAccount: try Self.checkErasureSparesTheOtherAccount(repository)
        case .erasedLeaseCannotWrite: try Self.checkErasedLeaseCannotWrite(repository)
        case .eventsApply: try Self.checkEventsApply(repository)
        case .emptyAlbumWaitsForTheLastPage: try Self.checkEmptyAlbumWaitsForTheLastPage(repository)
        case .missingIsWhatTheCopyLacks: try Self.checkMissingIsWhatTheCopyLacks(repository)
        case .staleCopyStaysShown: try Self.checkStaleCopyStaysShown(repository)
        case .thousandsAreRemoved: try Self.checkThousandsAreRemoved(repository)
        }
    }

    private static func checkDraftStaysHidden(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        var library = try begun(repository, lease)
        library.songs = .init(read: 1, isDone: true)

        try repository.writePage(sample, advancing: library, lease: lease)

        let copy = try repository.copy(of: account)
        #expect(copy.records == CatalogRecords())
        #expect(copy.libraries.map(\.copy) == [nil])
    }

    private static func checkPublicationReplacesTheCopy(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let first = try published(repository, lease, sample, head: 7)
        #expect(first.cursor == 7)
        #expect(first.draft == nil)
        #expect(try repository.copy(of: account).records == sample)

        let second = CatalogRecords(songs: [Fixture.song("s9")])
        let library = try repository.beginSurvey(of: first, head: 12, lease: lease)
        #expect(library.draft != first.copy)
        try repository.writePage(second, advancing: library, lease: lease)
        // Tant que le second n'est pas publié, le premier se montre.
        #expect(try repository.copy(of: account).records == sample)

        try repository.publish(library, lease: lease)

        let copy = try repository.copy(of: account)
        #expect(copy.records == second)
        #expect(copy.libraries.first?.cursor == 12)
    }

    private static func checkOrphansLeave(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let records = CatalogRecords(
            songs: [Fixture.song("s1", album: "al1", artist: "ar1", guests: ["ar2"], credits: ["compositeur"])],
            albums: [Fixture.album("al1", artist: "ar1"), Fixture.album("vide", artist: "seul")],
            artists: ["ar1", "ar2", "compositeur", "seul"].map { Fixture.artist($0) },
        )

        _ = try published(repository, lease, records, head: 1)

        let kept = try repository.copy(of: account).records
        #expect(kept.albums.map(\.id) == ["al1"])
        #expect(kept.artists.map(\.id) == ["ar1", "ar2", "compositeur"])
    }

    private static func checkAbsentsAreDetached(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let records = CatalogRecords(
            songs: [
                Fixture.song("s1", album: "parti", artist: "parti"),
                Fixture.song("s2", album: "al1", artist: "ar1"),
            ],
            albums: [Fixture.album("al1", artist: "parti")],
            artists: [Fixture.artist("ar1")],
        )

        _ = try published(repository, lease, records, head: 1)

        let kept = try repository.copy(of: account).records
        #expect(kept.songs.map(\.song.albumId) == [nil, "al1"])
        #expect(kept.songs.map(\.song.artistId) == [nil, "ar1"])
        // Leurs noms restent.
        #expect(kept.songs.first?.song.album == "Album parti")
        #expect(kept.songs.first?.song.artist == "Nom parti")
        #expect(kept.albums.map(\.artistId) == [nil])
    }

    private static func checkProgressIsKept(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        var library = try begun(repository, lease, head: 0)
        library.songs = .init(read: 500, isDone: false)
        library.albums = .init(read: 12, isDone: true)
        library.artists = .init(read: 3, isDone: false)

        try repository.writePage(CatalogRecords(), advancing: library, lease: lease)

        #expect(try repository.libraries(of: account) == [library])
        #expect(library.head == 0)
    }

    private static func checkAbandonedSurveyLeavesNothing(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let first = try published(repository, lease, sample, head: 7)
        let library = try repository.beginSurvey(of: first, head: 9, lease: lease)
        try repository.writePage(CatalogRecords(songs: [Fixture.song("s9")]), advancing: library, lease: lease)

        try repository.abandonSurvey(of: library, lease: lease)

        #expect(try repository.libraries(of: account) == [first])
        #expect(try repository.copy(of: account).records == sample)
    }

    private static func checkLeftLibraryGoes(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        try repository.align([remote("lib"), remote("zig")], lease: lease)
        for library in try repository.libraries(of: account) {
            let begun = try repository.beginSurvey(of: library, head: 1, lease: lease)
            let song = Fixture.song("s-\(library.id)", in: library.id)
            try repository.writePage(CatalogRecords(songs: [song]), advancing: begun, lease: lease)
            try repository.publish(begun, lease: lease)
        }

        try repository.align([RemoteLibrary(id: "zig", name: "Renommée", head: 4)], lease: lease)

        let copy = try repository.copy(of: account)
        #expect(copy.libraries.map(\.name) == ["Renommée"])
        // Son nom seul a changé : ni sa copie ni son curseur.
        #expect(copy.libraries.first?.cursor == 1)
        #expect(copy.records.songs.map(\.id) == ["s-zig"])
        #expect(copy.records.songs.map(\.libraryID) == ["zig"])
    }

    private static func checkErasureSparesTheOtherAccount(_ repository: any CatalogCopyRepository) throws {
        for name in [account, other] {
            let lease = repository.lease(for: name)
            _ = try published(repository, lease, CatalogRecords(songs: [Fixture.song("s-\(name)")]), head: 1)
        }

        try repository.erase(account)

        #expect(try repository.copy(of: account) == CatalogCopy())
        #expect(try repository.copy(of: other).records.songs.map(\.id) == ["s-\(other)"])
    }

    private static func checkErasedLeaseCannotWrite(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let library = try begun(repository, lease)

        try repository.erase(account)

        #expect(throws: CatalogCopyErased.self) {
            try repository.writePage(sample, advancing: library, lease: lease)
        }
        #expect(throws: CatalogCopyErased.self) { try repository.align([remote("lib")], lease: lease) }
        #expect(try repository.libraries(of: account).isEmpty)
        // Un droit neuf, lui, écrit : le compte s'est rouvert.
        try repository.align([remote("lib")], lease: repository.lease(for: account))
        #expect(try repository.libraries(of: account).map(\.id) == ["lib"])
    }

    private static func checkEventsApply(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        var library = try published(repository, lease, sample, head: 7)
        library.cursor = 11

        try repository.apply(
            CatalogRecords(songs: [Fixture.song("s1", title: "Retitré", album: "al1", artist: "ar1"), Fixture.song("s3")]),
            removing: CatalogRecordIDs(songs: ["s2"]),
            advancing: library,
            isLast: true,
            lease: lease,
        )

        let copy = try repository.copy(of: account)
        #expect(copy.records.songs.map(\.id) == ["s1", "s3"])
        #expect(copy.records.songs.first?.song.title == "Retitré")
        // `al2` n'avait que `s2`, et `ar2` que `al2`.
        #expect(copy.records.albums.map(\.id) == ["al1"])
        #expect(copy.records.artists.map(\.id) == ["ar1"])
        #expect(copy.libraries.map(\.cursor) == [11])
    }

    private static func checkEmptyAlbumWaitsForTheLastPage(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let library = try published(repository, lease, sample, head: 7)

        try repository.apply(
            CatalogRecords(),
            removing: CatalogRecordIDs(songs: ["s2"]),
            advancing: library,
            isLast: false,
            lease: lease,
        )
        #expect(try repository.copy(of: account).records.albums.map(\.id) == ["al1", "al2"])

        try repository.apply(CatalogRecords(), removing: CatalogRecordIDs(), advancing: library, isLast: true, lease: lease)
        #expect(try repository.copy(of: account).records.albums.map(\.id) == ["al1"])
    }

    private static func checkMissingIsWhatTheCopyLacks(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let library = try published(repository, lease, sample, head: 7)

        let missing = try repository.missing(
            CatalogRecordIDs(albums: ["al1", "al9"], artists: ["ar2", "ar9"]),
            in: library,
        )

        #expect(missing == CatalogRecordIDs(albums: ["al9"], artists: ["ar9"]))
    }

    private static func checkStaleCopyStaysShown(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let library = try published(repository, lease, sample, head: 7)

        try repository.markStale(library, lease: lease)

        let copy = try repository.copy(of: account)
        #expect(copy.libraries.map(\.needsSurvey) == [true])
        #expect(copy.records == sample)
    }

    private static func checkThousandsAreRemoved(_ repository: any CatalogCopyRepository) throws {
        let lease = repository.lease(for: account)
        let songs = (0..<1_200).map { Fixture.song("s\($0)") }
        let library = try published(repository, lease, CatalogRecords(songs: songs), head: 1)

        try repository.apply(
            CatalogRecords(),
            removing: CatalogRecordIDs(songs: Set(songs.map(\.id).dropFirst())),
            advancing: library,
            isLast: true,
            lease: lease,
        )

        #expect(try repository.copy(of: account).records.songs.map(\.id) == ["s0"])
    }

    // MARK: - Fixtures

    /// Deux titres, chacun son album et son artiste.
    static let sample = CatalogRecords(
        songs: [Fixture.song("s1", album: "al1", artist: "ar1"), Fixture.song("s2", album: "al2", artist: "ar2")],
        albums: [Fixture.album("al1", artist: "ar1"), Fixture.album("al2", artist: "ar2")],
        artists: [Fixture.artist("ar1"), Fixture.artist("ar2")],
    )

    static func remote(_ id: String) -> RemoteLibrary { RemoteLibrary(id: id, name: id, head: 1) }

    static func begun(
        _ repository: any CatalogCopyRepository,
        _ lease: CatalogCopyLease,
        head: Int64 = 1,
    ) throws -> CopiedLibrary {
        try repository.align([remote("lib")], lease: lease)
        let library = try #require(try repository.libraries(of: lease.account).first)
        return try repository.beginSurvey(of: library, head: head, lease: lease)
    }

    /// `records` relevées et montrées, et leur bibliothèque telle qu'elle se
    /// relit.
    static func published(
        _ repository: any CatalogCopyRepository,
        _ lease: CatalogCopyLease,
        _ records: CatalogRecords,
        head: Int64,
    ) throws -> CopiedLibrary {
        let library = try begun(repository, lease, head: head)
        try repository.writePage(records, advancing: library, lease: lease)
        try repository.publish(library, lease: lease)
        return try #require(try repository.libraries(of: lease.account).first)
    }
}
