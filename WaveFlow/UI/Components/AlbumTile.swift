import SwiftUI

/// Une tuile d'album : la pochette sans conteneur, le titre et l'artiste
/// dessous. Ni carte autour, ni ombre : la pochette est l'objet.
///
/// La largeur vient de l'appelant — une colonne de grille, une place de
/// carrousel ; la pochette est carrée. Le geste aussi : la tuile se pose dans
/// un `NavigationLink` ou un `Button`.
struct AlbumTile: View {

    let title: String
    let subtitle: String
    var artworkURL: URL?
    /// La graine de la pochette de secours : le titre de l'album, comme
    /// Android (`coverSeed = title`) — un album sans pochette a ainsi la même
    /// teinte sur les deux téléphones.
    let seed: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(url: artworkURL, seed: seed, cornerRadius: SonicRadius.tile)
                .aspectRatio(1, contentMode: .fit)
            Text(title)
                .sonicFont(.trackTitle)
                .foregroundStyle(Color.sonicInk)
                .sonicLineLimit()
                .padding(.top, 8)
            Text(subtitle)
                .sonicFont(.body)
                .foregroundStyle(Color.sonicInk2)
                .sonicLineLimit()
        }
        .contentShape(.rect(cornerRadius: SonicRadius.tile))
        .accessibilityElement(children: .combine)
    }
}
