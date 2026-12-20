import Foundation

/// Où se pose ce qu'un écran met entre les deux durées du sillage — la
/// pastille « Veille » du lecteur. Hors de la vue pour se vérifier sans
/// simulateur ; les largeurs, elles, se mesurent à la mise en page.
nonisolated enum SillageRules {

    /// Le temps écoulé d'une durée encore inconnue garde la place d'une
    /// écoute de moins de dix heures, comme sur Android : la pastille
    /// changerait sinon de ligne à « 10:00 » ou à « 1:00:00 ».
    static let unknownDurationSpan: TimeInterval = 35_999

    /// L'air de chaque côté de la pastille, au moins.
    static let gap = 8.0

    /// Les formes les plus larges que prennent le temps écoulé et le temps
    /// restant d'un morceau : sa durée entière, et le moins devant pour le
    /// restant. Tous les chiffres d'un `SonicCounter` ont la même largeur :
    /// seule leur quantité compte.
    ///
    /// On réserve leur place dès le début : ce qui reste entre les durées ne
    /// change pas quand « 9:59 » devient « 10:00 ».
    static func widestTimes(duration: TimeInterval) -> (elapsed: String, remaining: String) {
        guard duration > 0, duration.isFinite else {
            return (formatDuration(unknownDurationSpan), "--:--")
        }
        return (formatDuration(duration), formatRemaining(duration: duration, position: 0))
    }

    /// La pastille tient-elle entre les durées, centrée, sans rien couper ?
    /// Sinon elle prend sa propre ligne, dessous (#144 d'Android).
    ///
    /// La réponse ne dépend que du morceau, de la taille du texte et de la
    /// largeur, jamais de la présence de la pastille : l'allumer ferait sinon
    /// bouger tout l'écran.
    ///
    /// - Parameter times: la plus large des deux durées. La pastille est au
    ///   milieu de la ligne, au-dessus du bouton de lecture : chaque côté
    ///   compte pour la plus large.
    static func statusFitsBetweenTimes(width: Double, times: Double, status: Double) -> Bool {
        width - 2 * (times + gap) >= status
    }
}
