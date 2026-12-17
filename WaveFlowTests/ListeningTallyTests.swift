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
    ) -> [QueueTrack.ID] {
        var counted: [QueueTrack.ID] = []
        var position = from
        while position <= to + 0.000_1 {
            if let id = tally.observe(position: position) { counted.append(id) }
            position += step
        }
        return counted
    }

    @Test func countsASongOnceTwentySecondsArePlayed() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        #expect(play(&tally, from: 0.5, to: 19.5).isEmpty)
        #expect(tally.observe(position: 20) == .local("a"))
    }

    /// Une fois compté, un morceau ne l'est plus tant qu'on ne le quitte pas.
    @Test func countsASongOnlyOnce() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        #expect(play(&tally, from: 0.5, to: 120) == [.local("a")])
    }

    /// Avancer d'une minute dans le morceau n'est pas l'avoir écouté.
    @Test func doesNotCountAForwardJump() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        #expect(play(&tally, from: 0.5, to: 10).isEmpty)
        #expect(tally.observe(position: 70) == nil)
        // Dix secondes avant le saut, neuf et demie après : pas encore vingt.
        #expect(play(&tally, from: 70.5, to: 79.5).isEmpty)
        #expect(tally.observe(position: 80) == .local("a"))
    }

    /// Un saut tel que le lecteur le signale : demandé, puis achevé à
    /// [position].
    private func seek(_ tally: inout ListeningTally, to position: TimeInterval) {
        let jump = tally.seekRequested(to: position)
        tally.seekFinished(jump, at: position)
    }

    /// Des sauts en avant trop courts pour le plafond, mais signalés, ne
    /// s'additionnent pas : dix sauts de deux secondes ne sont pas vingt
    /// secondes d'écoute.
    @Test func doesNotCountShortSignalledJumps() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        var counted: [QueueTrack.ID] = []
        for jump in 1...10 {
            let position = TimeInterval(jump * 2)
            seek(&tally, to: position)
            if let id = tally.observe(position: position) { counted.append(id) }
        }

        #expect(counted.isEmpty)
    }

    /// Après un saut signalé, la lecture compte de nouveau, depuis la
    /// position visée.
    @Test func countsWhatIsPlayedAfterASignalledJump() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        #expect(play(&tally, from: 0.5, to: 10).isEmpty)
        seek(&tally, to: 60)
        #expect(play(&tally, from: 60, to: 69.5).isEmpty)
        #expect(tally.observe(position: 70) == .local("a"))
    }

    // MARK: - Sauts en cours

    /// `seek` est asynchrone : l'observateur peut livrer une position de
    /// l'ancien endroit après la demande, puis celle d'arrivée avant
    /// l'achèvement. Aucune des deux n'est de la lecture.
    @Test func ignoresPositionsWhileASeekIsUnderway() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        #expect(play(&tally, from: 0.5, to: 10).isEmpty)

        let jump = tally.seekRequested(to: 12)
        #expect(tally.observe(position: 10.5) == nil)
        #expect(tally.observe(position: 12) == nil)
        tally.seekFinished(jump, at: 12)

        // Dix secondes avant le saut, neuf et demie après : pas encore vingt.
        #expect(play(&tally, from: 12.5, to: 21.5).isEmpty)
        #expect(tally.observe(position: 22) == .local("a"))
    }

    /// Le défaut que l'attente ferme : une suite de petits sauts en avant,
    /// chacun précédé d'une position périmée, ferait une écoute sans rien
    /// jouer si l'arrivée comptait comme une avance depuis l'ancien endroit.
    @Test func doesNotCountForwardSeeksThroughStalePositions() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        var counted: [QueueTrack.ID] = []
        for step in 0..<30 {
            let from = TimeInterval(step * 2)
            let jump = tally.seekRequested(to: from + 2)
            for position in [from + 0.5, from + 2] {
                if let id = tally.observe(position: position) { counted.append(id) }
            }
            tally.seekFinished(jump, at: from + 2)
        }

        #expect(counted.isEmpty)
    }

    /// `AVPlayer` achève un saut interrompu par le suivant : seul
    /// l'achèvement du dernier demandé reprend le compte.
    @Test func waitsForTheLastRequestedSeek() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        #expect(play(&tally, from: 0.5, to: 10).isEmpty)

        let interrupted = tally.seekRequested(to: 30)
        let last = tally.seekRequested(to: 32)
        tally.seekFinished(interrupted, at: 30)
        #expect(tally.observe(position: 32) == nil)
        tally.seekFinished(last, at: 32)

        #expect(play(&tally, from: 32.5, to: 41.5).isEmpty)
        #expect(tally.observe(position: 42) == .local("a"))
    }

    /// Seul l'achèvement du saut en cours dit où est le lecteur : celui d'un
    /// saut interrompu par un autre, ou abandonné par un changement de
    /// morceau, ne doit pas faire afficher sa cible.
    @Test func tellsWhetherAFinishedSeekWasTheCurrentOne() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        let interrupted = tally.seekRequested(to: 30)
        let last = tally.seekRequested(to: 40)
        #expect(tally.seekFinished(interrupted, at: 40) == false)
        #expect(tally.seekFinished(last, at: 40) == true)

        let abandoned = tally.seekRequested(to: 60)
        tally.start(.local("b"))
        #expect(tally.seekFinished(abandoned, at: 0) == false)
    }

    /// Un saut abandonné au profit d'un saut différé : son achèvement ne dit
    /// plus rien, et le compte n'en reste pas suspendu.
    @Test func refusesTheSeekAbandonedForADeferredOne() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        let abandoned = tally.seekRequested(to: 10)

        tally.abandonPendingSeek()

        #expect(tally.seekFinished(abandoned, at: 10) == false)
        #expect(play(&tally, from: 10.5, to: 29.5).isEmpty)
        #expect(tally.observe(position: 30) == .local("a"))
    }

    /// Un morceau chargé pendant un saut l'oublie : l'achèvement peut ne
    /// jamais venir, et le nouveau morceau ne resterait jamais compté.
    @Test func forgetsAnUnfinishedSeekWhenASongStarts() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        _ = tally.seekRequested(to: 50)

        tally.start(.local("b"))

        #expect(play(&tally, from: 0.5, to: 19.5).isEmpty)
        #expect(tally.observe(position: 20) == .local("b"))
    }

    /// L'achèvement tardif d'un saut demandé sur le morceau précédent ne
    /// reprend pas le compte d'un saut en cours sur le nouveau.
    @Test func ignoresTheLateEndOfAPreviousSongSeek() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        let previous = tally.seekRequested(to: 50)

        tally.start(.local("b"))
        #expect(play(&tally, from: 0.5, to: 10).isEmpty)
        let current = tally.seekRequested(to: 12)
        tally.seekFinished(previous, at: 10.5)
        #expect(tally.observe(position: 12) == nil)
        tally.seekFinished(current, at: 12)

        #expect(play(&tally, from: 12.5, to: 21.5).isEmpty)
        #expect(tally.observe(position: 22) == .local("b"))
    }

    /// Revenir en arrière ne retire rien de ce qui a été écouté.
    @Test func keepsWhatWasPlayedAcrossABackwardJump() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        #expect(play(&tally, from: 0.5, to: 15).isEmpty)
        #expect(tally.observe(position: 2) == nil)
        #expect(play(&tally, from: 2.5, to: 6.5).isEmpty)
        #expect(tally.observe(position: 7) == .local("a"))
    }

    /// À ×2, l'observateur voit une seconde de morceau toutes les demi-
    /// secondes : c'est encore de la lecture, comptée comme le temps du
    /// morceau.
    @Test func countsFastPlaybackInSongTime() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        #expect(play(&tally, from: 1, to: 19, step: 1).isEmpty)
        #expect(tally.observe(position: 20) == .local("a"))
    }

    /// Un autre morceau, ou le même relancé par « répéter le morceau »,
    /// repart de zéro : c'est une autre écoute.
    @Test func startsOverWithEachSong() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        #expect(play(&tally, from: 0.5, to: 15).isEmpty)

        tally.start(.local("b"))
        #expect(play(&tally, from: 0.5, to: 19.5).isEmpty)
        #expect(tally.observe(position: 20) == .local("b"))

        tally.start(.local("b"))
        #expect(play(&tally, from: 0.5, to: 20) == [.local("b")])
    }

    /// Un morceau peut commencer ailleurs qu'au début (une reprise) : la
    /// mesure part de là.
    @Test func measuresFromTheStartingPosition() {
        var tally = ListeningTally()
        tally.start(.local("a"), at: 100)

        #expect(play(&tally, from: 100.5, to: 119.5).isEmpty)
        #expect(tally.observe(position: 120) == .local("a"))
    }

    // MARK: - Déplacements dans la file

    /// Revenir au début du même morceau — « précédent » passé trois
    /// secondes, ou la fin de file — est un saut, pas une nouvelle écoute :
    /// comme sur Android, où ce rembobinage ne change pas de piste. Le
    /// lecteur fait ce que [ListeningTally.follow(_:track:)] décide ; qu'il
    /// l'appelle bien n'est pas éprouvé ici, mais au simulateur.
    @Test(arguments: [PlaybackStep.rewind, .stop])
    func doesNotCountARewindAsANewListen(step: PlaybackStep) {
        var tally = ListeningTally()
        tally.start(.local("a"))
        #expect(play(&tally, from: 0.5, to: 30) == [.local("a")])

        tally.follow(step, track: .local("a"))
        seek(&tally, to: 0)

        #expect(play(&tally, from: 0.5, to: 30).isEmpty)
    }

    /// « Répéter le morceau » le rejoue depuis le début : une autre écoute,
    /// comme la transition `REPEAT` de Media3.
    @Test func countsARepeatAsANewListen() {
        var tally = ListeningTally()
        tally.start(.local("a"))
        #expect(play(&tally, from: 0.5, to: 90) == [.local("a")])

        tally.follow(.restart, track: .local("a"))
        seek(&tally, to: 0)

        #expect(play(&tally, from: 0.5, to: 20) == [.local("a")])
    }

    /// Une position qui ne bouge pas ne compte rien. Le cas d'un fichier
    /// illisible n'est pas reproduit ici : relevé au simulateur, un item
    /// `.failed` ne livre aucune position, ce qui revient au même.
    @Test func countsNothingWhilePositionStandsStill() {
        var tally = ListeningTally()
        tally.start(.local("a"))

        for _ in 0..<120 { #expect(tally.observe(position: 0) == nil) }
    }

    @Test func countsNothingWithoutASong() {
        var tally = ListeningTally()

        #expect(play(&tally, from: 0.5, to: 60).isEmpty)
    }
}

// MARK: - Morceaux du serveur

extension ListeningTallyTests {

    private static let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")
    private static let remote = QueueTrack.ID.remote(account: account, trackID: "11111111-2222-4333-8444-555555555555")

    /// Le même seuil pour un morceau du serveur, rendu avec le compte de sa
    /// file : c'est sous lui que l'écoute part (N1, N3).
    @Test func countsARemoteTrackWithItsAccount() {
        var tally = ListeningTally()
        tally.start(Self.remote)

        #expect(play(&tally, from: 0.5, to: 19.5).isEmpty)
        #expect(tally.observe(position: 20) == Self.remote)
    }

    /// Un saut de 0:00 à 2:00, signalé par le lecteur, ne vaut pas deux
    /// minutes d'écoute : seules les vingt secondes jouées ensuite comptent.
    @Test func doesNotCountAJumpToTwoMinutesAsListening() {
        var tally = ListeningTally()
        tally.start(Self.remote)

        #expect(play(&tally, from: 0.5, to: 5).isEmpty)
        let jump = tally.seekRequested(to: 120)
        // Un tic de l'ancien endroit, puis l'arrivée, avant l'achèvement.
        #expect(tally.observe(position: 5.5) == nil)
        #expect(tally.observe(position: 120) == nil)
        tally.seekFinished(jump, at: 120)

        #expect(play(&tally, from: 120.5, to: 134.5).isEmpty)
        #expect(tally.observe(position: 135) == Self.remote)
    }

    /// Une répétition du même morceau du serveur est une nouvelle écoute.
    @Test func countsARepeatOfARemoteTrackAsANewListen() {
        var tally = ListeningTally()
        tally.start(Self.remote)
        #expect(play(&tally, from: 0.5, to: 30) == [Self.remote])

        tally.follow(.restart, track: Self.remote)
        let jump = tally.seekRequested(to: 0)
        tally.seekFinished(jump, at: 0)

        #expect(play(&tally, from: 0.5, to: 20) == [Self.remote])
    }
}
