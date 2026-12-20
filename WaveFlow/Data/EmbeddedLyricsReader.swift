import AVFoundation

/// Lit les paroles embarquées d'un fichier de l'appareil (P2) par AVFoundation,
/// et laisse [EmbeddedLyrics] choisir.
///
/// Android lit les tags par Media3 ; ici, `AVURLAsset` rend chaque entrée sous
/// son espace et sa clé d'origine (`USLT` d'`org.id3`, `LYRICS` de `vorb`…), en
/// texte ou en octets bruts selon ce qu'il sait décoder
/// (`EmbeddedLyricsReaderTests` le mesure sur des fichiers fabriqués).
nonisolated enum EmbeddedLyricsReader {

    /// Les paroles des tags de `url`, ou `nil` si le fichier n'en porte pas
    /// ou ne se lit pas — sans erreur : un fichier illisible n'a pas de
    /// paroles, il ne casse pas l'écran.
    ///
    /// Hors du fil de l'appelant : ouvrir l'asset et décoder ses entrées n'a
    /// rien à faire sur celui de l'écran (P6).
    @concurrent
    static func read(_ url: URL) async -> Lyrics? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.metadata) else { return nil }
        var choice = EmbeddedLyrics.Choice()
        for item in metadata {
            guard !choice.isSettled, !Task.isCancelled else { break }
            guard let carrier = await carrier(of: item) else { continue }
            choice.offer(carrier)
        }
        return choice.result
    }

    /// L'entrée `item` si elle porte des paroles.
    private static func carrier(of item: AVMetadataItem) async -> EmbeddedLyrics.Carrier? {
        switch kind(of: item) {
        case .synced?:
            // AVFoundation ne décode pas `SYLT` : il en rend le corps tel
            // quel, que la lecture ici découpe.
            guard let data = try? await item.load(.dataValue) else { return nil }
            return .sylt(data)
        case .text?:
            guard let text = try? await item.load(.stringValue) else { return nil }
            return .text(text)
        case nil:
            return nil
        }
    }

    private enum Kind { case synced, text }

    /// Les tags ID3 et Vorbis se reconnaissent à leur espace et à leur clé,
    /// pas à leur identifiant : iOS 26.5 n'en donne aucun aux cadres
    /// d'ID3v2.2 (`ULT`, `SLT`), là où iOS 27 rend `id3/ULT` et `id3/SLT`, et
    /// leurs paroles se perdaient (mesuré). L'espace et la clé, eux, sont les
    /// mêmes sur les deux.
    private static func kind(of item: AVMetadataItem) -> Kind? {
        if item.identifier == .iTunesMetadataLyrics { return .text }
        guard let key = item.key as? String else { return nil }
        switch item.keySpace {
        case .id3?:
            if syncedFrames.contains(key) { return .synced }
            return textFrames.contains(key) ? .text : nil
        case vorbis?:
            // Les clés sont rendues en capitales, quelle que soit leur casse
            // dans le fichier (mesuré). La casse est ignorée tout de même : la
            // norme ne la fixe pas.
            return vorbisKeys.contains(key.uppercased()) ? .text : nil
        default:
            return nil
        }
    }

    /// `SYLT` d'ID3v2.3 et v2.4, `SLT` d'ID3v2.2.
    private static let syncedFrames: Set<String> = ["SYLT", "SLT"]

    /// `USLT` d'ID3v2.3 et v2.4, `ULT` d'ID3v2.2.
    private static let textFrames: Set<String> = ["USLT", "ULT"]

    /// L'espace des commentaires Vorbis d'un FLAC, sans constante publique.
    private static let vorbis = AVMetadataKeySpace(rawValue: "vorb")

    /// Les clés des paroles dans un commentaire Vorbis, celles que Media3 lit
    /// sur Android.
    private static let vorbisKeys: Set<String> = ["LYRICS", "UNSYNCEDLYRICS"]
}
