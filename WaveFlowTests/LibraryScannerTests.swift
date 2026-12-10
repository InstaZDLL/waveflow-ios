import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import WaveFlow

/// Le scanner, sur une arborescence fabriquée pour l'occasion.
///
/// Les fichiers audio sont écrits par le test — silence encodé en AAC, puis
/// taggé — plutôt que déposés dans le dépôt : un `.m4a` de fixture serait un
/// binaire opaque, impossible à relire et à modifier, et le tag qu'on veut
/// éprouver n'apparaîtrait nulle part dans le code.
///
/// - Note: exclue du harnais Linux, AVFoundation n'y existant pas.
struct LibraryScannerTests {

    /// MARK: - Énumération

    @Test func readsFilesFromSubdirectoriesAndNamesThemByRelativePath() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "Nayeon/Im Nayeon/pop.m4a", title: "POP!")
        try await root.writeSong(at: "single.m4a", title: "Abbey")

        let songs = await root.scan()

        // Triés par titre, insensible à la casse : c'est le contrat de `scan`.
        #expect(songs.map(\.title) == ["Abbey", "POP!"])
        #expect(songs.map(\.id) == ["single.m4a", "Nayeon/Im Nayeon/pop.m4a"])
    }

    /// Un fichier illisible ne doit pas priver l'utilisateur du reste.
    @Test func skipsWhatItCannotDecodeWithoutLosingTheRest() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "bon.m4a", title: "Bon")
        // Une extension reconnue sur un contenu qui n'a rien d'audio.
        try root.write(Data("ceci n'est pas de l'audio".utf8), at: "menteur.m4a")
        try root.write(Data("notes".utf8), at: "notes.txt")

        let songs = await root.scan()

        #expect(songs.map(\.title) == ["Bon"])
    }

    @Test func ignoresHiddenFiles() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "visible.m4a", title: "Visible")
        try await root.writeSong(at: ".cache.m4a", title: "Caché")

        let songs = await root.scan()

        #expect(songs.map(\.title) == ["Visible"])
    }

    /// MARK: - Tags

    @Test func fallsBackToTheFileNameWhenTheTitleIsMissing() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "Sans tag.m4a", title: nil)

        let songs = await root.scan()

        #expect(songs.map(\.title) == ["Sans tag"])
    }

    /// L'artiste de l'album prime sur l'interprète : sans ça, un album dont
    /// deux titres portent un featuring se scinderait en trois.
    ///
    /// L'interprète est choisi pour qu'aucun repli ne puisse rendre la bonne
    /// réponse : « Wonstein » ne se ramène pas à « Nayeon ». Un test où les
    /// deux tags s'accordent passerait même si celui-ci n'était jamais lu.
    @Test func groupsOnTheAlbumArtistWhenItIsTagged() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(
            at: "a.m4a", title: "A",
            artist: "Nayeon", album: "Im Nayeon", albumArtist: "Nayeon",
        )
        try await root.writeSong(
            at: "b.m4a", title: "B",
            artist: "Wonstein", album: "Im Nayeon", albumArtist: "Nayeon",
        )

        let songs = await root.scan()

        #expect(songs.count == 2)
        #expect(songs.map(\.artist) == ["Nayeon", "Wonstein"])
        #expect(songs.allSatisfy { $0.collectionArtist == "Nayeon" })
        #expect(Set(songs.map(\.albumId)).count == 1)
        #expect(Set(songs.map(\.artistId)).count == 1)
    }

    /// Faute de tag dédié — le cas de la plupart des `.m4a` — l'artiste
    /// principal est déduit du crédit complet.
    @Test func fallsBackToThePrimaryArtistWhenNoAlbumArtistIsTagged() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(
            at: "a.m4a", title: "A",
            artist: "Nayeon", album: "Im Nayeon",
        )
        try await root.writeSong(
            at: "b.m4a", title: "B",
            artist: "Nayeon feat. Wonstein", album: "Im Nayeon",
        )

        let songs = await root.scan()

        // Le crédit complet est conservé, mais c'est « Nayeon » qui regroupe.
        // Compter les identifiants ne suffirait pas : sans repli, les deux
        // morceaux tomberaient sur un artiste vide — donc sur un identifiant
        // unique lui aussi, et le test passerait sans rien avoir éprouvé.
        #expect(songs.map(\.artist) == ["Nayeon", "Nayeon feat. Wonstein"])
        #expect(songs.allSatisfy { $0.collectionArtist == "Nayeon" })
        #expect(Set(songs.map(\.albumId)).count == 1)
        #expect(Set(songs.map(\.artistId)).count == 1)
    }

    /// MARK: - Date d'ajout

    /// La date d'ajout est l'arrivée du fichier dans la bibliothèque, pas sa
    /// création : `FileManager.copyItem`, le Finder et l'application Fichiers
    /// gardent la date de création de l'original. Le fichier est donc daté
    /// de 2020 ici, comme un vieil album importé aujourd'hui — un scanner qui
    /// lirait la date de création le dirait ajouté en 2020.
    @Test func datesASongByItsArrivalNotItsCreation() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "ancien.m4a", title: "Ancien")
        let encodedIn2020 = Date(timeIntervalSince1970: 1_577_836_800)
        let file = root.root.appending(path: "ancien.m4a")
        try FileManager.default.setAttributes([.creationDate: encodedIn2020], ofItemAtPath: file.path)
        // Le décor tient : sans quoi le test passerait aussi sur un scanner qui
        // lirait la date de création.
        #expect(try file.resourceValues(forKeys: [.creationDateKey]).creationDate == encodedIn2020)
        let arrival = try #require(file.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate)
        #expect(arrival != encodedIn2020)

        // Comparée à la métadonnée elle-même, pas à l'horloge : un scanner qui
        // daterait le morceau du scan passerait une borne autour de `Date()`.
        let added = try #require(await root.scan().first?.addedAt)

        #expect(added == arrival)
    }

    /// Le vrai chemin d'import : un fichier déjà présent ailleurs sur
    /// l'appareil, copié par `MusicImporter`. Sur APFS, `copyItem` clone le
    /// fichier, et le clone garde la date de création de l'original ; s'il
    /// gardait aussi sa date d'ajout, un morceau posé dans « Sur mon iPhone »
    /// il y a deux ans et importé aujourd'hui serait dit ajouté il y a deux
    /// ans.
    @Test func datesAnImportedSongByItsImportNotByItsSource() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "source.m4a", title: "Source")
        let elsewhere = root.root.deletingLastPathComponent().appending(path: "Sur mon iPhone")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let source = elsewhere.appending(path: "ancien.m4a")
        try FileManager.default.moveItem(at: root.root.appending(path: "source.m4a"), to: source)
        let sourceAdded = try #require(source.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate)

        // Plus d'une seconde : la date d'ajout se lit à la seconde près.
        try await Task.sleep(for: .milliseconds(1_500))
        #expect(MusicImporter.copy([source], into: root.root).imported == 1)

        let added = try #require(await root.scan().first?.addedAt)

        #expect(added > sourceAdded)
    }

    /// MARK: - Pochettes

    /// Déposée dans le cache et nommée d'après l'album, donc partagée : deux
    /// titres du même album désignent le même fichier — et un scan ultérieur
    /// relit celui qui est là au lieu de l'extraire à nouveau.
    ///
    /// Le partage seul ne prouverait pas la relecture : le nom se déduisant de
    /// l'album, les deux titres pointeraient au même endroit même sans cache.
    /// D'où la seconde passe avec une pochette différente dans les fichiers —
    /// si le fichier gardé change, c'est qu'il a été réécrit.
    @Test func sharesOneArtworkFilePerAlbum() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(
            at: "a.m4a", title: "A",
            artist: "Nayeon", album: "Im Nayeon", albumArtist: "Nayeon", artwork: Fixtures.pngPixel,
        )
        try await root.writeSong(
            at: "b.m4a", title: "B",
            artist: "Nayeon", album: "Im Nayeon", albumArtist: "Nayeon", artwork: Fixtures.pngPixel,
        )

        let songs = await root.scan()

        // Les deux morceaux d'abord : sans ce compte, une pochette unique ne
        // prouverait rien — un seul morceau lu en donnerait autant.
        #expect(songs.count == 2)

        let artworks = Set(songs.compactMap(\.artworkURL))
        #expect(artworks.count == 1)

        let artwork = try #require(artworks.first)
        #expect(FileManager.default.fileExists(atPath: artwork.path))
        #expect(artwork.deletingLastPathComponent().standardizedFileURL == root.artwork.standardizedFileURL)
        #expect(try Data(contentsOf: artwork) == Fixtures.pngPixel)

        // Les mêmes morceaux, une autre pochette embarquée.
        try await root.writeSong(
            at: "a.m4a", title: "A",
            artist: "Nayeon", album: "Im Nayeon", albumArtist: "Nayeon",
            artwork: Fixtures.otherPngPixel,
        )
        try await root.writeSong(
            at: "b.m4a", title: "B",
            artist: "Nayeon", album: "Im Nayeon", albumArtist: "Nayeon",
            artwork: Fixtures.otherPngPixel,
        )

        // Vérifier d'abord que les fichiers ont bien changé, en les extrayant
        // dans un cache neuf. Sans ce témoin, une fixture qui cesserait
        // d'embarquer sa pochette rendrait l'assertion suivante vraie sans que
        // le cache ait rien eu à faire.
        let extracted = try #require(await root.scan(artworkDirectory: root.freshArtworkDirectory()).first?.artworkURL)
        #expect(try Data(contentsOf: extracted) == Fixtures.otherPngPixel)

        // Le cache d'origine, lui, rend toujours la première.
        let rescanned = await root.scan()

        #expect(rescanned.compactMap(\.artworkURL) == [artwork, artwork])
        #expect(try Data(contentsOf: artwork) == Fixtures.pngPixel)
    }

    @Test func leavesArtworkNilWhenTheFileHasNone() async throws {
        let root = try Fixtures()
        defer { root.remove() }

        try await root.writeSong(at: "a.m4a", title: "A")

        let songs = await root.scan()

        // Le morceau doit exister : une fixture illisible rendrait une liste
        // vide, et `first?.artworkURL` serait nul sans que rien n'ait été lu.
        #expect(songs.count == 1)
        #expect(songs.first?.artworkURL == nil)
    }
}

/// Une arborescence temporaire et de quoi la peupler.
///
/// Neuve à chaque test, effacée derrière : aucune dépendance à l'ordre
/// d'exécution, et rien ne traîne dans le conteneur de l'hôte de tests.
private struct Fixtures {

    let root: URL
    let artwork: URL

    /// Un PNG de 1×1 pixel — le plus petit contenu qu'un lecteur de pochettes
    /// acceptera de recopier tel quel.
    static let pngPixel = Data(base64Encoded: """
        iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==
        """)!

    /// Un second, blanc celui-là : de quoi distinguer une pochette relue d'une
    /// pochette réécrite.
    static let otherPngPixel = Data(base64Encoded: """
        iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4//8/AAX+Av4N70a4AAAAAElFTkSuQmCC
        """)!

    init() throws {
        let base = URL.temporaryDirectory.appending(path: UUID().uuidString)
        root = base.appending(path: "Documents")
        artwork = base.appending(path: "Artwork")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
    }

    func scan(artworkDirectory: URL? = nil) async -> [Song] {
        await LibraryScanner.scan(root: root, artworkDirectory: artworkDirectory ?? artwork)
    }

    /// Un cache de pochettes neuf, pour observer ce qu'une extraction produit
    /// sans toucher à celui qu'on veut justement voir intact.
    func freshArtworkDirectory() -> URL {
        root.deletingLastPathComponent().appending(path: "Artwork-\(UUID().uuidString)")
    }

    func write(_ data: Data, at path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        try data.write(to: url)
    }

    /// Écrit un vrai `.m4a` : du silence encodé en AAC, puis remuxé avec ses
    /// tags. En deux temps parce que `AVAudioFile` sait produire le flux mais
    /// pas les métadonnées, et l'export en passthrough les pose sans réencoder.
    func writeSong(
        at path: String,
        title: String?,
        artist: String? = nil,
        album: String? = nil,
        albumArtist: String? = nil,
        artwork: Data? = nil,
    ) async throws {
        let destination = root.appending(path: path)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true,
        )
        // L'export refuse d'écraser : un test qui rejoue un chemin doit
        // pouvoir remplacer le fichier posé au tour précédent.
        try? FileManager.default.removeItem(at: destination)

        let silence = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: silence) }
        try Self.writeSilence(to: silence)

        var items: [AVMetadataItem] = []
        if let title { items.append(Self.item(.commonIdentifierTitle, title as NSString)) }
        if let artist { items.append(Self.item(.commonIdentifierArtist, artist as NSString)) }
        if let album { items.append(Self.item(.commonIdentifierAlbumName, album as NSString)) }
        if let albumArtist {
            items.append(Self.item(.iTunesMetadataAlbumArtist, albumArtist as NSString))
        }
        if let artwork { items.append(Self.item(.commonIdentifierArtwork, artwork as NSData)) }

        let session = try #require(
            AVAssetExportSession(asset: AVURLAsset(url: silence), presetName: AVAssetExportPresetPassthrough),
        )
        session.metadata = items
        try await session.export(to: destination, as: .m4a)
    }

    private static func writeSilence(to url: URL, seconds: Double = 0.4) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 1,
        ])

        let format = file.processingFormat
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        // Le tampon est déjà à zéro : du silence fait un fichier valide, et
        // c'est tout ce que le scanner demande.
        buffer.frameLength = frames

        try file.write(from: buffer)
    }

    private static func item(
        _ identifier: AVMetadataIdentifier,
        _ value: some NSCopying & NSObjectProtocol,
    ) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value
        item.extendedLanguageTag = "und"
        return item
    }
}
