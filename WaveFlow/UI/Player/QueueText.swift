import Foundation

/// Ce que le lecteur et la feuille disent de la file — les libellés
/// d'Android (`PlaybackRules.kt`), au mot près, sauf l'annonce du bouton en
/// répétition d'un titre ([buttonDescription]).
///
/// Foundation seule, à part de la feuille : compilé et testé aussi par le
/// harnais Linux.
nonisolated enum QueueText {

    /// L'en-tête de ce qui suit : le compte, et ce que l'aléatoire ou la
    /// répétition changent à l'ordre.
    static func upcomingNote(count: Int, shuffled: Bool, repeatMode: RepeatMode) -> String {
        let label = "À suivre · " + countOf(count, "morceau", "morceaux")
        switch repeatMode {
        case .one: return label + " · ce titre se répète"
        case _ where shuffled: return label + " · ordre aléatoire"
        case .all: return label + " · puis la file reprend"
        case .off: return label
        }
    }

    /// Ce qui vient quand plus rien n'est à suivre.
    static func endNote(repeatMode: RepeatMode) -> String {
        switch repeatMode {
        case .one: "Ce titre se répète ensuite."
        case .all: "La file reprend ensuite au début."
        case .off: "Fin de la file."
        }
    }

    /// Ce que le bouton de la suite dit à VoiceOver : ce qui jouera vraiment
    /// ensuite.
    ///
    /// - En répétition d'un titre, ce titre : compter les morceaux de la file
    ///   annonçait une suite qui ne vient pas. Android dit encore le compte
    ///   (`queueButtonDescription`) ; l'écart est à reporter là-bas.
    /// - La file finie, en répétition de la file, le prochain ne vient pas
    ///   « ensuite » d'un compte nul : la file reprend avec lui.
    /// - Sinon, combien de morceaux suivent, puis le prochain.
    static func buttonDescription(upcoming: Int, next: String?, repeatMode: RepeatMode) -> String {
        if repeatMode == .one { return "Voir la file — ce titre se répète ensuite" }
        if upcoming == 0, let next { return "Voir la file — la file reprend avec \(next)" }
        return "Voir la file — " + countOf(upcoming, "morceau", "morceaux") + " ensuite"
            + (next.map { " ; ensuite : \($0)" } ?? "")
    }

    /// « 1 morceau », « 1 200 morceaux » : zéro et un au singulier, les
    /// milliers séparés comme ailleurs ([formatCount]).
    private static func countOf(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(formatCount(count)) \(count > 1 ? plural : singular)"
    }
}
