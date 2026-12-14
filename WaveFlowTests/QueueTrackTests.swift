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

    /// Ce qui retient un morceau de l'appareil lit [localSong] : rien pour un
    /// morceau du serveur, qui n'y entre jamais. Son écoute part au serveur,
    /// sous le compte que porte son identifiant.
    @Test func givesNothingToTheHistoryForARemoteTrack() {
        let song = SongFixture.song("joga.m4a")

        #expect(remote("t").localSong == nil)
        #expect(remote("t").id == .remote(account: Self.account, trackID: "t"))
        #expect(QueueTrack.local(song).localSong == song)
        #expect(QueueTrack.local(song).id == .local("joga.m4a"))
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

    /// L'empreinte d'une pochette ne part que vers le compte de la file : un
    /// autre serveur, un autre utilisateur du même, ou aucune connexion n'en
    /// reçoivent aucune.
    @Test func givesTheArtworkHashOnlyToTheAccountOfTheQueue() {
        let song = RemoteCatalogFixture.song("t", artworkHash: "h")
        let track = QueueTrack.remote(RemoteTrack(song: song, account: Self.account))
        let otherUser = CatalogAccount(server: Self.account.server, username: "bea")
        let otherServer = CatalogAccount(server: URL(string: "https://autre.example.com")!, username: "ana")

        #expect(track.serverArtworkHash(under: Self.account) == "h")
        #expect(track.serverArtworkHash(under: otherUser) == nil)
        #expect(track.serverArtworkHash(under: otherServer) == nil)
        #expect(track.serverArtworkHash(under: nil) == nil)
        #expect(remote("t").serverArtworkHash(under: Self.account) == nil)
        #expect(QueueTrack.local(SongFixture.song("t")).serverArtworkHash(under: Self.account) == nil)
    }

    /// Une file qui a quitté son compte n'en redonne pas l'empreinte quand il
    /// revient : son morceau finit sans pochette.
    @Test func givesNoArtworkHashOnceTheQueueLeftItsAccount() {
        let song = RemoteCatalogFixture.song("t", artworkHash: "h")
        let track = QueueTrack.remote(RemoteTrack(song: song, account: Self.account))

        #expect(track.serverArtworkHash(under: Self.account, queueLeftItsAccount: false) == "h")
        #expect(track.serverArtworkHash(under: Self.account, queueLeftItsAccount: true) == nil)
    }

    /// Les paroles d'un morceau du serveur ne se demandent que sous le compte
    /// de sa file, et jamais pour une file orpheline, même son compte revenu
    /// (A → B → A) ; un fichier de l'appareil les lit toujours, sans réseau.
    @Test func asksLyricsOnlyUnderTheAccountOfALiveQueue() {
        let track = remote("t")
        let otherUser = CatalogAccount(server: Self.account.server, username: "bea")
        let file = QueueTrack.local(SongFixture.song("t"))

        #expect(track.asksLyrics(under: Self.account, queueLeftItsAccount: false))
        #expect(!track.asksLyrics(under: Self.account, queueLeftItsAccount: true))
        #expect(!track.asksLyrics(under: otherUser, queueLeftItsAccount: false))
        #expect(!track.asksLyrics(under: nil, queueLeftItsAccount: false))
        #expect(file.asksLyrics(under: nil, queueLeftItsAccount: true))
    }
}
