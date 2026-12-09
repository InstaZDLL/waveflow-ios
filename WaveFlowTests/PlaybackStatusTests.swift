import AVFoundation
import Testing
@testable import WaveFlow

/// Ce que l'interface appelle « en lecture », lu de l'état d'`AVPlayer`.
///
/// Mac seulement (AVFoundation) : exclu du harnais Linux.
struct PlaybackStatusTests {

    /// Le chargement du morceau suivant reste « en lecture » : sans quoi, à
    /// chaque changement de morceau, l'écran passe un instant en pause.
    @Test func loadingToPlayStillShowsPlaying() {
        #expect(PlaybackController.showsPlaying(
            .waitingToPlayAtSpecifiedRate, waitingReason: .toMinimizeStalls, itemFailed: false,
        ))
        #expect(PlaybackController.showsPlaying(
            .waitingToPlayAtSpecifiedRate, waitingReason: .evaluatingBufferingRate, itemFailed: false,
        ))
    }

    @Test func playingShowsPlayingAndPausedDoesNot() {
        #expect(PlaybackController.showsPlaying(.playing, waitingReason: nil, itemFailed: false))
        #expect(!PlaybackController.showsPlaying(.paused, waitingReason: nil, itemFailed: false))
    }

    /// L'attente d'un lecteur sans morceau à jouer — ce que rend un fichier
    /// supprimé — ne finira pas : pas d'« en lecture » sur un compteur figé.
    @Test func waitingWithNoItemToPlayDoesNotShowPlaying() {
        #expect(!PlaybackController.showsPlaying(
            .waitingToPlayAtSpecifiedRate, waitingReason: .noItemToPlay, itemFailed: false,
        ))
    }

    /// Un item en échec n'attend plus rien, quelle que soit la raison
    /// affichée par le lecteur.
    @Test func waitingOnAFailedItemDoesNotShowPlaying() {
        #expect(!PlaybackController.showsPlaying(
            .waitingToPlayAtSpecifiedRate, waitingReason: .toMinimizeStalls, itemFailed: true,
        ))
    }
}
