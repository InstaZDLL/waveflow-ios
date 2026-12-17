import Foundation
import Testing
@testable import WaveFlow

/// La file des écoutes à envoyer et le moment du signal « en cours
/// d'écoute », sans stockage ni réseau.
struct ScrobbleQueueTests {

    private static let ana = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")
    private static let bea = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "bea")
    private static let trackID = "11111111-2222-4333-8444-555555555555"

    private func scrobble(_ account: CatalogAccount = Self.ana, at seconds: TimeInterval = 0) -> PendingScrobble {
        PendingScrobble(account: account, trackID: Self.trackID, playedAt: Date(timeIntervalSince1970: seconds))
    }

    // MARK: - La file

    /// N7 : au-delà de mille, la plus ancienne sort, quel que soit son compte.
    @Test func keepsTheThousandMostRecent() {
        var queue = ScrobbleQueue()
        let oldest = scrobble(Self.bea, at: 0)
        queue.enqueue(oldest)
        for second in 1..<ScrobbleQueue.capacity { queue.enqueue(scrobble(at: TimeInterval(second))) }
        #expect(queue.scrobbles.count == 1_000)
        #expect(queue.scrobbles.first == oldest)

        queue.enqueue(scrobble(at: 5_000))

        #expect(queue.scrobbles.count == 1_000)
        #expect(!queue.scrobbles.contains(oldest))
        #expect(queue.scrobbles.last?.playedAtMs == 5_000_000)
    }

    /// N3, N10 : la plus ancienne du compte, jamais celle d'un autre.
    @Test func nextIsTheOldestOfTheAccount() {
        let first = scrobble(Self.bea, at: 1)
        let second = scrobble(Self.ana, at: 2)
        let third = scrobble(Self.ana, at: 3)
        let queue = ScrobbleQueue([first, second, third])

        #expect(queue.next(for: Self.ana) == second)
        #expect(queue.next(for: Self.bea) == first)
        #expect(queue.next(for: CatalogAccount(server: Self.ana.server, username: "cleo")) == nil)
    }

    /// N9 : le dixième essai compté abandonne l'écoute, pas le neuvième.
    @Test func abandonsAtTheTenthCountedFailure() {
        let pending = scrobble()
        var queue = ScrobbleQueue([pending])

        for _ in 1..<ScrobbleQueue.maxFailures {
            let abandoned = queue.countFailure(pending.operationID)
            #expect(!abandoned)
        }
        #expect(queue.scrobbles.first?.failures == 9)

        let abandoned = queue.countFailure(pending.operationID)
        #expect(abandoned)
        #expect(queue.scrobbles.isEmpty)
    }

    /// N6 : l'identifiant d'opération ne change pas d'un essai à l'autre.
    @Test func keepsTheOperationAcrossFailures() {
        let pending = scrobble()
        var queue = ScrobbleQueue([pending])

        queue.countFailure(pending.operationID)

        #expect(queue.next(for: Self.ana)?.operationID == pending.operationID)
    }

    /// La date en millisecondes, l'unité de `played_at`.
    @Test func datesInMilliseconds() {
        #expect(scrobble(at: 1_700_000_000.123_4).playedAtMs == 1_700_000_000_123)
    }

    /// N2 : un identifiant qui n'est pas un UUID ne part jamais.
    @Test(arguments: ["joga.m4a", "", "11111111-2222-4333-8444", "../albums"])
    func refusesAnIdentifierThatIsNotAUUID(id: String) {
        #expect(!PendingScrobble.acceptsTrackID(id))
    }

    @Test func acceptsAServerIdentifier() {
        #expect(PendingScrobble.acceptsTrackID(Self.trackID))
    }

    /// La file relue d'un disque garde tout, essais compris.
    @Test func survivesAnEncodingRoundTrip() throws {
        var pending = ScrobbleQueue([scrobble()])
        pending.countFailure(pending.scrobbles[0].operationID)

        let data = try JSONEncoder().encode(pending.scrobbles)
        let read = try JSONDecoder().decode([PendingScrobble].self, from: data)

        #expect(read == pending.scrobbles)
        #expect(read.first?.account == Self.ana)
    }

    // MARK: - En cours d'écoute

    /// [NowPlayingCue.playing()], hors de `#expect`, qui n'accepte pas un
    /// appel qui modifie sa valeur.
    private static func next(_ cue: inout NowPlayingCue) -> String? {
        cue.playing()?.song.id
    }

    private static let remote = QueueTrack.remote(RemoteTrack(
        song: RemoteCatalogFixture.song(trackID),
        account: ana,
    ))

    /// N14 : au début du son, pas au chargement ; une fois par début.
    @Test func cuesATrackOnceItsSoundStarts() {
        var cue = NowPlayingCue()

        cue.trackStarted(Self.remote)

        #expect(Self.next(&cue) == Self.trackID)
        #expect(Self.next(&cue) == nil)
    }

    /// Un tampon vide en pleine lecture n'est pas une pause : le son qui
    /// revient ne renvoie rien.
    @Test func doesNotCueAgainAfterAStall() {
        var cue = NowPlayingCue()
        cue.trackStarted(Self.remote)
        _ = cue.playing()

        #expect(Self.next(&cue) == nil)
    }

    /// N17 remplacée : la pause n'envoie rien, la reprise renvoie.
    @Test func cuesAgainOnResumeButNotOnPause() {
        var cue = NowPlayingCue()
        cue.trackStarted(Self.remote)
        _ = cue.playing()

        cue.paused()
        cue.paused()

        #expect(Self.next(&cue) == Self.trackID)
        #expect(Self.next(&cue) == nil)
    }

    /// Un retour en arrière arme le signal suivant, une seule fois.
    @Test func cuesAgainAfterARewind() {
        var cue = NowPlayingCue()
        cue.trackStarted(Self.remote)
        _ = cue.playing()

        cue.rewound()

        #expect(Self.next(&cue) == Self.trackID)
        #expect(Self.next(&cue) == nil)
    }

    /// Une répétition est une nouvelle occurrence, et un nouveau signal.
    @Test func cuesARepeatAsANewStart() {
        var cue = NowPlayingCue()
        cue.trackStarted(Self.remote)
        _ = cue.playing()

        cue.trackStarted(Self.remote)

        #expect(Self.next(&cue) != nil)
    }

    /// N14 : une piste posée pendant la pause part à la reprise.
    @Test func cuesATrackLoadedWhilePausedWhenItPlays() {
        var cue = NowPlayingCue()
        cue.trackStarted(Self.remote)
        cue.paused()

        #expect(Self.next(&cue) != nil)
    }

    /// N2 : un fichier de l'appareil ne part jamais, ni rien sans morceau —
    /// même après une pause.
    @Test func neverCuesALocalFileNorNothing() {
        var cue = NowPlayingCue()
        cue.trackStarted(.local(SongFixture.song("joga.m4a")))
        cue.paused()
        #expect(Self.next(&cue) == nil)

        cue.trackStarted(Self.remote)
        cue.trackStarted(nil)
        cue.paused()
        #expect(Self.next(&cue) == nil)
    }
}

/// Le fichier de la file : relu tel qu'écrit, absent comme vide, illisible
/// mis de côté plutôt qu'écrasé.
struct ScrobbleFileTests {

    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "ScrobbleFileTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private var url: URL { folder.appending(path: "Scrobbles").appending(path: "PendingScrobbles.json") }

    private func scrobble() -> PendingScrobble {
        PendingScrobble(
            account: CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana"),
            trackID: "11111111-2222-4333-8444-555555555555",
            playedAt: Date(timeIntervalSince1970: 1_700_000_000),
        )
    }

    @Test func readsNothingBeforeTheFirstWrite() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try ScrobbleFile(url: url).load().isEmpty)
    }

    @Test func readsBackWhatItWrote() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let written = [scrobble(), scrobble()]

        try ScrobbleFile(url: url).save(written)

        #expect(try ScrobbleFile(url: url).load() == written)
    }

    /// Un dossier qui ne s'ouvre pas n'est pas une file vide : la lecture
    /// lève, et le store n'écrira rien par-dessus (`fileExists` y répond
    /// « absent », faute de pouvoir savoir).
    @Test func refusesAFolderItCannotOpen() throws {
        let parent = url.deletingLastPathComponent()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path(percentEncoded: false))
            try? FileManager.default.removeItem(at: folder)
        }
        try ScrobbleFile(url: url).save([scrobble()])
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path(percentEncoded: false))

        #expect(throws: (any Error).self) { try ScrobbleFile(url: url).load() }
    }

    /// Un fichier qui ne se décode plus est mis de côté, jamais écrasé : la
    /// file repart vide, et les écoutes suivantes entrent de nouveau.
    @Test func setsAnUnreadableFileAside() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let garbage = Data("pas du JSON".utf8)
        try garbage.write(to: url)

        #expect(try ScrobbleFile(url: url).load().isEmpty)

        #expect(try setAside() == [garbage])
        try ScrobbleFile(url: url).save([scrobble()])
        #expect(try ScrobbleFile(url: url).load().count == 1)
    }

    /// Deux files illisibles l'une après l'autre : chacune garde sa copie, la
    /// seconde n'écrase pas la première.
    @Test func keepsEveryUnreadableFileSetAside() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let first = Data("pas du JSON".utf8)
        let second = Data("toujours pas".utf8)

        try first.write(to: url)
        #expect(try ScrobbleFile(url: url).load().isEmpty)
        try second.write(to: url)
        #expect(try ScrobbleFile(url: url).load().isEmpty)

        #expect(try Set(setAside()) == [first, second])
    }

    /// Un déplacement qui échoue ne supprime rien : ni la copie mise de côté
    /// d'avant, ni le fichier, et la lecture lève.
    @Test func losesNothingWhenSettingAsideFails() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let first = Data("pas du JSON".utf8)
        let second = Data("toujours pas".utf8)
        try first.write(to: url)
        #expect(try ScrobbleFile(url: url).load().isEmpty)
        try second.write(to: url)
        let refusing = ScrobbleFile(url: url, move: { _, _ in throw CocoaError(.fileWriteNoPermission) })

        #expect(throws: CocoaError.self) { try refusing.load() }

        #expect(try setAside() == [first])
        #expect(try Data(contentsOf: url) == second)
    }

    /// Le contenu des copies mises de côté, à côté de la file.
    private func setAside() throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("PendingScrobbles.unreadable-") }
            .map { try Data(contentsOf: $0) }
    }
}
