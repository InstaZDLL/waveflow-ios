import Foundation
import Testing
@testable import WaveFlow

/// Ce que le trousseau garde de la connexion : la session et les fermetures
/// pour effacer (D8 ter), d'un seul tenant.
///
/// Les règles vivent dans les transitions de `SessionRecord` : elles
/// s'éprouvent ici sans trousseau ni réseau, dans le harnais Linux. Leur
/// câblage à `ServerConnection` et au lancement est dans
/// `ServerConnectionTests` et `AccountErasureTests`, sous Xcode.
@MainActor
struct SessionRecordTests {

    private let first = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "listener")
    private let second = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "autre")
    private let third = CatalogAccount(server: URL(string: "https://ailleurs.example.com")!, username: "listener")

    // MARK: - Format

    /// Un trousseau écrit avant les fermetures ne gardait que la connexion :
    /// il se relit tel quel, sans fermeture.
    @Test func readsAConnectionStoredBeforeErasures() throws {
        let connection = stored(username: "listener")
        let before = try JSONEncoder().encode(connection)

        let record = try SessionRecord.decoded(from: before)

        #expect(record == SessionRecord(connection))
    }

    @Test func keepsTheSessionAndItsErasuresTogether() throws {
        let record = SessionRecord(stored(username: "autre"), erasures: [first, third])

        #expect(try SessionRecord.decoded(from: record.encoded()) == record)
        #expect(try SessionRecord.decoded(from: SessionRecord.empty.encoded()) == .empty)
    }

    /// Des fermetures sans session : ce qu'écrit « Se déconnecter et effacer
    /// ses données ».
    @Test func keepsErasuresWithoutASession() throws {
        let record = SessionRecord(erasures: [first])

        #expect(try SessionRecord.decoded(from: record.encoded()) == record)
    }

    /// Une adresse sans session n'est pas une connexion : l'enregistrement
    /// entier est illisible, fermetures comprises.
    @Test func refusesAnAddressWithoutItsSession() throws {
        let whole = try SessionRecord(stored(username: "listener"), erasures: [first]).encoded()
        var fields = try #require(try JSONSerialization.jsonObject(with: whole) as? [String: Any])
        fields["session"] = nil
        let damaged = try JSONSerialization.data(withJSONObject: fields)

        #expect(throws: UnreadableSessionRecord()) { try SessionRecord.decoded(from: damaged) }
        #expect(throws: UnreadableSessionRecord()) { try SessionRecord.decoded(from: Data("{".utf8)) }
    }

    // MARK: - Transitions

    /// La session fermée et son compte parmi les fermetures : une seule
    /// valeur, donc une seule écriture.
    @Test func closingForErasureAddsTheAccountOnce() {
        let open = SessionRecord(stored(username: "listener"), erasures: [third])

        let closed = open.closing(erasingDataOf: first)

        #expect(closed == SessionRecord(erasures: [third, first]))
        #expect(closed.opening(stored(username: "listener")).closing(erasingDataOf: first) == closed)
        #expect(closed.closing(erasingDataOf: first) == closed)
    }

    /// Une déconnexion simple, ou un renouvellement refusé, ferment la
    /// session sans toucher aux fermetures.
    @Test func plainClosingKeepsTheErasures() {
        let open = SessionRecord(stored(username: "autre"), erasures: [first])

        #expect(open.closing() == SessionRecord(erasures: [first]))
    }

    /// Une reconnexion au compte annule son effacement ; celles des autres
    /// comptes restent.
    @Test func reopeningAnAccountCancelsOnlyItsErasure() {
        let closed = SessionRecord(erasures: [first, second, third])

        let reopened = closed.opening(stored(username: "listener"))

        #expect(reopened == SessionRecord(stored(username: "listener"), erasures: [second, third]))
    }

    /// Le même compte tapé avec le port par défaut : la clé de ses données
    /// est la même, son effacement s'annule aussi.
    @Test func reopeningWithTheDefaultPortCancelsTheErasure() {
        let closed = SessionRecord(erasures: [first])
        let typed = StoredConnection(
            address: ServerAddress("https://music.example.com:443")!,
            session: session(username: "listener"),
        )

        #expect(closed.opening(typed).erasures.isEmpty)
    }

    @Test func refreshingKeepsTheErasures() {
        let open = SessionRecord(stored(username: "autre", token: "wfa_ancien"), erasures: [first])

        let refreshed = open.refreshing(stored(username: "autre", token: "wfa_neuf"))

        #expect(refreshed.erasures == [first])
        #expect(refreshed.connection?.session.accessToken == "wfa_neuf")
    }

    @Test func erasedRemovesOnlyThatAccount() {
        let record = SessionRecord(stored(username: "autre"), erasures: [first, third])

        #expect(record.erased(first) == SessionRecord(stored(username: "autre"), erasures: [third]))
    }

    // MARK: - Reprise

    @Test func resumeErasesEveryClosedAccountInOrder() {
        let record = SessionRecord(stored(username: "autre"), erasures: [first, third])
        var erased: [CatalogAccount] = []

        let remaining = record.resumingErasures { account in
            erased.append(account)
            return .erased
        }

        #expect(erased == [first, third])
        #expect(remaining == SessionRecord(stored(username: "autre")))
    }

    /// La base qui refuse arrête la reprise : les comptes déjà effacés
    /// sortent, les autres attendent le lancement suivant, celui qui a
    /// échoué compris.
    @Test func refusalStopsTheResumeAndKeepsTheRest() {
        let record = SessionRecord(erasures: [first, second, third])
        var asked: [CatalogAccount] = []

        let remaining = record.resumingErasures { account in
            asked.append(account)
            return account == second ? .failed : .erased
        }

        #expect(asked == [first, second])
        #expect(remaining == SessionRecord(erasures: [second, third]))
    }

    /// Un effacement abandonné — le compte est ouvert, ou s'est rouvert —
    /// garde sa fermeture, et la reprise continue.
    @Test func abandonedErasureKeepsItsClosing() {
        let record = SessionRecord(erasures: [first, third])

        let remaining = record.resumingErasures { $0 == first ? .abandoned : .erased }

        #expect(remaining == SessionRecord(erasures: [first]))
    }

    /// Par le vrai store, sur la base qui garde le compte : effacé au
    /// lancement, quand aucun compte n'est encore ouvert.
    @Test func resumeErasesThroughThePersonalDataStore() throws {
        let repository = InMemoryPersonalDataRepository(records: [first.storageKey: kept, second.storageKey: kept])
        let store = PersonalDataStore(source: InMemoryPersonalDataSource(holder: first), repository: repository)

        let remaining = SessionRecord(erasures: [first]).resumingErasures { account in
            store.eraseData(of: account, openings: store.openings(of: account))
        }

        #expect(remaining == .empty)
        #expect(repository.stored(first.storageKey) == nil)
        #expect(repository.stored(second.storageKey) == kept)
    }

    /// Une base qui ne s'ouvre pas et ne peut pas être écartée laisse un
    /// repli en mémoire qui refuse tout effacement : la base restée sur le
    /// disque garde ces comptes, et toutes les fermetures attendent un
    /// lancement qui l'ouvrira. (Écartée, elle est remplacée par une base
    /// neuve, où l'effacement se fait comme dans
    /// [resumeErasesThroughThePersonalDataStore].)
    @Test func fallbackBaseKeepsEveryErasure() {
        let fallback = InMemoryPersonalDataRepository()
        fallback.eraseFailure = CocoaError(.fileWriteUnknown)
        fallback.keepsDataDurably = false
        let store = PersonalDataStore(source: InMemoryPersonalDataSource(holder: first), repository: fallback)
        let record = SessionRecord(erasures: [first, third])

        let remaining = record.resumingErasures { account in
            store.eraseData(of: account, openings: store.openings(of: account))
        }

        #expect(remaining == record)
    }

    // MARK: - Faux trousseau

    /// Comme le trousseau : un enregistrement vide retire l'élément, et son
    /// refus est celui d'un retrait, pas d'une écriture.
    @Test func emptyRecordIsARemoval() throws {
        let storage = InMemorySessionStorage(
            stored(username: "listener"),
            failingWrites: KeychainLikeFailure(),
        )

        try storage.save(.empty)

        #expect(try storage.load() == .empty)
        #expect(throws: KeychainLikeFailure()) { try storage.save(SessionRecord(erasures: [first])) }
    }

    @Test func corruptStorageIsUnreadable() {
        let storage = InMemorySessionStorage(stored(username: "listener"))

        storage.corrupt()

        #expect(throws: UnreadableSessionRecord()) { try storage.load() }
    }

    // MARK: - Fixtures

    private let kept = PersonalAccountData(cursor: 12)

    private nonisolated struct KeychainLikeFailure: Error, Equatable {}

    private func session(username: String, token: String = "wfa_stocke") -> ServerSession {
        ServerSession(
            accessToken: token,
            refreshToken: "wfr_stocke",
            expiresAt: Date(timeIntervalSince1970: 10_000),
            deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!,
            userId: UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!,
            username: username,
        )
    }

    private func stored(username: String, token: String = "wfa_stocke") -> StoredConnection {
        StoredConnection(
            address: ServerAddress("https://music.example.com")!,
            session: session(username: username, token: token),
        )
    }
}
