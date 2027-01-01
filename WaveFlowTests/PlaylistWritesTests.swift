import Foundation
import Testing
@testable import WaveFlow

/// Les écritures des playlists du serveur, sans store ni réseau (PL9 à PL13
/// d'Android) : ce qui part, ce qui se remplace, et ce que l'écran montre.
struct PlaylistWritesTests {

    private let playlistID = "6f1c1d2e-0000-4000-8000-0000000000a1"
    private let otherID = "6f1c1d2e-0000-4000-8000-0000000000a2"
    private let account = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")

    private func song(_ index: Int, artworkHash: String? = nil) -> RemoteSong {
        RemoteCatalogFixture.song("6f1c1d2e-0000-4000-8000-00000000000\(index)", artworkHash: artworkHash)
    }

    private func write(_ edit: PlaylistWrite) throws -> PersonalWrite {
        try #require(PersonalWrite.playlist(editing: edit))
    }

    private func playlist(_ songs: [RemoteSong]) -> ServerPlaylistDetail {
        ServerPlaylistDetail(
            playlist: ServerPlaylist(
                id: playlistID, name: "Été", comment: nil, isPublic: false, updatedAt: Date(timeIntervalSince1970: 0),
                songCount: songs.count, duration: songs.reduce(0) { $0 + $1.duration }, coverVersion: "v",
                artworkHash: songs.first?.artworkHash,
            ),
            songs: songs,
        )
    }

    // MARK: - Les requêtes

    /// PL9, PL10 : chaque geste, sa route et son corps ; un retrait passe par
    /// `/remove`, sa piste avec lui.
    @Test func eachEditHasItsRequest() throws {
        let path = "playlists/\(playlistID)"
        let first = song(1)
        #expect(try write(.create(name: " Été ", song: nil)).request
            == WriteRequest(method: "POST", path: "playlists", body: #"{"name":"Été","track_ids":[]}"#, answer: .playlist(id: nil)))
        #expect(try write(.create(name: "Été", song: first)).request.body == #"{"name":"Été","track_ids":["\#(first.id)"]}"#)
        #expect(try write(.rename(playlistID, name: "Hiver")).request
            == WriteRequest(method: "PATCH", path: path, body: #"{"name":"Hiver"}"#, answer: .playlist(id: playlistID)))
        #expect(try write(.add(playlistID, song: first)).request
            == WriteRequest(method: "PATCH", path: path, body: #"{"add":["\#(first.id)"]}"#, answer: .playlist(id: playlistID)))
        #expect(try write(.remove(playlistID, position: 2, trackID: first.id)).request == WriteRequest(
            method: "POST", path: "\(path)/remove", body: #"{"position":2,"track_id":"\#(first.id)"}"#, answer: .playlist(id: playlistID),
        ))
        #expect(try write(.move(playlistID, from: 2, to: 0, trackID: first.id)).request == WriteRequest(
            method: "POST", path: "\(path)/move", body: #"{"from":2,"to":0,"track_id":"\#(first.id)"}"#, answer: .playlist(id: playlistID),
        ))
        #expect(try write(.delete(playlistID)).request == WriteRequest(method: "DELETE", path: path, body: nil))
    }

    /// Un nom est un texte libre : collé tel quel dans le corps, un guillemet
    /// en ferait un JSON illisible, ou un autre champ.
    @Test func nameIsEncodedNotPasted() throws {
        let name = #"Été", "public": true, "x": "\"#
        let body = try #require(try write(.rename(playlistID, name: name)).request.body)
        let fields = try JSONDecoder().decode([String: String].self, from: Data(body.utf8))
        #expect(fields == ["name": name])
    }

    /// Ce que le serveur refuserait à chaque essai n'entre pas en file.
    @Test func refusesWhatTheServerWould() {
        let first = song(1)
        #expect(PersonalWrite.playlist(editing: .create(name: " \n", song: nil)) == nil)
        #expect(PersonalWrite.playlist(editing: .rename(playlistID, name: String(repeating: "é", count: 201))) == nil)
        #expect(PersonalWrite.playlist(editing: .rename(playlistID, name: String(repeating: "é", count: 200))) != nil)
        // Compté comme le serveur : ce drapeau y vaut deux caractères.
        #expect(PersonalWrite.playlistName(String(repeating: "🇫🇷", count: 101)) == nil)
        #expect(PersonalWrite.playlist(editing: .create(name: "Été", song: RemoteCatalogFixture.song("pas-un-uuid"))) == nil)
        #expect(PersonalWrite.playlist(editing: .delete("../favorites")) == nil)
        #expect(PersonalWrite.playlist(editing: .add(playlistID, song: RemoteCatalogFixture.song("a"))) == nil)
        #expect(PersonalWrite.playlist(editing: .remove(playlistID, position: -1, trackID: first.id)) == nil)
        #expect(PersonalWrite.playlist(editing: .remove(playlistID, position: 0, trackID: #"","x":""#)) == nil)
        #expect(PersonalWrite.playlist(editing: .move(playlistID, from: 1, to: 1, trackID: first.id)) == nil)
    }

    // MARK: - La file

    /// PL9 : seul le renommage se fond. Deux ajouts du même titre, deux
    /// retraits à la même place sont deux gestes.
    @Test func onlyARenameReplacesTheOneBefore() throws {
        var queue = WriteQueue()
        let first = song(1)
        try queue.enqueue(write(.rename(playlistID, name: "A")))
        try queue.enqueue(write(.add(playlistID, song: first)))
        try queue.enqueue(write(.add(playlistID, song: first)))
        try queue.enqueue(write(.remove(playlistID, position: 0, trackID: first.id)))
        try queue.enqueue(write(.remove(playlistID, position: 0, trackID: first.id)))
        try queue.enqueue(write(.move(playlistID, from: 0, to: 1, trackID: first.id)))
        try queue.enqueue(write(.move(playlistID, from: 0, to: 1, trackID: first.id)))
        try queue.enqueue(write(.create(name: "Neuve", song: nil)))
        try queue.enqueue(write(.create(name: "Neuve", song: nil)))
        try queue.enqueue(write(.rename(otherID, name: "C")))
        try queue.enqueue(write(.rename(playlistID, name: "B")))

        #expect(queue.items.count == 10)
        #expect(queue.items.first?.write == (try write(.add(playlistID, song: first))))
        #expect(queue.items.last?.write == (try write(.rename(playlistID, name: "B"))))
    }

    /// Une file rangée se relit telle quelle, fiche du titre ajouté comprise.
    @Test func queueSurvivesItsStorage() throws {
        var data = PersonalAccountData(cursor: 3)
        try data.writes.enqueue(write(.create(name: "Neuve", song: song(1, artworkHash: "cover"))))
        try data.writes.enqueue(write(.move(playlistID, from: 0, to: 1, trackID: song(1).id)))

        #expect(try PersonalAccountData.decoded(from: JSONEncoder().encode(data)) == data)
    }

    // MARK: - L'affichage

    /// PL13 : les gestes se posent dans l'ordre de la file, comme le serveur
    /// les appliquera.
    @Test func editsApplyInOrder() throws {
        var queue = WriteQueue()
        try queue.enqueue(write(.add(playlistID, song: song(4))))
        try queue.enqueue(write(.move(playlistID, from: 3, to: 0, trackID: song(4).id)))
        try queue.enqueue(write(.remove(playlistID, position: 1, trackID: song(1).id)))
        try queue.enqueue(write(.add(otherID, song: song(5))))

        #expect(queue.songs([song(1), song(2), song(3)], ofPlaylist: playlistID) == [song(4), song(2), song(3)])
        // Vers le bas aussi, `to` est la place une fois le titre retiré.
        var down = WriteQueue()
        try down.enqueue(write(.move(playlistID, from: 0, to: 2, trackID: song(1).id)))
        #expect(down.songs([song(1), song(2), song(3)], ofPlaylist: playlistID) == [song(2), song(3), song(1)])
    }

    /// PL11, PL13 : un geste dont la piste n'est plus à sa place se saute.
    @Test func editOfAnotherTrackIsSkipped() throws {
        var queue = WriteQueue()
        try queue.enqueue(write(.remove(playlistID, position: 0, trackID: song(2).id)))
        try queue.enqueue(write(.remove(playlistID, position: 7, trackID: song(2).id)))
        try queue.enqueue(write(.move(playlistID, from: 1, to: 0, trackID: song(3).id)))
        try queue.enqueue(write(.move(playlistID, from: 0, to: 9, trackID: song(1).id)))

        #expect(queue.songs([song(1), song(2)], ofPlaylist: playlistID) == [song(1), song(2)])
    }

    /// La liste compte ce que la page montre : nombre, durée et vignette
    /// suivent les gestes en attente.
    @Test func listFollowsTheEdits() throws {
        let stored = playlist([song(1, artworkHash: "un"), song(2, artworkHash: "deux")])
        var projection = PersonalProjection()
        projection.apply(.playlistSet(stored.playlist))
        var queue = WriteQueue()
        try queue.enqueue(write(.rename(playlistID, name: "Ancien")))
        #expect(queue.items[0].id == 1)
        _ = queue.markTried(1)
        try queue.enqueue(write(.rename(playlistID, name: "Nouveau")))
        try queue.enqueue(write(.remove(playlistID, position: 0, trackID: song(1).id)))

        let shown = try #require(projection.view(for: account, with: queue, playlistSongs: [playlistID: stored.songs]).playlists?.first)
        #expect(shown.name == "Nouveau")
        #expect(shown.songCount == 1)
        #expect(shown.duration == 180)
        #expect(shown.artworkHash == "deux")
        #expect(shown.coverVersion == "v")

        // Sans ses titres, elle garde le compte du serveur.
        let unread = try #require(projection.view(for: account, with: queue).playlists?.first)
        #expect(unread.name == "Nouveau")
        #expect(unread.songCount == 2)
        #expect(unread.artworkHash == "un")
    }

    /// PL13 : les créations en attente à part, la plus récente d'abord ; une
    /// suppression retire la playlist.
    @Test func creationsWaitAndDeletionsLeave() throws {
        var projection = PersonalProjection()
        projection.apply(.playlistSet(playlist([]).playlist))
        var queue = WriteQueue()
        try queue.enqueue(write(.create(name: "Une", song: nil)))
        try queue.enqueue(write(.create(name: "Deux", song: song(1, artworkHash: "un"))))
        try queue.enqueue(write(.delete(playlistID)))

        let view = projection.view(for: account, with: queue)
        #expect(view.playlists == [])
        #expect(view.pendingPlaylists == [
            PendingServerPlaylist(id: 2, name: "Deux", songCount: 1, artworkHash: "un"),
            PendingServerPlaylist(id: 1, name: "Une", songCount: 0, artworkHash: nil),
        ])
    }

    /// Une playlist relue n'emporte que ses écritures remises avant sa
    /// lecture.
    @Test func rereadPlaylistTakesOnlyItsDeliveredWrites() throws {
        var queue = WriteQueue()
        try queue.enqueue(write(.add(playlistID, song: song(1))))
        try queue.enqueue(write(.add(otherID, song: song(1))))
        try queue.enqueue(write(.add(playlistID, song: song(2))))
        try queue.enqueue(write(.add(playlistID, song: song(3))))
        for id in Int64(1)...3 { queue.markDelivered(id) }

        queue.removeDelivered(through: 2, ofPlaylist: playlistID)
        #expect(queue.items.map(\.id) == [2, 3, 4])
        queue.removeDelivered(through: 4, ofPlaylist: playlistID)
        #expect(queue.items.map(\.id) == [2, 4])
    }
}
