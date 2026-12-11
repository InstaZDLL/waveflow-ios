import SwiftUI
import UIKit

/// Les réglages de l'application, empilés sur l'accueil : l'apparence, le
/// serveur, et ce que l'application dit d'elle-même.
///
/// Pas de section *Son* : le ReplayGain et l'égaliseur d'Android demandent
/// une chaîne audio (`AVAudioEngine`) que le lecteur d'ici n'a pas encore —
/// un chantier à part (décision du 10 décembre 2026). Chaque réglage exposé
/// ici agit réellement : un interrupteur qui ne commanderait rien se lirait
/// comme une panne.
///
/// Un `Form` natif : la page garde ses contrôles et leurs couleurs
/// (`sonicFormPage`), comme l'écran Serveur. Ses lignes, elles, prennent les
/// rôles de texte de Sonic, comme celles d'Android (`bodyLarge` pour le
/// titre, `bodyMedium` pour le résumé) : `trackTitle` et `body`, leurs
/// équivalents les plus proches. `sonicFormPage` ne pose aucune police, et
/// une ligne laissée au système mêlerait SF Pro au DM Sans de ses voisines.
struct SettingsScreen: View {

    @AppStorage(ThemeChoice.storageKey) private var theme = ThemeChoice.system

    @Environment(ServerConnection.self) private var connection
    @Environment(\.musicSource) private var source
    @Environment(\.openRemoteRoute) private var openRemoteRoute

    /// Le repli du titre d'écran (`FormScreenTitle`) : le nom n'entre dans la
    /// barre qu'une fois le titre passé dessous.
    @State private var scroll = ScrollCollapse()
    @State private var titleHeight = 48.0

    var body: some View {
        Form {
            FormScreenTitle(title: "Réglages", height: $titleHeight)

            // Un `Picker` en ligne plutôt que trois boutons : VoiceOver dit
            // quel thème est choisi, et « 1 sur 3 ».
            Section("Apparence") {
                Picker("Thème", selection: $theme) {
                    ForEach(ThemeChoice.allCases) { choice in
                        Text(choice.label)
                            .sonicFont(.trackTitle)
                            .tag(choice)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }

            Section("Serveur") {
                serverRow
            }

            Section("À propos") {
                LabeledContent {
                    Text("Version \(Self.version)")
                        .sonicFont(.body)
                } label: {
                    Text("WaveFlow")
                        .sonicFont(.trackTitle)
                }
            }
        }
        .trackCollapse(scroll, over: titleHeight)
        .sonicFormPage()
        .collapsingBarTitle("Réglages", scroll: scroll)
        // Le nom reste celui de la page pour le bouton retour et VoiceOver ;
        // la barre l'affiche en ligne, le grand titre est dans la page.
        .navigationTitle("Réglages")
        .navigationBarTitleDisplayMode(.inline)
        // La session enregistrée, relue si l'écran Serveur ne l'a pas encore
        // fait : sans elle, la ligne proposerait de se connecter à qui l'est
        // déjà.
        .task { connection.restore() }
    }

    /// Le serveur est un réglage parmi d'autres, pas une section de la
    /// bibliothèque. Connecté, la ligne ouvre la page du compte dans la pile du
    /// serveur ; sinon, la connexion — la vue Serveur du sélecteur de source.
    private var serverRow: some View {
        let host = connection.connection?.address.origin.host()
        return Button {
            if host == nil {
                source.wrappedValue = .server
            } else {
                openRemoteRoute(.account)
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(host == nil ? "Se connecter à un serveur" : "Compte")
                        .sonicFont(.trackTitle)
                        .foregroundStyle(Color.primary)
                    // Connecté, l'adresse dit à quoi ; sinon, ce qu'on y gagne.
                    Text(host ?? "Écouter la bibliothèque d'un serveur WaveFlow")
                        .sonicFont(.body)
                        .foregroundStyle(Color.secondary)
                }
                Spacer()
                // Un symbole, pas du texte : le style du système le fait suivre
                // Dynamic Type, comme le chevron d'une ligne native.
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(host == nil ? "Ouvre la vue Serveur" : "Ouvre la page du compte")
    }

    /// La version affichée, celle du bundle.
    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }
}

extension ThemeChoice {

    /// Le style imposé aux fenêtres, `.unspecified` pour suivre le système.
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// Pose le thème sur toutes les fenêtres de l'application.
    ///
    /// Sur la fenêtre plutôt que par `preferredColorScheme` : revenu à `nil`,
    /// ce dernier ne rend pas l'apparence du système à ce qui est déjà
    /// présenté — le lecteur plein écran restait sombre sur un système clair
    /// (mesuré au simulateur, iOS 26). La fenêtre transmet son style à tout
    /// ce qu'elle présente, lecteur, sheets, alertes et sélecteur de fichiers
    /// compris, et `.unspecified` rend vraiment la main au système.
    func applyToWindows() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows {
                window.overrideUserInterfaceStyle = interfaceStyle
            }
        }
    }
}
