import SwiftUI

/// Ce qui manque, et ce qu'on peut faire. Jamais une page blanche, jamais un
/// contenu inventé.
///
/// Aligné à gauche, comme le reste de la page — pas l'icône géante centrée de
/// `ContentUnavailableView`. VoiceOver lit le titre et le détail d'une
/// traite ; l'action reste un arrêt à part.
struct EmptyState<Action: View>: View {

    let title: String
    let detail: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .sonicFont(.trackTitle)
                    .foregroundStyle(Color.sonicInk)
                Text(detail)
                    .sonicFont(.body)
                    .foregroundStyle(Color.sonicInk2)
            }
            .accessibilityElement(children: .combine)

            if Action.self != EmptyView.self {
                action()
                    .padding(.top, SonicSpacing.inSection)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 24)
    }
}

extension EmptyState where Action == EmptyView {

    init(title: String, detail: String) {
        self.init(title: title, detail: detail, action: { EmptyView() })
    }
}
