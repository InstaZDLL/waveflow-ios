# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Contexte machine

Le dépôt se développe en semaine depuis **Linux**, sans Mac : pas d'`xcodebuild`, pas de SDK iOS.
Une toolchain Swift complète est en revanche installée (swiftly, **Swift 6.3.3**), et elle couvre
une part réelle du code.

**Vérifiable localement** — tout ce qui ne dépend que de Foundation :

| Module | Linux |
|---|---|
| `Foundation`, `Observation`, `Testing`, `XCTest` | disponible |
| `SwiftUI`, `AVFoundation`, `MediaPlayer`, `UIKit`, `CryptoKit`, `UniformTypeIdentifiers` | absent |

Concrètement : tout `WaveFlow/Model/`, plus `AppPaths`, `MusicRepository`, `PlaylistRepository`,
`InMemoryPlaylistRepository`, l'historique d'écoute hors SwiftData (`PlayHistoryRepository`,
`InMemoryPlayHistoryRepository`, `PlayHistoryStore`), la suggestion du jour (`DailyDrawStorage`,
`DailySuggestionStore`), `DurationFormat`, `Labels`, les jetons de Sonic (`UI/Sonic/SonicPalette.swift`),
la recette de la nappe du lecteur (`UI/Player/Atmosphere.swift`), la place de la pastille
sous le sillage (`UI/Components/SillageRules.swift`), la respiration du symbole
(`UI/Components/SymbolBreath.swift`), les libellés de la file
(`UI/Player/QueueText.swift`), les règles des écrans de parcours (`UI/Library/LibraryRules.swift`,
`UI/Browse/CollectionRules.swift` : ordres proposés, comptes, repli de l'en-tête) et celles de l'accueil
(`UI/Home/HomeRules.swift` : salutation, blocs montrés, étagères ; `UI/Settings/ThemeChoice.swift`),
le faux catalogue distant (`InMemoryCatalogSource`) et la lecture des réponses du catalogue
(`Server/CatalogPayload.swift`, avec `ServerError` dont il dépend), le store de l'écran du
catalogue et ses règles (`UI/Server/CatalogStore.swift`, qui importe `Observation` lui-même ;
`UI/Server/CatalogRules.swift` : pied de liste, chargement anticipé, pages fermées), les règles
des favoris, des notes, de « Reprendre » et de l'historique du serveur
(`UI/Server/PersonalRules.swift`), les fiches des favoris
(`UI/Server/FavoriteCards.swift`), les règles des playlists du serveur
(`UI/Server/ServerPlaylistRules.swift`) et ses playlists intelligentes
(`UI/Server/SmartPlaylists.swift`, qui importe `Observation` lui-même), ses liens de partage
(`UI/Server/ShareLinks.swift`, qui importe `Observation` lui-même), la file laissée ailleurs
(`UI/Server/LeftQueueOffer.swift`, qui importe `Observation` lui-même), le cache
disque des pochettes du serveur et leurs chargements partagés (`Server/ArtworkDiskCache.swift`,
`Server/SharedLoads.swift`), le résolveur des tickets de flux du lecteur
(`Playback/StreamResolver.swift`), le suivi des signets au lecteur
(`Playback/PlayerBookmarks.swift`, ses seuils dans `Model/BookmarkRules.swift`), l'envoi de sa file
(`Playback/PlayerQueueReports.swift`), et le socle des données personnelles du serveur
(`Data/PersonalDataRepository.swift`, `Data/PersonalDataStore.swift`, qui importe `Observation`
lui-même, `Data/InMemoryPersonalDataSource.swift`, `Server/SyncPayload.swift` ; ses types sont dans
`Model/`), avec l'enregistrement de la session et ses fermetures pour effacer
(`Server/SessionRecord.swift`, qui dépend de `ServerAddress` et `ServerSession`), et la file
des écoutes envoyées au serveur (`Data/ScrobbleStore.swift`, qui importe `Observation` lui-même,
`Data/ScrobbleStorage.swift`, son vrai fichier compris, `Data/InMemoryScrobbleDestination.swift` ;
ses types dans `Model/Scrobbles.swift`), et les paroles
et la minuterie hors AVFoundation (`Data/LyricsRepository.swift`, `Data/SidecarLyrics.swift`,
`Server/LyricsPayload.swift`, `UI/Player/LyricsRules.swift`, `UI/Player/LyricsFeed.swift` et
`Playback/SleepTimer.swift`, ces deux derniers important `Observation` eux-mêmes ; leurs types
sont dans `Model/`), et la copie du catalogue hors de sa vraie base
(`Data/CatalogCopyRepository.swift`, `Data/InMemoryCatalogCopyRepository.swift`,
`Data/CatalogCopyStore.swift`, qui importe `Observation` lui-même, `Data/CatalogCopyRound.swift`,
`Data/CatalogSurveyConsent.swift`, `Data/NetworkLink.swift`, `Server/CatalogCopyPayload.swift` ; ses
types dans `Model/CatalogCopy.swift` et `Model/CatalogSurveyVolume.swift`), se typecheckent et **s'exécutent** ici. C'est exactement le périmètre des deux premiers
tests prioritaires du README (`Grouping`, `DurationFormat`) — ils peuvent être écrits et vérifiés
sans Mac.

Restent hors de portée : `LibraryScanner` (AVFoundation + CryptoKit), `PlaybackController` — mais
plus la file de lecture, extraite dans `Model/PlaybackQueue.swift` justement pour être vérifiable
ici —, tout `UI/` sauf
les fichiers ci-dessus, `MusicImporter` (`startAccessingSecurityScopedResource` n'existe pas
dans swift-corelibs-foundation), et `LibraryStore` (`@Observable` exige un `import Observation`
explicite hors iOS, où SwiftUI le réexporte). Pour ces fichiers : relire attentivement, ne jamais
affirmer qu'un build a été vérifié, et laisser trancher la CI macOS.

### Typecheck local

```bash
swiftc -typecheck -swift-version 5 -default-isolation MainActor \
  WaveFlow/Model/*.swift WaveFlow/Data/AppPaths.swift \
  WaveFlow/Data/MusicRepository.swift WaveFlow/Data/PlaylistRepository.swift \
  WaveFlow/Data/InMemoryPlaylistRepository.swift \
  WaveFlow/Data/PlayHistoryRepository.swift WaveFlow/Data/InMemoryPlayHistoryRepository.swift \
  WaveFlow/Data/InMemoryCatalogSource.swift \
  WaveFlow/Server/ServerError.swift WaveFlow/Server/CatalogPayload.swift \
  WaveFlow/Server/ArtworkDiskCache.swift WaveFlow/Server/SharedLoads.swift \
  WaveFlow/UI/DurationFormat.swift WaveFlow/UI/Labels.swift \
  WaveFlow/UI/Sonic/SonicPalette.swift WaveFlow/UI/Player/Atmosphere.swift \
  WaveFlow/UI/Player/QueueText.swift \
  WaveFlow/UI/Library/LibraryRules.swift WaveFlow/UI/Browse/CollectionRules.swift \
  WaveFlow/UI/Home/HomeRules.swift WaveFlow/UI/Settings/ThemeChoice.swift \
  WaveFlow/UI/Server/CatalogRules.swift WaveFlow/UI/Server/CatalogStore.swift \
  WaveFlow/UI/Server/PersonalRules.swift WaveFlow/UI/Server/FavoriteCards.swift \
  WaveFlow/UI/Server/ServerPlaylistRules.swift WaveFlow/UI/Server/SmartPlaylists.swift \
  WaveFlow/UI/Server/ShareLinks.swift WaveFlow/UI/Server/LeftQueueOffer.swift \
  WaveFlow/Playback/StreamResolver.swift WaveFlow/Playback/PlayerBookmarks.swift \
  WaveFlow/Playback/PlayerQueueReports.swift \
  WaveFlow/Data/PersonalDataRepository.swift WaveFlow/Data/PersonalDataStore.swift \
  WaveFlow/Data/InMemoryPersonalDataSource.swift WaveFlow/Server/SyncPayload.swift \
  WaveFlow/Server/SessionRecord.swift WaveFlow/Server/ServerAddress.swift \
  WaveFlow/Server/ServerSession.swift \
  WaveFlow/Data/ScrobbleStorage.swift WaveFlow/Data/ScrobbleStore.swift \
  WaveFlow/Data/InMemoryScrobbleDestination.swift \
  WaveFlow/Data/LyricsRepository.swift WaveFlow/Data/SidecarLyrics.swift \
  WaveFlow/Server/LyricsPayload.swift WaveFlow/UI/Player/LyricsRules.swift \
  WaveFlow/UI/Player/LyricsFeed.swift WaveFlow/Playback/SleepTimer.swift \
  WaveFlow/UI/Components/SillageRules.swift WaveFlow/UI/Components/SymbolBreath.swift \
  WaveFlow/Data/CatalogCopyRepository.swift WaveFlow/Data/InMemoryCatalogCopyRepository.swift \
  WaveFlow/Data/CatalogCopyStore.swift WaveFlow/Data/CatalogCopyRound.swift \
  WaveFlow/Data/CatalogSurveyConsent.swift \
  WaveFlow/Data/NetworkLink.swift WaveFlow/Server/CatalogCopyPayload.swift
```

Les deux drapeaux reproduisent les réglages du projet Xcode (`SWIFT_VERSION = 5.0`,
`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`) : sans eux, les diagnostics d'isolation divergent de
ceux de la vraie compilation.

### Exécuter les tests sans Mac

```bash
cd Tools/LinuxHarness && swift test
```

`Tools/LinuxHarness/` est un package SwiftPM dont les sources sont des **liens symboliques relatifs**
vers le dépôt — rien n'est dupliqué. Le target s'appelle `WaveFlow`, donc le `@testable import
WaveFlow` des tests est le même sous Xcode et ici, et `Tests/WaveFlowTests` pointe sur le dossier de
tests du projet : un test ajouté est pris automatiquement des deux côtés.

Ce package ne construit **jamais** l'application, et Xcode l'ignore (`Tools/` est hors du groupe
synchronisé `WaveFlow/`). Pour faire entrer un fichier de plus dans le périmètre, ajouter un lien :

```bash
ln -s ../../../../WaveFlow/Model/Playlist.swift Tools/LinuxHarness/Sources/WaveFlow/
```

Un test qui dépendrait d'un framework Apple casserait ce package : l'exclure du target et le laisser
à la CI macOS.

## Commandes Xcode (macOS uniquement)

```bash
# Build simulateur (aucune équipe de signature nécessaire)
xcodebuild -project WaveFlow.xcodeproj -scheme WaveFlow \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build

# Tests unitaires — les tests UI sont volontairement exclus (lents, redondants)
xcodebuild test -project WaveFlow.xcodeproj -scheme WaveFlow \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -skip-testing:WaveFlowUITests

# Une seule suite
xcodebuild test -project WaveFlow.xcodeproj -scheme WaveFlow \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:WaveFlowTests/NomDeLaSuite

# Un seul test — les parenthèses sont obligatoires en Swift Testing
xcodebuild test -project WaveFlow.xcodeproj -scheme WaveFlow \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:'WaveFlowTests/NomDeLaSuite/nomDuTest()'
```

⚠️ Sans les parenthèses, le sélecteur ne correspond à rien : `xcodebuild` n'exécute **aucun test**
et rend malgré tout `** TEST SUCCEEDED **`. Toujours vérifier qu'une ligne `Test case '…' passed`
apparaît avant de conclure qu'un test est vert.

```bash
# Build pour un iPhone, sans signer : rien à installer, mais il attrape ce qui
# ne compile que pour le simulateur
xcodebuild -project WaveFlow.xcodeproj -scheme WaveFlow \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

La CI résout la version d'Xcode et l'UDID du simulateur à l'exécution : ne jamais y coder en dur un
nom de simulateur ni un chemin `/Applications/Xcode*.app`.

Pas de linter local (SwiftLint tourne côté CodeRabbit, pas dans le dépôt), pas de gestionnaire de
paquets — zéro dépendance externe.

## Architecture

Portage d'[waveflow-android](https://github.com/InstaZDLL/waveflow-android). Beaucoup de commentaires
du code expliquent *pourquoi* une pièce Android a été traduite ainsi ; les lire avant de refactorer.

**Flux de données** — une seule direction, un seul scan :

```
Documents/ ──DispatchSource(600 ms debounce)──▶ DocumentsMusicRepository
                                                     │ AsyncThrowingStream<[Song]>
                                                     ▼
                                              LibraryStore (@MainActor, app-scoped)
                                                     │ Library (struct immuable)
                                                     ▼
                                    RootView ──environment──▶ écrans SwiftUI
                                                     │
                                              PlaybackController (@MainActor)
```

- **DI manuelle** : `WaveFlowApp` détient les deux seuls objets long-vivants (`LibraryStore`,
  `PlaybackController`) et les injecte via `.environment(...)`. Un nouvel écran **lit** ces deux-là ;
  il ne crée jamais son propre flux — ce serait un second scan complet du dossier.
- **`Library` est immuable et recalculée à chaque émission** : `albums`, `artists`, `songsByID` et
  chaque ordre que propose la bibliothèque sont dérivés dans `init` (pas de `lazy` : une `struct`
  `Sendable` n'a pas de mémoïsation sûre), que `LibraryStore` lance hors du fil principal
  (`Library.loaded`). Toute propriété dérivée coûteuse doit donc être calculée là, pas dans une
  propriété calculée lue à chaque tic du lecteur.
- **`MusicRepository` reste storage-agnostique** : la sync serveur WaveFlow arrivera comme une
  seconde implémentation. Rien de spécifique au dossier `Documents` ne doit fuiter hors de
  `DocumentsMusicRepository` / `LibraryScanner`.
- **`WaveFlow/Model/` est du domaine pur** : ni AVFoundation, ni système de fichiers, ni réseau.

**Concurrence** — `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` avec
`SWIFT_APPROACHABLE_CONCURRENCY` (langage mode 5, chaîne Swift 6.2) : tout est implicitement sur le
main actor sauf mention contraire. D'où le `nonisolated` explicite un peu partout sur le modèle, le
scanner et le repository — c'est ce qui les autorise à traverser les frontières d'acteur. Ne retire
jamais ce réglage du `.pbxproj`, tout le code en dépend.

**Points sensibles du domaine**, chacun protégé par un choix délibéré :

- *Identifiants dérivés* — iOS ne fournit aucun ID média (pas de `MediaStore`). `Song.id` est le
  chemin relatif à `Documents` (pas l'URL absolue : le conteneur change d'UUID à chaque
  réinstallation) ; `albumId`/`artistId` viennent des tags normalisés (`groupingKey`, insensible à la
  casse et aux accents). Ces clés servent aussi de nom de fichier au cache de pochettes — les changer
  invalide le cache et casse la navigation.
- *Tags du monde réel* — la plupart des `.m4a` n'ont pas d'`albumArtist` (`aART`) et entassent les
  invités dans `artist`. `String.primaryArtist` découpe le crédit (virgule, `feat.`, `ft.`… mais ni
  `&` ni `/` : Simon & Garfunkel, AC/DC) pour éviter qu'un EP avec deux featurings n'éclate en trois
  albums. Tout tag manquant doit avoir un repli explicite ; un fichier illisible est ignoré, jamais
  remonté en erreur pour toute la bibliothèque.
- *Tri commun* — titres, albums et artistes se rangent par `SharedSort.swift`, la règle du bureau et
  d'Android (`bibliotheque-unifiee.md`, U8 à U10) : ni casse ni accents, l'article d'un album ou
  d'un artiste écarté (« The Beatles » à B, « A-ha » après « Abba »), une valeur absente en dernier,
  l'identifiant à égalité. Jamais `localizedCaseInsensitiveCompare` pour ces listes : celles du
  serveur s'y mêleront, et l'ordre ne doit pas dépendre de la langue de l'appareil. Les playlists,
  que l'utilisateur nomme, gardent le tri de sa langue.
- *Scan borné* — `LibraryScanner` maintient une fenêtre de 6 `AVURLAsset` ouverts au plus (les
  descripteurs de fichiers sont finis). `DocumentsMusicRepository` sérialise les scans sous `NSLock`
  et rejoue un scan différé plutôt que d'en lancer deux en parallèle (résultats dans le désordre).
- *File de lecture tenue à la main* — `PlaybackQueue` garde les morceaux + un tableau `order` (ordre
  de traversée, permuté en aléatoire) plutôt qu'un `AVQueuePlayer`, qui n'expose pas l'ordre dont
  aléatoire / répétition / « précédent » ont besoin. C'est une `struct` du domaine, sans
  AVFoundation : elle ne joue rien, elle rend un `PlaybackStep` que `PlaybackController` traduit en
  commandes — c'est ce qui la rend testable sans simulateur. Le tirage aléatoire du morceau de
  départ reste chez l'appelant (`playShuffled`) pour que la file demeure déterministe.
  Elle est générique : le lecteur y range des `QueueTrack` (`Model/QueueTrack.swift`), un
  fichier de l'appareil **ou** un morceau du serveur, jamais les deux dans une même file ;
  `currentSong` ne rend que le premier, et tout ce qui retient des morceaux par identifiant
  lit `localSong`, jamais la piste elle-même ; le compte d'écoute suit `id`, dont le cas dit
  où l'écoute va.
  Pas de `MediaSessionService` ici :
  `UIBackgroundModes: audio` maintient l'app en vie et `MPNowPlayingInfoCenter` /
  `MPRemoteCommandCenter` sont alimentés à la main — ils doivent rester cohérents avec l'état réel du
  lecteur après chaque commande.
- *Les données de l'accueil* — la **date d'ajout** d'un morceau est l'`addedToDirectoryDate` de
  son fichier, pas sa date de création, que `FileManager.copyItem` (et donc l'import) recopie de
  l'original ; la copie de l'import, elle, est bien datée de son arrivée (mesuré sur APFS, test
  à l'appui). Illisible, elle vaut `nil` et le morceau passe en fin de tri « ajout récent ». Une
  restauration de sauvegarde ou une migration d'appareil peut donner la même date à toute la
  bibliothèque : défaut connu, non corrigé.
  L'**historique d'écoute** (une entrée par morceau : compte et dernière date) partage la base
  SwiftData des playlists (`LocalDatabase`, fichier `Playlists.store` — ne pas le renommer, ce
  serait perdre les playlists des installations existantes) et suit donc sa dégradation par
  paliers. Une écoute, c'est 20 s du morceau parcourues en lecture, sauts exclus
  (`ListeningTally`, le seuil d'Android). Il suit l'identifiant de file (`QueueTrack.ID`) :
  un fichier va à l'historique de l'appareil, un morceau du serveur au serveur **seulement**
  (`ScrobbleStore`), jamais aux deux. `PlaybackController` l'alimente, avec le
  `PlayHistoryStore` que `WaveFlowApp` lui passe à la construction : `start(_:at:)` à
  chaque item chargé et à la répétition d'un morceau (une autre écoute, comme la transition
  `REPEAT` de Media3), `observe(position:)` à chaque tic de l'observateur périodique. Tout saut
  passe par `seek(to:)` — barre, « précédent » qui rembobine (un saut, pas une nouvelle écoute,
  comme sur Android), fin de file, écran verrouillé —, qui l'encadre de `seekRequested(to:)` et
  `seekFinished(_:at:)` : `seek` est asynchrone, et un tic de l'ancien endroit livré avant
  l'achèvement ferait passer chaque petit saut en avant pour de la lecture. Un nouveau chemin
  de saut qui contournerait `seek(to:)` rouvrirait ce défaut. La **suggestion du jour** est
  l'algorithme d'Android (lui-même celui du bureau) au bit près : mêmes vecteurs de test, même tirage `splitmix64`, mêmes
  règles S1–S26 de `../waveflow-android/docs/suggestion-du-jour.md`, sans la source serveur.
- *Identité des vues SwiftUI* — le mini-lecteur s'allume par `tabViewBottomAccessory(isEnabled:)`
  (iOS 26.1), jamais en posant le modificateur dans une autre branche : cela changeait l'identité du
  `TabView` au premier morceau lancé, et la requête de la recherche comme le défilement de la
  bibliothèque, tenus par les écrans, repartaient de zéro. Les `NavigationPath` des onglets, la
  sélection d'onglet et la pastille ouverte de la bibliothèque avec ses tris (`LibraryCategory`,
  `LibrarySortChoices`) vivent tout de même dans `RootView` : passer côté serveur retire les onglets
  de la hiérarchie, et le retour les ramènerait sinon à leur racine.
- *Navigation* — trois onglets, comme Android : Accueil, choisi au lancement, Bibliothèque
  (pastilles Albums · Artistes · Titres · Playlists) et Recherche (`Tab(role: .search)`). Les
  étagères de l'accueil ouvrent la pastille correspondante de la bibliothèque ; les réglages
  (thème, serveur, version) sont une page de la pile de l'accueil. Les pages d'album,
  d'artiste et de playlist s'ouvrent par `BrowseRoute` dans une `BrowseStack`, qui pose `openRoute`
  dans l'environnement : un menu de ligne (« Voir l'album ») ouvre une page sans recevoir la pile.
  Côté serveur, l'écran est unique, sans onglets : sa pile ne connaît que `RemoteRoute`
  (`openRemoteRoute`), jamais `BrowseRoute` — aucune pile ne mêle l'appareil et le serveur.

## Serveur WaveFlow (`WaveFlow/Server/`)

Le serveur est une **source distante séparée**, jamais fusionnée avec la bibliothèque locale :
RFC-003 l'interdit explicitement, et rapprocher un fichier local d'une piste distante se fait par
hash BLAKE3 complet exact (RFC-004, encore `Proposed`). Une seconde implémentation de
`MusicRepository` alimentera donc un second store, pas la même `Library`.

**`http://` n'est permis que sur le réseau local** : une adresse Internet exige `https://`.
Plus strict qu'Android, qui autorise tout le trafic en clair ; décidé par l'utilisateur.
`Info.plist` ne porte que `NSAllowsLocalNetworking` : jamais `NSAllowsArbitraryLoads` ni ses
variantes, aucune exception de domaine. Mesuré au simulateur sous iOS 26.5 et 27.2, `URLSession`
et `AVPlayer` suivent la même règle. ATS laisse passer les IP privées (RFC 1918, `169.254`, `fd…`,
`fe80::`), les noms en `.local` et les noms sans point — pour ces noms, seul ce laissez-passer est
vu : le simulateur n'a pas pu les résoudre. Il refuse une IP publique, un nom à points hors
`.local` (`nas.lan`, même s'il mène à une IP privée) et les `100.64.0.0/10` d'un VPN comme
Tailscale, avant toute résolution (`NSURLErrorAppTransportSecurityRequiresSecureConnection` ;
`AVPlayer` l'enveloppe dans `AVFoundationErrorDomain` -11800).

**Le serveur se vérifie avant que le navigateur s'ouvre** (`ServerConnection.signIn`,
`AuthClient.reach`) : le navigateur système est hors de ces réglages, et laisserait taper un mot de
passe en clair avant que l'échange du code échoue. La requête est `GET /health`, publique, sans
jeton ni cookie, dix secondes au plus sans réponse. Toute réponse HTTP suffit, quel que soit son
statut ; une redirection aussi, jamais suivie, que l'échange refusera. Un refus d'ATS se dit avec
quoi faire, toute autre panne par « Serveur injoignable », et le navigateur reste fermé. L'écran
fermé abandonne la vérification (`abandonCheck`), jamais un navigateur déjà ouvert. C'est aussi
cette requête, et non l'échange dont le code ne sert qu'une fois, qui fait naître la demande
d'accès au réseau local (`NSLocalNetworkUsageDescription`) : elle ne paraît que sur un appareil, et
iOS peut refuser la requête avant la réponse (TN3179) ; ses essais sont dans
`docs/appareil-reel.md`.

Quatre règles du contrat qui ne se devinent pas en lisant le code :

- **Ce qu'on enregistre est l'origine**, jamais `…/api/v2` — sinon les requêtes partent vers
  `/api/v2/api/v2/…` et rendent des 404 qui ne désignent pas leur cause. `ServerAddress` corrige à
  la saisie.
- **Ne jamais brancher sur le statut 409 seul.** Il porte deux codes aux reprises opposées :
  `conflict` veut un nouvel identifiant d'opération, `cursor_expired` veut jeter la projection
  locale et repartir d'un instantané complet. `ServerError` les sépare dès la lecture.
- **Un code d'autorisation est consommé par sa première requête, même ratée.** Relancer le flux
  d'autorisation, jamais rejouer le code.
- **L'authentification ne suit aucune redirection.** Sur un 307 ou un 308, `URLSession`
  renverrait le corps tel quel — jeton de rafraîchissement, code et vérificateur — à l'adresse
  désignée. `AuthClient` et `CatalogClient` partagent `RedirectRefusal` ; l'échange et le
  renouvellement lèvent `ServerError.redirected`, qui n'est pas un refus de la session : la
  connexion reste, et une écriture en file ne compte pas l'essai. Seul l'écran de connexion le
  dit, en demandant de vérifier l'adresse. Un `logout` redirigé n'est pas suivi non plus, et se
  tait comme tout échec.

Documentation de référence dans le dépôt frère `../waveflow-server` : `docs/guides/api-v2-guide.md`,
`docs/rfcs/RFC-003-waveflow-sync-v2.md` et `docs/rfcs/RFC-004-local-server-reconciliation.md`.

**Le catalogue distant** se lit par `CatalogSource` (`Model/`), jamais par `MusicRepository` :
des types à part (`RemoteAlbum`, `RemoteArtist`, `RemoteSong` et leurs détails, dans
`Model/RemoteCatalog.swift`), aucun `Song` ni `Library`. Le client réel est `CatalogClient`, le
faux `InMemoryCatalogSource` (aperçus, galerie, tests), qui pagine, trie et refuse comme le
serveur. Les listes sont paginées par le serveur (`offset`/`limit`, pages de 50 comme Android,
422 au-delà de 500) **sans total** : une page courte est la seule fin, règle tenue par
`CatalogPaging`, qui ignore aussi la réponse à une demande d'avant une remise à zéro (un autre
compte). Sur un 401, `CatalogClient` périme le jeton refusé (`ServerConnection.expireAccessToken`),
renouvelle la session et rejoue **une** fois ; un second 401 remonte, et un renouvellement
refusé fait oublier la connexion comme ailleurs. Il lit l'adresse et le jeton d'une seule
lecture (`validConnection()`), et une requête dont le serveur ou le compte change pendant qu'elle
court — déconnexion comprise — devient une annulation, quelle qu'en soit l'issue : ni la réponse,
ni le refus, ni l'échec du renouvellement n'appartiennent au nouveau compte, et un refus tardif
ne lance pas son rafraîchissement. Les écrans n'envoient aucun `library_id` : le serveur rend tout
ce que le compte voit ; seule la copie du catalogue lit une bibliothèque à la fois.

**Les pochettes du serveur** passent par `ServerArtworkLoader`, construit une fois par
`WaveFlowApp` sur la même `ServerConnection` et posé dans l'environnement (`\.serverArtwork`,
protocole `ServerArtworkSource`). Toujours `GET /api/v2/artwork/{hash}` par **empreinte**, jamais
par identifiant d'entité : servie en `immutable`, elle n'a jamais à être revalidée, et un album
et ses pistes la partagent. Sans empreinte utilisable — absente, ou qui sortirait de son segment
(`ArtworkDiskCache.validHash` : lettres, chiffres, `-`, `_`) —, aucune requête. Le chargeur rend
une **URL de fichier** dans `Caches/ServerArtwork/<origine>/<empreinte>` (`ArtworkDiskCache`, un
dossier par serveur, que le système peut vider ; l'origine y est échappée, et passe à `_` suivi de
son empreinte FNV-1a quand le nom dépasserait les 255 octets d'un nom de fichier), lue telle quelle par `Artwork`, `ArtworkAccent`
et l'écran verrouillé (`PlaybackController`, qui reçoit le même chargeur de `WaveFlowApp`) : `await loader.file(for: hash, expecting: account)` pour charger, `cachedFile(for:)` pour ce
qui est déjà sur disque sans attendre. `account` est le compte dont vient l'empreinte — celui de la
file pour le lecteur, celui de l'environnement (`\.catalogAccount`) pour `RemoteArtwork` — : le
chargeur le compare à son titulaire à l'instant où il le lit, et ne demande rien s'ils diffèrent.
La connexion change avant que ceux qui la suivent (`onChange` de `RootView`) l'apprennent : c'est
le seul point où l'empreinte d'un compte ne peut pas partir chez un autre. `nil` ne contrôle rien. Ses règles sont celles de `CatalogClient` — jeton et
adresse d'une lecture, un 401 renouvelé et rejoué une fois, une réponse arrivée sous un autre
titulaire (`ArtworkScope` : serveur et compte) ou après une déconnexion jamais rendue, un refus
tardif sans rafraîchissement —, sauf que tout échec (réseau, refus, 404, corps qu'ImageIO ne
reconnaît pas comme une image, qui n'est alors pas gardé) rend `nil`, sans message. ImageIO ne
détecte pas une image coupée en route ni corrompue au-dedans (mesuré) : `isDecodableImage` n'en
promet rien. Un téléchargement par titulaire et
par empreinte (`SharedLoads`) : chaque demande qui part (ligne sortie de l'écran) rend la main
tout de suite, et le téléchargement s'annule avec la dernière. Pas de cache mémoire d'images :
`AsyncImage` décode le fichier hors du fil principal, comme pour les pochettes locales.

**Côté interface**, la source est un mode et non un filtre : `RootView` montre les onglets locaux
**ou** l'écran serveur, jamais les deux mêlés, et `MusicSource` vit dans l'environnement pour que
le sélecteur soit lisible depuis chaque écran racine. La connexion passe par
`ASWebAuthenticationSession` (`@Environment(\.webAuthenticationSession)`), qui présente le
navigateur système sans que l'application ait à fournir de contexte — et sans qu'aucun mot de
passe ne traverse un champ qu'elle contrôle.

Connecté, **l'écran serveur est unique** : le catalogue (`ServerCatalogScreen`), sans barre
d'onglets, avec ses pages d'album, d'artiste et de playlist et la page du compte dans sa pile. `RootView` tient
cette pile et la pastille ouverte, comme celles des onglets, et passe le compte de la session
(serveur et utilisateur, pas le jeton) au `CatalogStore`, construit une fois par `WaveFlowApp` sur
`CatalogClient` : un changement de compte vide tout et repart de la première page. Une page
d'album ou d'artiste porte son serveur d'origine et se ferme plutôt que de demander son
identifiant à un autre. Chaque pochette des écrans du serveur passe par `RemoteArtwork(hash:)`, qui résout
l'empreinte en fichier et le passe au composant habituel (`AlbumTile`, `ArtistPortrait`,
`TrackRow`, `CollectionPage`, nappe comprise) ; sa tâche vit avec la vue, et une pochette
chargée sous un autre titulaire ou pour une autre empreinte ne s'affiche pas. Le mini-lecteur y reste, posé en bas par `floatingMiniPlayer` dans le verre natif : il
n'y a pas de barre d'onglets pour le porter, et le `TabView` local garde son identité.

**Les favoris et les notes** (D23 à D28 d'Android, qui font foi) ne visent que les entités du
serveur, et ne s'offrent que sur une vue prête du compte que l'écran montre
(`PersonalRules.marks`) : le cœur à droite du titre du lecteur et « Noter… » dans son « Plus »,
pour un morceau du compte ouvert (ni fichier de l'appareil, ni file orpheline) ; le cœur et
l'étoile dans la barre d'une page d'album ou d'artiste **chargée** (`personalToolbar`) ;
« Ajouter aux favoris » / « Retirer des favoris » et « Noter… » dans le menu d'une ligne de
piste du serveur (`RemoteTrackRow`), jamais un cœur par ligne. Chaque geste passe le compte que
l'écran montrait ; le store le refuse s'il n'est plus ouvert, et l'écran, qui ne lit que son
état, ne montre rien de faux. « Noter… » est une feuille native (`ratingSheetHost`, une par
pile et une au lecteur) qui garde son compte : cachée le temps d'un chargement, fermée sans
session ou sous un autre compte. Un geste que le store refuse (autre compte, file fermée de
D21 bis) se dit, là où Android le tait : une alerte pour le cœur, tenue par le même hôte que la
feuille, et la feuille qui reste ouverte avec son message pour la note. La pastille **Favoris** de l'écran serveur (`FavoritesList`)
relance une relève à son ouverture et demande la fiche de chaque ligne quand elle paraît
(`FavoriteCards`, tenu par `CatalogStore` : quatre requêtes au plus, une seule par fiche, un
404 masqué, un échec « Fiche indisponible » qu'on touche pour réessayer, rien sous un autre
compte), par `CatalogSource.card(of:for:)`. Les fiches ne vivent qu'en mémoire, le temps de la
session ; Android les range sur disque. Les albums et artistes des listes, ce qu'ouvre un
détail et les résultats d'une recherche y entrent sans requête. La pastille ouvre sur
« **Reprendre** », les signets du compte (« Reprendre à 1:23:45 » sous le titre), dont les pistes
lues forment la file, et finit par « **Écouté récemment sur le serveur** », les 50 dernières
écoutes terminées (`PersonalRules.historyLimit`, D28), une ligne par écoute, chacune lue seule ;
leurs fiches sont celles des favoris, 404 masqué compris. Les écoutes qu'iOS envoie au serveur
y reviennent par la relève. « Se déconnecter et effacer ses
données », sur la page Compte (`AccountErasure`), lit les ouvertures du compte, ferme la session
sur l'appareil (`ServerConnection.signOutLocally(erasingDataOf:)`), efface, et seulement ensuite lance la
révocation au serveur, sans l'attendre : un logout qui ne répond pas ne retarde jamais
l'effacement. Un refus de la base se dit sur l'écran serveur, avec « Réessayer ». La
fermeture confirme l'effacement elle-même (D8 ter) : le trousseau ne garde qu'**un
enregistrement** (`SessionRecord`), la session et les *fermetures pour effacer* d'un bloc, et
la session fermée y entre avec son compte parmi les fermetures, dans la même écriture. Au
lancement, `WaveFlowApp` relit la session par `restore(resumingErasures:)`, qui efface chaque
compte en fermeture (`PersonalDataStore.eraseData`) **avant** de la publier, sans suspension :
rien ne passe entre-temps. Un effacement fait retire son compte (`erasureDone(of:)`), une
reconnexion au compte aussi, dans l'écriture de la session ouverte ; une autre session, un
renouvellement ou une déconnexion simple relisent l'enregistrement et laissent les fermetures.
Un refus de la base arrête la reprise et laisse le reste au lancement suivant, la session se
publie quand même ; un enregistrement illisible n'efface rien. Toute écriture du trousseau
relit l'enregistrement juste avant : n'en écrire qu'une moitié perdrait l'autre.

**La lecture du serveur** passe par le même `PlaybackController`. Une page d'album a « Lire »,
« Aléatoire » et des pistes qui lancent l'album à partir d'elles ; un titre de la recherche se
joue seul, comme Android ; la page d'un artiste n'a ni l'un ni l'autre (le serveur rend ses
albums, pas ses pistes). `AVPlayer` ne pose pas d'en-tête : chaque morceau se lit par l'URL
**relative** d'un ticket (`POST /tracks/{id}/stream-ticket`, résolue contre l'origine,
refusée si absolue ou `//hôte`), demandé par `StreamResolver` **au chargement du morceau, jamais à
la construction de la file** — il ne vit qu'une heure. Il resert jusqu'à une minute de son
échéance, et toujours la minute qui suit sa réception (une horloge en avance ferait sinon
redemander sans fin) ; au-delà, une reprise ou un saut en redemande un et recharge à la position (un saut
en pause attend la reprise), et un item en échec est réessayé **une** fois avec un ticket neuf.
Aucun `format` : l'original, sans transcodage ; un original illisible (Opus dans Ogg) s'arrête
comme un fichier local manquant. Rien de l'audio n'est écrit sur disque ; l'écoute d'un morceau
du serveur part au serveur (plus bas). Une **piste longue** (10 min au moins) a un **signet** (D29) : `PlaybackController`
reçoit le `PersonalDataStore` de `WaveFlowApp` et le confie à `PlayerBookmarks`, qui note le
compte et l'époque de la piste quand elle commence (chargement, répétition) et lit son signet
dans la vue du compte ouvert ; s'il est à 30 s au moins du début et à plus de 60 s de la fin, la
piste y reprend **par `seek(to:)`** — juste après le chargement, le ticket est en route, et le
saut devient l'endroit où elle part. Le signet s'écrit à la pause — celles qu'impose le système
compris (interruption audio, sortie perdue), où `AVPlayer` s'arrête de lui-même —,
quand on quitte la piste (`loadCurrent`, la même relancée comprise : elle reprend ensuite à ce qu'elle vient
d'écrire), quand la file est vidée (la fin de file, elle, efface : la piste est allée au bout), au passage en arrière-plan (une fermeture
forcée ne prévient pas) et à `willTerminate`, à 30 s au moins du début
(la cible d'un saut encore en vol plutôt que la position d'avant, garde non éprouvée) ; à 60 s de
la fin ou moins, ou au terme de la piste, il s'efface — et la piste finie ne le réécrit pas avant
d'être relancée ; répétée (fin naturelle seulement), elle part du début sans relire son signet,
même si la base a refusé de l'effacer, quand un lancement explicite reprend au signet resté.
Un ticket renouvelé (échéance, item en échec) reprend à la cible d'un saut encore en vol
(`intendedPosition`, garde non éprouvée). Une file orpheline écrit encore, sous son compte et son époque : D18 la fait
attendre le retour de ce compte, D8 bis la refuse après un effacement. La reprise s'annonce
(`resumeNotice`, `BookmarkNoticeBar`) au-dessus du mini-lecteur de chaque onglet et de l'écran
serveur, et sous la barre du lecteur plein écran ; « Depuis le début »
(`restartFromBeginning(_:)`) ne vaut que pour la lecture reprise, numérotée par
`PlayerBookmarks`, ramène à 0:00 puis efface le signet, et un refus de la base se dit
(`bookmarkRemovalFailure`, « Réessayer », tant qu'aucun signet ne s'est écrit ni effacé au terme depuis). Ces gestes ne
valent que sous le compte ouvert : le compte quitté emporte les deux avis. `CatalogSource.streamTicket(trackID:for:)` prend le **compte de la file** : sous une
autre connexion, il lève `CancellationError` sans rien envoyer. `RootView` passe le compte au
lecteur (`serverAccountChanged(to:)`) en même temps qu'au catalogue : une file d'un compte
quitté finit son morceau — son ticket est scellé —, puis se vide, même si ce compte revient
entre-temps (seul un nouveau lancement efface la marque). Elle ne redemande aucun ticket :
reprise et saut se font dans l'item qu'elle a, même près de l'échéance, et à l'écran
verrouillé le morceau perd sa pochette ; « suivant », « précédent »,
un ticket annulé ou un échec du morceau la vident aussitôt. À l'écran verrouillé, la pochette d'un
morceau du serveur est celle du chargeur des écrans : posée aussitôt si elle est déjà sur disque,
sinon à son arrivée — et seulement si le morceau joue encore, un « suivant » annulant le
chargement ; sans empreinte ou en échec, aucune, comme un morceau local sans pochette. Dans
l'app, le mini-lecteur, le lecteur plein écran (nappe comprise) et la file montrent la pochette
d'un morceau par `TrackArtwork`, qui passe l'empreinte d'un morceau du serveur à
`RemoteArtwork` ; `QueueTrack.artworkURL` ne connaît que celle d'un fichier. Partout,
l'empreinte ne part que sous le compte de la file (`QueueTrack.serverArtworkHash(under:queueLeftItsAccount:)`,
avec le compte que `RootView` pose dans l'environnement, `\.catalogAccount`) : le serveur
d'un autre compte n'apprend jamais une empreinte du catalogue de celui-ci. Les tests de la
lecture du serveur ne touchent pas le réseau : `PlaybackController` reçoit une fabrique
d'items (`makeItem`), et la suite y met un item servi par un chargeur de ressources qui ne
répond jamais. Ceux des écoutes reçoivent aussi le lecteur (`player`), un `AVPlayer` dont ils
tiennent l'état du son et les positions : dans la suite entière, un vrai fichier y restait plus
d'une minute sans se charger, quand il joue aussitôt seul.

**Les données personnelles du compte** — favoris, notes, historique des écoutes terminées,
signets — suivent les règles D1 à D30 d'Android (`../waveflow-android/docs/donnees-personnelles.md`) ;
`docs/donnees-personnelles-ios.md` ne dit que ce qu'iOS adapte. `PersonalDataStore`, construit
une fois par `WaveFlowApp` et posé dans l'environnement, tient trois boucles sur le main actor :
la **relève** (`refresh()` : instantané sans curseur, journal par pages de 500, accusé après
l'écriture durable ; une à la fois, réveils fondus, aucune relance sur échec), la **file
d'écritures** (`flushWrites()` : chaque écriture entre sur disque avant son premier essai avec
son identifiant d'opération, `X-WaveFlow-Operation-Id`, jamais d'appareil) et l'**effacement**
d'un compte (`eraseData(of:openings:)`, sur la page Compte). `RootView` lui
passe le compte (`update(account:)`) avec le catalogue, et le relance au premier plan ;
`WaveFlowApp` relit donc la session dès son lancement (`connection.restore(resumingErasures:)`,
qui reprend d'abord les effacements inachevés, D8 ter), et plus
seulement à l'ouverture d'un écran du serveur. Le client est `CatalogClient` lui-même
(`Server/SyncClient.swift`), avec ses règles de session ; une écriture ne suit jamais une
redirection, et le `3xx` lève `ServerError.redirected`, jamais un succès — le ticket de flux
compris ; seul un `204` vaut remise, ou la playlist rendue pour un geste sur elle. Pour une écriture, un renouvellement de session qui échoue sans refus lève
`SessionUnavailable`, jamais l'erreur brute de `auth/refresh` : elle n'est pas partie, et la
file ne compte pas l'essai.
Chaque compte a **un enregistrement** (curseur, projection et file en un bloc : une sauvegarde
est la transaction) dans sa propre base, `Application Support/PersonalData/PersonalData.store`,
jamais `Playlists.store` ; son dossier est **exclu des sauvegardes**, et la file refuse toute
écriture tant que l'exclusion ne se pose pas.

**Les playlists du serveur** suivent PL1 à PL37 d'Android
(`../waveflow-android/docs/playlists-du-serveur.md`) ; `docs/playlists-du-serveur-ios.md` dit ce
qu'iOS adapte et où en sont les lots : elles se lisent, s'écoutent, se modifient et se partagent. La liste
(`ServerPlaylist`) est dans la projection du compte, les **titres** dans un enregistrement par
playlist (`PersonalPlaylistRecord`), écrits dans la même sauvegarde — jamais dans celui du compte,
récrit à chaque cœur touché. Un changement `playlist` du journal fait **relire la playlist**
(`GET /playlists/{id}`) avant d'écrire la page : le corps du journal donne la liste gardée, pistes
invisibles comprises, dont les positions ne sont pas celles que le serveur comprend. Seul un 404
portant `not_found` la retire ; toute autre erreur arrête la relève sans rien écrire. Une
projection dont `playlists` vaut `nil` n'en a jamais reçu, ou les tient d'avant leurs pochettes (sous
un autre nom de champ), et reprend un instantané : c'est le rattrapage des comptes synchronisés avant
elles (PL6), et tout lot qui garderait une sorte de plus
— les partages et la file de lecture du journal sont ignorés, le curseur avance sans eux — devra faire
de même.
La pastille **Playlists** (`ServerPlaylistsList`) montre celles du compte, puis ses **intelligentes**
(`SmartPlaylists`, tenu par `CatalogStore` : en mémoire, liste relue à chaque ouverture de la
pastille, page évaluée par le serveur à chaque ouverture). La page d'une playlist du compte lit ses
titres une fois, et ne les relit que quand `playlistSongsRevision` avance : en décoder dix mille à
chaque affichage se sentirait. Un titre peut y être deux fois : une ligne est un `PlaylistEntry`,
dont l'identité est la piste **et son rang parmi ses doubles** et dont la **position** est ce que le
toucher lance, jamais un `firstIndex(of:)`. Un **geste** (`PlaylistWrite`, dans la file d'écritures)
passe par le store avec la piste que l'écran montrait à sa position : ailleurs, rien ne part
(`PlaylistEditResult.changed`). Seuls un renommage et une suppression remplacent l'écriture de
même cible jamais partie ; un ajout, un retrait ou un déplacement ne se fond jamais. Les titres
rangés restent ceux du serveur : la file se rejoue par-dessus à chaque lecture, et une playlist
relue emporte ses écritures remises **avant** sa relecture, sans quoi elles s'appliqueraient deux
fois. Une relecture est **laissée** tant qu'un geste de la playlist est parti sans réponse
(`hasUncertainEdit`) : rien ne dit si elle le porte. Ces playlists, et celles d'un geste
abandonné, le journal ne disant rien d'un fichier disparu, sont dues à une relecture
(`duePlaylists`, rangé avec le curseur). La remise est la playlist rendue (`WriteAnswer`), pas un `204`.
Feuille d'ajout, nom et alerte d'un refus sont tenus une fois par pile (`serverPlaylistHost`). Des titres rangés
illisibles se redemandent par `rereadPlaylists()`, un instantané dû jusqu'à ce qu'il soit
écrit ou que l'app se ferme.
« **Partager le lien** » (PL19 à PL21 : un titre du serveur, un album ou une playlist, 400 titres au
plus) ne passe **pas** par la file d'écritures : l'adresse n'est que dans la réponse. `ShareLinks`,
tenu par `CatalogStore`, crée le lien en direct (`CatalogSource.share(_:for:)`,
`Server/ShareClient.swift`) sous un identifiant d'opération que « Réessayer » reprend, et oublie tout
au changement de compte comme en quittant l'écran du serveur. L'adresse rendue peut être absolue et
d'un autre hôte, au contraire d'un ticket : l'app la donne, elle ne l'ouvre pas. La feuille d'iOS est
présentée par UIKit (`shareLinkHost`, une fois par pile), jamais logée dans une `.sheet`, où sa
première ouverture tombait du haut de l'écran.
**La file de lecture** (PL22 à PL37) passe d'un appareil à l'autre. Le lecteur envoie la sienne
(`PlayerQueueReports`, écrit sur le modèle de `PlayerBookmarks`) quand une piste commence, à la pause et
en quittant l'application, jamais sur une minuterie ni un saut, et seulement si quelque chose a bougé
depuis le dernier envoi (une seconde au moins, le lecteur avançant encore après la pause) ; par la file d'écritures, cible `queue`, la suivante remplaçant celle jamais
partie. `PersonalDataStore` y pose la **révision** qu'elle remplace : celle que le compte garde
(`PersonalAccountData.playQueueRevision`), sinon celle lue au serveur juste avant ; posée avec la marque
« essayée », elle ne change plus, un rejeu devant avoir le même corps. Remise, elle quitte la file dans la
sauvegarde qui avance la révision, sans réveiller de relève. Un `412 queue_revision_moved` retire toutes
les files en attente et oublie la révision : celle de l'autre appareil reste. Une file qui se vide n'efface
rien au serveur : sur iOS, seul un compte quitté la vide. La pastille Playlists propose en tête la file
que garde le serveur (`LeftQueueOffer`, tenu par `CatalogStore`, relue à chaque ouverture et au retour
de l'arrière-plan) ;
`PlaybackController.resume(_:account:)` la reprend, sa position par `seek(to:)`, et un signet ne
l'emporte que dans les 5 premières secondes.

**Les écoutes envoyées au serveur** suivent N1 à N18 d'Android
(`../waveflow-android/docs/ecoutes-vers-le-serveur.md`), N17 remplacée ;
`docs/ecoutes-vers-le-serveur-ios.md` dit ce qu'iOS adapte. L'écoute d'un morceau du serveur
(le seuil de `ListeningTally`) part **au serveur seul**, jamais dans l'historique de
l'appareil, sous le compte de sa file — une file orpheline ou une déconnexion la gardent
jusqu'au retour de ce compte. `ScrobbleStore`, construit une fois par `WaveFlowApp` et passé au
lecteur, l'écrit dans sa file (`Application Support/Scrobbles/PendingScrobbles.json`, un
fichier à part qui **suit les sauvegardes**, ni `PersonalData.store` ni `Playlists.store`)
**avant** le premier envoi, avec son identifiant d'opération, mille au plus. Un envoi à la
fois (`POST /scrobbles`, `Server/ScrobbleClient.swift`, les règles de session de
`CatalogClient`), dix essais comptés au plus ; ni le réseau absent, ni une redirection, ni un
`2xx` autre que `204`, ni une session indisponible n'en consomment. Un `404` `not_found`
fait **vérifier la piste** au catalogue (`GET /tracks/{id}`, `trackPresence`) : le serveur rend
le même pour une piste disparue et pour une route qu'il ne connaît pas, et seul le `404` du
catalogue retire l'écoute ; une piste qui se lit dit la route absente, et pose une échéance,
celle du délai en cours, mesurée sur une horloge monotone et consommée par chaque tournée, que
les réveils respectent jusqu'à l'ouverture d'un compte ou au lancement ; dans le doute (réseau, `429`, `5xx`, réponse ambiguë), l'écoute reste, sans essai
compté. Après un échec, 30 s
doublées jusqu'à 30 min ; réveils : écoute notée, compte ouvert (`update(account:)`, par
`RootView`), retour au premier plan, retour du réseau (`NetworkReturnMonitor`, un réveil
seulement). Le signal « en cours d'écoute » (`submission: false`) part au **début réel du
son** (`AVPlayer` à `.playing`, `NowPlayingCue`), à chaque reprise après une pause et après
tout retour en arrière dans le morceau (`seek(to:)` vers une position antérieure : barre, écran
verrouillé, « précédent » qui rembobine ; en pause, il attend la reprise), jamais à la pause ni
sur un saut en avant — le serveur fait expirer l'état à réception + durée + 60 s ; un seul en vol, sans file ni second essai, un `401` jamais rejoué
(`OutgoingRequest.replaysAfterRefusal`), rien pour une file orpheline.

**La copie du catalogue** est le socle de la bibliothèque unifiée (U13 à U15, C1 à C7 d'Android,
`../waveflow-android/docs/bibliotheque-unifiee.md` ; `docs/bibliotheque-unifiee-ios.md` dit ce qu'iOS
adapte et où en sont les lots). Aucun écran ne la montre encore. `CatalogCopyStore`, construit une
fois par `WaveFlowApp`, la tient à jour par tournées (`CatalogCopyRound`), une à la fois : le **flux
d'événements** de chaque bibliothèque, sur tout réseau, à l'ouverture du compte et à celle de la
Bibliothèque si la dernière relève a plus de quinze minutes ; un **relevé complet**, par pages de
500, sur un réseau ni cher ni en données réduites **seulement** — la requête d'une page le refuse
elle-même (`OutgoingRequest.refusesMeteredNetworks`) —, hors de l'accord décrit plus bas. La tête du flux se lit avant et après le
relevé : si elle a bougé, il se refait, trois essais au plus. Un relevé s'écrit dans un **brouillon**
que rien ne lit et que `publish` échange d'un bloc avec la copie : une bibliothèque ne montre jamais
un relevé partiel, et un échec ne vide rien. Une panne ne se retente que sous une autre **occasion**
(réseau, ou retour d'arrière-plan, iOS coupant les requêtes d'une app suspendue), par
« Réessayer », ou à l'ouverture de la Bibliothèque passé ce seuil. La base est du SQLite du système (`SQLiteCatalogCopyRepository`,
`Application Support/CatalogCopy/`), hors sauvegarde et **sans migration** : des tables qui ne sont
pas mot pour mot celles du code se recréent vides, donc changer une table coûte un relevé complet à
chaque installation. Rien de l'utilisateur ne s'y range jamais. Une déconnexion la garde ;
l'effacement du compte l'emporte (`PersonalDataStore.eraseData`), et toute écriture porte un
`CatalogCopyLease` que l'effacement périme.
**Relever sur un réseau facturé** se demande (`surveyNow()`) : une estimation, bornée à 1 Mo, pose une
demande dans l'état ; `accept(_:)` lui donne un **accord** (`CatalogSurveyConsent`), en mémoire
seulement, qui vaut pour ses relevés jusqu'à ce qu'ils aboutissent, pannes et reprises comprises, et
s'arrête entre deux pages au **plafond** (1,5 fois l'estimation, 5 Mo au moins) pour redemander sur
ce qui reste. Une lecture à qui l'on passe un `CatalogTransfer` accepte le forfait et y compte ses
octets **compressés**, lus dans les métriques de la tâche (`ResponseMeter`) : ce que `URLSession`
livre, `countOfBytesReceived` compris, est déjà décompressé. Sous l'accord, la page se taille sur ce
qui reste, et la fin d'une liste est une page plus courte que le `limit` **demandé**, pas que 500.

## Paroles et minuterie de veille

Les **paroles** suivent P1 à P19 d'Android (`../waveflow-android/docs/paroles.md`) ;
`docs/paroles-ios.md` ne dit que ce qu'iOS adapte, dont ce qu'AVFoundation rend des tags. Un
seul chemin : `LyricsFeed` (`UI/Player/`, construit par `WaveFlowApp`, posé dans
l'environnement) tient le choix de les montrer et ne cherche que si elles sont à l'écran (P6) —
lecteur plein écran, place de la pochette mesurée, application au premier plan (`scenePhase`) ;
il demande à `LyricsRepository` (`Data/`), qui garde pour 32 morceaux au plus ce qu'il a trouvé
et l'absence d'un fichier (P7), jamais une panne ni l'absence d'un morceau du serveur — écart à
P7, redemandée au prochain affichage : une recherche LRCLIB lente n'arrive qu'à la réponse
suivante. Un **fichier de l'appareil** ne prend ses paroles que dans ses tags
(`EmbeddedLyricsReader`, AVFoundation ; le choix entre tags, budget compris, est
`EmbeddedLyrics` dans `Model/` ; un cadre ID3 se reconnaît à sa clé, jamais à son identifiant,
qu'iOS 26.5 ne donne pas en v2.2), puis dans le `.lrc` voisin (`SidecarLyrics`) : aucun appel
réseau, même connecté. Un **morceau du serveur** prend la première feuille de
`GET /api/v2/tracks/{id}/lyrics` (`Server/LyricsClient.swift`, par
`CatalogSource.lyrics(trackID:for:)`), sous le compte de la file comme son ticket, et rien pour
une file orpheline, même son compte revenu (`QueueTrack.asksLyrics`) : un 404 est
l'absence, tout autre échec une panne qu'on peut réessayer — un 429 n'a jamais dit qu'il n'y avait
pas de paroles —, et la lecture ne suit pas de redirection (`OutgoingRequest.refusesRedirects`,
le relais n'apprend pas ce qui joue) et s'arrête à 2 Mio pendant la réception
(`OutgoingRequest.maxResponseBytes`, paroles seules) : au-delà, une absence, comme un `.lrc` trop
gros. Une réponse arrivée sous un autre morceau est ignorée (P8).
Les paroles prennent la place de la pochette du lecteur (`LyricsPane`), jamais en disposition
compacte ; un appui sur une ligne passe par `seek(to:)`, comme tout saut. Leurs règles
(ligne chantée, position suivie entre deux tics, opacités, textes) sont dans `LyricsRules`.

La **minuterie de veille** (`Playback/SleepTimer.swift`, comme `SleepTimer.kt`) appartient à
`PlaybackController` (`sleepTimer`), jamais à une vue : 5 à 60 minutes, choisies dans le « Plus »
du lecteur (`SleepTimerMenu`), puis une pause sèche à l'échéance. Tant qu'elle court, la pastille
« Veille » se pose entre les durées du sillage, ou dessous si elles ne lui laissent pas sa place
(`SillageRules`) ; mesurée même sans minuterie, elle ne déplace rien en paraissant. L'échéance est un instant de
`ContinuousClock`, qui compte la veille de l'appareil ; changer de morceau, mettre en pause ou
reprendre ne la déplace pas. L'attente est une tâche suspendue, qui ne garde pas l'app éveillée :
une app suspendue se réveille après l'échéance, qui met en pause quel que soit son retard — un
morceau enchaîné, dont le ticket attendu sans son a pu laisser suspendre l'app, compris. Seul un
lancement de l'utilisateur (reprise, nouvelle file, suivant, précédent, appui dans la file, écran
verrouillé) consomme une échéance passée (`settleBeforeExplicitStart`) — pas un geste qui ne lance
rien, un saut ou « précédent » qui rembobine —, jamais ce que le lecteur enchaîne de
lui-même : un nouveau chemin de lancement qui n'y passerait pas serait coupé. Et rien d'autre ne
se lance une fois l'échéance atteinte, avant même le réveil de l'attente : `launchUnlessDue`, le
seul endroit qui appelle `player.play()`, lit `SleepTimer.isDue` — un nouvel appel direct
rouvrirait le bref son d'un ticket traité avant la minuterie. Une échéance pendant une
interruption laisse la lecture en pause : la fin d'une interruption ne relance rien (`observeSystemPauses`) — une reprise automatique future devra
regarder la minuterie.

**Une pause est nette**, d'où qu'elle vienne : bouton, écran verrouillé, réveil de la minuterie ou
système passent tous par `pausePlayback()`, qui baisse l'intention de lecture (`wantsToPlay`, le
`playWhenReady` d'Android) ; tout lancement la lève, et un lancement que la minuterie refuse
(`launchUnlessDue`) la baisse lui-même. Une fin de morceau peut attendre sur le fil
principal quand la pause tombe : elle compte (signet effacé, file avancée, « Écoute terminée »,
file orpheline vidée), mais le morceau suivant — ou le même, répété — se charge **en pause**, à
0:00 ou à son signet, son ticket demandé comme à tout chargement. L'état d'`AVPlayer` ne peut pas en décider :
il s'arrête de lui-même à la fin d'un morceau, comme en pause. Un nouveau chemin de pause qui
contournerait `pausePlayback()` rouvrirait ce défaut.
Le bouton suit la même intention : entre deux morceaux, `AVPlayer` repasse un instant par l'arrêt
sans que personne l'ait demandé (`isBetweenSongs`) ; l'écran y montre toujours la lecture et l'appui
y reste une pause, par la même règle (`showsPlayingNow`). La relance d'un
item du serveur en échec et un saut sur un ticket périmé suivent aussi l'intention, jamais ce que
montre l'écran.

## Design : Sonic Editorial

La direction artistique est **Sonic Editorial**, commune à Android et iOS. La spec qui fait foi est
celle d'Android ([`sonic-editorial.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/design/sonic-editorial.md)) ;
`docs/design/sonic-editorial-ios.md` ne dit que ce qu'iOS adapte. La règle qui ne se devine pas :
**Liquid Glass sert la navigation, il ne définit pas le contenu**. Barres, onglets, menus, sheets
restent natifs iOS 26 — ne jamais recréer leur verre à la main ; pages, listes et pochettes
suivent les jetons de Sonic. Chaque écran pose `.sonicPage()` sur son contenu (avant ses
`.toolbar`) — `.sonicFormPage()` pour un `Form`, dont les boutons perdraient sinon l'accent et le
rouge du système —, et chaque ligne de `List` `.sonicRow()`. Une galerie Debug montre les composants,
ouverte par l'argument de lancement `-SonicGallery <page>`.

## Projet Xcode

`WaveFlow/` est un **file system synchronized group** : tout `.swift` déposé dedans est pris en
compte sans toucher au `.pbxproj`. Seule exception d'appartenance : `Info.plist` — sans elle, le
groupe le recopie comme ressource et le build échoue sur un conflit de commandes.
Le manifeste de confidentialité, `WaveFlow/PrivacyInfo.xcprivacy`, est au contraire une
ressource : le groupe le copie à la racine du bundle, où Apple le cherche. Il déclare
`UserDefaults` (`CA92.1`) et aucune donnée collectée. Employer une autre API de la liste d'Apple —
une date de création ou de modification de fichier, l'espace libre, `systemUptime` — oblige à l'y
déclarer ; `addedToDirectoryDateKey` n'y figure pas.
La marque (icône, logo, écran de lancement) vient du kit du logo, à plat :
`docs/design/sonic-editorial-ios.md`, § 4. Le W (`WaveFlowSymbol`) désigne le produit, la petite
onde (`WaveMark`) orne.
Les polices (`Resources/Fonts/`) sont copiées à la racine du bundle et déclarées dans
`UIAppFonts` d'`Info.plist`, qu'aucune clé `INFOPLIST_KEY_*` ne couvre.

**iPhone seul** (`TARGETED_DEVICE_FAMILY = 1`, pour toutes les cibles). L'équipe de signature
(`DEVELOPMENT_TEAM`, un identifiant public) est posée au niveau du projet, donc pour les cibles de
test aussi ; la signature reste automatique, et ni le simulateur ni la CI n'ont besoin d'un compte
Apple. Lancer l'app sur un iPhone, et quoi y essayer : `docs/appareil-reel.md`.
`ITSAppUsesNonExemptEncryption` est à `NO` : l'app n'emploie que le HTTPS du système, le trousseau
et SHA-256 (CryptoKit) ; un chiffrement à elle obligerait à y revenir.

Cible de déploiement iOS 26.5 ; le code utilise des API iOS 26 (`tabViewBottomAccessory`,
`tabBarMinimizeBehavior`). Ne pas dupliquer dans `Info.plist` une clé déjà posée par un
`INFOPLIST_KEY_*` du projet.

## Conventions

- **Tout est en français** : commentaires, doc-comments, chaînes d'interface (tutoiement côté UI :
  « Importe des fichiers… »), messages de commit. Les identifiants restent en anglais, **noms de
  tests compris** — Kotlin autorise des phrases entre backticks, Swift non, et les noms portés
  d'Android sont donc retraduits plutôt que translittérés.
- Le projet déclare `developmentRegion = fr` : c'est ce qui fait sortir en français les libellés
  que le système fournit lui-même — `EditButton` en tête. Sans ça, une interface entièrement
  écrite en français affiche « Edit » à côté de « Modifier ». Aucun `.lproj` pour autant : les
  chaînes de l'app sont écrites en dur, il n'y a rien à traduire.
- Les commentaires expliquent le *pourquoi* — souvent la contrainte iOS ou la divergence avec
  Android. Garder cette densité plutôt que de commenter le *quoi*.
- **Couleurs** : les jetons de Sonic Editorial (`Color.sonicCanvas`, `.sonicInk2`, `.sonicAccent`…,
  valeurs dans `UI/Sonic/SonicPalette.swift`), ou les styles sémantiques d'iOS (`.primary`,
  `.secondary`, `.tertiary`), que `sonicPage()` pointe sur les encres de Sonic. Jamais de valeur
  codée en dur dans une vue. Texte : `.sonicFont(.trackTitle)` et les autres rôles, indexés sur
  Dynamic Type.
- Commits conventionnels (`feat:`, `chore:`, `fix:`), branche par défaut `main`, PR obligatoire
  (CodeRabbit review en français, `request_changes_workflow` actif).
- Actions GitHub épinglées par SHA, permissions minimales.

## Tests

Swift Testing (`@Test` / `#expect`), dans `WaveFlowTests/`. Soixante-seize suites tournent sous Linux :
`GroupingTests`, `DurationFormatTests`, `SearchTests`, `PlaylistTests`, `TagNormalizationTests`
(les helpers de `Song.swift` sur lesquels reposent les identifiants de regroupement),
`PlaybackQueueTests` (ordre de traversée, aléatoire, répétition), `QueueTrackTests` (un
morceau du serveur jamais pris pour un fichier, ni compté, ni ses paroles demandées hors du
compte de sa file), `StreamResolverTests` (un ticket
par morceau, gardé jusqu'à son échéance, jamais sous un autre compte), `QueueEndTests` (quand la
file est allée au bout d'elle-même, ce qui la pose et ce qui l'efface), `InMemoryPlaylistRepositoryTests`
(le contrat du dépôt de playlists), `PlaylistStoreTests`, `ServerAddressTests`,
`ServerErrorTests`, `SonicPaletteTests` (les contrastes annoncés par la spec),
`SonicSeedTests` (la teinte des pochettes de secours, identique à Android), `AtmosphereTests`
(la nappe du lecteur, lisible pour toute teinte), `QueueTextTests` (ce que le lecteur dit de
la file, VoiceOver compris), `LibraryRulesTests`
(tris permis par catégorie, « ajout récent » compris, choix gardé par catégorie, comptes,
état de la pastille Playlists, grille d'albums), `SharedSortTests` (le tri commun, sur les cas du
bureau : accents, articles, clé canonique, absence en dernier),
`CollectionRulesTests` (la ligne « Album · 9 titres · 42 min », la pochette et le repli de l'en-tête),
et celles des données de l'accueil : `RecentlyAddedTests`, `ListeningTallyTests` (ce qu'est une
écoute, et les sauts que le lecteur signale), `ResumeTests` (« Reprendre » et « Écoutés récemment »),
`InMemoryPlayHistoryRepositoryTests` (le contrat du dépôt d'historique), `PlayHistoryStoreTests`,
`DailyDrawTests` (les vecteurs du bureau et l'épinglage), `DailySuggestionTests` (les trois
sortes), `SuggestionLabelsTests` et `DailySuggestionStoreTests` (dont le passage de minuit),
puis l'écran lui-même : `HomeRulesTests` (salutation et son prochain changement, blocs montrés
selon les données, priorité « En écoute » · « Reprendre » · départ, étagères, état de la carte
de lecture : « En écoute », « En pause » ou « Écoute terminée ») et
`ThemeChoiceTests` (les valeurs persistées du thème). `SongFixture` est leur fabrique
commune de morceaux. Celles du catalogue distant : `CatalogPagingTests` (une page en vol, la
fin sur une page courte, la réponse périmée ignorée, l'échec qui ne perd rien, les doublons
écartés sans fausser l'offset), `InMemoryCatalogSourceTests` (le faux trie, borne et refuse
comme le serveur) et `CatalogPayloadTests` (les corps du serveur, champ pour champ, lus en
types du domaine), avec `RemoteCatalogFixture` pour fabrique ; puis l'écran :
`CatalogRulesTests` (corps et pied d'une liste, chargement anticipé, page fermée sans session
ou sous un autre serveur, lignes de méta, message d'un échec) et `CatalogStoreTests` (attente de
frappe retenue par le test, sans horloge, réponse d'une requête dépassée écartée, détail lu
une fois, tout vidé au changement de compte, requête oubliée hors de son serveur, page de
doublons enchaînée et bornée, abandon de la source noté en échec réessayable, fiches rendues
par un détail et par les pages des listes). Celles des favoris et des notes : `PersonalRulesTests` (quand le cœur et
« Noter… » s'offrent, l'étoile qui efface, la feuille cachée ou fermée, la pastille Favoris et
ses lignes, « Reprendre » et les 50 écoutes de l'historique) et `FavoriteCardsTests` (une fiche lue une fois, 404 gardé, échec redemandé, jamais
deux fois à la fois, quatre requêtes au plus, attente annulée, rien sous un autre compte, fiche
rendue par un détail gardée face à un échec tardif, fiche d'une autre entité jamais posée sur la
ligne demandée). Celles des
pochettes du serveur : `ArtworkDiskCacheTests` (empreintes acceptées et refusées, un dossier par
serveur, nom borné à 255 octets sans toucher aux noms courts, fichier relu) et `SharedLoadsTests` (un chargement par clé, chaque attente libre de
partir, le chargement annulé avec la dernière). Celles des données personnelles :
`PersonalProjectionTests` (instantané, lecture de chaque changement du journal, file posée
par-dessus), `WriteQueueTests` (remplacement d'une écriture jamais essayée, essais comptés,
plafond, remises retirées), `SyncPayloadTests` (les corps du serveur, champ pour champ) et
`PersonalDataStoreTests` (relève, accusé, file et ses réponses, effacement et époque),
`ServerPlaylistSyncTests` (playlists de l'instantané et du journal, relues une fois par page,
rattrapage des comptes d'avant elles, titres gardés sous leur seul compte, et redemandés par un
instantané quand ils ne se lisent plus), `PlaylistWritesTests` (requêtes des gestes, noms refusés,
ce qui se fond, gestes posés dans l'ordre), `ServerPlaylistEditingTests` (gestes montrés aussitôt et
remis, jamais sur un autre titre, refus qui fait relire, jamais appliqués deux fois),
`ServerPlaylistRulesTests` (la pastille Playlists et la
page d'une playlist : illisible ou jamais reçue n'est pas vide, disparue sans « Réessayer », lignes
et place d'un titre lâché, feuille d'ajout) et
`SmartPlaylistsTests` (liste et page relues à chaque ouverture, jamais sous une autre page ni un
autre compte), `ShareLinksTests` (un lien par geste, le même à « Réessayer », 400 titres au plus,
jamais donné sous un autre compte, adresse toujours absolue), `PlayQueueSyncTests` (la file envoyée
et sa révision : lue une fois puis tenue, rejeu au même corps, `412` qui laisse celle d'un autre
appareil, serveur sans révision), `PlayerQueueReportsTests` (ce que le lecteur envoie, et rien tant que
rien ne bouge) et `LeftQueueOfferTests` (la file laissée ailleurs, relue à chaque ouverture, et d'où elle
reprend), avec
`SessionRecordTests` (l'enregistrement du trousseau : format d'avant relu, fermeture pour
effacer ajoutée avec la session fermée, retirée par la reconnexion au compte et par
l'effacement, gardée par un renouvellement et une déconnexion simple, reprise arrêtée au
premier refus, base de repli qui garde tout). Celles
des signets : `BookmarkRulesTests` (piste longue, seuils de reprise et d'écriture, effacement
près de la fin) et `PlayerBookmarksTests` (reprise lue sous le compte ouvert, écriture à la
position atteinte, rien pour un fichier ni une piste courte, piste finie non réécrite ni reprise
à sa répétition, époque,
file orpheline, « Depuis le début » limité à la lecture reprise). Celles des écoutes envoyées
au serveur : `ScrobbleQueueTests` (file bornée, essais comptés, compte de l'écoute, identifiant
d'opération stable, signal au début du son et à la reprise), `ScrobbleFileTests` (le vrai
fichier : relu, mis de côté s'il est illisible, chaque copie sous son nom, aucune jamais supprimée,
jamais pris pour vide derrière un dossier fermé) et `ScrobbleStoreTests` (écrite avant l'envoi,
jamais sous un autre compte, gardée après une déconnexion, tableau des réponses, réseau absent
qui ne compte rien, attente doublée, réveils dont le premier plan et le retour du réseau, un
seul signal en vol, piste vérifiée sur un `404` : disparue, route absente et son échéance,
vérification en échec ou ambiguë qui garde l'écoute). Celles des paroles :
`LrcTests` (horodatages multiples, balises, lignes vides, texte simple, encodages),
`EmbeddedLyricsTests` (synchronisées devant simples, `SYLT` décodé et regroupé, plafonds),
`SidecarLyricsTests` (le `.lrc` voisin, sa casse, sa taille), `LyricsRepositoryTests` (ordre des
sources, aucun appel réseau pour un fichier, cache de 32, panne jamais gardée, absence du
serveur redemandée, rien pour une demande annulée, même gardé),
`LyricsPayloadTests` (la réponse du serveur, première feuille, débuts bornés), `LyricsFeedTests` (rien
cherché hors de l'écran, réponse d'un autre morceau ignorée, « Réessayer », absence du serveur
redemandée à l'affichage suivant, rien pour une file orpheline) et
`LyricsRulesTests` (ligne chantée, position suivie, opacités, textes) ; et celle de la
minuterie : `SleepTimerTests` (échéance sur horloge réglable — `ManualTime`, partagée avec
la suite Mac, dont l'attente écoute la limite de la suite —, remplacement, annulation, réveil
tardif qui met en pause, échéance lue dès qu'elle est atteinte, attente annulée avec la
minuterie, textes), `SymbolBreathTests` (la respiration du W de la marque) et
`SillageRulesTests` (la pastille entre les durées ou dessous, selon le
morceau et la taille de texte). Celles de la copie du catalogue : `CatalogCopyStoreTests` (relevé
repris, refait quand la tête bouge, en pause après trois essais, réseau facturé, perdu ou en panne,
flux rattrapé, trop ancien ou derrière la copie, compte changé ou effacé pendant une page ; son
serveur est `CatalogCopyServer`), `CatalogCopyPayloadTests` (les corps du serveur, champ pour champ),
`NetworkLinkRuleTests` (ce qu'est un réseau facturé, et un autre réseau) et
`InMemoryCatalogCopyRepositoryTests`, qui tient `CatalogCopyContract`, le contrat commun aux deux
bases, puis `CatalogSurveyVolumeTests` (plafond, taille de page, poids des lignes, ce qui reste) et
`CatalogSurveyConsentTests` (estimation et son budget, demande remplacée ou périmée, accord qui survit
à une panne et finit avec ses relevés, plafond entre deux pages, rien de compté sur un réseau libre).

Vingt-huit exigent un Mac et sont donc listées dans l'`exclude:` de `Tools/LinuxHarness/Package.swift` :
`SwiftDataPlaylistRepositoryTests`, `SwiftDataPlayHistoryRepositoryTests`,
`PlaylistPersistenceTests` (dont la migration d'une base écrite avant l'historique),
`LibraryScannerTests`,
`PKCETests` (CryptoKit), `SonicTypographyTests` (CoreText et les polices de l'app hôte),
`SonicThemeTests` (`AccentColor` et `LaunchCanvas`, lues dans le catalogue compilé de l'app hôte),
`ArtworkAccentTests` (UIKit, la couleur d'une pochette et son cache),
`PlaybackStatusTests` (AVFoundation, ce que l'interface appelle « en lecture »),
`PlaybackEndTests` (AVFoundation, la fin d'un morceau signalée au lecteur, celle d'un autre
item comprise, et celle qu'une pause devance — bouton, minuterie, système —, qui avance la file
sans rien lancer), `RemotePlaybackTests` (AVFoundation, la file du serveur : tickets au
chargement, une source à la fois, compte quitté, même revenu, demandes retenues lâchées qui
laissent les autres items se charger), `RemoteBookmarkTests`
(AVFoundation, les signets au lecteur : reprise par le ticket, saut gardé jusqu'à l'item prêt et
lié à sa piste, écriture à la pause, système
comprise, au changement de piste, à la relance de la même, à l'arrêt et en quittant l'application — notifications d'arrière-plan et de fin
postées par le test —, effacement au terme, répétition depuis le début (lancement explicite repris), « Depuis le début » et son
échec, avis retirés au compte quitté, réessai caduc après une écriture ou l'effacement du terme),
`RemoteScrobbleTests` (AVFoundation, les écoutes au lecteur : signal au début réel du son, à la
reprise et non à la pause, retour en arrière (saut, « précédent ») et rien sur un saut en avant
ni en pause avant la reprise, répétition et morceau suivant, écoute partie au serveur seul, file
orpheline sans signal même revenue à son compte et dont l'écoute reste au compte de la file),
`RemoteQueueTests` (AVFoundation, la file envoyée au changement de piste, à la pause, en quittant
l'application et au bout, et celle d'un autre appareil reprise à sa position ou au signet),
`SwiftDataPersonalDataRepositoryTests` (SwiftData, et l'exclusion des sauvegardes relue sur le
dossier), `SQLiteCatalogCopyRepositoryTests` (SQLite, le même contrat que la base en mémoire, puis le
fichier : relu champ pour champ, recréé s'il est illisible ou d'autres tables, hors sauvegarde,
supprimé avec le dernier compte), `EmbeddedLyricsReaderTests` (AVFoundation, les paroles des tags : `USLT`/`SYLT` en ID3
v2.2 à v2.4, `©lyr` en AAC et ALAC, commentaires Vorbis d'un FLAC, sur des fichiers fabriqués
par le test), `SleepTimerPlaybackTests` (AVFoundation, la minuterie au lecteur : pause à
l'échéance, échéance gardée au changement de morceau et à la pause, échéance en retard qui arrête le
morceau enchaîné, rien de lancé après elle (ticket, fichier local, répétition) sauf par un
geste, « précédent » qui rembobine et garde l'échéance, échéance tombée pendant une interruption postée par le test, dont la fin ne relance rien),
`SillageStatusTests` (SwiftUI, la hauteur du sillage du lecteur, la même avec et sans minuterie),
`AppBundleTests` (les réglages relus dans l'app compilée : manifeste de confidentialité à la racine,
exception d'ATS limitée au réseau local et `http` vers Internet refusé par le système, texte de la
demande d'accès au réseau local, déclaration de chiffrement, iPhone seul, icône principale et
ressources de l'écran de lancement présentes),
`AuthClientTests`, `ServerConnectionTests`, `CatalogClientTests`, `ServerArtworkLoaderTests`,
`SyncClientTests`, `AccountErasureTests`, `ScrobbleClientTests` et `CatalogCopyClientTests` (interception par `URLProtocol`, via le helper commun
`StubServer` — lui aussi exclu, c'est un outil et non une suite ; `LoopbackServer`, exclu de même, est
un vrai serveur gzip sur la boucle locale, pour ce que `URLProtocol` ne mesure pas : les octets reçus).

`StubServer` donne à chaque instance sa propre `URLSession` et sa propre identité : les tests
réseau tournent donc en parallèle sans se voir. Ne pas revenir à un emplacement statique partagé,
qui obligeait à sérialiser les suites et laissait un test sans réponse installée s'exécuter contre
celle du précédent. Les suites qui s'en servent portent `.timeLimit(.minutes(1))` : une requête attendue
(`requestReceived`) qui ne vient pas devient un échec nommé au lieu de pendre l'hôte — la limite
annule le test, et l'attente l'écoute ; aucun délai dans le helper.

Le chargeur de ressources qui ne répond jamais (`NeverLoading`) appartient à chaque test, et
les suites qui s'en servent (`PlaybackEndTests`, `RemotePlaybackTests`, `RemoteBookmarkTests`,
`RemoteScrobbleTests`, `RemoteQueueTests`, `SleepTimerPlaybackTests`) sont des classes qui le lâchent dans leur `deinit` : il annule alors les
demandes qu'il retenait. Une demande restée sans réponse bloque un fil d'AVFoundation même après
la fin du test et la libération de l'item ; ces fils sont pris sur ceux que le système accorde
au processus (64), les mêmes que ceux de Swift Testing, et une fois épuisés, tout le processus
se fige près d'une minute — les tests sans rapport compris (mesuré en CI). Ne jamais laisser un
tel chargeur partagé ni sans libération.

De même, un test qui poste des interruptions audio, des sorties perdues, l'arrière-plan ou la fin
de l'application les poste sur un `NotificationCenter` à lui, passé au lecteur
(`PlaybackController(systemEvents:)`, celui du système par défaut, que garde l'app), comme
`PlaybackEndTests`, `RemoteBookmarkTests` et `SleepTimerPlaybackTests` : postées sur le centre du
système, elles mettraient en pause les lecteurs des suites qui tournent en parallèle, écriraient
leurs signets et réarmeraient leur signal « en cours d'écoute ». La fin d'un item, elle, reste sur
le centre du système : le lecteur la filtre par l'item.

`LibraryScannerTests` fabrique ses fichiers audio au lieu d'en déposer dans le dépôt : du silence
encodé en AAC par `AVAudioFile`, puis remuxé avec ses tags par un export en passthrough. Un `.m4a`
de fixture serait un binaire opaque, impossible à relire, et le tag qu'on veut éprouver
n'apparaîtrait nulle part dans le code. Un test ne doit dépendre ni d'un vrai fichier audio du
système, ni du dossier `Documents` réel, ni de l'ordre d'exécution.
