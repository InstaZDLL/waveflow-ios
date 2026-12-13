import Foundation

/// Les seuils des signets (D29 de `../waveflow-android/docs/donnees-personnelles.md`),
/// en fonctions pures : le portage de `ReglesDesSignets` d'Android, à la
/// milliseconde comme lui et comme le serveur.
///
/// Du domaine pur, sans lecteur ni stockage : `PlayerBookmarks` les applique
/// au fil de la lecture, et ils s'éprouvent dans le harnais Linux.
nonisolated enum BookmarkRules {

    /// Une piste longue dure 10 minutes au moins : seule elle a un signet.
    static let longTrackMs: Int64 = 10 * 60_000

    /// Une piste « commence » tant qu'elle est à 5 s au plus de son début.
    static let startWindowMs: Int64 = 5_000

    /// Plus près du début, ni reprise ni signet.
    static let fromStartMs: Int64 = 30_000

    /// À 60 s de la fin ou moins, la piste est écoutée.
    static let beforeEndMs: Int64 = 60_000

    /// Ce que la position atteinte fait du signet.
    enum Write: Equatable, Sendable {
        case set(positionMs: Int64)
        case remove
        case nothing
    }

    static func isLong(durationMs: Int64) -> Bool { durationMs >= longTrackMs }

    /// Où reprendre une piste de `durationMs` qui commence à `positionMs`,
    /// son signet étant à `bookmarkMs` ; `nil` si elle ne reprend pas.
    ///
    /// Un signet à 60 s de la fin ou moins dit une piste écoutée : rien ne
    /// reprend.
    static func resumePoint(durationMs: Int64, positionMs: Int64, bookmarkMs: Int64?) -> Int64? {
        guard let bookmarkMs,
              isLong(durationMs: durationMs),
              positionMs <= startWindowMs,
              bookmarkMs >= fromStartMs,
              bookmarkMs < durationMs - beforeEndMs
        else { return nil }
        return bookmarkMs
    }

    /// Le signet d'une piste de `durationMs` mise en pause, quittée ou
    /// arrêtée à `positionMs`.
    static func write(durationMs: Int64, positionMs: Int64) -> Write {
        guard isLong(durationMs: durationMs) else { return .nothing }
        if positionMs >= durationMs - beforeEndMs { return .remove }
        if positionMs >= fromStartMs { return .set(positionMs: positionMs) }
        return .nothing
    }

    /// Une position du lecteur, en secondes, à la milliseconde entière vers
    /// le bas. Une valeur non finie ou négative vaut 0, une valeur hors de
    /// portée d'un `Int64` en est bornée — `Int64(_:)` planterait.
    static func milliseconds(_ seconds: TimeInterval) -> Int64 {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        let ms = (seconds * 1000).rounded(.down)
        return ms >= Double(Int64.max) ? .max : Int64(ms)
    }
}
