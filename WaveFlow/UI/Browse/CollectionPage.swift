import SwiftUI

/// La page d'un album, d'un artiste ou d'une playlist de Sonic Editorial
/// (spec Android, « Album ») : la pochette sur sa nappe, le nom en titre
/// d'écran, la seconde ligne (l'artiste d'un album), « Album · 9 titres ·
/// 42 min », **Lire** et **Aléatoire**, puis les pistes ([rows]).
///
/// En défilant, la pochette recule et pâlit avec le geste, vers son bord bas
/// pour ne pas mordre sur le titre ; le nom entre dans la barre sur la fin du
/// repli. La barre reste celle d'iOS — son verre, son retour, son geste de
/// bord : la page n'en dessine pas. Sous « Réduire les animations », la
/// pochette défile simplement ; le nom de la barre, un fondu, suit toujours.
///
/// Une `List` plutôt qu'un `ScrollView` : la page d'une playlist réordonne et
/// retire ses pistes (`onMove`, `onDelete`, balayage), ce que seule une liste
/// sait faire, et les trois pages gardent ainsi la même surface.
struct CollectionPage<Rows: View>: View {

    let kind: CollectionKind
    let title: String
    /// La ligne sous le nom : l'artiste d'un album ; rien ailleurs.
    var subtitle: String?
    let artworkURL: URL?
    /// La graine de la pochette de secours : le nom de l'album, comme la tuile.
    let seed: String
    /// « Album · 9 titres · 42 min ».
    let meta: String?
    /// Les pistes, dans l'ordre affiché : la file que lancent Lire et
    /// Aléatoire. Vide pour une page du serveur, qui donne ses actions
    /// ([remotePlay]).
    let queue: [Song]
    /// Lire et Aléatoire d'une page du serveur, dont les pistes ne sont pas
    /// des `Song`. `nil` : ni l'un ni l'autre ne paraît.
    let remotePlay: (play: () -> Void, shuffle: () -> Void)?
    /// Les lignes sous l'en-tête, avec la gouttière de la page.
    @ViewBuilder var rows: (_ gutter: CGFloat) -> Rows

    @Environment(PlaybackController.self) private var player

    @State private var scroll = ScrollCollapse()
    @State private var size = CGSize.zero
    /// La largeur du contenu, marges de sécurité latérales retirées : celle
    /// de la gouttière et de la pochette. La nappe, elle, prend toute la vue.
    @State private var contentWidth = 0.0
    @State private var safeTop = 0.0

    /// Une page de l'appareil : sa ligne se compte sur ses pistes, que Lire
    /// et Aléatoire lancent.
    init(
        kind: CollectionKind,
        title: String,
        subtitle: String? = nil,
        artworkURL: URL?,
        seed: String,
        songs: [Song],
        @ViewBuilder rows: @escaping (_ gutter: CGFloat) -> Rows,
    ) {
        self.init(
            kind: kind,
            title: title,
            subtitle: subtitle,
            artworkURL: artworkURL,
            seed: seed,
            meta: collectionMetaLine(kind, songs: songs),
            queue: songs,
            rows: rows,
        )
    }

    /// Une page du serveur — album ou artiste (RFC-003 : ses pistes ne sont
    /// pas des `Song`) : sa ligne lui est donnée, et Lire et Aléatoire
    /// lancent ce qu'elle dit. Sans eux — la page d'un artiste, dont le
    /// serveur rend les albums et non les pistes —, ni l'un ni l'autre ne
    /// paraît plutôt que de mentir.
    init(
        kind: CollectionKind,
        title: String,
        subtitle: String? = nil,
        artworkURL: URL?,
        seed: String,
        meta: String?,
        play: (play: () -> Void, shuffle: () -> Void)? = nil,
        @ViewBuilder rows: @escaping (_ gutter: CGFloat) -> Rows,
    ) {
        self.init(
            kind: kind,
            title: title,
            subtitle: subtitle,
            artworkURL: artworkURL,
            seed: seed,
            meta: meta,
            queue: [],
            remotePlay: play,
            rows: rows,
        )
    }

    private init(
        kind: CollectionKind,
        title: String,
        subtitle: String?,
        artworkURL: URL?,
        seed: String,
        meta: String?,
        queue: [Song],
        remotePlay: (play: () -> Void, shuffle: () -> Void)? = nil,
        rows: @escaping (_ gutter: CGFloat) -> Rows,
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.seed = seed
        self.meta = meta
        self.queue = queue
        self.remotePlay = remotePlay
        self.rows = rows
    }

    var body: some View {
        let gutter = SonicSpacing.gutter(forWidth: contentWidth)
        let side = CollectionCollapse.coverSide(width: contentWidth, height: size.height)

        List {
            CollectionHeader(
                kind: kind,
                title: title,
                subtitle: subtitle,
                meta: meta,
                artworkURL: artworkURL,
                seed: seed,
                side: side,
                scroll: scroll,
                onPlay: remotePlay?.play ?? (queue.isEmpty ? nil : { player.playFirst(queue) }),
                onShuffle: remotePlay?.shuffle ?? (queue.isEmpty ? nil : { player.playShuffled(queue) }),
            )
            .padding(.horizontal, gutter)
            .sonicListBlock()

            rows(gutter)
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 1)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onGeometryChange(for: Double.self) { $0.contentWidth } action: { contentWidth = $0 }
        .onGeometryChange(for: Double.self) { $0.safeAreaInsets.top } action: { safeTop = $0 }
        .trackCollapse(scroll, over: side)
        // Sous la liste, par-dessus la toile que `sonicPage()` pose ensuite
        // derrière elle : la nappe déborde ainsi sous la barre, jusqu'en haut
        // de l'écran, au lieu de s'arrêter net au bord de la première ligne.
        .background(alignment: .top) {
            CollectionNappe(
                artworkURL: artworkURL,
                scroll: scroll,
                centerY: safeTop + CollectionHeader.topPadding + side / 2,
                width: size.width,
            )
                .ignoresSafeArea()
        }
        .sonicPage()
        .collapsingBarTitle(title, scroll: scroll)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Ce que dit une page qui n'a pas de quoi composer sa liste : la
/// bibliothèque se lit encore, n'a pas pu être lue, ou n'a plus ce que la
/// page montrait. Jamais une coquille vide, jamais un contenu inventé.
struct CollectionUnavailable: View {

    let title: String
    let detail: String
    var onRetry: (() -> Void)?

    var body: some View {
        ScrollView {
            EmptyState(title: title, detail: detail) {
                if let onRetry {
                    SonicPill(title: "Réessayer", action: onRetry)
                }
            }
            .padding(.horizontal, SonicSpacing.gutter)
        }
        .sonicPage()
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension CollectionUnavailable {

    /// L'état d'une page qui lit la bibliothèque, quand elle n'a pas ce
    /// qu'elle cherche : `nil` si la bibliothèque est lue — la page est alors
    /// vraiment introuvable, ce que dit [missing].
    @ViewBuilder
    static func forLibrary(_ store: LibraryStore, missing: String) -> some View {
        let library = store.library
        if let message = library.errorMessage {
            CollectionUnavailable(title: "Bibliothèque illisible", detail: message, onRetry: { store.retry() })
        } else if library.isLoading && library.songs.isEmpty {
            // Une page ouverte pendant une relecture : elle n'est pas
            // introuvable, elle attend.
            CollectionUnavailable(title: "Lecture de la bibliothèque…", detail: "Un instant : WaveFlow lit tes fichiers.")
        } else {
            CollectionUnavailable(title: missing, detail: "Ces titres ne sont plus sur l'appareil.")
        }
    }
}

// MARK: - En-tête

/// L'en-tête d'une page de collection : la pochette, le nom, les lignes, Lire
/// et Aléatoire. Lire et Aléatoire ne paraissent que si la page a des pistes.
private struct CollectionHeader: View {

    let kind: CollectionKind
    let title: String
    let subtitle: String?
    let meta: String?
    let artworkURL: URL?
    let seed: String
    let side: CGFloat
    let scroll: ScrollCollapse
    let onPlay: (() -> Void)?
    let onShuffle: (() -> Void)?

    /// L'écart entre le haut de la liste et la pochette.
    static let topPadding = 12.0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CollapsingCover(kind: kind, title: title, artworkURL: artworkURL, seed: seed, side: side, scroll: scroll)
                .frame(maxWidth: .infinity)
                .padding(.top, Self.topPadding)

            // Sans nom (une playlist au nom blanc ne s'enregistre pas, mais
            // un tag peut l'être), pas d'en-tête vide annoncé par VoiceOver.
            if !title.isEmpty {
                Text(title)
                    .sonicFont(.screenTitle)
                    .foregroundStyle(Color.sonicInk)
                    .sonicLineLimit(3)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 14)
            }
            if let subtitle {
                Text(subtitle)
                    .sonicFont(.trackTitle)
                    .foregroundStyle(Color.sonicInk2)
                    .sonicLineLimit()
                    .padding(.top, 2)
            }
            if let meta {
                Text(meta)
                    .sonicFont(.smallMeta)
                    .foregroundStyle(Color.sonicInk3)
                    .padding(.top, 4)
            }
            if let onPlay, let onShuffle {
                // Côte à côte tant qu'elles tiennent ; l'une sous l'autre aux
                // tailles de texte d'accessibilité, plutôt que coupées.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { actions(onPlay, onShuffle) }
                    VStack(alignment: .leading, spacing: 8) { actions(onPlay, onShuffle) }
                }
                .padding(.top, 12)
            }
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func actions(_ onPlay: @escaping () -> Void, _ onShuffle: @escaping () -> Void) -> some View {
        PrimaryPill(title: "Lire", systemImage: "play.fill", action: onPlay)
            .fixedSize()
        SonicPill(title: "Aléatoire", systemImage: "shuffle", action: onShuffle)
            .fixedSize()
    }
}

/// La pochette de l'en-tête, qui recule et pâlit avec le repli.
///
/// Une vue à part pour que la lecture du repli n'invalide qu'elle : il change
/// à chaque point de défilement, et la page entière — ses pistes comprises —
/// serait sinon réévaluée à chaque image du geste.
private struct CollapsingCover: View {

    let kind: CollectionKind
    let title: String
    let artworkURL: URL?
    let seed: String
    let side: CGFloat
    let scroll: ScrollCollapse

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let progress = reduceMotion ? 0 : scroll.progress
        cover
            .scaleEffect(CollectionCollapse.coverScale(progress), anchor: .bottom)
            .opacity(CollectionCollapse.coverOpacity(progress))
    }

    @ViewBuilder
    private var cover: some View {
        switch kind {
        case .artist:
            // Un artiste est un disque, partout.
            ArtistPortrait(name: title, artworkURL: artworkURL, size: side)
        case .album, .playlist:
            Artwork(url: artworkURL, seed: seed, cornerRadius: SonicRadius.cover)
                .frame(width: side, height: side)
        }
    }
}

/// La nappe de la pochette : une lumière douce derrière l'en-tête, qui défile
/// avec lui (spec, « L'atmosphère de la pochette » : la page d'album, et nulle
/// part ailleurs dans le parcours).
///
/// Le ton de la pochette, par la recette du lecteur : `ArtworkAccent` en tire
/// la couleur d'ensemble, `Atmosphere` la ramène à une clarté fixée par
/// l'apparence — la lisibilité de la seconde encre au cœur de la nappe tient
/// donc ici aussi (`AtmosphereTests`, à la même opacité). Sans pochette, ou
/// quand elle ne se lit pas, le ton par défaut de Sonic (`atmosphere`).
/// Un dégradé peint, sans matériau : « Réduire la transparence » n'a rien à y
/// rendre opaque, rien ne passe derrière.
private struct CollectionNappe: View {

    let artworkURL: URL?
    let scroll: ScrollCollapse
    /// Le centre de la pochette au repos, depuis le haut de l'écran.
    let centerY: Double
    let width: Double

    @Environment(\.colorScheme) private var colorScheme
    /// La couleur lue et la pochette dont elle vient : la pochette d'une
    /// playlist est celle de son premier titre, et change quand on la
    /// réordonne — la couleur de l'ancienne ne doit pas teindre la nouvelle
    /// le temps de la lire.
    @State private var dominant: (url: URL?, color: SonicRGB?)?

    var body: some View {
        let radius = width * Self.radiusShare
        // Le cache d'abord, comme au lecteur : une pochette déjà lue (par le
        // lecteur, ou à une visite précédente de la page) donne sa nappe dès
        // la première image, sans fondu depuis le ton par défaut.
        let accent = ArtworkAccent.cached(for: artworkURL)
            ?? dominant.flatMap { $0.url == artworkURL ? $0.color : nil }
        let pool = Color(uiColor: Atmosphere.pool(dominant: accent, dark: colorScheme == .dark).uiColor)
        RadialGradient(
            colors: [pool.opacity(Self.coreOpacity), pool.opacity(0)],
            center: .center,
            startRadius: 0,
            endRadius: radius,
        )
        .frame(width: radius * 2, height: radius * 2)
        .position(x: width / 2, y: centerY - scroll.scrolled)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(.sonicLight, value: accent)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: artworkURL) {
            let color = await ArtworkAccent.dominant(for: artworkURL)
            // L'extraction détachée va au bout même quand la page change de
            // pochette : sans cette garde, l'ancienne repeindrait la nappe.
            // Course non éprouvée par un test.
            guard !Task.isCancelled else { return }
            dominant = (artworkURL, color)
        }
    }

    /// Mêmes parts qu'Android : un rayon de 90 % de la largeur, et au cœur
    /// l'opacité du lecteur, celle dont `AtmosphereTests` éprouve la
    /// lisibilité.
    private static let radiusShare = 0.9
    private static let coreOpacity = Atmosphere.coreAlpha
}

// MARK: - Repli

/// Le défilement d'une page, lu par les seules vues qui en dépendent — la
/// pochette, la nappe, le nom de la barre.
///
/// Un objet observable plutôt qu'un `@State` de la page : écrit à chaque point
/// du geste, un `@State` réévaluerait la page et toutes ses lignes ; ici, seul
/// ce qui lit [scrolled] ou [progress] se redessine.
@Observable
final class ScrollCollapse {

    /// De combien la page a défilé depuis le haut, en points ; négatif dans le
    /// rebond.
    var scrolled = 0.0

    /// Sur combien de points le repli se fait — le côté de la pochette.
    var range = 0.0

    var progress: Double { CollectionCollapse.progress(scrolled: scrolled, range: range) }
}

extension View {

    /// Tient [scroll] à jour depuis le défilement de la liste ou de la vue
    /// qui défile qui porte ce modificateur.
    func trackCollapse(_ scroll: ScrollCollapse, over range: CGFloat) -> some View {
        onScrollGeometryChange(for: Double.self) { geometry in
            // Au repos, le décalage vaut moins la marge du haut (la barre) :
            // le défilement se compte à partir de là.
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, scrolled in
            scroll.scrolled = scrolled
        }
        .onChange(of: range, initial: true) { _, range in scroll.range = range }
    }

    /// Le nom de la page dans la barre de navigation native, qui n'y entre que
    /// sur la fin du repli : au repos, le titre d'écran de la page le dit
    /// déjà. Posé après `sonicPage()`, comme toute `.toolbar`.
    func collapsingBarTitle(_ title: String, scroll: ScrollCollapse) -> some View {
        toolbar {
            ToolbarItem(placement: .principal) {
                CollapsingBarTitle(title: title, scroll: scroll)
            }
        }
    }
}

/// Le nom dans la barre, en fondu avec le repli. Muet pour VoiceOver tant
/// qu'il ne se voit pas : le titre d'écran de la page se lit déjà.
private struct CollapsingBarTitle: View {

    let title: String
    let scroll: ScrollCollapse

    var body: some View {
        let opacity = CollectionCollapse.titleOpacity(scroll.progress)
        Text(title)
            .sonicFont(.compactTitle)
            .foregroundStyle(Color.sonicInk)
            .lineLimit(1)
            .opacity(opacity)
            .accessibilityHidden(opacity == 0)
            .accessibilityAddTraits(.isHeader)
    }
}
