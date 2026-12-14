import Foundation

/// Où la connexion au serveur survit entre deux lancements.
///
/// Une abstraction pour que les tests ne touchent pas le trousseau : sur
/// simulateur il existe, mais partagé entre les cibles et persistant d'un test
/// à l'autre — deux raisons de ne pas l'y mêler.
///
/// Un seul enregistrement, lu et écrit d'un bloc : la session et les
/// fermetures pour effacer (D8 ter) n'atteignent le stockage qu'ensemble.
nonisolated protocol SessionStorage: Sendable {

    /// Ce qui est enregistré ; [SessionRecord.empty] si rien ne l'est.
    ///
    /// - Throws: [UnreadableSessionRecord] pour un contenu qui ne se décode
    ///   plus ; toute autre erreur pour un stockage inaccessible.
    func load() throws -> SessionRecord

    /// Remplace l'enregistrement d'un bloc : tout s'écrit, ou rien.
    /// [SessionRecord.empty] le retire.
    func save(_ record: SessionRecord) throws
}

/// L'adresse et la session, gardées ensemble.
///
/// Séparées, elles pourraient se désaccorder : des jetons d'un serveur à côté
/// de l'adresse d'un autre ouvriraient des requêtes authentifiées vers une
/// machine qui ne les a jamais émis.
nonisolated struct StoredConnection: Hashable, Sendable, Codable {
    let address: ServerAddress
    let session: ServerSession

    /// Le compte de cette session, sous lequel ses données personnelles sont
    /// rangées (D1).
    var account: CatalogAccount {
        CatalogAccount(server: address.origin, username: session.username)
    }
}

/// Un enregistrement qui ne se décode plus : rien n'en est lu, ni la session
/// ni les fermetures pour effacer.
nonisolated struct UnreadableSessionRecord: Error, Equatable {}

/// Ce que le trousseau garde : la session ouverte, s'il y en a une, et les
/// **fermetures pour effacer** — les comptes dont la session a été fermée par
/// « Se déconnecter et effacer ses données » et dont l'effacement n'est pas
/// encore confirmé fait (D8 ter).
///
/// D'un seul tenant, parce que c'est ce qui rend la fermeture durable : la
/// session fermée et son compte parmi les fermetures s'écrivent dans la même
/// écriture, et atteignent le trousseau ensemble ou pas du tout. Une demande
/// à part, écrite avant la fermeture, pourrait survivre à une fermeture qui,
/// elle, n'a pas eu lieu — ou l'inverse. Le trousseau ne connaît pas de
/// transaction entre deux éléments ; un seul élément, remplacé d'un coup, en
/// tient lieu.
///
/// Chaque changement est une valeur neuve rendue par une des méthodes
/// ci-dessous : c'est là que vivent les règles, vérifiables sans trousseau
/// ni réseau.
nonisolated struct SessionRecord: Hashable, Sendable {

    var connection: StoredConnection?

    /// Les comptes à effacer, dans l'ordre de leurs fermetures, chacun une
    /// fois.
    private(set) var erasures: [CatalogAccount]

    init(_ connection: StoredConnection? = nil, erasures: [CatalogAccount] = []) {
        self.connection = connection
        self.erasures = erasures
    }

    static let empty = SessionRecord()

    // MARK: - Transitions

    /// La session ouverte : `connection` remplace celle d'avant, et son compte
    /// sort des fermetures. Une reconnexion au compte annule son effacement —
    /// ses données sont de nouveau celles d'une session, avec ses écritures
    /// pas encore envoyées (D8 bis). Les fermetures des autres comptes
    /// restent.
    func opening(_ connection: StoredConnection) -> SessionRecord {
        SessionRecord(connection, erasures: erasures.filter { !$0.isSameAccount(as: connection.account) })
    }

    /// La même session, aux jetons renouvelés : les fermetures restent.
    func refreshing(_ connection: StoredConnection) -> SessionRecord {
        SessionRecord(connection, erasures: erasures)
    }

    /// La session fermée. `erasingDataOf` met ce compte parmi les fermetures
    /// pour effacer, dans la même valeur — donc dans la même écriture ; sans
    /// lui, une fermeture simple laisse les fermetures en place.
    func closing(erasingDataOf account: CatalogAccount? = nil) -> SessionRecord {
        var erasures = erasures
        if let account, !erasures.contains(where: { $0.isSameAccount(as: account) }) {
            erasures.append(account)
        }
        return SessionRecord(nil, erasures: erasures)
    }

    /// L'effacement de `account` fait : son compte sort des fermetures.
    func erased(_ account: CatalogAccount) -> SessionRecord {
        SessionRecord(connection, erasures: erasures.filter { !$0.isSameAccount(as: account) })
    }

    /// Efface chaque compte en fermeture, dans l'ordre (D8 ter), et rend ce
    /// qui reste à reprendre.
    ///
    /// Un compte effacé sort des fermetures. Un refus de la base arrête la
    /// reprise : les comptes déjà effacés sortent, les autres attendent le
    /// lancement suivant. Une base qui ne s'ouvre pas n'a pas de règle à
    /// part, et deux issues (`PersonalDatabase.open`) :
    ///
    /// - écartée dans `Damaged-…` et remplacée par une base neuve : chaque
    ///   effacement y est fait, sur une base qui n'a rien, et toutes les
    ///   fermetures sortent. Les données restent dans la copie écartée,
    ///   jamais rouverte, comme pour l'effacement sur le moment (D8 bis) ;
    /// - impossible à écarter : le repli en mémoire refuse tout effacement,
    ///   dès le premier, et toutes les fermetures restent — la base restée
    ///   sur le disque, peut-être lisible au lancement suivant, garde ces
    ///   comptes.
    ///
    /// Un effacement abandonné laisse sa fermeture et la reprise continue :
    /// le compte est ouvert, ou s'est rouvert depuis. Au lancement, aucun
    /// compte ne l'est encore, et une reconnexion l'aurait retiré des
    /// fermetures : le cas ne se produit pas, mais rien ne s'y perd.
    func resumingErasures(_ erase: (CatalogAccount) -> PersonalDataErasure) -> SessionRecord {
        var remaining = self
        for account in erasures {
            switch erase(account) {
            case .erased: remaining = remaining.erased(account)
            case .abandoned: continue
            case .failed: return remaining
            }
        }
        return remaining
    }
}

nonisolated extension CatalogAccount {

    /// Le même compte à la clé de ses données près (D1) : `https://hôte:443`
    /// et `https://hôte` en sont un seul, comme pour la base.
    func isSameAccount(as other: CatalogAccount) -> Bool {
        storageKey == other.storageKey
    }
}

// MARK: - Format

nonisolated extension SessionRecord: Codable {

    /// À plat : `address` et `session` aux clés de `StoredConnection`, que le
    /// trousseau gardait seul avant les fermetures. Un enregistrement d'avant
    /// se relit donc tel quel, sans fermeture.
    private enum CodingKeys: String, CodingKey {
        case address, session, erasures
    }

    /// Un compte en fermeture, dans un format tenu ici plutôt que celui de
    /// `CatalogAccount`, qui n'a pas à devenir `Codable` pour le trousseau.
    private struct Closing: Codable {
        let server: URL
        let username: String
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let address = try container.decodeIfPresent(ServerAddress.self, forKey: .address)
        let session = try container.decodeIfPresent(ServerSession.self, forKey: .session)
        switch (address, session) {
        case let (address?, session?): connection = StoredConnection(address: address, session: session)
        case (nil, nil): connection = nil
        default:
            // L'une sans l'autre : un enregistrement abîmé, pas une session.
            throw DecodingError.dataCorruptedError(
                forKey: .session,
                in: container,
                debugDescription: "Adresse et session vont ensemble.",
            )
        }
        erasures = try container.decodeIfPresent([Closing].self, forKey: .erasures)?
            .map { CatalogAccount(server: $0.server, username: $0.username) } ?? []
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(connection?.address, forKey: .address)
        try container.encodeIfPresent(connection?.session, forKey: .session)
        if !erasures.isEmpty {
            try container.encode(erasures.map { Closing(server: $0.server, username: $0.username) }, forKey: .erasures)
        }
    }

    /// Les octets à ranger.
    func encoded() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// Relit des octets rangés.
    ///
    /// - Throws: [UnreadableSessionRecord], quelle que soit la cause.
    static func decoded(from data: Data) throws -> SessionRecord {
        do {
            return try JSONDecoder().decode(SessionRecord.self, from: data)
        } catch {
            throw UnreadableSessionRecord()
        }
    }
}

// MARK: - Faux

/// Le trousseau des tests. Neuf à chaque instance, effacé avec elle.
///
/// Il range des octets, encodés et relus comme le trousseau le fait : un
/// enregistrement qui ne se décode plus s'y simule ([corrupt()]), et le
/// format s'éprouve avec lui.
nonisolated final class InMemorySessionStorage: SessionStorage, @unchecked Sendable {

    private let lock = NSLock()
    private var stored: Data?

    /// Les enregistrements écrits, dans l'ordre : ce qu'un test compte pour
    /// vérifier que deux changements sont partis dans une seule écriture.
    private var written: [SessionRecord] = []

    /// Panne à simuler, pour vérifier qu'un stockage inaccessible ne fait pas
    /// tomber l'application.
    private let failure: Error?

    /// Panne à l'écriture seulement : un trousseau qui rend ce qu'il a mais
    /// refuse d'en prendre plus. C'est le cas qui distingue une connexion
    /// initiale — rien n'est perdu à recommencer — d'un rafraîchissement, où
    /// l'ancien jeton est déjà dépensé. Un enregistrement vide ne l'écrit
    /// pas : il le retire, comme le trousseau.
    private let writeFailure: Error?

    /// Panne au retrait seulement, levée par [acceptClears] : un trousseau
    /// qui garde une session qu'on lui demande d'oublier, puis se rétablit.
    private var clearFailure: Error?

    /// Panne à la lecture seulement, posée par [refuseReads(with:)] : un
    /// trousseau qui ne rend plus ce qu'il a mais en prendrait encore. Une
    /// écriture faite sans avoir lu remplacerait ce qu'il garde.
    private var readFailure: Error?

    init(
        _ connection: StoredConnection? = nil,
        erasures: [CatalogAccount] = [],
        failing failure: Error? = nil,
        failingWrites writeFailure: Error? = nil,
        failingClears clearFailure: Error? = nil,
    ) {
        let record = SessionRecord(connection, erasures: erasures)
        self.stored = record == .empty ? nil : try? record.encoded()
        self.failure = failure
        self.writeFailure = writeFailure
        self.clearFailure = clearFailure
    }

    /// Le retrait refusé jusque-là réussit désormais.
    func acceptClears() {
        lock.withLock { clearFailure = nil }
    }

    /// La lecture lève `failure` jusqu'à un nouvel appel ; `nil` la rétablit.
    func refuseReads(with failure: Error?) {
        lock.withLock { readFailure = failure }
    }

    /// Remplace l'enregistrement par des octets qui ne se décodent plus.
    func corrupt() {
        lock.withLock { stored = Data("{\"address\":".utf8) }
    }

    /// Les enregistrements écrits depuis la construction, retraits compris.
    var writes: [SessionRecord] {
        lock.withLock { written }
    }

    func load() throws -> SessionRecord {
        if let failure { throw failure }
        let (data, readFailure) = lock.withLock { (stored, self.readFailure) }
        if let readFailure { throw readFailure }
        guard let data else { return .empty }
        return try SessionRecord.decoded(from: data)
    }

    func save(_ record: SessionRecord) throws {
        try lock.withLock {
            if record == .empty {
                if let failure = failure ?? clearFailure { throw failure }
                stored = nil
            } else {
                if let failure = failure ?? writeFailure { throw failure }
                stored = try record.encoded()
            }
            written.append(record)
        }
    }
}
