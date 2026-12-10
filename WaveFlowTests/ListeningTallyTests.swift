import Foundation
import Testing
@testable import WaveFlow

/// Ce qui fait d'un morceau lancé un morceau écouté : vingt secondes du
/// morceau parcourues en lecture, sauts exclus — le seuil d'Android.
struct ListeningTallyTests {

    /// Nourrit le compteur de positions espacées de [step], comme
    /// l'observateur périodique d'`AVPlayer`, de [from] à [to] compris.
    /// - Returns: les identifiants rendus, dans l'ordre.
    private func play(
        _ tally: inout ListeningTally,
        from: TimeInterval,
        to: TimeInterval,
        step: TimeInterval = 0.5,
    ) -> [String] {
        var counted: [String] = []
        var position = from
        while position <= to + 0.000_1 {
            if let id = tally.observe(position: position) { counted.append(id) }
            position += step
        }
        return counted
    }

    @Test func countsASongOnceTwentySecondsArePlayed() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        #expect(play(&tally, from: 0.5, to: 19.5).isEmpty)
        #expect(tally.observe(position: 20) == "a")
    }

    /// Une fois compté, un morceau ne l'est plus tant qu'on ne le quitte pas.
    @Test func countsASongOnlyOnce() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        #expect(play(&tally, from: 0.5, to: 120) == ["a"])
    }

    /// Avancer d'une minute dans le morceau n'est pas l'avoir écouté.
    @Test func doesNotCountAForwardJump() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        #expect(play(&tally, from: 0.5, to: 10).isEmpty)
        #expect(tally.observe(position: 70) == nil)
        // Dix secondes avant le saut, neuf et demie après : pas encore vingt.
        #expect(play(&tally, from: 70.5, to: 79.5).isEmpty)
        #expect(tally.observe(position: 80) == "a")
    }

    /// Des sauts en avant trop courts pour le plafond, mais signalés, ne
    /// s'additionnent pas : dix sauts de deux secondes ne sont pas vingt
    /// secondes d'écoute.
    @Test func doesNotCountShortSignalledJumps() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        var counted: [String] = []
        for jump in 1...10 {
            let position = TimeInterval(jump * 2)
            tally.seeked(to: position)
            if let id = tally.observe(position: position) { counted.append(id) }
        }

        #expect(counted.isEmpty)
    }

    /// Après un saut signalé, la lecture compte de nouveau, depuis la
    /// position visée.
    @Test func countsWhatIsPlayedAfterASignalledJump() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        #expect(play(&tally, from: 0.5, to: 10).isEmpty)
        tally.seeked(to: 60)
        #expect(play(&tally, from: 60, to: 69.5).isEmpty)
        #expect(tally.observe(position: 70) == "a")
    }

    /// Revenir en arrière ne retire rien de ce qui a été écouté.
    @Test func keepsWhatWasPlayedAcrossABackwardJump() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        #expect(play(&tally, from: 0.5, to: 15).isEmpty)
        #expect(tally.observe(position: 2) == nil)
        #expect(play(&tally, from: 2.5, to: 6.5).isEmpty)
        #expect(tally.observe(position: 7) == "a")
    }

    /// À ×2, l'observateur voit une seconde de morceau toutes les demi-
    /// secondes : c'est encore de la lecture, comptée comme le temps du
    /// morceau.
    @Test func countsFastPlaybackInSongTime() {
        var tally = ListeningTally()
        tally.start(songID: "a")

        #expect(play(&tally, from: 1, to: 19, step: 1).isEmpty)
        #expect(tally.observe(position: 20) == "a")
    }

    /// Un autre morceau, ou le même relancé du début, repart de zéro : c'est
    /// une autre écoute.
    @Test func startsOverWithEachSong() {
        var tally = ListeningTally()
        tally.start(songID: "a")
        #expect(play(&tally, from: 0.5, to: 15).isEmpty)

        tally.start(songID: "b")
        #expect(play(&tally, from: 0.5, to: 19.5).isEmpty)
        #expect(tally.observe(position: 20) == "b")

        tally.start(songID: "b")
        #expect(play(&tally, from: 0.5, to: 20) == ["b"])
    }

    /// Un morceau peut commencer ailleurs qu'au début (une reprise) : la
    /// mesure part de là.
    @Test func measuresFromTheStartingPosition() {
        var tally = ListeningTally()
        tally.start(songID: "a", at: 100)

        #expect(play(&tally, from: 100.5, to: 119.5).isEmpty)
        #expect(tally.observe(position: 120) == "a")
    }

    @Test func countsNothingWithoutASong() {
        var tally = ListeningTally()

        #expect(play(&tally, from: 0.5, to: 60).isEmpty)
    }
}
