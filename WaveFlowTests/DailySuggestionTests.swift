import Foundation
import Testing
@testable import WaveFlow

/// Les sortes de la suggestion du jour sur la bibliothèque de l'appareil (S4
/// à S9, S13), portées de `SuggestionDuJourTest.kt` d'Android.
///
/// Les identifiants de morceaux sont des nombres sur deux chiffres : leur
/// ordre de chaîne est celui des nombres, comme les identifiants du
/// `MediaStore` qu'Android départage.
struct DailySuggestionTests {

    private let now = SongFixture.now

    private func song(
        _ id: String,
        artist: String? = "Artiste",
        album: String? = nil,
        addedAt: Date? = nil,
    ) -> Song {
        // Un album par morceau sauf mention : la suggestion n'en dépend pas,
        // et l'on évite qu'un regroupement fortuit ne fausse un cas.
        SongFixture.song(id, artist: artist, album: album ?? "Album \(id)", addedAt: addedAt)
    }

    private func library(_ songs: Song...) -> Library { SongFixture.library(songs) }

    /// Une entrée : [plays] écoutes, la dernière il y a [daysAgo] jours.
    private func listen(_ id: String, daysAgo: Double, plays: Int = 1) -> PlayHistoryEntry {
        PlayHistoryEntry(songID: id, lastPlayedAt: SongFixture.day(-daysAgo), playCount: plays)
    }

    private func shortlist(_ kind: SuggestionKind, _ library: Library, _ history: [PlayHistoryEntry]) -> [Suggestion] {
        DailySuggestion.shortlist(kind, library: library, history: history, now: now)
    }

    // MARK: - Oublié (S5)

    @Test func aForgottenSongWasPlayedThreeTimesAndNotForSixtyDays() throws {
        let history = [
            listen("01", daysAgo: 61, plays: 3),
            // Deux écoutes ne font pas un favori.
            listen("02", daysAgo: 200, plays: 2),
            // Écouté le mois dernier : pas encore oublié.
            listen("03", daysAgo: 59, plays: 10),
        ]

        let forgotten = shortlist(.forgotten, library(song("01"), song("02"), song("03"), song("04")), history)

        #expect(forgotten.map(\.song.id) == ["01"])
        #expect(try #require(forgotten.first).reason == SuggestionReason(playCount: 3, lastPlayedAt: SongFixture.day(-61)))
    }

    @Test func forgottenSongsRankByPlaysThenOldestTwoPerArtist() {
        let songs = library(
            song("01", artist: "Sept"), song("02", artist: "Sept"), song("03", artist: "Sept"),
            song("04", artist: "Huit"),
            song("05", artist: "Neuf"), song("06", artist: "Neuf"),
        )
        let history = [
            listen("01", daysAgo: 100, plays: 9),
            listen("02", daysAgo: 100, plays: 8),
            // Le troisième de « Sept » vient juste après, mais l'artiste a déjà
            // ses deux places.
            listen("03", daysAgo: 100, plays: 7),
            listen("04", daysAgo: 100, plays: 5),
            // À égalité d'écoutes, la dernière écoute la plus ancienne d'abord,
            // puis l'identifiant.
            listen("06", daysAgo: 90, plays: 5),
            listen("05", daysAgo: 300, plays: 5),
        ]

        #expect(shortlist(.forgotten, songs, history).map(\.song.id) == ["01", "02", "05", "04", "06"])
    }

    /// Un morceau effacé depuis n'est pas suggéré, même très écouté.
    @Test func aSongNoLongerInTheLibraryIsNotSuggested() {
        let songs = library(song("01"))
        let history = [listen("42", daysAgo: 100, plays: 9)]

        #expect(shortlist(.forgotten, songs, history).isEmpty)
        #expect(shortlist(.neverPlayed, songs, history).map(\.song.id) == ["01"])
    }

    /// E6 : les fichiers sans artiste ne se partagent pas deux places.
    @Test func songsWithoutArtistAreNeverCapped() {
        let songs = library(song("01", artist: nil), song("02", artist: "  "), song("03", artist: nil))
        let history = ["01", "02", "03"].map { listen($0, daysAgo: 100, plays: 5) }

        #expect(shortlist(.forgotten, songs, history).count == 3)
    }

    // MARK: - Dans l'esprit (S6)

    @Test func inTheSpiritComesFromTheFiveArtistsMostPlayedThesePastTwoWeeks() throws {
        // Trois morceaux par artiste : 10, 11, 12 de l'artiste 1 ; 20, 21, 22
        // de l'artiste 2…
        let songs = (1...7).flatMap { artist in
            (0...2).map { rank in song("\(artist)\(rank)", artist: "Artiste \(artist)") }
        }
        var history = [listen("10", daysAgo: 1), listen("11", daysAgo: 2)]
        // Les artistes 2 à 7 ont un morceau chacun cette semaine : à égalité,
        // les plus petits identifiants d'artiste passent, 6 et 7 restent dehors.
        history += (2...7).map { listen("\($0)0", daysAgo: 3) }
        // Il y a trois semaines : hors de la fenêtre.
        history.append(listen("71", daysAgo: 21))

        let spirit = shortlist(.inTheSpirit, SongFixture.library(songs), history)

        // De chacun des artistes 1 à 5, les morceaux pas entendus depuis
        // trente jours, par identifiant, deux au plus.
        #expect(spirit.map(\.song.id) == ["12", "21", "22", "31", "32", "41", "42", "51", "52"])
        #expect(spirit[1].reason.anchorArtist == "Artiste 2")
        #expect(spirit.allSatisfy { $0.kind == .inTheSpirit })
    }

    @Test func inTheSpiritTakesBackASongHeardOverThirtyDaysAgo() {
        let songs = library(song("01"), song("02"), song("03"))
        let history = [listen("01", daysAgo: 2), listen("02", daysAgo: 29), listen("03", daysAgo: 31)]

        #expect(shortlist(.inTheSpirit, songs, history).map(\.song.id) == ["03"])
    }

    /// L'artiste est celui du regroupement : un featuring ne fait pas un
    /// artiste récent de plus, et l'ancre se nomme sans ses invités.
    @Test func inTheSpiritNamesTheCollectionArtist() throws {
        let songs = library(song("01", artist: "NAYEON, Felix"), song("02", artist: "NAYEON"))
        let history = [listen("01", daysAgo: 1)]

        let spirit = try #require(shortlist(.inTheSpirit, songs, history).first)

        #expect(spirit.song.id == "02")
        #expect(spirit.reason.anchorArtist == "NAYEON")
    }

    // MARK: - Jamais écouté (S7)

    @Test func oneNeverPlayedPerArtistTheLatestAddedListenedArtistsFirst() {
        let songs = library(
            // « Un », écouté cinq fois : son dernier ajouté jamais lancé.
            song("01", artist: "Un", addedAt: SongFixture.day(-9)),
            song("02", artist: "Un", addedAt: SongFixture.day(-7)),
            song("03", artist: "Un", addedAt: SongFixture.day(-8)),
            // « Deux », jamais écouté, ajouté plus récemment.
            song("04", artist: "Deux", addedAt: SongFixture.day(-1)),
            // Deux fichiers sans artiste : chacun son groupe.
            song("05", artist: nil, addedAt: SongFixture.day(-5)),
            song("06", artist: nil, addedAt: SongFixture.day(-6)),
        )
        let history = [listen("01", daysAgo: 1, plays: 5)]

        let never = shortlist(.neverPlayed, songs, history)

        #expect(never.map(\.song.id) == ["02", "04", "05", "06"])
        #expect(never.first?.reason == SuggestionReason(artistPlayCount: 5, addedAt: SongFixture.day(-7)))
        #expect(never.dropFirst().first?.reason == SuggestionReason(artistPlayCount: 0, addedAt: SongFixture.day(-1)))
    }

    /// Un morceau non daté passe après les datés, et sa raison n'a pas de date.
    @Test func anUndatedSongComesAfterDatedOnes() {
        let songs = library(song("01", artist: nil, addedAt: nil), song("02", artist: nil, addedAt: SongFixture.day(-400)))

        let never = shortlist(.neverPlayed, songs, [])

        #expect(never.map(\.song.id) == ["02", "01"])
        #expect(never.last?.reason.addedAt == nil)
    }

    // MARK: - Le tirage

    @Test func drawsTheKindOfTheDayAtTheDrawnIndex() {
        let songs = SongFixture.library((10...39).map { song("\($0)", artist: "Artiste \($0)", addedAt: SongFixture.day(-Double($0))) })
        // Le jour 20 000 commence par Jamais écouté (S1).
        let drawn = DailySuggestion.draw(DailyDraw(day: 20_000), library: songs, history: [], now: now)

        let list = shortlist(.neverPlayed, songs, [])
        #expect(drawn.suggestion == list[DailyDrawing.pickIndex(count: list.count, day: 20_000, presses: 0, kind: .neverPlayed)])
        #expect(drawn.isComplete && !drawn.isPinned)
    }

    /// Le jour 20 001 commence par Oublié, que rien ne remplit ; Dans l'esprit
    /// non plus, sans écoute récente : c'est Jamais écouté qui répond.
    @Test func anEmptyKindFallsBackToTheNext() {
        let drawn = DailySuggestion.draw(DailyDraw(day: 20_001), library: library(song("01")), history: [], now: now)

        #expect(drawn.suggestion?.kind == .neverPlayed)
    }

    /// S9 : écouté aujourd'hui, il n'est plus « jamais écouté » ; il revient
    /// quand même, avec la raison de son tirage.
    @Test func thePinnedSuggestionComesBackEvenOncePlayed() {
        let pinned = PinnedSuggestion(kind: .neverPlayed, songID: "01", reason: SuggestionReason(artistPlayCount: 0, addedAt: SongFixture.day(-3)))

        let drawn = DailySuggestion.draw(
            DailyDraw(day: 20_000, pinned: pinned),
            library: library(song("01"), song("02")),
            history: [listen("01", daysAgo: 0)],
            now: now,
        )

        #expect(drawn.suggestion?.song.id == "01")
        #expect(drawn.suggestion?.reason == pinned.reason)
        #expect(drawn.isPinned)
    }

    @Test func aPinnedSongGoneFromTheLibraryIsDrawnAgain() {
        let pinned = PinnedSuggestion(kind: .forgotten, songID: "01", reason: SuggestionReason(playCount: 4))

        let drawn = DailySuggestion.draw(DailyDraw(day: 20_000, pinned: pinned), library: library(song("02")), history: [], now: now)

        #expect(drawn.suggestion?.song.id == "02")
        #expect(drawn.suggestion?.kind == .neverPlayed)
        #expect(!drawn.isPinned)
    }

    /// S13 : rien à suggérer, pas de bande.
    @Test func anEmptyLibraryHasNothingToSuggest() {
        let drawn = DailySuggestion.draw(DailyDraw(day: 20_000), library: library(), history: [listen("01", daysAgo: 100, plays: 9)], now: now)

        #expect(drawn.suggestion == nil)
        #expect(drawn.isComplete)
    }

    /// S8 : au premier chargement, la bibliothèque est vide sans l'être —
    /// rien n'est tiré, et rien ne s'épinglera.
    @Test func drawsNothingWhileTheLibraryFirstLoads() {
        let drawn = DailySuggestion.draw(DailyDraw(day: 20_000), library: Library(), history: [], now: now)

        #expect(drawn.suggestion == nil)
        #expect(!drawn.isComplete)
    }

    /// S26 : une bibliothèque illisible garde ses anciens morceaux, qui ne
    /// disent plus ce que l'appareil contient — ni eux ni l'épinglée ne
    /// sont proposés.
    @Test func drawsNothingFromAnUnreadableLibrary() {
        let unreadable = Library(isLoading: false, songs: [song("01")], errorMessage: "Illisible")
        let pinned = PinnedSuggestion(kind: .neverPlayed, songID: "01", reason: SuggestionReason())

        let drawn = DailySuggestion.draw(DailyDraw(day: 20_000, pinned: pinned), library: unreadable, history: [], now: now)

        #expect(drawn.suggestion == nil)
        #expect(!drawn.isComplete)
    }
}
