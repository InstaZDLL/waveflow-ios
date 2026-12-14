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
///
/// La fermeture confirme l'effacement elle-même (D8 ter) : le compte entre
/// parmi les fermetures pour effacer dans la même écriture que la session
/// fermée. Si l'app est tuée avant l'effacement, ou si la base le refuse et
/// que « Réessayer » ne vient pas, le lancement suivant efface avant de
/// publier la session relue (`ServerConnection.restore(resumingErasures:)`).
/// Un effacement fait ici retire le compte des fermetures.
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
        let revocation = connection.signOutLocally(erasingDataOf: account)
        // Le store apprend la fermeture tout de suite, plutôt qu'au prochain
        // passage de `RootView`, qui la lui redira sans effet : tant qu'il
        // croit le compte ouvert, il abandonne l'effacement.
        personalData.update(account: nil)
        let erasure = erase(request, in: personalData, connection: connection)
        if let revocation { Task { await revocation() } }
        return (request, erasure)
    }

    /// Efface les données d'une demande — et la rejoue, après un refus de la
    /// base.
    ///
    /// Fait, l'effacement retire le compte des fermetures pour effacer.
    /// Abandonné (le compte s'est rouvert depuis), il n'y touche pas : la
    /// reconnexion l'en a déjà retiré, et une nouvelle fermeture du même
    /// compte reste à reprendre. Refusé, la fermeture attend « Réessayer »
    /// ou le lancement suivant.
    static func erase(
        _ request: Request,
        in personalData: PersonalDataStore,
        connection: ServerConnection,
    ) -> PersonalDataErasure {
        let erasure = personalData.eraseData(of: request.account, openings: request.openings)
        if erasure == .erased { connection.erasureDone(of: request.account) }
        return erasure
    }
}
