import Foundation

/// La file est-elle allée au bout d'elle-même ? Le `isEnded` d'Android, dont
/// l'accueil tire « Écoute terminée » (`HomeListening`).
///
/// Vrai quand le dernier morceau a fini de jouer sans répétition et que le
/// lecteur s'est arrêté : l'étape `.stop` rendue par la file **à la fin
/// naturelle** d'un morceau. Un fait du lecteur, pas une conclusion : la
/// répétition ou l'aléatoire changés après coup se relisent à l'affichage.
///
/// Le fait cesse dès que le lecteur repart, comme Media3 quitte
/// `STATE_ENDED` : lecture relancée, saut, autre morceau chargé, ou toute
/// autre étape de file. Un « suivant » appuyé sur le dernier morceau rend
/// aussi `.stop`, mais personne n'a écouté la file jusqu'au bout : il ne pose
/// pas le fait, et ne l'efface pas non plus. Une file déjà au bout y reste,
/// comme Media3, qui n'a rien à suivre.
///
/// Une valeur sans lecteur, que `PlaybackController` nourrit de ce qui lui
/// arrive, sur le modèle de [ListeningTally] : c'est ce qui la rend
/// vérifiable sans simulateur. Usage :
/// - chaque étape de file exécutée, avec son origine, passe par
///   [follow(_:from:)], **avant** ce qu'elle fait au lecteur ;
/// - chaque saut demandé passe par [seeked()], sauf le retour au début que
///   fait `.stop` lui-même : il fait partie de l'arrêt ;
/// - chaque passage du lecteur en lecture passe par [resumed()] ;
/// - chaque morceau chargé passe par [loaded()].
nonisolated struct QueueEnd: Sendable, Equatable {

    /// D'où vient une étape de file.
    enum Origin: Sendable {
        /// Le morceau courant a fini de jouer.
        case naturalEnd
        /// Un geste : bouton, écran verrouillé, feuille de la file.
        case gesture
    }

    /// La file est allée au bout d'elle-même.
    private(set) var reached = false

    init() {}

    /// Une étape de file va être exécutée.
    mutating func follow(_ step: PlaybackStep, from origin: Origin) {
        switch step {
        case .stop:
            if origin == .naturalEnd { reached = true }
        case .play, .restart, .rewind:
            reached = false
        }
    }

    /// Le lecteur saute ailleurs dans le morceau.
    mutating func seeked() { reached = false }

    /// Le lecteur joue de nouveau, quelle qu'en soit la commande : appli,
    /// écran verrouillé, casque.
    mutating func resumed() { reached = false }

    /// Un morceau est chargé dans le lecteur.
    mutating func loaded() { reached = false }
}
