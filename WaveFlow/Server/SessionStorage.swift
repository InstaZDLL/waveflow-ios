import Foundation
import Security

/// Le trousseau, seul endroit acceptable pour ces jetons.
///
/// `kSecAttrAccessibleAfterFirstUnlock` plutôt que `WhenUnlocked` : la lecture
/// continue en arrière-plan, et un rafraîchissement de jeton pendant que
/// l'appareil est verrouillé échouerait sinon en plein morceau. Pas
/// `ThisDeviceOnly` non plus — l'utilisateur qui restaure une sauvegarde sur un
/// nouvel iPhone s'attend à y retrouver sa connexion, et le serveur sait
/// révoquer un appareil qu'il ne reconnaît plus.
///
/// Les fermetures pour effacer (D8 ter) suivent donc la session dans une
/// sauvegarde chiffrée ou un transfert d'appareil : elles ne peuvent pas
/// vivre ailleurs sans quitter l'écriture de la session qui les rend sûres.
/// Restaurées, elles ne trouvent rien à effacer — la base des données
/// personnelles est hors des sauvegardes, et la reprise du premier lancement
/// les retire d'un effacement qui ne touche rien. Voir
/// `docs/donnees-personnelles-ios.md`, « L'effacement inachevé (D8 ter) ».
nonisolated struct KeychainSessionStorage: SessionStorage {

    /// Un seul serveur à la fois : le compte est fixe, et enregistrer une
    /// connexion remplace la précédente.
    private let account = "server-connection"
    private let service: String

    init(service: String = Bundle.main.bundleIdentifier ?? "app.waveflow.ios") {
        self.service = service
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() throws -> SessionRecord {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)

        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw UnreadableSessionRecord() }
            return try SessionRecord.decoded(from: data)
        case errSecItemNotFound:
            return .empty
        default:
            throw KeychainError(status: status)
        }
    }

    func save(_ record: SessionRecord) throws {
        guard record != .empty else { return try clear() }
        let data = try record.encoded()

        // Mise à jour d'abord, ajout ensuite : `SecItemAdd` sur un élément
        // existant rend `errSecDuplicateItem`, et effacer avant d'ajouter
        // laisserait une fenêtre sans jeton si l'ajout échouait. La mise à
        // jour remplace les octets d'un bloc : la session et les fermetures
        // changent ensemble.
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainError(status: update) }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let add = SecItemAdd(item as CFDictionary, nil)
        guard add == errSecSuccess else { throw KeychainError(status: add) }
    }

    /// Plus rien à garder : l'élément disparaît, comme avant les fermetures.
    private func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        // Absent, c'est déjà l'état demandé.
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }
}

nonisolated struct KeychainError: Error, Equatable {
    let status: OSStatus
}
