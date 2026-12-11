import SwiftUI
import UIKit

/// Une page qu'on empile sur l'accueil, en plus des albums et des artistes
/// de `BrowseRoute`.
nonisolated enum HomeRoute: Hashable, Sendable {
    case settings
}

/// L'onglet Accueil de Sonic Editorial : dire tout de suite quoi écouter, même
/// avec trois albums (spec Android, « Accueil »).
///
/// De haut en bas, chaque bloc seulement s'il a de vraies données (c'est
/// `HomeContent.compose` qui en décide) :
/// - le salut, la seule ligne éditoriale de l'application, souligné de l'onde,
///   ce que contient l'appareil, et l'entrée des réglages ;
/// - le module de lecture : ce que tient le lecteur, ou la reprise, ou de quoi
///   commencer — jamais deux à la fois ;
/// - les étagères de la bibliothèque ;
/// - la suggestion du jour, sauf quand le module montre déjà son morceau ;
/// - les ajouts récents, puis les albums écoutés récemment.
///
/// La pile vit dans `RootView`, comme celles des autres onglets.
struct HomeScreen: View {

    @Binding var path: NavigationPath

    /// Ouvre une catégorie de la bibliothèque, depuis son étagère ou depuis
    /// *Tout voir* : `RootView` change d'onglet.
    let openCategory: (LibraryCategory) -> Void

    /// Ouvre le lecteur, depuis la carte du morceau chargé.
    let openPlayer: () -> Void

    var body: some View {
        BrowseStack(path: $path) {
            HomeFeed(openCategory: openCategory, openPlayer: openPlayer) {
                path.append(HomeRoute.settings)
            }
            .navigationDestination(for: HomeRoute.self) { route in
                switch route {
                case .settings: SettingsScreen()
                }
            }
        }
    }
}

/// L'accueil branché aux stores de l'application : il compose la page. Il
/// lit la suggestion du jour sans la nourrir — c'est `RootView` qui lui
/// passe la bibliothèque et l'historique, accueil à l'écran ou non.
private struct HomeFeed: View {

    let openCategory: (LibraryCategory) -> Void
    let openPlayer: () -> Void
    let openSettings: () -> Void

    @Environment(LibraryStore.self) private var store
    @Environment(PlayHistoryStore.self) private var history
    @Environment(DailySuggestionStore.self) private var suggestions
    @Environment(PlaylistStore.self) private var playlists
    @Environment(PlaybackController.self) private var player

    var body: some View {
        // Le corps ne lit du lecteur que le morceau courant : la position, qui
        // change deux fois par seconde, n'est lue que par la carte de lecture.
        let library = store.library
        HomePage(
            content: HomeContent.compose(
                library: library,
                history: history.entries,
                historyIsLoading: history.isLoading,
                nowPlaying: player.currentSong,
                band: suggestions.band,
                playlists: PlaylistListing(
                    isLoading: playlists.isLoading,
                    errorMessage: playlists.errorMessage,
                    count: playlists.playlists.count,
                ),
            ),
            actions: HomeActions(
                play: { song, queue in player.play(song, in: queue) },
                shuffle: { player.playShuffled(library.songs) },
                songsOfAlbum: { library.songsOfAlbum($0) },
                allSongs: { library.songs },
                anotherSuggestion: suggestions.showAnother,
                openCategory: openCategory,
                openPlayer: openPlayer,
                openSettings: openSettings,
                retry: store.retry,
            ),
        )
    }
}

/// Ce que l'accueil sait faire : tout passe par le lecteur, la bibliothèque et
/// les stores réels. Des closures plutôt que les stores : la galerie montre la
/// page avec des données fixes, sans eux.
struct HomeActions {
    var play: (Song, [Song]) -> Void = { _, _ in }
    var shuffle: () -> Void = {}
    var songsOfAlbum: (String) -> [Song] = { _ in [] }
    var allSongs: () -> [Song] = { [] }
    var anotherSuggestion: () -> Void = {}
    var openCategory: (LibraryCategory) -> Void = { _ in }
    var openPlayer: () -> Void = {}
    var openSettings: () -> Void = {}
    var retry: () -> Void = {}
}

// MARK: - La page

/// La page de l'accueil, dessinée d'un `HomeContent` déjà composé.
struct HomePage: View {

    let content: HomeContent
    let actions: HomeActions

    @Environment(\.requestImport) private var requestImport
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var scroll = ScrollCollapse()
    @State private var width = 0.0
    /// La hauteur du salut : « Accueil » n'entre dans la barre qu'une fois le
    /// salut passé dessous. Mesurée, parce qu'elle suit la taille du texte.
    @State private var greetingHeight = 120.0

    var body: some View {
        ScrollView {
            column
                .frame(maxWidth: HomeLayout.maxWidth)
                .frame(maxWidth: .infinity)
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { width = $0 }
        .trackCollapse(scroll, over: greetingHeight)
        .sonicPage()
        .collapsingBarTitle("Accueil", scroll: scroll)
        .navigationTitle("Accueil")
        .navigationBarTitleDisplayMode(.inline)
        .sourcePicker()
    }

    /// La largeur de la colonne : celle de l'écran, bornée sur un iPad.
    private var columnWidth: Double { min(width, HomeLayout.maxWidth) }

    private var gutter: CGFloat { SonicSpacing.gutter(forWidth: columnWidth) }

    /// La tuile des carrousels, élargie aux tailles d'accessibilité.
    private var tileWidth: Double {
        HomeLayout.tileWidth(
            forWidth: columnWidth,
            gutter: gutter,
            accessibilitySize: dynamicTypeSize.isAccessibilitySize,
        )
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: 0) {
            HomeGreetingView(summary: content.summary, openSettings: actions.openSettings)
                .padding(.horizontal, gutter)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { greetingHeight = $0 }

            switch content.status {
            case .loading:
                // Pas seulement le premier lancement : après un scan en échec,
                // la bibliothèque est vide, et « Réessayer » la relit de zéro
                // pendant que le lecteur joue encore — la carte reste (S26).
                module
                EmptyState(title: "Lecture de la bibliothèque…", detail: "Un instant : WaveFlow lit tes fichiers.")
                    .padding(.horizontal, gutter)

            case .failed(let message):
                module
                EmptyState(title: "Bibliothèque illisible", detail: message) {
                    SonicPill(title: "Réessayer", action: actions.retry)
                }
                .padding(.horizontal, gutter)

            case .empty:
                module
                // Comme la bibliothèque : dire *comment* ajouter de la musique,
                // rien n'entrant dans le dossier de l'app sans l'utilisateur.
                EmptyState(
                    title: "Aucune musique",
                    detail: "Importe des fichiers, ou dépose-les dans Fichiers → Sur mon iPhone → WaveFlow.",
                ) {
                    PrimaryPill(title: "Importer des fichiers", systemImage: "square.and.arrow.down") {
                        requestImport()
                    }
                }
                .padding(.horizontal, gutter)

            case .ready:
                module
                HomeShelves(shelves: content.shelves, gutter: gutter, open: actions.openCategory)
                if let suggestion = content.suggestion {
                    SuggestionOfTheDay(suggestion: suggestion) {
                        actions.play(suggestion.band.song, actions.allSongs())
                    } another: {
                        actions.anotherSuggestion()
                    }
                    .padding(.horizontal, gutter)
                    .padding(.bottom, SonicSpacing.inSection)
                }
                if !content.recentlyAdded.isEmpty {
                    AlbumCarousel(
                        title: "Ajouts récents",
                        albums: content.recentlyAdded,
                        gutter: gutter,
                        tileWidth: tileWidth,
                        seeAll: { actions.openCategory(.albums) },
                    )
                }
                if !content.recentlyPlayed.isEmpty {
                    AlbumCarousel(
                        title: "Écoutés récemment",
                        albums: content.recentlyPlayed,
                        gutter: gutter,
                        tileWidth: tileWidth,
                        seeAll: nil,
                    )
                }
            }
        }
        .padding(.bottom, SonicSpacing.sectionGap)
    }

    @ViewBuilder
    private var module: some View {
        switch content.module {
        case .nowPlaying(let song):
            NowPlayingCard(song: song, open: actions.openPlayer)
                .padding(.horizontal, gutter)
        case .resume(let resume):
            ResumeCard(resume: resume) {
                actions.play(resume.song, actions.songsOfAlbum(resume.song.albumId))
            }
            .padding(.horizontal, gutter)
        case .start:
            StartCard(shuffle: actions.shuffle)
                .padding(.horizontal, gutter)
        case nil:
            EmptyView()
        }
    }
}

// MARK: - Le salut

/// Le salut, en Playfair italique, souligné de l'onde, et ce que contient
/// l'appareil ; à sa droite, l'entrée des réglages.
///
/// Il change de lui-même au palier suivant : l'attente court jusqu'à la
/// prochaine heure où il change ([HomeGreeting.nextChange]), puis repart de la
/// nouvelle heure. Cette attente suit une horloge continue, pas l'heure
/// murale, et ne court pas tant que l'accueil est caché : l'heure se relit
/// donc aussi
/// - à chaque apparition — revenu d'un autre onglet après le palier, le salut
///   dirait sinon une seconde l'ancien mot, VoiceOver compris ;
/// - au retour au premier plan — laissée en arrière-plan la veille au soir,
///   l'application dirait sinon « Bonsoir » au matin ;
/// - à un changement d'heure significatif (fuseau, heure réglée à la main,
///   passage à l'heure d'été), que l'attente ne voit pas.
private struct HomeGreetingView: View {

    let summary: String?
    let openSettings: () -> Void

    @State private var now = Date()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(HomeGreeting.text(at: now, calendar: .autoupdatingCurrent) + ".")
                    .sonicFont(.greeting)
                    .foregroundStyle(Color.sonicInk)
                    .accessibilityAddTraits(.isHeader)
                WaveMark(width: 36)
                    .padding(.top, 6)
                if let summary {
                    Text(summary)
                        .sonicFont(.smallMeta)
                        .foregroundStyle(Color.sonicInk3)
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button(action: openSettings) {
                Image(systemName: "gearshape")
                    .font(.title3)
                    .foregroundStyle(Color.sonicInk2)
                    .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(PressScaleButtonStyle())
            .accessibilityLabel("Réglages")
            // L'icône, et non le bouton, s'aligne sur la gouttière.
            .padding(.trailing, -10)
        }
        .padding(.top, 20)
        .padding(.bottom, 16)
        .onAppear { now = Date() }
        .task(id: now) {
            let next = HomeGreeting.nextChange(after: now, calendar: .autoupdatingCurrent)
            try? await Task.sleep(for: .seconds(max(next.timeIntervalSinceNow, 1)))
            guard !Task.isCancelled else { return }
            now = Date()
        }
        .task {
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.significantTimeChangeNotification
            ) {
                now = Date()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
        }
    }
}

// MARK: - Le module de lecture

/// La couverture des cartes de lecture : 96 pt, 64 aux grandes tailles de
/// texte — le titre s'y coupait au milieu d'un mot (Android).
private struct CardCover: View {

    let url: URL?
    let seed: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let side: CGFloat = dynamicTypeSize >= .xxxLarge ? 64 : 96
        Artwork(url: url, seed: seed, cornerRadius: SonicRadius.tile)
            .frame(width: side, height: side)
            // Où est la pochette dans la carte : la nappe s'y centre
            // (`cardBackground`), quelle que soit la disposition.
            .anchorPreference(key: CardCoverAnchor.self, value: .bounds) { $0 }
    }
}

/// Le cadre de la pochette d'une carte, remonté jusqu'à son fond.
private struct CardCoverAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

private extension View {

    /// Le fond d'une carte de lecture, la nappe centrée sur sa pochette
    /// (`CardCover`) : en ligne comme empilée aux tailles d'accessibilité, où
    /// la pochette passe au-dessus du texte.
    ///
    /// Un modificateur plutôt qu'un `.background { CardBackground }` : une
    /// préférence ne remonte qu'aux ancêtres, et la vue d'un `.background`
    /// est une sœur du contenu — seule `backgroundPreferenceValue` lit le
    /// cadre de la pochette. La carte « En écoute » y passera après la
    /// fusion du lot qui la tient ; d'ici là, sans ancre, sa nappe garde le
    /// centrage d'une carte en ligne.
    func cardBackground(artworkURL: URL?) -> some View {
        backgroundPreferenceValue(CardCoverAnchor.self) { cover in
            CardBackground(artworkURL: artworkURL, cover: cover)
        }
    }
}

/// Le titre et la seconde ligne d'une carte, sous son surtitre.
private struct CardText: View {

    let kicker: String
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(kicker)
                .sonicFont(.label)
                .foregroundStyle(Color.sonicInk3)
            Text(title)
                .sonicFont(.section)
                .foregroundStyle(Color.sonicInk)
                .sonicLineLimit(2)
            Text(subtitle)
                .sonicFont(.body)
                .foregroundStyle(Color.sonicInk2)
                .sonicLineLimit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// **En écoute** : le morceau que tient le lecteur — en lecture, en pause ou
/// au bout de la file ([HomeListening]) —, et sa progression au pied de la
/// carte. Toute la carte ouvre le lecteur :
/// le mini-lecteur, juste en dessous, porte déjà lecture et pause.
///
/// Aux tailles d'accessibilité, le texte passe sous la pochette et le chevron
/// dans le coin, comme sur la carte « Reprendre » : entre la pochette et le
/// chevron, le surtitre se serait coupé au milieu d'un mot.
private struct NowPlayingCard: View {

    let song: Song
    let open: () -> Void

    @Environment(PlaybackController.self) private var player
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        let chevron = Image(systemName: "chevron.right")
            .foregroundStyle(Color.sonicInk3)
            .accessibilityHidden(true)
        Button(action: open) {
            VStack(spacing: 0) {
                layout {
                    CardCover(url: song.artworkURL, seed: song.artworkSeed)
                    CardText(
                        kicker: HomeListening.of(
                            isPlaying: player.isPlaying,
                            reachedEnd: player.reachedEnd,
                            upcomingCount: player.upcomingCount,
                            repeatMode: player.repeatMode,
                        ).label,
                        title: song.title,
                        subtitle: [song.displayArtist, song.album?.nonBlank].compactMap { $0 }.joined(separator: " · "),
                    )
                    if !stacked { chevron }
                }
                .overlay(alignment: .topTrailing) {
                    if stacked { chevron }
                }
                .padding(12)
                CompactSillage(progress: player.progress)
            }
            .background { CardBackground(artworkURL: song.artworkURL) }
            .clipShape(.rect(cornerRadius: SonicRadius.surface))
            .contentShape(.rect(cornerRadius: SonicRadius.surface))
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityElement(children: .combine)
        // Le sillage compact se tait : la position se dit ici, en toutes
        // lettres.
        .accessibilityValue(spokenProgress(position: player.position, duration: player.duration))
        .accessibilityHint("Ouvre le lecteur")
    }
}

/// **Reprendre** : rien n'étant chargé, la dernière écoute, relancée dans son
/// album par le disque ; le reste de la carte ouvre l'album.
///
/// Aux tailles d'accessibilité, le texte passe sous la pochette, et le disque
/// à sa hauteur, à droite : entre la pochette et le disque, il ne restait au
/// texte que le tiers de la carte, et « Reprendre » se coupait en
/// « REPREND / RE » (vu au simulateur).
private struct ResumeCard: View {

    let resume: Resume
    let play: () -> Void

    @Environment(\.openRoute) private var openRoute
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let song = resume.song
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(spacing: 16))
        let open = Button {
            if let album = resume.album { openRoute(.album(album.id)) }
        } label: {
            layout {
                CardCover(url: song.artworkURL, seed: song.artworkSeed)
                CardText(
                    kicker: "Reprendre",
                    title: song.title,
                    subtitle: [song.displayArtist, resume.album?.title].compactMap { $0 }.joined(separator: " · "),
                )
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(resume.album == nil)
        .accessibilityElement(children: .combine)
        .accessibilityHint(resume.album == nil ? "" : "Ouvre l'album")
        let disc = NamedPlayButton(label: "Reprendre \(song.title)", size: 48, action: play)

        Group {
            if stacked {
                // Le disque recouvre le coin vide à droite de la pochette ;
                // posé après la carte, il reste le second arrêt de VoiceOver.
                open.overlay(alignment: .topTrailing) { disc }
            } else {
                HStack(spacing: 8) {
                    open
                    disc
                }
            }
        }
        .padding(12)
        .cardBackground(artworkURL: song.artworkURL)
        .clipShape(.rect(cornerRadius: SonicRadius.surface))
    }
}

/// Ni morceau chargé ni historique : de quoi commencer, sur la page et non
/// sur une carte — jamais une écoute inventée.
private struct StartCard: View {

    let shuffle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ta musique est là.")
                    .sonicFont(.section)
                    .foregroundStyle(Color.sonicInk)
                Text("Lance tout au hasard, ou pars d'une étagère ci-dessous.")
                    .sonicFont(.body)
                    .foregroundStyle(Color.sonicInk2)
            }
            .accessibilityElement(children: .combine)
            PrimaryPill(title: "Au hasard", systemImage: "shuffle", action: shuffle)
                .padding(.top, SonicSpacing.inSection)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

/// Le disque de lecture tel que le lit VoiceOver : [label] nomme ce qu'il
/// lance (« Reprendre Nocturne », « Écouter Strange Fruit »). `PlayButton` ne
/// dit que « Lecture », et deux disques à l'écran — la reprise et la
/// suggestion — se confondraient. Son élément est remplacé par celui-ci.
private struct NamedPlayButton: View {

    let label: String
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        PlayButton(isPlaying: false, size: size, action: action)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

/// Le fond d'une carte de lecture : la surface, et la nappe de la pochette
/// qui naît derrière elle et s'éteint avant le disque.
///
/// La nappe suit la recette du lecteur : la couleur d'ensemble de la pochette
/// (`ArtworkAccent`), ramenée par `Atmosphere` à une clarté fixée par
/// l'apparence, à l'opacité dont `AtmosphereTests` éprouve la lisibilité.
/// Un dégradé peint, sans matériau : « Réduire la transparence » n'a rien à y
/// rendre opaque.
private struct CardBackground: View {

    let artworkURL: URL?
    /// Le cadre de la pochette, posé par `cardBackground` ; `nil` par un
    /// `.background` simple.
    var cover: Anchor<CGRect>? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var dominant: (url: URL?, color: SonicRGB?)?

    var body: some View {
        let accent = ArtworkAccent.cached(for: artworkURL)
            ?? dominant.flatMap { $0.url == artworkURL ? $0.color : nil }
        let pool = Color(uiColor: Atmosphere.pool(dominant: accent, dark: colorScheme == .dark).uiColor)
        Color.sonicSurface
            .overlay {
                GeometryReader { geometry in
                    // Centrée sur la pochette, sur les trois quarts de la
                    // largeur. Sans son cadre, la pochette est supposée en
                    // ligne : un carré de la hauteur de la carte, à son bord.
                    let size = geometry.size
                    let center = cover.map { geometry[$0] }.map {
                        UnitPoint(x: $0.midX / max(size.width, 1), y: $0.midY / max(size.height, 1))
                    } ?? UnitPoint(x: size.height / 2 / max(size.width, 1), y: 0.5)
                    RadialGradient(
                        colors: [pool.opacity(Atmosphere.coreAlpha), pool.opacity(0)],
                        center: center,
                        startRadius: 0,
                        endRadius: geometry.size.width * 0.75,
                    )
                }
            }
            .animation(.sonicLight, value: accent)
            .accessibilityHidden(true)
            .task(id: artworkURL) {
                let color = await ArtworkAccent.dominant(for: artworkURL)
                // Une carte qui change de morceau ne se laisse pas repeindre
                // par la pochette d'avant. Course non éprouvée par un test.
                guard !Task.isCancelled else { return }
                dominant = (artworkURL, color)
            }
    }
}

// MARK: - Les étagères

/// Les étagères : les catégories de la bibliothèque, chacune montrée par ce
/// qu'elle contient et comptée. Un appui ouvre la catégorie.
private struct HomeShelves: View {

    let shelves: [HomeShelf]
    let gutter: CGFloat
    let open: (LibraryCategory) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(shelves) { shelf in
                    ShelfButton(shelf: shelf) { open(shelf.category) }
                }
            }
            .padding(.horizontal, gutter)
            .padding(.vertical, 16)
        }
        .scrollIndicators(.hidden)
    }
}

private struct ShelfButton: View {

    let shelf: HomeShelf
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ShelfPreview(shelf: shelf)
                VStack(alignment: .leading, spacing: 0) {
                    Text(shelf.category.label)
                        .sonicFont(.trackTitle)
                        .foregroundStyle(Color.sonicInk)
                        .lineLimit(1)
                    if let count = shelf.count {
                        Text(count)
                            .sonicFont(.smallMeta)
                            .foregroundStyle(Color.sonicInk3)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 16)
            .padding(.vertical, 8)
            .frame(minHeight: SonicSpacing.rowHeight)
            .background(Color.sonicSurface, in: .rect(cornerRadius: SonicRadius.surface))
            .contentShape(.rect(cornerRadius: SonicRadius.surface))
        }
        .buttonStyle(PressScaleButtonStyle())
        // L'aperçu décore : l'étagère se lit par son nom et son compte.
        .accessibilityElement(children: .combine)
        .accessibilityHint("Ouvre la bibliothèque")
    }
}

/// Trois pochettes ou trois disques qui se chevauchent ; l'icône de la
/// catégorie quand il n'y a rien à montrer.
private struct ShelfPreview: View {

    let shelf: HomeShelf

    private static let thumb: CGFloat = 32
    private static let overlap: CGFloat = 14

    var body: some View {
        Group {
            if shelf.pictures.isEmpty {
                Image(systemName: Self.symbol(of: shelf.category))
                    .font(.footnote)
                    .foregroundStyle(Color.sonicInk2)
                    .frame(width: Self.thumb, height: Self.thumb)
                    .background(Color.sonicCanvas, in: .rect(cornerRadius: SonicRadius.thumbnail))
            } else {
                ZStack(alignment: .leading) {
                    ForEach(Array(shelf.pictures.enumerated()), id: \.offset) { index, picture in
                        picture.view(side: Self.thumb)
                            .offset(x: Self.overlap * CGFloat(index))
                    }
                }
                .frame(
                    width: Self.thumb + Self.overlap * CGFloat(shelf.pictures.count - 1),
                    height: Self.thumb,
                    alignment: .leading,
                )
            }
        }
        .accessibilityHidden(true)
    }

    private static func symbol(of category: LibraryCategory) -> String {
        switch category {
        case .albums: "square.stack"
        case .artists: "music.mic"
        case .songs: "music.note"
        case .playlists: "music.note.list"
        }
    }
}

private extension ShelfPicture {

    /// L'image, cernée de la surface : les images d'une étagère se
    /// chevauchent, et le liseré les détache l'une de l'autre.
    @ViewBuilder
    func view(side: CGFloat) -> some View {
        switch self {
        case .cover(let url, let seed):
            Artwork(url: url, seed: seed)
                .frame(width: side, height: side)
                .overlay {
                    RoundedRectangle(cornerRadius: SonicRadius.thumbnail)
                        .stroke(Color.sonicSurface, lineWidth: 1.5)
                }
        case .portrait(let name, let url):
            ArtistPortrait(name: name, artworkURL: url, size: side)
                .overlay { Circle().stroke(Color.sonicSurface, lineWidth: 1.5) }
        }
    }
}

// MARK: - Les carrousels

/// Une rangée d'albums qui défile : deux pochettes et le bord d'une troisième.
/// *Tout voir* ([seeAll]) ouvre l'onglet Albums de la bibliothèque.
private struct AlbumCarousel: View {

    let title: String
    let albums: [Album]
    let gutter: CGFloat
    let tileWidth: Double
    let seeAll: (() -> Void)?

    @Environment(\.openRoute) private var openRoute

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: title) {
                if let seeAll {
                    SonicPill(title: "Tout voir", action: seeAll)
                        .accessibilityHint("Ouvre tous les albums")
                }
            }
            .padding(.horizontal, gutter)

            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: HomeLayout.carouselSpacing) {
                    ForEach(albums) { album in
                        Button {
                            openRoute(.album(album.id))
                        } label: {
                            AlbumTile(
                                title: album.title,
                                subtitle: album.displayArtist,
                                artworkURL: album.artworkURL,
                                seed: album.title,
                            )
                            .frame(width: tileWidth)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, gutter)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.top, SonicSpacing.inSection)
        .padding(.bottom, SonicSpacing.inSection)
    }
}
