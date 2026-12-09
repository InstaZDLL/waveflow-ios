import UIKit

/// La couleur d'ensemble d'une pochette, dont Now Playing tire sa nappe de
/// lumière ([Atmosphere]).
///
/// Android passe par `Palette` (AndroidX) et sa nuance dominante ; iOS n'a pas
/// d'équivalent, alors on réduit l'image à un pixel — la moyenne pondérée que
/// fait le rééchantillonnage. Elle tire vers le gris, mais la nappe n'en garde
/// que la teinte et une vivacité plafonnée : sa clarté est fixée par
/// l'apparence, jamais par la pochette.
nonisolated enum ArtworkAccent {

    /// La couleur d'ensemble de la pochette à [url], ou `nil` sans pochette ou
    /// quand l'image ne se lit pas — la nappe prend alors celle de Sonic.
    ///
    /// Une pochette déjà lue sert d'emblée : rouvrir le lecteur sur le même
    /// morceau ne relit pas l'image.
    static func dominant(for url: URL?) async -> SonicRGB? {
        guard let url else { return nil }
        if let cached = cache.object(forKey: url as NSURL) { return cached.color }

        let color = await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: url),
                  let image = UIImage(data: data)
            else { return SonicRGB?.none }
            return image.averageColor
        }.value
        if let color { cache.setObject(Entry(color: color), forKey: url as NSURL) }
        return color
    }

    /// Les pochettes déjà lues, bornées comme le cache d'Android (64 entrées).
    /// `nonisolated(unsafe)` parce que `NSCache` n'est pas déclaré `Sendable`
    /// alors qu'il est sûr entre fils (documenté par Apple) — il se vide en
    /// plus seul sous la pression mémoire.
    nonisolated(unsafe) private static let cache: NSCache<NSURL, Entry> = {
        let cache = NSCache<NSURL, Entry>()
        cache.countLimit = 64
        return cache
    }()

    private final class Entry: Sendable {
        let color: SonicRGB
        init(color: SonicRGB) { self.color = color }
    }
}

private nonisolated extension UIImage {

    /// Moyenne des pixels, obtenue en dessinant l'image dans un contexte 1×1.
    var averageColor: SonicRGB? {
        guard let cgImage else { return nil }

        var pixel: [UInt8] = [0, 0, 0, 0]
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: &pixel,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo,
        ) else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))

        return SonicRGB(
            red: Double(pixel[0]) / 255,
            green: Double(pixel[1]) / 255,
            blue: Double(pixel[2]) / 255,
        )
    }
}
