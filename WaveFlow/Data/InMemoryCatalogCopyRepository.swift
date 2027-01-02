import Foundation

/// La copie du catalogue en mémoire : les tests du harnais et la galerie.
///
/// Les mêmes règles que `SQLiteCatalogCopyRepository`, tenues par la même
/// suite de tests (`CatalogCopyContract`).
///
/// `@unchecked Sendable` : tout son état ne se touche que sous `lock`.
nonisolated final class InMemoryCatalogCopyRepository: CatalogCopyRepository, @unchecked Sendable {

    private struct Rows {
        var songs: [String: CopiedSong] = [:]
        var albums: [String: CopiedAlbum] = [:]
        var artists: [String: CopiedArtist] = [:]
    }

    private let lock = NSLock()
    private var epochs: [String: Int] = [:]
    private var known: [CopiedLibrary] = []
    private var rows: [Int64: Rows] = [:]
    private var refusal: (any Error)?

    /// Posée, toute lecture et toute écriture la lèvent : une base que
    /// l'appareil refuse.
    var failure: (any Error)? {
        get { lock.withLock { refusal } }
        set { lock.withLock { refusal = newValue } }
    }

    /// Le nombre de relevés dont des lignes sont gardées, montrés ou non.
    var surveyCount: Int { lock.withLock { rows.count } }

    func lease(for account: String) -> CatalogCopyLease {
        lock.withLock { CatalogCopyLease(account: account, epoch: epochs[account, default: 0]) }
    }

    func libraries(of account: String) throws -> [CopiedLibrary] {
        try locked { sorted(account) }
    }

    func align(_ present: [RemoteLibrary], lease: CatalogCopyLease) throws {
        try writing(lease) {
            let ids = Set(present.map(\.id))
            for gone in sorted(lease.account) where !ids.contains(gone.id) {
                drop(gone.copy)
                drop(gone.draft)
                known.removeAll { $0.account == gone.account && $0.id == gone.id }
            }
            for library in present {
                if let index = index(lease.account, library.id) {
                    known[index].name = library.name
                } else {
                    known.append(CopiedLibrary(account: lease.account, id: library.id, name: library.name))
                }
            }
        }
    }

    func beginSurvey(of library: CopiedLibrary, head: Int64, lease: CatalogCopyLease) throws -> CopiedLibrary {
        try writing(lease) {
            drop(library.draft)
            var begun = library
            begun.clearDraft()
            begun.draft = (known.flatMap { [$0.copy, $0.draft] }.compactMap(\.self).max() ?? 0) + 1
            begun.head = head
            keep(begun)
            return begun
        }
    }

    func abandonSurvey(of library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) {
            drop(library.draft)
            var left = library
            left.clearDraft()
            keep(left)
        }
    }

    func writePage(_ records: CatalogRecords, advancing library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) {
            guard let draft = library.draft else { return }
            insert(records, under: draft)
            keep(library)
        }
    }

    func publish(_ library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) {
            guard let draft = library.draft else { return }
            detachAbsent(draft)
            removeOrphans(draft)
            drop(library.copy)
            keep(library.published)
        }
    }

    func markStale(_ library: CopiedLibrary, lease: CatalogCopyLease) throws {
        try writing(lease) {
            var stale = library
            stale.isStale = true
            keep(stale)
        }
    }

    func apply(
        _ records: CatalogRecords,
        removing removed: CatalogRecordIDs,
        advancing library: CopiedLibrary,
        isLast: Bool,
        lease: CatalogCopyLease,
    ) throws {
        try writing(lease) {
            guard let copy = library.copy else { return }
            insert(records, under: copy)
            for id in removed.songs { rows[copy]?.songs[id] = nil }
            for id in removed.albums { rows[copy]?.albums[id] = nil }
            for id in removed.artists { rows[copy]?.artists[id] = nil }
            detachAbsent(copy)
            if isLast { removeOrphans(copy) }
            keep(library)
        }
    }

    func missing(_ ids: CatalogRecordIDs, in library: CopiedLibrary) throws -> CatalogRecordIDs {
        try locked {
            let present = library.copy.flatMap { rows[$0] } ?? Rows()
            return CatalogRecordIDs(
                albums: ids.albums.filter { present.albums[$0] == nil },
                artists: ids.artists.filter { present.artists[$0] == nil },
            )
        }
    }

    func copy(of account: String) throws -> CatalogCopy {
        try locked {
            let libraries = sorted(account)
            let shown = libraries.compactMap(\.copy).compactMap { rows[$0] }
            return CatalogCopy(
                libraries: libraries,
                records: CatalogRecords(
                    songs: shown.flatMap { $0.songs.values.sorted { $0.id < $1.id } },
                    albums: shown.flatMap { $0.albums.values.sorted { $0.id < $1.id } },
                    artists: shown.flatMap { $0.artists.values.sorted { $0.id < $1.id } },
                ),
            )
        }
    }

    func erase(_ account: String) throws {
        lock.withLock { epochs[account, default: 0] += 1 }
        try locked {
            for library in sorted(account) {
                drop(library.copy)
                drop(library.draft)
            }
            known.removeAll { $0.account == account }
        }
    }

    // MARK: - Sous le verrou

    private func locked<Result>(_ work: () throws -> Result) throws -> Result {
        try lock.withLock {
            if let refusal { throw refusal }
            return try work()
        }
    }

    private func writing<Result>(_ lease: CatalogCopyLease, _ work: () throws -> Result) throws -> Result {
        try locked {
            guard epochs[lease.account, default: 0] == lease.epoch else { throw CatalogCopyErased() }
            return try work()
        }
    }

    private func sorted(_ account: String) -> [CopiedLibrary] {
        known.filter { $0.account == account }.sorted { $0.id < $1.id }
    }

    private func index(_ account: String, _ id: String) -> Int? {
        known.firstIndex { $0.account == account && $0.id == id }
    }

    private func keep(_ library: CopiedLibrary) {
        if let index = index(library.account, library.id) {
            known[index] = library
        } else {
            known.append(library)
        }
    }

    private func drop(_ survey: Int64?) {
        if let survey { rows[survey] = nil }
    }

    private func insert(_ records: CatalogRecords, under survey: Int64) {
        var kept = rows[survey] ?? Rows()
        for song in records.songs { kept.songs[song.id] = song }
        for album in records.albums { kept.albums[album.id] = album }
        for artist in records.artists { kept.artists[artist.id] = artist }
        rows[survey] = kept
    }

    private func detachAbsent(_ survey: Int64) {
        guard var kept = rows[survey] else { return }
        kept.songs = kept.songs.mapValues { $0.detached(from: kept.albums, kept.artists) }
        kept.albums = kept.albums.mapValues { $0.detached(from: kept.artists) }
        rows[survey] = kept
    }

    private func removeOrphans(_ survey: Int64) {
        guard var kept = rows[survey] else { return }
        let filled = Set(kept.songs.values.compactMap(\.song.albumId))
        kept.albums = kept.albums.filter { filled.contains($0.key) }
        let cited = CatalogRecords(songs: Array(kept.songs.values), albums: Array(kept.albums.values)).cited
        kept.artists = kept.artists.filter { cited.artists.contains($0.key) }
        rows[survey] = kept
    }
}

private nonisolated extension CopiedSong {

    /// Le même, sans lien vers un album ou un artiste absent ; leurs noms
    /// restent (C4).
    func detached(from albums: [String: CopiedAlbum], _ artists: [String: CopiedArtist]) -> CopiedSong {
        let detached = RemoteSong(
            id: song.id,
            title: song.title,
            artist: song.artist,
            artistId: song.artistId.flatMap { artists[$0] == nil ? nil : $0 },
            album: song.album,
            albumId: song.albumId.flatMap { albums[$0] == nil ? nil : $0 },
            year: song.year,
            trackNumber: song.trackNumber,
            discNumber: song.discNumber,
            durationMs: song.durationMs,
            artworkHash: song.artworkHash,
        )
        return CopiedSong(
            song: detached,
            libraryID: libraryID,
            artistIDs: artistIDs,
            otherCreditIDs: otherCreditIDs,
            addedAtMs: addedAtMs,
            fullHash: fullHash,
        )
    }
}

private nonisolated extension CopiedAlbum {

    func detached(from artists: [String: CopiedArtist]) -> CopiedAlbum {
        CopiedAlbum(
            id: id,
            libraryID: libraryID,
            title: title,
            artist: artist,
            artistId: artistId.flatMap { artists[$0] == nil ? nil : $0 },
            artistIDs: artistIDs,
            year: year,
            releaseGroup: releaseGroup,
            addedAtMs: addedAtMs,
            artworkHash: artworkHash,
        )
    }
}
