import Foundation

/// Formate une durée en `m:ss` (ou `h:mm:ss` au-delà d'une heure).
///
/// `String(format:)` sans locale utilise la locale POSIX : ce sont des
/// chiffres et des deux-points, pas du texte à traduire, et certaines locales
/// substituent des chiffres non arabes.
nonisolated func formatDuration(_ seconds: TimeInterval) -> String {
    guard seconds.isFinite else { return "0:00" }

    let total = Int(max(seconds, 0))
    let hours = total / 3600
    let minutes = (total % 3600) / 60
    let secs = total % 60

    return hours > 0
        ? String(format: "%d:%02d:%02d", hours, minutes, secs)
        : String(format: "%d:%02d", minutes, secs)
}

/// Durée cumulée d'une liste, en « 12 min » / « 1 h 04 » — pour les en-têtes
/// d'album et d'artiste, où la seconde près n'apporte rien.
nonisolated func formatTotalDuration(_ seconds: TimeInterval) -> String {
    let minutes = Int(max(seconds, 0)) / 60
    guard minutes >= 60 else { return "\(minutes) min" }
    return String(format: "%d h %02d", minutes / 60, minutes % 60)
}

/// Le temps restant, en négatif — « −1:07 » —, sauf dans la dernière
/// seconde : « −0:00 » n'est pas un temps qu'on lit, la fin s'écrit « 0:00 ».
///
/// Le restant plutôt que la durée totale, à droite du sillage : c'est ce
/// qu'on se demande en écoutant (spec Sonic Editorial, Now Playing). Le signe
/// est le moins typographique (U+2212), de la largeur des chiffres.
nonisolated func formatRemaining(duration: TimeInterval, position: TimeInterval) -> String {
    let remaining = duration - position
    guard remaining.isFinite, remaining >= 1 else { return formatDuration(0) }
    return "\u{2212}" + formatDuration(remaining)
}

/// Une durée dite en toutes lettres, pour VoiceOver : « 1 minute 5 secondes ».
///
/// « 1:05 » se lit mal à voix haute — selon la voix, comme une heure du jour.
/// Les unités nulles se taisent (« 4 minutes », pas « 4 minutes 0 seconde »),
/// sauf quand tout est nul. Zéro et un au singulier, comme le veut le
/// français.
nonisolated func spokenDuration(_ seconds: TimeInterval) -> String {
    let total = seconds.isFinite ? Int(max(seconds, 0)) : 0
    let parts = [
        (total / 3600, "heure"),
        ((total % 3600) / 60, "minute"),
        (total % 60, "seconde"),
    ]
    .filter { $0.0 > 0 }
    .map { count, unit in "\(count) \(unit)\(count > 1 ? "s" : "")" }
    return parts.isEmpty ? "0 seconde" : parts.joined(separator: " ")
}

/// Où en est la lecture, dit à VoiceOver : « 1 minute 5 secondes sur
/// 3 minutes », ou « Durée inconnue » tant que le fichier ne la donne pas.
///
/// Une seule formule pour le grand sillage et le mini-lecteur, dont le
/// sillage compact se tait : les deux disent la même chose du même morceau.
nonisolated func spokenProgress(position: TimeInterval, duration: TimeInterval) -> String {
    guard duration > 0, duration.isFinite else { return "Durée inconnue" }
    return "\(spokenDuration(position)) sur \(spokenDuration(duration))"
}
