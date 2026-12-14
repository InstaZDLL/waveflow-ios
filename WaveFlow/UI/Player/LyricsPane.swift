import SwiftUI

/// Les paroles à la place de la pochette du lecteur plein écran (P11 à P19
/// de `docs/paroles.md`, `LyricsPane.kt` d'Android).
///
/// Synchronisées, la ligne chantée est pleine et un peu plus grande, les
/// autres s'effacent avec la distance ; la liste la suit au tiers haut, sauf
/// pendant qu'on parcourt — le suivi reprend cinq secondes après, ou à
/// « Revenir à la ligne ». Un appui sur une ligne y amène la lecture, par le
/// seul chemin des sauts (`PlaybackController.seek(to:)`). Simples, un texte
/// qui défile. Sinon, une note honnête : la recherche, l'absence (et où
/// WaveFlow a cherché), la panne avec « Réessayer ».
///
/// Un appui hors des lignes ramène la pochette, comme sur Android ; VoiceOver
/// a l'action « Revenir à la pochette ». Les règles — ligne chantée, position
/// suivie, opacités, textes — vivent dans [LyricsRules], où elles
/// s'éprouvent sous Linux.
struct LyricsPane: View {

    let track: QueueTrack

    @Environment(LyricsFeed.self) private var feed

    var body: some View {
        Group {
            if feed.isWithheld(track) {
                // Le compte de la file l'a quittée : rien n'est demandé, et
                // réessayer n'y changerait rien.
                LyricsNote(
                    title: LyricsRules.unavailableTitle,
                    detail: LyricsRules.withheldDetail,
                    action: (LyricsRules.backToArtwork, feed.hide),
                )
            } else {
                switch feed.result(for: track) {
                case nil:
                    LyricsNote(title: LyricsRules.searching, waiting: true)
                case .absent?:
                    LyricsNote(
                        title: LyricsRules.absentTitle,
                        detail: LyricsRules.absentDetail(for: track),
                        action: (LyricsRules.backToArtwork, feed.hide),
                    )
                case .unavailable?:
                    LyricsNote(
                        title: LyricsRules.unavailableTitle,
                        detail: LyricsRules.unavailableDetail,
                        action: (LyricsRules.retry, feed.retry),
                    )
                case .found(.synced(let lines))?:
                    SyncedLyrics(lines: lines)
                        // Une autre piste repart du haut, sans parcours en cours.
                        .id(track.id)
                case .found(.plain(let lines))?:
                    PlainLyrics(lines: lines)
                        .id(track.id)
                }
            }
        }
        // Le lecteur ne défile que s'il déborde, et `scrollDisabled` vaut
        // pour toute la hiérarchie : sans ceci, les paroles, posées dans un
        // lecteur qui tient sur l'écran, ne se parcourraient pas.
        .scrollDisabled(false)
        // Ce que les lignes ne prennent pas ramène la pochette.
        .contentShape(.rect)
        .onTapGesture { feed.hide() }
        .accessibilityAction(named: LyricsRules.backToArtwork) { feed.hide() }
    }
}

// MARK: - Synchronisées

private struct SyncedLyrics: View {

    let lines: [SyncedLine]

    @Environment(PlaybackController.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// La position que suivent les paroles, en millisecondes : celle du
    /// lecteur, prolongée jusqu'au début de la ligne suivante.
    @State private var followed = 0

    /// L'utilisateur parcourt : le suivi attend.
    @State private var browsing = false

    /// Chaque fin de parcours relance l'attente de cinq secondes.
    @State private var browseEnded = 0

    /// Le doigt est sur les paroles : aucune attente ne court, celle d'un
    /// parcours précédent comprise — elle rendrait sinon le suivi en plein
    /// second parcours.
    @State private var interacting = false

    /// La première mise en place se fait d'un coup ; les suivantes glissent.
    @State private var placed = false

    private var sung: Int? { LyricsRules.sungLine(in: lines, at: followed) }

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(lines.indices, id: \.self) { index in
                            SyncedLyricLine(
                                line: lines[index],
                                sung: index == sung,
                                opacity: LyricsRules.opacity(of: index, sung: sung, browsing: browsing),
                            ) {
                                browsing = false
                                player.seek(to: TimeInterval(lines[index].start) / 1000)
                            }
                            .id(index)
                        }
                    }
                    // La ligne amenée en tête tombe au tiers haut ; la
                    // dernière peut y monter elle aussi.
                    .padding(.top, geometry.size.height / 3)
                    .padding(.bottom, geometry.size.height * 2 / 3)
                }
                .scrollIndicators(.hidden)
                .mask { EdgeFade(height: geometry.size.height) }
                .onScrollPhaseChange { _, phase in
                    // Seul le doigt compte : les défilements du suivi sont
                    // `.animating`, jamais `.interacting`. Un doigt posé sans
                    // bouger (`.tracking`) n'ouvre pas de parcours — un appui
                    // sur une ligne n'en est pas un (P15) —, mais suspend la
                    // reprise de celui qui court.
                    if phase == .interacting {
                        browsing = true
                        interacting = true
                    } else if phase == .tracking, browsing {
                        interacting = true
                    } else if phase == .idle, interacting {
                        interacting = false
                        browseEnded += 1
                    }
                }
                .task(id: BrowsePause(ended: browseEnded, interacting: interacting)) {
                    guard browseEnded > 0, browsing, !interacting else { return }
                    try? await Task.sleep(for: LyricsRules.browseResume)
                    guard !Task.isCancelled else { return }
                    browsing = false
                }
                .onChange(of: FollowTarget(line: sung ?? 0, following: !browsing), initial: true) { _, target in
                    guard target.following else { return }
                    let animation = placed ? Animation.sonicShape(reduceMotion: reduceMotion) : nil
                    withAnimation(animation) {
                        proxy.scrollTo(target.line, anchor: UnitPoint(x: 0, y: 1.0 / 3))
                    }
                    placed = true
                }
                .overlay(alignment: .bottom) {
                    if browsing {
                        SonicPill(title: LyricsRules.backToLine, systemImage: "text.line.first.and.arrowtriangle.forward") {
                            browsing = false
                        }
                        .padding(.bottom, 8)
                        .transition(.opacity)
                    }
                }
                .animation(.sonicTone, value: browsing)
            }
        }
        .task(id: FollowKey(position: player.position, playing: player.isPlaying)) {
            await follow(from: player.position, playing: player.isPlaying)
        }
    }

    /// La position du lecteur, puis, entre deux tics, prolongée **jusqu'au
    /// début de la ligne suivante** seulement : la ligne change à l'heure, et
    /// rien ne se redessine entre deux lignes. La prolongation s'arrête à un
    /// tic : un lecteur qui cale sans le dire ne fait pas défiler des paroles
    /// qu'il ne chante pas (P13).
    private func follow(from position: TimeInterval, playing: Bool) async {
        followed = LyricsRules.followedPosition(last: position, elapsed: .zero, playing: false)
        guard playing else { return }
        let clock = ContinuousClock()
        let start = clock.now
        while start.duration(to: clock.now) < LyricsRules.positionTick,
              let next = LyricsRules.nextLineStart(in: lines, after: followed) {
            do {
                try await Task.sleep(for: .milliseconds(max(next - followed, 1)))
            } catch {
                return
            }
            followed = LyricsRules.followedPosition(last: position, elapsed: start.duration(to: clock.now), playing: true)
        }
    }

    private struct FollowKey: Equatable {
        let position: TimeInterval
        let playing: Bool
    }

    private struct BrowsePause: Equatable {
        let ended: Int
        let interacting: Bool
    }

    private struct FollowTarget: Equatable {
        let line: Int
        let following: Bool
    }
}

/// Une ligne synchronisée : la chantée à l'encre pleine et un peu plus
/// grande — l'échelle et non la police, pour qu'elle grandisse sans faire
/// sauter ses voisines.
private struct SyncedLyricLine: View {

    let line: SyncedLine
    let sung: Bool
    let opacity: Double
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            Text(LyricsRules.displayed(line))
                .sonicFont(.feature)
                .foregroundStyle(sung ? Color.sonicInk : Color.sonicInk2)
                .multilineTextAlignment(.leading)
                // Composée dans la largeur qu'elle aura une fois agrandie :
                // chantée, elle ne déborde pas du bord.
                .containerRelativeFrame(.horizontal, alignment: .leading) { width, _ in
                    width / LyricsRules.sungScale
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .scaleEffect(sung ? LyricsRules.sungScale : 1, anchor: .leading)
                .opacity(opacity)
                .animation(.sonicShape(reduceMotion: reduceMotion), value: sung)
                .animation(.sonicTone, value: opacity)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(line.text.isEmpty ? LyricsRules.instrumentalLabel : line.text)
        .accessibilityHint(LyricsRules.seekLabel(line))
        // Au lecteur d'écran, la ligne chantée est la ligne choisie.
        .accessibilityAddTraits(sung ? .isSelected : [])
    }
}

// MARK: - Simples

/// Des paroles simples : un texte qui défile, sans ligne chantée.
private struct PlainLyrics: View {

    let lines: [String]

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(LyricsRules.plainLabel)
                        .sonicFont(.label)
                        .foregroundStyle(Color.sonicInk3)
                        .padding(.bottom, 12)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(lines.indices, id: \.self) { index in
                        if lines[index].trimmingWhitespace().isEmpty {
                            // Entre deux strophes : de l'air, rien à lire.
                            Color.clear
                                .frame(height: 18)
                                .accessibilityHidden(true)
                        } else {
                            Text(lines[index])
                                .sonicFont(.section)
                                .foregroundStyle(Color.sonicInk2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                        }
                    }
                }
                .padding(.vertical, 24)
            }
            .scrollIndicators(.hidden)
            .mask { EdgeFade(height: geometry.size.height) }
        }
    }
}

/// Les bords haut et bas s'effacent dans la page plutôt que de couper une
/// ligne net.
private struct EdgeFade: View {

    let height: CGFloat

    var body: some View {
        let edge = height > 0 ? min(Self.fade / height, 0.5) : 0
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: edge),
                .init(color: .black, location: 1 - edge),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom,
        )
    }

    static let fade: CGFloat = 40
}

// MARK: - États

/// L'attente, l'absence, la panne : la marque de WaveFlow, une phrase, ce
/// qu'on peut faire. Centrée, bornée en largeur ; dans une zone trop basse,
/// elle défile plutôt que de pousser son bouton hors de vue.
private struct LyricsNote: View {

    let title: String
    var detail: String?
    var waiting = false
    var action: (label: String, run: () -> Void)?

    var body: some View {
        ViewThatFits(in: .vertical) {
            note
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ScrollView {
                note
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
        }
    }

    private var note: some View {
        VStack(spacing: 0) {
            WaveMark(color: waiting ? .sonicAccent : .sonicInk3, width: 28)
                .accessibilityHidden(true)
            Text(title)
                .sonicFont(.section)
                .foregroundStyle(Color.sonicInk)
                .multilineTextAlignment(.center)
                .padding(.top, 16)
            if let detail {
                Text(detail)
                    .sonicFont(.body)
                    .foregroundStyle(Color.sonicInk2)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
            if let action {
                SonicPill(title: action.label, action: action.run)
                    .padding(.top, 20)
            }
        }
        .frame(maxWidth: Self.maxWidth)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }

    static let maxWidth: CGFloat = 340
}
