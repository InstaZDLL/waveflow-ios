import AuthenticationServices
import SwiftUI

/// La source distante : s'y connecter, et voir à quoi on est connecté.
///
/// Le catalogue viendra prendre sa place ; pour l'instant l'écran ne fait que
/// la connexion, et le dit plutôt que de laisser croire à une page vide.
///
/// Un `Form` natif, comme les réglages, et pour la même raison ses lignes
/// prennent les rôles de texte de Sonic (`trackTitle`) : `sonicFormPage` ne
/// pose aucune police, et l'écran restait seul en SF Pro au milieu du
/// DM Sans de l'application (vu au simulateur). Les en-têtes et pieds de
/// section restent ceux du système, comme dans les réglages.
struct ServerScreen: View {

    @Environment(ServerConnection.self) private var connection
    @Environment(\.webAuthenticationSession) private var webAuthentication

    @State private var typedAddress = ""
    @State private var isConnecting = false
    @State private var addressIsInvalid = false
    /// Le repli du titre d'écran (`FormScreenTitle`), comme aux Réglages.
    @State private var scroll = ScrollCollapse()
    @State private var titleHeight = 48.0

    var body: some View {
        @Bindable var connection = connection

        NavigationStack {
            Group {
                if let current = connection.connection {
                    connected(to: current)
                } else {
                    signIn
                }
            }
            .trackCollapse(scroll, over: titleHeight)
            .sonicFormPage()
            .collapsingBarTitle("Serveur", scroll: scroll)
            .navigationTitle("Serveur")
            .navigationBarTitleDisplayMode(.inline)
            .sourcePicker()
        }
        .alert("Connexion", isPresented: Binding(
            get: { connection.failure != nil },
            set: { if !$0 { connection.dismissFailure() } },
        )) {
            Button("OK") { connection.dismissFailure() }
        } message: {
            Text(connection.failure ?? "")
        }
        .task { connection.restore() }
    }

    // MARK: - Pas encore connecté

    private var signIn: some View {
        Form {
            FormScreenTitle(title: "Serveur", height: $titleHeight)

            Section {
                TextField("music.exemple.com", text: $typedAddress)
                    .sonicFont(.trackTitle)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { Task { await connect() } }
            } header: {
                Text("Adresse du serveur")
            } footer: {
                // Dit ici plutôt qu'en message d'erreur : l'adresse copiée
                // depuis le navigateur porte souvent le chemin d'une page, et
                // l'application n'en garde que l'origine.
                Text("L'adresse du serveur, sans rien après — l'application s'occupe du reste.")
            }

            Section {
                Button {
                    Task { await connect() }
                } label: {
                    if isConnecting {
                        // Le navigateur système est ouvert par-dessus ; ce
                        // témoin sert au retour, le temps de l'échange.
                        HStack {
                            ProgressView()
                            Text("Connexion…")
                        }
                        .sonicFont(.trackTitle)
                    } else {
                        Text("Se connecter")
                            .sonicFont(.trackTitle)
                    }
                }
                .disabled(isConnecting || ServerAddress(typedAddress) == nil)
            } footer: {
                Text("La connexion s'ouvre dans le navigateur : l'application ne voit jamais ton mot de passe.")
            }
        }
        .alert("Adresse", isPresented: $addressIsInvalid) {
            Button("OK") {}
        } message: {
            Text("Cette adresse n'est pas celle d'un serveur.")
        }
    }

    // MARK: - Connecté

    private func connected(to current: StoredConnection) -> some View {
        Form {
            FormScreenTitle(title: "Serveur", height: $titleHeight)

            Section("Compte") {
                account("Serveur", current.address.origin.host() ?? "")
                account("Utilisateur", current.session.username)
            }

            Section {
                Button(role: .destructive) {
                    Task { await connection.signOut() }
                } label: {
                    Text("Se déconnecter")
                        .sonicFont(.trackTitle)
                }
            } footer: {
                Text("Parcourir la musique du serveur arrive dans une prochaine version.")
            }
        }
    }

    /// Une ligne du compte : son nom, et sa valeur en seconde encre — les
    /// rôles de la ligne « À propos » des réglages.
    private func account(_ label: String, _ value: String) -> some View {
        LabeledContent {
            Text(value)
                .sonicFont(.body)
        } label: {
            Text(label)
                .sonicFont(.trackTitle)
        }
    }

    // MARK: - Actions

    /// Ouvre le navigateur système, puis échange ce qu'il rapporte.
    private func connect() async {
        guard let server = ServerAddress(typedAddress) else {
            addressIsInvalid = true
            return
        }

        isConnecting = true
        defer { isConnecting = false }

        let authorization = connection.beginSignIn(to: server, deviceName: deviceName)

        do {
            let callback = try await webAuthentication.authenticate(
                using: authorization,
                callbackURLScheme: AuthClient.callbackScheme,
            )
            await connection.completeSignIn(callback: callback)
        } catch {
            // Navigateur refermé, le plus souvent. Rien à signaler : l'écran
            // revient au formulaire, ce qui dit déjà que rien n'a eu lieu. La
            // tentative est abandonnée pour qu'une redirection tardive ne
            // puisse plus rien installer.
            connection.cancelSignIn()
        }
    }

    /// Le nom que le serveur retiendra pour cet appareil, visible dans sa liste
    /// des sessions.
    private var deviceName: String {
        UIDevice.current.name
    }
}
