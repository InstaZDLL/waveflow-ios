import SwiftUI

/// Une ligne de titre compacte : vignette au besoin, titre, seconde ligne,
/// durée — ou l'onde pour le morceau courant, hors de la file —, et un menu.
///
/// 56 pt au moins, la vignette à 44 : assez pour une cible et une pochette
/// lisible, serré pour qu'une grande collection se parcoure. Le texte tient
/// sur une ligne ; aux tailles d'accessibilité de Dynamic Type, il passe à la
/// ligne et la ligne grandit plutôt que de le couper. La durée (ou l'onde)
/// descend alors sous le texte : restée à droite, elle prenait au titre le
/// quart de sa largeur, et un mot comme « Doughnut » se coupait en deux
/// (vu au simulateur, en `accessibility-extra-extra-extra-large`).
///
/// Le morceau courant — qu'il joue ou soit en pause — prend l'accent et
/// l'onde à la place de sa durée, ou, dans la file, le W sur sa vignette
/// ([symbolOnArtwork]) ; VoiceOver l'annonce « Morceau courant ».
///
/// La ligne porte son geste principal ([action] : lire, ouvrir), sur tout
/// sauf le menu « ⋯ » ([menu]), qui reste à côté. Posée entière dans un
/// `Button`, elle y enfermerait le menu : VoiceOver lit un bouton comme un
/// seul élément, et les options deviendraient inatteignables. L'appelant y
/// ajoute au besoin un `contextMenu` ou des `swipeActions` — les gestes
/// d'iOS ; le menu est le chemin visible vers les mêmes actions.
struct TrackRow<MenuItems: View>: View {

    let title: String
    /// La seconde ligne ; `nil` quand elle ne dirait que ce que la page dit
    /// déjà — l'artiste de l'album, sur la page de l'album.
    var subtitle: String?
    var duration: TimeInterval = 0
    var isCurrent = false
    /// Le W de la marque posé sur la vignette : le morceau en cours de la file,
    /// comme sur Android. L'onde de droite cède alors sa place à la durée.
    var symbolOnArtwork = false
    /// La vignette ; `nil` sur la page d'un album, où la pochette ne se
    /// répète pas à chaque ligne.
    var artwork: (url: URL?, seed: String)?
    /// Le geste principal de la ligne ; `nil` pour une ligne inerte.
    var action: (() -> Void)?
    @ViewBuilder var menu: () -> MenuItems

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 4) {
            Group {
                if let action {
                    // La cible couvre toute la hauteur de la ligne, pas
                    // seulement celle du texte.
                    Button(action: action) {
                        summary
                            .frame(minHeight: SonicSpacing.rowHeight)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    summary
                }
            }
            // Une ligne, un arrêt pour VoiceOver : titre, seconde ligne et
            // durée lus d'une traite. Le menu reste un arrêt à part.
            .accessibilityElement(children: .combine)
            .accessibilityValue(isCurrent ? "Morceau courant" : "")

            if MenuItems.self != EmptyView.self {
                Menu(content: menu) {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Color.sonicInk3)
                        .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Options de \(title)")
            }
        }
        .frame(minHeight: SonicSpacing.rowHeight)
        .contentShape(.rect)
    }

    private var summary: some View {
        HStack(spacing: 12) {
            if let artwork {
                Artwork(url: artwork.url, seed: artwork.seed)
                    .frame(width: SonicSpacing.rowThumbnail, height: SonicSpacing.rowThumbnail)
                    .overlay {
                        if symbolOnArtwork {
                            // Le guide de la marque ne pose pas le symbole sur
                            // une pochette sans fond neutre : la toile, presque
                            // opaque, le lui donne — et tout à fait sous « Réduire
                            // la transparence ».
                            RoundedRectangle(cornerRadius: SonicRadius.thumbnail)
                                .fill(Color.sonicCanvas.opacity(reduceTransparency ? 1 : SonicPalette.artworkVeil))
                            WaveFlowSymbol(size: 20)
                        }
                    }
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .sonicFont(.trackTitle)
                    .foregroundStyle(isCurrent ? Color.sonicAccent : Color.sonicInk)
                    .sonicLineLimit()
                if let subtitle {
                    Text(subtitle)
                        .sonicFont(.body)
                        .foregroundStyle(Color.sonicInk2)
                        .sonicLineLimit()
                }
                if dynamicTypeSize.isAccessibilitySize {
                    trailing
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)

            if !dynamicTypeSize.isAccessibilitySize {
                trailing
            }
        }
    }

    /// La durée, ou l'onde du morceau courant s'il ne porte pas le W.
    @ViewBuilder
    private var trailing: some View {
        if isCurrent && !symbolOnArtwork {
            WaveMark(width: 24)
        } else if duration > 0 {
            // À chasse fixe : les durées d'une liste s'alignent à droite
            // chiffre sous chiffre.
            // « 4:05 » se lit comme une heure : VoiceOver dit la durée
            // en toutes lettres.
            SonicCounter(formatDuration(duration), spoken: spokenDuration(duration))
                .foregroundStyle(Color.sonicInk3)
        }
    }
}

extension TrackRow where MenuItems == EmptyView {

    /// Une ligne sans menu.
    init(
        title: String,
        subtitle: String? = nil,
        duration: TimeInterval = 0,
        isCurrent: Bool = false,
        symbolOnArtwork: Bool = false,
        artwork: (url: URL?, seed: String)? = nil,
        action: (() -> Void)? = nil,
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            duration: duration,
            isCurrent: isCurrent,
            symbolOnArtwork: symbolOnArtwork,
            artwork: artwork,
            action: action,
            menu: { EmptyView() },
        )
    }
}
