import Foundation
import Testing
@testable import WaveFlow

/// Les signets au fil de la lecture (D29), sans lecteur : ce que
/// `PlaybackController` en demande quand une piste commence, est laissée,
/// finie ou arrêtée, sur un store en mémoire.
struct PlayerBookmarksTests {

    private typealias Fixture = RemoteCatalogFixture

    private let ana = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "ana")
    private let bea = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "bea")

    private let longID = "6f1c1d2e-0000-4000-8000-000000000001"
    private let otherLongID = "6f1c1d2e-0000-4000-8000-000000000002"
    private let shortID = "6f1c1d2e-0000-4000-8000-000000000003"

    /// Une heure et demie, comme un mix.
    private let longMs = 5_400_000

    private static let neverEnding: (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(1_000_000))
    }

    private func makeStore(
        _ source: InMemoryPersonalDataSource? = nil,
        _ repository: InMemoryPersonalDataRepository? = nil,
    ) -> PersonalDataStore {
        let store = PersonalDataStore(
            source: source ?? InMemoryPersonalDataSource(holder: ana),
            repository: repository ?? InMemoryPersonalDataRepository(),
            retryPause: Self.neverEnding,
        )
        store.update(account: ana)
        return store
    }

    private func settle(_ store: PersonalDataStore) async {
        while store.refreshTask != nil || store.flushTask != nil {
            await store.refreshTask?.value
            await store.flushTask?.value
        }
    }

    private func remote(_ id: String, durationMs: Int? = nil, under account: CatalogAccount? = nil) -> QueueTrack {
        .remote(RemoteTrack(song: Fixture.song(id, durationMs: durationMs ?? longMs), account: account ?? ana))
    }

    private func local() -> Song {
        Song(
            id: "Musique/mix.m4a", url: URL(fileURLWithPath: "/nulle-part/mix.m4a"), title: "Mix", artist: nil,
            artistId: "artist:", album: nil, albumId: "album:|", collectionArtist: nil, duration: 5_400,
            artworkURL: nil, addedAt: nil,
        )
    }

    // MARK: - La reprise

    /// Le signet du serveur, relevé : la piste longue qui commence y reprend,
    /// sous le compte et l'époque de son début.
    @Test func longTrackResumesAtItsBookmark() async {
        let source = InMemoryPersonalDataSource(holder: ana)
        source.setBookmark(trackID: longID, positionMs: 5_025_000, by: ana)
        let store = makeStore(source)
        await settle(store)
        let bookmarks = PlayerBookmarks(store: store)

        let resume = bookmarks.trackStarted(remote(longID), at: 0)

        #expect(resume == BookmarkResume(
            reading: bookmarks.reading,
            trackID: longID,
            account: ana,
            epoch: store.epoch(of: ana),
            positionMs: 5_025_000,
        ))
        #expect(resume?.message == "Repris à 1:23:45")
        #expect(resume?.position == 5_025)
    }

    @Test func noResumeOutsideTheThresholds() {
        let store = makeStore()
        let bookmarks = PlayerBookmarks(store: store)
        store.setBookmark(trackID: shortID, at: .seconds(120), as: ana, epoch: 0)
        store.setBookmark(trackID: longID, at: .seconds(10), as: ana, epoch: 0)

        // Une piste courte, un signet trop près du début, une piste déjà en
        // route.
        #expect(bookmarks.trackStarted(remote(shortID, durationMs: 599_999), at: 0) == nil)
        #expect(bookmarks.trackStarted(remote(longID), at: 0) == nil)
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        #expect(bookmarks.trackStarted(remote(longID), at: 5.001) == nil)
        #expect(bookmarks.trackStarted(remote(longID), at: 5)?.positionMs == 600_000)
    }

    /// La reprise lit les signets du compte de la piste, et seulement quand
    /// il est ouvert : une piste d'un autre compte ne reprend pas.
    @Test func resumeReadsOnlyTheOpenAccount() {
        let store = makeStore()
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)

        #expect(bookmarks.trackStarted(remote(longID, under: bea), at: 0) == nil)
    }

    /// Une piste de l'appareil n'a jamais de signet : ni reprise, ni
    /// écriture — pas même pour la piste du serveur qu'elle remplace, déjà
    /// laissée.
    @Test func deviceTrackHasNoBookmark() async {
        let repository = InMemoryPersonalDataRepository()
        let store = makeStore(nil, repository)
        await settle(store)
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)

        #expect(bookmarks.trackStarted(.local(local()), at: 0) == nil)
        bookmarks.trackLeft(at: 2_000)
        bookmarks.trackFinished()
        bookmarks.stopped(at: 2_000)

        #expect(repository.stored(ana.storageKey)?.writes.items.isEmpty != false)
    }

    // MARK: - L'écriture

    @Test func pauseOrLeavingWritesTheReachedPositionFromThirtySecondsIn() {
        let store = makeStore()
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)

        bookmarks.trackLeft(at: 29.9)
        #expect(store.bookmark(trackID: longID, under: ana) == nil)

        bookmarks.trackLeft(at: 1_234.5678)
        #expect(store.bookmark(trackID: longID, under: ana)?.positionMs == 1_234_567)
    }

    /// À 60 s de la fin ou moins, ou au terme de la piste, son signet
    /// s'efface.
    @Test func nearTheEndOrFinishedRemovesTheBookmark() {
        let store = makeStore()
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)
        bookmarks.trackLeft(at: 600)

        bookmarks.trackLeft(at: TimeInterval(longMs - 60_000) / 1000)
        #expect(store.bookmark(trackID: longID, under: ana) == nil)

        bookmarks.trackLeft(at: 600)
        bookmarks.trackFinished()
        #expect(store.bookmark(trackID: longID, under: ana) == nil)
    }

    /// Finie, la piste ne réécrit pas son signet quand on la laisse — le
    /// morceau suivant qui se charge, la pause de la fin de file — : la
    /// position du lecteur est celle de son dernier tic. Relancée, ses
    /// pauses écrivent de nouveau.
    @Test func finishedTrackIsNotRewrittenUntilPlaybackResumes() {
        let store = makeStore()
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)

        bookmarks.trackFinished()
        bookmarks.trackLeft(at: 600)
        #expect(store.bookmark(trackID: longID, under: ana) == nil)

        bookmarks.playbackResumed()
        bookmarks.trackLeft(at: 900)
        #expect(store.bookmark(trackID: longID, under: ana)?.positionMs == 900_000)
    }

    /// Une piste courte n'écrit ni n'efface rien, même à son terme : le
    /// signet qu'un autre appareil aurait posé reste.
    @Test func shortTrackWritesNothing() {
        let store = makeStore()
        store.setBookmark(trackID: shortID, at: .seconds(100), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(shortID, durationMs: 300_000), at: 0)

        bookmarks.trackLeft(at: 200)
        bookmarks.trackFinished()

        #expect(store.bookmark(trackID: shortID, under: ana)?.positionMs == 100_000)
    }

    /// La piste quittée pour elle-même reprend à ce qu'elle vient d'écrire :
    /// l'écriture en file est déjà dans la vue (D16). Finie, puis répétée,
    /// elle repart du début.
    @Test func restartedTrackReadsTheWriteJustMade() {
        let store = makeStore()
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)

        bookmarks.trackLeft(at: 2_400)
        #expect(bookmarks.trackStarted(remote(longID), at: 0)?.positionMs == 2_400_000)

        bookmarks.trackFinished()
        #expect(bookmarks.trackStarted(remote(longID), at: 0) == nil)
    }

    /// D8 bis : les données du compte effacées pendant la lecture, rien ne
    /// se recrée — ni signet, ni effacement en file.
    @Test func writesFromBeforeAnErasureAreRefused() {
        let repository = InMemoryPersonalDataRepository()
        let store = makeStore(nil, repository)
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)

        let openings = store.openings(of: ana)
        store.update(account: nil)
        #expect(store.eraseData(of: ana, openings: openings) == .erased)
        bookmarks.trackLeft(at: 600)
        bookmarks.trackFinished()
        bookmarks.stopped(at: 900)

        #expect(repository.stored(ana.storageKey) == nil)
    }

    /// Une file orpheline — son compte quitté pour un autre — écrit encore,
    /// sous le compte et l'époque du début de sa piste, comme Android (N3) :
    /// l'écriture attend que ce compte revienne (D18), et rien ne part sous
    /// l'autre.
    @Test func orphanedQueueStillWritesUnderItsOwnAccount() async {
        let source = InMemoryPersonalDataSource(holder: ana)
        let store = makeStore(source)
        await settle(store)
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)

        store.update(account: bea)
        bookmarks.stopped(at: 1_800)
        #expect(store.bookmark(trackID: longID, under: bea) == nil)

        store.update(account: ana)
        #expect(store.bookmark(trackID: longID, under: ana)?.positionMs == 1_800_000)
    }

    // MARK: - « Depuis le début »

    /// Elle ne vaut que pour la lecture reprise : le même titre relancé, une
    /// autre piste ou l'arrêt en commencent une autre.
    @Test func fromTheStartOnlyForTheResumedReading() {
        let store = makeStore()
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)

        let first = bookmarks.trackStarted(remote(longID), at: 0)
        #expect(first.map(bookmarks.isCurrent) == true)

        let again = bookmarks.trackStarted(remote(longID), at: 0)
        #expect(first.map(bookmarks.isCurrent) == false)
        #expect(first.map(bookmarks.removeBookmark) == false)
        #expect(store.bookmark(trackID: longID, under: ana)?.positionMs == 600_000)

        _ = bookmarks.trackStarted(remote(otherLongID), at: 0)
        #expect(again.map(bookmarks.isCurrent) == false)

        let third = bookmarks.trackStarted(remote(longID), at: 0)
        bookmarks.stopped(at: 0)
        #expect(third.map(bookmarks.isCurrent) == false)
    }

    @Test func fromTheStartRemovesTheBookmarkOfTheResumedReading() throws {
        let store = makeStore()
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)
        let resume = try #require(bookmarks.trackStarted(remote(longID), at: 0))

        #expect(bookmarks.removeBookmark(of: resume))
        #expect(store.bookmark(trackID: longID, under: ana) == nil)
    }

    /// Une répétition part du début, même si la base a refusé d'effacer le
    /// signet à la fin : la piste est écoutée. La lecture suivante de la
    /// même piste, elle, reprend.
    @Test func repeatAfterARefusedRemovalStartsFromTheBeginning() {
        let repository = InMemoryPersonalDataRepository()
        let store = makeStore(nil, repository)
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)
        #expect(bookmarks.trackStarted(remote(longID), at: 0) != nil)

        repository.keepsWrites = false
        bookmarks.trackFinished()
        #expect(store.bookmark(trackID: longID, under: ana)?.positionMs == 600_000)

        #expect(bookmarks.trackStarted(remote(longID), at: 0, afterNaturalEnd: true) == nil)
        #expect(bookmarks.trackStarted(remote(longID), at: 0, afterNaturalEnd: true) != nil)
    }

    /// Un lancement explicite juste après le terme — sans répétition — reprend
    /// au signet que la base n'a pas effacé, comme sur Android : seule la
    /// répétition part du début.
    @Test func explicitLaunchAfterTheEndResumesAtTheBookmarkLeft() {
        let repository = InMemoryPersonalDataRepository()
        let store = makeStore(nil, repository)
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)
        repository.keepsWrites = false
        bookmarks.trackFinished()

        #expect(bookmarks.trackStarted(remote(longID), at: 0)?.positionMs == 600_000)
    }

    /// La base refuse l'effacement : l'écran le dit, avec « Réessayer ».
    /// Le terme dit si la base a pris l'effacement : le lecteur retire sur
    /// cette seule réponse l'échec de « Depuis le début » encore affiché.
    @Test func finishedReportsWhetherTheRemovalWasTaken() {
        let repository = InMemoryPersonalDataRepository()
        let store = makeStore(nil, repository)
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)
        _ = bookmarks.trackStarted(remote(longID), at: 0)
        repository.keepsWrites = false
        #expect(bookmarks.trackFinished() == false)

        _ = bookmarks.trackStarted(remote(longID), at: 0)
        repository.keepsWrites = true
        #expect(bookmarks.trackFinished() == true)
        #expect(store.bookmark(trackID: longID, under: ana) == nil)
    }

    @Test func refusedRemovalIsReported() throws {
        let repository = InMemoryPersonalDataRepository()
        let store = makeStore(nil, repository)
        store.setBookmark(trackID: longID, at: .seconds(600), as: ana, epoch: 0)
        let bookmarks = PlayerBookmarks(store: store)
        let resume = try #require(bookmarks.trackStarted(remote(longID), at: 0))

        repository.keepsWrites = false
        #expect(!bookmarks.removeBookmark(of: resume))
        repository.keepsWrites = true
        #expect(bookmarks.removeBookmark(of: resume))
    }
}
