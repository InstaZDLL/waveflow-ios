import SwiftUI

/// La progression de Sonic Editorial : **le sillage**, la signature commune
/// d'Android et d'iOS.
///
/// La partie jouée est une ligne droite et nette ; seuls les derniers
/// millimètres avant la tête ondulent — l'onde que laisse le son en passant —,
/// et la tête est un point lumineux dans un halo de l'accent. Mêmes mesures
/// qu'Android (`Sillage.kt`).
///
/// - En pause, le sillage se pose : l'onde retombe, la ligne redevient droite.
/// - Sous « Réduire les animations », il reste droit, toujours.
/// - Sous le doigt, la tête grossit et le halo s'élargit.
/// - Sous « Réduire la transparence », la piste devient opaque et le halo,
///   un voile, disparaît : la tête reste.
/// - L'onde est un **tracé fixe** qui suit la tête : rien ne tourne sur
///   l'horloge d'images. Le sillage ne se redessine qu'aux tics de position du
///   lecteur — Android a mesuré le coût de l'inverse (60 images par seconde
///   pendant toute une écoute).
///
/// Pour VoiceOver, c'est **un élément ajustable** : « Position dans le
/// morceau », sa valeur en toutes lettres (« 1 minute 5 secondes sur
/// 4 minutes »), et un balayage vertical qui avance ou recule de 5 secondes —
/// le pas du clavier sur Android.
struct Sillage: View {

    let position: TimeInterval
    let duration: TimeInterval
    let isPlaying: Bool
    let onSeek: (TimeInterval) -> Void

    /// La part du morceau sous le doigt pendant un glissement : la ligne suit
    /// la main et non le lecteur, sinon elle sauterait en arrière à chaque tic.
    ///
    /// Un `@GestureState` plutôt qu'un `@State` : SwiftUI le remet à `nil` à
    /// la fin du geste, **y compris quand le système l'annule** — un appel
    /// entrant, un geste du bord. Un `@State` remis à zéro dans `onEnded`
    /// restait alors renseigné, et la ligne figée sous un doigt parti.
    @GestureState private var scrub: Double?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var hasDuration: Bool { duration > 0 && duration.isFinite }

    private var displayed: TimeInterval {
        scrub.map { $0 * duration } ?? position
    }

    var body: some View {
        VStack(spacing: 0) {
            SillageLine(
                progress: scrub ?? playbackProgress,
                amplitude: isPlaying && !reduceMotion ? 1 : 0,
                head: scrub == nil ? 0 : 1,
                opaqueTrack: reduceTransparency,
            )
            .animation(.sonicTone, value: isPlaying)
            // La tête et le halo grossissent sous le doigt : une forme, qui
            // saute à sa taille sous « Réduire les animations ».
            .animation(.sonicShape(reduceMotion: reduceMotion), value: scrub == nil)
            .frame(height: SonicSpacing.minTarget)
            .contentShape(.rect)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { lineWidth = $0 }
            .gesture(scrubGesture, isEnabled: hasDuration)

            // Des compteurs à chasse fixe : le temps qui défile ne fait pas
            // trembler sa colonne (voir `SonicCounter`).
            HStack {
                SonicCounter(formatDuration(displayed))
                Spacer()
                SonicCounter(hasDuration ? formatRemaining(duration: duration, position: displayed) : "--:--")
            }
            .foregroundStyle(Color.sonicInk3)
            // Les durées remontent dans le vide que la cible de 44 pt laisse
            // sous le trait.
            .padding(.top, -8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position dans le morceau")
        .accessibilityValue(
            hasDuration
                ? "\(spokenDuration(displayed)) sur \(spokenDuration(duration))"
                : "Durée inconnue",
        )
        .accessibilityAdjustableAction { direction in
            guard hasDuration else { return }
            let step = direction == .increment ? Self.accessibilityStep : -Self.accessibilityStep
            onSeek(min(max(position + step, 0), duration))
        }
    }

    /// L'avancement aux tics de position, borné ; zéro tant que la durée est
    /// inconnue.
    private var playbackProgress: Double {
        hasDuration ? min(max(position / duration, 0), 1) : 0
    }

    /// Un appui cherche à l'endroit touché ; un glissement suit le doigt et
    /// cherche au lâcher.
    private var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($scrub) { value, scrub, _ in
                scrub = fraction(at: value.location.x)
            }
            .onEnded { value in
                // Calculé du geste lui-même : à ce stade, `scrub` est déjà
                // revenu à `nil`. Un geste annulé n'arrive pas ici, et ne
                // cherche rien.
                if let part = fraction(at: value.location.x) { onSeek(part * duration) }
            }
    }

    /// La part du morceau à l'abscisse [x] de la ligne, bornée ; `nil` tant
    /// que la ligne n'a pas été mesurée.
    private func fraction(at x: CGFloat) -> Double? {
        guard lineWidth > 0 else { return nil }
        return min(max(Double(x / lineWidth), 0), 1)
    }

    /// La largeur de la ligne, relevée à la mise en page.
    @State private var lineWidth: CGFloat = 0

    /// Le pas d'un ajustement VoiceOver, en secondes.
    static let accessibilityStep: TimeInterval = 5
}

/// Le dessin du sillage. Ses trois grandeurs s'animent — l'onde qui se pose,
/// la tête qui grossit — sans horloge : SwiftUI interpole entre deux états.
private struct SillageLine: View, Animatable {

    var progress: Double
    var amplitude: Double
    var head: Double
    let opaqueTrack: Bool

    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(amplitude, head) }
        set {
            amplitude = newValue.first
            head = newValue.second
        }
    }

    var body: some View {
        let track = opaqueTrack ? Color.sonicVeil(.ink, opacity: Self.trackAlpha) : Color.sonicInk.opacity(Self.trackAlpha)
        Canvas { context, size in
            let y = size.height / 2
            let x = progress * size.width
            let stroke = StrokeStyle(lineWidth: Self.stroke, lineCap: .round)

            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(line, with: .color(track), style: stroke)

            // La partie jouée : droite jusqu'au sillage, puis l'onde.
            let wake = min(Self.wakeLength, x)
            let wakeStart = x - wake
            if wakeStart > 0 {
                var played = Path()
                played.move(to: CGPoint(x: 0, y: y))
                played.addLine(to: CGPoint(x: wakeStart, y: y))
                context.stroke(played, with: .color(.sonicAccent), style: stroke)
            }
            if wake > 0 {
                var wave = Path()
                let amplitude = Self.wakeAmplitude * amplitude
                for i in 0...Self.wakeSegments {
                    let t = Double(i) / Double(Self.wakeSegments)
                    // L'enveloppe ramène l'onde sur la ligne à ses deux bouts :
                    // le sillage naît de la ligne et y retourne sous la tête.
                    let envelope = sin(.pi * t)
                    let dy = amplitude * envelope * sin(2 * .pi * Self.wakeCycles * t)
                    let point = CGPoint(x: wakeStart + wake * t, y: y + dy)
                    if i == 0 { wave.move(to: point) } else { wave.addLine(to: point) }
                }
                context.stroke(wave, with: .color(.sonicAccent), style: stroke)
            }

            let radius = Self.head + (Self.headScrub - Self.head) * head
            if !opaqueTrack {
                let halo = Self.halo + (Self.haloScrub - Self.halo) * head
                context.fill(
                    Path(ellipseIn: CGRect(x: x - halo, y: y - halo, width: halo * 2, height: halo * 2)),
                    with: .color(.sonicAccent.opacity(Self.haloAlpha)),
                )
            }
            context.fill(
                Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                with: .color(.sonicAccent),
            )
        }
        .accessibilityHidden(true)
    }

    static let trackAlpha = 0.14
    static let stroke: CGFloat = 3
    static let wakeLength: CGFloat = 44
    static let wakeAmplitude: CGFloat = 3.5
    static let wakeCycles = 2.0
    static let wakeSegments = 32
    static let head: CGFloat = 6
    static let headScrub: CGFloat = 9
    static let halo: CGFloat = 13
    static let haloScrub: CGFloat = 20
    static let haloAlpha = 0.22
}

/// Le sillage du mini-lecteur : un fil de 2 pt et sa tête, sans onde — il
/// reste à l'écran pendant toute la navigation, et rien n'y bouge sans fin.
/// Décoratif pour VoiceOver : le mini-lecteur dit lui-même où en est la
/// lecture.
struct CompactSillage: View {

    let progress: Double

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        // Sous « Réduire la transparence », la piste est opaque, composée sur
        // la toile, comme celle du grand sillage.
        let trackInk = reduceTransparency
            ? Color.sonicVeil(.ink, opacity: SillageLine.trackAlpha)
            : Color.sonicInk.opacity(SillageLine.trackAlpha)
        Canvas { context, size in
            let y = size.height / 2
            let x = min(max(progress, 0), 1) * size.width
            let stroke = StrokeStyle(lineWidth: 2, lineCap: .round)
            var track = Path()
            track.move(to: CGPoint(x: 0, y: y))
            track.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(track, with: .color(trackInk), style: stroke)
            var played = Path()
            played.move(to: CGPoint(x: 0, y: y))
            played.addLine(to: CGPoint(x: x, y: y))
            context.stroke(played, with: .color(.sonicAccent), style: stroke)
            context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)), with: .color(.sonicAccent))
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
