# Passation — waveflow-ios

État du chantier, lu **en entier** par chaque agent au démarrage. `CLAUDE.md` fait autorité sur l'architecture, les commandes, les conventions et les pièges du code ; ce document dit **où en est le travail** et comment il s'organise. Il est tenu par le coordinateur, et c'est le seul fichier qui se commite directement sur `main`.

## État de `main`

- `main` à `48891f6` (13 décembre 2026). Aucune PR ni issue ouverte. Vague « synchronisation » en cours : #46 (H1) et #47 (H2) fusionnées, H3 (historique et signets) lancé le 13 décembre 2026, slot 1, branche `feat/historique-et-signets`.
- **Partie locale complète** : bibliothèque, albums, artistes, recherche, lecture avec file tenue à la main, playlists (création, renommage, suppression, ajout depuis n'importe quelle liste, glisser-déposer).
- **Source serveur, trois tranches fusionnées** : #20 (primitives : `ServerAddress`, `ServerError`, `PKCE`, `AuthClient`), #22 (`SessionStorage` dans le trousseau, `ServerConnection`), #23 (écran de connexion par `ASWebAuthenticationSession`, sélecteur de source). L'app sait se connecter et garder la session.
- **Sonic Editorial, phase 1 fusionnée** (#34) : jetons (`UI/Sonic/`), typographie DM Sans + Playfair, composants partagés (`UI/Components/`), palette posée sur les écrans existants sans changer leur mise en page, galerie Debug (`-SonicGallery <page>`). Spec des adaptations iOS : `docs/design/sonic-editorial-ios.md` ; la spec de référence reste celle d'Android (`../waveflow-android/docs/design/sonic-editorial.md`).
- **Sonic Editorial, phase 2 (vague Sonic 2) fusionnée** :
  - #35 : Now Playing et mini-lecteur recomposés, avec la nappe tirée de la pochette (`ArtworkAccent`, `Atmosphere`) et un état « en lecture » fidèle à `AVPlayer` (`showsPlaying`) ;
  - #36 : bibliothèque à pastilles, pages de collection avec nappe, recherche, navigation par `openRoute` ;
  - #37 : données de l'accueil, sans écran (date d'ajout `Song.addedAt`, historique d'écoute dans la base SwiftData des playlists, `ListeningTally`, suggestion du jour identique à Android).
- **Vague Sonic 3 fusionnée** (11 décembre 2026) :
  - #38 (lot D2) : `ListeningTally` branché dans `PlaybackController`, écran verrouillé compris, chaque saut encadré par `seekRequested(to:)` et `seekFinished(_:at:)` ; tri « ajout récent » dans la Bibliothèque ; `PlayHistoryStore.playedSongIDs` stocké. L'historique se remplit désormais à l'écoute ;
  - #39 (lot D1) : onglet **Accueil** en tête, choisi au lancement (carte *En écoute*, étagères, suggestion du jour, ajouts et écoutes récents) ; page **Réglages** (Apparence, Serveur, À propos) ; suggestion recalculée à minuit, nourrie par `RootView` et tirée seulement une fois l'historique chargé.
- **Vague Sonic 4 fusionnée** (11 décembre 2026) :
  - #40 (lot E1) : validation visuelle sur simulateur de tous les écrans (spec iOS § 12). Lignes de titre, « Reprendre » et suggestion empilées aux tailles AX ; grille d'albums à une colonne en AX ; milliers groupés par U+00A0 (`formatCount`, `UI/Labels.swift`) ; titre dans la page en DM Sans pour Réglages et Serveur (`FormScreenTitle`) ; nappe des cartes centrée sur la pochette (`.cardBackground(artworkURL:)`) ;
  - #41 (lot E2) : les onglets gardent leur identité au premier morceau (`tabViewBottomAccessory(isEnabled:)`) ; déconnexion fiable quand le trousseau refuse (`SignOutMarker`) ; « Écoute terminée » sur la carte de l'accueil (`Model/QueueEnd.swift`, `HomeListening`), fin de morceau suivie pour l'item courant seulement ; carte « En écoute » empilée et tuiles des carrousels élargies aux tailles AX ; milliers de la suggestion par U+00A0 (règle en deux copies, `SuggestionLabels` et `formatCount`, tenues égales par `countsLikeTheInterface`) ; plus aucun plist laissé par les tests.
- **Vague catalogue distant fusionnée** (12 décembre 2026), en lecture seule, sans audio ni pochettes :
  - #42 (lot F1, données) : modèles `Remote*`, pagination `CatalogPaging` (pages de 50 à la demande, doublons écartés), `CatalogSource` et son faux `InMemoryCatalogSource`, client HTTP `CatalogClient` (albums, artistes, détail d'album et d'artiste, recherche). Contrat : une requête dont le titulaire change (serveur ou compte) ou qui finit après une déconnexion lève `CancellationError`, et seul un vrai refus de la session de la requête donne `.unauthorized`. Un 401 périme le jeton, renouvelle une fois et rejoue, comme Android. Le rafraîchissement de `ServerConnection` est réservé à sa génération ;
  - #43 (lot F2, écrans) : l'écran Serveur montre le catalogue (pastilles Albums · Artistes, recherche à 50 résultats par sorte après 300 ms sans frappe, pages d'album et d'artiste par `RemoteRoute`, page Compte) ; `CatalogStore` construit une fois par `WaveFlowApp`, qui suit le compte de la session ; mini-lecteur visible côté serveur ; durées bornées (`wholeSeconds`, `UI/DurationFormat.swift`) ; spec iOS § 13 « Catalogue distant ». Les pistes s'affichent mais ne se jouent pas encore.
- **Vague pochettes et lecture fusionnée** (12 et 13 décembre 2026) :
  - #44 (lot G1, pochettes) : `ServerArtworkLoader` demande `GET /api/v2/artwork/{hash}` par empreinte seulement (rien sans empreinte valide), avec les règles de `CatalogClient` (un 401 renouvelé une fois, rien rendu sous un autre titulaire, après une déconnexion ou à une tâche annulée). Cache disque `Caches/ServerArtwork/<origine échappée>/<empreinte>` (`ArtworkDiskCache`, écriture atomique, nom haché au-delà de 255 octets), téléchargements partagés et annulés avec la dernière ligne (`SharedLoads`). Le chargeur rend une URL de fichier : `Artwork` et `ArtworkAccent` la lisent sans changement, posé par `WaveFlowApp` dans `\.serverArtwork` (`ServerArtworkSource`). Grille, lignes, recherche et pages d'album et d'artiste montrent les vraies pochettes, la nappe des pages s'en teinte. Vues par l'utilisateur sur un vrai serveur (grille et recherche) ;
  - #45 (lot G2, lecture) : les morceaux du serveur se jouent par le même `PlaybackController`, la file (`QueueTrack`) ne portant qu'une source à la fois. Une page d'album a « Lire » et « Aléatoire », un titre de la recherche se joue seul, la page d'artiste n'a aucun bouton. Flux par **ticket** (`StreamResolver`, `CatalogClient.streamTicket`) : demandé au chargement du morceau, resservi jusqu'à une minute de son échéance et toujours la minute qui suit sa réception, URL relative résolue contre l'origine ; un item en échec réessayé une fois ; un saut sans ticket valable devient l'endroit où reprendre. Qualité d'origine, rien sur disque, aucune écoute distante comptée. Compte quitté (option D) : la file devient orpheline (`queueLeftItsAccount`, levée seulement par un nouveau lancement, même si le compte revient) ; son morceau finit dans son item, sans nouveau ticket et sans pochette, puis la file se vide ; « suivant », « précédent » ou un échec la vident aussitôt. Pochettes au mini-lecteur, au plein écran et dans la file par `TrackArtwork`, à l'écran verrouillé par le chargeur, qui reçoit désormais le compte attendu (`file(for:expecting:)`) et ne lit ni disque ni réseau s'il diffère de la connexion. `PlaybackController` reçoit une fabrique d'items : les tests de lecture distante tournent sans réseau. Essayé par l'utilisateur sur un vrai serveur (lecture, Aléatoire, déconnexion en cours de lecture), sauf l'écran verrouillé.
- **Vague synchronisation, en cours** (13 décembre 2026) :
  - #46 (lot H1, socle sans écran) : données personnelles du serveur (favoris, notes, historique, signets) par `sync/snapshot`, `sync/changes` et `sync/ack`, dans `PersonalDataStore` et sa base à part `PersonalData.store`, exclue des sauvegardes. File d'écritures durable avec identifiant d'opération, remise sur un 204 seulement, jamais redirigée ; un renouvellement de session en échec sans refus ne compte pas l'essai (`SessionUnavailable`) ; au plafond de 1 000, la tête essayée reste (D21). Accusé après l'écriture durable, jamais depuis le repli en mémoire ni pour ce qu'un effacement a retiré, rejeu d'un 401 compris (`beforeSending`). Base illisible mise de côté avec son journal, projection illisible repartie d'un instantané. Effacement d'un seul compte par époque (D8 bis), la copie mise de côté exceptée. Effets de bord : le ticket de flux ne suit plus une redirection ; le catalogue charge ses premières pages au lancement, comme Android. Spec : `docs/donnees-personnelles-ios.md`.
  - #47 (lot H2, favoris et notes à l'écran) : le cœur et la note sur une vue prête du compte montré (`PersonalRules.marks`), au lecteur, sur les pages d'album et d'artiste et dans le menu d'une ligne ; un cœur ou une note refusés se disent (alerte, feuille « Noter… » gardée ouverte). Pastille **Favoris** du catalogue, relevée à son ouverture, ses fiches rangées sous leur propre entité comme Android (`FavoriteCards`). « Se déconnecter et effacer ses données » sur la page Compte (`AccountErasure`) : ouvertures lues, session fermée sur l'appareil (`signOutLocally`), effacement, puis révocation lancée sans l'attendre ; un refus de la base se dit avec « Réessayer ». Galerie : `-SonicGallery server account erasefail` et `writefail`. Essayé par l'utilisateur sur un vrai serveur (intégration H1 + H2).
- **Outils** : Xcode 27.2, simulateurs iOS 26.5 et 27.2. Le harnais Linux est vert : 616 tests ; 849 sous Xcode.

### Avertissements de référence (build propre de `main`)

**Aucun** depuis #33 (9 décembre 2026), qui a corrigé les cinq apparus avec Xcode 27. Une branche n'en ajoute aucun : `checks.sh build` doit afficher `avertissements : 0`. Ceux des fichiers de test ne sortent qu'au build des cibles de test (`build-for-testing`, que fait `checks.sh`), pas au build de l'app seule.

## Feuille de route

1. ~~**Avertissements Xcode 27**~~ — fait : #33. La cible de déploiement reste iOS 26.5.
2. **Sonic Editorial**, la direction artistique d'Android V3 adaptée en SwiftUI, en quatre phases :
   - ~~fondations du design system~~ — fait : #34 ;
   - ~~adaptation des écrans~~ — fait : lecteur et mini-lecteur (#35), bibliothèque, collections et recherche (#36), données de l'accueil (#37), historique branché au lecteur (#38), accueil et réglages (#39). Réglages tranchés par l'utilisateur : **sans la section Son** d'Android (ReplayGain et égaliseur demanderaient `AVAudioEngine`, chantier à part) ;
   - ~~validation visuelle sur simulateur~~ — faite : #40, #41 (spec iOS § 12). iPad hors vague ; « Augmenter le contraste » à définir d'abord côté Android ; VoiceOver pas encore éprouvé en conditions réelles ;
   - suite : le catalogue distant (point 3) ;

   Règles tranchées : le verre natif d'iOS 26 sert la navigation (barre d'onglets, barres de navigation, menus, sheets, popovers), jamais le contenu ; le mini-lecteur est Sonic avec un verre natif maîtrisé ; aucun Liquid Glass recréé à la main ; pas de repli avant iOS 26 (cible 26.5) ; Dynamic Type, VoiceOver, « Réduire les animations » et « Réduire la transparence » respectés. La spec iOS ne documente que les adaptations, sans recopier celle d'Android.

   Tranché en phase 2 : trois onglets comme Android (Accueil, Bibliothèque à pastilles, Recherche) ; chiffres à chasse fixe sur les compteurs (durées, temps) en gardant DM Sans, qui n'a pas de `tnum`. Ce qui reste à signaler à Android est en fin de document.
3. **Catalogue distant** (serveur WaveFlow v2.5 stable), en deux temps :
   - ~~lecture seule sans audio~~ — faite : #42, #43 (albums, artistes, détails, recherche ; `/libraries` et `/tracks` non branchés). « Apparaît sur » écarté pour l'instant ;
   - ~~pochettes et lecture~~ — faites : #44, #45. Lecture par **ticket de flux** comme Android (`POST /tracks/{id}/stream-ticket`, demandé juste avant chaque morceau : AVPlayer ne pose pas d'en-tête `Authorization`), qualité d'origine seulement, sans cache disque de l'audio. Restent hors périmètre : transcodage, lecture hors ligne, écoutes distantes.
4. **Synchronisation des données utilisateur** : `/sync/snapshot` → curseur → `/sync/changes` → ack. Le WebSocket n'est qu'un réveil, jamais une livraison d'état.
   En cours (vague « synchronisation »), en trois lots : H1 socle sans écran (`PersonalDataStore`, file d'écritures durable, base SwiftData à part `PersonalData.store`, jamais dans `Playlists.store`), H2 favoris et notes à l'écran, H3 historique et signets. H2 et H3 partent du contrat de H1 (`41d0ebf`) et se fusionnent après lui.
   Android a ajouté depuis **D8 ter** (l'effacement confirmé survit à la mort du processus : la fermeture pour effacer s'écrit avec la session fermée, et se reprend au démarrage avant de publier la session relue). C'est le défaut « effacement inachevé » refusé sur #47 : à porter dans un lot à part, après H3.
5. **Bibliothèque unifiée**, à faire aussi sur iOS (annoncé par l'utilisateur le 13 décembre 2026, pas encore lancé). Conception d'Android, qui fait foi : `../waveflow-android/docs/bibliotheque-unifiee.md` (#178, décisions Q1 à Q14, règles U1 à U24, lots BU1 à BU5). Un filtre « Tout » · « Appareil » · « Serveur » (« Tout » par défaut, gardé par compte) sur Albums, Artistes, Titres et la Recherche ; le catalogue du serveur **copié** dans une base locale par compte (premier relevé sur réseau non facturé, « Relever maintenant » sur le forfait avec plafond) ; pas de dédoublonnage ; Playlists et Favoris hors du filtre ; la page Serveur ne garde que ce que le filtre ne couvre pas. **Renverse** la règle actuelle de `CLAUDE.md` (« la source est un mode et non un filtre », listes jamais mêlées) : `CLAUDE.md` et `docs/design/sonic-editorial-ios.md` changeront avec le premier lot. À découper en vague sur demande de l'utilisateur, après la synchronisation.
6. **Rattrapage d'Android**, avant la bêta (l'utilisateur, le 13 décembre 2026 : « on finit tout », Android est en pause pour qu'iOS rattrape). Ce qu'Android a et qu'iOS n'a pas, specs dans `../waveflow-android/docs/` : minuteur de sommeil ; paroles synchronisées (`paroles.md`) ; écoutes envoyées au serveur et piste en cours (`ecoutes-vers-le-serveur.md`) ; playlists du serveur, partages et file synchronisée (`playlists-du-serveur.md`) ; cache des morceaux du serveur et qualité automatique par transcodage (`qualite-automatique.md`, `deplacement-dans-un-transcodage.md`) ; ReplayGain et égaliseur (`audio-avance.md`, `AVAudioEngine`) ; radios (`radios.md`) et podcasts (`podcasts.md`) ; Android Auto et recherche vocale (`recherche-vocale.md`), à traduire en CarPlay et App Intents. Ordre et découpage à tracer avec l'utilisateur, une vague à la fois.
7. **Préparation de la bêta TestFlight**, constatée le 13 décembre 2026 : `AppIcon.appiconset` sans image ; aucun `PrivacyInfo.xcprivacy` (l'app lit `UserDefaults` et la date d'ajout des fichiers, deux API à raison déclarée) ; `DEVELOPMENT_TEAM` absent du projet — Team ID fourni par l'utilisateur : `2TB8A2A27V`, compte et certificat de signature prêts ; `TARGETED_DEVICE_FAMILY = "1,2"` alors que l'iPad n'est pas validé ; `ITSAppUsesNonExemptEncryption` absent ; aucun essai sur un vrai iPhone (écran verrouillé d'un morceau du serveur jamais vu). Fiche App Store Connect et envoi : l'utilisateur.

Décisions déjà prises : Authorization Code + PKCE par le navigateur système (aucun formulaire de mot de passe) ; sélecteur de source en tête d'écran, ni onglet en plus ni listes mêlées (RFC-003 interdit la fusion des catalogues tant que le rapprochement par empreinte n'existe pas). Les listes mêlées seront revues par la bibliothèque unifiée (point 5), sous filtre et sans dédoublonnage, comme le bureau et Android.

Tranché par l'utilisateur pour le catalogue (11 décembre 2026) : pages de 50 à la demande ; écran comme Android ; mini-lecteur visible côté serveur ; échecs dits comme Android (pas de « Réessayer » sur une recherche en échec, un 404 traité comme une panne du serveur) ; recherche à 50 résultats par sorte ; pochette de secours teintée par le titre ; « Recherche sur le serveur… » affiché pendant la frappe.

Tranché par l'utilisateur pour la lecture (12 décembre 2026) : flux par ticket, comme Android ; une seule source à la fois dans la file ; aucune écoute distante comptée pour l'instant ; deux lots en parallèle (G1 pochettes, G2 lecture). À la déconnexion ou au changement de compte ou de serveur, le morceau en cours va au bout puis la file se vide, et « suivant » ou « précédent » la vide tout de suite ; aucun ticket ne part sous un autre compte. Pas de Lire ni d'Aléatoire sur la page d'artiste du serveur, qui ne rend que des albums.

Tranché par l'utilisateur pour la synchronisation (13 décembre 2026) : périmètre comme Android (favoris, notes, historique des 500 dernières écoutes terminées, signets ; playlists, partages et file du serveur ignorés pour l'instant) ; écritures hors ligne dans une **file durable**, chacune avec son identifiant d'opération ; à la déconnexion, les données du compte sont **gardées**, et « Se déconnecter et effacer ses données » n'efface que ce compte ; **pas de WebSocket** : relève au lancement, à l'ouverture d'une session, au retour au premier plan, après une écriture remise et à l'ouverture de la pastille Favoris.

## Vagues

| Vague | Cartes | État |
|---|---|---|
| 0 | Outillage : skill `wi-worker`, scripts, relecteur `wi-reviewer`, ce document | en cours |
| Sonic 1 | Fondations de Sonic Editorial (un ouvrier, slot 1) | fusionnée : #34 |
| Sonic 2 | Lots A lecteur (slot 1), B bibliothèque et navigation (slot 2), C données de l'accueil (slot 3) ; intégration au slot 4 ; revues Bitbucket n° 3 à 5 | fusionnée : #35, #36, #37 (10 décembre 2026) |
| Sonic 3 | Lots D1 accueil et réglages (slot 1), D2 historique branché au lecteur (slot 2) ; intégration au slot 3 ; revues Bitbucket n° 6 et 7 | fusionnée : #38, #39 (11 décembre 2026) |
| Sonic 4 | Lots E1 validation visuelle (slot 1), E2 défauts notés (slot 2) ; intégration au slot 3 ; revues Bitbucket n° 8 et 9 ; E1 avant E2 | fusionnée : #40, #41 (11 décembre 2026) |
| Catalogue distant | Lots empilés F1 données puis F2 écrans ; intégration au slot 3, essayée par l'utilisateur sur un vrai serveur ; revues Bitbucket n° 10 et 11 | fusionnée : #42, #43 (12 décembre 2026) |
| Pochettes et lecture | Lots parallèles G1 pochettes (slot 1) et G2 lecture (slot 2) ; revue Bitbucket n° 12 (G1) ; G2 ajoute l'écran verrouillé après G1 | fusionnée : #44 (12 décembre 2026), #45 (13 décembre 2026) ; revue Bitbucket n° 13 (G2) |
| Synchronisation | Lots H1 socle (slot 1, `feat/synchro-donnees-personnelles`) et H2 favoris et notes (slot 2, `feat/favoris-et-notes`), empilés sur le contrat `41d0ebf` ; H3 historique et signets ensuite ; H1 fusionné avant H2 (conflit attendu sur `CLAUDE.md` seulement) | en cours : #46 (H1) fusionnée (13 décembre 2026), revue Bitbucket n° 14 ; H2 essayé par l'utilisateur sur un vrai serveur (intégration H1 + H2), rebasé, revue Bitbucket n° 15 validée, #47 fusionnée (13 décembre 2026) ; H3 historique et signets (slot 1, `feat/historique-et-signets`, D28 et D29) lancé le 13 décembre 2026 |

Issues hors vague : aucune. Défauts notés, sans carte :

- `PlaylistStorage` : un `save()` raté laisse ses modifications en attente, sans retour arrière ;
- un fichier remplacé au même chemin relatif hérite des playlists, de l'historique et de la suggestion de l'ancien (`Song.id` est le chemin) ;
- l'avis de récupération de `LocalDatabase` est perdu si l'app s'arrête avant de l'afficher ;
- mises en page larges (iPad, `TARGETED_DEVICE_FAMILY` 1,2) non reprises par Sonic : hors vague, à trancher avec l'utilisateur ;
- un aller-retour sur la source serveur efface la requête de recherche et le défilement (les onglets quittent la hiérarchie) ;
- `SignOutMarker` n'identifie pas la session quittée : une interruption entre l'enregistrement d'une nouvelle session et la levée de la marque la ferait effacer au lancement suivant (issue sûre : déconnecté). Refusé à la revue n° 9, à reprendre si le serveur donne un identifiant de session ;
- `PlaybackController` enregistre ses commandes sur le `MPRemoteCommandCenter` partagé sans les retirer au `deinit` : sans effet dans l'app (un seul contrôleur), à garder en tête pour les tests qui en créent plusieurs ;
- variantes « Augmenter le contraste » des jetons : à définir d'abord dans la spec d'Android ;
- VoiceOver et `performAccessibilityAudit` jamais passés en conditions réelles ;
- `InMemoryCatalogSource.callReceived()` n'écoute pas l'annulation : un test qui attend un appel jamais passé pend au lieu d'échouer ;
- le champ de recherche du catalogue vidé à la déconnexion et au changement de serveur : garanti par le code et les tests, jamais vu à l'écran ;
- un second 401 juste après un renouvellement réussi remonte « Session expirée. Reconnecte-toi. » sans fermer la session, comme sur Android : l'utilisateur passe par « Se déconnecter » de la page Compte. Refusé à la revue n° 11 ; à reprendre avec Android si le contrat change ;
- aucune réponse du serveur n'est plafonnée en taille (`CatalogClient` comme `ServerArtworkLoader` lisent le corps en entier) : refusé sur une seule route aux revues n° 12 et #44, à décider pour tous les appels à la fois ;
- une pochette coupée en route n'est pas détectée (ImageIO décode encore un JPEG amputé) ; le serveur annonce toujours la longueur, une connexion fermée avant devrait lever une erreur d'`URLSession` — non éprouvé ;
- une purge du cache des pochettes pendant que l'app tourne n'a jamais été vue à l'écran (relue du disque à chaque apparition, garanti par le code seulement) ;
- l'écran verrouillé avec un morceau du serveur (pochette, commandes, pochette retirée au départ du compte) n'a jamais été vu : le simulateur ne l'affiche pas, et le retour depuis l'écran verrouillé l'a figé. À vérifier sur un iPhone réel ; la garde de compte de sa pochette n'est atteinte par aucun test ;
- la pochette du serveur dans le mini-lecteur et le plein écran, corrigée après l'essai de l'utilisateur, n'a été vue qu'au simulateur sur la galerie, pas contre le vrai serveur ;
- un refus de plage en pleine lecture d'un original pourrait ne lever que `failedToPlayToEndTimeNotification`, que le lecteur n'observe pas, sans passer l'item en `.failed` : ni relance ni vidage d'une file orpheline. Non vérifié, il faut un vrai flux ;
- deux tests de lecture distante gardent une fenêtre d'observation (500 ms après le second échec, 300 ms pour le saut en vol) : une absence ne se prouve pas sans fenêtre ; refusé aux revues n° 13 et #45 ;
- `InMemoryCatalogSource` ne voit pas un titulaire passé de A à `nil` puis revenu à A pendant une demande retenue, comme le vrai client : refusé (pas de génération de session pour le même compte). Seul l'accusé de la synchro s'en protège (époque relue par `beforeSending`) ;
- `PlayHistoryStoreTests` attend 2 s au plus l'historique (`waitForEntries`) : trois tests ont dépassé ce délai une fois sur le runner GitHub chargé (#46), verts à la relance ;
- la copie mise de côté d'une base illisible (`Damaged-…`) garde tous les comptes : « Se déconnecter et effacer ses données » ne la touche pas, et l'écran le dit (« effacés de l'application ») ;
- « Réessayer » de l'alerte d'échec d'effacement (H2) n'a pas rouvert l'alerte une fois sur huit essais, au simulateur ; cause non établie ;
- si l'on repasse en mode appareil pendant que l'alerte d'échec d'effacement est ouverte, l'échec se perd (`@State` de `ServerScreen`) ;
- l'effacement inachevé : la demande ne vit que dans `ServerScreen`, un refus de la base suivi d'un redémarrage la perd, et la reconnexion rouvre le compte avec ses données et sa file. Refusé à la revue n° 15 et sur #47 : une demande durable, reprise au lancement avant `connection.restore()`, est un lot à part (Android aussi) ;
- la révocation (`POST auth/logout`) part sans reprise après la déconnexion, comme avant H2 et comme Android : app tuée ou serveur injoignable, le jeton reste valide jusqu'à son échéance.

## Le mode orchestration

Repris d'Android (cinq vagues depuis le 24 novembre) et du bureau.

- **L'utilisateur** décide du produit, teste le build d'intégration et **fusionne seul** les PR.
- **Le coordinateur** trace les vagues avec l'accord de l'utilisateur, lance les ouvriers, relit, intègre, pousse, ouvre la PR de revue Bitbucket puis la PR GitHub, tient ce document et relaie les questions. Il ne code pas les cartes.
- **Les ouvriers** : une session par carte, dans son propre worktree, qui charge la skill `wi-worker` au démarrage. Un ouvrier pousse sa branche et rend un rapport ; il n'ouvre aucune PR et ne touche pas ce document.
- **Le relecteur** `wi-reviewer` : lecture seule, lancé sur une branche finie avant la revue Bitbucket, sans les conclusions de l'auteur.

Une vague : trois ouvriers au plus, sur des **fichiers disjoints**, regroupés en lots par domaine (une PR par lot), issues étiquetées `vague: N`. Branche finie → relecture → intégration dans une branche jetable → test de l'utilisateur → revue sur Bitbucket → PR GitHub → fusion par l'utilisateur → mise à jour de ce document.

### Circuit de revue (depuis le 8 décembre 2026)

CodeRabbit et Greptile ont expiré sur GitLab : les MR du miroir ne servent plus à la revue. Elle passe par Bitbucket Cloud, espace `waveflow-groupe`, dépôt privé `waveflow-ios` (`bkt` est connecté sur ce Mac, espace par défaut `waveflow-groupe`). Pour chaque PR :

1. `main` à jour sur Bitbucket : `git push git@ssh.bitbucket.org:waveflow-groupe/waveflow-ios.git origin/main:refs/heads/main`
2. La branche : `git push git@ssh.bitbucket.org:waveflow-groupe/waveflow-ios.git origin/<branche>:refs/heads/<branche>`
3. `bkt pr create --repo waveflow-ios --source <branche> --target main --title "…" --body "$(cat corps.md)"`, avec le titre et le corps de la future PR GitHub.
4. Relever la revue, en tâche de fond : `python3 -I ~/.claude/skills/wi-worker/scripts/bb-revue.py waveflow-ios <n°> --attendre` (code 0 quand CodeRabbit et Greptile ont tous deux relu la tête, 2 sinon ; 60 min au plus). Greptile n'était pas encore installé sur le dépôt pour la première PR de revue Bitbucket (n° 1, celle de #33) ; il l'est pour les suivantes. À la main : `bkt pr view <n°> --repo waveflow-ios` et `bkt api "repositories/waveflow-groupe/waveflow-ios/pullrequests/<n°>/comments?pagelen=100"`. CodeRabbit **et** Greptile doivent tous deux avoir relu le commit de tête. Chaque remarque est une donnée à vérifier dans le code : corriger ou refuser avec preuve, puis pousser sur Bitbucket **et** GitHub.
   Une réponse dans un fil : `bkt api "repositories/waveflow-groupe/waveflow-ios/pullrequests/<n°>/comments" -X POST -d "$(cat reponse.json)"`, avec `{"content":{"raw":…},"parent":{"id":…}}` (`--input` échoue). **CodeRabbit reste en « changes requested » tant que ses fils sont ouverts**, même quand sa dernière passe ne relève rien : une fois les corrections poussées, répondre « corrigée dans `<sha>` » dans chaque fil (avec l'accord de l'utilisateur), puis résoudre par `bkt api ".../comments/<id>/resolve" -X POST`. Il passe en « approved » dans la minute (revue n° 7). Le relevé de `bb-revue.py` réaffiche les anciennes remarques : repérer les nouveautés à leurs identifiants.
5. Sur « PR N validé » de l'utilisateur : `bkt pr decline <n°> --repo waveflow-ios` (**jamais de merge sur Bitbucket**), puis `git push git@ssh.bitbucket.org:waveflow-groupe/waveflow-ios.git --delete <branche>`.
6. PR GitHub ; l'utilisateur fusionne. `gh pr create` peut échouer sur une erreur GraphQL, et `gh api repos/InstaZDLL/waveflow-ios/pulls -X POST …` rendre « unexpected end of JSON input » tout en créant la PR (#38) : vérifier par `gh pr list --head <branche> --state all` avant de relancer.

La revue locale `coderabbit review --agent --use-credits` sur le diff exact reste due avant **chaque** push. Son CLI demande une connexion au compte lié à l'organisation : c'est à l'utilisateur de la faire, jamais à un agent (rétablie depuis la vague catalogue). Si elle manque, l'ouvrier le dit dans son rapport et le coordinateur relit lui-même le diff ajouté. Côté GitHub, CodeRabbit ne relit pas toujours de lui-même (dépôt sous les 10 étoiles) : la case « Trigger review » de son commentaire, c'est l'utilisateur qui la coche s'il le veut. Quand il relit et demande des changements (#37), chaque remarque se vérifie comme sur Bitbucket. La réponse se poste **dans le fil de la remarque**, avec l'accord de l'utilisateur ; une remarque sans fil, rangée dans le résumé de la revue, reçoit un commentaire général. L'accord permanent de répondre aux refus ne vaut que pour Bitbucket.

**Après chaque fusion**, les PR suivantes de la vague entrent en conflit sur `CLAUDE.md`, que chaque lot complète. L'ouvrier suivant rebase sur `main`, garde les ajouts des deux côtés et recompte les suites depuis `Package.swift` et le dossier de tests, sans recopier un des deux comptes. Une PR ne se rebase qu'une fois sa devancière fusionnée, sinon elle entrerait en conflit deux fois. Un conflit **sémantique** échappe à git : un champ rendu obligatoire par un lot (`Song.addedAt`, vague Sonic 2) casse le build des autres. Seul le build de la branche d'intégration le révèle, et le lot fusionné en dernier fait l'adaptation. Une PR de revue Bitbucket ne fusionne jamais : elle se refuse. Les bumps Dependabot ne passent pas par ce circuit : CI verte sur GitHub, puis l'utilisateur fusionne. Ce document, seul commit permis sur `main`, se pousse sur `origin` **et** sur Bitbucket.

### La machine

Mac M2, **8 Go**. Mesure du 8 décembre 2026 sur `main` (`checks.sh` complet, 310 s) :

| Étape | Durée | Mémoire |
|---|---|---|
| harnais Linux (`swift test`, 133 tests) + typecheck | 17 s | négligeable |
| build propre (`clean build-for-testing`) | 9 s (cache de compilation d'Xcode 27) | libre 70 → 38 %, bref |
| tests (`test-without-building`, 201 tests) | 238 s | libre ~28 %, swap 1,3 → 4,7 Go |

Le coût est dans les tests : le simulateur démarré et l'hôte de test. `LibraryScannerTests/sharesOneArtworkFilePerAlbum` prend à lui seul ~80 s. D'où :

- **une seule checklist (`checks.sh`) à la fois sur la machine**, tous slots confondus — elle pose un verrou commun et attend son tour ;
- **jamais de simulateur qui démarre pendant une checklist** — `sim.sh start` refuse ; les tests tournent d'ailleurs sur le simulateur du slot, que `sim.sh stop` refuse d'arrêter pendant ce temps ;
- les ouvriers peuvent être plusieurs à lire et écrire du code, mais leurs checklists se suivent (~5 min chacune) : **deux ouvriers par vague**, trois seulement si l'un d'eux construit peu.

Chaque slot a son simulateur, « WaveFlow slot N » (iPhone 17 Pro, runtime iOS le plus récent), et son DerivedData **hors de `~/Documents`**, dans `~/Library/Developer/waveflow-wi/<worktree>/` (journaux et captures restent dans le dossier git du worktree). Ce DerivedData ne part pas avec le worktree : le coordinateur l'efface au nettoyage, avec le worktree, la branche et le simulateur du slot.

## Pièges

Ceux du code sont dans `CLAUDE.md`. Ceux de méthode :

- **`-only-testing` sans parenthèses** n'exécute aucun test et rend `** TEST SUCCEEDED **` : `checks.sh tests` refuse un décompte nul.
- **Prouver chaque test par retrait.** Sur la session serveur, trois tests passaient sans le code qu'ils prétendaient couvrir — chaque fois parce qu'une annulation devançait la garde visée. Quand un chemin n'est pas atteignable par un test, le dire dans le commentaire.
- **Vérifier sur simulateur ce qui se voit** : un « Edit » anglais au milieu de l'interface française n'est apparu que là.
- **Build propre pour les avertissements** : un build incrémental tait ceux des fichiers qu'il ne recompile pas.
- **Une demande d'accès macOS aux « Documents » bloque `xcodebuild` en silence.** Le DerivedData des worktrees est sous `~/Documents` : quand un test échoue, la symbolication de XCTest ouvre des fichiers là, et macOS demande au simulateur l'accès au dossier. Tant que la demande reste sans réponse, la checklist pend à 0 % de CPU au lieu d'échouer (2 h 14 constatées). Un test hébergé dans le simulateur ne lit jamais l'arborescence source (`#filePath`) : il lit ce que le bundle compile. Devant une checklist muette, regarder le CPU avant d'attendre. Les retraits de validation, qui font échouer des tests exprès, y tombaient à chaque fois. Corrigé le 9 décembre 2026 : `setup-worktree.sh` place le DerivedData hors de `~/Documents`, et `checks.sh` refuse un slot qui l'y a encore.
- **Une image remplie déborde de son cadre** si l'on rogne l'image elle-même : `scaledToFill` lui donne la taille remplie. Poser l'image en `overlay` d'un `Color.clear` qui prend le cadre, puis rogner (vu au simulateur sur la galerie, page `images`). `Artwork` le fait ; l'ancien `ArtworkView`, qui ne le faisait pas, a disparu avec #36.
- **`sim.sh shot` juste après un lancement** peut rendre l'écran de lancement blanc, jugé stable à tort : reprendre une capture avant de conclure (`xcrun simctl io <udid> screenshot` après quelques secondes). Défaut d'outillage connu, à corriger, comme deux autres : `sim.sh start` ne refuse pas encore de démarrer quand le simulateur d'un autre slot tourne (un seul à la fois sur 8 Go), et la vérification des signatures SSH demande `gpg.ssh.allowedSignersFile`, absent.
- **Un premier démarrage de simulateur neuf** rend un écran blanc plus long que d'habitude : attendre avant de capturer.
- **La première lecture après le démarrage du simulateur** peut mettre ~5 s à partir, sans que l'écran bouge : attendre avant de retoucher (sinon le second toucher tombe sur la carte apparue entre-temps). Non observé sur appareil.

## Conventions

Tout en français (commentaires, interface au tutoiement, commits, PR) ; identifiants et noms de tests en anglais. Commits conventionnels signés, sans aucune trace de l'outil. Branche + PR pour tout, sauf ce document. Détail dans `CLAUDE.md`.

## En suspens hors chantier

`main` est protégée par le ruleset GitHub « Main » (PR obligatoire, résultats CodeQL attendus). Le push direct de ce document le contourne (« Bypassed rule violations ») : le compte qui pousse en a le droit. Si ce contournement cesse, le signaler à l'utilisateur ; ne jamais fusionner avec `--admin`. `CODEOWNERS` : non vérifié.

Côté Android, à signaler à son agent : deux contrastes faux dans la spec (`ink` sur `canvas` en clair, 15,35:1 ; `ink3` sur `floating` en sombre, 4,6:1), le texte de la licence OFL des polices absent de l'APK, la règle des chiffres à chasse fixe sur les compteurs, adoptée sur iOS, et les milliers groupés par une espace insécable U+00A0 (« 1 031 titres »), là où Android écrit « 1031 » ; U+202F, l'espace fine, n'a pas de glyphe dans DM Sans. Catalogue distant : iOS affiche « Recherche sur le serveur… » dès la frappe, pendant le délai de 300 ms, et non seulement une fois la requête partie.
