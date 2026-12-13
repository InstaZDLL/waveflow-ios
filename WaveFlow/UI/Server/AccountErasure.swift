import Foundation

/// « Se déconnecter et effacer ses données » (D8 bis), hors de la vue qui
/// l'offre, pour que son ordre se prouve par un test.
///
/// L'ordre est ce qui compte : la session se ferme sur l'appareil, le store
/// l'apprend, les données du compte s'effacent — et seulement ensuite la
/// révocation part au serveur, sans être attendue. Un `POST auth/logout` qui
/// ne répond pas ne retarde donc pas l'effacement : l'app peut être tuée
/// pendant qu'il court, les favoris, notes, historique, signets et écritures
/// en attente du compte ne repartiront pas à sa prochaine connexion, comme
/// la confirmation l'a promis. Et l'échec se dit tout de suite, quand
/// l'écran qui le montre est encore là.
@MainActor
enum AccountErasure {

    /// Une demande d'effacement : le compte, et le nombre de ses ouvertures
    /// quand elle a été faite — un compte rouvert depuis garde ses données
    /// (`PersonalDataStore.eraseData` l'abandonne alors).
    struct Request: Equatable {
        let account: CatalogAccount
        let openings: Int
    }

    /// Ferme la session de `account`, efface ses données, puis lance la
    /// révocation.
    ///
    /// - Returns: la demande, que « Réessayer » rejoue après un échec, et
    ///   l'issue de l'effacement.
    static func signOutErasingData(
        of account: CatalogAccount,
        connection: ServerConnection,
        personalData: PersonalDataStore,
    ) async -> (request: Request, erasure: PersonalDataErasure) {
        // Les ouvertures se lisent avant la fermeture : la demande vaut pour
        // la session qu'elle ferme.
        let request = Request(account: account, openings: personalData.openings(of: account))
        let revocation = connection.signOutLocally()
        // Le store apprend la fermeture tout de suite, plutôt qu'au prochain
        // passage de `RootView`, qui la lui redira sans effet : tant qu'il
        // croit le compte ouvert, il abandonne l'effacement.
        personalData.update(account: nil)
        let erasure = erase(request, in: personalData)
        if let revocation { Task { await revocation() } }
        return (request, erasure)
    }

    /// Rejoue une demande, après un refus de la base.
    static func erase(_ request: Request, in personalData: PersonalDataStore) -> PersonalDataErasure {
        personalData.eraseData(of: request.account, openings: request.openings)
    }
}
