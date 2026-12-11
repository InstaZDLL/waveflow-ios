import Foundation
import Testing
@testable import WaveFlow

/// Le store de la suggestion : ce que la bande montre au fil de la journée,
/// et ce qu'il garde sur disque.
@MainActor
struct DailySuggestionStoreTests {

    private let clock = MutableClock(SongFixture.now)

    private func makeStore(_ storage: DailyDrawStorage? = nil) -> DailySuggestionStore {
        DailySuggestionStore(storage: storage ?? InMemoryDailyDrawStorage(), now: clock.read, timeZone: { .gmt })
    }

    /// Trente morceaux d'artistes distincts, jamais écoutés.
    private let library = SongFixture.library(
        (10...39).map { SongFixture.song("\($0)", artist: "Artiste \($0)", addedAt: SongFixture.day(-Double($0))) },
    )

    private let today = DailyDraw.day(of: SongFixture.now, in: .gmt)

    @Test func showsTheDrawOfTheDay() throws {
        let store = makeStore()

        store.update(library: library, history: [])

        let expected = DailySuggestion.draw(DailyDraw(day: today), library: library, history: [], now: SongFixture.now)
        #expect(store.band?.song == expected.suggestion?.song)
    }

    /// S9 : la suggestion tirée est gardée — écoutée, elle ne serait plus
    /// tirée dans sa sorte, et la bande changerait sous les yeux.
    @Test func keepsTheSuggestionOnceItIsPlayed() throws {
        let storage = InMemoryDailyDrawStorage()
        let store = makeStore(storage)
        store.update(library: library, history: [])
        let shown = try #require(store.band?.song.id)

        let played = [PlayHistoryEntry(songID: shown, lastPlayedAt: SongFixture.now, playCount: 1)]
        store.update(library: library, history: played)

        #expect(store.band?.song.id == shown)
        #expect(storage.load()?.pinned?.songID == shown)
    }

    /// Et elle survit au redémarrage : un nouveau store sur le même stockage
    /// la montre encore, même écoutée entre-temps.
    @Test func keepsTheSuggestionAcrossLaunches() throws {
        let storage = InMemoryDailyDrawStorage()
        let first = makeStore(storage)
        first.update(library: library, history: [])
        let shown = try #require(first.band?.song.id)

        let relaunched = makeStore(storage)
        relaunched.update(library: library, history: [PlayHistoryEntry(songID: shown, lastPlayedAt: SongFixture.now, playCount: 1)])

        #expect(relaunched.band?.song.id == shown)
    }

    /// « Autre suggestion » : un appui de plus, une autre suggestion, et
    /// l'appui est gardé.
    @Test func showsAnotherSuggestionOnPress() throws {
        let storage = InMemoryDailyDrawStorage()
        let store = makeStore(storage)
        store.update(library: library, history: [])
        let first = try #require(store.band)

        store.showAnother()

        let second = try #require(store.band)
        #expect(second.song != first.song || second.kind != first.kind)
        #expect(storage.load()?.presses == 1)
        #expect(storage.load()?.pinned?.songID == second.song.id)
    }

    /// S10 : le lendemain, le jour recommence à sa première suggestion.
    @Test func startsOverTheNextDay() throws {
        let storage = InMemoryDailyDrawStorage()
        let store = makeStore(storage)
        store.update(library: library, history: [])
        store.showAnother()

        clock.set(SongFixture.day(1))
        store.refresh()

        #expect(storage.load()?.day == today + 1)
        #expect(storage.load()?.presses == 0)
        let expected = DailySuggestion.draw(DailyDraw(day: today + 1), library: library, history: [], now: SongFixture.day(1))
        #expect(store.band?.song == expected.suggestion?.song)
    }

    /// Minuit passe, l'application restant ouverte : le changement de jour
    /// que le système poste suffit, sans que l'écran rappelle `refresh()`.
    @Test func followsTheDayChangeByItself() throws {
        let storage = InMemoryDailyDrawStorage()
        let center = NotificationCenter()
        let store = DailySuggestionStore(storage: storage, now: clock.read, timeZone: { .gmt }, dayChanges: center)
        store.update(library: library, history: [])
        store.showAnother()

        clock.set(SongFixture.day(1))
        center.post(name: .NSCalendarDayChanged, object: nil)

        #expect(storage.load()?.day == today + 1)
        let expected = DailySuggestion.draw(DailyDraw(day: today + 1), library: library, history: [], now: SongFixture.day(1))
        #expect(store.band?.song == expected.suggestion?.song)
    }

    /// S12 : un stockage qui ne retient rien ne fait pas changer la bande —
    /// le store garde son tirage en mémoire.
    @Test func keepsItsDrawWhenTheStorageForgets() throws {
        let store = makeStore(ForgetfulStorage())
        store.update(library: library, history: [])
        let shown = try #require(store.band?.song.id)

        store.update(library: library, history: [PlayHistoryEntry(songID: shown, lastPlayedAt: SongFixture.now, playCount: 1)])

        #expect(store.band?.song.id == shown)
    }

    /// S11 et S12 : un stockage qui ne retient rien ne fige pas « Autre
    /// suggestion » — le store compte les appuis en mémoire, et chacun tire
    /// la suggestion de son rang.
    @Test func countsPressesWhenTheStorageForgets() throws {
        let store = makeStore(ForgetfulStorage())
        store.update(library: library, history: [])

        for presses in 1...2 {
            store.showAnother()

            let expected = DailySuggestion.draw(DailyDraw(day: today, presses: presses), library: library, history: [], now: SongFixture.now)
            #expect(store.band?.song == expected.suggestion?.song)
            #expect(store.band?.kind == expected.suggestion?.kind)
        }
    }

    /// S9 : une épinglée enregistrée, et qui vaut encore, passe avant celle
    /// que le store tient en mémoire — le disque fait foi, la mémoire n'est
    /// qu'un filet pour quand il n'a rien retenu.
    @Test func prefersAValidStoredPinToItsOwn() throws {
        let storage = InMemoryDailyDrawStorage()
        let store = makeStore(storage)
        store.update(library: library, history: [])
        let held = try #require(store.band?.song.id)
        let other = try #require(library.songs.first { $0.id != held })
        storage.save(DailyDraw(
            day: today,
            pinned: PinnedSuggestion(kind: .neverPlayed, songID: other.id, reason: SuggestionReason(addedAt: other.addedAt)),
        ))

        store.refresh()

        #expect(store.band?.song.id == other.id)
        #expect(storage.load()?.pinned?.songID == other.id)
    }

    /// S8 : pendant le premier chargement, rien n'est tiré ni épinglé.
    @Test func pinsNothingWhileTheLibraryFirstLoads() {
        let storage = InMemoryDailyDrawStorage()
        let store = makeStore(storage)

        store.update(library: Library(), history: [])

        #expect(store.band == nil)
        #expect(storage.load() == nil)
    }

    /// Tant que l'historique charge, rien ne se tire ni ne s'épingle : son
    /// tableau vide n'est que l'attente. Le tirage fait à son arrivée est
    /// celui de l'historique lu, pas celui d'un historique vide.
    @Test func drawsNothingWhileTheHistoryLoads() throws {
        let storage = InMemoryDailyDrawStorage()
        let store = makeStore(storage)
        let blind = try #require(
            DailySuggestion.draw(DailyDraw(day: today), library: library, history: [], now: SongFixture.now).suggestion,
        )
        let played = [PlayHistoryEntry(songID: blind.song.id, lastPlayedAt: SongFixture.now, playCount: 1)]
        let expected = try #require(
            DailySuggestion.draw(DailyDraw(day: today), library: library, history: played, now: SongFixture.now).suggestion,
        )
        try #require(expected != blind)

        store.update(library: library, history: nil)

        #expect(store.band == nil)
        #expect(storage.load()?.pinned == nil)

        store.update(library: library, history: played)

        #expect(store.band?.song == expected.song)
        #expect(storage.load()?.pinned == expected.pinned)
    }

    /// L'épinglée du jour ne consulte pas l'historique : elle se montre dès le
    /// lancement, sans attendre sa lecture.
    @Test func showsTheStoredPinWhileTheHistoryLoads() throws {
        let storage = InMemoryDailyDrawStorage()
        let first = makeStore(storage)
        first.update(library: library, history: [])
        let shown = try #require(first.band?.song.id)

        let relaunched = makeStore(storage)
        relaunched.update(library: library, history: nil)

        #expect(relaunched.band?.song.id == shown)
    }

    /// L'arrivée d'un historique vide est un changement : sans quoi le tirage
    /// retenu pendant son chargement ne se ferait jamais.
    @Test func historyArrivalChangesTheInputsEvenEmpty() {
        let loading = SuggestionInputs(library: library, history: [], historyIsLoading: true)
        let loaded = SuggestionInputs(library: library, history: [], historyIsLoading: false)

        #expect(loading != loaded)
        #expect(loading.history == nil)
        #expect(loaded.history == [])
    }

    /// S13 : rien à suggérer, pas de bande.
    @Test func showsNoBandForAnEmptyLibrary() {
        let store = makeStore()

        store.update(library: SongFixture.library([]), history: [])

        #expect(store.band == nil)
    }

    /// Le tirage enregistré se relit d'un lancement à l'autre.
    @Test func storesTheDrawInUserDefaults() async throws {
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        let defaults = scratch.defaults
        let draw = DailyDraw(
            day: 20_796,
            presses: 2,
            pinned: PinnedSuggestion(kind: .forgotten, songID: "a", reason: SuggestionReason(playCount: 4, lastPlayedAt: SongFixture.now)),
        )

        UserDefaultsDailyDrawStorage(defaults: defaults).save(draw)

        #expect(UserDefaultsDailyDrawStorage(defaults: defaults).load() == draw)
        // Écrit dans le dossier du test, que `remove()` efface : rien ne
        // reste dans les préférences de l'utilisateur. La relecture vient de
        // la copie en mémoire ; le fichier, `UserDefaults` l'écrit quand il
        // veut : on l'attend, deux secondes au plus, plutôt que de forcer
        // l'écriture par `synchronize()`, que le code de l'app n'appelle pas.
        for _ in 0..<40 where !FileManager.default.fileExists(atPath: scratch.plist.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(FileManager.default.fileExists(atPath: scratch.plist.path))
    }

    /// Un tirage illisible vaut « aucun tirage », pas une panne.
    @Test func readsAnUnreadableDrawAsNone() throws {
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        let defaults = scratch.defaults
        defaults.set(Data("pas du JSON".utf8), forKey: "suggestion.dailyDraw")

        #expect(UserDefaultsDailyDrawStorage(defaults: defaults).load() == nil)
    }

    /// Un nombre d'appuis qu'aucun appui n'a pu écrire — un fichier abîmé —
    /// vaut « aucun tirage » : relu tel quel, `day + presses` déborderait et
    /// ferait planter l'accueil à chaque calcul.
    @Test(arguments: [-1, DailyDraw.maximumPresses + 1, Int.max])
    func readsAnImpossiblePressCountAsNone(presses: Int) throws {
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        let defaults = scratch.defaults
        defaults.set(try JSONEncoder().encode(DailyDraw(day: today, presses: presses)), forKey: "suggestion.dailyDraw")

        #expect(UserDefaultsDailyDrawStorage(defaults: defaults).load() == nil)
    }

    /// Le plus grand nombre d'appuis qu'`afterPress` écrit se relit.
    @Test func readsTheLargestPressCount() throws {
        let scratch = try ScratchDefaults()
        defer { scratch.remove() }
        let defaults = scratch.defaults
        let draw = DailyDraw(day: today, presses: DailyDraw.maximumPresses)
        defaults.set(try JSONEncoder().encode(draw), forKey: "suggestion.dailyDraw")

        #expect(UserDefaultsDailyDrawStorage(defaults: defaults).load() == draw)
    }
}

/// De vraies préférences, dans un dossier temporaire propre au test.
///
/// Une suite nommée irait dans les préférences de l'utilisateur
/// (`~/Library/Preferences` sous le harnais lancé sur un Mac), et
/// `removePersistentDomain` en vide les clés sans effacer le fichier : chaque
/// test y laissait un plist. Nommée par un chemin absolu, la suite s'écrit à
/// ce chemin (`<dossier>/defaults.plist`) ; effacer le dossier efface tout.
/// Le stockage passe toujours par `UserDefaults` et son plist, comme dans
/// l'application.
private struct ScratchDefaults {

    let folder: URL
    let defaults: UserDefaults

    /// Le fichier où la suite s'écrit.
    var plist: URL { folder.appendingPathComponent("defaults.plist") }

    init() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DailySuggestionStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = try #require(UserDefaults(suiteName: folder.appendingPathComponent("defaults").path))
    }

    func remove() {
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Un stockage qui ne retient rien : une écriture toujours perdue.
private final class ForgetfulStorage: DailyDrawStorage {
    func load() -> DailyDraw? { nil }
    func save(_ draw: DailyDraw?) {}
}
