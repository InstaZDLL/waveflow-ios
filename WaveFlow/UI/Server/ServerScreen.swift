import AuthenticationServices
import SwiftUI

/// La source distante : s'y connecter, puis parcourir son catalogue.
///
/// Déconnecté, un `Form` natif comme les réglages, et pour la même raison ses
/// lignes prennent les rôles de texte de Sonic (`trackTitle`) : `sonicFormPage`
/// ne pose aucune police, et l'écran restait seul en SF Pro au milieu du
/// DM Sans de l'application (vu au simulateur). Les en-têtes et pieds de
/// section restent ceux du système, comme dans les réglages.
///
/// Connecté, le catalogue (`ServerCatalogScreen`), dont le compte et la
/// déconnexion sont une page.
struct ServerScreen: View {

    /// La pile et la pastille du catalogue, détenues par `RootView` — voir le
    /// commentaire là-bas.
    @Binding var path: [RemoteRoute]
    @Binding var catalogView: CatalogView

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

        Group {
            if let current = connection.connection {
                ServerCatalogScreen(
                    path: $path,
                    view: $catalogView,
                    account: ServerAccount(
                        server: current.address.origin.host() ?? "",
                        username: current.session.username,
                        signOut: { await connection.signOut() },
                    ),
                )
            } else {
                NavigationStack {
                    signIn
                        .trackCollapse(scroll, over: titleHeight)
                        .sonicFormPage()
                        .collapsingBarTitle("Serveur", scroll: scroll)
                        .navigationTitle("Serveur")
                        .navigationBarTitleDisplayMode(.inline)
                        .sourcePicker()
                }
            }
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

/// Le compte du serveur : où l'on est connecté, sous quel nom, et la
/// déconnexion. Une page de la pile du catalogue, ouverte par la barre — la
/// page de compte d'Android.
struct ServerAccountPage: View {

    let account: ServerAccount

    @State private var scroll = ScrollCollapse()
    @State private var titleHeight = 48.0

    var body: some View {
        Form {
            FormScreenTitle(title: "Compte", height: $titleHeight)

            // Sans en-tête : le titre de la page le dit déjà.
            Section {
                row("Serveur", account.server)
                row("Utilisateur", account.username)
            }

            Section {
                Button(role: .destructive) {
                    Task { await account.signOut() }
                } label: {
                    Text("Se déconnecter")
                        .sonicFont(.trackTitle)
                }
            }
        }
        .trackCollapse(scroll, over: titleHeight)
        .sonicFormPage()
        .collapsingBarTitle("Compte", scroll: scroll)
        .navigationTitle("Compte")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Une ligne du compte : son nom, et sa valeur en seconde encre — les
    /// rôles de la ligne « À propos » des réglages.
    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent {
            Text(value)
                .sonicFont(.body)
        } label: {
            Text(label)
                .sonicFont(.trackTitle)
        }
    }
}
