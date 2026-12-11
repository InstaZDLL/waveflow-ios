import Foundation
import Testing
@testable import WaveFlow

/// Les règles de l'accueil : le salut et ses paliers, ce que contient
/// l'appareil, et quels blocs paraissent — portage de `HomeRulesTest`,
/// `ResolvedResumeTest` et des tests du salut d'Android.
struct HomeRulesTests {

    // MARK: - Fixtures

    /// Une écoute par morceau, la première de la liste étant la plus récente.
    private func history(_ ids: [String]) -> [PlayHistoryEntry] {
        ids.enumerated().map { index, id in
            PlayHistoryEntry(songID: id, lastPlayedAt: SongFixture.day(-Double(index)), playCount: 1)
        }
    }

    /// Trois albums datés (C le plus récent), et un titre seul non daté.
    private let library = SongFixture.library([
        SongFixture.song("a1", artist: "Ana", album: "A", addedAt: SongFixture.day(-3)),
        SongFixture.song("a2", artist: "Ana", album: "A", addedAt: SongFixture.day(-3)),
        SongFixture.song("b1", artist: "Bo", album: "B", addedAt: SongFixture.day(-2)),
        SongFixture.song("c1", artist: "Cy", album: "C", addedAt: SongFixture.day(-1)),
        SongFixture.song("d1", artist: "Di", album: "D"),
    ])

    private func compose(
        _ library: Library? = nil,
        history ids: [String] = [],
        historyIsLoading: Bool = false,
        nowPlaying: Song? = nil,
        band: SuggestionBand? = nil,
        playlists: PlaylistListing = .empty,
    ) -> HomeContent {
        HomeContent.compose(
            library: library ?? self.library,
            history: history(ids),
            historyIsLoading: historyIsLoading,
            nowPlaying: nowPlaying,
            band: band,
            playlists: playlists,
        )
    }

    /// La suggestion du jour que tirerait [library] sans historique : un
    /// *Jamais écouté*.
    private func band(in library: Library) throws -> SuggestionBand {
        let drawn = DailySuggestion.draw(DailyDraw(day: 0), library: library, history: [], now: SongFixture.now)
        let suggestion = try #require(drawn.suggestion)
        return SuggestionBand(suggestion, day: 0, presses: 0, timeZone: .gmt)
    }

    private func song(_ id: String) -> Song { library.songsByID[id]! }

    // MARK: - Le salut

    @Test(arguments: [
        (0, "Bonne nuit"), (4, "Bonne nuit"), (5, "Bonjour"), (17, "Bonjour"),
        (18, "Bonsoir"), (22, "Bonsoir"), (23, "Bonne nuit"),
    ])
    func greetsByTheHour(hour: Int, expected: String) {
        #expect(HomeGreeting.text(forHour: hour) == expected)
    }

    private var paris: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        return calendar
    }

    private func paris(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 12) -> Date {
        paris.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
    }

    /// Le salut se lit dans le fuseau de l'utilisateur, pas en UTC : 18 h 30 à
    /// Paris, c'est 17 h 30 UTC.
    @Test func readsTheHourInTheUsersTimeZone() {
        #expect(HomeGreeting.text(at: paris(10, 18, 30), calendar: paris) == "Bonsoir")
    }

    @Test(arguments: [
        // De l'heure lue au prochain palier.
        ((10, 4, 30), (10, 5)),
        ((10, 12, 0), (10, 18)),
        ((10, 18, 15), (10, 23)),
        // Après 23 h, minuit : les paliers du lendemain se calculent de là.
        ((10, 23, 30), (11, 0)),
    ])
    func waitsUntilTheNextStep(from: (Int, Int, Int), to: (Int, Int)) {
        let next = HomeGreeting.nextChange(after: paris(from.0, from.1, from.2), calendar: paris)
        #expect(next == paris(to.0, to.1))
    }

    /// À l'heure pile d'un palier, c'est le suivant qui vient : l'écran
    /// n'attend pas zéro seconde en boucle.
    @Test func waitsStrictlyAfterTheCurrentStep() {
        #expect(HomeGreeting.nextChange(after: paris(10, 5), calendar: paris) == paris(10, 18))
    }

    /// Le jour du passage à l'heure d'hiver a 25 heures : 5 h tombe quand
    /// même à 5 h, pas une heure trop tôt.
    @Test func followsTheClockAcrossADaylightSavingChange() {
        let next = HomeGreeting.nextChange(after: paris(25, 1, month: 10), calendar: paris)
        #expect(paris.component(.hour, from: next) == 5)
        #expect(next.timeIntervalSince(paris(25, 1, month: 10)) == 5 * 3600)
    }

    @Test func summarisesWhatTheDeviceHolds() {
        #expect(HomeGreeting.summary(of: library) == "5 titres · 4 albums sur l'appareil")
        let one = SongFixture.library([SongFixture.song("x")])
        #expect(HomeGreeting.summary(of: one) == "1 titre · 1 album sur l'appareil")
        #expect(HomeGreeting.summary(of: SongFixture.library([])) == nil)
    }

    // MARK: - L'état de la bibliothèque

    @Test func waitsForTheFirstRead() {
        let content = compose(Library(isLoading: true))
        #expect(content.status == .loading)
        #expect(content.shelves.isEmpty)
        #expect(content.module == nil)
    }

    /// « Réessayer » après un scan en échec relit une bibliothèque vidée : la
    /// page attend, mais ce que tient le lecteur joue encore (S26).
    @Test func keepsWhatPlaysWhileTheLibraryReloads() {
        let content = compose(Library(isLoading: true), nowPlaying: song("a1"))
        #expect(content.status == .loading)
        #expect(content.module == .nowPlaying(song("a1")))
        #expect(content.shelves.isEmpty)
    }

    /// Une relecture garde la page : la bibliothèque déjà lue reste à l'écran.
    @Test func keepsThePageDuringARefresh() {
        let refreshing = Library(isLoading: true, songs: library.songs)
        #expect(compose(refreshing).status == .ready)
    }

    @Test func saysAnEmptyLibraryWithoutBlocks() {
        let content = compose(SongFixture.library([]), history: ["a1"])
        #expect(content.status == .empty)
        #expect(content.module == nil)
        #expect(content.summary == nil)
        #expect(content.shelves.isEmpty)
    }

    /// Une bibliothèque illisible ne propose rien à relancer — ni reprise ni
    /// suggestion —, mais ce que tient le lecteur joue quand même.
    @Test func keepsOnlyWhatPlaysWhenTheLibraryFails() throws {
        let failed = Library(isLoading: false, songs: library.songs, errorMessage: "Dossier illisible")
        let content = compose(failed, history: ["a1"], nowPlaying: song("b1"), band: try band(in: library))

        #expect(content.status == .failed("Dossier illisible"))
        #expect(content.module == .nowPlaying(song("b1")))
        #expect(content.suggestion == nil)
        #expect(content.recentlyPlayed.isEmpty)
    }

    // MARK: - Le module de lecture

    /// Un morceau chargé passe avant la reprise : le module ne confond jamais
    /// les deux.
    @Test func showsWhatThePlayerHoldsFirst() {
        #expect(compose(history: ["a1"], nowPlaying: song("c1")).module == .nowPlaying(song("c1")))
    }

    @Test func resumesTheLastPlayWhenNothingIsLoaded() throws {
        guard case .resume(let resume) = compose(history: ["b1", "a1"]).module else {
            Issue.record("pas de reprise")
            return
        }
        #expect(resume.song.id == "b1")
        #expect(resume.album?.title == "B")
    }

    @Test func offersToStartWithoutHistory() {
        #expect(compose().module == .start)
        // Une écoute dont le fichier a disparu ne se reprend pas.
        #expect(compose(history: ["effacé"]).module == .start)
    }

    /// Tant que l'historique se lit, le module se tait plutôt que de montrer
    /// *Au hasard* juste avant la reprise.
    @Test func staysQuietWhileTheHistoryLoads() {
        #expect(compose(historyIsLoading: true).module == nil)
        #expect(compose(historyIsLoading: true, nowPlaying: song("a1")).module == .nowPlaying(song("a1")))
    }

    // MARK: - L'état de la carte de lecture

    @Test func saysListeningWhilePlaying() {
        let state = HomeListening.of(isPlaying: true, reachedEnd: false, upcomingCount: 3, repeatMode: .off)
        #expect(state == .playing)
        #expect(state.label == "En écoute")
    }

    /// Le dernier morceau joué jusqu'au bout, sans répétition ni suite.
    @Test func saysFinishedOnceTheQueueRanOut() {
        let state = HomeListening.of(isPlaying: false, reachedEnd: true, upcomingCount: 0, repeatMode: .off)
        #expect(state == .finished)
        #expect(state.label == "Écoute terminée")
    }

    /// Une pause n'est pas une fin, même sur le dernier morceau.
    @Test func saysPausedWhenStoppedBeforeTheEnd() {
        let state = HomeListening.of(isPlaying: false, reachedEnd: false, upcomingCount: 0, repeatMode: .off)
        #expect(state == .paused)
        #expect(state.label == "En pause")
    }

    /// Ce qui change après la fin se relit : une répétition allumée ferait
    /// repartir la file, et l'aléatoire rebâti remet des morceaux devant.
    @Test(arguments: [(0, RepeatMode.all), (0, .one), (2, .off)])
    func saysPausedWhenSomethingWouldStillPlay(upcomingCount: Int, repeatMode: RepeatMode) {
        let state = HomeListening.of(isPlaying: false, reachedEnd: true, upcomingCount: upcomingCount, repeatMode: repeatMode)
        #expect(state == .paused)
    }

    /// Relancé après la fin, le dernier morceau rejoue : en écoute, avant que
    /// le lecteur ait oublié la fin.
    @Test func saysListeningWhenPlayedAgainAfterTheEnd() {
        #expect(HomeListening.of(isPlaying: true, reachedEnd: true, upcomingCount: 0, repeatMode: .off) == .playing)
    }

    // MARK: - Écoutés récemment

    /// L'album de la reprise est déjà sur sa carte : la rangée ne le répète
    /// pas.
    @Test func leavesTheResumedAlbumOutOfTheRow() {
        #expect(compose(history: ["b1", "a1", "b1"]).recentlyPlayed.map(\.title) == ["A"])
    }

    /// Un morceau chargé cache la reprise : son album revient dans la rangée.
    @Test func bringsTheResumedAlbumBackWhenSomethingPlays() {
        let content = compose(history: ["b1", "a1"], nowPlaying: song("c1"))
        #expect(content.recentlyPlayed.map(\.title) == ["B", "A"])
    }

    // MARK: - Ajouts récents

    /// Les plus récents d'abord, et seulement ceux qui sont datés.
    @Test func showsDatedAlbumsNewestFirst() {
        #expect(compose().recentlyAdded.map(\.title) == ["C", "B", "A"])
    }

    @Test func boundsTheRecentlyAddedRow() {
        let many = SongFixture.library((0..<10).map {
            SongFixture.song("s\($0)", album: "Album \($0)", addedAt: SongFixture.day(-Double($0)))
        })
        let titles = compose(many).recentlyAdded.map(\.title)
        #expect(titles == (0..<HomeContent.recentlyAddedCount).map { "Album \($0)" })
    }

    // MARK: - Les étagères

    @Test func countsEachShelfInLibraryOrder() {
        let shelves = compose(playlists: .list(count: 2)).shelves
        #expect(shelves.map(\.category) == [.albums, .artists, .songs, .playlists])
        #expect(shelves.map(\.count) == ["4 albums", "4 artistes", "5 titres", "2 playlists"])
    }

    /// Les playlists se comptent dès leur première lecture finie, zéro
    /// compris ; pas avant, et pas quand elles sont illisibles.
    @Test func countsPlaylistsOnceRead() {
        #expect(compose(playlists: .empty).shelves.last?.count == "0 playlist")
        #expect(compose(playlists: .loading).shelves.last?.count == nil)
        #expect(compose(playlists: .failed("Illisible")).shelves.last?.count == nil)
    }

    /// Trois images au plus : les derniers albums arrivés, trois artistes,
    /// les pochettes de titres d'albums différents.
    @Test func showsEachShelfByWhatItHolds() {
        let shelves = compose().shelves
        #expect(shelves[0].pictures == [
            .cover(nil, seed: "C"), .cover(nil, seed: "B"), .cover(nil, seed: "A"),
        ])
        #expect(shelves[1].pictures.count == HomeShelf.previewCount)
        #expect(shelves[1].pictures.first == .portrait(name: "Ana", nil))
        // a1 et a2 partagent l'album A : une seule image pour les deux.
        #expect(shelves[2].pictures == [
            .cover(nil, seed: "A"), .cover(nil, seed: "B"), .cover(nil, seed: "C"),
        ])
        #expect(shelves[3].pictures.isEmpty)
    }

    // MARK: - La suggestion

    @Test func showsTheSuggestionWithItsLine() throws {
        let band = try band(in: library)
        let suggestion = try #require(compose(band: band).suggestion)
        #expect(suggestion.band == band)
        #expect(suggestion.line == band.line(recentlyPlayed: []))
    }

    /// La carte qui montre déjà le morceau suggéré le garde pour elle.
    @Test func hidesTheSuggestionShownByTheCard() throws {
        let band = try band(in: library)
        let id = band.song.id
        let other = library.songs.first { $0.id != id }!

        #expect(compose(nowPlaying: song(id), band: band).suggestion == nil)
        #expect(compose(history: [id], band: band).suggestion == nil)
        // Un autre morceau chargé cache la reprise : la suggestion revient.
        #expect(compose(history: [id], nowPlaying: other, band: band).suggestion != nil)
    }

    /// Un morceau que la bibliothèque n'a plus ne se lancerait pas.
    @Test func dropsASuggestionNoLongerInTheLibrary() throws {
        let band = try band(in: library)
        let without = SongFixture.library(library.songs.filter { $0.id != band.song.id })
        #expect(compose(without, band: band).suggestion == nil)
    }

    /// Écouté parmi les écoutes récentes, un *Jamais écouté* se dit « Écouté
    /// récemment » — reprise comprise.
    @Test func saysASuggestionPlayedSinceTheDraw() throws {
        let band = try band(in: library)
        let other = library.songs.first { $0.id != band.song.id }!
        let content = compose(history: [other.id, band.song.id], band: band)
        #expect(content.suggestion?.line == SuggestionLabels.playedSince)
    }

    /// Seules les écoutes que l'accueil montre comptent, pas tout
    /// l'historique.
    @Test func readsOnlyTheRecentPlays() {
        let ids = (0...Library.recentPlays).map { _ in "a1" } + ["c1"]
        #expect(HomeContent.recentlyPlayedIDs(history(ids), in: library) == ["a1"])
        #expect(HomeContent.recentlyPlayedIDs(history(["effacé", "b1"]), in: library) == ["b1"])
    }

    // MARK: - Mise en page

    /// Deux tuiles et le bord d'une troisième, bornées de 132 à 200 pt : la
    /// largeur moins la gouttière de tête et deux espacements de 12 pt.
    @Test func sizesCarouselTiles() {
        #expect(HomeLayout.tileWidth(forWidth: 402, gutter: 24) == (402 - 24 - 24) / 2.35)
        // Une gouttière qui n'est pas égale aux deux espacements : seule la
        // gouttière de tête compte, pas celle de fin.
        // 390 − 20 − 2 × 12 = 346 ; retirer deux gouttières donnerait 350.
        let share: Double = 346
        #expect(HomeLayout.tileWidth(forWidth: 390, gutter: 20) == share / 2.35)
        #expect(HomeLayout.tileWidth(forWidth: 320, gutter: 20) == 132)
        #expect(HomeLayout.tileWidth(forWidth: 840, gutter: 24) == 200)
    }

    /// Aux tailles d'accessibilité, une tuile pleine et le bord de la
    /// suivante : assez large pour qu'un titre ne se coupe pas au milieu d'un
    /// mot.
    @Test func widensCarouselTilesForAccessibilitySizes() {
        // 402 − 20 − 12 = 370, pour 1,35 tuile.
        let share: Double = 370
        #expect(HomeLayout.tileWidth(forWidth: 402, gutter: 20, accessibilitySize: true) == share / 1.35)
        #expect(HomeLayout.tileWidth(forWidth: 402, gutter: 20, accessibilitySize: true)
            > HomeLayout.tileWidth(forWidth: 402, gutter: 20))
        #expect(HomeLayout.tileWidth(forWidth: 160, gutter: 16, accessibilitySize: true) == 132)
        #expect(HomeLayout.tileWidth(forWidth: 840, gutter: 24, accessibilitySize: true) == 320)
    }
}

/// Le thème choisi dans les réglages.
struct ThemeChoiceTests {

    @Test func offersSystemLightAndDark() {
        #expect(ThemeChoice.allCases.map(\.label) == ["Système", "Clair", "Sombre"])
    }

    /// La valeur brute est ce qu'enregistre `UserDefaults` : la changer ferait
    /// revenir chaque installation au thème du système.
    @Test func keepsItsStoredValues() {
        #expect(ThemeChoice.allCases.map(\.rawValue) == ["system", "light", "dark"])
        #expect(ThemeChoice.storageKey == "theme")
    }
}
