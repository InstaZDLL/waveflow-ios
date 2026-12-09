import SwiftUI

/// Le titre d'une section — « Ajouts récents » —, et une action à droite
/// quand la section mène plus loin (« Tout voir »).
///
/// Pas d'onde dessous : elle marque ce qui joue et ce qui est ouvert, elle ne
/// décore pas chaque titre. La rangée tient la cible minimale de l'action
/// qu'elle peut porter, et le titre est un en-tête pour VoiceOver : le rotor
/// saute d'une section à l'autre.
struct SectionTitle<Action: View>: View {

    let title: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .sonicFont(.section)
                .foregroundStyle(Color.sonicInk)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            action()
        }
        .frame(minHeight: SonicSpacing.minTarget)
    }
}

extension SectionTitle where Action == EmptyView {

    init(_ title: String) {
        self.init(title: title, action: { EmptyView() })
    }
}
