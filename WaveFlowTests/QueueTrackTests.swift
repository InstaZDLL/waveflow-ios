import Foundation
import Testing
@testable import WaveFlow

/// Ce que porte la file : un fichier de l'appareil ou un morceau du serveur,
/// sans que l'un puisse passer pour l'autre là où l'appareil retient ses
/// morceaux — historique, playlists, « Reprendre », suggestion du jour.
struct QueueTrackTests {

    private static let account = CatalogAccount(server: URL(string: "https://music.example.com")!, username: "ana")

    private func remote(_ id: String, account: CatalogAccount = Self.account) -> QueueTrack {
        .remote(RemoteTrack(song: RemoteCatalogFixture.song(id, artist: nil, album: "Homogenic"), account: account))
    }

    /// Un identifiant du serveur écrit comme le chemin d'un fichier ne le
    /// désigne pas : les deux espaces sont disjoints par construction.
    @Test func neverConfusesARemoteTrackWithALocalFileOfTheSameName() {
        let local = QueueTrack.local(SongFixture.song("joga.m4a"))

        #expect(local.id != remote("joga.m4a").id)
        #expect(local.id == .local("joga.m4a"))
    }

    /// Le même morceau lancé sous deux comptes n'est pas le même élément.
    @Test func tellsTheSameTrackUnderTwoAccountsApart() {
        let other = CatalogAccount(server: Self.account.server, username: "bea")

        #expect(remote("t").id != remote("t", account: other).id)
    }

    /// Ce qui compte une écoute ou retient un morceau lit [localSong] et
    /// [listeningID] : rien pour un morceau du serveur, qui n'y entre
    /// jamais.
    @Test func givesNothingToTheHistoryForARemoteTrack() {
        let song = SongFixture.song("joga.m4a")

        #expect(remote("t").localSong == nil)
        #expect(remote("t").listeningID == nil)
        #expect(QueueTrack.local(song).localSong == song)
        #expect(QueueTrack.local(song).listeningID == "joga.m4a")
    }

    /// Les replis d'un `Song` : un tag absent se dit, il ne laisse pas de
    /// vide. Pas de pochette sur disque pour le serveur.
    @Test func showsARemoteTrackWithTheSameFallbacksAsALocalFile() {
        let track = remote("t")

        #expect(track.title == "t")
        #expect(track.displayArtist == "Artiste inconnu")
        #expect(track.displayAlbum == "Homogenic")
        #expect(track.duration == 180)
        #expect(track.artworkURL == nil)
    }

    /// Une ligne du catalogue s'allume pour son morceau, sous son compte
    /// seulement — et jamais sans compte.
    @Test func recognisesTheRemoteTrackOfACatalogueRow() {
        let other = CatalogAccount(server: Self.account.server, username: "bea")

        #expect(remote("t").isRemote("t", under: Self.account))
        #expect(!remote("t").isRemote("u", under: Self.account))
        #expect(!remote("t").isRemote("t", under: other))
        #expect(!remote("t").isRemote("t", under: nil))
        #expect(!QueueTrack.local(SongFixture.song("t")).isRemote("t", under: Self.account))
    }
}
