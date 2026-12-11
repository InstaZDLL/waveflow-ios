import Foundation

/// Le thème de l'application, choisi dans les réglages : celui du système,
/// ou l'un des deux imposé.
///
/// Ce qui est enregistré est la valeur brute ([rawValue]) : la changer ferait
/// revenir chaque installation au thème du système.
nonisolated enum ThemeChoice: String, CaseIterable, Identifiable, Sendable {
    case system, light, dark

    var id: Self { self }

    var label: String {
        switch self {
        case .system: "Système"
        case .light: "Clair"
        case .dark: "Sombre"
        }
    }

    /// La clé du réglage dans `UserDefaults`, lue par `RootView` et écrite par
    /// les réglages.
    static let storageKey = "theme"
}
