import SwiftUI

/// La suggestion du jour (S14 de `docs/suggestion-du-jour.md` d'Android), en
/// vedette sans être une affiche : « SUGGESTION DU JOUR », la pochette ombrée
/// de sa lumière, une raison courte, le titre et l'artiste, le disque pour
/// l'écouter, et *Autre suggestion* en icône.
struct SuggestionOfTheDay: View {

    let suggestion: HomeSuggestion
    let play: () -> Void
    let another: () -> Void

    var body: some View {
        let song = suggestion.band.song
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(SuggestionLabels.title)
                    .sonicFont(.label)
                    .foregroundStyle(Color.sonicInk3)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: another) {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(Color.sonicInk2)
                        .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(PressScaleButtonStyle())
                .accessibilityLabel(SuggestionLabels.another)
                // L'icône, et non le bouton, s'aligne sur la gouttière.
                .padding(.trailing, -12)
            }

            HStack(spacing: 16) {
                Artwork(url: song.artworkURL, seed: suggestion.band.artworkSeed, cornerRadius: SonicRadius.tile)
                    .frame(width: Self.cover, height: Self.cover)
                    .background { SuggestionGlow(artworkURL: song.artworkURL) }

                VStack(alignment: .leading, spacing: 2) {
                    if let line = suggestion.line {
                        // Trois lignes : à police doublée, deux coupaient la
                        // date d'ajout en son milieu (Android).
                        Text(line)
                            .sonicFont(.body)
                            .foregroundStyle(Color.sonicInk2)
                            .sonicLineLimit(3)
                            .padding(.bottom, 2)
                    }
                    Text(song.title)
                        .sonicFont(.section)
                        .foregroundStyle(Color.sonicInk)
                        .sonicLineLimit(2)
                    Text(song.displayArtist)
                        .sonicFont(.body)
                        .foregroundStyle(Color.sonicInk2)
                        .sonicLineLimit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                PlayButton(isPlaying: false, size: 44, action: play)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Écouter \(song.title)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { play() }
            }
        }
        .padding(.top, 8)
    }

    private static let cover: CGFloat = 88
}

/// La lumière de la pochette suggérée : une ombre de la couleur de sa nappe,
/// la recette du lecteur (`ArtworkAccent`, `Atmosphere`).
private struct SuggestionGlow: View {

    let artworkURL: URL?

    @Environment(\.colorScheme) private var colorScheme
    @State private var dominant: (url: URL?, color: SonicRGB?)?

    var body: some View {
        let accent = ArtworkAccent.cached(for: artworkURL)
            ?? dominant.flatMap { $0.url == artworkURL ? $0.color : nil }
        let pool = Color(uiColor: Atmosphere.pool(dominant: accent, dark: colorScheme == .dark).uiColor)
        RoundedRectangle(cornerRadius: SonicRadius.tile)
            .fill(pool)
            .shadow(color: pool, radius: 12, y: 4)
            .animation(.sonicLight, value: accent)
            .accessibilityHidden(true)
            .task(id: artworkURL) {
                let color = await ArtworkAccent.dominant(for: artworkURL)
                guard !Task.isCancelled else { return }
                dominant = (artworkURL, color)
            }
    }
}
