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
/// déconnexion sont une page. L'échec d'un effacement des données se dit ici,
/// et non sur cette page : la déconnexion l'a déjà refermée (D8 bis).
struct ServerScreen: View {

    /// La pile et la pastille du catalogue, détenues par `RootView` — voir le
    /// commentaire là-bas.
    @Binding var path: [RemoteRoute]
    @Binding var catalogView: CatalogView

    @Environment(ServerConnection.self) private var connection
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.webAuthenticationSession) private var webAuthentication

    @State private var typedAddress = ""
    @State private var isConnecting = false
    @State private var addressIsInvalid = false
    /// Le repli du titre d'écran (`FormScreenTitle`), comme aux Réglages.
    @State private var scroll = ScrollCollapse()
    @State private var titleHeight = 48.0
    /// La demande d'effacement que la base a refusée, gardée pour
    /// « Réessayer » : le compte et ses ouvertures au moment de la demande.
    @State private var failedErasure: ErasureRequest?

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
                        signOutErasingData: {
                            await signOutErasingData(
                                CatalogAccount(server: current.address.origin, username: current.session.username),
                            )
                        },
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
        .alert("Effacement", isPresented: Binding(
            get: { failedErasure != nil },
            set: { if !$0 { failedErasure = nil } },
        )) {
            Button("Réessayer") {
                // Après la fermeture de l'alerte, qui remet `failedErasure` à
                // nil : un nouvel échec, posé avant elle, serait effacé avec
                // et ne se dirait plus.
                guard let request = failedErasure else { return }
                failedErasure = nil
                Task { erase(request) }
            }
            Button("OK", role: .cancel) { failedErasure = nil }
        } message: {
            Text("Déconnecté, mais les données du compte n'ont pas pu être effacées.")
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

    /// « Se déconnecter et effacer ses données » (D8 bis) : la session se
    /// ferme, puis tout ce que le compte garde sur l'appareil — favoris, notes,
    /// historique, signets et écritures pas encore envoyées.
    ///
    /// La demande vaut pour la session qu'elle ferme : ses ouvertures se
    /// lisent avant la déconnexion, et un compte rouvert depuis garde ses
    /// données (`eraseData` l'abandonne alors).
    private func signOutErasingData(_ account: CatalogAccount) async {
        let request = ErasureRequest(account: account, openings: personalData.openings(of: account))
        await connection.signOut()
        // Le store apprend la fermeture tout de suite, plutôt qu'au prochain
        // passage de `RootView`, qui la lui redira sans effet : tant qu'il
        // croit le compte ouvert, il abandonne l'effacement. Rien si une
        // autre session s'est ouverte pendant la révocation.
        if connection.connection == nil { personalData.update(account: nil) }
        erase(request)
    }

    /// Efface les données de la demande ; un refus de la base se dit, avec
    /// « Réessayer », sans rouvrir la session.
    private func erase(_ request: ErasureRequest) {
        switch personalData.eraseData(of: request.account, openings: request.openings) {
        case .erased, .abandoned: failedErasure = nil
        case .failed: failedErasure = request
        }
    }

    /// Le nom que le serveur retiendra pour cet appareil, visible dans sa liste
    /// des sessions.
    private var deviceName: String {
        UIDevice.current.name
    }
}

/// Une demande d'effacement des données d'un compte : le compte, et le
/// nombre de ses ouvertures quand elle a été faite (D8 bis).
private struct ErasureRequest: Equatable {
    let account: CatalogAccount
    let openings: Int
}

/// Le compte du serveur : où l'on est connecté, sous quel nom, et la
/// déconnexion — qui garde les données du compte sur l'appareil, ou les
/// efface après confirmation (D8 bis). Une page de la pile du catalogue,
/// ouverte par la barre — la page de compte d'Android.
struct ServerAccountPage: View {

    let account: ServerAccount

    @State private var scroll = ScrollCollapse()
    @State private var titleHeight = 48.0
    @State private var confirmsErasure = false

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
                Button(role: .destructive) {
                    confirmsErasure = true
                } label: {
                    Text("Se déconnecter et effacer ses données")
                        .sonicFont(.trackTitle)
                }
            }
        }
        .confirmationDialog(
            "Effacer les données du compte",
            isPresented: $confirmsErasure,
            titleVisibility: .visible,
        ) {
            Button("Effacer", role: .destructive) {
                Task { await account.signOutErasingData() }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Les favoris, les notes, l'historique et les signets de \(account.username) quittent l'appareil, avec les changements pas encore envoyés, qui sont perdus. Ce que le serveur a déjà reçu y reste.")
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
