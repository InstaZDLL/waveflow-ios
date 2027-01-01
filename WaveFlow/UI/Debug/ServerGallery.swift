#if DEBUG
import SwiftUI

/// L'écran serveur connecté, sur un catalogue tenu en mémoire : de quoi le
/// voir au simulateur sans serveur ni identifiant.
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery server
///
/// Quatre pages, chacune seule et en plein écran :
///
/// - `server` : 130 albums (trois pages) et 72 artistes (deux pages), dont un
///   titre interminable, un album sans artiste et deux artistes sans album ;
/// - `serverfail` : la première page d'albums échoue une fois — « Réessayer »
///   la rend ;
/// - `serverfailmore` : la deuxième page d'albums échoue une fois, au pied de
///   la grille ;
/// - `serverempty` : un serveur sans rien.
///
/// Chaque réponse met 0,6 s à venir, pour que les états de chargement et le
/// pied « chargement de la suite » se voient. Les pochettes viennent d'un faux
/// chargeur (`GalleryArtwork`), sans réseau, en 0,4 s : neuf dessins
/// partagés par les albums, un album sur quatre sans pochette, et un
/// (`album-11`) dont l'image est illisible — la pochette de secours reste. Le mot `playing` ajouté après
/// la page lance la file d'essai du lecteur (celle de la page `mini`) : le
/// mini-lecteur paraît en bas de l'écran serveur, et ouvre le lecteur.
///
/// « Lire », « Aléatoire » et les morceaux d'un album ou de la recherche
/// lancent bien une file du serveur : le lecteur demande ses tickets à ce
/// même catalogue ([streamSource]). Leurs URL ne mènent à aucun serveur — le
/// lecteur montre le morceau, puis l'arrêt d'un morceau illisible.
///
/// D'autres mots ouvrent un état sans toucher l'écran : `artists` (la
/// pastille Artistes), `favorites` (la pastille Favoris, voir
/// `GalleryPersonalData` pour ses mots), `playlists` (la pastille Playlists),
/// `playlist:<n>` (0 à 3) et `smart:<n>` (0 à 3) leurs pages, `search:<requête>`, `album:<id>` et `artist:<id>` (les
/// identifiants du catalogue d'essai : `album-0`…`album-129`,
/// `artist-0`…`artist-69`, `guest-Zéphyr`), `account` (la page du compte), `end` (la grille suivie jusqu'à sa fin),
/// `remote:<id>` (l'album lancé comme par son bouton « Lire » : une file du
/// serveur, son ticket demandé au chargement), `nowplaying` (le lecteur plein
/// écran ouvert sur cette file), `rate` (« Noter… » sur `album-4`), `pick` (« Ajouter à une playlist »),
/// `erasefail` (le vrai `ServerScreen`, voir `GalleryErasure`).
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery server album:album-4 playing
struct ServerGalleryPage: View {

    enum Variant {
        case full, failFirst, failMore, empty
    }

    let playing: Bool

    @Environment(PlaybackController.self) private var player
    @State private var catalog: CatalogStore
    /// Celles du lecteur aussi : `WaveFlowApp` les tient de
    /// [personalData()], pour que la reprise au signet se voie.
    @Environment(PersonalDataStore.self) private var personalData
    @State private var path: [RemoteRoute] = []
    @State private var view = CatalogView.albums
    @State private var showsPlayer = false

    init(variant: Variant, playing: Bool) {
        self.playing = playing
        _catalog = State(initialValue: CatalogStore { _ in GalleryCatalog.source(variant) })
    }

    var body: some View {
        screen
        .bookmarkNotices()
        .floatingMiniPlayer(isEnabled: player.currentTrack != nil) { showsPlayer = true }
        .announcesBookmarkNotices()
        .fullScreenCover(isPresented: $showsPlayer) { NowPlayingScreen() }
        .environment(catalog)
        .environment(\.serverArtwork, GalleryArtwork.shared)
        .environment(\.catalogAccount, GalleryCatalog.account)
        .task {
            catalog.update(account: GalleryCatalog.account)
            player.serverAccountChanged(to: GalleryCatalog.account)
            // `personalloading` : la vue ne s'ouvre jamais — « Lecture des
            // favoris… », et ni cœur ni « Noter… ».
            if !ProcessInfo.processInfo.arguments.contains("personalloading") {
                personalData.update(account: GalleryCatalog.account)
                // Les signets viennent de la relève : une file lancée avant
                // elle ne reprendrait pas.
                await personalData.refreshTask?.value
                GalleryPersonalData.loseSongsIfRequested()
            }
            if playing { player.play(GallerySamples.songs(), startIndex: 0) }
            openRequested()
            await playRequestedAlbum()
            // `nowplaying` : le lecteur plein écran ouvert sur la file lancée
            // (`remote:<id>` ou `playing`), comme le toucher du mini-lecteur.
            if ProcessInfo.processInfo.arguments.contains("nowplaying"), player.currentTrack != nil {
                showsPlayer = true
            }
        }
    }
}

extension ServerGalleryPage {

    /// Le catalogue seul, sa déconnexion sans effet ; ou, avec `erasefail`,
    /// le vrai `ServerScreen` : c'est lui qui dit l'échec d'un effacement.
    @ViewBuilder private var screen: some View {
        if GalleryErasure.isRequested {
            ServerScreen(path: $path, catalogView: $view)
                .environment(GalleryErasure.connection)
        } else {
            ServerCatalogScreen(
                path: $path,
                view: $view,
                account: ServerAccount(
                    server: GalleryCatalog.account.server.host() ?? "",
                    username: "nayeon",
                    signOut: {},
                    signOutErasingData: {},
                ),
            )
        }
    }

    /// Les données personnelles de l'app quand la galerie est ouverte : celles
    /// du compte d'essai, que l'écran serveur ouvre, et que le lecteur lit.
    static func personalData() -> PersonalDataStore { GalleryPersonalData.store() }

    /// Le compte d'essai, que le lecteur de la galerie pose dans
    /// l'environnement comme `RootView` : sans lui, un morceau du serveur
    /// serait celui d'un compte quitté.
    static var account: CatalogAccount { GalleryCatalog.account }

    /// `lyricsfail` sur une page du lecteur : le premier album du catalogue
    /// d'essai, lancé sous son compte — des morceaux du serveur, dont les
    /// paroles se demandent.
    static func playServerAlbum(on player: PlaybackController) async {
        player.serverAccountChanged(to: GalleryCatalog.account)
        guard let detail = try? await GalleryCatalog.source(.full).album(id: GalleryID.album(0)) else { return }
        player.play(detail.songs, startIndex: 0, account: GalleryCatalog.account)
    }

    /// `resume` sur une page du lecteur : les mixes d'`album-6` lancés sous le
    /// compte d'essai, une fois ses données relevées — le premier reprend à
    /// son signet.
    static func playResumableMix(on player: PlaybackController, with personalData: PersonalDataStore) async {
        player.serverAccountChanged(to: GalleryCatalog.account)
        personalData.update(account: GalleryCatalog.account)
        await personalData.refreshTask?.value
        guard let detail = try? await GalleryCatalog.source(.full).album(id: GalleryID.album(6)) else { return }
        player.play(detail.songs, startIndex: 0, account: GalleryCatalog.account)
    }

    /// Les tickets de flux du lecteur de l'app quand la galerie est ouverte :
    /// le catalogue d'essai, servi au compte de la galerie.
    static var streamSource: any CatalogSource { GalleryCatalog.source(.full) }

    /// Les pochettes de l'écran verrouillé quand la galerie est ouverte : le
    /// faux chargeur de ses écrans.
    static var artworkSource: any ServerArtworkSource { GalleryArtwork.shared }

    /// `end` : la grille descend à sa dernière rangée à chaque page reçue
    /// (`CatalogHome`), qui demande alors la suivante — le défilement jusqu'au
    /// bout du catalogue, sans toucher l'écran.
    static var followsEnd: Bool {
        SonicGallery.isRequested && ProcessInfo.processInfo.arguments.contains("end")
    }

    /// `rate` : « Noter… » ouvert sur `album-4`, comme par l'étoile de sa
    /// page — cachée tant que la vue des favoris se lit, puis montrée.
    static var requestedRating: RatingTarget? {
        guard SonicGallery.isRequested, ProcessInfo.processInfo.arguments.contains("rate") else { return nil }
        return RatingTarget(
            entity: ServerEntity(.album, id: GalleryID.album(4)),
            title: "Feu profond",
            account: GalleryCatalog.account,
        )
    }

    /// `pick` : « Ajouter à une playlist » ouvert pour un titre déjà dans
    /// « Route de nuit ».
    static var requestedPlaylistPick: PlaylistPickTarget? {
        guard SonicGallery.isRequested, ProcessInfo.processInfo.arguments.contains("pick"),
              let song = GalleryCatalog.songs(ofAlbum: 4).first
        else { return nil }
        return PlaylistPickTarget(song: song, account: GalleryCatalog.account)
    }

    /// Ouvre ce que demandent les mots qui suivent la page.
    private func openRequested() {
        let server = GalleryCatalog.account.server
        for word in ProcessInfo.processInfo.arguments {
            let (kind, value) = Self.split(word)
            switch kind {
            case "artists": view = .artists
            case "favorites": view = .favorites
            case "playlists": view = .playlists
            case "playlist": path.append(.playlist(GalleryID.playlist(Int(value) ?? 0), from: server))
            case "smart": path.append(.smartPlaylist(GalleryID.smartPlaylist(Int(value) ?? 0), from: server))
            case "search": catalog.setSearchQuery(value)
            case "album": path.append(.album(GalleryID.resolve(value), from: server))
            case "artist": path.append(.artist(GalleryID.resolve(value), from: server))
            case "account": path.append(.account)
            default: break
            }
        }
    }

    /// `remote:<id>` : lit l'album comme son bouton « Lire », sous le compte
    /// de la galerie.
    private func playRequestedAlbum() async {
        guard let id = ProcessInfo.processInfo.arguments.lazy.map(Self.split).first(where: { $0.0 == "remote" })?.1,
              let detail = try? await GalleryCatalog.source(.full).album(id: GalleryID.resolve(id)) else { return }
        player.play(detail.songs, startIndex: 0, account: GalleryCatalog.account)
    }

    private static func split(_ word: String) -> (String, String) {
        guard let colon = word.firstIndex(of: ":") else { return (word, "") }
        return (String(word[..<colon]), String(word[word.index(after: colon)...]))
    }
}

/// Les identifiants du catalogue d'essai : des UUID, comme ceux du serveur —
/// les données personnelles n'en prennent pas d'autres (un favori sur
/// `album-4` serait refusé comme le 404 du serveur). Chacun est tiré de son
/// numéro, pour que deux lancements se comparent, et les mots de lancement
/// gardent leurs noms courts (`album-4`, `artist-2`, `album-4-1`,
/// `guest-Zéphyr`) : [resolve(_:)] les traduit.
private enum GalleryID {

    /// Les artistes crédités seulement en invités.
    static let guests = ["Quelqu'un d'autre", "Zéphyr"]

    static func album(_ index: Int) -> String { uuid(1, index) }
    static func artist(_ index: Int) -> String { uuid(3, index) }
    static func guest(_ index: Int) -> String { uuid(4, index) }
    static func playlist(_ index: Int) -> String { uuid(5, index) }
    static func smartPlaylist(_ index: Int) -> String { uuid(6, index) }

    /// La piste `track` (à partir de 1) de l'album `album`.
    static func song(_ album: Int, _ track: Int) -> String { uuid(2, album * 1000 + track) }

    /// L'UUID d'un nom court, ou le mot tel quel.
    static func resolve(_ word: String) -> String {
        let parts = word.split(separator: "-").map(String.init)
        switch (parts.first, parts.count) {
        case ("album", 2): if let index = Int(parts[1]) { return album(index) }
        case ("album", 3): if let index = Int(parts[1]), let track = Int(parts[2]) { return song(index, track) }
        case ("artist", 2): if let index = Int(parts[1]) { return artist(index) }
        case ("guest", 2): if let index = guests.firstIndex(of: parts[1]) { return guest(index) }
        default: break
        }
        return word
    }

    private static func uuid(_ kind: Int, _ number: Int) -> String {
        String(format: "00000000-0000-4000-8000-%d%011d", kind, number)
    }
}

/// Les données personnelles du compte de la galerie, sur le faux serveur et un
/// dépôt en mémoire : huit favoris posés « par un autre appareil » — trois
/// titres, deux albums, deux artistes et une piste que le catalogue ne
/// connaît pas, qui ne s'affiche pas —, quatre étoiles sur `album-4`, deux
/// signets et six écoutes. Quatre playlists : une aux doublons, une longue au
/// nom interminable, une dont le premier titre n'a pas de pochette, une vide.
///
/// Des mots changent ce qu'on voit : `nofavorites` (aucun favori, signet ni
/// écoute), `onlyresume` (les signets et les écoutes, sans favori : «
/// Reprendre » et « Écouté récemment sur le serveur » sur un écran),
/// `unreadable` (la base refuse la lecture : « Réessayer »), `cardsfail`
/// (toute fiche échoue), `personalloading` (la vue ne s'ouvre jamais),
/// `writefail` (la file ne prend rien, comme sur la base de repli : le cœur et
/// la note refusés se disent), `noplaylists` (aucune playlist, intelligentes
/// comprises), `playlistsnever` (la relève échoue : aucune n'a été donnée),
/// `songslost` (les titres rangés ne se lisent plus, jusqu'à « Réessayer »),
/// `offline` (les écritures ne partent pas : une playlist créée reste « En
/// attente »).
private enum GalleryPersonalData {

    private static let repository = InMemoryPersonalDataRepository()

    /// `songslost`, une fois la première relève faite : c'est elle qui range
    /// les titres, et une sauvegarde les remet en état.
    static func loseSongsIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("songslost") else { return }
        repository.playlistSongsFailure = CocoaError(.coderReadCorrupt)
    }

    static func store() -> PersonalDataStore {
        let account = GalleryCatalog.account
        let arguments = ProcessInfo.processInfo.arguments
        let source = InMemoryPersonalDataSource(holder: account)
        if !arguments.contains("nofavorites") {
            // Le plus ancien d'abord : la page montre le plus récent en tête.
            let favorites = [
                ServerEntity(.artist, id: GalleryID.guest(1)),
                ServerEntity(.artist, id: GalleryID.artist(1)),
                ServerEntity(.album, id: GalleryID.album(2)),
                ServerEntity(.track, id: "00000000-0000-4000-8000-999999999999"),
                ServerEntity(.track, id: GalleryID.song(3, 1)),
                ServerEntity(.album, id: GalleryID.album(4)),
                ServerEntity(.track, id: GalleryID.song(9, 4)),
                ServerEntity(.track, id: GalleryID.song(1, 2)),
            ]
            if !arguments.contains("onlyresume") {
                for favorite in favorites { source.setFavorite(favorite, true, by: account) }
            }
            source.setRating(ServerEntity(.album, id: GalleryID.album(4)), stars: 4, by: account)
            // Deux signets sur les mixes d'`album-6` : le premier reprend à
            // 1:23:45 quand l'album se lance (`remote:album-6`).
            source.setBookmark(trackID: GalleryID.song(6, 2), positionMs: 754_000, by: account)
            source.setBookmark(trackID: GalleryID.song(6, 1), positionMs: 5_025_000, by: account)
            // Des écoutes, la plus ancienne d'abord : une piste écoutée deux
            // fois, et une que le catalogue ne connaît pas, qui ne s'affiche
            // pas.
            let listens = [
                GalleryID.song(2, 3), GalleryID.song(4, 1), "00000000-0000-4000-8000-999999999998",
                GalleryID.song(8, 2), GalleryID.song(4, 1), GalleryID.song(6, 1),
            ]
            for (index, trackID) in listens.enumerated() {
                let date = Date(timeIntervalSince1970: 1_765_000_000 + Double(index) * 900)
                source.recordListen(trackID: trackID, at: date, by: account)
            }
        }
        if !arguments.contains("noplaylists") {
            // La dernière posée est la plus récente, et vient en tête.
            let playlists: [(name: String, songs: [RemoteSong])] = [
                ("Vide", []),
                ("Sans pochette", GalleryCatalog.songs(ofAlbum: 3) + GalleryCatalog.songs(ofAlbum: 8)),
                (
                    "Une playlist dont le nom ne tient vraiment pas sur une seule ligne",
                    (0..<40).flatMap { GalleryCatalog.songs(ofAlbum: $0) },
                ),
                ("Route de nuit", GalleryCatalog.songs(ofAlbum: 4) + GalleryCatalog.songs(ofAlbum: 1) + GalleryCatalog.songs(ofAlbum: 4)),
            ]
            for (index, playlist) in playlists.enumerated() {
                source.setPlaylist(id: GalleryID.playlist(playlists.count - 1 - index), name: playlist.name, songs: playlist.songs, by: account)
            }
        }
        if arguments.contains("playlistsnever") { source.failure = URLError(.notConnectedToInternet) }
        if arguments.contains("offline") {
            source.obtainingSession = { throw SessionUnavailable(underlying: URLError(.notConnectedToInternet)) }
        }
        if arguments.contains("unreadable") { repository.readFailure = CocoaError(.fileReadCorruptFile) }
        if GalleryErasure.isRequested { repository.eraseFailure = CocoaError(.fileWriteNoPermission) }
        if arguments.contains("writefail") { repository.keepsWrites = false }
        return PersonalDataStore(source: source, repository: repository)
    }
}

/// `erasefail` : « Se déconnecter et effacer ses données » sur le vrai
/// `ServerScreen`, dont la base refuse chaque effacement — l'alerte, puis
/// « Réessayer » qui échoue encore et la rouvre. La session est celle du
/// compte de la galerie, tenue en mémoire, jamais dans le trousseau ; la
/// révocation qui part après l'effacement échoue sur place, sans réseau.
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery server account erasefail
@MainActor
private enum GalleryErasure {

    static var isRequested: Bool {
        SonicGallery.isRequested && ProcessInfo.processInfo.arguments.contains("erasefail")
    }

    static let connection: ServerConnection = {
        let session = ServerSession(
            accessToken: "galerie",
            refreshToken: "galerie",
            expiresAt: .distantFuture,
            deviceId: UUID(),
            userId: UUID(),
            username: GalleryCatalog.account.username,
        )
        let stored = StoredConnection(address: ServerAddress(GalleryCatalog.account.server.absoluteString)!, session: session)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OfflineProtocol.self]
        let offline = URLSession(configuration: configuration)
        return ServerConnection(
            storage: InMemorySessionStorage(stored),
            signOutMarker: InMemorySignOutMarker(),
            makeClient: { AuthClient(server: $0, session: offline) },
        )
    }()

    /// Toute requête échoue aussitôt, hors ligne : rien ne quitte l'appareil.
    private nonisolated final class OfflineProtocol: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
        override func stopLoading() {}
    }
}

/// Le catalogue de la galerie : `InMemoryCatalogSource`, qui pagine comme le
/// serveur, derrière un délai et des échecs programmés.
private enum GalleryCatalog {

    static let account = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")

    static func source(_ variant: ServerGalleryPage.Variant) -> any CatalogSource {
        switch variant {
        case .full: SlowSource(base: full(), failingAlbumOffsets: [])
        case .failFirst: SlowSource(base: full(), failingAlbumOffsets: [0])
        case .failMore: SlowSource(base: full(), failingAlbumOffsets: [CatalogPage.size])
        case .empty: SlowSource(base: InMemoryCatalogSource(holder: account), failingAlbumOffsets: [])
        }
    }

    private static let firstWords = ["Bleu", "Marée", "Lune", "Été", "Feu", "Nuit", "Ciel", "Ville", "Onde", "Écho", "Sable", "Givre", "Ambre"]
    private static let secondWords = ["profond", "basse", "rousse", "indien", "de camp", "blanche", "ouvert", "lointaine", "courte", "sourd", "chaud", "fin", "clair"]
    private static let artistNames = [
        "Mara", "Tom Doolie", "Lenny Loops", "96 Zeus", "Les Voisins du Dessus", "Inconnu au bataillon",
        "Simon & Garfunkel", "AC/DC", "Élodie Brun", "Hiroshi Tanaka", "Nayla", "Orchestre de chambre de Lyon",
    ]
    private static let songTitles = [
        "Into You", "Wonderful Day", "Rent a Van", "Blissful Dreams", "Feu de camp", "Marée basse",
        "Nocturne", "Afterglow", "Doughnut", "Sans pochette", "Lumière", "Petit matin",
    ]

    private static func artistName(_ index: Int) -> String {
        index < artistNames.count ? artistNames[index] : String(format: "Artiste %02d", index + 1)
    }

    /// 130 albums et 72 artistes, tirés de listes de mots : les mêmes à chaque
    /// lancement, pour que deux captures se comparent.
    private static func full() -> InMemoryCatalogSource {
        let artistCount = 70
        let albums = (0..<130).map { index in album(index, artistIndex: index % artistCount) }
        var artists = (0..<artistCount).map { index in
            let own = albums.map(\.album).filter { $0.artistId == GalleryID.artist(index) }
            return RemoteArtistDetail(
                // Le portrait d'un artiste est la pochette d'un de ses albums,
                // comme le serveur le choisit.
                artist: RemoteArtist(
                    id: GalleryID.artist(index),
                    name: artistName(index),
                    albumCount: own.count,
                    artworkHash: own.lazy.compactMap(\.artworkHash).first,
                ),
                albums: own,
                appearsOn: [],
            )
        }
        // Deux artistes crédités seulement en invités : leur page n'a aucun
        // album à montrer.
        for (index, name) in GalleryID.guests.enumerated() {
            artists.append(RemoteArtistDetail(
                artist: RemoteArtist(id: GalleryID.guest(index), name: name, albumCount: 0, artworkHash: nil),
                albums: [],
                appearsOn: [],
            ))
        }
        let source = InMemoryCatalogSource(albums: albums, artists: artists, holder: account)
        if !ProcessInfo.processInfo.arguments.contains("noplaylists") { source.smartPlaylists = smartPlaylists }
        if !ProcessInfo.processInfo.arguments.contains("noqueue") { source.leftQueue = leftQueue }
        return source
    }

    /// Les pistes d'un album d'essai, pour les playlists.
    static func songs(ofAlbum index: Int) -> [RemoteSong] { album(index, artistIndex: index % 70).songs }

    /// La file laissée ailleurs, à 1:05 de son troisième titre ; `noqueue` n'en
    /// laisse aucune.
    private static var leftQueue: LeftQueue? {
        let songs = songs(ofAlbum: 4)
        return LeftQueue(songs: songs, currentID: songs[2].id, positionMs: 65_000, client: "Pixel 8")
    }

    /// `smart:0` a des titres, `smart:1` n'en retient aucun, `smart:2` passe
    /// le budget du serveur et `smart:3` n'existe pas ([SlowSource]).
    private static var smartPlaylists: [ServerSmartPlaylistDetail] {
        [
            ("Les plus écoutées", songs(ofAlbum: 9) + songs(ofAlbum: 2)),
            ("Jamais écoutées", []),
            ("Règles trop longues", []),
        ].enumerated().map { index, playlist in
            ServerSmartPlaylistDetail(
                playlist: ServerSmartPlaylist(id: GalleryID.smartPlaylist(index), name: playlist.0, songCount: nil),
                songs: playlist.1,
            )
        }
    }

    private static func album(_ index: Int, artistIndex: Int) -> RemoteAlbumDetail {
        let title = index == 5
            ? "Un album dont le titre ne tient vraiment pas sur une seule ligne"
            : "\(firstWords[index % firstWords.count]) \(secondWords[(index / firstWords.count) % secondWords.count])"
        // Un album sans crédit : « Artiste inconnu ».
        let anonymous = index == 7
        let artist = anonymous ? nil : artistName(artistIndex)
        let id = GalleryID.album(index)
        let artworkHash = GalleryArtwork.hash(forAlbum: index)
        let songs = (0..<(3 + index % 10)).map { track in
            RemoteSong(
                id: GalleryID.song(index, track + 1),
                title: songTitles[(index + track) % songTitles.count],
                // Un invité sur la deuxième piste d'un album sur quatre.
                artist: track == 1 && index % 4 == 0 ? "\(artist ?? "Inconnu") feat. Zéphyr" : artist,
                artistId: anonymous ? nil : GalleryID.artist(artistIndex),
                album: title,
                albumId: id,
                year: nil,
                trackNumber: track + 1,
                discNumber: nil,
                // `album-6` est un album de mixes d'une heure et demie à
                // cinquante minutes : des pistes longues, qui ont un signet.
                durationMs: index == 6
                    ? 5_400_000 - track * 300_000
                    : 150_000 + (index * 7 + track * 13) % 170 * 1000,
                artworkHash: artworkHash,
            )
        }
        let album = RemoteAlbum(
            id: id,
            title: title,
            artist: artist,
            artistId: anonymous ? nil : GalleryID.artist(artistIndex),
            year: index % 6 == 0 ? nil : 1995 + index % 30,
            songCount: songs.count,
            durationMs: songs.reduce(0) { $0 + $1.durationMs },
            releaseGroup: .album,
            artworkHash: artworkHash,
        )
        return RemoteAlbumDetail(album: album, songs: songs)
    }
}

/// Les pochettes de la galerie : des dégradés dessinés par `ImageRenderer` et
/// écrits dans le dossier temporaire, rendus après 0,4 s comme par un
/// serveur — le temps de voir la pochette de secours céder la place.
///
/// Se comporte comme `ServerArtworkLoader` là où l'écran le voit : rien sans
/// empreinte, le fichier déjà chargé rendu sans attendre, une ligne partie
/// qui abandonne son chargement.
private final class GalleryArtwork: ServerArtworkSource {

    static let shared = GalleryArtwork()

    /// L'empreinte de l'album `index` : neuf dessins partagés, un album sur
    /// quatre sans pochette, et `album-11` illisible.
    static func hash(forAlbum index: Int) -> String? {
        if index == 11 { return unreadable }
        return index % 4 == 3 ? nil : "galerie\(index % 9)"
    }

    private static let unreadable = "galerieillisible"

    let scope: ArtworkScope? = ArtworkScope(
        server: GalleryCatalog.account.server,
        userId: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
    )

    private var files: [String: URL] = [:]

    func cachedFile(for hash: String?) -> URL? {
        hash.flatMap(existingFile)
    }

    func file(for hash: String?, expecting account: CatalogAccount?) async -> URL? {
        // Comme le vrai : rien sous un autre compte que le sien.
        guard let hash, account == nil || account == GalleryCatalog.account else { return nil }
        // Comme le vrai : une tâche annulée ne reçoit rien, même de ce qui
        // est déjà là.
        if let file = existingFile(hash) { return Task.isCancelled ? nil : file }
        guard (try? await Task.sleep(for: .milliseconds(400))) != nil else { return nil }
        let file = hash == Self.unreadable ? Self.writeUnreadable() : Self.write(hash)
        files[hash] = file
        return file
    }

    /// Le dessin déjà écrit, s'il est encore sur disque. Le système vide le
    /// dossier temporaire quand il veut : comme le vrai chargeur relit son
    /// cache, une entrée dont le fichier a disparu est oubliée, et le dessin
    /// refait au prochain chargement.
    private func existingFile(_ hash: String) -> URL? {
        guard let file = files[hash] else { return nil }
        if FileManager.default.fileExists(atPath: file.path) { return file }
        files[hash] = nil
        return nil
    }

    private static func write(_ hash: String) -> URL? {
        let hue = Double(Int(hash.dropFirst("galerie".count)) ?? 0) / 9
        let renderer = ImageRenderer(content: cover(hue: hue))
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else { return nil }
        return save(data, as: hash)
    }

    /// Un fichier qui n'est pas une image : `Artwork` ne la décode pas et
    /// garde la pochette de secours — ce que le vrai chargeur évite en amont,
    /// mais que la vue doit tenir quand même.
    private static func writeUnreadable() -> URL? {
        save(Data("pas une image".utf8), as: unreadable)
    }

    private static func save(_ data: Data, as hash: String) -> URL? {
        let url = URL.temporaryDirectory.appending(path: "server-gallery-\(hash)")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    /// Couleurs fixes : une photo simulée du serveur, que les teintes de `SonicSeed` confondraient avec la pochette de secours.
    private static func cover(hue: Double) -> some View {
        LinearGradient(
            colors: [
                Color(hue: hue, saturation: 0.55, brightness: 0.9),
                Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.75, brightness: 0.45),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing,
        )
        .frame(width: 300, height: 300)
        .overlay { Circle().stroke(.white.opacity(0.8), lineWidth: 10).frame(width: 140, height: 140) }
    }
}

/// `InMemoryCatalogSource` derrière un délai, avec des pages d'albums qui
/// échouent une fois : de quoi voir les états de l'écran que le faux, qui
/// répond aussitôt, ne laisse pas voir.
private final class SlowSource: CatalogSource {

    private let base: InMemoryCatalogSource
    private var failingAlbumOffsets: Set<Int>
    private var sharesAttempted = 0

    init(base: InMemoryCatalogSource, failingAlbumOffsets: Set<Int>) {
        self.base = base
        self.failingAlbumOffsets = failingAlbumOffsets
    }

    func albums(offset: Int, limit: Int) async throws -> [RemoteAlbum] {
        try await wait()
        if failingAlbumOffsets.remove(offset) != nil { throw ServerError.unavailable }
        return try await base.albums(offset: offset, limit: limit)
    }

    func artists(offset: Int, limit: Int) async throws -> [RemoteArtist] {
        try await wait()
        return try await base.artists(offset: offset, limit: limit)
    }

    func album(id: String) async throws -> RemoteAlbumDetail {
        try await wait()
        return try await base.album(id: id)
    }

    func artist(id: String) async throws -> RemoteArtistDetail {
        try await wait()
        return try await base.artist(id: id)
    }

    func search(_ query: String, offset: Int, limit: Int) async throws -> RemoteSearchResults {
        try await wait()
        return try await base.search(query, offset: offset, limit: limit)
    }

    func streamTicket(trackID: String, for account: CatalogAccount) async throws -> StreamTicket {
        try await wait()
        return try await base.streamTicket(trackID: trackID, for: account)
    }

    func card(of entity: ServerEntity, for account: CatalogAccount) async throws -> RemoteCard {
        try await wait()
        // `cardsfail` : toute fiche échoue — « Fiche indisponible ».
        if ProcessInfo.processInfo.arguments.contains("cardsfail") { throw ServerError.unavailable }
        return try await base.card(of: entity, for: account)
    }

    func lyrics(trackID: String, for account: CatalogAccount) async throws -> Lyrics? {
        try await wait()
        // `lyricsfail` : le serveur refuse les paroles — « Paroles
        // indisponibles. » et « Réessayer » (P17).
        if ProcessInfo.processInfo.arguments.contains("lyricsfail") { throw ServerError.rateLimited }
        return try await base.lyrics(trackID: trackID, for: account)
    }

    func smartPlaylists(for account: CatalogAccount) async throws -> [ServerSmartPlaylist] {
        try await wait()
        return try await base.smartPlaylists(for: account)
    }

    func smartPlaylist(id: String, for account: CatalogAccount) async throws -> ServerSmartPlaylistDetail {
        try await wait()
        if id == GalleryID.smartPlaylist(2) { throw ServerError.unavailable }
        return try await base.smartPlaylist(id: id, for: account)
    }

    func leftQueue(for account: CatalogAccount) async throws -> LeftQueue? {
        try await wait()
        return try await base.leftQueue(for: account)
    }

    func share(_ share: ShareRequest, for account: CatalogAccount) async throws -> URL {
        let arguments = ProcessInfo.processInfo.arguments
        // `shareslow` : de quoi ouvrir le lecteur ou un menu pendant l'attente.
        if arguments.contains("shareslow") { try await Task.sleep(for: .seconds(8)) }
        // `sharefail` : le premier partage échoue, et « Réessayer » reçoit sa
        // réponse pendant que l'alerte se ferme encore ; `sharenever` : il
        // échoue à chaque fois, aussi vite.
        if arguments.contains("sharefail") || arguments.contains("sharenever") {
            defer { sharesAttempted += 1 }
            if sharesAttempted == 0 || arguments.contains("sharenever") { throw ServerError.unavailable }
        } else {
            try await wait()
        }
        return try await base.share(share, for: account)
    }

    private func wait() async throws {
        try await Task.sleep(for: .milliseconds(600))
    }
}
#endif
