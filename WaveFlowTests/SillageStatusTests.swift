import SwiftUI
import Testing
import UIKit
@testable import WaveFlow

/// La pastille « Veille » entre les durées du sillage : l'allumer ou
/// l'éteindre ne déplace rien.
@MainActor
struct SillageStatusTests {

    private let time = ManualTime()

    private func player() -> PlaybackController {
        PlaybackController(
            history: PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            streams: StreamResolver(source: InMemoryCatalogSource(albums: [], holder: nil)),
            sleepTimer: time.sleepTimer(),
        )
    }

    private func height(_ player: PlaybackController, duration: TimeInterval, size: DynamicTypeSize) -> CGFloat {
        let sillage = Sillage(position: 0, duration: duration, isPlaying: false, onSeek: { _ in }) { SleepTimerPill() }
            .environment(player)
            .environment(\.dynamicTypeSize, size)
        return UIHostingController(rootView: sillage).sizeThatFits(in: CGSize(width: 335, height: 10_000)).height
    }

    /// Sur un iPhone de 375 pt, entre les durées comme sur sa propre ligne.
    @Test(arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility3, .accessibility5], [240.0, 3_723])
    func keepsTheSameHeightWithOrWithoutATimer(size: DynamicTypeSize, duration: TimeInterval) {
        let player = player()
        let idle = height(player, duration: duration, size: size)

        player.sleepTimer.start(minutes: 60)

        #expect(height(player, duration: duration, size: size) == idle)
    }

    /// La pastille passe sous les durées quand le morceau les allonge, pas
    /// quand elle paraît : une piste de plus d'une heure, à la même taille de
    /// texte, prend une ligne de plus sans minuterie.
    @Test func reservesAnotherLineForALongTrackAtALargeTextSize() {
        let player = player()
        let short = height(player, duration: 240, size: .accessibility3)
        let long = height(player, duration: 3_723, size: .accessibility3)

        #expect(long >= short + SonicSpacing.minTarget)
        #expect(height(player, duration: 240, size: .large) == height(player, duration: 3_723, size: .large))
    }
}
