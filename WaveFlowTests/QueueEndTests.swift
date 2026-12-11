import Testing
@testable import WaveFlow

/// Quand la file est allée au bout d'elle-même : ce qui fait dire
/// « Écoute terminée » à l'accueil.
struct QueueEndTests {

    /// Le fait, posé : le dernier morceau a fini de jouer sans répétition.
    private func ended() -> QueueEnd {
        var end = QueueEnd()
        end.follow(.stop, from: .naturalEnd)
        return end
    }

    @Test func startsNotEnded() {
        #expect(!QueueEnd().reached)
    }

    @Test func endsWhenTheLastSongFinishesOnItsOwn() {
        #expect(ended().reached)
    }

    /// « Suivant » sur le dernier morceau arrête la file, mais personne ne
    /// l'a écoutée jusqu'au bout.
    @Test func stoppingByGestureDoesNotEnd() {
        var end = QueueEnd()
        end.follow(.stop, from: .gesture)
        #expect(!end.reached)
    }

    /// Une file déjà au bout y reste : Media3 n'a rien à suivre.
    @Test func stoppingByGestureKeepsAnEndedQueueEnded() {
        var end = ended()
        end.follow(.stop, from: .gesture)
        #expect(end.reached)
    }

    /// Toute autre étape fait repartir le lecteur, que la fin soit naturelle
    /// (répétition) ou demandée (précédent, saut dans la file).
    @Test(arguments: [PlaybackStep.play, .restart, .rewind])
    func anyOtherStepLeavesTheEnd(step: PlaybackStep) {
        for origin in [QueueEnd.Origin.naturalEnd, .gesture] {
            var end = ended()
            end.follow(step, from: origin)
            #expect(!end.reached, "\(step) \(origin)")
        }
    }

    @Test func seekingLeavesTheEnd() {
        var end = ended()
        end.seeked()
        #expect(!end.reached)
    }

    /// Relancé — appli, écran verrouillé, casque —, le dernier morceau rejoue.
    @Test func playingAgainLeavesTheEnd() {
        var end = ended()
        end.resumed()
        #expect(!end.reached)
    }

    @Test func loadingASongLeavesTheEnd() {
        var end = ended()
        end.loaded()
        #expect(!end.reached)
    }
}
