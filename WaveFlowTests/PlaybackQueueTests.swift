import Foundation
import Testing
@testable import WaveFlow

/// Sans équivalent Android, dont le `PlayerViewModelTest` ne couvre que le
/// choix de la file : la traversée y appartient à ExoPlayer. Ici elle est
/// tenue à la main — `AVQueuePlayer` n'expose pas l'ordre dont l'aléatoire, la
/// répétition et le « précédent » ont besoin — donc elle se teste.
struct PlaybackQueueTests {

    // MARK: - Chargement

    @Test func loadsAndStartsAtTheRequestedIndex() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 1)

        #expect(queue.current?.id == "2")
        #expect(queue.currentIndex == 1)
    }

    /// La file est laissée intacte plutôt que vidée : un appel douteux ne doit
    /// pas interrompre ce qui joue.
    @Test func anOutOfBoundsIndexLeavesTheQueueUntouched() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(2), startingAt: 0)

        #expect(queue.load(songs(5), startingAt: 9) == false)
        #expect(queue.songs.count == 2)
        #expect(queue.current?.id == "1")
    }

    @Test func loadsStartingAtASongFoundByIdentifier() {
        let list = songs(3)
        var queue = PlaybackQueue<Song>()
        queue.load(list, startingAt: list[2])

        #expect(queue.current?.id == "3")
    }

    @Test func loadingOnASongAbsentFromTheListIsRejected() {
        var queue = PlaybackQueue<Song>()

        #expect(queue.load(songs(3), startingAt: song("absent")) == false)
        #expect(queue.isEmpty)
    }

    // MARK: - Suivant

    @Test func nextMovesForward() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)

        #expect(queue.next(userInitiated: true) == .play)
        #expect(queue.current?.id == "2")
    }

    @Test func nextAtTheEndWithoutRepeatStops() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(2), startingAt: 1)

        #expect(queue.next(userInitiated: true) == .stop)
        // Le morceau courant ne bouge pas : on s'arrête *sur* le dernier.
        #expect(queue.current?.id == "2")
    }

    @Test func nextAtTheEndWithRepeatAllWrapsToTheFirst() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 2)
        queue.repeatMode = .all

        #expect(queue.next(userInitiated: true) == .play)
        #expect(queue.current?.id == "1")
    }

    /// La fin naturelle d'un morceau respecte « répéter le morceau » : elle le
    /// rejoue sans changer de piste.
    @Test func aTrackEndingUnderRepeatOneRestartsTheSameSong() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)
        queue.repeatMode = .one

        #expect(queue.next(userInitiated: false) == .restart)
        #expect(queue.current?.id == "1")
    }

    /// Le bouton « suivant », lui, l'ignore — sinon il ne ferait rien.
    @Test func theNextButtonOverridesRepeatOne() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)
        queue.repeatMode = .one

        #expect(queue.next(userInitiated: true) == .play)
        #expect(queue.current?.id == "2")
    }

    // MARK: - Précédent

    @Test func previousMovesBackWithinTheThreshold() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 2)

        #expect(queue.previous(elapsed: 1) == .play)
        #expect(queue.current?.id == "2")
    }

    /// Convention iOS : passé le seuil, « précédent » rembobine le morceau
    /// courant au lieu de revenir en arrière.
    @Test func previousBeyondTheThresholdRewindsInPlace() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 2)

        #expect(queue.previous(elapsed: PlaybackQueue<Song>.restartThreshold + 0.1) == .rewind)
        #expect(queue.current?.id == "3")
    }

    /// La borne elle-même recule encore — c'est « au-delà » qui rembobine.
    @Test func previousExactlyAtTheThresholdStillMovesBack() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 2)

        #expect(queue.previous(elapsed: PlaybackQueue<Song>.restartThreshold) == .play)
        #expect(queue.current?.id == "2")
    }

    @Test func previousBeforeTheFirstSongRewindsRatherThanLeavingTheQueue() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)

        #expect(queue.previous(elapsed: 0) == .rewind)
        #expect(queue.current?.id == "1")
    }

    @Test func previousBeforeTheFirstSongWithRepeatAllWrapsToTheLast() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)
        queue.repeatMode = .all

        #expect(queue.previous(elapsed: 0) == .play)
        #expect(queue.current?.id == "3")
    }

    // MARK: - Aléatoire

    @Test func loadShuffledEnablesShuffleAndStartsAtTheGivenIndex() {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(4), startingAt: 2)

        #expect(queue.shuffleEnabled)
        #expect(queue.current?.id == "3")
    }

    /// L'invariant qui compte : l'ordre aléatoire est une permutation, pas un
    /// tirage avec remise — chaque morceau passe une fois et une seule.
    @Test func shuffleTraversesEverySongExactlyOnce() {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(5), startingAt: 0)

        var visited = [queue.current?.id]
        for _ in 1..<5 {
            #expect(queue.next(userInitiated: true) == .play)
            visited.append(queue.current?.id)
        }

        #expect(Set(visited.compactMap { $0 }).count == 5)
        // La file est épuisée : le sixième appel ne trouve plus rien.
        #expect(queue.next(userInitiated: true) == .stop)
    }

    /// Basculer l'aléatoire ne doit jamais interrompre ce qui joue.
    @Test func togglingShuffleKeepsTheCurrentSong() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(5), startingAt: 3)

        queue.toggleShuffle()

        #expect(queue.shuffleEnabled)
        #expect(queue.current?.id == "4")
    }

    @Test func turningShuffleOffRestoresTheNaturalOrder() {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(4), startingAt: 1)

        queue.toggleShuffle()

        #expect(queue.shuffleEnabled == false)
        #expect(queue.current?.id == "2")
        // L'ordre naturel est repris à partir du morceau courant.
        #expect(queue.next(userInitiated: true) == .play)
        #expect(queue.current?.id == "3")
    }

    // MARK: - Ce qui vient

    @Test func nextUpIsTheFollowingSongInNaturalOrder() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)

        #expect(queue.nextUp?.id == "2")
    }

    /// Fin de file sans répétition : rien à nommer, le dock dit « File ».
    @Test func nextUpAtTheEndWithoutRepeatIsNil() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 2)

        #expect(queue.nextUp == nil)
    }

    @Test func nextUpAtTheEndWithRepeatAllIsTheFirstSong() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 2)
        queue.repeatMode = .all

        #expect(queue.nextUp?.id == "1")
    }

    @Test func nextUpOfASingleSongUnderRepeatAllIsItself() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(1), startingAt: 0)
        queue.repeatMode = .all

        #expect(queue.nextUp?.id == "1")
    }

    /// En répétition d'un titre, c'est lui qui rejoue : la file n'a pas de
    /// suivant à nommer, même en son milieu.
    @Test func nextUpUnderRepeatOneIsNil() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 0)
        queue.repeatMode = .one

        #expect(queue.nextUp == nil)
    }

    /// Ce que le dock annonce est ce qui joue ensuite, en aléatoire comme en
    /// répétition : la file entière parcourue, rebouclage compris, chaque
    /// annonce comparée à ce que la fin naturelle du morceau charge vraiment.
    /// Le voisin de liste (`songs[currentIndex + 1]`) échouerait dès le
    /// premier pas de l'ordre tiré qui n'est pas celui de la liste.
    @Test(arguments: [RepeatMode.off, .all])
    func nextUpUnderShuffleIsWhatPlaysNext(repeatMode: RepeatMode) {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(8), startingAt: 3)
        queue.repeatMode = repeatMode

        for call in 1...10 {
            let announced = queue.nextUp
            let step = queue.next(userInitiated: false)
            if let announced {
                #expect(step == .play)
                #expect(queue.current?.id == announced.id)
            } else {
                // Sans répétition, l'arrêt vient après les huit morceaux,
                // pas avant : sept passages, puis la fin de la file.
                #expect(repeatMode == .off)
                #expect(call == 8)
                #expect(step == .stop)
                return
            }
        }
        #expect(repeatMode == .all)
    }

    /// Avant, courant et après recomposent la file : chaque morceau une fois,
    /// dans l'ordre où la traversée les visite.
    @Test func previousAndUpcomingSplitTheShuffledOrderAroundTheCurrentSong() {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(6), startingAt: 4)

        var visited = [queue.current?.id]
        _ = queue.next(userInitiated: true)
        visited.append(queue.current?.id)
        let upcoming = queue.upcoming.map(\.id)
        _ = queue.next(userInitiated: true)

        #expect(queue.previousInOrder.map(\.id) == visited.compactMap { $0 })
        #expect(queue.current?.id == upcoming.first)
        #expect(queue.upcoming.map(\.id) == Array(upcoming.dropFirst()))
        let all = queue.previousInOrder + [queue.current].compactMap { $0 } + queue.upcoming
        #expect(Set(all.map(\.id)).count == 6)
        #expect(all.count == 6)
    }

    @Test func upcomingIsInNaturalOrderWithoutShuffle() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(4), startingAt: 1)

        #expect(queue.previousInOrder.map(\.id) == ["1"])
        #expect(queue.upcoming.map(\.id) == ["3", "4"])
    }

    /// « Piste n sur N » compte dans l'ordre de traversée : une file mélangée
    /// démarre à la piste 1, quel que soit le rang du morceau dans la liste.
    @Test func currentPositionCountsInTheTraversalOrder() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(5), startingAt: 2)
        #expect(queue.currentPosition == 3)

        queue.loadShuffled(songs(5), startingAt: 2)
        #expect(queue.currentPosition == 1)
        _ = queue.next(userInitiated: true)
        #expect(queue.currentPosition == 2)
    }

    @Test func jumpingToAPositionPlaysTheSongThere() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(5), startingAt: 0)

        #expect(queue.jump(toPosition: 4) == .play)
        #expect(queue.current?.id == "4")
        #expect(queue.currentPosition == 4)
    }

    /// En aléatoire, sauter ne retire pas l'ordre : ce qui suivait le
    /// morceau choisi le suit toujours.
    @Test func jumpingUnderShuffleKeepsTheDrawnOrder() {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(6), startingAt: 0)
        let after = queue.upcoming.map(\.id)

        #expect(queue.jump(toPosition: 3) == .play)
        #expect(queue.current?.id == after[1])
        #expect(queue.upcoming.map(\.id) == Array(after.dropFirst(2)))
    }

    @Test func jumpingOutOfTheQueueIsRejected() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 1)

        #expect(queue.jump(toPosition: 0) == nil)
        #expect(queue.jump(toPosition: 4) == nil)
        #expect(queue.current?.id == "2")
    }

    /// Une position nulle ou négative est refusée avant tout calcul :
    /// `Int.min - 1` déborderait et arrêterait l'app.
    @Test func jumpingToANonPositivePositionIsRejected() {
        var queue = PlaybackQueue<Song>()
        queue.load(songs(3), startingAt: 1)

        #expect(queue.jump(toPosition: -1) == nil)
        #expect(queue.jump(toPosition: Int.min) == nil)
        #expect(queue.current?.id == "2")
    }

    /// Le compte de la suite est celui de [upcoming], sans la recopier.
    @Test func upcomingCountMatchesTheUpcomingSongs() {
        var queue = PlaybackQueue<Song>()
        #expect(queue.upcomingCount == 0)

        queue.load(songs(5), startingAt: 1)
        #expect(queue.upcomingCount == 3)
        #expect(queue.upcomingCount == queue.upcoming.count)

        queue.loadShuffled(songs(6), startingAt: 2)
        #expect(queue.upcomingCount == queue.upcoming.count)

        _ = queue.jump(toPosition: 6)
        #expect(queue.upcomingCount == 0)
    }

    // MARK: - File vide

    @Test func anEmptyQueueHasNothingToPlay() {
        var queue = PlaybackQueue<Song>()

        #expect(queue.current == nil)
        #expect(queue.isEmpty)
        #expect(queue.next(userInitiated: true) == nil)
        #expect(queue.previous(elapsed: 0) == nil)
        // Au-delà du seuil aussi : sans rien qui joue, il n'y a pas plus à
        // rembobiner qu'à reculer.
        #expect(queue.previous(elapsed: PlaybackQueue<Song>.restartThreshold + 1) == nil)
        #expect(queue.nextUp == nil)
        #expect(queue.currentPosition == nil)
        #expect(queue.upcoming.isEmpty)
        #expect(queue.previousInOrder.isEmpty)
        #expect(queue.jump(toPosition: 1) == nil)
    }

    // MARK: - Modes

    @Test func repeatModeCyclesOffAllOne() {
        var queue = PlaybackQueue<Song>()

        #expect(queue.repeatMode == .off)
        queue.cycleRepeatMode()
        #expect(queue.repeatMode == .all)
        queue.cycleRepeatMode()
        #expect(queue.repeatMode == .one)
        queue.cycleRepeatMode()
        #expect(queue.repeatMode == .off)
    }

    /// Vider la file — celle du serveur dont le compte est parti — ne remet
    /// pas les réglages du lecteur à zéro : la file suivante les retrouve.
    @Test func clearingEmptiesTheQueueButKeepsTheModes() {
        var queue = PlaybackQueue<Song>()
        queue.loadShuffled(songs(3), startingAt: 1)
        queue.cycleRepeatMode()

        queue.clear()

        #expect(queue.isEmpty)
        #expect(queue.current == nil)
        #expect(queue.currentPosition == nil)
        #expect(queue.upcoming.isEmpty)
        #expect(queue.next(userInitiated: true) == nil)
        #expect(queue.shuffleEnabled)
        #expect(queue.repeatMode == .all)
    }

    // MARK: - Fixtures

    private func songs(_ count: Int) -> [Song] {
        (1...count).map { song("\($0)") }
    }

    private func song(_ id: String) -> Song {
        Song(
            id: id,
            url: URL(fileURLWithPath: "/tmp/\(id)"),
            title: "Morceau \(id)",
            artist: "Artiste",
            artistId: "artist:defaut",
            album: "Album",
            albumId: "album:defaut",
            collectionArtist: "Artiste",
            duration: 0,
            artworkURL: nil,
            addedAt: nil,
        )
    }
}
