import Foundation

/// Ce que le lecteur montre des paroles, hors de SwiftUI pour s'éprouver
/// sous Linux : la ligne chantée, la position qui la suit entre deux tics,
/// l'opacité de chaque ligne et les textes des états (P11 à P19 de
/// `docs/paroles.md`, d'après `LyricsPane.kt` et `LyricsFollow.kt`).
nonisolated enum LyricsRules {

    // MARK: - Ligne chantée

    /// L'indice de la ligne chantée à `position` (en millisecondes) : la
    /// dernière commencée, `nil` avant la première. Les lignes sont rangées
    /// par instant ([Lrc], [EmbeddedLyrics] et le serveur les rendent ainsi) ;
    /// de deux lignes au même instant, la dernière.
    static func sungLine(in lines: [SyncedLine], at position: Int) -> Int? {
        var low = 0
        var high = lines.count - 1
        var found: Int?
        while low <= high {
            let middle = (low + high) / 2
            if lines[middle].start <= position {
                found = middle
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return found
    }

    /// Le début de la première ligne après `position`, `nil` après la
    /// dernière : l'instant où la ligne chantée changera.
    static func nextLineStart(in lines: [SyncedLine], after position: Int) -> Int? {
        lines.first { $0.start > position }?.start
    }

    /// L'intervalle entre deux positions publiées par le lecteur pendant la
    /// lecture : l'observateur périodique de [PlaybackController].
    static let positionTick: Duration = .milliseconds(500)

    /// La position que suivent les paroles, en millisecondes : la dernière
    /// publiée par le lecteur, prolongée du temps écoulé depuis — **au plus
    /// un tic**. Au-delà, un lecteur qui cale sans le dire ferait défiler
    /// des paroles qu'il ne chante pas (P13). En pause, celle du lecteur.
    ///
    /// Bornée à ce qu'on écrit d'une durée ([longestWrittenDuration], plus que
    /// l'instant de n'importe quelle ligne) **avant** la conversion :
    /// `Int(_:)` plante sur un `.nan`, un infini ou une valeur qu'un `Int` ne
    /// tient pas, et un saut dans un morceau sans durée connue n'a pas de
    /// borne haute.
    static func followedPosition(last: TimeInterval, elapsed: Duration, playing: Bool) -> Int {
        let seconds = last.isFinite ? min(max(last, 0), TimeInterval(longestWrittenDuration)) : 0
        let base = Int((seconds * 1000).rounded(.down))
        guard playing else { return base }
        let ahead = min(max(elapsed, .zero), positionTick)
        return base + Int(ahead / .milliseconds(1))
    }

    // MARK: - Opacité (P18)

    /// Les lignes à venir, par distance : voisine, deux plus loin, au-delà.
    static let upcomingOpacities: [Double] = [1, 0.74, 0.54, 0.38]
    /// La ligne tout juste chantée, encore lisible.
    static let justSungOpacity = 0.5
    /// Les lignes plus anciennes, effacées.
    static let pastOpacity = 0.3
    /// Toutes les lignes pendant un parcours, à égalité.
    static let browsingOpacity = 0.7
    /// L'agrandissement de la ligne chantée.
    static let sungScale = 1.05

    /// L'opacité de la ligne `index` quand `sung` est chantée (`nil` avant
    /// la première) : pleine pour la chantée, s'effaçant avec la distance
    /// pour les autres — celles à venir moins vite, on les lit d'avance.
    static func opacity(of index: Int, sung: Int?, browsing: Bool) -> Double {
        let sung = sung ?? -1
        if index == sung { return 1 }
        if browsing { return browsingOpacity }
        if index == sung - 1 { return justSungOpacity }
        if index < sung { return pastOpacity }
        return upcomingOpacities[min(max(index - sung, 1), upcomingOpacities.count - 1)]
    }

    /// Le délai après lequel un parcours rend la main au suivi.
    static let browseResume: Duration = .seconds(5)

    // MARK: - Textes (P19)

    /// Ce que montre une ligne horodatée vide : un temps sans paroles.
    static let instrumental = "♪"

    /// Le texte d'une ligne synchronisée tel qu'il s'affiche.
    static func displayed(_ line: SyncedLine) -> String {
        line.text.isEmpty ? instrumental : line.text
    }

    /// Le geste d'une ligne pour VoiceOver : « Aller à 1 minute 23 secondes », la
    /// durée dite plutôt que lue chiffre à chiffre.
    static func seekLabel(_ line: SyncedLine) -> String {
        "Aller à \(spokenDuration(TimeInterval(line.start) / 1000))"
    }

    /// Ce que VoiceOver dit d'une ligne vide, plutôt que « note de musique ».
    static let instrumentalLabel = "Passage instrumental"

    /// L'étiquette au-dessus de paroles simples.
    static let plainLabel = "PAROLES"

    static let searching = "Recherche des paroles…"
    static let absentTitle = "Pas de paroles pour ce morceau."
    static let unavailableTitle = "Paroles indisponibles."
    static let unavailableDetail = "Le serveur n'a pas répondu."
    /// Le morceau d'une file qui a quitté son compte : ses paroles ne se
    /// demandent plus, même si le compte est revenu.
    static let withheldDetail = "Ce morceau vient d'un compte qui n'est plus celui de la lecture."
    static let retry = "Réessayer"
    static let backToArtwork = "Revenir à la pochette"
    static let backToLine = "Revenir à la ligne"
    /// La pastille qui montre les paroles, et son action d'accessibilité.
    static let show = "Paroles"

    /// Où WaveFlow a cherché les paroles qu'il n'a pas trouvées : pour un
    /// fichier de l'appareil, ses tags puis un `.lrc` du même nom à côté de
    /// lui, sans réseau ; pour un morceau du serveur, le serveur.
    static func absentDetail(for track: QueueTrack) -> String {
        switch track {
        case .local:
            "WaveFlow les lit dans les tags du fichier, ou dans un fichier .lrc du même nom posé à côté de lui."
        case .remote:
            "Le serveur n'en connaît pas pour ce morceau."
        }
    }
}
