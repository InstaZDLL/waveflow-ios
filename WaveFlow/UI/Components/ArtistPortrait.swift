import SwiftUI

/// Le portrait d'un artiste : toujours un disque.
///
/// iOS ne fournit pas d'image d'artiste : c'est la pochette d'un de ses
/// albums. Dessous, ses initiales sur une teinte tirée de son nom, qui se
/// voient quand la pochette manque ou ne se charge pas — deux artistes sans
/// pochette restent deux visages différents, et l'artiste inconnu est un
/// « ? ».
///
/// VoiceOver n'en dit rien : le nom est toujours écrit à côté, ou en titre de
/// la page, et se lit là.
struct ArtistPortrait: View {

    let name: String
    var artworkURL: URL?
    var size: CGFloat = SonicSpacing.rowThumbnail

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            Color(uiColor: SonicSeed.tint(name, dark: colorScheme == .dark).uiColor)
            Text(SonicSeed.initials(name))
                .sonicFont(size >= Self.largePortrait ? .screenTitle : .section)
                .foregroundStyle(Color.sonicInk)
                // Les initiales tiennent dans le disque quelle que soit la
                // taille de texte : elles rétrécissent plutôt que d'être
                // coupées.
                .minimumScaleFactor(0.4)
                .lineLimit(1)
                .padding(size * 0.12)
            if let artworkURL {
                AsyncImage(url: artworkURL) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }

    /// À partir de cette taille, les initiales passent en titre d'écran.
    private static let largePortrait: CGFloat = 96
}
