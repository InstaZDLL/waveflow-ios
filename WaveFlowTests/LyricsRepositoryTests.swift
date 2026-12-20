import Foundation
import Testing
@testable import WaveFlow

/// Le dépôt des paroles (P1 à P8) : d'où il les prend, ce qu'il garde et ce
/// qu'il redemande. Le serveur est le faux catalogue, qui refuse comme le
/// vrai ; les fichiers, des lectures injectées qui comptent leurs appels.
struct LyricsRepositoryTests {

    private static let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")
    private static let other = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "bea")

    /// Une lecture de fichier qui rend ce qu'on lui a dit et compte ce qu'on
    /// lui demande.
    private final class Reader {
        var answers: [URL: Lyrics] = [:]
        private(set) var reads: [URL] = []

        func read(_ url: URL) async -> Lyrics? {
            reads.append(url)
            return answers[url]
        }
    }

    private let embedded = Reader()
    private let sidecar = Reader()
    private let server = InMemoryCatalogSource(holder: LyricsRepositoryTests.account)

    private func repository() -> LyricsRepository {
        LyricsRepository(
            embedded: { [embedded] in await embedded.read($0) },
            sidecar: { [sidecar] in await sidecar.read($0) },
            server: server,
        )
    }

    private func local(_ id: String) -> QueueTrack {
        .local(SongFixture.song(id))
    }

    private func remote(_ id: String, account: CatalogAccount = LyricsRepositoryTests.account) -> QueueTrack {
        .remote(RemoteTrack(song: RemoteCatalogFixture.song(id), account: account))
    }

    // MARK: - Fichiers de l'appareil

    /// Des paroles embarquées, même simples, passent devant le `.lrc` voisin,
    /// qui n'est alors pas lu (P1).
    @Test func prefersEmbeddedLyricsAndSkipsTheSidecar() async {
        let track = local("a.mp3")
        embedded.answers[track.localSong!.url] = .plain(["Tag"])
        sidecar.answers[track.localSong!.url] = .synced([SyncedLine(start: 0, text: "Lrc")])

        #expect(await repository().lyrics(for: track) == .found(.plain(["Tag"])))
        #expect(sidecar.reads.isEmpty)
    }

    @Test func fallsBackToTheSidecar() async {
        let track = local("a.mp3")
        sidecar.answers[track.localSong!.url] = .plain(["Lrc"])

        #expect(await repository().lyrics(for: track) == .found(.plain(["Lrc"])))
        #expect(embedded.reads == [track.localSong!.url])
    }

    /// Aucun appel réseau pour un fichier, même une session ouverte (P5).
    @Test func neverAsksTheServerForADeviceFile() async {
        _ = await repository().lyrics(for: local("a.mp3"))

        #expect(server.calls.isEmpty)
    }

    /// L'absence se garde : revenir au morceau ne relit pas ses fichiers (P7).
    @Test func keepsWhatItDidNotFind() async {
        let repository = repository()
        let track = local("a.mp3")

        #expect(await repository.lyrics(for: track) == .absent)
        #expect(await repository.lyrics(for: track) == .absent)
        #expect(embedded.reads.count == 1)
        #expect(sidecar.reads.count == 1)
    }

    /// Une demande annulée ne rend rien, même gardé, et ne rajeunit pas le
    /// morceau : c'est toujours le plus ancien qui part (P7, P8).
    @Test func returnsNothingFromTheCacheWhenCancelled() async {
        let repository = repository()
        let oldest = local("0.mp3")
        for index in 0..<LyricsRepository.capacity {
            _ = await repository.lyrics(for: local("\(index).mp3"))
        }

        // Le main actor n'est pas rendu avant l'annulation : la tâche
        // commence annulée, comme une recherche qu'un autre morceau chasse.
        let cancelled = Task { await repository.lyrics(for: oldest) }
        cancelled.cancel()
        #expect(await cancelled.value == nil)

        _ = await repository.lyrics(for: local("de-plus.mp3"))
        _ = await repository.lyrics(for: oldest)
        #expect(embedded.reads.filter { $0 == oldest.localSong!.url }.count == 2)
    }

    // MARK: - Morceaux du serveur

    @Test func asksTheServerUnderTheQueueAccount() async {
        server.lyrics["s1"] = .plain(["Du serveur"])
        let repository = repository()

        #expect(await repository.lyrics(for: remote("s1")) == .found(.plain(["Du serveur"])))
        #expect(await repository.lyrics(for: remote("s1")) == .found(.plain(["Du serveur"])))
        #expect(server.calls == [.lyrics(trackID: "s1")])
        #expect(embedded.reads.isEmpty && sidecar.reads.isEmpty)
    }

    /// Le 404 dit l'absence, mais elle ne se garde pas (écart à P7) : le
    /// serveur peut trouver les paroles chez LRCLIB après coup, et la
    /// demande suivante les rend.
    @Test func asksAgainAfterAServerAbsence() async {
        let repository = repository()

        #expect(await repository.lyrics(for: remote("s1")) == .absent)
        server.lyrics["s1"] = .plain(["Trouvées depuis"])
        #expect(await repository.lyrics(for: remote("s1")) == .found(.plain(["Trouvées depuis"])))
        #expect(server.calls.count == 2)
    }

    /// Une panne n'est pas une absence — un `429` d'abord (P4) — et ne se
    /// garde pas : la demande suivante réessaie.
    @Test(arguments: [ServerError.rateLimited, .unavailable, .unauthorized, .redirected])
    func retriesAfterAFailure(failure: ServerError) async {
        let repository = repository()
        server.failure = failure

        #expect(await repository.lyrics(for: remote("s1")) == .unavailable)
        server.failure = nil
        server.lyrics["s1"] = .plain(["Enfin"])
        #expect(await repository.lyrics(for: remote("s1")) == .found(.plain(["Enfin"])))
        #expect(server.calls.count == 2)
    }

    /// Sous un autre compte que la connexion, rien ne part : pas
    /// maintenant, jamais « pas de paroles ».
    @Test func asksNothingForAnotherAccount() async {
        #expect(await repository().lyrics(for: remote("s1", account: Self.other)) == .unavailable)
        #expect(server.calls.isEmpty)
    }

    /// Le même identifiant sous un autre compte n'est pas le même morceau :
    /// ce qui a été trouvé sous l'un ne se rend pas sous l'autre.
    @Test func keepsResultsPerAccount() async {
        let repository = repository()
        server.lyrics["s1"] = .plain(["Pour ana"])
        #expect(await repository.lyrics(for: remote("s1")) == .found(.plain(["Pour ana"])))

        server.holder = Self.other
        server.lyrics["s1"] = .plain(["Pour bea"])

        #expect(await repository.lyrics(for: remote("s1", account: Self.other)) == .found(.plain(["Pour bea"])))
        #expect(server.calls.count == 2)
    }

    // MARK: - Mémoire

    /// Trente-deux morceaux gardés, le moins récemment demandé part le
    /// premier.
    @Test func keepsTheLast32Tracks() async {
        let repository = repository()
        for index in 0...LyricsRepository.capacity {
            _ = await repository.lyrics(for: local("\(index).mp3"))
        }
        // Le 0 est parti ; le 1 reste.
        _ = await repository.lyrics(for: local("1.mp3"))
        #expect(embedded.reads.count == LyricsRepository.capacity + 1)
        _ = await repository.lyrics(for: local("0.mp3"))
        #expect(embedded.reads.count == LyricsRepository.capacity + 2)
    }

    /// Redemander un morceau le rend récent : c'est un autre qui part.
    @Test func refreshesATrackThatIsAskedAgain() async {
        let repository = repository()
        for index in 0..<LyricsRepository.capacity {
            _ = await repository.lyrics(for: local("\(index).mp3"))
        }
        _ = await repository.lyrics(for: local("0.mp3"))
        _ = await repository.lyrics(for: local("nouveau.mp3"))

        _ = await repository.lyrics(for: local("0.mp3"))
        #expect(embedded.reads.count == LyricsRepository.capacity + 1)
        _ = await repository.lyrics(for: local("1.mp3"))
        #expect(embedded.reads.count == LyricsRepository.capacity + 2)
    }

    /// Une recherche abandonnée — le morceau a changé (P8) — ne rend rien et
    /// ne garde rien : elle ne dit pas qu'il n'y en a pas.
    @Test(.timeLimit(.minutes(1)))
    func keepsNothingFromAnAbandonedSearch() async {
        let repository = repository()
        server.lyrics["s1"] = .plain(["Du serveur"])
        server.hold()

        let search = Task { await repository.lyrics(for: remote("s1")) }
        await server.callReceived()
        search.cancel()

        #expect(await outcome(search) == .some(nil))
        server.releaseHeld()
        #expect(await repository.lyrics(for: remote("s1")) == .found(.plain(["Du serveur"])))
        #expect(server.calls.count == 2)
    }
}
