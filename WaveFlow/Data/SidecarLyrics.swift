import Foundation

/// Le `.lrc` posé à côté d'un fichier de l'appareil (P3) : même dossier, même
/// nom, extension remplacée — `Chanson.m4a` → `Chanson.lrc`, puis
/// `Chanson.LRC`.
///
/// Sur iOS, les fichiers de l'appareil vivent tous dans le dossier
/// `Documents` de l'application : un `.lrc` qui y est posé — par l'app
/// Fichiers ou le Finder, que `UIFileSharingEnabled` et
/// `LSSupportsOpeningDocumentsInPlace` ouvrent — se lit sans permission
/// particulière, comme le morceau. Le sélecteur de l'import, lui, ne propose
/// que des fichiers audio (`docs/paroles-ios.md`).
nonisolated enum SidecarLyrics {

    /// La limite du serveur pour un fichier voisin : au-delà, ce ne sont pas
    /// des paroles.
    static let maxBytes = 1 << 20

    /// Les paroles du `.lrc` voisin de `audio`, ou `nil` s'il n'y en a pas,
    /// s'il est trop gros ou si le système refuse de l'ouvrir — sans erreur
    /// affichée.
    ///
    /// Hors du fil de l'appelant : lire et décoder un mégaoctet de texte n'a
    /// rien à faire sur celui de l'écran (P6).
    @concurrent
    static func read(nextTo audio: URL) async -> Lyrics? {
        for candidate in candidates(for: audio) {
            if let data = readBounded(candidate) { return Lrc.parse(LyricsBytes.decode(data)) }
        }
        return nil
    }

    /// Les `.lrc` voisins possibles d'un morceau, dans l'ordre où les essayer :
    /// en minuscules, puis en capitales. Rien pour un fichier sans extension,
    /// qui n'a pas de « même nom ».
    static func candidates(for audio: URL) -> [URL] {
        let name = audio.lastPathComponent
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return [] }
        let base = audio.deletingLastPathComponent().appendingPathComponent(String(name[..<dot]))
        return [base.appendingPathExtension("lrc"), base.appendingPathExtension("LRC")]
    }

    /// Le contenu du fichier s'il tient dans la limite. La limite borne les
    /// octets lus, pas la taille annoncée : un fichier qui grossit entre les
    /// deux ne la franchit pas.
    static func readBounded(_ url: URL) -> Data? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
              let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        // Un octet de plus que la limite : s'il arrive, le fichier la passe.
        guard let data = try? handle.read(upToCount: maxBytes + 1), data.count <= maxBytes else { return nil }
        return data
    }
}
