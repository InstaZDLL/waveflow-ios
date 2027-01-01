import Foundation
import Testing
import UIKit
@testable import WaveFlow

/// Les réglages du projet que le système et App Store Connect lisent dans
/// l'app, et que rien d'autre ne relirait : une clé perdue ne casse ni le
/// build ni un écran.
///
/// Lus dans le bundle **compilé** de l'app hôte, pas dans les sources : c'est
/// là que se voit une clé `INFOPLIST_KEY_*` qu'Xcode ne reprendrait pas, ou un
/// fichier sorti du groupe synchronisé. Exige l'app hôte : exclu du harnais
/// Linux.
@Suite(.timeLimit(.minutes(1)))
struct AppBundleTests {

    /// Le manifeste de confidentialité est à la racine du bundle, là où Apple
    /// le cherche, et ne déclare que ce que l'app fait : ni suivi, ni donnée
    /// collectée, `UserDefaults` pour elle seule. Le contenu est comparé en
    /// entier : une déclaration de plus se décide, elle ne s'ajoute pas en
    /// passant.
    @Test func privacyManifestSitsAtTheBundleRoot() throws {
        let url = Bundle.main.bundleURL.appending(path: "PrivacyInfo.xcprivacy")
        let manifest = try PropertyListDecoder().decode(PrivacyManifest.self, from: Data(contentsOf: url))

        #expect(!manifest.NSPrivacyTracking)
        #expect(manifest.NSPrivacyTrackingDomains.isEmpty)
        #expect(manifest.NSPrivacyCollectedDataTypes.isEmpty)
        #expect(manifest.NSPrivacyAccessedAPITypes == [
            .init(
                NSPrivacyAccessedAPIType: "NSPrivacyAccessedAPICategoryUserDefaults",
                NSPrivacyAccessedAPITypeReasons: ["CA92.1"],
            ),
        ])
    }

    /// L'exception d'ATS est celle du réseau local, et elle est seule : toute
    /// autre clé ouvrirait le trafic en clair au-delà.
    @Test func clearTextExceptionCoversOnlyTheLocalNetwork() throws {
        let exceptions = try #require(info("NSAppTransportSecurity") as? [String: Bool])
        #expect(exceptions == ["NSAllowsLocalNetworking": true])
    }

    /// Une adresse Internet en « http » est refusée par le système lui-même.
    ///
    /// Aucun réseau : iOS refuse avant de résoudre le nom (mesuré sous iOS
    /// 26.5 et 27.2), et `.invalid` n'existe nulle part. Une exception trop
    /// large ferait répondre « hôte introuvable » à la place.
    @Test func clearTextToTheInternetIsRefused() async throws {
        let url = try #require(URL(string: "http://waveflow.invalid/"))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }

        let failure = await #expect(throws: URLError.self) { try await session.data(from: url) }
        #expect(failure?.code == .appTransportSecurityRequiresSecureConnection)
    }

    /// Sans ce texte, iOS demande l'accès au réseau local sans dire pourquoi.
    @Test func localNetworkPromptSaysWhy() {
        #expect((info("NSLocalNetworkUsageDescription") as? String)?.nonBlank != nil)
    }

    /// Un booléen, et faux : sans lui, App Store Connect repose la question
    /// du chiffrement à chaque envoi.
    @Test func declaresNoNonExemptEncryption() {
        #expect(info("ITSAppUsesNonExemptEncryption") as? Bool == false)
    }

    /// L'icône est dans l'app : sans elle, la grille blanche d'iOS, avec un
    /// simple avertissement au build. Les variantes sombre et teintée ne se
    /// lisent pas d'ici : perdues, iOS les fabriquerait lui-même.
    @Test func carriesTheAppIcon() throws {
        let icons = try #require(info("CFBundleIcons") as? [String: Any])
        let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
        let files = try #require(primary["CFBundleIconFiles"] as? [String])

        #expect(primary["CFBundleIconName"] as? String == "AppIcon")
        #expect(UIImage(named: try #require(files.last)) != nil)
    }

    /// L'écran de lancement nomme une couleur et une image qui existent : un
    /// nom faux n'y montrerait qu'un écran vide.
    @Test func launchScreenNamesExistingAssets() throws {
        let launch = try #require(info("UILaunchScreen") as? [String: String])

        #expect(UIColor(named: try #require(launch["UIColorName"])) != nil)
        #expect(UIImage(named: try #require(launch["UIImageName"])) != nil)
    }

    /// iPhone seul : 1 est l'iPhone, 2 l'iPad.
    @Test func targetsTheIPhoneOnly() {
        #expect(info("UIDeviceFamily") as? [Int] == [1])
    }

    private func info(_ key: String) -> Any? {
        Bundle.main.object(forInfoDictionaryKey: key)
    }

    /// Le manifeste, aux noms de clés d'Apple. Une clé absente fait échouer la
    /// lecture.
    private struct PrivacyManifest: Decodable {
        let NSPrivacyTracking: Bool
        let NSPrivacyTrackingDomains: [String]
        let NSPrivacyCollectedDataTypes: [CollectedData]
        let NSPrivacyAccessedAPITypes: [AccessedAPI]

        struct CollectedData: Decodable {
            let NSPrivacyCollectedDataType: String
        }

        struct AccessedAPI: Decodable, Equatable {
            let NSPrivacyAccessedAPIType: String
            let NSPrivacyAccessedAPITypeReasons: [String]
        }
    }
}
