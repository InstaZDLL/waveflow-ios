import Foundation
import Testing
@testable import WaveFlow

/// Ce que le lecteur montre des paroles : la ligne chantée, la position qui
/// la suit, l'opacité de chaque ligne et les textes (P13 à P19),
/// `LyricsFollowTest.kt` et `LyricsPaneTest.kt` d'Android.
struct LyricsRulesTests {

    private let lines = [
        SyncedLine(start: 1_000, text: "a"),
        SyncedLine(start: 2_000, text: "b"),
        SyncedLine(start: 2_000, text: "c"),
        SyncedLine(start: 5_000, text: "d"),
    ]

    @Test(arguments: [
        (0, nil),
        (999, nil),
        (1_000, 0),
        (1_999, 0),
        (2_000, 2),
        (4_999, 2),
        (60_000, 3),
    ] as [(Int, Int?)])
    func findsTheSungLine(position: Int, sung: Int?) {
        #expect(LyricsRules.sungLine(in: lines, at: position) == sung)
    }

    @Test func findsNoLineInEmptyLyrics() {
        #expect(LyricsRules.sungLine(in: [], at: 1_000) == nil)
    }

    @Test func findsTheNextLineStart() {
        #expect(LyricsRules.nextLineStart(in: lines, after: 0) == 1_000)
        #expect(LyricsRules.nextLineStart(in: lines, after: 1_000) == 2_000)
        #expect(LyricsRules.nextLineStart(in: lines, after: 5_000) == nil)
    }

    /// Prolongée du temps écoulé, au plus un tic ; en pause, celle du
    /// lecteur.
    @Test func followsThePositionForOneTickAtMost() {
        #expect(LyricsRules.followedPosition(last: 1.25, elapsed: .milliseconds(200), playing: true) == 1_450)
        #expect(LyricsRules.followedPosition(last: 1.25, elapsed: .seconds(3), playing: true) == 1_750)
        #expect(LyricsRules.followedPosition(last: 1.25, elapsed: .milliseconds(-40), playing: true) == 1_250)
        #expect(LyricsRules.followedPosition(last: 1.25, elapsed: .milliseconds(200), playing: false) == 1_250)
        #expect(LyricsRules.followedPosition(last: -1, elapsed: .zero, playing: false) == 0)
    }

    /// Une position qu'un `Int` ne tiendrait pas — un saut dans un morceau
    /// sans durée connue — ne fait pas planter l'app, prolongée ou non ; et
    /// la borne passe le plus grand instant d'une ligne, celui d'un `SYLT`.
    @Test func followsAPositionNoIntCanHold() {
        let longest = longestWrittenDuration * 1000

        #expect(LyricsRules.followedPosition(last: TimeInterval(Int.max) / 1000, elapsed: .zero, playing: false) == longest)
        #expect(LyricsRules.followedPosition(last: .greatestFiniteMagnitude, elapsed: .seconds(1), playing: true) == longest + 500)
        #expect(LyricsRules.followedPosition(last: .infinity, elapsed: .zero, playing: false) == 0)
        #expect(LyricsRules.followedPosition(last: .nan, elapsed: .zero, playing: false) == 0)
        #expect(longest > max(Int(UInt32.max), Lrc.maxTimestamp))
    }

    /// La chantée pleine ; à venir, de moins en moins ; déjà chantées, plus
    /// effacées encore ; pendant un parcours, toutes à égalité.
    @Test func fadesLinesWithDistance() {
        let opacities = (0..<8).map { LyricsRules.opacity(of: $0, sung: 3, browsing: false) }

        #expect(opacities == [0.3, 0.3, 0.5, 1, 0.74, 0.54, 0.38, 0.38])
        #expect(LyricsRules.opacity(of: 0, sung: 3, browsing: true) == 0.7)
        #expect(LyricsRules.opacity(of: 3, sung: 3, browsing: true) == 1)
    }

    /// Avant la première ligne, la première est la plus proche à venir.
    @Test func fadesFromTheFirstLineBeforeItIsSung() {
        #expect(LyricsRules.opacity(of: 0, sung: nil, browsing: false) == 0.74)
        #expect(LyricsRules.opacity(of: 1, sung: nil, browsing: false) == 0.54)
    }

    @Test func showsANoteForAnEmptyLine() {
        #expect(LyricsRules.displayed(SyncedLine(start: 0, text: "")) == "♪")
        #expect(LyricsRules.displayed(SyncedLine(start: 0, text: "a")) == "a")
    }

    @Test func speaksTheSeekTarget() {
        #expect(LyricsRules.seekLabel(SyncedLine(start: 83_400, text: "a")) == "Aller à 1 minute 23 secondes")
    }

    /// Où WaveFlow a cherché, selon la source du morceau.
    @Test func explainsWhereItLookedForMissingLyrics() {
        let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")
        let local = QueueTrack.local(SongFixture.song("a"))
        let remote = QueueTrack.remote(RemoteTrack(song: RemoteCatalogFixture.song("s"), account: account))

        #expect(LyricsRules.absentDetail(for: local).contains(".lrc"))
        #expect(LyricsRules.absentDetail(for: remote) == "Le serveur n'en connaît pas pour ce morceau.")
    }
}
