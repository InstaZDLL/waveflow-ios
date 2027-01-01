#if DEBUG
import SwiftUI

/// La galerie des fondations de Sonic Editorial : jetons, rôles de texte et
/// composants, vus seuls, sans toucher aux écrans.
///
/// **Debug uniquement**, et inaccessible depuis l'interface : elle ne s'ouvre
/// que par un argument de lancement, qu'aucun geste de l'app ne pose.
///
///     xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery controls
///
/// La page (`palette`, `type`, `controls`, `rows`, `tiles`, `images`, `form`) tient sur un
/// écran d'iPhone, pour qu'une capture la montre entière ; sans page, tout
/// défile. Les pages du lecteur (`player`, `bare`, `queue`, `mini`) et de
/// l'accueil (`home`, `homestart`), voir [Page], prennent l'écran entier et
/// ne s'ouvrent qu'une à une. La page `controls` n'est pas figée pour autant : sa position
/// avance comme celle du lecteur, et deux captures n'y montrent pas le même
/// instant. Apparence, taille de texte et « Réduire les animations » se
/// règlent sur le simulateur (`simctl ui`), comme un utilisateur le ferait :
/// la galerie montre ce que les composants font de ces réglages, sans les
/// simuler elle-même.
struct SonicGallery: View {

    enum Page: String, CaseIterable {
        case palette, type, controls, rows, tiles, images, form
        /// Le lecteur, seul et en plein écran : sa pochette, sa nappe, son
        /// pont. `player` démarre sur un morceau à pochette, `bare` sur un
        /// morceau sans pochette, `queue` ouvre la feuille de la file par-dessus,
        /// `mini` montre le mini-lecteur dans une vraie barre d'onglets. Ajouter
        /// `paused` après la page met la lecture en pause ; `resume` lance à la
        /// place les mixes du serveur d'essai (`album-6`), dont le premier
        /// reprend à son signet : l'avis « Repris à 1:23:45 » paraît.
        /// `lyrics` montre les paroles synchronisées du premier morceau
        /// ([GalleryLyrics]), `lyricsplain` les paroles simples du deuxième,
        /// `lyricsnone` l'absence, sur le cinquième, `lyricsfail` la panne
        /// du serveur, sur un album du catalogue d'essai ; `sleep` arme une
        /// minuterie de quinze minutes.
        case player, bare, queue, mini
        /// L'accueil, seul et en plein écran, sur une bibliothèque fixe :
        /// `home` avec une reprise, la suggestion du jour et les deux
        /// carrousels ; `homestart` sans historique, sur *Au hasard*.
        case home, homestart
        /// L'écran serveur connecté, sur un catalogue en mémoire
        /// (`ServerGalleryPage`) : rempli, en échec sur la première page ou
        /// sur la deuxième, vide. Ajouter `playing` après la page lance la
        /// file d'essai : le mini-lecteur paraît.
        case server, serverfail, serverfailmore, serverempty

        /// Les pages qui prennent l'écran entier, hors de la colonne.
        var isFullScreen: Bool {
            [.form, .player, .bare, .queue, .mini, .home, .homestart, .server, .serverfail, .serverfailmore, .serverempty]
                .contains(self)
        }

        /// La variante de l'écran serveur, pour ses quatre pages.
        var serverVariant: ServerGalleryPage.Variant? {
            switch self {
            case .server: .full
            case .serverfail: .failFirst
            case .serverfailmore: .failMore
            case .serverempty: .empty
            default: nil
            }
        }
    }

    /// La page demandée par l'argument qui suit `-SonicGallery`, ou toutes.
    static var requestedPages: [Page] {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: launchArgument),
              arguments.indices.contains(index + 1),
              let page = Page(rawValue: arguments[index + 1])
        else { return Page.allCases.filter { !$0.isFullScreen || $0 == .form } }
        return [page]
    }

    static let launchArgument = "-SonicGallery"

    static var isRequested: Bool {
        ProcessInfo.processInfo.arguments.contains(launchArgument)
    }

    let pages: [Page]

    var body: some View {
        if pages == [.form] {
            // Un `Form` défile lui-même : pas dans la colonne des autres pages.
            FormSection().sonicTheme()
        } else if let page = pages.first, pages.count == 1, let variant = page.serverVariant {
            ServerGalleryPage(variant: variant, playing: ProcessInfo.processInfo.arguments.contains("playing"))
                .sonicTheme()
        } else if let page = pages.first, pages.count == 1, page == .home || page == .homestart {
            HomeGalleryPage(withHistory: page == .home).sonicTheme()
        } else if let page = pages.first, pages.count == 1, page.isFullScreen {
            PlayerPage(page: page, paused: ProcessInfo.processInfo.arguments.contains("paused"))
                .sonicTheme()
        } else {
            column
        }
    }

    private var column: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SonicSpacing.sectionGap) {
                ForEach(pages.filter { !$0.isFullScreen }, id: \.self) { page in
                    switch page {
                    case .palette: PaletteSection()
                    case .type: TypeSection()
                    case .controls: ControlsSection()
                    case .rows: RowsSection()
                    case .tiles: TilesSection()
                    case .images: ImagesSection()
                    case .form, .player, .bare, .queue, .mini, .home, .homestart,
                         .server, .serverfail, .serverfailmore, .serverempty: EmptyView()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SonicSpacing.gutter)
            .padding(.vertical, SonicSpacing.gutter)
        }
        .sonicPage()
        .sonicTheme()
    }
}

// MARK: - Formulaire

/// Les contrôles natifs d'un `Form` sur une page de Sonic — ceux de l'écran
/// Serveur : une valeur, un bouton, un bouton désactivé, un bouton
/// destructif. Ils doivent garder l'accent et le rouge du système.
private struct FormSection: View {

    var body: some View {
        NavigationStack {
            Form {
                Section("Compte") {
                    LabeledContent("Serveur", value: "music.exemple.com")
                    LabeledContent("Utilisateur", value: "nayeon")
                }
                Section {
                    Button("Se connecter") {}
                    Button("Connexion impossible") {}.disabled(true)
                    Button("Se déconnecter", role: .destructive) {}
                } footer: {
                    Text("La connexion s'ouvre dans le navigateur.")
                }
            }
            .sonicFormPage()
            .navigationTitle("Formulaire")
        }
    }
}

// MARK: - Jetons

private struct PaletteSection: View {

    @Environment(\.colorScheme) private var colorScheme

    private let tokens: [SonicToken] = [
        .canvas, .raised, .surface, .floating, .ink, .ink2, .ink3, .accent, .onAccent, .hairline, .atmosphere,
    ]

    var body: some View {
        let palette = SonicPalette.of(dark: colorScheme == .dark)
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Jetons · \(colorScheme == .dark ? "sombre" : "clair")")
            ForEach(tokens, id: \.self) { token in
                HStack(spacing: 12) {
                    RoundedRectangle(cornerRadius: SonicRadius.thumbnail)
                        .fill(Color.sonic(token))
                        .overlay {
                            RoundedRectangle(cornerRadius: SonicRadius.thumbnail)
                                .stroke(Color.sonicInk3.opacity(0.4), lineWidth: 0.5)
                        }
                        .frame(width: 44, height: 32)
                    Text(String(describing: token))
                        .sonicFont(.trackTitle)
                    Spacer()
                    Text(String(format: "#%06X", palette[token].hex))
                        .sonicFont(.smallMeta)
                        .foregroundStyle(.secondary)
                    Text(contrast(of: token, in: palette))
                        .sonicFont(.smallMeta)
                        .foregroundStyle(.tertiary)
                        .frame(width: 64, alignment: .trailing)
                }
            }
        }
    }

    /// Le contraste du jeton sur la page, mesuré avec le code de l'app.
    private func contrast(of token: SonicToken, in palette: SonicPalette) -> String {
        let color = palette[token].over(palette.canvas)
        return String(format: "%.1f:1", SonicRGB.contrast(color, palette.canvas))
    }
}

// MARK: - Texte

private struct TypeSection: View {

    /// Un appui sur le W arrête sa respiration, puis la relance.
    @State private var breathes = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bonsoir.")
                    .sonicFont(.greeting)
                WaveMark()
                HStack(spacing: 16) {
                    WaveFlowSymbol(size: 16)
                    Button { breathes.toggle() } label: {
                        WaveFlowSymbol(size: 64, breathes: breathes)
                    }
                    .accessibilityLabel("Respiration du symbole")
                    WaveFlowLogo()
                }
                Text("12 albums · 148 titres")
                    .sonicFont(.body)
                    .foregroundStyle(.tertiary)
            }
            Text("Bibliothèque").sonicFont(.screenTitle)
            Text("Blissful Dreams").sonicFont(.feature)
            Text("Ajouts récents").sonicFont(.section)
            Text("Rent a Van — titre de piste").sonicFont(.trackTitle)
            Text("Titre du mini-lecteur").sonicFont(.compactTitle)
            Text("Tom Doolie · seconde ligne").sonicFont(.body).foregroundStyle(.secondary)
            Text("1:07 · 11:11 · 148 titres").sonicFont(.smallMeta).foregroundStyle(.tertiary)
            Text("En lecture").sonicFont(.label).foregroundStyle(.secondary)
            CounterComparison()
        }
    }
}

/// Les chiffres de DM Sans, côte à côte : `.monospacedDigit()` à gauche, qui
/// ne fait rien sur cette police, [SonicCounter] à droite. Alignées à droite,
/// les durées de gauche se décalent ; celles de droite tombent chiffre sous
/// chiffre.
private struct CounterComparison: View {

    private let samples = ["1:11", "0:00", "\u{2212}11:11", "\u{2212}48:08"]

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .trailing, spacing: 2) {
                Text("monospacedDigit").sonicFont(.label).foregroundStyle(.secondary)
                ForEach(samples, id: \.self) { sample in
                    Text(sample).sonicFont(.smallMeta).monospacedDigit()
                }
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text("SonicCounter").sonicFont(.label).foregroundStyle(.secondary)
                ForEach(samples, id: \.self) { sample in
                    SonicCounter(sample)
                }
            }
        }
        .foregroundStyle(.tertiary)
    }
}

// MARK: - Commandes

private struct ControlsSection: View {

    @State private var playing = true
    @State private var position: TimeInterval = 83
    @State private var shuffle = true
    @State private var repeatOn = false
    @State private var lyrics = true
    @State private var category = LibraryCategory.albums

    private let duration: TimeInterval = 245

    @ViewBuilder private var pills: some View {
        PrimaryPill(title: "Lire", systemImage: "play.fill") {}
        SonicPill(title: "Aléatoire", systemImage: "shuffle") {}
        SonicPill(title: "Paroles", isSelected: lyrics) { lyrics.toggle() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionTitle("Le sillage")
            Sillage(position: position, duration: duration, isPlaying: playing) { position = $0 }
            Sillage(position: 0, duration: 0, isPlaying: false) { _ in }
            CompactSillage(progress: position / duration)

            HStack {
                ToggleIcon(systemImage: "shuffle", label: "Lecture aléatoire", isOn: shuffle) { shuffle.toggle() }
                Spacer()
                PlayButton(isPlaying: playing) { playing.toggle() }
                Spacer()
                ToggleIcon(systemImage: "repeat", label: "Répétition", isOn: repeatOn) { repeatOn.toggle() }
            }

            HStack(spacing: 20) {
                PlayButton(isPlaying: false, isBuffering: true, size: 56) {}
                PlayButton(isPlaying: true, size: 40) {}
                Spacer()
            }

            // En rangée quand elle tient, en colonne aux grandes tailles.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { pills }
                VStack(alignment: .leading, spacing: 8) { pills }
            }

            // Le sélecteur de la bibliothèque, jusqu'aux bords de l'écran :
            // il déborde la gouttière de la galerie pour défiler comme sur la
            // page.
            CategorySelector(items: LibraryCategory.allCases, selection: $category, label: \.label)
                .padding(.horizontal, -SonicSpacing.gutter)
        }
        // Les tics de position du lecteur, deux par seconde : ce que le
        // sillage reçoit dans l'app.
        .task(id: playing) {
            while playing, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                if playing { position = min(position + 0.5, duration) }
            }
        }
    }
}

// MARK: - Lignes

private struct RowsSection: View {

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title: "Titres") {
                SonicPill(title: "Tout voir") {}
            }
            TrackRow(
                title: "Rent a Van",
                subtitle: "Tom Doolie",
                duration: 201,
                isCurrent: true,
                artwork: (nil, "Rent a Van"),
            )
            TrackRow(
                title: "Into You",
                subtitle: "Tom Doolie",
                duration: 245,
                artwork: (nil, "Into You"),
                action: {},
            ) {
                Button("Ajouter à une playlist", systemImage: "text.badge.plus") {}
                Button("Voir l'album", systemImage: "square.stack") {}
            }
            TrackRow(
                title: "Un titre bien trop long pour tenir sur une seule ligne de la liste",
                subtitle: "Un crédit d'artiste lui aussi beaucoup trop long, feat. quelqu'un",
                duration: 3725,
                artwork: (nil, "long"),
            )
            TrackRow(title: "Sans pochette répétée", subtitle: nil, duration: 64)
            CollectionRow(
                picture: .portrait(name: "Lenny Loops", nil),
                title: "Lenny Loops",
                subtitle: "2 albums · 9 titres",
            ) {}
            CollectionRow(
                picture: .artwork(nil, seed: "Pour la route"),
                title: "Pour la route",
                subtitle: "12 titres",
            ) {}

            HStack(spacing: 16) {
                ArtistPortrait(name: "Simon & Garfunkel")
                ArtistPortrait(name: "NAYEON")
                ArtistPortrait(name: "Artiste inconnu")
                ArtistPortrait(name: "Lenny Loops", size: 96)
            }
            .padding(.top, SonicSpacing.inSection)

            EmptyState(
                title: "Aucune musique",
                detail: "Importe des fichiers, ou dépose-les dans Fichiers.",
            ) {
                PrimaryPill(title: "Importer des fichiers", systemImage: "square.and.arrow.down") {}
            }
        }
    }
}

// MARK: - Tuiles

private struct TilesSection: View {

    private let albums = [
        ("Doughnut", "TWICE"),
        ("Blissful Dreams", "Lenny Loops, 96 Zeus"),
        ("Rehab", "Tom Doolie"),
        ("Mavericks", "Tom Doolie"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: SonicSpacing.inSection) {
            SectionTitle("Pochettes de secours")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 20) {
                ForEach(albums, id: \.0) { album in
                    AlbumTile(title: album.0, subtitle: album.1, seed: album.0)
                }
            }
            HStack(spacing: 12) {
                FallbackArtwork(seed: "Rent a Van")
                    .frame(width: 96, height: 96)
                    .clipShape(.rect(cornerRadius: SonicRadius.cover))
                Artwork(url: nil, seed: "Into You", cornerRadius: SonicRadius.thumbnail)
                    .frame(width: 44, height: 44)
            }
        }
    }
}

// MARK: - Images réelles

/// Les pochettes quand l'image existe : le chemin d'`AsyncImage`, que les
/// pochettes de secours ne montrent jamais. Deux images **non carrées** —
/// une vraie pochette l'est rarement tout à fait —, pour voir que chaque
/// composant la rogne à son cadre au lieu de déborder.
///
/// Les images sont dessinées au lancement dans le dossier temporaire : aucun
/// binaire dans le dépôt, et ce qu'elles montrent se lit ici. Leurs bords
/// sont à l'encre et leur milieu à l'accent : une pochette bien rognée ne
/// montre que l'accent et le disque, une qui déborde laisse paraître l'encre
/// hors de son cadre.
private struct ImagesSection: View {

    @State private var landscape: URL?
    @State private var portrait: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: SonicSpacing.inSection) {
            SectionTitle("Images réelles · paysage, portrait")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)], spacing: 20) {
                AlbumTile(title: "Paysage", subtitle: "2:1", artworkURL: landscape, seed: "Paysage")
                AlbumTile(title: "Portrait", subtitle: "1:2", artworkURL: portrait, seed: "Portrait")
            }
            HStack(spacing: 16) {
                Artwork(url: landscape, seed: "Paysage")
                    .frame(width: 44, height: 44)
                Artwork(url: portrait, seed: "Portrait")
                    .frame(width: 44, height: 44)
                ArtistPortrait(name: "Paysage", artworkURL: landscape)
                ArtistPortrait(name: "Portrait", artworkURL: portrait)
                ArtistPortrait(name: "Paysage", artworkURL: landscape, size: 96)
            }
        }
        .task {
            landscape = SampleCover.write(.landscape)
            portrait = SampleCover.write(.portrait)
        }
    }
}

// MARK: - Lecteur

/// Le lecteur et le mini-lecteur sur une file d'essai, jouée par le
/// `PlaybackController` de l'app : un second lecteur ferait deux `AVPlayer`
/// et deux jeux de cibles `MPRemoteCommandCenter`. La galerie ne lit pas la
/// bibliothèque.
///
/// Les morceaux pointent sur `Documents/01.m4a`… : quand des fichiers y sont
/// déposés, le lecteur les joue vraiment, et la position avance ; sinon
/// `AVPlayer` ne charge rien, et l'écran se montre à l'arrêt. Les pochettes
/// sont dessinées au lancement, comme celles de la page `images`.
private struct PlayerPage: View {

    let page: SonicGallery.Page
    let paused: Bool

    @Environment(PlaybackController.self) private var player
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(LyricsFeed.self) private var lyrics
    @State private var showsQueue = false
    @State private var showsPlayer = false

    var body: some View {
        Group {
            if page == .mini {
                TabView {
                    Tab("Titres", systemImage: "music.note") {
                        NavigationStack {
                            List(player.queue) { song in
                                TrackRow(title: song.title, subtitle: song.displayArtist, duration: song.duration)
                                    .sonicRow()
                            }
                            .listStyle(.plain)
                            .navigationTitle("Titres")
                            .sonicPage()
                        }
                        // Comme dans `RootView` : dans l'onglet, au-dessus du
                        // mini-lecteur.
                        .bookmarkNotices()
                    }
                    Tab("Recherche", systemImage: "magnifyingglass", role: .search) { Color.sonicCanvas }
                }
                // Comme dans `RootView` : un appui ouvre le lecteur.
                .tabViewBottomAccessory { MiniPlayer { showsPlayer = true } }
                .fullScreenCover(isPresented: $showsPlayer) { NowPlayingScreen() }
            } else {
                NowPlayingScreen()
                    .sheet(isPresented: $showsQueue) { QueueSheet() }
            }
        }
        .announcesBookmarkNotices()
        // Comme `RootView` : les morceaux du serveur d'essai (`resume`,
        // `lyricsfail`) sont ceux du compte ouvert.
        .environment(\.catalogAccount, ServerGalleryPage.account)
        .task {
            // `resume` ne change que la file : `queue` et `paused` valent
            // aussi pour elle.
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("resume") {
                await ServerGalleryPage.playResumableMix(on: player, with: personalData)
            } else if arguments.contains("lyricsfail") {
                await ServerGalleryPage.playServerAlbum(on: player)
            } else {
                player.play(GallerySamples.songs(), startIndex: GalleryLyrics.startIndex(page: page, arguments: arguments))
            }
            if GalleryLyrics.isRequested(in: arguments), !lyrics.isShown { lyrics.toggle() }
            if arguments.contains("sleep") { player.sleepTimer.start(minutes: 15) }
            if page == .queue {
                // La file a quelque chose avant et après le morceau en cours ;
                // avec des paroles, le morceau choisi pour elles reste en cours.
                if !GalleryLyrics.isRequested(in: arguments) { player.skipNext() }
                showsQueue = true
            }
            if paused {
                // Le temps que `AVPlayer` passe en lecture — la bascule lit
                // son état réel —, cinq secondes au plus.
                for _ in 0..<50 where !player.isPlaying {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                if player.isPlaying { player.togglePlayPause() }
            }
        }
    }
}

/// Les paroles de la file d'essai, lues par leur nom de fichier plutôt que
/// dans le fichier : `01.m4a` en a de synchronisées, une ligne toutes les
/// quatre secondes, `02.m4a` de simples, les autres aucune. Un fichier
/// déposé dans `Documents` sous l'un de ces noms joue, et ses paroles
/// suivent la lecture ; ses propres tags ne sont pas lus.
enum GalleryLyrics {

    static func read(_ url: URL) async -> Lyrics? {
        switch url.lastPathComponent {
        case "01.m4a": .synced(synced)
        case "02.m4a": .plain(plain)
        default: nil
        }
    }

    /// Les mots de lancement qui montrent les paroles.
    static func isRequested(in arguments: [String]) -> Bool {
        arguments.contains { ["lyrics", "lyricsplain", "lyricsnone", "lyricsfail"].contains($0) }
    }

    /// Le morceau de départ : celui dont les paroles sont demandées, sinon
    /// celui de la page.
    static func startIndex(page: SonicGallery.Page, arguments: [String]) -> Int {
        if arguments.contains("lyricsplain") { return 1 }
        if arguments.contains("lyricsnone") { return 4 }
        if arguments.contains("lyrics") { return 0 }
        return page == .bare ? 3 : 0
    }

    private static let synced: [SyncedLine] = [
        "Sous la lampe qui vacille encore",
        "On a compté les heures à l'envers",
        "",
        "Le quai s'allonge au bout de la nuit",
        "Et la ville respire à mi-voix",
        "Une ligne assez longue pour passer à la ligne sur un téléphone, et voir comment elle s'agrandit",
        "On garde le silence entre nos mains",
        "Comme une lettre qu'on n'enverra pas",
        "",
        "Blissful dreams, blissful dreams",
        "Jusqu'à ce que le jour se lève",
        "Blissful dreams, blissful dreams",
        "Et nous trouve encore éveillés",
    ].enumerated().map { SyncedLine(start: $0.offset * 4_000, text: $0.element) }

    private static let plain = [
        "Rent a van, roule jusqu'à la mer",
        "Les fenêtres ouvertes sur l'hiver",
        "",
        "Pas de carte, pas d'heure d'arrivée",
        "Juste la radio qui grésille",
        "Et le sel sur nos mains gercées",
    ]
}

/// La file d'essai du lecteur, partagée par ses pages et par celles de l'écran
/// serveur, où elle fait paraître le mini-lecteur.
enum GallerySamples {

    static func songs() -> [Song] {
        let documents = URL.documentsDirectory
        let violet = SampleCover.write(.player(hue: 0.78))
        let blue = SampleCover.write(.player(hue: 0.56))
        let orange = SampleCover.write(.player(hue: 0.05))
        let rows: [(String, String, String, TimeInterval, URL?)] = [
            ("Blissful Dreams", "Tom Doolie", "Nocturnes", 214, violet),
            ("Rent a Van", "Tom Doolie", "Nocturnes", 187, violet),
            ("Une très longue chanson dont le titre ne tient pas sur deux lignes à l'écran",
             "Les Voisins du Dessus feat. Quelqu'un", "Albums aux titres interminables", 3723, orange),
            ("Sans pochette", "Inconnu au bataillon", "Démos", 131, nil),
            ("Into You", "Mara", "Bleu profond", 251, blue),
            ("Wonderful Day", "Mara", "Bleu profond", 199, blue),
        ]
        return rows.enumerated().map { index, row in
            Song(
                id: String(format: "%02d.m4a", index + 1),
                url: documents.appending(path: String(format: "%02d.m4a", index + 1)),
                title: row.0,
                artist: row.1,
                artistId: "artist:\(row.1)",
                album: row.2,
                albumId: "album:\(row.2)",
                collectionArtist: row.1,
                duration: row.3,
                artworkURL: row.4,
                addedAt: nil,
            )
        }
    }
}

// MARK: - Accueil

/// L'accueil sur une bibliothèque fixe, composé par les vraies règles
/// (`HomeContent.compose`) : sept albums datés, un historique et la
/// suggestion du jour qu'en tire `DailySuggestion`. Rien n'est lu ni écrit
/// sur l'appareil, et aucun geste ne joue : les actions ne font rien.
private struct HomeGalleryPage: View {

    /// Composée une fois, à la construction : la page n'a rien à attendre.
    @State private var content: HomeContent

    init(withHistory: Bool) {
        _content = State(initialValue: Self.content(withHistory: withHistory))
    }

    var body: some View {
        NavigationStack {
            HomePage(content: content, actions: HomeActions())
        }
    }

    private static func content(withHistory: Bool) -> HomeContent {
        let library = library()
        // La première écoute est la reprise ; les suivantes remplissent
        // « Écoutés récemment ».
        let history = withHistory
            ? ["01", "05", "07", "03"].map { "\($0).m4a" }.enumerated().map { index, id in
                PlayHistoryEntry(songID: id, lastPlayedAt: Date(timeIntervalSinceNow: -Double(index + 1) * 3600), playCount: 2)
            }
            : []
        let drawn = DailySuggestion.draw(DailyDraw(day: 0), library: library, history: history, now: Date())
        return HomeContent.compose(
            library: library,
            history: history,
            historyIsLoading: false,
            nowPlaying: nil,
            band: drawn.suggestion.map { SuggestionBand($0, day: 0, presses: 0, timeZone: .current) },
            playlists: .list(count: 3),
        )
    }

    private static func library() -> Library {
        let covers = [0.78, 0.56, 0.05, 0.32, 0.92].map { SampleCover.write(.player(hue: $0)) }
        let rows: [(String, String, String, URL?)] = [
            ("Blissful Dreams", "Tom Doolie", "Nocturnes", covers[0]),
            ("Rent a Van", "Tom Doolie", "Nocturnes", covers[0]),
            ("Into You", "Mara", "Bleu profond", covers[1]),
            ("Wonderful Day", "Mara", "Bleu profond", covers[1]),
            ("Une très longue chanson dont le titre ne tient pas sur deux lignes à l'écran",
             "Les Voisins du Dessus", "Albums aux titres interminables", covers[2]),
            ("Sans pochette", "Inconnu au bataillon", "Démos", nil),
            ("Feu de camp", "Lenny Loops", "Été indien", covers[3]),
            ("Marée basse", "Lenny Loops", "Été indien", covers[3]),
            ("Nocturne", "96 Zeus", "Lune rousse", covers[4]),
        ]
        let songs = rows.enumerated().map { index, row in
            Song(
                id: String(format: "%02d.m4a", index + 1),
                url: URL.documentsDirectory.appending(path: String(format: "%02d.m4a", index + 1)),
                title: row.0,
                artist: row.1,
                artistId: "artist:\(row.1)",
                album: row.2,
                albumId: "album:\(row.2)",
                collectionArtist: row.1,
                duration: 200,
                artworkURL: row.3,
                // Un album de plus chaque jour, le dernier arrivé hier.
                addedAt: Date(timeIntervalSinceNow: -Double(rows.count - index) * 86_400),
            )
        }
        return Library(isLoading: false, songs: songs)
    }
}

/// Une pochette d'essai, dessinée par `ImageRenderer` puis écrite en PNG.
private enum SampleCover {

    enum Shape {
        case landscape, portrait
        /// Une pochette carrée du lecteur : un dégradé d'une teinte et un
        /// disque clair.
        case player(hue: Double)

        var name: String {
            switch self {
            case .landscape: "landscape"
            case .portrait: "portrait"
            case .player(let hue): "player-\(Int(hue * 100))"
            }
        }
    }

    /// L'image écrite, ou `nil` si le rendu ou l'écriture échoue — la
    /// pochette de secours reste alors, comme pour une vraie pochette
    /// illisible.
    static func write(_ shape: Shape) -> URL? {
        let renderer: ImageRenderer<AnyView>
        switch shape {
        case .landscape: renderer = ImageRenderer(content: AnyView(cover(wide: true)))
        case .portrait: renderer = ImageRenderer(content: AnyView(cover(wide: false)))
        case .player(let hue): renderer = ImageRenderer(content: AnyView(square(hue: hue)))
        }
        renderer.scale = 2
        guard let data = renderer.uiImage?.pngData() else { return nil }
        let url = URL.temporaryDirectory.appending(path: "sonic-gallery-\(shape.name).png")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func square(hue: Double) -> some View {
        LinearGradient(
            colors: [Color(hue: hue, saturation: 0.7, brightness: 0.85), Color(hue: hue + 0.06, saturation: 0.8, brightness: 0.55)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing,
        )
        .frame(width: 300, height: 300)
        .overlay { Circle().fill(.white.opacity(0.85)).frame(width: 120, height: 120) }
    }

    /// Le grand côté en trois bandes : encre, accent, encre — dans les
    /// proportions qu'un rognage au centre retire tout juste.
    private static func cover(wide: Bool) -> some View {
        let edge = wide ? CGSize(width: 60, height: 120) : CGSize(width: 120, height: 60)
        let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            Color.sonicInk.frame(width: edge.width, height: edge.height)
            Color.sonicAccent.frame(width: 120, height: 120)
            Color.sonicInk.frame(width: edge.width, height: edge.height)
        }
        .overlay { Circle().fill(Color.sonicOnAccent).frame(width: 48, height: 48) }
    }
}
#endif
