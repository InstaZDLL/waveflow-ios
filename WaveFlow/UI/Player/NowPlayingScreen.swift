import SwiftUI

/// Now Playing — l'écran qui définit WaveFlow : la pochette en grand, la
/// lumière qu'elle répand, le disque vert et le sillage. Tout le reste se tait.
///
/// La composition est celle d'Android (`NowPlayingScreen.kt`, spec Sonic
/// Editorial) : une barre légère, la pochette qui prend toute la hauteur
/// qui reste, le titre aligné à gauche, puis **le pont** — le sillage, les
/// commandes et la suite — posé sur l'écran même, au pied. La lumière de la
/// pochette ([Atmosphere]) n'est jamais l'accent : le disque de lecture reste
/// vert, quelle que soit la pochette.
///
/// L'écran honore l'apparence du système : la nappe est sombre en sombre et
/// pâle en clair, les encres sont celles de Sonic.
///
/// Pour un morceau du serveur du compte ouvert, le cœur à droite du titre, et
/// « Noter… » dans « Plus », à droite de la barre — les options de Now
/// Playing d'Android (D24, D25). Ailleurs — un fichier de l'appareil, un
/// morceau d'un autre compte, une file orpheline —, ni l'un ni l'autre.
/// « Plus » porte toujours la minuterie de veille ([SleepTimer]) : ses
/// durées, le temps restant et « Annuler la minuterie ». Une minuterie qui
/// court se dit aussi au pont, par la pastille « Veille », qui ouvre le même
/// menu.
///
/// Un appui sur la pochette la remplace par les paroles ([LyricsPane]), un
/// autre la ramène (P11) ; la pastille « Paroles » du pont fait de même. Les
/// paroles prennent toute la place de la pochette, sur la largeur de la
/// colonne ; en disposition compacte, où il n'y a pas de place pour elles,
/// la vignette reste, et rien ne se cherche ([LyricsFeed]).
///
/// Une piste longue du serveur reprise à son signet le dit sous la barre
/// (« Repris à 1:23:45 », avec « Depuis le début ») : l'avis se pose sur le
/// lecteur plutôt que sur l'écran qu'il recouvre, comme sur Android (D29,
/// `BookmarkNoticeBar`).
///
/// **Ce qui n'est pas affiché, faute d'exister sur iOS** : ni vitesse, ni
/// boucle A-B, ni les pastilles d'état qui les disent.
struct NowPlayingScreen: View {

    @Environment(PlaybackController.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    /// La couleur d'ensemble de la dernière pochette lue par l'écran. Elle
    /// tient la nappe pendant qu'une pochette encore jamais lue se charge :
    /// l'ancienne lumière passe à la nouvelle sans repasser par celle de Sonic.
    @State private var dominant: SonicRGB?

    /// La file peut se vider pendant que l'écran redescend : on garde le
    /// dernier morceau connu plutôt que de le faire disparaître d'un coup.
    @State private var lastSong: QueueTrack?

    @State private var showsQueue = false

    var body: some View {
        // La nappe se teint de la pochette du morceau en cours, celle du
        // serveur comprise (`TrackArtwork`).
        TrackArtwork(track: player.currentTrack) { artworkURL in
            screen(artworkURL: artworkURL)
        }
        .onChange(of: player.currentTrack, initial: true) { _, song in
            if let song {
                lastSong = song
            } else if lastSong != nil {
                // La file s'est vidée sous l'écran — celle d'un compte quitté
                // (`PlaybackController.clearQueue`) : il n'y a plus rien à
                // piloter, et ses commandes resteraient sans effet. Le dernier
                // morceau tient l'écran le temps qu'il redescende.
                dismiss()
            }
        }
        .sheet(isPresented: $showsQueue) {
            QueueSheet()
        }
        // Le geste d'échappement de VoiceOver (le Z à deux doigts) referme le
        // lecteur, comme le chevron.
        .accessibilityAction(.escape) { dismiss() }
        // La feuille « Noter… » du lecteur : celle de la pile du serveur reste
        // sous la couverture plein écran.
        .ratingSheetHost()
    }

    private func screen(artworkURL: URL?) -> some View {
        // Le cache d'abord : une pochette déjà lue donne sa nappe dès la
        // première image, sans fondu à chaque ouverture du lecteur. Le fondu
        // reste pour un vrai changement de morceau.
        let accent = ArtworkAccent.cached(for: artworkURL) ?? dominant
        let pool = Atmosphere.pool(dominant: accent, dark: colorScheme == .dark)
        return ZStack {
            AtmosphereBackground(pool: pool)

            if let song = player.currentTrack ?? lastSong {
                content(for: song, pool: pool)
            } else {
                ContentUnavailableView("Rien en lecture", systemImage: "music.note")
            }
        }
        .sonicPage()
        .task(id: artworkURL) {
            let color = await ArtworkAccent.dominant(for: artworkURL)
            // La tâche d'un morceau quitté est annulée, mais l'extraction
            // détachée va au bout : sans cette garde, une pochette lente à
            // lire repeindrait la nappe du morceau suivant. Course non
            // éprouvée par un test.
            guard !Task.isCancelled else { return }
            dominant = color
        }
    }

    private func content(for song: QueueTrack, pool: SonicRGB) -> some View {
        VStack(spacing: 0) {
            NowPlayingTopBar(song: song) { dismiss() }

            GeometryReader { geometry in
                NowPlayingBody(
                    song: song,
                    pool: pool,
                    height: geometry.size.height,
                    gutter: SonicSpacing.gutter(forWidth: geometry.size.width),
                    onCollapse: { dismiss() },
                    onOpenQueue: { showsQueue = true },
                )
            }
            // Les avis des signets se posent sur le lecteur, sous sa barre :
            // sur la pochette, jamais sur les commandes du pont.
            .bookmarkNotices(at: .top)
        }
    }
}

// MARK: - La lumière

/// La nappe de la pochette, peinte une fois par couleur : une ellipse centrée
/// sur la pochette, qui déborde vers le haut de l'écran et s'éteint avant les
/// commandes, puis le **lavis** — la même lumière, faible, qui descend jusqu'au
/// pont et s'éteint au pied. Pas de flou, pas de dérive.
///
/// Au changement de morceau, la nouvelle nappe se fond sur l'ancienne en
/// 900 ms : un fondu, gardé sous « Réduire les animations ». Sous « Réduire la
/// transparence », rien ne change : la nappe est peinte sur la toile opaque,
/// rien ne passe derrière elle.
private struct AtmosphereBackground: View {

    let pool: SonicRGB

    var body: some View {
        ZStack {
            Color.sonicCanvas
            AtmosphereLayer(pool: pool)
                .id(pool)
                .transition(.opacity)
        }
        .animation(.sonicLight, value: pool)
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct AtmosphereLayer: View {

    let pool: SonicRGB

    var body: some View {
        let color = Color(uiColor: pool.uiColor)
        Canvas { context, size in
            // La nappe : un dégradé radial, aplati en ellipse.
            let center = CGPoint(x: size.width / 2, y: size.height * Self.centerY)
            let radius = size.width * Self.radius
            var ellipse = context
            ellipse.translateBy(x: center.x, y: center.y)
            ellipse.scaleBy(x: 1, y: size.height * Self.height / radius)
            ellipse.fill(
                Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: color.opacity(Atmosphere.coreAlpha), location: 0),
                        .init(color: color.opacity(Atmosphere.coreAlpha * Self.coreFade), location: Self.core),
                        // Vers la même teinte transparente, pas vers `.clear` :
                        // un fondu vers le noir transparent griserait le bord.
                        .init(color: color.opacity(0), location: 1),
                    ]),
                    center: .zero,
                    startRadius: 0,
                    endRadius: radius,
                ),
            )

            // Le lavis : un seul dégradé vertical, sans bord.
            context.fill(
                Path(CGRect(origin: .zero, size: size)),
                with: .linearGradient(
                    Gradient(stops: [
                        .init(color: color.opacity(Self.washTop), location: 0),
                        .init(color: color.opacity(Self.washMiddle), location: Self.washMiddleAt),
                        .init(color: color.opacity(0), location: 1),
                    ]),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 0, y: size.height),
                ),
            )
        }
    }

    // Les mesures d'Android (`Atmosphere.kt`, `NowPlayingScreen.kt`).
    /// Le centre de la nappe, en part de la hauteur.
    static let centerY = 0.34
    /// Sa demi-largeur, en part de la largeur : elle déborde des bords…
    static let radius = 0.95
    /// … et sa demi-hauteur, en part de la hauteur.
    static let height = 0.42
    /// Où le cœur plein cède au dégradé.
    static let core = 0.35
    static let coreFade = 0.7
    /// Le lavis : faible en haut, éteint au pied.
    static let washTop = 0.16
    static let washMiddle = 0.10
    static let washMiddleAt = 0.62
}

// MARK: - La barre

/// Trois éléments : réduire, le contexte de lecture au centre — le symbole,
/// « EN LECTURE » et où l'on en est —, et « Plus » à droite : « Noter… »,
/// pour un morceau du serveur du compte ouvert, et la minuterie de veille.
private struct NowPlayingTopBar: View {

    @Environment(PlaybackController.self) private var player
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.openRating) private var openRating

    let song: QueueTrack
    let onCollapse: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onCollapse) {
                // L'icône s'arrête au dernier cran hors accessibilité : au-delà,
                // elle sortirait de sa cible de 44 pt et de la marge de l'écran,
                // et son pendant invisible, à droite, ne la centrerait plus.
                // Le grand aperçu du contenu prend le relais, comme sur les
                // barres du système.
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(Color.sonicInk2)
                    .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Réduire le lecteur")
            .accessibilityShowsLargeContentViewer {
                Label("Réduire le lecteur", systemImage: "chevron.down")
            }

            VStack(spacing: 2) {
                HStack(spacing: 6) {
                    // L'onde marque ce qui joue : l'accent en lecture, l'encre
                    // au repos. Elle ne bouge pas — rien ne redessine
                    // l'en-tête pendant l'écoute.
                    WaveMark(color: player.isPlaying ? .sonicAccent : .sonicInk3, width: 16)
                    Text(player.isPlaying ? "En lecture" : "En pause")
                        .sonicFont(.label)
                        .foregroundStyle(Color.sonicInk3)
                }
                Text(context)
                    .sonicFont(.compactTitle)
                    .foregroundStyle(Color.sonicInk)
                    .sonicLineLimit()
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            // Le temps restant de la minuterie, dans « Plus », suit l'horloge.
            SleepTimerClock { remaining in
                Menu {
                    if let marks = PersonalRules.marks(
                        ofPlaying: song,
                        queueLeftItsAccount: player.queueLeftItsAccount,
                        in: personalData.state,
                    ) {
                        Button("Noter…", systemImage: "star") {
                            openRating(RatingTarget(entity: marks.entity, title: song.title, account: marks.account))
                        }
                    }
                    Menu {
                        SleepTimerMenuContent(remaining: remaining)
                    } label: {
                        Label(SleepTimerText.title, systemImage: "moon.zzz")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.title3.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .foregroundStyle(Color.sonicInk2)
                        .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Plus d'options de lecture")
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 56)
    }

    /// Où l'on en est : « Piste 2 sur 7 » quand la file en compte plusieurs —
    /// le rang dans l'ordre de lecture, aléatoire compris —, sinon l'album, ou
    /// la source.
    private var context: String {
        if let position = player.currentPosition, player.queue.count > 1 {
            return "Piste \(formatCount(position)) sur \(formatCount(player.queue.count))"
        }
        // La source se nomme comme l'écran qui l'a lancée : « Serveur » pour
        // un morceau distant, que « Bibliothèque locale » donnerait à tort.
        return song.album?.nonBlank ?? (song.localSong == nil ? "Serveur" : "Bibliothèque locale")
    }
}

// MARK: - Le corps

/// La pochette, le titre et le pont, disposés selon la place ([NowPlayingLayout]).
///
/// Dans une vue à défilement : en disposition compacte, à police très
/// agrandie, le pont peut dépasser la hauteur, et il défile alors plutôt que
/// de couper les commandes. Tant que tout tient, rien ne défile.
private struct NowPlayingBody: View {

    let song: QueueTrack
    let pool: SonicRGB
    let height: CGFloat
    let gutter: CGFloat
    let onCollapse: () -> Void
    let onOpenQueue: () -> Void

    @Environment(LyricsFeed.self) private var lyrics

    @State private var overflows = false

    /// La pochette a sa grande place : hors de la disposition compacte, les
    /// paroles peuvent la prendre.
    @State private var roomy = true

    var body: some View {
        ScrollView {
            NowPlayingLayout(height: height, gutter: gutter, expandsCover: lyrics.isShown) {
                CoverSlot(song: song, pool: pool, roomy: $roomy, onCollapse: onCollapse)
                TitleBlock(song: song)
                Deck(lyricsAvailable: roomy, onOpenQueue: onOpenQueue)
            }
        }
        .scrollDisabled(!overflows)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(overflows ? .automatic : .hidden)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height > geometry.containerSize.height + 1
        } action: { _, overflow in
            overflows = overflow
        }
    }
}

/// La pochette n'a pas de taille : elle reçoit la hauteur que le titre et le
/// pont lui laissent, plafonnée à la largeur (et à 520 pt). Le pont s'appuie
/// au pied de l'écran, la pochette se centre dans ce qu'il laisse.
///
/// Sous 120 pt — une fenêtre basse, une police très agrandie —, la
/// disposition devient **compacte** : une vignette de 96 pt à gauche du titre,
/// les commandes à leur taille. Le seuil est celui d'Android, bas à dessein :
/// une pochette moyenne au-dessus des commandes se lit mieux qu'une vignette
/// sous un grand vide.
///
/// Trois vues, dans cet ordre : la pochette, le titre, le pont. Un `Layout`
/// plutôt que des piles : la place de la pochette dépend de la hauteur
/// mesurée du reste, et la disposition compacte change la largeur proposée
/// au titre.
private struct NowPlayingLayout: Layout {

    /// La hauteur visible, celle que le contenu remplit quand il tient.
    let height: CGFloat
    let gutter: CGFloat
    /// Les paroles remplacent la pochette : la place qu'elle aurait se
    /// donne en entier, sur la largeur de la colonne et toute la hauteur
    /// qui reste. La disposition compacte, elle, ne change pas.
    var expandsCover = false

    private struct Arrangement {
        var cover: CGRect
        var title: CGRect
        var deck: CGRect
        var height: CGFloat
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        return CGSize(width: width, height: arrange(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let arrangement = arrange(width: bounds.width, subviews: subviews)
        for (subview, frame) in zip(subviews, [arrangement.cover, arrangement.title, arrangement.deck]) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size),
            )
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> Arrangement {
        guard subviews.count == 3 else {
            return Arrangement(cover: .zero, title: .zero, deck: .zero, height: height)
        }
        // La pochette prend la place qu'on lui donne : seuls le titre et le
        // pont se mesurent.
        let (title, deck) = (subviews[1], subviews[2])

        // Sur une tablette, le titre et les commandes ne s'étirent pas : leur
        // colonne est bornée, et centrée.
        let column = max(min(width - gutter * 2, Self.detailsMax), 0)
        let x = (width - column) / 2
        let deckHeight = deck.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
        let titleHeight = title.sizeThatFits(ProposedViewSize(width: column, height: nil)).height
        let details = titleHeight + Self.deckGap + deckHeight

        let side = min(column, height - Self.coverTop - Self.coverGap - details, Self.coverCap)
        if side >= Self.compactBelow, expandsCover {
            return Arrangement(
                cover: CGRect(x: x, y: Self.coverTop, width: column, height: height - Self.coverTop - Self.coverGap - details),
                title: CGRect(x: x, y: height - details, width: column, height: titleHeight),
                deck: CGRect(x: x, y: height - deckHeight, width: column, height: deckHeight),
                height: height,
            )
        }
        if side >= Self.compactBelow {
            let coverY = max((height - side - Self.coverGap - details) / 2, Self.coverTop)
            return Arrangement(
                cover: CGRect(x: (width - side) / 2, y: coverY, width: side, height: side),
                title: CGRect(x: x, y: height - details, width: column, height: titleHeight),
                deck: CGRect(x: x, y: height - deckHeight, width: column, height: deckHeight),
                height: height,
            )
        }

        // Compacte : la vignette à gauche du titre, l'ensemble au pied, à
        // portée du pouce.
        let titleWidth = max(column - Self.compactCover - Self.compactSpacing, 0)
        let compactTitle = title.sizeThatFits(ProposedViewSize(width: titleWidth, height: nil)).height
        let row = max(Self.compactCover, compactTitle)
        let total = row + Self.deckGap + deckHeight
        let contentHeight = max(height, total)
        let rowY = contentHeight - total
        return Arrangement(
            cover: CGRect(
                x: x,
                y: rowY + (row - Self.compactCover) / 2,
                width: Self.compactCover,
                height: Self.compactCover,
            ),
            title: CGRect(
                x: x + Self.compactCover + Self.compactSpacing,
                y: rowY + (row - compactTitle) / 2,
                width: titleWidth,
                height: compactTitle,
            ),
            deck: CGRect(x: x, y: contentHeight - deckHeight, width: column, height: deckHeight),
            height: contentHeight,
        )
    }

    /// L'air au-dessus de la pochette, sous la barre.
    static let coverTop: CGFloat = 8
    /// Entre la pochette et le titre.
    static let coverGap: CGFloat = 24
    /// Entre le titre et le pont.
    static let deckGap: CGFloat = 20
    /// Plafond de la pochette : au-delà, sur une tablette, elle écrase le titre.
    static let coverCap: CGFloat = 520
    /// La colonne du titre et des commandes, au plus.
    static let detailsMax: CGFloat = 560
    /// Sous ce côté, la pochette passe en vignette…
    static let compactBelow: CGFloat = 120
    /// … de ce côté, à cette distance du titre.
    static let compactCover: CGFloat = 96
    static let compactSpacing: CGFloat = 16
}

// MARK: - La pochette

/// La place de la pochette : la pochette, ou les paroles quand on les a
/// demandées et que la place le permet.
///
/// Elle dit à [LyricsFeed] quel morceau est montré et si la zone des
/// paroles est à l'écran : rien ne se cherche pour un lecteur replié, pour
/// une disposition compacte, ni pour une application passée en arrière-plan
/// (P6).
private struct CoverSlot: View {

    @Environment(LyricsFeed.self) private var lyrics
    @Environment(PlaybackController.self) private var player
    @Environment(\.catalogAccount) private var account
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let song: QueueTrack
    let pool: SonicRGB
    @Binding var roomy: Bool
    let onCollapse: () -> Void

    /// La place a été mesurée une fois. [roomy] part à vrai, et la
    /// disposition compacte ne se sait qu'après la première mesure : un
    /// lecteur qui s'ouvre compact, paroles choisies, les aurait demandées
    /// d'ici là. La recherche, annulée aussitôt, appelait quand même la
    /// source (relevé au simulateur).
    @State private var measured = false

    var body: some View {
        let showsLyrics = lyrics.isShown && roomy
        // Écran verrouillé ou application quittée, le lecteur reste dans la
        // hiérarchie : sans la phase, chaque morceau enchaîné demanderait des
        // paroles que personne ne regarde. `inactive` (centre de contrôle,
        // sélecteur d'apps) les laisse visibles.
        let onScreen = showsLyrics && measured && scenePhase != .background
        // Une fermeture explicite, pas `lyrics.toggle` : la référence à la
        // méthode, dans un ternaire face à `nil`, fait renoncer le
        // vérificateur de types (Xcode 26.6) sur tout le corps.
        let toggleLyrics: (() -> Void)? = roomy ? { lyrics.toggle() } : nil
        let withheld = !song.asksLyrics(under: account, queueLeftItsAccount: player.queueLeftItsAccount)
        ZStack {
            if showsLyrics {
                LyricsPane(track: song)
                    .transition(.opacity)
            } else {
                CoverStage(song: song, pool: pool, onToggleLyrics: toggleLyrics, onCollapse: onCollapse)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .sonicTone, value: showsLyrics)
        // En disposition compacte, la pochette est une vignette de 96 pt.
        .onGeometryChange(for: Bool.self) { geometry in
            geometry.size.width >= NowPlayingLayout.compactBelow
        } action: {
            roomy = $0
            measured = true
        }
        .onChange(of: onScreen, initial: true) { _, shown in lyrics.setOnScreen(shown) }
        .onChange(of: LyricsSubject(id: song.id, withheld: withheld), initial: true) {
            lyrics.update(track: song, withheld: withheld)
        }
        .onDisappear { lyrics.setOnScreen(false) }
    }
}

/// Ce que [LyricsFeed] suit du lecteur : le morceau, et si ses paroles se
/// demandent.
private struct LyricsSubject: Equatable {
    let id: QueueTrack.ID
    let withheld: Bool
}

/// La grande pochette. Elle recule à 92 % en pause et revient à la lecture —
/// le seul mouvement de taille de l'écran, qui dit l'état d'un regard ; sous
/// « Réduire les animations », elle ne recule pas.
///
/// Un balayage horizontal change de morceau, un glissement vers le bas
/// referme le lecteur ; la pochette suit le doigt, amortie. Un appui montre
/// les paroles. Pour VoiceOver, ces gestes sont des actions de la pochette.
///
/// Son ombre est teintée de la nappe : la seule ombre de la direction.
private struct CoverStage: View {

    @Environment(PlaybackController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let song: QueueTrack
    let pool: SonicRGB
    /// Montre les paroles ; `nil` en disposition compacte, sans place pour
    /// elles.
    let onToggleLyrics: (() -> Void)?
    let onCollapse: () -> Void

    /// Le déplacement du doigt. Un `@GestureState` : SwiftUI le remet à zéro
    /// à la fin du geste, y compris quand le système l'annule, et la pochette
    /// revient à sa place sur la courbe de Sonic.
    @GestureState(resetTransaction: Transaction(animation: .sonic(duration: SonicMotion.shape)))
    private var drag: CGSize = .zero

    var body: some View {
        TrackArtwork(track: song) { url in
            Artwork(url: url, seed: song.album?.nonBlank ?? song.title, cornerRadius: SonicRadius.cover)
        }
        .shadow(color: Color(uiColor: pool.uiColor).opacity(Self.shadowAlpha), radius: 28, y: 14)
        .scaleEffect(player.isPlaying || reduceMotion ? 1 : SonicMotion.pausedCoverScale)
        .animation(.sonicShape(reduceMotion: reduceMotion), value: player.isPlaying)
        .offset(reduceMotion ? .zero : follow)
        .contentShape(.rect)
        .onTapGesture { onToggleLyrics?() }
        .gesture(swipe)
        .accessibilityElement()
        .accessibilityLabel("Pochette")
        .accessibilityActions {
            // En disposition compacte, pas de paroles : pas d'action qui ne
            // ferait rien.
            if let onToggleLyrics {
                Button("Afficher les paroles", action: onToggleLyrics)
            }
        }
        .accessibilityAction(named: "Morceau suivant") { player.skipNext() }
        .accessibilityAction(named: "Morceau précédent") { player.skipPrevious() }
        .accessibilityAction(named: "Réduire le lecteur", onCollapse)
    }

    /// Ce que la pochette suit du doigt : l'axe du geste seulement, et le
    /// bas seulement pour le vertical — elle résiste, elle ne glisse pas.
    private var follow: CGSize {
        if abs(drag.width) > abs(drag.height) {
            return CGSize(width: drag.width * Self.followShare, height: 0)
        }
        return CGSize(width: 0, height: max(drag.height, 0) * Self.followShare)
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .updating($drag) { value, drag, _ in drag = value.translation }
            .onEnded { value in
                let move = value.translation
                if abs(move.width) > abs(move.height) {
                    if move.width <= -Self.threshold { player.skipNext() }
                    if move.width >= Self.threshold { player.skipPrevious() }
                } else if move.height >= Self.threshold {
                    onCollapse()
                }
            }
    }

    /// La course qui décide d'un geste.
    static let threshold: CGFloat = 96
    /// La part du geste que la pochette suit.
    static let followShare: CGFloat = 0.35
    static let shadowAlpha = 0.55
}

// MARK: - Le titre

/// Le titre en grand, deux lignes au plus, puis l'artiste et l'album sur une
/// ligne en seconde encre. Aligné à gauche, collé au pont.
private struct TitleBlock: View {

    let song: QueueTrack

    @Environment(PlaybackController.self) private var player
    @Environment(PersonalDataStore.self) private var personalData

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text(song.title)
                    .sonicFont(.feature)
                    .foregroundStyle(Color.sonicInk)
                    .sonicLineLimit(2)
                Text([song.displayArtist, song.album?.nonBlank].compactMap(\.self).joined(separator: " · "))
                    .sonicFont(.body)
                    .foregroundStyle(Color.sonicInk2)
                    .sonicLineLimit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            // À droite du titre, comme sur Android (D24) : un geste sur le
            // morceau, pas une commande de lecture — sa place n'est pas dans
            // le pont.
            if let marks = PersonalRules.marks(
                ofPlaying: song,
                queueLeftItsAccount: player.queueLeftItsAccount,
                in: personalData.state,
            ) {
                FavoriteButton(marks: marks)
            }
        }
    }
}

// MARK: - Le pont

/// Le sillage, les cinq commandes autour du disque vert, et la suite — posés
/// sur l'écran même, sans carte : la lumière de la pochette les rejoint par
/// le lavis.
private struct Deck: View {

    /// Les paroles ont la place de s'afficher : sinon, pas de pastille.
    let lyricsAvailable: Bool
    let onOpenQueue: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PlayerSillage()
            Transport()
                .padding(.top, 4)
            UpNext(lyricsAvailable: lyricsAvailable, onOpenQueue: onOpenQueue)
                .padding(.top, 8)
        }
        .padding(.top, 4)
        .padding(.bottom, 12)
    }
}

/// Le sillage, isolé dans sa vue : c'est la seule partie de l'écran qui lit
/// la position, et elle seule se redessine à chaque tic du lecteur.
private struct PlayerSillage: View {

    @Environment(PlaybackController.self) private var player

    var body: some View {
        Sillage(
            position: player.position,
            duration: player.duration,
            isPlaying: player.isPlaying,
            onSeek: player.seek(to:),
        )
    }
}

/// Aléatoire · précédent · **lecture** · suivant · répétition, écartés sur
/// la largeur, 420 pt au plus.
private struct Transport: View {

    @Environment(PlaybackController.self) private var player

    var body: some View {
        HStack(spacing: 0) {
            ToggleIcon(systemImage: "shuffle", label: "Lecture aléatoire", isOn: player.shuffleEnabled) {
                player.toggleShuffle()
            }
            Spacer(minLength: 0)
            skip("backward.fill", label: "Morceau précédent", action: player.skipPrevious)
            Spacer(minLength: 0)
            PlayButton(isPlaying: player.isPlaying, action: player.togglePlayPause)
            Spacer(minLength: 0)
            skip("forward.fill", label: "Morceau suivant", action: player.skipNext)
            Spacer(minLength: 0)
            ToggleIcon(
                systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                label: repeatLabel,
                isOn: player.repeatMode != .off,
            ) {
                player.cycleRepeatMode()
            }
        }
        .frame(maxWidth: Self.maxWidth)
        .frame(maxWidth: .infinity)
    }

    private func skip(_ systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 28))
                .foregroundStyle(Color.sonicInk)
                .frame(width: 56, height: 56)
                .contentShape(.rect)
        }
        .buttonStyle(PressScaleButtonStyle())
        .accessibilityLabel(label)
    }

    /// Le libellé dit le mode, l'état dit s'il agit : « Répétition de la
    /// file, activé ».
    private var repeatLabel: String {
        switch player.repeatMode {
        case .off: "Répétition"
        case .all: "Répétition de la file"
        case .one: "Répétition de ce morceau"
        }
    }

    static let maxWidth: CGFloat = 420
}

/// Le dock, au pouce, comme celui d'Android : « Paroles », qui bascule
/// pochette et paroles, puis la suite, qui nomme le prochain morceau —
/// « Ensuite · titre » — plutôt que de compter la file, dans l'ordre réel de
/// lecture, aléatoire et répétition compris. En fin de file, ou quand un
/// titre se répète, elle s'appelle « File », et ouvre la file en feuille
/// native. Une minuterie qui court s'y ajoute (« Veille »).
///
/// Sur une ligne, la suite cède la place : son titre finit par « … », les
/// deux autres restent entières. Aux tailles d'accessibilité, le dock passe
/// en colonne plutôt que de couper chaque pastille, et une pastille plus
/// large que la colonne passe à la ligne : « Veille · 60 min » demande
/// 366 pt à la plus grande, dans une colonne de 335 sur un iPhone de 375, et
/// décalait toute la colonne.
private struct UpNext: View {

    @Environment(PlaybackController.self) private var player
    @Environment(LyricsFeed.self) private var lyrics
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let lyricsAvailable: Bool
    let onOpenQueue: () -> Void

    var body: some View {
        if isStacked {
            VStack(alignment: .leading, spacing: 8) {
                pills
                // La place de « Paroles », gardée quand la pastille s'efface :
                // la hauteur du dock décide de la disposition compacte, qui
                // décide de la pastille — sans cette place, les deux se
                // relanceraient l'une l'autre près du seuil. En ligne, la
                // hauteur du dock ne dépend pas d'elle.
                if !lyricsAvailable {
                    lyricsPill
                        .hidden()
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 8) {
                pills
                Spacer(minLength: 0)
            }
        }
    }

    /// En colonne, une pastille a toute la largeur et sait passer à la
    /// ligne ; en ligne, seule la suite cède la place.
    private var isStacked: Bool { dynamicTypeSize.isAccessibilitySize }

    private var lyricsPill: some View {
        SonicPill(title: LyricsRules.show, systemImage: "quote.bubble", isSelected: lyrics.isShown) {
            lyrics.toggle()
        }
        .fixedSize(horizontal: !isStacked, vertical: true)
    }

    @ViewBuilder
    private var pills: some View {
        if lyricsAvailable {
            lyricsPill
        }
        SonicPill(
            title: player.nextUp.map { "Ensuite · \($0.title)" } ?? "File",
            systemImage: "list.bullet",
            action: onOpenQueue,
        )
        .accessibilityLabel(QueueText.buttonDescription(
            upcoming: player.upcomingCount,
            next: player.nextUp?.title,
            repeatMode: player.repeatMode,
        ))
        .layoutPriority(-1)
        if player.sleepTimer.endsAt != nil {
            SleepTimerPill()
                .fixedSize(horizontal: !isStacked, vertical: true)
        }
    }
}
