import Foundation
import Testing
@testable import WaveFlow

/// La synchronisation des données personnelles par le client du catalogue,
/// contre un serveur simulé : les routes, les corps, l'identifiant
/// d'opération, et les règles de session qu'elle partage avec le catalogue.
///
/// - Note: exclue du harnais Linux — elle passe par l'interception
///   d'`URLProtocol` et par `ServerConnection` (CryptoKit).
@Suite(.timeLimit(.minutes(1)))
struct SyncClientTests {

    private let address = ServerAddress("https://music.example.com")!
    private let trackID = "11111111-2222-4333-8444-555555555555"
    private let operationID = UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-8E9FA0B1C2D3")!

    private var account: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    // MARK: - Lectures

    @Test func readsTheSnapshot() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("""
            {"cursor": 42, "favorites": [{"entity_type": "track", "entity_id": "\(trackID)", "starred_at": 1700000000000}],
             "ratings": [], "history": [], "bookmarks": []}
            """.utf8))

        let snapshot = try await make(stub).snapshot(for: account)

        #expect(snapshot.cursor == 42)
        #expect(snapshot.favorites.map(\.entityID) == [trackID])
        let request = try #require(stub.served.first)
        #expect(request.method == "GET")
        #expect(request.url?.path() == "/api/v2/sync/snapshot")
        #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
    }

    @Test func asksForChangesAfterTheCursor() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Data("""
            {"changes": [], "next_cursor": 7, "has_more": false}
            """.utf8))

        let page = try await make(stub).changes(after: 7, limit: 500, for: account)

        #expect(page.nextCursor == 7)
        #expect(page.hasMore == false)
        let request = try #require(stub.served.first)
        #expect(request.url?.path() == "/api/v2/sync/changes")
        #expect(request.url?.query() == "after=7&limit=500")
    }

    /// Les deux 409 ne se confondent pas : l'un veut un instantané, l'autre
    /// un nouvel identifiant d'opération.
    @Test func expiredCursorIsNotAConflict() async throws {
        let stub = StubServer()
        stub.respond(status: 409, body: Data(#"{"code": "cursor_expired"}"#.utf8))

        await #expect(throws: ServerError.cursorExpired) {
            try await make(stub).changes(after: 1, limit: 500, for: account)
        }
    }

    // MARK: - Playlists

    private let playlistID = "22222222-2222-4333-8444-555555555555"

    private func playlistBody(id: String) -> Data {
        Data("""
            {"id": "\(id)", "owner_id": "o", "owner_username": "listener", "name": "Été", "comment": null,
             "public": false, "created_at": 1, "updated_at": 2000, "cover_version": null,
             "songs": [{"id": "\(trackID)", "title": "Jóga", "duration_ms": 1000}]}
            """.utf8)
    }

    @Test func readsOnePlaylist() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: playlistBody(id: playlistID))

        let detail = try await make(stub).playlist(id: playlistID, for: account)

        #expect(detail.playlist.name == "Été")
        #expect(detail.playlist.updatedAt == Date(timeIntervalSince1970: 2))
        #expect(detail.songs.map(\.id) == [trackID])
        let request = try #require(stub.served.first)
        #expect(request.method == "GET")
        #expect(request.url?.path() == "/api/v2/playlists/\(playlistID)")
    }

    /// PL5 : un 404 retire la playlist de l'appareil. Seul celui du serveur,
    /// qui se nomme, le dit ; celui d'un relais fait échouer la relève.
    @Test func onlyTheServersOwnNotFoundMeansAbsent() async throws {
        let server = StubServer()
        server.respond(status: 404, body: Data(#"{"code": "not_found"}"#.utf8))
        await #expect(throws: ServerError.notFound) {
            try await make(server).playlist(id: playlistID, for: account)
        }

        let relay = StubServer()
        relay.respond(status: 404, body: Data("<html>Introuvable</html>".utf8))
        await #expect(throws: ServerError.unexpected(status: 404, code: nil)) {
            try await make(relay).playlist(id: playlistID, for: account)
        }
    }

    /// Le 404 d'`auth/refresh`, même nommé, n'est pas celui de la playlist.
    @Test func renewalNotFoundIsNotAnAbsentPlaylist() async throws {
        let stub = StubServer()
        stub.respond(status: 404, body: Data(#"{"code": "not_found"}"#.utf8))

        await #expect(throws: SessionUnavailable.self) {
            try await make(stub, expiresAt: .distantPast).playlist(id: playlistID, for: account)
        }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"])
    }

    /// Une redirection n'est pas suivie : le serveur répond aussi `not_found`
    /// pour un chemin qu'il ne connaît pas.
    @Test func redirectedPlaylistIsNotAbsent() async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/playlists/\(playlistID)", to: URL(string: "https://ailleurs.example.com/perdu")!)
        stub.respond(status: 404, body: Data(#"{"code": "not_found"}"#.utf8))

        await #expect(throws: ServerError.redirected) {
            try await make(stub).playlist(id: playlistID, for: account)
        }
        #expect(stub.served.isEmpty)
    }

    /// La réponse d'une autre playlist ne se range pas à la place de celle
    /// demandée.
    @Test func anotherPlaylistsAnswerIsRefused() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: playlistBody(id: trackID))

        await #expect(throws: ServerError.unexpected(status: 200, code: nil)) {
            try await make(stub).playlist(id: playlistID, for: account)
        }
    }

    /// Le même identifiant dans une autre casse non plus : la liste et les
    /// titres se rangeraient sous deux clés.
    @Test func sameIdentifierInAnotherCaseIsRefused() async throws {
        let asked = "abcdefab-2222-4333-8444-555555555555"
        let stub = StubServer()
        stub.respond(status: 200, body: playlistBody(id: asked.uppercased()))

        await #expect(throws: ServerError.unexpected(status: 200, code: nil)) {
            try await make(stub).playlist(id: asked, for: account)
        }
    }

    // MARK: - Accusé de réception

    /// L'appareil est celui de la session qui envoie : le serveur refuse
    /// (422) un appareil qui n'est pas au compte.
    @Test func acknowledgesWithTheSessionsDevice() async throws {
        let stub = StubServer()
        stub.respond(status: 204)

        try await make(stub).acknowledge(cursor: 42, for: account)

        let request = try #require(stub.served.first)
        #expect(request.method == "PUT")
        #expect(request.url?.path() == "/api/v2/sync/ack")
        let body = try #require(request.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((json["device_id"] as? String)?.lowercased() == "6ba7b811-9dad-11d1-80b4-00c04fd430c8")
        #expect(json["cursor"] as? Int == 42)
    }

    /// Un 401 renouvelle et rejoue l'accusé, mais redemande d'abord : un
    /// compte effacé pendant le renouvellement ne le voit pas repartir.
    @Test func acknowledgementReplayAsksAgainBeforeSending() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case (_, "Bearer wfa_abc"): (204, Data())
            default: (401, Data())
            }
        }
        let asked = Counter()

        try await make(stub).acknowledge(cursor: 42, for: account) {
            asked.value += 1
            return asked.value == 1
        }

        #expect(asked.value == 2)
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/sync/ack", "/api/v2/auth/refresh"])
    }

    // MARK: - Écritures

    /// L'identifiant d'opération part dans son en-tête ; l'appareil, jamais
    /// (D22) : révoqué, il ferait répondre 422 à toutes les écritures.
    @Test func writeCarriesItsOperationAndNoDevice() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))

        let delivery = try await make(stub).deliver(write, operationID: operationID, for: account) { true }

        #expect(delivery == .delivered)
        let request = try #require(stub.served.first)
        #expect(request.method == "PUT")
        #expect(request.url?.path() == "/api/v2/favorites/track/\(trackID)")
        #expect(request.headers["X-WaveFlow-Operation-Id"] == "0a1b2c3d-4e5f-4a6b-8c7d-8e9fa0b1c2d3")
        #expect(request.headers["X-WaveFlow-Device-Id"] == nil)
        #expect(request.headers["Authorization"] == "Bearer wfa_stocke")
    }

    @Test func ratingSendsItsStars() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let write = try #require(PersonalWrite.rating(ServerEntity(.album, id: trackID), stars: 3))

        _ = try await make(stub).deliver(write, operationID: operationID, for: account) { true }

        let request = try #require(stub.served.first)
        #expect(request.method == "PUT")
        #expect(request.url?.path() == "/api/v2/ratings/album/\(trackID)")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = try #require(request.body)
        #expect(try JSONSerialization.jsonObject(with: body) as? [String: Int] == ["rating": 3])
    }

    @Test func removingABookmarkSendsNoBody() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let write = try #require(PersonalWrite.removeBookmark(trackID: trackID))

        _ = try await make(stub).deliver(write, operationID: operationID, for: account) { true }

        let request = try #require(stub.served.first)
        #expect(request.method == "DELETE")
        #expect(request.url?.path() == "/api/v2/bookmarks/\(trackID)")
        #expect(request.body == nil || request.body?.isEmpty == true)
    }

    /// Retirée de sa file pendant que la session s'obtenait : rien ne part.
    @Test func withdrawnWriteSendsNothing() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))

        let delivery = try await make(stub).deliver(write, operationID: operationID, for: account) { false }

        #expect(delivery == .withdrawn)
        #expect(stub.served.isEmpty)
    }

    /// Un 401 renouvelle et rejoue une fois, avec le même identifiant
    /// d'opération — et redemande avant le rejeu si l'écriture tient
    /// toujours.
    @Test func renewalReplaysTheSameOperationAndAsksAgain() async throws {
        let stub = StubServer()
        stub.respond { request in
            switch (request.url?.path(), request.value(forHTTPHeaderField: "Authorization")) {
            case ("/api/v2/auth/refresh", _): (200, Self.tokens)
            case (_, "Bearer wfa_abc"): (204, Data())
            default: (401, Data())
            }
        }
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), false))
        let asked = Counter()

        let delivery = try await make(stub).deliver(write, operationID: operationID, for: account) {
            asked.value += 1
            return true
        }

        #expect(delivery == .delivered)
        #expect(asked.value == 2)
        let writes = stub.served.filter { $0.url?.path() == "/api/v2/favorites/track/\(trackID)" }
        #expect(writes.map(\.method) == ["DELETE", "DELETE"])
        #expect(Set(writes.map { $0.headers["X-WaveFlow-Operation-Id"] }) == ["0a1b2c3d-4e5f-4a6b-8c7d-8e9fa0b1c2d3"])
    }

    /// Sous un autre compte, l'écriture ne part pas : elle n'est pas la sienne.
    @Test func writeOfAnotherAccountSendsNothing() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))
        let other = CatalogAccount(server: address.origin, username: "autre")

        await #expect(throws: CancellationError.self) {
            try await make(stub).deliver(write, operationID: operationID, for: other) { true }
        }
        #expect(stub.served.isEmpty)
    }

    @Test func reusedOperationIsAConflict() async throws {
        let stub = StubServer()
        stub.respond(status: 409, body: Data(#"{"code": "conflict"}"#.utf8))
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))

        await #expect(throws: ServerError.operationConflict) {
            try await make(stub).deliver(write, operationID: operationID, for: account) { true }
        }
    }

    /// Un relais qui renvoie ailleurs — vers sa page de connexion, ou un autre
    /// hôte — : l'écriture ne suit pas, son corps et son identifiant
    /// d'opération ne partent pas à l'adresse désignée, et elle n'est pas
    /// remise.
    @Test func redirectedWriteIsNotFollowedNorDelivered() async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/favorites/track/\(trackID)", to: URL(string: "https://ailleurs.example.com/collecte")!)
        stub.respond(status: 200)
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))

        await #expect(throws: ServerError.redirected) {
            try await make(stub).deliver(write, operationID: operationID, for: account) { true }
        }
        #expect(stub.served.isEmpty)
    }

    /// Un 2xx qui n'est pas le 204 du serveur — la page de connexion qu'un
    /// relais sert à l'adresse même de l'écriture, sans la transmettre —
    /// n'est pas une remise.
    @Test func writeAnsweredWithoutNoContentIsNotDelivered() async throws {
        let answers: [(Int, Data)] = [
            (200, Data("<html>Connexion</html>".utf8)),
            (200, Data()),
            (202, Data()),
        ]
        for (status, body) in answers {
            let stub = StubServer()
            stub.respond(status: status, body: body)
            let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))

            await #expect(throws: ServerError.unexpected(status: status, code: nil), "\(status)") {
                try await make(stub).deliver(write, operationID: operationID, for: account) { true }
            }
        }
    }

    /// PL9 : la création répond `201`, une modification `200`, chacune avec la
    /// playlist : c'est leur remise.
    @Test func playlistWritesAreDeliveredByTheirPlaylist() async throws {
        let song = RemoteCatalogFixture.song(trackID)
        let edits: [(PlaylistWrite, Int, String, String)] = [
            (.create(name: "Été", song: nil), 201, "POST", "/api/v2/playlists"),
            (.rename(playlistID, name: "Été"), 200, "PATCH", "/api/v2/playlists/\(playlistID)"),
            (.add(playlistID, song: song), 200, "PATCH", "/api/v2/playlists/\(playlistID)"),
            (.remove(playlistID, position: 0, trackID: trackID), 200, "POST", "/api/v2/playlists/\(playlistID)/remove"),
            (.move(playlistID, from: 0, to: 1, trackID: trackID), 200, "POST", "/api/v2/playlists/\(playlistID)/move"),
        ]
        for (edit, status, method, path) in edits {
            let stub = StubServer()
            stub.respond(status: status, body: playlistBody(id: playlistID))
            let write = try #require(PersonalWrite.playlist(editing: edit))

            let delivery = try await make(stub).deliver(write, operationID: operationID, for: account) { true }

            #expect(delivery == (edit.playlistID == nil ? .created(playlistID: playlistID) : .delivered), "\(path)")
            let request = try #require(stub.served.first)
            #expect(request.method == method)
            #expect(request.url?.path() == path)
            #expect(request.headers["X-WaveFlow-Operation-Id"] == operationID.uuidString.lowercased())
            #expect(request.body.map { String(decoding: $0, as: UTF8.self) } == write.request.body)
        }
    }

    /// Un `2xx` qui ne rend pas la playlist visée n'est pas une remise : la
    /// page d'un relais, un `204`, ou la playlist d'à côté.
    @Test func playlistWriteAnsweredByAnythingElseIsNotDelivered() async throws {
        let answers: [(Int, Data)] = [
            (200, Data("<html>Connexion</html>".utf8)),
            (204, Data()),
            (200, playlistBody(id: trackID)),
        ]
        for (status, body) in answers {
            let stub = StubServer()
            stub.respond(status: status, body: body)
            let write = try #require(PersonalWrite.playlist(editing: .rename(playlistID, name: "Été")))

            await #expect(throws: ServerError.unexpected(status: 200, code: nil), "\(status)") {
                try await make(stub).deliver(write, operationID: operationID, for: account) { true }
            }
        }
    }

    /// La suppression, elle, répond `204`.
    @Test func deletedPlaylistIsDeliveredByNoContent() async throws {
        let stub = StubServer()
        stub.respond(status: 204, body: Data())
        let write = try #require(PersonalWrite.playlist(editing: .delete(playlistID)))

        let delivery = try await make(stub).deliver(write, operationID: operationID, for: account) { true }

        #expect(delivery == .delivered)
        #expect(stub.served.first?.method == "DELETE")
        #expect(stub.served.first?.url?.path() == "/api/v2/playlists/\(playlistID)")
    }

    /// D17, D20 : un renouvellement qui échoue sans être refusé — absent,
    /// en panne, ou une page qui n'est pas du JSON — ne laisse partir aucune
    /// écriture, et son échec n'est pas lu comme une réponse de la route :
    /// le 404 de `auth/refresh` ferait sinon abandonner l'écriture.
    @Test func writeWhoseSessionCannotBeObtainedIsNotSent() async throws {
        let answers: [(Int, Data)] = [
            (404, Data()),
            (500, Data()),
            (200, Data("<html>Connexion</html>".utf8)),
        ]
        for (status, body) in answers {
            let stub = StubServer()
            stub.respond(status: status, body: body)
            let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))
            let asked = Counter()

            await #expect(throws: SessionUnavailable.self, "\(status)") {
                try await make(stub, expiresAt: .distantPast).deliver(write, operationID: operationID, for: account) {
                    asked.value += 1
                    return true
                }
            }
            #expect(asked.value == 0, "\(status)")
            #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"], "\(status)")
        }
    }

    /// Un renouvellement redirigé de même : la redirection n'est pas suivie,
    /// et l'écriture n'est pas partie. Suivi, le 401 de la page d'arrivée
    /// passerait pour un refus de la session.
    @Test(arguments: [302, 307, 308])
    func writeWhoseRenewalIsRedirectedIsNotSent(_ status: Int) async throws {
        let stub = StubServer()
        stub.redirect(
            path: "/api/v2/auth/refresh",
            to: URL(string: "https://ailleurs.example.com/connexion")!,
            status: status,
        )
        stub.respond(status: 401)
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))
        let asked = Counter()

        let failure = await #expect(throws: SessionUnavailable.self) {
            try await make(stub, expiresAt: .distantPast).deliver(write, operationID: operationID, for: account) {
                asked.value += 1
                return true
            }
        }
        #expect(failure?.underlying as? ServerError == .redirected)
        #expect(asked.value == 0)
        #expect(stub.served.isEmpty)
    }

    /// Le même renouvellement, après un 401 : l'écriture est partie une fois,
    /// mais le rejeu n'a pas eu lieu, et le 404 de `auth/refresh` n'est pas
    /// celui de la route.
    @Test func writeWhoseRenewalFailsAfterARefusalIsNotAbsent() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path() == "/api/v2/auth/refresh" ? (404, Data()) : (401, Data())
        }
        let write = try #require(PersonalWrite.favorite(ServerEntity(.track, id: trackID), true))

        await #expect(throws: SessionUnavailable.self) {
            try await make(stub).deliver(write, operationID: operationID, for: account) { true }
        }
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/favorites/track/\(trackID)", "/api/v2/auth/refresh"])
    }

    // MARK: - Outils

    /// Compté depuis la fermeture de `beforeSending`, appelée sur le main
    /// actor.
    private final class Counter {
        var value = 0
    }

    private nonisolated static let tokens = Data("""
        {
          "access_token": "wfa_abc",
          "refresh_token": "wfr_def",
          "token_type": "Bearer",
          "expires_in": 900,
          "user": {
            "id": "6BA7B810-9DAD-11D1-80B4-00C04FD430C8",
            "username": "listener",
            "role": "user"
          },
          "device_id": "6BA7B811-9DAD-11D1-80B4-00C04FD430C8"
        }
        """.utf8)

    // MARK: - La file de lecture

    /// PL29, PL34 : pas de file, c'est la révision 0 ; une file sans révision,
    /// un serveur d'avant elle ; une réponse illisible n'est ni l'une ni
    /// l'autre.
    @Test func readsTheQueueRevision() async throws {
        func revision(_ body: String) async throws -> Int64? {
            let stub = StubServer()
            stub.respond(status: 200, body: Data(body.utf8))
            let revision = try await make(stub).playQueueRevision(for: account)
            #expect(stub.served.first?.url?.path() == "/api/v2/queue")
            return revision
        }

        #expect(try await revision("null") == 0)
        #expect(try await revision(#"{"revision": 12, "songs": []}"#) == 12)
        #expect(try await revision(#"{"songs": []}"#) == nil)
        await #expect(throws: DecodingError.self) { try await revision("<html>") }
        await #expect(throws: DecodingError.self) { try await revision(#"{"revision": -1}"#) }
        await #expect(throws: DecodingError.self) { try await revision(#"{"revision": \#(Int64.max)}"#) }
    }

    @Test func queueNamesTheRevisionItReplaces() async throws {
        let stub = StubServer()
        stub.respond(status: 412, body: Data(#"{"code": "queue_revision_moved"}"#.utf8))
        let queue = try #require(PlayQueueWrite(trackIDs: [trackID], currentID: trackID, positionMs: 5, client: "iPhone"))

        await #expect(throws: ServerError.queueRevisionMoved) {
            try await make(stub).deliver(.playQueue(queue.replacing(revision: 3)), operationID: operationID, for: account) { true }
        }

        let request = try #require(stub.served.first)
        #expect(request.method == "PUT")
        #expect(request.url?.path() == "/api/v2/queue")
        #expect(String(decoding: request.body ?? Data(), as: UTF8.self) == """
            {"client":"iPhone","current":"\(trackID)","position_ms":5,"revision":3,"track_ids":["\(trackID)"]}
            """)
    }

    @Test func readsTheQueueLeftElsewhere() async throws {
        func queue(_ body: String) async throws -> LeftQueue? {
            let stub = StubServer()
            stub.respond(status: 200, body: Data(body.utf8))
            return try await make(stub).leftQueue(for: account)
        }

        let left = try await queue("""
            {"current": "\(trackID)", "position_ms": 65000, "changed_by": "Pixel 8", "updated_at": 1, "revision": 2,
             "songs": [{"id": "\(trackID)", "title": "Jóga", "duration_ms": 300000}]}
            """)
        #expect(left?.songs.map(\.title) == ["Jóga"])
        #expect(left?.client == "Pixel 8")
        #expect(left?.startPosition == 65)
        #expect(try await queue("null") == nil)
        #expect(try await queue(#"{"current": null, "position_ms": 0, "changed_by": null, "updated_at": 1, "songs": []}"#) == nil)
    }

    private func make(_ stub: StubServer, expiresAt: Date = Date(timeIntervalSince1970: 10_000)) -> CatalogClient {
        let session = stub.session
        let now = Date(timeIntervalSince1970: 0)
        let stored = StoredConnection(
            address: address,
            session: ServerSession(
                accessToken: "wfa_stocke",
                refreshToken: "wfr_stocke",
                expiresAt: expiresAt,
                deviceId: UUID(uuidString: "6BA7B811-9DAD-11D1-80B4-00C04FD430C8")!,
                userId: UUID(uuidString: "6BA7B810-9DAD-11D1-80B4-00C04FD430C8")!,
                username: "listener",
            ),
        )
        let connection = ServerConnection(
            storage: InMemorySessionStorage(stored),
            signOutMarker: InMemorySignOutMarker(),
            now: { now },
            makeClient: { AuthClient(server: $0, session: session, now: { now }) },
        )
        connection.restore()
        return CatalogClient(connection: connection, session: session)
    }
}
