import Foundation
import Observation

/// Les paroles du morceau courant, cherchées **seulement quand on les
/// regarde** (P6 à P8 de `docs/paroles.md`, `LyricsFeed.kt` d'Android).
///
/// Construite une fois par `WaveFlowApp` et posée dans l'environnement : le
/// choix de montrer les paroles tient d'un morceau à l'autre et quand on
/// replie le lecteur, comme sur Android. Le lecteur plein écran lui dit
/// quel morceau il montre ([update(track:)]) et si la zone des paroles est
/// à l'écran ([setOnScreen(_:)]) ; elle ne cherche que si les trois sont
/// réunis.
///
/// Hors de SwiftUI pour s'éprouver sous Linux (`LyricsFeedTests`).
@Observable
final class LyricsFeed {

    /// Les paroles remplacent la pochette (P11) : le choix de l'utilisateur.
    private(set) var isShown = false

    /// Le morceau pour lequel [result] a été cherché : l'écran ne dessine que
    /// les paroles du morceau qu'il affiche (P8).
    private(set) var trackID: QueueTrack.ID?

    /// `nil` tant que la recherche court, ou tant que rien n'a été cherché
    /// pour [trackID].
    private(set) var result: LyricsResult?

    @ObservationIgnored private var track: QueueTrack?
    @ObservationIgnored private var onScreen = false
    /// La recherche en cours ; lue par les tests, qui l'attendent.
    @ObservationIgnored private(set) var search: Task<Void, Never>?
    @ObservationIgnored private let repository: LyricsRepository

    init(repository: LyricsRepository) {
        self.repository = repository
    }

    /// Ce que l'écran doit montrer pour `track` : le résultat s'il lui
    /// appartient, `nil` (recherche en cours) sinon.
    func result(for track: QueueTrack) -> LyricsResult? {
        trackID == track.id ? result : nil
    }

    /// Remplace la pochette par les paroles, ou l'inverse.
    func toggle() {
        isShown.toggle()
        refresh()
    }

    /// Ramène la pochette (« Revenir à la pochette »).
    func hide() {
        guard isShown else { return }
        isShown = false
        refresh()
    }

    /// La zone des paroles entre à l'écran, ou en sort — le lecteur s'ouvre
    /// ou se replie, sa disposition compacte la retire. Le choix [isShown]
    /// tient ; rien ne se cherche pour une zone absente (P6).
    func setOnScreen(_ visible: Bool) {
        guard visible != onScreen else { return }
        onScreen = visible
        refresh()
    }

    /// Le morceau que montre le lecteur.
    func update(track: QueueTrack?) {
        guard track?.id != self.track?.id else { return }
        self.track = track
        refresh()
    }

    /// Cherche de nouveau, après un serveur qui n'a pas répondu (P17).
    func retry() {
        guard result == .unavailable else { return }
        result = nil
        refresh()
    }

    /// Relance ou arrête la recherche selon ce qui a changé.
    ///
    /// Toute recherche en cours s'arrête d'abord : un changement de morceau
    /// ne peut pas laisser une réponse tardive s'afficher sous le suivant
    /// (P8), et une zone qui quitte l'écran n'attend plus rien. Une
    /// recherche interrompue ne laisse aucun résultat : la suivante repart.
    /// Ce qui a été trouvé pour le morceau montré reste — rouvrir les
    /// paroles ne cherche pas deux fois, et le dépôt garde de toute façon les
    /// derniers morceaux (P7).
    private func refresh() {
        search?.cancel()
        search = nil
        guard isShown, onScreen, let track else { return }
        if trackID == track.id, let result, result != .unavailable { return }
        trackID = track.id
        result = nil
        let repository = self.repository
        search = Task { [weak self] in
            let found = await repository.lyrics(for: track)
            guard let self, let found, !Task.isCancelled, self.trackID == track.id else { return }
            self.result = found
            self.search = nil
        }
    }
}
