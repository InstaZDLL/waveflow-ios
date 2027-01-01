import Foundation

/// La bibliothèque locale, telle que chargée à un instant donné.
///
/// Une seule source : `songs`, que le dépôt donne par titre (`sortedByTitle`).
/// Albums, artistes et index en sont des vues dérivées. Android les calcule
/// paresseusement (`by lazy`) ; ici ils sont calculés une fois à la
/// construction — une `struct` n'a pas de mémoïsation sûre à partager entre
/// threads, et recalculer à chaque lecture ferait payer le regroupement à
/// chaque tic de position du lecteur.
nonisolated struct Library: Sendable {

    let isLoading: Bool
    let songs: [Song]
    let errorMessage: String?

    let albums: [Album]
    let artists: [Artist]

    /// Les albums puis les morceaux par artiste, ceux d'un même artiste par
    /// titre, et les artistes par nombre de titres, les plus fournis d'abord, à
    /// égalité par nom. Ce qui n'a pas d'artiste passe toujours en dernier,
    /// « Artiste inconnu » compris, même s'il a le plus de titres (U9).
    ///
    /// Calculés ici comme le reste : l'écran les lit à chaque rendu.
    let albumsByArtist: [Album]
    let songsByArtist: [Song]
    let artistsByTrackCount: [Artist]

    /// Index morceau par identifiant : le lecteur retrouve le morceau courant
    /// en temps constant plutôt qu'en parcourant la liste.
    let songsByID: [String: Song]

    /// Index album par identifiant : l'accueil remonte de chaque écoute de
    /// l'historique à son album, et ne doit pas parcourir la liste à chacune.
    let albumsByID: [String: Album]

    /// Les morceaux, puis les albums, les plus récemment ajoutés d'abord.
    ///
    /// Calculés ici et non à la demande : l'accueil montre les derniers albums
    /// arrivés à chaque rendu, et un tri à chaque rendu se paierait à chaque
    /// tic de position du lecteur (voir plus haut).
    let songsByRecentlyAdded: [Song]
    let albumsByRecentlyAdded: [Album]

    init(isLoading: Bool = true, songs: [Song] = [], errorMessage: String? = nil) {
        self.isLoading = isLoading
        self.songs = songs
        self.errorMessage = errorMessage
        self.albums = songs.toAlbums()
        self.artists = songs.toArtists()
        self.albumsByArtist = albums.sortedByKey { $0.artist?.nonBlank.map(NameKey.init) }
        self.songsByArtist = songs.sortedByKey { $0.artist?.nonBlank.map(NameKey.init) }
        self.artistsByTrackCount = artists.sortedByKey { $0.isUnknown ? nil : -$0.trackCount }
        self.songsByID = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.albumsByID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.songsByRecentlyAdded = songs.sortedByRecentlyAdded()
        self.albumsByRecentlyAdded = albums.sortedByRecentlyAdded()
    }

    /// La bibliothèque chargée, construite hors du fil principal : ranger ses
    /// listes calcule une clé par élément et par ordre, 0,33 s pour dix mille
    /// titres sur un Mac M2. Comme le `preparer()` d'Android.
    @concurrent static func loaded(_ songs: [Song]) async -> Library {
        Library(isLoading: false, songs: songs)
    }

    /// Bibliothèque vide alors que le chargement s'est bien terminé.
    var isEmpty: Bool { !isLoading && errorMessage == nil && songs.isEmpty }

    func album(_ albumId: String) -> Album? { albumsByID[albumId] }

    func artist(_ artistId: String) -> Artist? { artists.first { $0.id == artistId } }

    /// Morceaux d'un album, dans l'ordre de la bibliothèque.
    func songsOfAlbum(_ albumId: String) -> [Song] { songs.filter { $0.albumId == albumId } }

    func songsOfArtist(_ artistId: String) -> [Song] { songs.filter { $0.artistId == artistId } }
}
