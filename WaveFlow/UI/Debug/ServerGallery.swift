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
/// pastille Artistes), `search:<requête>`, `album:<id>` et `artist:<id>` (les
/// identifiants du catalogue d'essai : `album-0`…`album-129`,
/// `artist-0`…`artist-69`, `guest-Zéphyr`), `account` (la page du compte), `end` (la grille suivie jusqu'à sa fin),
/// `remote:<id>` (l'album lancé comme par son bouton « Lire » : une file du
/// serveur, son ticket demandé au chargement).
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery server album:album-4 playing
struct ServerGalleryPage: View {

    enum Variant {
        case full, failFirst, failMore, empty
    }

    let playing: Bool

    @Environment(PlaybackController.self) private var player
    @State private var catalog: CatalogStore
    @State private var path: [RemoteRoute] = []
    @State private var view = CatalogView.albums
    @State private var showsPlayer = false

    init(variant: Variant, playing: Bool) {
        self.playing = playing
        _catalog = State(initialValue: CatalogStore { _ in GalleryCatalog.source(variant) })
    }

    var body: some View {
        ServerCatalogScreen(
            path: $path,
            view: $view,
            account: ServerAccount(server: GalleryCatalog.account.server.host() ?? "", username: "nayeon") {},
        )
        .floatingMiniPlayer(isEnabled: player.currentTrack != nil) { showsPlayer = true }
        .fullScreenCover(isPresented: $showsPlayer) { NowPlayingScreen() }
        .environment(catalog)
        .environment(\.serverArtwork, GalleryArtwork.shared)
        .environment(\.catalogAccount, GalleryCatalog.account)
        .task {
            catalog.update(account: GalleryCatalog.account)
            player.serverAccountChanged(to: GalleryCatalog.account)
            if playing { player.play(GallerySamples.songs(), startIndex: 0) }
            openRequested()
            await playRequestedAlbum()
        }
    }
}

extension ServerGalleryPage {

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

    /// Ouvre ce que demandent les mots qui suivent la page.
    private func openRequested() {
        let server = GalleryCatalog.account.server
        for word in ProcessInfo.processInfo.arguments {
            let (kind, value) = Self.split(word)
            switch kind {
            case "artists": view = .artists
            case "search": catalog.setSearchQuery(value)
            case "album": path.append(.album(value, from: server))
            case "artist": path.append(.artist(value, from: server))
            case "account": path.append(.account)
            default: break
            }
        }
    }

    /// `remote:<id>` : lit l'album comme son bouton « Lire », sous le compte
    /// de la galerie.
    private func playRequestedAlbum() async {
        guard let id = ProcessInfo.processInfo.arguments.lazy.map(Self.split).first(where: { $0.0 == "remote" })?.1,
              let detail = try? await GalleryCatalog.source(.full).album(id: id) else { return }
        player.play(detail.songs, startIndex: 0, account: GalleryCatalog.account)
    }

    private static func split(_ word: String) -> (String, String) {
        guard let colon = word.firstIndex(of: ":") else { return (word, "") }
        return (String(word[..<colon]), String(word[word.index(after: colon)...]))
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
            let own = albums.map(\.album).filter { $0.artistId == "artist-\(index)" }
            return RemoteArtistDetail(
                // Le portrait d'un artiste est la pochette d'un de ses albums,
                // comme le serveur le choisit.
                artist: RemoteArtist(
                    id: "artist-\(index)",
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
        for name in ["Quelqu'un d'autre", "Zéphyr"] {
            artists.append(RemoteArtistDetail(
                artist: RemoteArtist(id: "guest-\(name)", name: name, albumCount: 0, artworkHash: nil),
                albums: [],
                appearsOn: [],
            ))
        }
        return InMemoryCatalogSource(albums: albums, artists: artists, holder: account)
    }

    private static func album(_ index: Int, artistIndex: Int) -> RemoteAlbumDetail {
        let title = index == 5
            ? "Un album dont le titre ne tient vraiment pas sur une seule ligne"
            : "\(firstWords[index % firstWords.count]) \(secondWords[(index / firstWords.count) % secondWords.count])"
        // Un album sans crédit : « Artiste inconnu ».
        let anonymous = index == 7
        let artist = anonymous ? nil : artistName(artistIndex)
        let id = "album-\(index)"
        let artworkHash = GalleryArtwork.hash(forAlbum: index)
        let songs = (0..<(3 + index % 10)).map { track in
            RemoteSong(
                id: "\(id)-\(track + 1)",
                title: songTitles[(index + track) % songTitles.count],
                // Un invité sur la deuxième piste d'un album sur quatre.
                artist: track == 1 && index % 4 == 0 ? "\(artist ?? "Inconnu") feat. Zéphyr" : artist,
                artistId: anonymous ? nil : "artist-\(artistIndex)",
                album: title,
                albumId: id,
                year: nil,
                trackNumber: track + 1,
                discNumber: nil,
                durationMs: 150_000 + (index * 7 + track * 13) % 170 * 1000,
                artworkHash: artworkHash,
            )
        }
        let album = RemoteAlbum(
            id: id,
            title: title,
            artist: artist,
            artistId: anonymous ? nil : "artist-\(artistIndex)",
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
        return try await base.card(of: entity, for: account)
    }

    private func wait() async throws {
        try await Task.sleep(for: .milliseconds(600))
    }
}
#endif
