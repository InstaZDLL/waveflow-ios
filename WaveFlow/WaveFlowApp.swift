//
//  WaveFlowApp.swift
//  WaveFlow
//
//  Created by Nayeon Im on 09.08.2026.
//

import SwiftUI

@main
struct WaveFlowApp: App {

    /// Conteneur d'injection manuel, comme l'`AppContainer` d'Android : la
    /// bibliothèque, le lecteur et les playlists vivent aussi longtemps que
    /// l'app, pas le temps d'un écran. Un vrai conteneur (Swinject, Factory…)
    /// plus tard, si le graphe le justifie.
    @State private var libraryStore = LibraryStore(repository: DocumentsMusicRepository())
    @State private var player: PlaybackController
    @State private var playlistStore: PlaylistStore
    @State private var playHistoryStore: PlayHistoryStore
    @State private var dailySuggestionStore = DailySuggestionStore(storage: WaveFlowApp.makeDailyDrawStorage())
    @State private var serverConnection: ServerConnection
    @State private var catalogStore: CatalogStore
    @State private var serverArtwork: ServerArtworkLoader
    @State private var personalData: PersonalDataStore
    @State private var catalogCopy: CatalogCopyStore
    @State private var scrobbles: ScrobbleStore
    @State private var lyrics: LyricsFeed

    /// Playlists et historique viennent de la même ouverture de la base locale
    /// ([LocalDatabase]) : un seul conteneur, et un seul avis s'il ne se relit
    /// pas. D'où cet `init` plutôt qu'une valeur initiale par propriété, qui
    /// ouvrirait la base deux fois.
    init() {
        let stores = Self.makeLocalStores()
        _playlistStore = State(initialValue: stores.playlists)
        _playHistoryStore = State(initialValue: stores.history)
        // Le catalogue lit le serveur avec la session de la connexion : la
        // même, pour qu'un seul rafraîchissement de jeton soit en vol. Le
        // client est sans état et lit la session courante à chaque appel :
        // c'est le store qui, au changement de compte, écarte les réponses
        // demandées pour l'ancien.
        let connection = ServerConnection()
        // Les données personnelles du compte, par le même client : mêmes
        // règles de session, même rafraîchissement de jeton.
        let copyRepository = Self.makeCatalogCopyRepository()
        let personalData = Self.makePersonalData(connection, erasingCopiesIn: copyRepository)
        // La copie du catalogue du compte, que rien ne montre encore : sa
        // relève part à l'ouverture du compte, que `RootView` lui dit.
        _catalogCopy = State(initialValue: CatalogCopyStore(
            source: CatalogClient(connection: connection),
            repository: copyRepository,
            network: NetworkLinkMonitor(),
        ))
        // Relue tout de suite : la relève des données personnelles part au
        // démarrage, une fois la session relue (D10), et pas seulement quand
        // un écran du serveur s'ouvre. Idempotent, comme les appels des
        // écrans qui suivent. Les comptes fermés pour effacer le sont avant
        // que la session relue paraisse (D8 ter) : l'app tuée entre une
        // déconnexion et son effacement, ou un effacement refusé, finit ici.
        #if DEBUG
        if !SonicGallery.isRequested { Self.restore(connection, erasingWith: personalData) }
        #else
        Self.restore(connection, erasingWith: personalData)
        #endif
        _serverConnection = State(initialValue: connection)
        _catalogStore = State(initialValue: CatalogStore { _ in CatalogClient(connection: connection) })
        // Les pochettes aussi : même session, et un seul chargeur pour que
        // deux écrans — ou le lecteur — qui demandent la même empreinte ne la
        // téléchargent qu'une fois.
        let artworkLoader = ServerArtworkLoader(connection: connection)
        _serverArtwork = State(initialValue: artworkLoader)
        // Le lecteur écrit dans l'historique que l'accueil lit : le même store.
        // Ses tickets de flux passent par la même connexion que le catalogue.
        // Il lit et écrit les signets (D29) dans les données personnelles :
        // le même store que les écrans, pour que la pastille Favoris montre
        // aussitôt ce qu'une pause a posé.
        _personalData = State(initialValue: personalData)
        // Les écoutes des morceaux du serveur partent par le même client, sous
        // le compte de la file : le lecteur les note, `RootView` dit le compte
        // ouvert et relance l'envoi au premier plan.
        let scrobbles = Self.makeScrobbles(connection)
        _scrobbles = State(initialValue: scrobbles)
        _player = State(initialValue: PlaybackController(
            history: stores.history,
            streams: StreamResolver(source: Self.streamSource(connection)),
            artwork: Self.artworkSource(artworkLoader),
            personalData: personalData,
            scrobbles: scrobbles,
        ))
        // Les paroles : celles d'un fichier dans le fichier, celles d'un
        // morceau du serveur par la source des tickets — même connexion, et
        // le catalogue d'essai dans la galerie.
        _lyrics = State(initialValue: LyricsFeed(repository: LyricsRepository(
            embedded: Self.embeddedLyrics,
            sidecar: SidecarLyrics.read(nextTo:),
            server: Self.streamSource(connection),
        )))
    }

    var body: some Scene {
        WindowGroup {
            #if DEBUG
            // La galerie des fondations de Sonic : seulement par argument de
            // lancement, jamais depuis l'interface (voir `SonicGallery`).
            if SonicGallery.isRequested {
                SonicGallery(pages: SonicGallery.requestedPages)
                    .environment(player)
                    // Le lecteur lit les favoris et les signets : sans compte
                    // ouvert, il n'en montre aucun. L'écran serveur et le mot
                    // `resume` l'ouvrent sur le compte d'essai.
                    .environment(personalData)
                    .environment(lyrics)
            } else {
                root
            }
            #else
            root
            #endif
        }
    }

    private var root: some View {
        RootView()
            .sonicTheme()
            .environment(libraryStore)
            .environment(player)
            .environment(playlistStore)
            .environment(playHistoryStore)
            .environment(dailySuggestionStore)
            .environment(serverConnection)
            .environment(catalogStore)
            .environment(\.serverArtwork, serverArtwork)
            .environment(personalData)
            .environment(catalogCopy)
            .environment(scrobbles)
            .environment(lyrics)
    }

    /// Les données personnelles du compte : le serveur connecté et leur base
    /// à part (`PersonalData.store`). La galerie n'ouvre ni l'un ni l'autre :
    /// elle n'en lit rien de vrai, et n'a pas à écrire sous un compte réel.
    /// Elle prend celles de son compte d'essai, que son écran serveur ouvre :
    /// le lecteur, qui les reçoit aussi, y trouve ses signets.
    private static func makePersonalData(
        _ connection: ServerConnection,
        erasingCopiesIn copies: any CatalogCopyRepository,
    ) -> PersonalDataStore {
        #if DEBUG
        if SonicGallery.isRequested { return ServerGalleryPage.personalData() }
        #endif
        return PersonalDataStore(
            source: CatalogClient(connection: connection),
            repository: PersonalDatabase.open(),
            catalogCopies: copies,
        )
    }

    /// La base de la copie du catalogue, partagée par sa relève et par
    /// l'effacement d'un compte. La galerie n'ouvre pas la vraie.
    private static func makeCatalogCopyRepository() -> any CatalogCopyRepository {
        #if DEBUG
        if SonicGallery.isRequested { return InMemoryCatalogCopyRepository() }
        #endif
        return SQLiteCatalogCopyRepository()
    }

    /// Les écoutes envoyées au serveur, avec leur file sur disque
    /// (`ScrobbleFile`). La galerie n'écrit pas dans la vraie file, ni
    /// n'envoie quoi que ce soit à un serveur : ses morceaux n'existent nulle
    /// part.
    private static func makeScrobbles(_ connection: ServerConnection) -> ScrobbleStore {
        #if DEBUG
        if SonicGallery.isRequested {
            return ScrobbleStore(destination: InMemoryScrobbleDestination(), storage: InMemoryScrobbleStorage())
        }
        #endif
        return ScrobbleStore(
            destination: CatalogClient(connection: connection),
            storage: ScrobbleFile.standard(),
            network: NetworkReturnMonitor(),
        )
    }

    /// Relit la session, en effaçant d'abord les comptes fermés pour effacer
    /// (D8 ter). Aucun n'est ouvert au lancement : leurs ouvertures valent
    /// zéro, et rien n'abandonne l'effacement.
    private static func restore(_ connection: ServerConnection, erasingWith personalData: PersonalDataStore) {
        connection.restore(resumingErasures: { account in
            personalData.eraseData(of: account, openings: personalData.openings(of: account))
        })
    }

    /// Où le lecteur demande ses tickets de flux : le serveur connecté, ou le
    /// catalogue d'essai quand la galerie Debug est ouverte — elle partage le
    /// lecteur de l'app, et ses morceaux n'existent sur aucun serveur.
    private static func streamSource(_ connection: ServerConnection) -> any CatalogSource {
        #if DEBUG
        if SonicGallery.isRequested { return ServerGalleryPage.streamSource }
        #endif
        return CatalogClient(connection: connection)
    }

    /// Les paroles embarquées d'un fichier : ses tags, ou celles de la file
    /// d'essai quand la galerie Debug est ouverte — ses morceaux n'ont pas
    /// de fichier, ou pas les siens.
    private static var embeddedLyrics: LyricsRepository.FileReader {
        #if DEBUG
        if SonicGallery.isRequested { return GalleryLyrics.read }
        #endif
        return EmbeddedLyricsReader.read
    }

    /// D'où le lecteur tire les pochettes du serveur pour l'écran verrouillé :
    /// le chargeur des écrans, ou le faux de la galerie, dont les empreintes
    /// n'existent sur aucun serveur.
    private static func artworkSource(_ loader: ServerArtworkLoader) -> any ServerArtworkSource {
        #if DEBUG
        if SonicGallery.isRequested { return ServerGalleryPage.artworkSource }
        #endif
        return loader
    }

    /// Le stockage local — playlists et historique d'écoute —, ouvert au
    /// démarrage.
    ///
    /// L'ouverture ne peut pas échouer : [PlaylistPersistence] dégrade par
    /// paliers plutôt que d'empêcher le démarrage, et rédige ce qu'il faut en
    /// dire à l'utilisateur. Refuser de démarrer le forcerait à désinstaller —
    /// donc à perdre `Documents`, et avec lui toute sa musique importée.
    ///
    /// La galerie n'ouvre pas le vrai magasin : elle n'en lit rien, et une
    /// ouverture qui remplacerait un magasin illisible le ferait sans que
    /// l'avis de récupération soit jamais montré — `RootView` n'est pas monté.
    ///
    /// L'avis passe par le store des playlists, qui sait déjà le montrer : la
    /// panne touche les deux, et il les nomme tous deux.
    private static func makeLocalStores() -> (playlists: PlaylistStore, history: PlayHistoryStore) {
        #if DEBUG
        if SonicGallery.isRequested {
            return (
                PlaylistStore(repository: InMemoryPlaylistRepository()),
                PlayHistoryStore(repository: InMemoryPlayHistoryRepository()),
            )
        }
        #endif
        let opening = PlaylistPersistence.open()
        return (
            PlaylistStore(repository: opening.repository, storageNotice: opening.outcome.notice),
            PlayHistoryStore(repository: opening.history),
        )
    }

    /// Où garder le tirage du jour. La galerie ne touche pas au vrai, pour la
    /// même raison que [makeLocalStores()] : elle n'en lit rien, et elle
    /// n'a pas à épingler une suggestion que l'accueil montrerait ensuite.
    private static func makeDailyDrawStorage() -> DailyDrawStorage {
        #if DEBUG
        if SonicGallery.isRequested { return InMemoryDailyDrawStorage() }
        #endif
        return UserDefaultsDailyDrawStorage()
    }
}
