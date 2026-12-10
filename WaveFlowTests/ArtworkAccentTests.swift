import Foundation
import Testing
import UIKit
@testable import WaveFlow

/// La couleur d'ensemble d'une pochette et son cache.
///
/// Mac seulement (UIKit) : exclu du harnais Linux. Chaque test écrit sa
/// propre pochette sous un nom unique — le cache est partagé par tout le
/// processus, et une URL déjà vue par un autre test fausserait « jamais lue ».
@MainActor
struct ArtworkAccentTests {

    /// Rouvrir le lecteur ne doit pas repartir de la nappe par défaut : une
    /// pochette lue une fois se relit sans attendre.
    @Test func aReadArtworkIsCachedForImmediateUse() async throws {
        let url = try Self.writeCover(UIColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1))
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(ArtworkAccent.cached(for: url) == nil)
        let color = try #require(await ArtworkAccent.dominant(for: url))
        #expect(ArtworkAccent.cached(for: url) == color)
    }

    /// La moyenne d'une pochette unie est sa couleur, à l'arrondi 8 bits près.
    @Test func theDominantColorOfAPlainCoverIsItsColor() async throws {
        let url = try Self.writeCover(UIColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        defer { try? FileManager.default.removeItem(at: url) }

        let color = try #require(await ArtworkAccent.dominant(for: url))
        #expect(abs(color.red - 0.2) < 0.02)
        #expect(abs(color.green - 0.4) < 0.02)
        #expect(abs(color.blue - 0.8) < 0.02)
    }

    /// Sans pochette, ou quand l'image ne se lit pas, rien n'est mis en cache :
    /// la nappe prend celle de Sonic.
    @Test func aMissingOrUnreadableArtworkHasNoColor() async throws {
        #expect(ArtworkAccent.cached(for: nil) == nil)
        #expect(await ArtworkAccent.dominant(for: nil) == nil)

        let url = URL.temporaryDirectory.appending(path: "accent-\(UUID().uuidString).png")
        try Data("pas une image".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await ArtworkAccent.dominant(for: url) == nil)
        #expect(ArtworkAccent.cached(for: url) == nil)
    }

    /// Une pochette unie de [color], écrite en PNG sous un nom unique.
    private static func writeCover(_ color: UIColor) throws -> URL {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let url = URL.temporaryDirectory.appending(path: "accent-\(UUID().uuidString).png")
        try #require(image.pngData()).write(to: url)
        return url
    }
}
