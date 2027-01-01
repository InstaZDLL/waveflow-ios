import Foundation

/// Une réponse d'erreur de l'API, lue selon les règles du contrat.
///
/// Le guide insiste sur un point : **ne jamais brancher sur le statut 409
/// seul**. Il porte deux codes qui demandent des reprises opposées —
/// `conflict` veut un nouvel identifiant d'opération, `cursor_expired` veut
/// jeter la projection locale et repartir d'un instantané complet. Réagir à
/// l'un comme à l'autre perd une écriture ou efface un état sain.
///
/// D'où ce type : la distinction est faite une fois, à la lecture de la
/// réponse, et aucun appelant n'a l'occasion de l'oublier.
nonisolated enum ServerError: Error, Equatable {

    /// 401 — se réauthentifier. Ne jamais en déduire qu'un compte existe.
    case unauthorized

    /// 403 — s'arrêter, ou demander le rôle manquant.
    case forbidden

    /// 404 — la ressource est absente **ou** inaccessible. Le serveur ne
    /// distingue pas les deux, pour ne pas révéler ce qu'on n'a pas le droit
    /// de voir.
    case notFound

    /// 409 `conflict` — l'identifiant d'opération a servi à autre chose.
    case operationConflict

    /// 409 `cursor_expired` — la projection locale est à jeter.
    case cursorExpired

    /// 412 `queue_revision_moved` — la file de lecture du serveur n'est plus
    /// celle que l'écriture remplace : un autre appareil l'a changée (PL33).
    case queueRevisionMoved

    /// 422 — la requête est fautive ; la rejouer telle quelle ne peut pas
    /// aboutir.
    case validation(message: String?)

    /// 429 — limite de transcodage atteinte.
    case rateLimited

    /// 503 — réessayer avec un délai exponentiel borné.
    case unavailable

    /// Une écriture dont la réponse vient d'une autre adresse que celle
    /// demandée : un relais l'a redirigée — vers sa page de connexion, par
    /// exemple — et `URLSession` a suivi. Rien ne dit que le serveur l'a
    /// reçue ; jamais produit par [from(status:body:)]. Aussi une lecture qui
    /// refuse les redirections — les paroles, la vérification d'une piste
    /// écoutée — et en a reçu une, et les appels d'authentification, dont le
    /// corps porte un secret : jamais un refus de la session.
    case redirected

    /// Tout le reste, y compris un 409 portant un code inconnu : le contrat
    /// dit d'ignorer ce qu'on ne sait pas lire, pas de le deviner.
    case unexpected(status: Int, code: String?)

    /// Lit le statut et, quand il en faut un, le code du corps.
    ///
    /// `body` est le corps brut plutôt qu'un code déjà extrait : seul 409 en a
    /// besoin, et le décoder à chaque réponse coûterait pour rien.
    static func from(status: Int, body: Data) -> ServerError? {
        guard !(200..<300).contains(status) else { return nil }

        let payload = try? JSONDecoder().decode(Payload.self, from: body)

        switch status {
        case 401: return .unauthorized
        case 403: return .forbidden
        case 404: return .notFound
        case 409:
            switch payload?.code {
            case "conflict": return .operationConflict
            case "cursor_expired": return .cursorExpired
            case let code: return .unexpected(status: status, code: code)
            }
        case 412 where payload?.code == "queue_revision_moved": return .queueRevisionMoved
        case 422: return .validation(message: payload?.message)
        case 429: return .rateLimited
        case 503: return .unavailable
        default: return .unexpected(status: status, code: payload?.code)
        }
    }

    /// Vrai quand rejouer la même requête peut aboutir.
    ///
    /// Ni `validation` ni `operationConflict` n'en sont : la première est
    /// fautive, la seconde exige un identifiant d'opération neuf — donc une
    /// autre requête, pas la même.
    ///
    /// 502 et 504 s'y ajoutent bien qu'absents du contrat, et c'est justement
    /// pourquoi : l'API native n'a aucun moyen de les produire — son type
    /// d'erreur ne connaît que les sept statuts documentés, et « réessayer
    /// plus tard » s'y dit 503. Les recevoir signifie qu'un intermédiaire a
    /// répondu à la place du serveur, sans l'avoir joint ou sans l'avoir
    /// attendu assez. C'est transitoire par nature.
    ///
    /// 500 n'y est pas, pour la même raison lue à l'envers : il ne peut venir
    /// que d'une panne que le serveur n'a pas su nommer, et la rejouer telle
    /// quelle la reproduit.
    var isRetriable: Bool {
        switch self {
        case .rateLimited, .unavailable: true
        case .unexpected(let status, _): status == 502 || status == 504
        default: false
        }
    }

    /// Le code du corps d'une réponse en erreur ; `nil` sans corps JSON qui
    /// en porte un.
    static func code(in body: Data) -> String? {
        (try? JSONDecoder().decode(Payload.self, from: body))?.code
    }

    private struct Payload: Decodable {
        let code: String?
        let message: String?
    }
}

/// La session n'a pas pu être obtenue pour une autre raison qu'un refus : le
/// renouvellement a rencontré une panne de réseau, un 404, un 500, une page
/// qui n'est pas du JSON…
///
/// La requête n'est donc **pas partie**, et son appelant n'a pas à lire
/// l'échec comme une réponse de la route qu'il visait : le 404 d'un
/// `auth/refresh` ferait sinon abandonner une écriture que le serveur n'a
/// jamais vue (D17, D20). Un refus du renouvellement reste
/// `ServerError.unauthorized`, une connexion qui a changé `CancellationError`.
/// `underlying` garde l'échec tel quel, pour qui veut le dire à l'écran.
nonisolated struct SessionUnavailable: Error {
    let underlying: any Error
}
