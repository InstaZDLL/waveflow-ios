import Foundation
import Testing
@testable import WaveFlow

/// Les mots de la bande (S15) : la formule du choix au chiffre près, les
/// phrases d'Android au tutoiement, et la ligne courte de l'accueil.
///
/// Les morceaux s'appellent « a » et « b » : leur clé (`labelKey`) vaut 97 et
/// 98, ce qui rend chaque tournure attendue calculable à la main par
/// `((j + e) × 7 + clé × 13 + sel) mod n + 1`.
struct SuggestionLabelsTests {

    /// Le 26 novembre 2026 à midi UTC.
    private let november26 = Date(timeIntervalSince1970: 1_795_694_400)

    private func suggestion(
        _ kind: SuggestionKind,
        id: String = "a",
        artist: String? = "Nina Simone",
        reason: SuggestionReason,
    ) -> Suggestion {
        Suggestion(kind: kind, song: SongFixture.song(id, artist: artist), reason: reason)
    }

    private func reasonText(_ suggestion: Suggestion) -> String? {
        suggestion.reasonText(day: 20_000, presses: 0, timeZone: .gmt)
    }

    // MARK: - La formule (S15)

    /// Les vecteurs d'Android : positive même pour une clé négative.
    @Test func followsTheDesktopFormula() {
        // 140 000 + 13 = 140 013, multiple de 3.
        #expect(SuggestionLabels.phrasing(day: 20_000, presses: 0, key: 1, salt: 0, count: 3) == 1)
        // 140 000 − 13 = 139 987, reste 1.
        #expect(SuggestionLabels.phrasing(day: 20_000, presses: 0, key: -1, salt: 0, count: 3) == 2)
        // −700 000 + 13 + 1 = −699 986 : ramené à 1.
        #expect(SuggestionLabels.phrasing(day: -100_000, presses: 0, key: 1, salt: 1, count: 3) == 2)
    }

    /// La clé d'un morceau est l'empreinte `String.hashCode` de Java : fixée
    /// par sa définition, la même à chaque lancement — ce que `hashValue`
    /// ne garantit pas.
    @Test func keysASongByTheJavaHashOfItsIdentifier() {
        #expect(SongFixture.song("a").labelKey == 97)
        #expect(SongFixture.song("hello").labelKey == 99_162_322)
        // Débordement sur 32 bits, comme Java : négatif.
        #expect(SongFixture.song("Nayeon/Im Nayeon/pop.m4a").labelKey == -849_580_873)
        #expect(SongFixture.song("").labelKey == 0)
    }

    // MARK: - Les sortes

    @Test func changesTheKindPhrasingWithPresses() {
        let forgotten = suggestion(.forgotten, reason: SuggestionReason(playCount: 3))

        // 140 000 + 1 261 = 141 261, multiple de 3.
        #expect(forgotten.kindLabel(day: 20_000, presses: 0) == "Tu l'adorais")
        // 141 268, reste 1.
        #expect(forgotten.kindLabel(day: 20_000, presses: 1) == "Un favori un peu oublié")
    }

    // MARK: - Les raisons

    @Test func aForgottenSongTellsItsPlaysAndTheMonthOfTheLast() {
        func reason(_ id: String, _ plays: Int) -> String? {
            reasonText(suggestion(.forgotten, id: id, reason: SuggestionReason(playCount: plays, lastPlayedAt: november26)))
        }

        #expect(reason("a", 4) == "4 écoutes · dernière écoute en novembre 2026")
        #expect(reason("a", 1) == "1 écoute · dernière écoute en novembre 2026")
        #expect(reason("b", 4) == "Écouté 4 fois, la dernière en novembre 2026")
    }

    /// Les milliers séparés par une espace insécable, dans les deux
    /// tournures : un « 1031 écoutes » détonnerait à côté des comptes que
    /// `formatCount` écrit ailleurs dans l'interface.
    @Test func aForgottenSongGroupsThousandsOfPlays() {
        func reason(_ id: String, _ plays: Int) -> String? {
            reasonText(suggestion(.forgotten, id: id, reason: SuggestionReason(playCount: plays, lastPlayedAt: november26)))
        }

        #expect(reason("a", 1_031) == "1\u{00A0}031 écoutes · dernière écoute en novembre 2026")
        #expect(reason("b", 1_031) == "Écouté 1\u{00A0}031 fois, la dernière en novembre 2026")
    }

    /// La règle des milliers est écrite deux fois — `Model/` n'importe pas
    /// `UI/` — : les deux copies rendent le même texte.
    @Test(arguments: [0, 7, 999, 1_000, 1_031, 12_345, 1_234_567, -1_031])
    func countsLikeTheInterface(_ value: Int) {
        #expect(SuggestionLabels.count(value) == formatCount(value))
    }

    @Test(arguments: [
        (0, "0"), (999, "999"), (1_000, "1\u{00A0}000"), (12_345, "12\u{00A0}345"),
        (1_234_567, "1\u{00A0}234\u{00A0}567"), (-1_000, "-1\u{00A0}000"),
    ])
    func groupsCountsByThousands(value: Int, text: String) {
        #expect(SuggestionLabels.count(value) == text)
    }

    /// Plutôt rien qu'une phrase qui s'arrête sur « en ».
    @Test func aForgottenSongWithoutDateHasNoReason() {
        #expect(reasonText(suggestion(.forgotten, reason: SuggestionReason(playCount: 4))) == nil)
    }

    @Test func inTheSpiritNamesTheRecentArtist() {
        func reason(_ id: String) -> String? {
            reasonText(suggestion(.inTheSpirit, id: id, reason: SuggestionReason(anchorArtist: "Nina Simone")))
        }

        #expect(reason("a") == "Dans l'esprit de Nina Simone")
        #expect(reason("b") == "Parce que tu écoutes Nina Simone en ce moment")
    }

    @Test func aNeverPlayedSongNamesTheListenedArtistElseTheAdditionElseNothing() {
        func neverPlayed(_ artist: String?, plays: Int, addedAt: Date?) -> Suggestion {
            suggestion(.neverPlayed, artist: artist, reason: SuggestionReason(artistPlayCount: plays, addedAt: addedAt))
        }

        #expect(reasonText(neverPlayed("Nina Simone", plays: 5, addedAt: november26)) == "De Nina Simone, que tu écoutes souvent")
        // Un artiste jamais écouté : la date d'ajout.
        #expect(
            reasonText(neverPlayed("Nina Simone", plays: 0, addedAt: november26))
                == "Dans ta bibliothèque depuis le 26 novembre 2026, toujours pas écouté",
        )
        // Un artiste inconnu ne se nomme pas, même écouté.
        #expect(
            reasonText(neverPlayed(nil, plays: 5, addedAt: november26))
                == "Dans ta bibliothèque depuis le 26 novembre 2026, toujours pas écouté",
        )
        // Un morceau non daté n'a pas de raison.
        #expect(reasonText(neverPlayed(nil, plays: 0, addedAt: nil)) == nil)
    }

    @Test func onlyTheAdditionReasonIsReasonedByAddition() {
        func byAddition(_ artist: String?, plays: Int, addedAt: Date?, kind: SuggestionKind) -> Bool {
            suggestion(kind, artist: artist, reason: SuggestionReason(artistPlayCount: plays, addedAt: addedAt)).isReasonedByAddition
        }

        #expect(!byAddition(nil, plays: 0, addedAt: nil, kind: .neverPlayed))
        #expect(!byAddition("Nina Simone", plays: 5, addedAt: november26, kind: .neverPlayed))
        #expect(byAddition("Nina Simone", plays: 0, addedAt: november26, kind: .neverPlayed))
        #expect(byAddition(nil, plays: 5, addedAt: november26, kind: .neverPlayed))
        // Une autre sorte ne parle jamais de sa date d'ajout.
        #expect(!byAddition("Nina Simone", plays: 0, addedAt: november26, kind: .forgotten))
    }

    // MARK: - La ligne de la bande

    /// La raison courte de la spec : « Jamais écouté · ajouté le 28 nov. »,
    /// la date insécable.
    @Test func shortensTheAdditionReason() {
        let band = SuggestionBand(
            suggestion(.neverPlayed, reason: SuggestionReason(artistPlayCount: 0, addedAt: november26)),
            day: 20_000,
            presses: 0,
            timeZone: .gmt,
        )

        #expect(band.line(recentlyPlayed: []) == "Jamais écouté · ajouté le 26\u{00A0}nov.")
    }

    /// Les autres raisons sont déjà courtes : elles restent entières.
    @Test func keepsTheOtherReasonsWhole() {
        let band = SuggestionBand(
            suggestion(.inTheSpirit, reason: SuggestionReason(anchorArtist: "Nina Simone")),
            day: 20_000,
            presses: 0,
            timeZone: .gmt,
        )

        // Sorte : 141 261 mod 3 = 0, première tournure.
        #expect(band.line(recentlyPlayed: []) == "Dans la lignée de tes écoutes · Dans l'esprit de Nina Simone")
    }

    /// Un *Jamais écouté* qu'on vient d'écouter ne se dit plus ainsi.
    @Test func saysPlayedRecentlyOnceANeverPlayedSongIsPlayed() {
        let band = SuggestionBand(
            suggestion(.neverPlayed, reason: SuggestionReason(addedAt: november26)),
            day: 20_000,
            presses: 0,
            timeZone: .gmt,
        )

        #expect(band.line(recentlyPlayed: ["a"]) == "Écouté récemment")
    }

    /// La teinte de la pochette de secours vient de la même graine qu'Android.
    @Test func seedsTheFallbackArtworkLikeAndroid() {
        func band(album: String?) -> SuggestionBand {
            let song = SongFixture.song("a", title: "Titre", album: album)
            return SuggestionBand(Suggestion(kind: .neverPlayed, song: song, reason: SuggestionReason()), day: 0, presses: 0, timeZone: .gmt)
        }

        #expect(band(album: "Album").artworkSeed == "Album")
        #expect(band(album: nil).artworkSeed == "Titre")
    }
}
