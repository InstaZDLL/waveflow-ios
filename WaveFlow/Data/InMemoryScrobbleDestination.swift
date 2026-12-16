import Foundation

/// Un faux serveur des écoutes, pour les tests et la galerie : il retient ce
/// qu'on lui envoie et refuse comme le client réel.
///
/// Comme `CatalogClient`, il ne répond qu'au compte connecté ([holder]) : une
/// écoute ou un signal d'un autre compte lève `CancellationError` sans rien
/// retenir. Sans titulaire, il prend tout — la galerie n'a pas de session.
final class InMemoryScrobbleDestination: ScrobbleDestination {

    /// Un envoi reçu.
    struct Call: Equatable, Sendable {
        let trackID: String
        let account: CatalogAccount

        /// L'identifiant d'opération d'une écoute ; `nil` pour un signal.
        let operationID: UUID?

        let playedAtMs: Int64?

        var isNowPlaying: Bool { operationID == nil }
    }

    /// Le compte connecté ; `nil` : tout est pris.
    var holder: CatalogAccount?

    /// Les envois partis jusqu'au serveur, dans l'ordre — refusés compris.
    private(set) var calls: [Call] = []

    /// Les écoutes reçues, dans l'ordre — refusées comprises : chaque essai
    /// y entre, qu'il ait réussi ou non ; ce que la file a remis se lit sur
    /// elle (`ScrobbleStore.pending`).
    var submitted: [Call] { calls.filter { !$0.isNowPlaying } }

    /// Les signaux « en cours d'écoute », dans l'ordre.
    var announced: [Call] { calls.filter(\.isNowPlaying) }

    /// Les réponses à rendre aux prochaines écoutes, dans l'ordre ; vide, il
    /// prend tout.
    var submitFailures: [any Error] = []

    /// Les réponses aux vérifications de piste, dans l'ordre ; vide, la piste
    /// a disparu — ce que dit d'ordinaire le `404` d'une écoute.
    var trackPresences: [Result<TrackPresence, any Error>] = []

    /// Les morceaux vérifiés, dans l'ordre.
    private(set) var checkedTrackIDs: [String] = []

    /// Appelé à la réception de chaque écoute, avant sa réponse : ce que
    /// voit un serveur qui la reçoit.
    var onSubmit: ((PendingScrobble) -> Void)?

    /// Vrai : chaque signal attend [releaseAnnouncements()] ou son annulation
    /// avant de rendre la main — de quoi garder un signal en vol, comme une
    /// requête que le serveur n'a pas encore servie et que l'annulation
    /// ferme.
    var holdsAnnouncements = false

    /// Vrai : un signal retenu le reste malgré son annulation, jusqu'à
    /// [releaseAnnouncements()] — comme une requête annulée pendant un
    /// renouvellement du jeton, que `ServerConnection` mène à son terme hors
    /// de la tâche de l'appelant.
    var announcementsOutliveCancellation = false

    /// Les signaux partis et pas encore finis.
    private(set) var announcementsInFlight = 0

    /// Le plus de signaux en vol à la fois (N18).
    private(set) var mostAnnouncementsInFlight = 0

    private var heldAnnouncements: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(holder: CatalogAccount? = nil) {
        self.holder = holder
    }

    func submit(_ scrobble: PendingScrobble) async throws {
        try check(scrobble.account)
        calls.append(Call(
            trackID: scrobble.trackID,
            account: scrobble.account,
            operationID: scrobble.operationID,
            playedAtMs: scrobble.playedAtMs,
        ))
        onSubmit?(scrobble)
        // Une suspension, comme une vraie requête : ce qui se passe pendant
        // l'envoi se passe avant sa réponse.
        await Task.yield()
        // Comme le client réel : une réponse arrivée sous un autre titulaire
        // n'appartient plus à personne, et l'écoute n'est pas remise.
        try check(scrobble.account)
        if !submitFailures.isEmpty { throw submitFailures.removeFirst() }
    }

    func announceNowPlaying(trackID: String, for account: CatalogAccount) async throws {
        try check(account)
        calls.append(Call(trackID: trackID, account: account, operationID: nil, playedAtMs: nil))
        announcementsInFlight += 1
        mostAnnouncementsInFlight = max(mostAnnouncementsInFlight, announcementsInFlight)
        defer { announcementsInFlight -= 1 }
        guard holdsAnnouncements else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // Annulé avant même d'attendre : il finit aussitôt.
                if Task.isCancelled { return continuation.resume() }
                heldAnnouncements[id] = continuation
            }
        } onCancel: {
            Task { @MainActor in
                guard !self.announcementsOutliveCancellation else { return }
                self.release(id)
            }
        }
    }

    func trackPresence(trackID: String, for account: CatalogAccount) async throws -> TrackPresence {
        try check(account)
        checkedTrackIDs.append(trackID)
        await Task.yield()
        try check(account)
        guard !trackPresences.isEmpty else { return .gone }
        return try trackPresences.removeFirst().get()
    }

    /// Laisse finir les signaux retenus.
    func releaseAnnouncements() {
        heldAnnouncements.keys.forEach(release)
    }

    private func release(_ id: UUID) {
        heldAnnouncements.removeValue(forKey: id)?.resume()
    }

    private func check(_ account: CatalogAccount) throws {
        try Task.checkCancellation()
        if let holder, holder != account { throw CancellationError() }
    }
}
