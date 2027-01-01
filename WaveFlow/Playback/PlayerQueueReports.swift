import Foundation

/// La file du lecteur, envoyée au serveur au fil de la lecture (PL24 à PL26) :
/// `PlaybackController` lui dit quand une piste commence, et quand la lecture
/// se laisse — pause, arrière-plan, fin de l'application. Jamais une minuterie,
/// ni un envoi à chaque saut.
///
/// Sans AVFoundation, comme [PlayerBookmarks] : il s'éprouve dans le harnais
/// Linux, sur un store en mémoire. Plus simple que le `SuiviDeLaFile`
/// d'Android : le store est synchrone, les envois n'ont pas à s'attendre, et
/// une file qui se vide n'envoie rien ([PlayQueueWrite]).
@MainActor
final class PlayerQueueReports {

    /// `nil` : rien ne part — les tests du lecteur qui n'en parlent pas.
    private let store: PersonalDataStore?

    /// Le nom de l'appareil, que les autres montrent.
    private let client: String?

    /// Le compte de la piste en cours, et son époque quand elle a commencé : des
    /// données effacées pendant la lecture ne se recréent pas (PL26).
    private var started: (account: CatalogAccount, epoch: Int)?

    /// La dernière file prise par le store.
    private var sent: PlayQueueWrite?

    /// En deçà, la position n'a pas bougé : le lecteur avance encore d'une
    /// fraction de seconde après la pause, son dernier tic arrivant plus tard.
    private static let settlingMs: Int64 = 1_000

    init(store: PersonalDataStore?, client: String?) {
        self.store = store
        self.client = client?.nonBlank
    }

    /// Une piste commence — un chargement, une répétition — à `position` : la
    /// file part, même pareille à la dernière.
    func trackStarted(_ track: QueueTrack?, in queue: [QueueTrack], at position: TimeInterval) {
        sent = nil
        started = nil
        guard let store, let account = track?.remoteTrack?.account else { return }
        started = (account, store.epoch(of: account))
        send(track, in: queue, at: position)
    }

    /// La lecture se laisse à `position`. Rien ne repart si rien n'a bougé : en
    /// pause depuis, l'application qui repasse en arrière-plan remettrait sinon
    /// sa vieille file à la place de celle qu'un autre appareil joue.
    func playbackLeft(_ track: QueueTrack?, in queue: [QueueTrack], at position: TimeInterval) {
        send(track, in: queue, at: position)
    }

    private func send(_ track: QueueTrack?, in queue: [QueueTrack], at position: TimeInterval) {
        guard let store, let started, let currentID = track?.remoteTrack?.song.id else { return }
        // Toute la file, ou rien : tronquée, elle tromperait qui la reprend
        // (PL25).
        let trackIDs = queue.compactMap { $0.remoteTrack?.song.id }
        guard trackIDs.count == queue.count, let write = PlayQueueWrite(
            trackIDs: trackIDs,
            currentID: currentID,
            positionMs: BookmarkRules.milliseconds(position),
            client: client,
        ), hasMoved(write) else { return }
        // Un refus ne se dit pas, comme celui d'un signet : la lecture continue.
        if store.sendPlayQueue(write, as: started.account, epoch: started.epoch) { sent = write }
    }

    private func hasMoved(_ write: PlayQueueWrite) -> Bool {
        guard let sent else { return true }
        return write.currentID != sent.currentID || write.trackIDs != sent.trackIDs
            || abs(write.positionMs - sent.positionMs) >= Self.settlingMs
    }
}
