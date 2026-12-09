import Foundation
import SwiftData
import Testing
@testable import WaveFlow

/// L'ouverture du stockage des playlists, et sa dégradation par paliers.
///
/// Ce qui est vérifié ici est une garantie produit, pas un détail technique :
/// l'application démarre quoi qu'il arrive. Refuser de démarrer forcerait
/// l'utilisateur à désinstaller — donc à perdre `Documents`, et avec lui toute
/// sa musique importée, pour réparer une base de playlists.
///
/// - Note: exclue du harnais Linux, SwiftData n'y existant pas.
struct PlaylistPersistenceTests {

    /// Dossier neuf par test, effacé derrière : aucune dépendance à l'ordre
    /// d'exécution, et rien ne traîne dans le conteneur de l'hôte de tests.
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func removeDirectory() {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Cas nominal

    @Test func opensAStoreOnAFreshInstall() async throws {
        defer { removeDirectory() }

        let opening = PlaylistPersistence.open(in: directory)

        #expect(opening.outcome == .opened)
        #expect(opening.outcome.notice == nil)

        // Le dépôt rendu doit être utilisable, pas seulement construit.
        try await opening.repository.create(name: "Été")
        var emissions = opening.repository.playlists().makeAsyncIterator()
        #expect(try #require(await emissions.next()).map(\.name) == ["Été"])

        // L'historique aussi, dans la même base.
        try await expectHistoryWorks(opening.history)
    }

    /// Une base écrite avant l'historique d'écoute — celle de tout appareil
    /// qui met l'application à jour — s'ouvre normalement, playlists
    /// comprises : SwiftData migre seul l'ajout d'une entité.
    ///
    /// C'est la garantie qui compte le plus ici. Une ouverture ratée ne
    /// planterait pas — la dégradation par paliers écarterait la base — mais
    /// toutes les playlists seraient perdues à la mise à jour.
    @Test func opensAStoreWrittenBeforeThePlayHistory() async throws {
        defer { removeDirectory() }
        try writeStoreWithoutPlayHistory(containing: "Avant")

        let opening = PlaylistPersistence.open(in: directory)

        #expect(opening.outcome == .opened)
        var emissions = opening.repository.playlists().makeAsyncIterator()
        #expect(try #require(await emissions.next()).map(\.name) == ["Avant"])
        try await expectHistoryWorks(opening.history)
    }

    /// L'historique rendu par l'ouverture est bien celui de la base sur
    /// disque : relu par une seconde ouverture, comme après un relancement.
    /// Un dépôt en mémoire passerait `expectHistoryWorks` mais pas ce test.
    @Test func keepsThePlayHistoryAcrossOpenings() async throws {
        defer { removeDirectory() }
        let date = Date(timeIntervalSince1970: 1_000)

        try await PlaylistPersistence.open(in: directory).history.record(songID: "a", at: date)
        let reopened = PlaylistPersistence.open(in: directory)

        var emissions = reopened.history.recent(limit: 10).makeAsyncIterator()
        #expect(try #require(await emissions.next()) == [PlayHistoryEntry(songID: "a", lastPlayedAt: date, playCount: 1)])
    }

    // MARK: - Base illisible

    @Test func resetsAnUnreadableStoreInsteadOfRefusingToStart() async throws {
        defer { removeDirectory() }
        try writeUnreadableStore()

        let opening = PlaylistPersistence.open(in: directory)

        guard case .reset(let displacedTo) = opening.outcome else {
            Issue.record("attendu une remise à neuf, obtenu \(opening.outcome)")
            return
        }

        // La base neuve est ouverte et fonctionne, historique compris.
        try await opening.repository.create(name: "Hiver")
        var emissions = opening.repository.playlists().makeAsyncIterator()
        #expect(try #require(await emissions.next()).map(\.name) == ["Hiver"])
        try await expectHistoryWorks(opening.history)

        // L'ancienne est écartée, pas détruite : elle contient les playlists de
        // l'utilisateur, et peut rester récupérable autrement.
        for name in LocalDatabase.storeFileNames {
            #expect(
                FileManager.default.fileExists(atPath: displacedTo.appending(path: name).path),
                "\(name) aurait dû être écarté avec la base",
            )
        }
        #expect(FileManager.default.fileExists(atPath: directory.appending(path: "Playlists.store").path))
    }

    /// Deux récupérations rapprochées doivent laisser deux archives distinctes.
    ///
    /// L'horloge est figée pour que les deux tombent dans la même seconde à
    /// coup sûr, ce qui est exactement le cas dangereux : un nom d'archive daté
    /// à la seconde près se réutiliserait, les déplacements échoueraient sur des
    /// fichiers déjà présents, et le nettoyage du dossier « vide » emporterait
    /// l'archive précédente — donc les playlists qu'elle contenait.
    ///
    /// Sans la figer, le test ne rejouerait ce scénario que par chance : deux
    /// récupérations réelles enjambent parfois une frontière de seconde, et il
    /// passerait alors sans rien avoir exercé.
    @Test func keepsEveryArchiveWhenRecoveringTwiceInARow() throws {
        defer { removeDirectory() }
        let frozen = Date(timeIntervalSince1970: 1_000)

        try writeUnreadableStore()
        guard case .reset(let first) = PlaylistPersistence.open(in: directory, now: { frozen }).outcome else {
            Issue.record("la première récupération aurait dû aboutir")
            return
        }

        // La base neuve est à son tour rendue illisible, dans la foulée.
        try writeUnreadableStore()
        guard case .reset(let second) = PlaylistPersistence.open(in: directory, now: { frozen }).outcome else {
            Issue.record("la seconde récupération aurait dû aboutir")
            return
        }

        #expect(first != second)
        for archive in [first, second] {
            #expect(
                FileManager.default.fileExists(atPath: archive.appending(path: "Playlists.store").path),
                "l'archive \(archive.lastPathComponent) a été perdue",
            )
        }
    }

    /// Une base proprement fermée n'a ni `-wal` ni `-shm`.
    ///
    /// L'écartement doit aboutir quand même : les fichiers sont tentés un par
    /// un, et l'absence d'une annexe n'est pas un échec. Traiter le lot comme
    /// un tout ferait renoncer à recréer une base alors que la place vient
    /// d'être libérée.
    @Test func displacesAStoreThatHasNoCompanionFiles() async throws {
        defer { removeDirectory() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("ceci n'est pas une base".utf8)
            .write(to: directory.appending(path: "Playlists.store"))

        let opening = PlaylistPersistence.open(in: directory)

        guard case .reset(let displacedTo) = opening.outcome else {
            Issue.record("attendu une remise à neuf, obtenu \(opening.outcome)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: displacedTo.appending(path: "Playlists.store").path))

        try await opening.repository.create(name: "Hiver")
        var emissions = opening.repository.playlists().makeAsyncIterator()
        #expect(try #require(await emissions.next()).map(\.name) == ["Hiver"])
    }

    /// Le message doit nommer ce qui est perdu *et* ce qui ne l'est pas : la
    /// panne touche les playlists, jamais la musique importée.
    @Test func explainsWhatWasLostAndWhatWasNot() throws {
        defer { removeDirectory() }
        try writeUnreadableStore()

        let notice = try #require(PlaylistPersistence.open(in: directory).outcome.notice)

        #expect(notice.contains("playlists"))
        // L'historique partage la base : il est perdu avec elles, et le dire
        // fait partie de nommer ce qui est perdu.
        #expect(notice.contains("historique"))
        #expect(notice.lowercased().contains("musique"))
    }

    // MARK: - Aucun stockage possible

    /// Dernier palier : les playlists ne survivront pas à la session, mais
    /// l'application démarre et la musique reste jouable.
    @Test func fallsBackToMemoryWhenNothingCanBeOpened() async throws {
        // Un fichier ordinaire là où un dossier est attendu : ni la création du
        // dossier ni l'écartement ne peuvent aboutir.
        let blocked = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("pas un dossier".utf8).write(to: blocked)
        defer { try? FileManager.default.removeItem(at: blocked) }

        let opening = PlaylistPersistence.open(in: blocked)

        #expect(opening.outcome == .unavailable(displacedTo: nil))
        #expect(opening.outcome.notice != nil)

        // Utilisable malgré tout, le temps de la session — l'historique aussi,
        // et l'avis le dit.
        try await opening.repository.create(name: "Été")
        var emissions = opening.repository.playlists().makeAsyncIterator()
        #expect(try #require(await emissions.next()).map(\.name) == ["Été"])
        try await expectHistoryWorks(opening.history)
        #expect(opening.outcome.notice?.contains("historique") == true)
    }

    /// Le cas mixte : l'ancienne base a bien été écartée, mais rien n'a pu être
    /// recréé derrière.
    ///
    /// L'écartement doit rester dit. Le taire laisserait croire que les
    /// playlists sont simplement en attente d'un prochain démarrage, alors
    /// qu'elles ont été déplacées.
    ///
    /// Ce chemin n'est pas reproductible en manipulant le système de fichiers —
    /// ce qui laisse écarter laisse aussi recréer — d'où la fabrique injectée.
    @Test func stillReportsTheDisplacementWhenNothingCanBeRecreated() async throws {
        defer { removeDirectory() }
        try writeUnreadableStore()

        let opening = PlaylistPersistence.open(in: directory, makeContainer: { _ in
            throw CocoaError(.fileWriteUnknown)
        })

        guard case .unavailable(let displacedTo?) = opening.outcome else {
            Issue.record("attendu un écartement signalé, obtenu \(opening.outcome)")
            return
        }
        #expect(FileManager.default.fileExists(atPath: displacedTo.appending(path: "Playlists.store").path))

        // Le message dit les deux : réinitialisées, et non enregistrées.
        let notice = try #require(opening.outcome.notice)
        #expect(notice != PlaylistPersistence.Outcome.unavailable(displacedTo: nil).notice)

        // Et l'application reste utilisable le temps de la session.
        try await opening.repository.create(name: "Été")
        var emissions = opening.repository.playlists().makeAsyncIterator()
        #expect(try #require(await emissions.next()).map(\.name) == ["Été"])
    }

    // MARK: - Fixtures

    /// Le dépôt d'historique rendu est utilisable, pas seulement construit.
    private func expectHistoryWorks(_ history: PlayHistoryRepository) async throws {
        let date = Date(timeIntervalSince1970: 1_000)
        try await history.record(songID: "a", at: date)
        var emissions = history.recent(limit: 10).makeAsyncIterator()
        #expect(try #require(await emissions.next()) == [PlayHistoryEntry(songID: "a", lastPlayedAt: date, playCount: 1)])
    }

    /// Une base telle que la laissait la version d'avant l'historique : le
    /// même fichier, avec les seules playlists dans son schéma.
    ///
    /// Le nom du fichier est écrit en toutes lettres plutôt que relu dans
    /// `LocalDatabase` : c'est celui des installations existantes, et le test
    /// doit tomber si quelqu'un le change.
    private func writeStoreWithoutPlayHistory(containing name: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let container = try ModelContainer(
            for: PlaylistEntity.self,
            configurations: ModelConfiguration(url: directory.appending(path: "Playlists.store")),
        )
        let context = ModelContext(container)
        context.insert(PlaylistEntity(Playlist(name: name, createdAt: Date(timeIntervalSince1970: 1_000))))
        try context.save()
    }

    /// Une base que SwiftData ne saura pas ouvrir : les fichiers existent mais
    /// n'ont rien d'une base SQLite.
    ///
    /// Les annexes `-wal` et `-shm` sont posées avec elle : c'est la seule
    /// façon de vérifier qu'elles partent aussi, et un `-wal` resté sur place
    /// ferait reprendre un journal périmé à la base recréée.
    private func writeUnreadableStore() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in LocalDatabase.storeFileNames {
            try Data("ceci n'est pas une base".utf8).write(to: directory.appending(path: name))
        }
    }
}
