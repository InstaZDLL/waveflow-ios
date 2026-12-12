import Foundation

/// Les pochettes du serveur gardées sur disque, une par empreinte.
///
/// Adressée par son empreinte, une pochette ne change jamais : le serveur la
/// sert en `private, max-age=31536000, immutable`, et remplacer une jaquette
/// change l'empreinte. Un fichier écrit ici n'a donc jamais à être revalidé —
/// relu tant qu'il existe, retéléchargé quand le système l'a effacé. Le
/// dossier est dans `Caches` pour cette raison : le système peut le vider sous
/// pression disque, et c'est voulu.
///
/// Un dossier par serveur : deux comptes du même serveur partagent les
/// fichiers, comme le cache de Coil sur Android (clé = l'URL, donc l'origine
/// et l'empreinte), mais un serveur ne fait jamais afficher un fichier venu
/// d'un autre en annonçant la même empreinte.
///
/// Rien que Foundation : l'image n'est pas décodée ici. Ce qu'on rend est une
/// **URL de fichier**, que `Artwork`, `ArtworkAccent` et, plus tard,
/// l'écran verrouillé lisent comme les pochettes extraites de la bibliothèque locale.
nonisolated struct ArtworkDiskCache: Sendable {

    let directory: URL

    /// Le dossier de l'application : `Caches/ServerArtwork`, à côté de
    /// `Caches/Artwork` où le scan range les pochettes locales.
    static let standard: ArtworkDiskCache = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return ArtworkDiskCache(directory: base.appendingPathComponent("ServerArtwork", isDirectory: true))
    }()

    /// L'empreinte telle qu'on peut l'employer, ou `nil`.
    ///
    /// Le serveur émet des empreintes BLAKE3 en hexadécimal ; on accepte plus
    /// large — lettres et chiffres ASCII, `-` et `_`, 128 signes au plus — mais
    /// jamais un `/`, un `.` ou un `%` : l'empreinte devient à la fois un
    /// segment du chemin de la requête et un nom de fichier, et `../albums`
    /// désignerait une autre route ou un autre fichier. Sans empreinte
    /// utilisable, pas de pochette — et pas de requête pour un 404.
    static func validHash(_ hash: String?) -> String? {
        guard let hash, !hash.isEmpty, hash.utf8.count <= 128,
              hash.utf8.allSatisfy(Self.isHashByte)
        else { return nil }
        return hash
    }

    /// Le fichier où vit la pochette `hash` de `server`, qu'il existe ou non.
    /// `hash` doit être passé par [validHash].
    func fileURL(hash: String, server: URL) -> URL {
        directory
            .appendingPathComponent(Self.folder(for: server), isDirectory: true)
            .appendingPathComponent(hash, isDirectory: false)
    }

    /// Le fichier de la pochette, s'il est déjà là.
    func existingFile(hash: String, server: URL) -> URL? {
        let url = fileURL(hash: hash, server: server)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Écrit la pochette et rend son fichier.
    ///
    /// L'écriture est atomique : une lecture concurrente — une autre ligne,
    /// plus tard l'écran verrouillé — voit l'ancien état ou le fichier complet, jamais
    /// une image tronquée qu'elle prendrait pour illisible.
    @discardableResult
    func store(_ data: Data, hash: String, server: URL) throws -> URL {
        let url = fileURL(hash: hash, server: server)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Le nom du dossier d'un serveur : son origine entière, schéma et port
    /// compris, échappée signe par signe. L'échappement est injectif — le
    /// `%` lui-même est échappé —, donc deux origines ne partagent jamais un
    /// dossier, là où remplacer la ponctuation par `_` confondrait
    /// `a-b.fr` et `a_b.fr`.
    ///
    /// Un nom de fichier tient en 255 octets (APFS comme ext4), et chaque
    /// point d'un hôte en coûte trois une fois échappé : un hôte valide de
    /// 245 signes donne 265 octets, `createDirectory` lève et chaque
    /// affichage retéléchargerait sans jamais rien garder. Au-delà, le nom
    /// devient `_` suivi de l'empreinte FNV-1a 64 bits de l'origine — `_`
    /// n'apparaît jamais dans l'échappement, donc ce nom ne rencontre aucune
    /// origine courte, et les noms qui tenaient restent ceux d'avant. Deux
    /// origines démesurées pourraient se confondre : le risque est
    /// négligeable, et CryptoKit n'existe pas dans le harnais Linux.
    private static func folder(for server: URL) -> String {
        var folder = ""
        for byte in server.absoluteString.utf8 {
            if isAlphanumeric(byte) {
                folder.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                folder += String(format: "%%%02X", byte)
            }
        }
        guard folder.utf8.count > maxNameLength else { return folder }
        let digest = fnv1a64(server.absoluteString.utf8)
        let hex = String(digest, radix: 16)
        return "_" + String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// La longueur maximale d'un nom de fichier, en octets.
    private static let maxNameLength = 255

    private static func fnv1a64(_ bytes: String.UTF8View) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "A")...UInt8(ascii: "Z"):
            true
        default:
            false
        }
    }

    private static func isHashByte(_ byte: UInt8) -> Bool {
        isAlphanumeric(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_")
    }
}
