import Foundation
import Testing
@testable import WaveFlow

/// Un serveur dont la lecture d'une playlist, ou l'instantané, met du temps à
/// revenir : la réponse est celle du moment où il l'a faite.
private final class LatePlaylistSource: PersonalDataSource {

    private let server: InMemoryPersonalDataSource
    var holdsAnswers = false
    private var held: CheckedContinuation<Void, Never>?
    private var waiter: CheckedContinuation<Void, Never>?

    init(_ server: InMemoryPersonalDataSource) { self.server = server }

    func playlist(id: String, for account: CatalogAccount) async throws -> ServerPlaylistDetail {
        let answer = try await server.playlist(id: id, for: account)
        await holdIfAsked()
        return answer
    }

    private func holdIfAsked() async {
        guard holdsAnswers else { return }
        await withCheckedContinuation {
            held = $0
            waiter?.resume()
            waiter = nil
        }
    }

    /// Attend qu'une réponse soit retenue.
    func answerHeld() async {
        if held == nil { await withCheckedContinuation { waiter = $0 } }
    }

    func release() {
        holdsAnswers = false
        held?.resume()
        held = nil
    }

    func snapshot(for account: CatalogAccount) async throws -> SyncSnapshot {
        let answer = try await server.snapshot(for: account)
        await holdIfAsked()
        return answer
    }

    func changes(after cursor: Int64, limit: Int, for account: CatalogAccount) async throws -> SyncChangesPage {
        try await server.changes(after: cursor, limit: limit, for: account)
    }

    func acknowledge(cursor: Int64, for account: CatalogAccount, beforeSending: () -> Bool) async throws {
        try await server.acknowledge(cursor: cursor, for: account, beforeSending: beforeSending)
    }

    func playQueueRevision(for account: CatalogAccount) async throws -> Int64? {
        try await server.playQueueRevision(for: account)
    }

    func deliver(
        _ write: PersonalWrite,
        operationID: UUID,
        for account: CatalogAccount,
        beforeSending: () -> Bool,
    ) async throws -> WriteDelivery {
        try await server.deliver(write, operationID: operationID, for: account, beforeSending: beforeSending)
    }
}

/// Modifier une playlist du serveur par le store (PL8 à PL16 d'Android) :
/// l'écran change aussitôt, la file remet, la relève ramène, et aucun geste ne
/// touche un autre titre que celui que l'écran montrait.
@MainActor
struct ServerPlaylistEditingTests {

    private let first = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let second = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private let summer = "6f1c1d2e-0000-4000-8000-0000000000a1"
    private let winter = "6f1c1d2e-0000-4000-8000-0000000000a2"

    private let a = RemoteCatalogFixture.song("6f1c1d2e-0000-4000-8000-00000000000a", title: "A")
    private let b = RemoteCatalogFixture.song("6f1c1d2e-0000-4000-8000-00000000000b", title: "B")
    private let c = RemoteCatalogFixture.song("6f1c1d2e-0000-4000-8000-00000000000c", title: "C")

    private func store(
        _ source: InMemoryPersonalDataSource,
        _ repository: InMemoryPersonalDataRepository? = nil,
    ) -> PersonalDataStore {
        PersonalDataStore(source: source, repository: repository ?? InMemoryPersonalDataRepository(), retryPause: { _ in
            try await Task.sleep(for: .seconds(1_000_000))
        })
    }

    private func settle(_ store: PersonalDataStore) async {
        while store.refreshTask != nil || store.flushTask != nil {
            await store.refreshTask?.value
            await store.flushTask?.value
        }
    }

    /// Un compte synchronisé, dont « Été » tient `songs`.
    private func opened(
        _ songs: [RemoteSong],
        _ source: InMemoryPersonalDataSource,
        _ repository: InMemoryPersonalDataRepository? = nil,
    ) async -> PersonalDataStore {
        source.setPlaylist(id: summer, name: "Été", songs: songs, by: first)
        let store = store(source, repository)
        store.update(account: first)
        await settle(store)
        return store
    }

    private func titles(_ store: PersonalDataStore, _ id: String? = nil) throws -> [String]? {
        try store.songs(ofPlaylist: id ?? summer, under: first)?.map(\.title)
    }

    /// Ce que le serveur montre, sans passer par le store.
    private func served(_ source: InMemoryPersonalDataSource, _ id: String? = nil) async throws -> [String] {
        try await source.playlist(id: id ?? summer, for: first).songs.map(\.title)
    }

    private func pending(_ repository: InMemoryPersonalDataRepository) -> Int? {
        repository.stored(first.storageKey)?.writes.items.count
    }

    // MARK: - Les gestes

    /// PL12, PL13 : chaque geste se voit avant d'être parti, sur la liste que
    /// le précédent a laissée ; remis et relus, ils sont ce que montre le
    /// serveur, et la file est vide.
    @Test func editsShowAtOnceAndReachTheServer() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a, b], source, repository)
        let revision = store.playlistSongsRevision

        #expect(store.addSong(c, toPlaylist: summer, as: first) == .accepted)
        #expect(store.moveSong(from: 2, to: 0, expecting: c.id, inPlaylist: summer, as: first) == .accepted)
        #expect(store.removeSong(at: 1, expecting: a.id, fromPlaylist: summer, as: first) == .accepted)
        #expect(store.renamePlaylist(summer, to: " Plage ", as: first) == .accepted)
        #expect(try titles(store) == ["C", "B"])
        #expect(store.state.view?.playlists?.map(\.name) == ["Plage"])
        #expect(store.state.view?.playlists?.map(\.songCount) == [2])
        #expect(store.playlistSongsRevision > revision)

        await settle(store)
        #expect(try await served(source) == ["C", "B"])
        #expect(try titles(store) == ["C", "B"])
        #expect(store.state.view?.playlists?.map(\.name) == ["Plage"])
        #expect(pending(repository) == 0)
    }

    /// PL13, PL16 : une création attend à part, puis devient une playlist, son
    /// premier titre dedans.
    @Test func createdPlaylistWaitsThenArrives() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = await opened([], source)

        #expect(store.createPlaylist(named: "Neuve", with: a, as: first) == .accepted)
        #expect(store.state.view?.pendingPlaylists.map(\.name) == ["Neuve"])
        #expect(store.state.view?.playlists?.map(\.name) == ["Été"])

        await settle(store)
        #expect(store.state.view?.pendingPlaylists == [])
        let created = try #require(store.state.view?.playlists?.first { $0.name == "Neuve" })
        #expect(try titles(store, created.id) == ["A"])
    }

    @Test func deletedPlaylistLeavesAtOnce() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a], source, repository)

        #expect(store.deletePlaylist(summer, as: first) == .accepted)
        #expect(store.state.view?.playlists == [])
        await settle(store)
        #expect(store.state.view?.playlists == [])
        #expect(try repository.playlistSongs(summer, for: first.storageKey) == nil)
        await #expect(throws: ServerError.notFound) { try await source.playlist(id: summer, for: first) }
    }

    /// Une création dont la réponse s'est perdue repart avec son identifiant
    /// d'opération : une seule playlist.
    @Test func replayedCreationMakesOnePlaylist() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([], source, repository)

        store.createPlaylist(named: "Neuve", as: first)
        let operationID = try #require(repository.stored(first.storageKey)?.writes.next?.operationID)
        // Reçue par le serveur, sa réponse perdue.
        let write = try #require(PersonalWrite.playlist(editing: .create(name: "Neuve", song: nil)))
        _ = try await source.deliver(write, operationID: operationID, for: first) { true }
        await settle(store)

        #expect(store.state.view?.playlists?.filter { $0.name == "Neuve" }.count == 1)
        #expect(store.state.view?.pendingPlaylists == [])
    }

    // MARK: - Jamais un autre titre

    /// La liste a bougé pendant que la confirmation était ouverte : rien ne
    /// part, plutôt que de retirer le voisin.
    @Test func editOfAMovedListIsRefusedBeforeLeaving() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a, b], source, repository)
        source.setPlaylist(id: summer, name: "Été", songs: [c, a, b], by: first)
        store.refresh()
        await settle(store)

        #expect(store.removeSong(at: 0, expecting: a.id, fromPlaylist: summer, as: first) == .changed)
        #expect(store.removeSong(at: 3, expecting: b.id, fromPlaylist: summer, as: first) == .changed)
        #expect(store.moveSong(from: 1, to: 0, expecting: b.id, inPlaylist: summer, as: first) == .changed)
        #expect(store.moveSong(from: 1, to: 3, expecting: a.id, inPlaylist: summer, as: first) == .changed)
        #expect(pending(repository) == 0)
        #expect(try titles(store) == ["C", "A", "B"])
    }

    /// PL11 : changée ailleurs sans qu'on le sache, le serveur refuse par un
    /// `409`. Le geste sort de la file sans la bloquer, l'affichage revient, et
    /// la relève ramène la liste.
    @Test func conflictDropsTheEditAndBringsTheList() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a, b], source, repository)
        source.setPlaylist(id: summer, name: "Été", songs: [c, a, b], by: first)

        store.removeSong(at: 0, expecting: a.id, fromPlaylist: summer, as: first)
        store.addSong(c, toPlaylist: summer, as: first)
        await settle(store)

        #expect(try await served(source) == ["C", "A", "B", "C"])
        #expect(try titles(store) == ["C", "A", "B", "C"])
        #expect(pending(repository) == 0)
        #expect(store.retryTask == nil)
    }

    /// Un fichier disparu du serveur décale les positions sans rien écrire au
    /// journal : le refus fait relire la playlist, sans quoi la même liste, et
    /// le même refus, reviendraient à chaque essai.
    @Test(arguments: [0, 2])
    func refusalRereadsAPlaylistTheJournalSaysUnchanged(position: Int) async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = await opened([a, b, c], source)
        source.hiddenTrackIDs = [a.id]

        // À 0, le serveur montre un autre titre (`409`) ; à 2, plus rien
        // (`422`).
        let song = [a, b, c][position]
        #expect(store.removeSong(at: position, expecting: song.id, fromPlaylist: summer, as: first) == .accepted)
        await settle(store)

        #expect(try await served(source) == ["B", "C"])
        #expect(try titles(store) == ["B", "C"])
        #expect(store.state.view?.playlists?.map(\.songCount) == [2])
        let reads = source.calls.filter { $0 == .playlist(id: summer) }.count

        // Une fois relue, elle n'est plus due.
        store.refresh()
        await settle(store)
        #expect(source.calls.filter { $0 == .playlist(id: summer) }.count == reads)
    }

    /// Un fichier disparaît pendant qu'une lecture revient, et le geste qui le
    /// vise est refusé avant elle : la lecture montre encore l'ancienne liste,
    /// et la playlist reste due, qu'elle vienne d'un instantané ou d'une
    /// relecture déjà due.
    @Test(arguments: [false, true])
    func refusalDuringALateAnswerIsStillOwed(bySnapshot: Bool) async throws {
        let server = InMemoryPersonalDataSource(holder: first)
        let late = LatePlaylistSource(server)
        let repository = InMemoryPersonalDataRepository()
        server.setPlaylist(id: summer, name: "Été", songs: [a, b], by: first)
        let store = PersonalDataStore(source: late, repository: repository)
        store.update(account: first)
        await settle(store)
        if !bySnapshot {
            // Déjà due : un geste refusé, puis une relecture en échec.
            server.hiddenTrackIDs = [a.id]
            server.fail(.playlist, with: ServerError.unavailable)
            store.removeSong(at: 0, expecting: a.id, fromPlaylist: summer, as: first)
            await settle(store)
            server.hiddenTrackIDs = []
            try #require(repository.stored(first.storageKey)?.duePlaylists == [summer])
        }

        late.holdsAnswers = true
        if bySnapshot { store.rereadPlaylists() } else { store.refresh() }
        await late.answerHeld()
        server.hiddenTrackIDs = [a.id]
        store.removeSong(at: 0, expecting: a.id, fromPlaylist: summer, as: first)
        await store.flushTask?.value
        #expect(pending(repository) == 0)

        late.release()
        await settle(store)
        #expect(try titles(store) == ["B"])
        #expect(repository.stored(first.storageKey)?.duePlaylists == [])
    }

    /// Due tant qu'elle n'a pas été relue.
    @Test func failedRereadIsStillOwed() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = await opened([a, b], source)
        source.hiddenTrackIDs = [a.id]
        source.fail(.playlist, with: ServerError.unavailable)

        store.removeSong(at: 0, expecting: a.id, fromPlaylist: summer, as: first)
        await settle(store)
        #expect(try titles(store) == ["A", "B"])

        store.refresh()
        await settle(store)
        #expect(try titles(store) == ["B"])
    }

    /// Au dixième échec aussi : le titre ajouté quitte l'écran, et la playlist
    /// se relit, sans attendre que le journal en parle.
    @Test(arguments: [ServerError.unexpected(status: 500, code: nil), .operationConflict])
    func editAbandonedAfterTenTriesRereadsItsPlaylist(error: ServerError) async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a, b], source, repository)
        source.hiddenTrackIDs = [a.id]
        for _ in 0..<WriteQueue.maxAttempts { source.fail(.deliver, with: error) }

        store.addSong(c, toPlaylist: summer, as: first)
        await settle(store)
        for _ in 1..<WriteQueue.maxAttempts {
            #expect(try titles(store) == ["A", "B", "C"])
            store.flushWrites()
            await settle(store)
        }

        #expect(pending(repository) == 0)
        #expect(try titles(store) == ["B"])
    }

    /// Le serveur refuse d'ajouter une piste qu'il ne montre plus.
    @Test func addedSongTheServerLostIsDropped() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a], source, repository)
        source.hiddenTrackIDs = [c.id]

        store.addSong(c, toPlaylist: summer, as: first)
        #expect(try titles(store) == ["A", "C"])
        await settle(store)
        #expect(pending(repository) == 0)
        #expect(try titles(store) == ["A"])
        // Refusée, et non gardée puis masquée : revenue, elle n'y est pas.
        source.hiddenTrackIDs = []
        #expect(try await served(source) == ["A"])
    }

    /// PL11 : seuls un retrait et un déplacement se lisent ainsi ; un autre
    /// `409` garde D20, l'écriture reste.
    @Test func conflictOfAnotherWriteKeepsIt() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([], source, repository)
        source.fail(.deliver, with: ServerError.operationConflict)

        store.addSong(a, toPlaylist: summer, as: first)
        await settle(store)

        #expect(pending(repository) == 1)
        #expect(repository.stored(first.storageKey)?.writes.next?.attempts == 1)
        #expect(try titles(store) == ["A"])
    }

    // MARK: - La relève

    /// PL13 : une playlist relue porte déjà ses écritures remises. Rejouées
    /// par-dessus parce que la page suivante échoue, elles ajouteraient le
    /// titre deux fois.
    @Test func rereadPlaylistIsNotEditedTwice() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = await opened([a], source)
        // Remis, mais la relève qui le ramène n'a pas abouti.
        source.fail(.changes, with: URLError(.notConnectedToInternet))
        store.addSong(b, toPlaylist: summer, as: first)
        await settle(store)
        #expect(try titles(store) == ["A", "B"])
        // De quoi remplir une seconde page, qui échouera.
        for index in 0...PersonalDataStore.pageSize {
            source.recordListen(trackID: a.id, at: Date(timeIntervalSince1970: TimeInterval(index)), by: first)
        }
        source.fail(.changes, with: URLError(.notConnectedToInternet), after: 1)

        store.refresh()
        await settle(store)

        #expect(source.calls.contains(.playlist(id: summer)))
        #expect(try titles(store) == ["A", "B"])
        #expect(store.state.view?.playlists?.map(\.songCount) == [2])
    }

    /// Un geste parti pendant que la playlist se relit : rien ne dit si la
    /// réponse le porte. Elle est laissée, et la relève suivante relit la
    /// playlist ; le titre n'a ni disparu de l'écran, ni paru deux fois.
    @Test func editDeliveredDuringTheRereadStaysShown() async throws {
        let server = InMemoryPersonalDataSource(holder: first)
        let source = LatePlaylistSource(server)
        server.setPlaylist(id: summer, name: "Été", songs: [a], by: first)
        let store = PersonalDataStore(source: source, repository: InMemoryPersonalDataRepository())
        store.update(account: first)
        await settle(store)
        server.setPlaylist(id: summer, name: "Été", songs: [a, c], by: first)

        source.holdsAnswers = true
        store.refresh()
        await source.answerHeld()
        store.addSong(b, toPlaylist: summer, as: first)
        await store.flushTask?.value
        #expect(try await served(server) == ["A", "C", "B"])

        // La page s'écrit ; son accusé, retenu, arrête la relève juste après.
        let calls = server.calls.count
        server.hold()
        source.release()
        await server.callsReceived(calls + 1)
        #expect(try titles(store) == ["A", "B"])

        server.releaseHeld()
        await settle(store)
        #expect(try titles(store) == ["A", "C", "B"])
    }

    /// La réponse l'a pris, et la remise n'est notée qu'après : même issue.
    @Test func editAppliedBeforeTheRereadAnswersIsNotShownTwice() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a], source, repository)
        source.setPlaylist(id: summer, name: "Été", songs: [a, c], by: first)
        let received = source.calls.count
        source.hold()
        store.refresh()
        await source.callsReceived(received + 1)
        source.releaseHeld()
        source.hold()
        await source.callsReceived(received + 2)
        try #require(source.calls.last == .playlist(id: summer))

        // Parti pendant que la lecture attend, et reçu avant qu'elle réponde.
        store.addSong(b, toPlaylist: summer, as: first)
        await source.callsReceived(received + 3)
        let operationID = try #require(repository.stored(first.storageKey)?.writes.next?.operationID)
        let write = try #require(PersonalWrite.playlist(editing: .add(summer, song: b)))
        source.applyUnanswered(write, operationID: operationID, for: first)
        // La réponse de la lecture, mais aucune relève de plus.
        source.releaseHeld()
        source.hold()
        await source.callsReceived(received + 4)
        #expect(try titles(store) == ["A", "B"])

        source.releaseHeld()
        await settle(store)
        #expect(try titles(store) == ["A", "C", "B"])
        #expect(repository.stored(first.storageKey)?.duePlaylists == [])
    }

    /// Ajouté au serveur, sa réponse perdue : le titre ne paraît qu'une fois
    /// après une relève, et le retirer retire le bon, au lieu de vider la
    /// playlist des deux.
    @Test(arguments: [false, true])
    func lostAnswerNeverDoublesTheSong(bySnapshot: Bool) async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a], source, repository)
        source.fail(.deliver, with: URLError(.networkConnectionLost))
        store.addSong(b, toPlaylist: summer, as: first)
        await settle(store)
        let pending = try #require(repository.stored(first.storageKey)?.writes.next)
        source.applyUnanswered(pending.write, operationID: pending.operationID, for: first)

        let asked = source.calls.count
        if bySnapshot { store.rereadPlaylists() } else { store.refresh() }
        await settle(store)
        // Sa réponse ne servirait à rien : elle n'est même pas demandée.
        #expect(!source.calls.dropFirst(asked).contains(.playlist(id: summer)))
        #expect(try await served(source) == ["A", "B"])
        #expect(try titles(store) == ["A", "B"])
        #expect(store.state.view?.playlists?.map(\.songCount) == [2])

        // L'app relancée avant le renvoi : la playlist est toujours due.
        let relaunched = self.store(source, repository)
        source.fail(.deliver, with: URLError(.networkConnectionLost))
        relaunched.update(account: first)
        await settle(relaunched)
        #expect(repository.stored(first.storageKey)?.duePlaylists == [summer])

        #expect(relaunched.removeSong(at: 1, expecting: b.id, fromPlaylist: summer, as: first) == .accepted)
        await settle(relaunched)
        #expect(try await served(source) == ["A"])
        #expect(try titles(relaunched) == ["A"])
        #expect(repository.stored(first.storageKey)?.duePlaylists == [])
    }

    /// Une remise d'avant la relève reste posée si la playlist n'a pas été
    /// relue : ses titres rangés ne la portent pas encore.
    @Test func deliveredEditStaysOverAPlaylistLeftUnread() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a], source, repository)
        source.fail(.changes, with: URLError(.notConnectedToInternet))
        store.addSong(b, toPlaylist: summer, as: first)
        await settle(store)
        source.fail(.deliver, with: URLError(.networkConnectionLost))
        store.addSong(c, toPlaylist: summer, as: first)
        await settle(store)

        store.refresh()
        await settle(store)
        #expect(pending(repository) == 2)
        #expect(try titles(store) == ["A", "B", "C"])

        store.flushWrites()
        await settle(store)
        #expect(pending(repository) == 0)
        #expect(try titles(store) == ["A", "B", "C"])
    }

    /// Ramenée par une première page, une playlist créée ici n'est plus « En
    /// attente », même si la page suivante échoue.
    @Test func createdPlaylistIsNotShownTwiceBetweenPages() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = await opened([a], source)
        source.fail(.changes, with: URLError(.notConnectedToInternet))
        store.createPlaylist(named: "Neuve", as: first)
        await settle(store)
        #expect(store.state.view?.pendingPlaylists.map(\.name) == ["Neuve"])
        for index in 0...PersonalDataStore.pageSize {
            source.recordListen(trackID: a.id, at: Date(timeIntervalSince1970: TimeInterval(index)), by: first)
        }
        source.fail(.changes, with: URLError(.notConnectedToInternet), after: 1)

        store.refresh()
        await settle(store)
        #expect(store.state.view?.playlists?.filter { $0.name == "Neuve" }.count == 1)
        #expect(store.state.view?.pendingPlaylists == [])
    }

    /// Un ajout jamais parti reste posé sur une playlist changée ailleurs.
    @Test func pendingEditStaysOverAChangedPlaylist() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let store = await opened([a], source)
        source.obtainingSession = { throw SessionUnavailable(underlying: URLError(.notConnectedToInternet)) }
        store.addSong(c, toPlaylist: summer, as: first)
        await settle(store)

        source.setPlaylist(id: summer, name: "Été", songs: [a, b], by: first)
        store.refresh()
        await settle(store)
        #expect(try titles(store) == ["A", "B", "C"])
        #expect(store.state.view?.playlists?.map(\.songCount) == [3])
    }

    /// Hors ligne, puis l'app relancée : les gestes sont toujours là.
    @Test func pendingEditsSurviveARelaunch() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a, b], source, repository)
        source.failure = URLError(.notConnectedToInternet)
        store.moveSong(from: 1, to: 0, expecting: b.id, inPlaylist: summer, as: first)
        store.createPlaylist(named: "Neuve", as: first)
        await settle(store)

        let relaunched = self.store(source, repository)
        relaunched.update(account: first)
        #expect(try titles(relaunched) == ["B", "A"])
        #expect(relaunched.state.view?.pendingPlaylists.map(\.name) == ["Neuve"])
        await settle(relaunched)
    }

    // MARK: - Ce qui ne part pas

    /// PL8 : rien sous un autre compte, ni dans une file qui ne prend rien, ni
    /// sur une playlist partie.
    @Test func refusedEditsWriteNothing() async throws {
        let source = InMemoryPersonalDataSource(holder: first)
        let repository = InMemoryPersonalDataRepository()
        let store = await opened([a, b], source, repository)

        #expect(store.createPlaylist(named: "Neuve", as: second) == .refused)
        #expect(store.renamePlaylist(summer, to: "X", as: second) == .refused)
        #expect(store.deletePlaylist(summer, as: second) == .refused)
        #expect(store.addSong(c, toPlaylist: summer, as: second) == .refused)
        #expect(store.removeSong(at: 0, expecting: a.id, fromPlaylist: summer, as: second) == .refused)
        #expect(store.moveSong(from: 0, to: 1, expecting: a.id, inPlaylist: summer, as: second) == .refused)

        #expect(store.renamePlaylist(winter, to: "X", as: first) == .changed)
        #expect(store.addSong(c, toPlaylist: winter, as: first) == .changed)
        #expect(store.deletePlaylist(winter, as: first) == .changed)
        #expect(store.createPlaylist(named: String(repeating: "x", count: 201), as: first) == .invalidName)
        // Rien à faire : ni refus, ni écriture.
        #expect(store.renamePlaylist(summer, to: " Été", as: first) == .accepted)
        #expect(store.moveSong(from: 1, to: 1, expecting: b.id, inPlaylist: summer, as: first) == .accepted)

        repository.keepsWrites = false
        #expect(store.addSong(c, toPlaylist: summer, as: first) == .refused)
        #expect(pending(repository) == 0)
        #expect(try titles(store) == ["A", "B"])
    }
}
