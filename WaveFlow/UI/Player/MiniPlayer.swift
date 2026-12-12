import SwiftUI

/// Le lecteur rangé, avec les mêmes signes que Now Playing : la pochette, le
/// disque vert, le sillage.
///
/// Android pose sa propre surface sur la barre de navigation ; iOS 26 offre
/// l'emplacement natif (`tabViewBottomAccessory`), celui du mini-lecteur de
/// Musique. Le verre est **celui du système** : il suit la barre d'onglets,
/// ses animations et « Réduire la transparence ». Le contenu, lui, est
/// WaveFlow — la vignette `Artwork`, le titre et l'artiste en DM Sans, le
/// disque de l'accent et le sillage compact sous le texte.
///
/// Un appui ouvre le lecteur ; un balayage horizontal change de morceau (vers
/// la gauche le suivant, vers la droite le précédent, que rien d'autre ne
/// montre ici). Pour VoiceOver, le précédent et le suivant sont des actions
/// de l'élément.
///
/// Quand la barre d'onglets se réduit au défilement, l'accessoire passe dans
/// la barre (`.inline`) : il n'y garde que la vignette, le titre et le disque.
///
/// Le texte ne grandit pas au-delà de la taille par défaut : l'accessoire a la
/// hauteur fixe d'une barre, et le système traite la barre d'onglets voisine
/// de la même façon — ses libellés gardent leur taille et passent par le
/// grand aperçu du contenu (appui long) aux tailles d'accessibilité. Sans ce
/// plafond, le titre et l'artiste débordent de la capsule dès le premier cran.
struct MiniPlayer: View {

    @Environment(PlaybackController.self) private var player
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    let onExpand: () -> Void

    var body: some View {
        if let song = player.currentTrack {
            HStack(spacing: 10) {
                summary(for: song)

                // Le disque sans l'écart de son anneau d'attente : le mini-lecteur
                // ne l'affiche pas, et l'accessoire est trop bas pour le porter.
                PlayButton(isPlaying: player.isPlaying, size: Self.playSize, action: player.togglePlayPause)
                    .padding(-PlayButton.ringGap)
                    .accessibilityShowsLargeContentViewer {
                        Label(player.isPlaying ? "Pause" : "Lecture",
                              systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                    }

                if placement != .inline {
                    Button(action: player.skipNext) {
                        Image(systemName: "forward.fill")
                            .font(.title3)
                            .foregroundStyle(Color.sonicInk)
                            .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                            .contentShape(.rect)
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .accessibilityLabel("Morceau suivant")
                    .accessibilityShowsLargeContentViewer {
                        Label("Morceau suivant", systemImage: "forward.fill")
                    }
                }
            }
            .padding(.leading, 6)
            .padding(.trailing, 4)
            .contentShape(.rect)
            .gesture(swipe)
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
    }

    /// La vignette, le titre, l'artiste et le sillage : la part qui ouvre le
    /// lecteur, un seul élément pour VoiceOver.
    private func summary(for song: QueueTrack) -> some View {
        Button(action: onExpand) {
            HStack(spacing: 10) {
                TrackArtwork(track: song) { url in
                    Artwork(url: url, seed: song.album?.nonBlank ?? song.title)
                }
                .frame(width: Self.thumbnail, height: Self.thumbnail)

                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title)
                        .sonicFont(.compactTitle)
                        .foregroundStyle(Color.sonicInk)
                        .lineLimit(1)
                    if placement != .inline {
                        Text(song.displayArtist)
                            .sonicFont(.body)
                            .foregroundStyle(Color.sonicInk2)
                            .lineLimit(1)
                        // Aux tics de position, sans onde : il reste à l'écran
                        // pendant toute la navigation, et rien n'y bouge sans
                        // fin.
                        CompactSillage(progress: player.progress)
                            .padding(.top, 3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Barre réduite, il ne reste que la vignette de 36 pt et une ligne :
            // la cible garde ses 44 pt de haut.
            .frame(minHeight: SonicSpacing.minTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityShowsLargeContentViewer {
            Label(song.title, systemImage: "music.note")
        }
        .accessibilityElement(children: .combine)
        // Le sillage compact se tait (ses tics ne se lisent pas) : la position
        // passe ici, dans les mots du grand sillage.
        .accessibilityValue(spokenProgress(position: player.position, duration: player.duration))
        .accessibilityHint("Ouvre le lecteur")
        .accessibilityAction(named: "Morceau précédent") { player.skipPrevious() }
        // Doublon du bouton voisin, sauf barre réduite, où il disparaît.
        .accessibilityAction(named: "Morceau suivant") { player.skipNext() }
    }

    /// Le balayage horizontal : un geste de SwiftUI posé sur le contenu de
    /// l'accessoire, que le système laisse passer — l'accessoire n'a pas de
    /// geste horizontal à lui. Un appui reste un appui : le geste ne démarre
    /// qu'après quelques points.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { value in
                let move = value.translation
                guard abs(move.width) > abs(move.height) else { return }
                if move.width <= -Self.swipeThreshold { player.skipNext() }
                if move.width >= Self.swipeThreshold { player.skipPrevious() }
            }
    }

    static let thumbnail: CGFloat = 36
    static let playSize: CGFloat = 36
    /// La course d'un balayage, celle d'Android.
    static let swipeThreshold: CGFloat = 48
}

extension View {

    /// Le mini-lecteur là où il n'y a pas de barre d'onglets pour le porter :
    /// l'écran serveur, qui n'a qu'un écran (`RootView`).
    ///
    /// Le même `MiniPlayer`, posé en bas de l'écran dans une capsule de verre
    /// **natif** (`glassEffect`) — celui de l'accessoire des onglets, qui suit
    /// « Réduire la transparence » et les évolutions du système. Rien n'y est
    /// recréé à la main. Un encart de la zone sûre plutôt qu'une surcouche :
    /// les listes de l'écran défilent jusqu'au-dessus de lui, et leur dernière
    /// ligne reste atteignable.
    ///
    /// Hors de l'accessoire, `tabViewBottomAccessoryPlacement` n'a pas de
    /// valeur : le mini-lecteur garde sa forme déployée, artiste, sillage et
    /// « suivant » compris.
    func floatingMiniPlayer(isEnabled: Bool, onExpand: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if isEnabled {
                MiniPlayer(onExpand: onExpand)
                    .padding(.horizontal, 8)
                    .frame(height: MiniPlayer.floatingHeight)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .padding(.horizontal, SonicSpacing.gutter)
                    .padding(.bottom, 8)
            }
        }
    }
}

extension MiniPlayer {
    /// La hauteur de la capsule hors barre d'onglets, celle de l'accessoire
    /// d'iOS 26 au-dessus de la barre.
    static let floatingHeight: CGFloat = 56
}
