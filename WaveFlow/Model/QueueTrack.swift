import Foundation

/// Un morceau du serveur dans la file, avec le compte sous lequel il a été
/// lancé.
///
/// Le compte voyage avec le morceau parce que le ticket de flux se demande au
/// chargement, parfois une heure après la construction de la file : il ne
/// doit partir que sous ce compte-là, jamais sous celui qui serait connecté
/// entre-temps.
nonisolated struct RemoteTrack: Hashable, Sendable {
    let song: RemoteSong
    let account: CatalogAccount
}

/// Ce que porte la file de lecture : un fichier de l'appareil **ou** un
/// morceau du serveur.
///
/// Une file n'en mêle jamais deux sortes : lancer l'une remplace l'autre
/// (RFC-003 sépare les deux sources, et Android fait de même). Le type le
/// permettrait ; c'est `PlaybackController`, qui seul construit des files, qui
/// l'exclut.
///
/// Tout ce qui retient des morceaux de l'appareil par leur identifiant —
/// l'historique d'écoute, les playlists, « Reprendre », la suggestion du
/// jour — lit [localSong], jamais cette valeur : un morceau du serveur n'y
/// entre pas, et son identifiant ([ID.remote]) ne peut pas se confondre avec
/// le chemin relatif d'un `Song`. Le compte d'écoute (`ListeningTally`) suit
/// [id] : l'écoute d'un fichier va à l'historique de l'appareil, celle d'un
/// morceau du serveur au serveur seul, sous le compte de [ID.remote].
nonisolated enum QueueTrack: Identifiable, Hashable, Sendable {

    case local(Song)
    case remote(RemoteTrack)

    /// Deux espaces d'identifiants disjoints par construction : un UUID du
    /// serveur ne vaudra jamais le chemin d'un fichier, même s'ils s'écrivent
    /// pareil. Le compte en fait partie : le même morceau lancé sous deux
    /// comptes n'est pas le même élément de file.
    enum ID: Hashable, Sendable {
        case local(String)
        case remote(account: CatalogAccount, trackID: String)
    }

    var id: ID {
        switch self {
        case .local(let song): .local(song.id)
        case .remote(let track): .remote(account: track.account, trackID: track.song.id)
        }
    }

    /// Le fichier de l'appareil, `nil` pour un morceau du serveur.
    var localSong: Song? {
        if case .local(let song) = self { song } else { nil }
    }

    /// Le morceau du serveur, `nil` pour un fichier de l'appareil.
    var remoteTrack: RemoteTrack? {
        if case .remote(let track) = self { track } else { nil }
    }

    var title: String {
        switch self {
        case .local(let song): song.title
        case .remote(let track): track.song.title
        }
    }

    /// Les mêmes replis qu'un `Song` : un tag absent se dit, il ne laisse pas
    /// de vide.
    var displayArtist: String {
        switch self {
        case .local(let song): song.displayArtist
        case .remote(let track): track.song.artist.orUnknownArtist
        }
    }

    var album: String? {
        switch self {
        case .local(let song): song.album
        case .remote(let track): track.song.album
        }
    }

    var displayAlbum: String { album?.nonBlank ?? "Album inconnu" }

    /// La durée annoncée, en secondes, avant que l'item ne connaisse la
    /// sienne.
    var duration: TimeInterval {
        switch self {
        case .local(let song): song.duration
        case .remote(let track): track.song.duration
        }
    }

    /// Ce morceau est-il le morceau `songID` du serveur, lancé sous
    /// `account` ? Ce qui allume une ligne du catalogue : le même identifiant
    /// sous un autre compte ne désigne pas forcément le même morceau.
    func isRemote(_ songID: String, under account: CatalogAccount?) -> Bool {
        guard let track = remoteTrack, let account else { return false }
        return track.song.id == songID && track.account == account
    }

    /// La pochette du fichier de l'appareil. Toujours `nil` pour un morceau
    /// du serveur, dont la pochette se télécharge par empreinte : les vues du
    /// lecteur passent par `TrackArtwork`, l'écran verrouillé par le chargeur
    /// que `PlaybackController` reçoit — tous deux avec
    /// [serverArtworkHash(under:queueLeftItsAccount:)].
    var artworkURL: URL? { localSong?.artworkURL }

    /// L'empreinte de la pochette à demander au serveur quand `account` est
    /// connecté : celle d'un morceau du serveur lancé sous ce compte-là,
    /// `nil` sinon — fichier de l'appareil, morceau sans pochette, ou compte
    /// qui n'est plus celui de la file.
    ///
    /// Le chargeur de pochettes envoie l'empreinte au serveur connecté : celle
    /// d'un morceau lancé sous un autre compte lui apprendrait une empreinte
    /// du catalogue de cet autre compte, même s'il répond 404.
    ///
    /// Le morceau d'une file orpheline finit sans sa pochette, même si son
    /// compte revient avant la fin (`queueLeftItsAccount`, que tient
    /// `PlaybackController`) : l'écran verrouillé l'a retirée, et l'app ne la
    /// remontre pas.
    func serverArtworkHash(under account: CatalogAccount?, queueLeftItsAccount: Bool = false) -> String? {
        guard !queueLeftItsAccount, let track = remoteTrack, track.account == account else { return nil }
        return track.song.artworkHash
    }

    /// Les paroles de ce morceau se demandent-elles quand `account` est
    /// connecté ? Toujours pour un fichier de l'appareil, qui les lit sans
    /// réseau ; pour un morceau du serveur, sous le compte de sa file
    /// seulement, et jamais pour une file orpheline, même si son compte est
    /// revenu — la règle de [serverArtworkHash(under:queueLeftItsAccount:)].
    func asksLyrics(under account: CatalogAccount?, queueLeftItsAccount: Bool) -> Bool {
        guard let track = remoteTrack else { return true }
        return !queueLeftItsAccount && track.account == account
    }
}
