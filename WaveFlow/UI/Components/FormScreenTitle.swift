import SwiftUI

/// Le titre d'écran d'une page `Form` — Réglages, Serveur —, dans la page et
/// en DM Sans, comme celui de la bibliothèque et de la recherche.
///
/// Le grand titre natif de la barre restait en SF Pro, seul de l'application
/// (vu au simulateur) ; la police d'une barre ne se règle que pour toute
/// l'application (`UINavigationBar.appearance()`), ce que Sonic laisse au
/// système. La barre garde donc son rôle — le retour, le sélecteur de
/// source — et le nom n'y entre qu'en fin de repli ([collapsingBarTitle]),
/// comme sur les autres écrans.
///
/// La première ligne du formulaire, sans fond ni marge : le titre défile avec
/// la page. [height] remonte sa hauteur, que la page passe à `trackCollapse`.
struct FormScreenTitle: View {

    let title: String
    @Binding var height: Double

    var body: some View {
        Section {
            Text(title)
                .sonicFont(.screenTitle)
                .foregroundStyle(Color.sonicInk)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
        }
        // Sans la marge haute de la première section d'un `Form` : le titre
        // commence en haut du contenu, comme dans une liste simple, et sa
        // hauteur est bien la course du repli. Avec elle, le nom entrait dans
        // la barre alors que le titre était encore presque entier (vu au
        // simulateur en `accessibility-extra-extra-extra-large`).
        .listSectionMargins(.top, 0)
    }
}
