# Les écoutes envoyées au serveur, côté iOS

La spec qui fait foi est celle d'Android :
[`docs/ecoutes-vers-le-serveur.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/ecoutes-vers-le-serveur.md),
règles N1 à N18. Ce document ne dit que ce qu'iOS en adapte, et pourquoi. Une
règle qui n'y figure pas s'applique telle quelle. Le serveur fait foi pour le
contrat (`src/api/playback.rs`, `src/services/playback.rs` de
`waveflow-server`, lus au commit `549ab28` et après `f0a10a8`).

## Les pièces

| Pièce | Fichier | Rôle |
|---|---|---|
| Écoute, file, signal | `Model/Scrobbles.swift` | `PendingScrobble`, `ScrobbleQueue` (N5 à N10), `NowPlayingCue` (N14, N17 remplacée), protocole `ScrobbleDestination` |
| Compte d'écoute | `Model/PlayHistory.swift` | `ListeningTally`, le seuil de vingt secondes, suit désormais l'identifiant de file (`QueueTrack.ID`) |
| File, envoi, signal en vol | `Data/ScrobbleStore.swift` | une boucle d'envoi sur le main actor, les réveils, un seul signal en vol |
| Stockage | `Data/ScrobbleStorage.swift` | `ScrobbleFile`, un fichier JSON à part ; `InMemoryScrobbleStorage` |
| Retour du réseau | `Data/NetworkReturnMonitor.swift` | `NWPathMonitor`, un réveil seulement |
| Client | `Server/ScrobbleClient.swift` | `POST /api/v2/scrobbles`, par `CatalogClient` |
| Faux serveur | `Data/InMemoryScrobbleDestination.swift` | tests, galerie |

Tout ce qui décide (seuil, file, rythme, signal, et le vrai fichier) ne
dépend que de Foundation et s'éprouve dans le harnais Linux. Le lecteur ne
fait que nourrir le compte d'écoute et `NowPlayingCue`.

## Ce qu'iOS adapte

### Une écoute du serveur ne part qu'au serveur (N1)

Décision de l'utilisateur, écart assumé avec la première phrase de N1 : sur
Android, l'écoute d'une piste du serveur entre dans l'historique local **et**
part au serveur. Sur iOS, elle ne part qu'au serveur. L'historique de
l'appareil (`PlayHistoryStore`, « Écoutés récemment » et « Reprendre » de
l'accueil, la suggestion du jour) reste celui des fichiers : il est rangé par
chemin relatif (`Song.id`), et un morceau du serveur n'y aurait pas de sens
(RFC-003 sépare les sources). L'historique du serveur, lui, revient par la
synchronisation (D7, pastille Favoris) : une écoute envoyée par l'iPhone y
reparaît par le journal.

Le seuil est le même : `ListeningTally`, vingt secondes du morceau parcourues
en lecture, sauts exclus. Il rend l'identifiant de file (`QueueTrack.ID`) :
`.local` va à l'historique de l'appareil, `.remote` au serveur seul. Un
fichier de l'appareil ne part jamais ; un identifiant qui n'est pas un UUID
non plus (N2). Il n'y a ni radio ni podcast sur iOS.

### Le compte de l'écoute est celui de sa file (N3)

Android lit le compte de la session au moment où l'écoute est notée, et ne
l'envoie pas si la piste a commencé sous un autre, ni sans session. iOS
l'attribue au **compte de la file** (`RemoteTrack.account`), sous lequel son
ticket de flux a été demandé : c'est le compte lu quand l'écoute est notée,
puisqu'il voyage avec le morceau. Décision de l'utilisateur : une file
orpheline (compte quitté pendant le morceau) ou une déconnexion gardent leurs
écoutes jusqu'au retour de ce compte, comme les signets (D18). Rien ne part
sous un autre compte : la file ne tend au client que les écoutes du compte
ouvert, et le client refuse en `CancellationError`, sans rien envoyer, une
connexion qui n'est pas au compte de l'écoute.

« Le compte ouvert » s'entend à la clé du compte (`storageKey`, D1) : une
écoute notée sous `https://hôte:443` part quand la session se rouvre sous
`https://hôte`, et l'envoi la présente sous l'adresse de la session.

### La file : un fichier à part, qui suit les sauvegardes (N5, N7)

`Application Support/Scrobbles/PendingScrobbles.json`, réécrit d'un bloc et
atomiquement à chaque changement, relu au premier besoin. Pourquoi pas
`PersonalData.store`, la base des données personnelles :

- elle est **exclue des sauvegardes**, et sa file refuse toute écriture tant
  que l'exclusion ne se pose pas (D21 bis) : les écoutes s'y perdraient pour
  une règle qui vise des intentions qui périment (un favori restauré
  défairait un geste plus récent). Une écoute est un fait. Restaurée ailleurs,
  elle repart avec son identifiant d'opération, et le serveur reconnaît un
  renvoi avant de chercher la piste. La file **suit donc les sauvegardes**,
  comme la table d'Android dans `waveflow.db`. Risque connu, non éprouvé : si
  le serveur a purgé la trace d'une opération entre-temps, une écoute
  restaurée déjà reçue compterait deux fois ;
- « Se déconnecter et effacer ses données » efface l'enregistrement entier du
  compte dans `PersonalData.store` ; les écoutes en attente doivent rester
  (D8 bis d'Android : ce sont des écoutes faites, pas une copie du serveur),
  et repartent au retour du compte. La confirmation de l'effacement le dit.

Ni `Playlists.store` : la base des playlists et de l'historique ne change pas
de schéma pour une file sans relation. Le fichier ne dépend que de
Foundation : le vrai stockage s'éprouve dans le harnais. Une file qui ne se
lit pas (fichier protégé tant que l'appareil n'a pas été déverrouillé, dossier qui ne s'ouvre pas) n'est
jamais réécrite : aucune écoute n'entre tant qu'elle ne s'est pas relue. Un
fichier lu mais illisible est mis de côté, sous un nom à lui
(`PendingScrobbles.unreadable-<horodatage>-<tirage>.json`), et la file repart
vide ; aucune copie mise de côté n'est jamais supprimée ni écrasée, et un
déplacement qui échoue laisse le fichier tel quel, la lecture levant. Une écriture refusée à l'entrée perd l'écoute pour le
serveur, pas la lecture (N5). Une écriture refusée après une réponse laisse la
mémoire en avance : une écoute reçue repartirait au lancement suivant, et le
serveur la reconnaîtrait.

Le plafond de mille vaut tous comptes confondus, comme la table d'Android.

### Les réponses (N8)

Le tableau de N8, avec deux précisions qui tiennent aux règles déjà posées
pour la file d'écritures (`docs/donnees-personnelles-ios.md`, D20) :

- **un `2xx` autre que `204`** n'est pas une remise : le serveur répond `204`,
  et un `200` vient d'un relais qui sert sa page à l'adresse même de la route.
  L'écoute reste, sans essai compté — comme une redirection ;
- **`409`** : seul le code `conflict` abandonne l'écoute. `cursor_expired`,
  qui n'a rien à faire sur cette route, et un code inconnu comptent un essai :
  le projet ne branche jamais sur le statut `409` seul ;
- **`404`**, écart à N8 : Android abandonne l'écoute sur tout `404`. Le
  serveur rend pourtant le même `404` `not_found` pour une piste qu'il ne
  trouve plus (`ApiError::NotFound`) et pour une route `/api/` qu'il ne
  connaît pas (`src/http/webui/mod.rs`) : un serveur sans `/scrobbles` ferait
  perdre toute la file. Décision de l'utilisatrice — dans le doute, l'écoute
  reste —, iOS **vérifie la piste** au catalogue
  (`ScrobbleDestination.trackPresence`, `GET /tracks/{id}`, sous le compte
  de l'écoute, avec les règles de session de `CatalogClient`, sans suivre de
  redirection) :
  - le `404` `not_found` du catalogue : la piste a disparu, l'écoute sort et
    la tournée continue ;
  - un `200` qui se lit en piste : c'est la route qui manque. L'écoute reste,
    sans essai compté, la tournée s'arrête, et une **échéance** est posée
    pour le compte, celle du délai en cours (30 s doublées jusqu'à 30 min,
    `quietUntil`), mesurée sur une horloge monotone (`ContinuousClock`,
    celle de `Task.sleep`), jamais à l'heure murale, qui peut être réglée
    en avant ou en arrière. Jusqu'à elle, les réveils de N12 ne relancent rien — ni
    l'écoute notée, ni le premier plan, ni le retour du réseau — : sinon
    chaque écoute notée, toutes les quelques minutes, vaudrait un envoi et une
    vérification à un serveur qui ne connaît pas la route. Les écoutes entrent
    en file comme d'habitude. La fin de l'attente relance une tournée ; deux
    événements lèvent l'échéance avant : l'ouverture d'un compte
    (`update(account:)` — une reconnexion peut viser un serveur mis à jour) et
    le lancement de l'application, l'échéance ne vivant qu'en mémoire.
    Chaque tournée la consomme en partant, et seule une route encore absente
    la repose : aucune ne survit à la tournée qui la suit ;
  - un refus (`401`, `403`) ou une connexion passée à un autre compte :
    l'écoute attend un réveil, comme après un refus de l'envoi ;
  - tout le reste — réseau absent, `429`, `5xx`, `404` sans code,
    redirection, page qui n'est pas une piste, session indisponible — garde
    l'écoute par précaution, sans essai compté.

  Un `404` sans le code `not_found` sur l'envoi lui-même (un relais, un corps
  vide) ne lance aucune vérification : l'écoute reste, sans essai compté,
  comme une redirection. Un code propre au serveur pour une piste inconnue
  (`track_not_found`) rendrait la vérification inutile ;
- **`403`**, écart à N8 : Android renouvelle le jeton puis réessaie, sur un
  `401` comme sur un `403`. iOS ne renouvelle que sur un `401`, la règle de
  `CatalogClient` pour toute requête : un `403` refuse le droit du compte, pas
  le jeton, et un jeton neuf du même compte n'y change rien. L'écoute reste,
  sans essai compté — l'issue d'Android —, et attend un réveil.

Une redirection n'est jamais suivie : `CatalogClient` lève
`ServerError.redirected` pour toute méthode autre que `GET`, ou quand la
réponse vient d'une autre adresse. Un renouvellement de session qui échoue
sans refus lève `SessionUnavailable` : l'écoute n'est pas partie. Un `401`
renouvelle et rejoue une fois avec le même identifiant d'opération ; refusé
encore, ou un `403`, l'écoute attend un réveil, sans minuterie.

### Le rythme et les réveils (N10 à N13)

Les attentes de N11, sur la même boucle que `PersonalDataStore` : une tournée
à la fois, les réveils reçus pendant l'une en relancent une autre à sa fin.
Les réveils (N12) :

- une écoute notée, l'ouverture d'une session (`RootView` passe le compte,
  `update(account:)`), le lancement (la même ouverture, au premier affichage) ;
- **le retour au premier plan** (`RootView`, `scenePhase == .active`) : iOS
  suspend l'application hors lecture, et l'attente d'un échec ne court pas
  pendant la suspension ;
- le retour du réseau, par `NWPathMonitor` (`NetworkReturnMonitor`), pendant
  l'attente qui suit un échec ou pendant la requête qui échoue. Un retour,
  c'est un chemin `.satisfied` après un chemin qui ne l'était pas, ou dont
  les interfaces possibles ont changé (`NetworkReturnRule`) : celles que ses
  connexions peuvent emprunter (`usesInterfaceType`), pas la première
  disponible, qui peut rester le Wi-Fi pendant que le chemin passe au réseau
  mobile. Ce n'est pas l'interface qui porte le trafic : `usesInterfaceType`
  peut en nommer plusieurs, ou celles d'un tunnel, et une bascule qui laisse
  le même ensemble ne réveille rien — l'attente de 30 min au plus reste alors
  le filet. Le premier chemin livré n'est pas un retour. Un réseau que le système interdit à l'application n'est pas
  `.satisfied`. Le suivi s'ouvre au premier envoi d'une tournée et se ferme
  quand la file du compte est vide ou la session bloquée. C'est un réveil,
  jamais la preuve que le serveur répond.

Après une route `/scrobbles` absente (« Les réponses »), ces réveils
attendent l'échéance du délai en cours ; seuls l'ouverture d'un compte et le
lancement la lèvent avant.

Après un refus de la session, Android reprend aussi au premier jeton
différent du jeton refusé. iOS ne voit pas le jeton (`RootView` ne suit que
le compte) : la tournée attend une écoute notée, un autre compte, le
lancement ou le retour au premier plan — la règle de la file d'écritures.

### Le signal « en cours d'écoute » (N14 à N18, N17 remplacée)

Depuis waveflow-server#511 (`549ab28`, `f0a10a8`), une écoute n'efface plus
l'état en cours, et cet état expire seul à sa réception, plus la durée du
morceau, plus 60 s (`now_playing.expires_at`). Décision de l'utilisateur,
**N17 est remplacée** : iOS envoie `submission: false`

- au **début réel du son** d'une piste du serveur : quand `AVPlayer` passe à
  `.playing`, pas au chargement ni pendant que le ticket est en route ;
- à **chaque vraie reprise après une pause** — celle qu'on demande (bouton,
  écran verrouillé, fin de file) ou celle qu'impose le système (interruption
  audio, sortie perdue). Un tampon qui se vide en pleine lecture, un saut en
  avant, ou le rechargement d'un ticket renouvelé ne sont pas des pauses : le
  son qui revient ne renvoie rien ;
- après **chaque retour en arrière** dans le même morceau (décision de
  l'utilisateur) — saut de la barre ou de l'écran verrouillé, « précédent »
  qui rembobine : tous les chemins de `seek(to:)` dont la cible est avant la
  position courante. L'état posé au début expire à sa réception plus la durée
  du morceau : un morceau de 4 min ramené au début à 3:50 disparaîtrait vers
  1:10 de sa réécoute. En lecture le signal part aussitôt — au début réel
  du son du nouvel item quand un ticket neuf recharge le morceau, dont le
  renouvellement fait taire l'ancien ; en pause, à la reprise, une seule fois. Un saut en avant ne renvoie rien : il raccourcit ce
  qui reste à jouer. Android a le même trou (il ne renvoie qu'au début et à la
  reprise), que ce portage ferme.

Une pause n'envoie rien. Une répétition du morceau est une nouvelle
occurrence, et un nouveau signal ; un morceau suivant aussi. Toujours sans
file, sans renvoi, sans second essai, sans identifiant d'opération et sans
`played_at` (N14, N16) : un `401` n'est ni renouvelé ni rejoué
(`OutgoingRequest.replaysAfterRefusal`). Le compte est celui de la file,
comparé à la session avant tout renouvellement du jeton (N15) ; une file
orpheline n'envoie aucun signal, même revenue à son compte — la session est
alors la sienne, et seul le lecteur sait qu'elle l'a quitté. Quand la file
devient orpheline, le lecteur retire aussi le signal qui attendait encore la
fin du précédent : il serait parti sous le compte quitté, revenu entre-temps.
Un seul signal en vol (N18) : un morceau qui
commence annule celui du précédent, et le sien attend que tous ceux encore en
vol aient fini. Un renouvellement de jeton que le signal a lancé va à son
terme : `ServerConnection` le mène dans sa propre tâche.

## Ce qui n'est pas éprouvé

- Un tampon vide de plus de 60 s en pleine lecture n'est pas traité :
  l'état en cours peut expirer avant la fin du morceau, et le son qui revient
  ne le renvoie pas. Android a le même trou.

- Le vrai `NWPathMonitor` : la règle du retour est éprouvée dans le harnais
  sur des ensembles d'interfaces construits, la lecture de
  `usesInterfaceType` jamais vue sur un vrai changement de réseau ; les tests du store passent par un faux
  suivi.
- La mort réelle du processus entre la notation et l'écriture du fichier, une
  vraie restauration de sauvegarde, et un vrai serveur.
- Un signal annulé dont la requête était déjà arrivée au serveur peut y être
  traité après le suivant (comme sur Android).
- Les pauses imposées par le système (interruption, casque débranché) ne sont
  éprouvées que par `NowPlayingCue`, pas sur un appareil.
- L'envoi en arrière-plan écran verrouillé : la lecture garde l'application
  en vie, et l'envoi avec elle ; hors lecture, rien ne part avant le retour au
  premier plan.
