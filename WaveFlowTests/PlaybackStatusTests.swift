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
        #expect(PlaybackController.showsPlaying(.waitingToPlayAtSpecifiedRate))
    }

    @Test func playingShowsPlayingAndPausedDoesNot() {
        #expect(PlaybackController.showsPlaying(.playing))
        #expect(!PlaybackController.showsPlaying(.paused))
    }
}
