import Foundation

/// Une reprise au signet, que l'écran annonce (« Repris à 1:23:45 ») avec
/// « Depuis le début » (D29).
///
/// Elle ne vaut que pour la lecture qui a repris ([reading]) : chaque
/// changement de piste, chaque répétition et l'arrêt en commencent une
/// autre, et l'avis d'une lecture passée ne ramène rien au début — pas même
/// le même titre relancé.
nonisolated struct BookmarkResume: Equatable, Sendable {

    /// Le numéro de la lecture reprise, que tient [PlayerBookmarks].
    let reading: Int

    let trackID: String

    /// Le compte ouvert quand la piste a commencé : c'est sous lui que son
    /// signet s'efface si l'on demande le début.
    let account: CatalogAccount

    /// L'époque de ce compte à cet instant (D8 bis).
    let epoch: Int

    let positionMs: Int64

    var position: TimeInterval { TimeInterval(positionMs) / 1000 }

    /// Ce que dit l'avis.
    var message: String { "Repris à \(formatDuration(position))" }
}

/// Les signets des pistes longues du serveur, au fil de la lecture (D29) :
/// `PlaybackController` lui dit quand une piste commence, est mise en pause,
/// quittée, finie ou arrêtée ; il lit et écrit les signets du compte de la
/// piste par `PersonalDataStore`. Le portage de `SignetsDuLecteur` et de
/// `SuiviDesSignets` d'Android, sans AVFoundation : il s'éprouve dans le
/// harnais Linux, sur un store en mémoire.
///
/// Plus simple qu'Android sur deux points, parce que tout vit sur le main
/// actor et que le store est synchrone :
///
/// - la reprise se décide **à l'instant où la piste commence**, en lisant la
///   vue du compte ouvert ; Android attend sa base, puis revérifie que la
///   piste est encore là. Une écriture demandée juste avant (la piste quittée
///   pour elle-même, une répétition après un effacement) est déjà dans la
///   vue, par-dessus la projection (D16) : rien ne relit un signet périmé ;
/// - les écritures n'ont pas à s'attendre l'une l'autre : chacune entre en
///   file dans l'ordre des demandes, et D17 fond celles d'une même piste.
///
/// Une piste de l'appareil n'a jamais de signet : elle n'a pas d'identifiant
/// côté serveur (D23).
@MainActor
final class PlayerBookmarks {

    /// La piste de la lecture en cours, telle qu'elle a commencé.
    private struct Started {
        let trackID: String

        /// Le compte de la piste — celui ouvert quand elle a commencé, puisque
        /// le lecteur ne lance une file du serveur que sous lui (N3).
        let account: CatalogAccount

        /// L'époque de ce compte à cet instant : si ses données sont effacées
        /// pendant la lecture, rien ne se recrée (D8 bis).
        let epoch: Int

        /// La durée du catalogue, comme Android (`durationMs` de ses
        /// métadonnées) : celle de l'item peut différer d'une seconde, et
        /// changerait sinon la piste de catégorie en route.
        let durationMs: Int64
    }

    /// `nil` : aucun signet ni reprise — les tests du lecteur qui n'en
    /// parlent pas.
    private let store: PersonalDataStore?

    /// Le numéro de la lecture en cours : chaque piste qui commence et l'arrêt
    /// l'avancent.
    private(set) var reading = 0

    private var started: Started?

    /// La piste de la lecture en cours est allée à son terme, et rien ne l'a
    /// relancée depuis. Ce qui la laisse ensuite — le morceau suivant qui se
    /// charge, la pause de la fin de file — ne réécrit pas le signet qu'elle
    /// vient d'effacer : la position que le lecteur en garde est celle du
    /// dernier tic, qui peut dater (Android ne la laisse pas, il la finit).
    private var finished = false

    init(store: PersonalDataStore?) {
        self.store = store
    }

    /// Une nouvelle lecture commence sur `track` — un chargement, une
    /// répétition —, à `position`. La lecture d'avant doit avoir été laissée
    /// ([trackLeft(at:)]) ou finie ([trackFinished()]) : c'est son compte et
    /// sa durée qui servent alors.
    ///
    /// - Parameter afterNaturalEnd: la lecture d'avant est allée à son terme
    ///   et celle-ci la suit d'elle-même (répétition, file qui reboucle), sans
    ///   geste.
    /// - Returns: la reprise, si la piste est longue, à 5 s au plus de son
    ///   début, et que son signet le dit. Le saut est à faire par
    ///   l'appelant, par le seul chemin des sauts du lecteur.
    func trackStarted(
        _ track: QueueTrack?,
        at position: TimeInterval,
        afterNaturalEnd: Bool = false,
    ) -> BookmarkResume? {
        // La même piste qui recommence d'elle-même au bout de sa lecture —
        // une répétition — est écoutée : elle part du début, même si la base
        // a refusé d'effacer son signet. Android relit le signet après
        // l'effacement, et reprendrait sur ce refus. Un lancement explicite,
        // lui, reprend au signet resté, comme sur Android.
        let repeating = afterNaturalEnd && finished && started?.trackID == track?.remoteTrack?.song.id
        reading += 1
        finished = false
        guard let store, let remote = track?.remoteTrack else {
            started = nil
            return nil
        }
        let piece = Started(
            trackID: remote.song.id,
            account: remote.account,
            epoch: store.epoch(of: remote.account),
            durationMs: Int64(remote.song.durationMs),
        )
        started = piece
        guard !repeating,
              let bookmark = store.bookmark(trackID: piece.trackID, under: piece.account),
              let point = BookmarkRules.resumePoint(
                  durationMs: piece.durationMs,
                  positionMs: BookmarkRules.milliseconds(position),
                  bookmarkMs: bookmark.positionMs,
              )
        else { return nil }
        return BookmarkResume(
            reading: reading,
            trackID: piece.trackID,
            account: piece.account,
            epoch: piece.epoch,
            positionMs: point,
        )
    }

    /// La piste est mise en pause, quittée pour une autre ou arrêtée à
    /// `position` : son signet suit la position atteinte.
    ///
    /// - Returns: vrai si la base a pris une écriture du signet — un échec
    ///   d'effacement affiché ne vaut alors plus.
    @discardableResult
    func trackLeft(at position: TimeInterval) -> Bool {
        guard let started, !finished else { return false }
        let write = BookmarkRules.write(durationMs: started.durationMs, positionMs: BookmarkRules.milliseconds(position))
        return apply(write, to: started)
    }

    /// La piste est allée à son terme : elle est écoutée, son signet s'efface.
    ///
    /// - Returns: `true` si la base a pris l'effacement — un échec
    ///   d'effacement affiché ne vaut alors plus, comme après une écriture.
    @discardableResult
    func trackFinished() -> Bool {
        guard let started else { return false }
        finished = true
        guard BookmarkRules.isLong(durationMs: started.durationMs) else { return false }
        return apply(.remove, to: started)
    }

    /// La lecture repart — la file arrêtée sur son dernier morceau qu'on
    /// relance : la même lecture, comme sur Android, et ses pauses écrivent
    /// de nouveau.
    func playbackResumed() {
        finished = false
    }

    /// La file se vide : la piste en cours garde sa position, et plus rien ne
    /// reprend — un avis encore affiché ne vaut plus.
    func stopped(at position: TimeInterval) {
        trackLeft(at: position)
        started = nil
        finished = false
        reading += 1
    }

    /// La lecture de `resume` est-elle encore en cours ?
    func isCurrent(_ resume: BookmarkResume) -> Bool {
        resume.reading == reading && started?.trackID == resume.trackID
    }

    /// « Depuis le début » : efface le signet de la reprise, si sa lecture
    /// est encore en cours.
    ///
    /// - Returns: vrai une fois l'effacement en file ; faux si la lecture est
    ///   passée ou si la base l'a refusé — l'écran dit alors l'échec.
    func removeBookmark(of resume: BookmarkResume) -> Bool {
        guard isCurrent(resume), let store else { return false }
        return store.removeBookmark(trackID: resume.trackID, as: resume.account, epoch: resume.epoch)
    }

    @discardableResult
    private func apply(_ write: BookmarkRules.Write, to started: Started) -> Bool {
        guard let store else { return false }
        // Un refus — données effacées depuis le début de la piste, file
        // fermée (D21 bis) — ne se dit pas : la lecture continue, comme sur
        // Android, où un signet perdu ne vaut pas une piste arrêtée.
        switch write {
        case .set(let positionMs):
            return store.setBookmark(
                trackID: started.trackID,
                at: .milliseconds(positionMs),
                as: started.account,
                epoch: started.epoch,
            )
        case .remove:
            return store.removeBookmark(trackID: started.trackID, as: started.account, epoch: started.epoch)
        case .nothing:
            return false
        }
    }
}
