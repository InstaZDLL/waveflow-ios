import Testing
@testable import WaveFlow

/// Ce que le lecteur et la feuille disent de la file.
struct QueueTextTests {

    /// Un titre qui se répète : c'est lui qui joue ensuite, pas les morceaux
    /// de la file.
    @Test func theQueueButtonUnderRepeatOneSaysTheSongRepeats() {
        #expect(QueueText.buttonDescription(upcoming: 4, next: nil, repeatMode: .one)
            == "Voir la file — ce titre se répète ensuite")
        #expect(QueueText.buttonDescription(upcoming: 0, next: nil, repeatMode: .one)
            == "Voir la file — ce titre se répète ensuite")
    }

    @Test func theQueueButtonCountsWhatFollowsThenNamesTheNext() {
        #expect(QueueText.buttonDescription(upcoming: 3, next: "Into You", repeatMode: .off)
            == "Voir la file — 3 morceaux ensuite ; ensuite : Into You")
        #expect(QueueText.buttonDescription(upcoming: 0, next: nil, repeatMode: .off)
            == "Voir la file — 0 morceau ensuite")
    }

    /// Une longue file compte ses milliers comme la bibliothèque.
    @Test func theQueueCountsGroupThousands() {
        #expect(QueueText.upcomingNote(count: 1_030, shuffled: false, repeatMode: .off)
            == "À suivre · 1\u{202F}030 morceaux")
        #expect(QueueText.buttonDescription(upcoming: 1_030, next: nil, repeatMode: .off)
            == "Voir la file — 1\u{202F}030 morceaux ensuite")
    }

    /// La file finie, en répétition de la file, elle reprend avec le premier.
    @Test func theQueueButtonAtTheEndUnderRepeatAllSaysTheQueueRestarts() {
        #expect(QueueText.buttonDescription(upcoming: 0, next: "Blissful Dreams", repeatMode: .all)
            == "Voir la file — la file reprend avec Blissful Dreams")
    }
}
