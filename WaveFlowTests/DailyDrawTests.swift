import Foundation
import Testing
@testable import WaveFlow

/// L'arithmétique du tirage contre les vecteurs du bureau, repris d'Android
/// (`TirageTest.kt`) : mêmes entrées, mêmes sorties. Les valeurs exactes ont
/// été calculées là-bas en compilant `kind_order`, `pick_index` et
/// `splitmix64` du bureau tels quels : c'est ce qui prouve le « au bit près »
/// de S3, et donc que les trois clients tirent le même morceau.
///
/// Puis l'épinglage du tirage (S9 à S11), repris de `TirageStoreTest.kt`.
struct DailyDrawTests {

    // MARK: - La rotation (S1)

    @Test func rotatesTheKindByDayAndByPress() {
        let a = DailyDrawing.kindOrder(day: 20_000, presses: 0)
        let b = DailyDrawing.kindOrder(day: 20_001, presses: 0)
        let c = DailyDrawing.kindOrder(day: 20_000, presses: 1)

        #expect(a[0] != b[0])
        #expect(b[0] == c[0])
        for order in [a, b, c] {
            #expect(Set(order) == Set(SuggestionKind.allCases) && order.count == 3)
        }
        // Trois appuis ramènent à la sorte du jour.
        #expect(DailyDrawing.kindOrder(day: 20_000, presses: 3)[0] == a[0])
    }

    /// Le modulo euclidien de Rust : jamais négatif, même avant 1970.
    @Test func ordersKindsLikeTheDesktopNegativeDaysIncluded() {
        #expect(DailyDrawing.kindOrder(day: 20_000, presses: 0) == [.neverPlayed, .forgotten, .inTheSpirit])
        #expect(DailyDrawing.kindOrder(day: 20_001, presses: 0) == [.forgotten, .inTheSpirit, .neverPlayed])
        #expect(DailyDrawing.kindOrder(day: 0, presses: 0) == [.forgotten, .inTheSpirit, .neverPlayed])
        #expect(DailyDrawing.kindOrder(day: -1, presses: 0) == [.neverPlayed, .forgotten, .inTheSpirit])
        #expect(DailyDrawing.kindOrder(day: -5, presses: 2) == [.forgotten, .inTheSpirit, .neverPlayed])
        #expect(DailyDrawing.kindOrder(day: 20_418, presses: 7) == [.inTheSpirit, .neverPlayed, .forgotten])
    }

    // MARK: - Le tirage (S3)

    @Test func drawsAStableIndexWithinTheList() {
        for count in 1..<30 {
            let first = DailyDrawing.pickIndex(count: count, day: 20_000, presses: 2, kind: .inTheSpirit)
            #expect(first < count)
            #expect(first == DailyDrawing.pickIndex(count: count, day: 20_000, presses: 2, kind: .inTheSpirit))
        }
        #expect(DailyDrawing.pickIndex(count: 0, day: 20_000, presses: 0, kind: .neverPlayed) == 0)
        // Un autre appui est un autre tirage, pas toujours la même place.
        let draws = Set((0..<12).map { DailyDrawing.pickIndex(count: 20, day: 20_000, presses: $0, kind: .forgotten) })
        #expect(draws.count > 3)
    }

    /// (taille, jour, appuis) → rangs pour Oublié, Dans l'esprit, Jamais écouté.
    @Test(arguments: [
        (20, 20_000, 0, [18, 3, 12]),
        (20, 20_000, 1, [12, 9, 3]),
        (20, 20_000, 2, [19, 3, 8]),
        (7, 20_418, 0, [0, 3, 1]),
        (13, 20_418, 5, [10, 4, 7]),
        (1, 20_000, 0, [0, 0, 0]),
        (400, 20_418, 3, [59, 86, 356]),
        (20, -3, 0, [16, 1, 4]),
    ])
    func drawsTheDesktopIndexBitForBit(vector: (count: Int, day: Int, presses: Int, expected: [Int])) {
        let drawn = SuggestionKind.allCases.map {
            DailyDrawing.pickIndex(count: vector.count, day: vector.day, presses: vector.presses, kind: $0)
        }
        #expect(drawn == vector.expected)
    }

    @Test func mixesLikeTheDesktopSplitmix64() {
        #expect(DailyDrawing.splitmix64(0) == 16_294_208_416_658_607_535)
        #expect(DailyDrawing.splitmix64(.max) == 16_490_336_266_968_443_936)
    }

    // MARK: - La courte liste (S4)

    @Test func capsEachArtistInTheShortlist() {
        let ranked: [(Int, Int?)] = [(1, 7), (2, 7), (3, 7), (4, nil), (5, 8)]
        let kept = DailyDrawing.shortlist(ranked, artistOf: { $0.1 }, perArtist: 2, limit: 10)
        #expect(kept.map(\.0) == [1, 2, 4, 5])

        let short = DailyDrawing.shortlist([1, 2, 3], artistOf: { _ -> Int? in nil }, perArtist: 1, limit: 2)
        #expect(short == [1, 2])
    }

    // MARK: - Le jour (S2)

    /// Le jour de l'utilisateur, pas celui d'UTC : à 0 h 30 à Paris, c'est
    /// déjà le lendemain.
    @Test func countsDaysInTheLocalCalendar() throws {
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        // Le 9 décembre 2026 à 23 h 30 UTC : le 10 à Paris.
        let lateEvening = Date(timeIntervalSince1970: 1_796_859_000)

        #expect(DailyDraw.day(of: lateEvening, in: .gmt) == 20_796)
        #expect(DailyDraw.day(of: lateEvening, in: paris) == 20_797)
        #expect(DailyDraw.day(of: Date(timeIntervalSince1970: 0), in: .gmt) == 0)
        #expect(DailyDraw.day(of: Date(timeIntervalSince1970: -1), in: .gmt) == -1)
    }

    // MARK: - L'épinglage (S9 à S11)

    private let pinned = PinnedSuggestion(kind: .neverPlayed, songID: "a", reason: SuggestionReason(artistPlayCount: 0))

    /// S10 : un tirage d'un autre jour est périmé.
    @Test func forgetsTheDrawOfAnotherDay() {
        let yesterday = DailyDraw(day: 20_417, presses: 3, pinned: pinned)

        #expect(DailyDraw.current(yesterday, on: 20_418) == DailyDraw(day: 20_418))
        #expect(DailyDraw.current(yesterday, on: 20_417) == yesterday)
        #expect(DailyDraw.current(nil, on: 20_418) == DailyDraw(day: 20_418))
    }

    /// S11 : un appui ajoute un essai et efface l'épinglée, même le lendemain.
    @Test func aPressAddsATryAndUnpins() {
        #expect(DailyDraw.afterPress(DailyDraw(day: 20_418, presses: 3, pinned: pinned), on: 20_418) == DailyDraw(day: 20_418, presses: 4))
        #expect(DailyDraw.afterPress(DailyDraw(day: 20_417, presses: 3, pinned: pinned), on: 20_418) == DailyDraw(day: 20_418, presses: 1))
        #expect(DailyDraw.afterPress(nil, on: 20_418) == DailyDraw(day: 20_418, presses: 1))
    }

    /// Le tirage ne lit que 32 bits d'appuis : le compte s'y arrête.
    @Test func capsPressesAtThirtyTwoBits() {
        let maximum = DailyDraw(day: 1, presses: 2_147_483_647)

        #expect(DailyDraw.afterPress(maximum, on: 1).presses == 2_147_483_647)
    }

    /// S11 : un tirage ne s'épingle que sur l'état d'où il vient ; un appui
    /// arrivé entre-temps n'est pas défait.
    @Test func pinsOnlyOverTheStateItWasDrawnFrom() {
        let base = DailyDraw(day: 20_418)
        let afterPress = DailyDraw(day: 20_418, presses: 1)
        let pinnedBase = DailyDraw(day: 20_418, pinned: pinned)

        #expect(DailyDraw.pinning(afterPress, pinned, drawnFrom: base, today: 20_418) == afterPress)
        #expect(DailyDraw.pinning(base, pinned, drawnFrom: base, today: 20_418) == pinnedBase)
        // Rien d'enregistré, ou un tirage d'hier : c'est bien le premier du jour.
        #expect(DailyDraw.pinning(nil, pinned, drawnFrom: base, today: 20_418) == pinnedBase)
        #expect(DailyDraw.pinning(DailyDraw(day: 20_417, presses: 5), pinned, drawnFrom: base, today: 20_418) == pinnedBase)
    }

    /// Tiré à 23 h 59 min 59 s, écrit après un appui fait à minuit passé.
    @Test func yesterdaysDrawDoesNotOverwriteAPressOfToday() {
        let tomorrow = DailyDraw(day: 20_419, presses: 1)

        #expect(DailyDraw.pinning(tomorrow, pinned, drawnFrom: DailyDraw(day: 20_418), today: 20_419) == tomorrow)
    }

    /// Tiré pour le 20 419, l'horloge est revenue au 20 418 avant l'écriture :
    /// l'écrire effacerait les trois appuis du jour.
    @Test func aDrawForADayNotYetComeIsNotWritten() {
        let today = DailyDraw(day: 20_418, presses: 3)

        #expect(DailyDraw.pinning(today, pinned, drawnFrom: DailyDraw(day: 20_419), today: 20_418) == today)
    }

    /// Une horloge qui avançait d'un jour puis remise à l'heure : croire ce
    /// tirage bloquerait toute épinglée jusqu'à demain.
    @Test func aStoredDrawFromTheFutureIsStale() {
        let ahead = DailyDraw(day: 20_419, presses: 3)

        #expect(
            DailyDraw.pinning(ahead, pinned, drawnFrom: DailyDraw(day: 20_418), today: 20_418)
                == DailyDraw(day: 20_418, pinned: pinned),
        )
    }
}
