import Foundation

/// Un lien de partage à créer (PL19 à PL21 d'Android) : des titres du serveur,
/// dans l'ordre affiché.
///
/// Il ne passe pas par la file d'écritures : l'adresse n'est rendue que par la
/// réponse, et un lien créé plus tard n'aurait plus personne à qui le donner.
/// L'identifiant d'opération naît avec le geste, et « Réessayer » le reprend :
/// une réponse perdue ne fait pas deux liens.
nonisolated struct ShareRequest: Hashable, Sendable {

    /// Le plus de titres que le serveur prend dans un partage.
    static let maxTracks = 400

    let operationID: UUID

    let trackIDs: [String]

    /// Le nom de l'album ou de la playlist, que montre la page du partage ;
    /// `nil` pour un titre seul, comme Android.
    let description: String?

    init(operationID: UUID = UUID(), trackIDs: [String], description: String?) {
        self.operationID = operationID
        self.trackIDs = trackIDs
        self.description = description?.nonBlank
    }
}

/// Ce que seule la création d'un partage peut refuser.
nonisolated enum ShareError: Error, Equatable {

    /// Le serveur ne sait pas quelle adresse donner au lien (`409`
    /// `share_address_missing`, ou aucune adresse utilisable dans sa réponse).
    case noPublicAddress
}
