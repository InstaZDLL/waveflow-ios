# Les données personnelles du serveur, côté iOS

La spec qui fait foi est celle d'Android :
[`docs/donnees-personnelles.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/donnees-personnelles.md),
règles D1 à D30. Ce document ne dit que ce qu'iOS en adapte, et pourquoi. Une
règle qui n'y figure pas s'applique telle quelle.

Ce lot (H1) est le socle, sans écran : le client des routes de RFC-003, la
projection par compte, la relève, la file d'écritures et l'effacement d'un
compte. Les cœurs, les étoiles, la pastille « Favoris » et la lecture de
`starred_at` / `user_rating` dans le catalogue sont venus avec H2 ;
l'historique du serveur, les signets au lecteur et « Depuis le début », avec
H3 (voir « L'historique et les signets »).

## Les pièces

| Pièce | Fichier | Rôle |
|---|---|---|
| Types du domaine | `Model/PersonalData.swift` | ce que montrent les écrans (`PersonalDataView`, `PersonalDataState`) |
| Contrat du serveur | `Model/PersonalDataSource.swift` | instantané, journal, accusé, écriture |
| Écritures et file | `Model/PersonalWrites.swift` | `PersonalWrite`, `WriteQueue` (D14 à D21) |
| Projection | `Model/PersonalProjection.swift` | instantané, lecture du journal, superposition de la file (D2 à D9, D16) |
| Relève, file, effacement | `Data/PersonalDataStore.swift` | les trois boucles, sur le main actor |
| Stockage | `Data/PersonalDataRepository.swift`, `Data/SwiftDataPersonalDataRepository.swift` | un enregistrement par compte, et un par playlist pour ses titres |
| Client | `Server/SyncClient.swift`, `Server/SyncPayload.swift` | les routes, par `CatalogClient` |
| Faux serveur | `Data/InMemoryPersonalDataSource.swift` | tests, aperçus, galerie |
| Fermetures pour effacer | `Server/SessionRecord.swift` | la session et les comptes à effacer, d'un bloc dans le trousseau (D8 ter) |

Tout ce qui décide (projection, file, store) ne dépend que de Foundation et
s'éprouve dans le harnais Linux. SwiftData ne fait que ranger.

## Ce qu'iOS adapte

### Un enregistrement par compte, et le main actor au lieu d'un verrou (D1, D2, D3, D6, D8 bis, D16)

Android tient une table par sorte et ouvre ses transactions à la main, sous
un verrou partagé avec l'effacement. iOS garde **un enregistrement par
compte** (`PersonalAccountRecord`, clé `CatalogAccount.storageKey` : l'origine
du serveur, « # », le nom d'utilisateur), qui porte en un bloc le curseur, la
projection et la file d'écritures. Une seule sauvegarde est la transaction :
l'instantané qui remplace tout (D2), la page écrite avec son curseur (D3), les
écritures remises retirées avec la dernière page (D16), l'effacement (D8 bis).

`PersonalDataStore` et son dépôt vivent sur le **main actor**, et le dépôt est
synchrone : vérifier l'époque d'un compte puis écrire sa page se fait sans
suspension entre les deux. C'est ce que le verrou d'Android garantissait. Seules
les requêtes suspendent, et tout ce qui suit une requête relit le stockage.

### Une session changée pendant une relève la jette (D6)

Android range la réponse sous le compte du jeton qui l'a obtenue, même si la
session a changé entre-temps. iOS passe par `CatalogClient`, dont la règle est
plus stricte : une requête dont le serveur ou le compte change pendant qu'elle
court devient une `CancellationError`, quelle qu'en soit l'issue. La relève
s'arrête donc sans rien écrire, et la suivante de ce compte repart de son
curseur : rien ne se perd, une relève est refaite.

### 401 renouvelé, 403 non (D12, D20)

`CatalogClient` renouvelle la session et rejoue **une** fois sur un `401`
seulement ; un `403` remonte tel quel. Pour la file, un `401` refusé deux fois
et un `403` ont le même effet qu'un refus chez Android : l'écriture reste,
sans essai compté, et la tournée s'arrête jusqu'à ce que la session change
(`update(account:)`), qu'une écriture soit notée ou que l'application revienne
au premier plan. Un jeton renouvelé par un autre appel, sur le même compte, ne
relance pas la file comme sur Android : `RootView` ne voit pas le jeton. Le
catalogue, les pochettes et le flux suivent déjà cette règle ; la changer pour
la seule file aurait fait deux politiques de session.

Un renouvellement qui échoue **sans refus** — `auth/refresh` en `404`, en
`500`, redirigé (jamais suivi), injoignable, ou répondu en `200` à son adresse
même par une page qui n'est pas du JSON — lève `SessionUnavailable`, jamais
l'erreur brute : la requête n'est pas partie, et le `404` de `auth/refresh`
n'est pas celui de la route. La file la classe comme une panne passagère :
l'écriture reste, sans essai compté (D17, D20).
Les écritures et les écoutes le demandent
(`OutgoingRequest.separatesSessionFailures`), comme la fiche d'un favori, la
vérification d'une piste écoutée et les paroles : les autres lectures du
catalogue, le ticket de flux et la relève reçoivent l'échec tel quel, comme le
dit `CatalogSource`.

### Une redirection n'est jamais une écriture remise (D20)

`URLSession` suit les redirections sans le dire : un `307` renverrait le corps
d'une écriture et son identifiant d'opération à l'adresse désignée, un autre
hôte peut-être, et la page d'arrivée répondrait à la place de l'API. Pour toute
méthode autre que `GET`, `CatalogClient` refuse donc de suivre (un délégué de
tâche) et lève `ServerError.redirected` sur le `3xx` — ou sur une réponse venue
d'une autre adresse, si une redirection avait été suivie malgré tout —,
**avant** de lire le statut : le `404` ou le `401` d'une page d'arrivée ferait
sinon abandonner l'écriture ou renouveler une session que personne n'a
refusée. La file traite ce cas comme un `3xx` d'Android : l'écriture reste,
sans essai compté. Les lectures, elles, suivent toujours, celles de la
synchronisation comprises : qui peut rediriger une lecture peut aussi y répondre
à la même adresse, et refuser de suivre n'établirait pas d'où vient
l'instantané — c'est TLS qui l'établit.

`AuthClient` refuse de la même façon (`RedirectRefusal`) : un renouvellement de
session redirigé lève `ServerError.redirected`, que l'écriture reçoit en
`SessionUnavailable`. La session reste, l'écriture aussi, sans essai compté.

Pour la même raison, **seul le `204` vaut remise** : le serveur le rend à
chaque écriture et à l'accusé, rejeu compris. Un autre `2xx` — la page de
connexion qu'un relais sert à l'adresse même de l'écriture, sans la
transmettre — lève `ServerError.unexpected`, et l'écriture reste, sans essai
compté.

« Une autre adresse » se lit à l'écriture près (`URL.isSameEndpoint`) : schéma
et hôte sans casse, port par défaut implicite ; chemin et requête tels
qu'encodés, car décoder ferait d'un `%2F` un `/`. Le
système peut rendre `https://hôte` pour une origine saisie avec `:443`, et une
comparaison brute garderait chaque écriture en file pour toujours. Un hôte en
punycode face au même en Unicode n'est pas rapproché.

La règle vaut pour **tout** `POST`, donc aussi pour le ticket de flux du
lecteur (`POST /tracks/{id}/stream-ticket`) : un relais qui le redirige
fait échouer la lecture du morceau, au lieu de laisser l'adresse désignée
répondre à la place du serveur. Suivie, la demande lui serait arrivée sans le
jeton d'accès : `URLSession` retire `Authorization` de la requête redirigée,
même vers la même origine (mesuré sous iOS 26.5 et 27.2, contre des serveurs
HTTP locaux).

### Pas de suivi du réseau (D19)

Android relance une tournée au retour du réseau pendant l'attente qui suit un
échec. iOS ne suit pas le réseau (pas de `NWPathMonitor`) : une tournée part
quand une écriture est notée, à l'ouverture d'une session, au premier plan, et
à la fin de l'attente de 30 s à 30 min. Le retour au premier plan relance aussi
la relève et la file, ce qui couvre l'usage courant (couper le mode avion, puis
revenir dans l'application).

### Le plafond de la file est par compte (D21)

Android plafonne la file à 1 000 écritures en tout ; iOS, à 1 000 **par
compte**, puisque chaque compte a son enregistrement. Un compte n'évince pas
les écritures d'un autre.

Comme Android (`retirerAuDelaDe`), la plus ancienne sort, **sauf une écriture
essayée et pas encore remise** : le serveur a pu l'appliquer, et elle est
peut-être en cours d'envoi. Elle ne sort que par sa réponse, ses dix essais
ou l'effacement du compte. La tournée s'arrête à la tête sur tout échec qui la
garde : il n'y en a qu'une par compte, et la file ne dépasse le plafond que
d'elle. Une écriture remise et pas encore ramenée par la relève sort, elle,
comme les autres : le serveur l'a, la relève suivante la ramène.

### La base hors des sauvegardes, au lieu de la purge d'une file restaurée (D21 bis, D30)

Android garde ses tables dans `waveflow.db`, qui suit la sauvegarde, et purge
à l'ouverture la file d'une installation sans sa marque. iOS range les données
personnelles dans **leur propre base**, `Application Support/PersonalData/PersonalData.store`
— jamais dans `Playlists.store`, qui tient les playlists et l'historique
local —, et pose `isExcludedFromBackup` sur le **dossier** avant le premier
fichier. Une sauvegarde qui respecte l'exclusion n'emporte ni la projection
ni la file : une restauration repart d'un instantané (D2), et rien de restauré
ne part ni ne s'affiche. L'effet de D21 bis, sans purge à l'ouverture — mais
l'exclusion est une consigne au système, pas un contrôle de l'application :
une sauvegarde ou un transfert qui ne la respecterait pas ramènerait la file,
qui partirait (voir « Ce qui n'est pas éprouvé »). Une marque d'installation
non restaurable, comme celle d'Android, fermerait ce cas ; ce lot ne la pose
pas.

Le trousseau, lui, suit les sauvegardes chiffrées (`SessionStorage` est en
`AfterFirstUnlock`, pas `ThisDeviceOnly`) : la session revient, la file non.
Les fermetures pour effacer reviennent avec la session, sans rien trouver à
effacer (voir « L'effacement inachevé (D8 ter) »).

Si l'exclusion ne se pose pas, la **file se ferme** : toute écriture est
refusée (`canKeepWrites()`), et l'exclusion est retentée à l'écriture
suivante. La projection, elle, reste lisible, et la relève y écrit encore :
D21 bis ne vise que la file. Une projection restaurée n'est qu'une copie qui
reprend à son curseur, ou d'un instantané si le journal ne remonte plus
jusque-là (D5).

Une base qui ne s'ouvre pas est **écartée**, comme celle des playlists, puis
recréée : ses fichiers, journal `-wal` compris, vont dans
`PersonalData/Damaged-<horodatage>-<tirage>/`, tous ou aucun — la base privée
de son journal perdrait ce qui n'y est pas encore reporté. Un fichier qui ne
bouge pas fait remettre les autres en place, à rebours, la base en dernier, et
le lancement continue en mémoire. Si c'est la base qui ne revient pas, son
journal reste seul dans le dossier : l'ouverture suivante écarte toute annexe
sans sa base avant de créer une base neuve, que SQLite ouvrirait sinon sur le
journal d'une autre. La projection se reconstruit à
la relève suivante ; la file d'écritures, elle, n'est pas relue — l'application
ne sait pas si l'échec était passager (un disque plein) —, mais rien n'est
détruit.

Dans une base qui s'ouvre, un enregistrement dont la **projection** ne se
décode plus (un format changé) n'est qu'une copie : elle est jetée avec son
curseur, et la relève suivante reprend un instantané (D2). La file est lue à
part et gardée ; illisible elle aussi, le compte se dit illisible jusqu'à son
effacement, plutôt que de perdre ses écritures sans le dire. Si la base recréée ne s'ouvre pas non plus, le lancement continue sur
un dépôt en mémoire qui **refuse toute écriture** : l'utilisateur la croirait
en file, et elle se perdrait avec le processus (D14). Il refuse aussi
d'effacer un compte : la base restée sur le disque, qui se rouvrira peut-être
au lancement suivant, garderait ses données et sa file. La relève y écrit pour
l'affichage, mais **n'accuse rien** : l'accusé dit au serveur ce que
l'appareil a écrit pour de bon (D13), et cette base se perd avec le processus.

Pas de migration (D30) : la base était neuve. Les titres des playlists y ont
ajouté une table depuis, que SwiftData crée à l'ouverture
([`playlists-du-serveur-ios.md`](playlists-du-serveur-ios.md)).

### Pas d'appareil sur les écritures (D22)

Comme Android : `X-WaveFlow-Device-Id` n'est jamais envoyé avec une écriture.
Un appareil révoqué ferait répondre `422` à toutes les écritures, pour
toujours. L'accusé de réception (`PUT /sync/ack`), lui, porte l'appareil de la
session qui l'envoie, que le serveur exige.

### La session relue au lancement (D10)

La relève part « au démarrage, une fois la session relue ». Avant ce lot,
`ServerConnection.restore()` n'était appelé que par l'écran du serveur et par
les réglages ; `WaveFlowApp` l'appelle désormais à sa construction. `restore()`
ne fait rien si une session est déjà là, et un trousseau illisible au
lancement laisse les écrans la relire comme avant
(`ServerConnectionTests.laterRestoreReadsAStorageUnreadableAtLaunch`). Effet de
bord : connecté, même en mode local, `CatalogStore` apprend le compte à chaque
lancement et charge ses premières pages d'albums et d'artistes (deux
requêtes), là où il ne le faisait qu'à la première ouverture des réglages ou
de l'écran du serveur. C'est le comportement d'Android : son
`CatalogViewModel`, créé à la racine de l'application, charge ses premières
pages dès que la session restaurée est émise. Pas vu à l'écran.

### L'effacement et l'époque (D8 bis)

Les règles sont celles d'Android ; seule la forme change. `eraseData(of:openings:)`
prend le compte et le nombre de ses ouvertures noté à la demande
(`openings(of:)`), et rend `erased`, `abandoned` (le compte est ouvert, ou
s'est rouvert depuis) ou `failed`. L'époque avance avant l'effacement, même
s'il échoue. L'écran de la déconnexion qui s'en sert est celui de H2.

Écart avec Android : une relève dont le compte est effacé en route n'accuse
pas non plus les pages qu'elle avait écrites avant (D13 accuse le dernier
curseur écrit, sans regarder l'époque). L'accusé ne borne que la purge du
journal, et le compte effacé repart d'un instantané : il serait sans effet,
mais il dirait au serveur ce que l'appareil n'a plus. L'époque se relit juste
avant chaque envoi de l'accusé, le rejeu d'après un 401 compris : le compte a
pu être effacé puis rouvert pendant le renouvellement, et `CatalogClient` ne
voit que le titulaire, revenu le même.

`erased` vaut pour la **base active**. Une copie écartée (`Damaged-…`) peut
encore contenir le compte : illisible par l'application, jamais rouverte, hors
des sauvegardes, et elle tient aussi les autres comptes — l'effacer pour un
seul leur ferait perdre leur file. L'écran ne doit pas promettre davantage.

Un défaut connu, comme sur Android :

- **La révocation sans reprise.** Le `POST auth/logout` part après
  l'effacement, sans être attendu ni repris : l'application tuée avant son
  envoi, ou un serveur injoignable, laissent le jeton valide jusqu'à son
  échéance. C'était déjà le cas de la simple déconnexion, et c'est le choix
  d'Android (« le prix d'une déconnexion hors ligne »).

### L'effacement inachevé (D8 ter)

La règle est celle d'Android ; la forme suit le trousseau. Android écrit la
session et ses fermetures pour effacer dans un même fichier (`SessionStore`) ;
iOS les range dans **le seul élément du trousseau** qui gardait déjà la
session (`SessionRecord`, `Server/SessionRecord.swift`) : l'adresse et la
session aux clés d'avant, plus `erasures`, la liste des comptes à effacer. Le
trousseau ne connaît pas de transaction entre deux éléments ; un seul
élément, remplacé d'un bloc par `SecItemUpdate`, en tient lieu. Un
enregistrement d'avant ce lot se relit tel quel, sans fermeture. Plus rien à
garder (ni session ni fermeture), l'élément est retiré, comme avant.

- **La fermeture confirme.** `AccountErasure` appelle
  `signOutLocally(erasingDataOf:)` : la session retirée et son compte ajouté
  aux fermetures forment une seule valeur, donc une seule écriture. Une
  écriture refusée ne confirme rien : la session est tout de même oubliée en
  mémoire et la marque de `SignOutMarker` posée (D8 bis côté iOS), et
  l'effacement se fait sur le moment ; mais si l'application meurt avant lui,
  rien ne le reprend. C'est un trousseau qui refuse d'écrire : il n'y a nulle
  part où confirmer.
- **Toute écriture relit l'enregistrement juste avant** (connexion,
  renouvellement, fermeture, effacement fait) et ne change que sa part : une
  session qui s'écrirait seule effacerait les fermetures, et l'inverse. Tout
  passe par `ServerConnection`, sur le main actor : rien ne s'intercale entre
  la lecture et l'écriture. Un trousseau inaccessible fait échouer
  l'écriture plutôt que d'écrire sans avoir lu : la connexion se dit en
  échec, le renouvellement reste en mémoire (comme un trousseau qui refuse
  d'écrire), la déconnexion pose la marque. Un enregistrement qui ne se
  décode plus repart de rien : il ne se relira jamais, et refuser de
  l'écraser empêcherait toute connexion.
- **Au lancement**, `WaveFlowApp` construit `PersonalDataStore` avant de
  relire la session, et passe son effacement à
  `restore(resumingErasures:)`. Chaque compte en fermeture est effacé avant
  que la session relue soit publiée ; tout se fait sans suspension, sur le
  main actor, ce qui tient lieu du verrou de la session d'Android : aucune
  connexion, déconnexion ni renouvellement ne passe, aucun écran ni
  `RootView` ne voit de session, et le store n'a pas de compte ouvert. Les
  ouvertures valent zéro : rien n'abandonne l'effacement.
- **Un trousseau inaccessible au lancement** (un appareil pas encore
  déverrouillé) ne publie rien, comme avant ; la reprise est gardée, et la
  relecture d'un écran qui suit la fait avant de publier la session — ou, si
  une connexion passe avant toute relecture réussie, l'écriture de la
  session neuve, après avoir retiré le compte qui se reconnecte.
- **Pas de « panne autre » à part.** Android distingue la base qui refuse
  (la reprise s'arrête, les comptes effacés sortent) de toute autre panne
  (tout reste). Sur iOS, une base qui ne s'ouvre pas a deux issues
  (`PersonalDatabase.open`). Écartée dans `Damaged-…` et remplacée par une
  base neuve, la reprise y efface des comptes qu'elle n'a pas, et toutes les
  fermetures sortent : les données restent dans la copie écartée, jamais
  rouverte, comme pour l'effacement sur le moment (D8 bis). Impossible à
  écarter, elle laisse un repli en mémoire qui refuse tout effacement, dès le
  premier : la même règle — arrêt au premier refus — garde alors toutes les
  fermetures, pour une base restée sur le disque qui s'ouvrira peut-être au
  lancement suivant. Un compte
  abandonné (ouvert, ou rouvert) garde sa fermeture et la reprise continue ;
  au lancement, le cas ne se produit pas.
- **Un effacement fait sur le moment** (`.erased`) retire son compte par
  `erasureDone(of:)`. Abandonné, il n'y touche pas : le compte s'est rouvert,
  la reconnexion l'a déjà retiré, et une nouvelle fermeture du même compte
  reste à reprendre. Refusé, la fermeture attend « Réessayer » ou le
  lancement suivant. Une écriture refusée laisse la fermeture : le lancement
  suivant efface encore, sans rien trouver.
- **Une reconnexion au compte** l'enlève des fermetures dans l'écriture de la
  session ouverte ; la comparaison se fait sur la clé des données (D1), port
  par défaut compris.

**Sauvegarde.** Android exclut le fichier de la session de la sauvegarde et
du transfert d'appareil (`data_extraction_rules.xml`), fermetures comprises.
iOS n'a pas d'équivalent pour un élément du trousseau : `ThisDeviceOnly`
empêche seulement d'aller vers un autre appareil (une sauvegarde chiffrée
restaurée sur le même le ramène), et le choisir ferait perdre la session à
la migration d'appareil, que `KeychainSessionStorage` garde exprès. Sortir
les fermetures de l'élément casserait l'écriture commune, qui est le cœur de
la règle. Elles suivent donc la session ; ce qu'elles visent, non : la base
des données personnelles est hors des sauvegardes, et une restauration
repart sans elle. Au premier lancement restauré, la reprise efface un compte
que la base ne contient pas, et la fermeture sort. Une fermeture restaurée ne
peut viser une session restaurée : la reconnexion du compte l'aurait retirée
dans la même écriture. Si un transfert d'appareil emportait aussi la base
(non éprouvé, voir plus bas), la fermeture effacerait ce que l'utilisateur
avait confirmé d'effacer, quand Android le garde.

### L'historique et les signets (D28, D29)

**L'historique ne s'écrit pas par la synchronisation.** Les écoutes d'un
morceau du serveur partent par `POST /scrobbles`, une file à part
(`docs/ecoutes-vers-le-serveur-ios.md`) ; la section « Écouté récemment sur
le serveur », en bas de la pastille Favoris, les relit par la relève avec
celles des autres clients. Une ligne par écoute (la
clé est la piste et sa date, une même piste peut revenir), les 50 premières
de la vue (`PersonalRules.historyLimit`), fiches de D27 et 404 masqué
compris. Une ligne se lit **seule**, comme sur Android : l'historique n'est
pas une file.

**« Reprendre »** ouvre la pastille : les signets du compte, sous-titrés
« Reprendre à 1:23:45 ». Une ligne lance la file des pistes de la section
déjà lues, à partir d'elle, et la piste reprend par la règle de D29 : la
section ne fait rien d'autre que lancer.

**La reprise se décide sur la vue du compte ouvert, d'un trait.**
`PlayerBookmarks` lit le signet quand la piste commence (chargement d'un item
ou répétition), dans `PersonalDataStore.bookmark(trackID:under:)`, sur le main
actor, sans suspension : pas d'attente d'une relève. Tant que la vue du compte
n'est pas prête (première relève d'une session neuve), rien ne reprend, et la
piste écrira son signet à la pause comme une autre. Une écriture encore en
file compte : la vue la superpose (D16), donc une piste relancée juste après
sa pause reprend là où elle s'est arrêtée.

**Le saut passe par `seek(to:)`, et il est fait avant l'avis.** Au
chargement, le ticket du morceau est en route : le saut ne touche pas
`AVPlayer`, il pose la position où l'item partira (règles des tickets
inchangées). Le saut est demandé d'un trait avec l'apparition de l'avis, sur
le main actor : « Depuis le début » vient donc toujours après. Il vérifie
encore la lecture (`PlayerBookmarks.isCurrent`), puis demande le retour à
0:00 et efface le signet **dans le même tour du main actor** : la fenêtre
qu'Android décrit — une autre lecture du même titre entre la vérification et
l'effacement — n'existe pas ici. Comme sur Android, « fait » veut dire
demandé.

**Un saut demandé avant que l'item soit prêt n'est ni perdu ni déplacé.**
Android vise la piste par son rang (`seekTo(index, position)`), parce qu'un
saut dans la piste courante avant sa préparation serait ignoré. iOS n'en a
pas besoin, preuves à l'appui :
- pendant la demande du ticket, la cible est gardée dans `resolvedStart`,
  remise à zéro par chaque `resolve` et liée à la piste par son identifiant :
  « suivant » avant l'arrivée du ticket fait partir la suivante du début
  (`RemoteBookmarkTests.aSeekWaitingForItsTicketStaysWithItsTrack`) ;
- à l'arrivée du ticket, le saut part sur un `AVPlayerItem` tout juste créé,
  donc `.unknown` : `AVPlayer` l'applique une fois l'item prêt. C'est mesuré
  au simulateur par `resumeSurvivesAnItemThatIsNotReadyYet` : la fabrique
  d'items du test sert, à la place de l'URL du ticket, un fichier AAC de
  60 s écrit par le test, avec un signet à 40 s ; l'item lu atteint 39 s
  avant que 10 s de lecture depuis le début aient pu l'y mener, et le test
  tombe sans le saut. Un autre item qui le remplace emporte le saut avec
  l'ancien ;
- pendant la préparation, aucun tic ne ramène la position à 0 : sur ce même
  fichier, relevée toutes les 50 ms de l'arrivée du ticket à l'application
  du saut, elle est restée à 40 ; avec un item qui ne se prépare jamais (un
  chargeur de ressources qui garde la demande), elle est restée au point de
  reprise pendant 2 s, et une pause l'a écrit. Une pause, le passage en
  arrière-plan ou « suivant » pendant le chargement écrivent donc le point
  de reprise. Non mesuré sur un vrai flux HTTP, qui livre ses données peu à
  peu : si un tic à 0 y arrivait avant le saut, l'écriture de ce moment
  serait perdue (moins de 30 s : rien n'est écrit), pas fausse.

**La même piste relancée écrit d'abord.** Touchée de nouveau, elle remplace
la file par elle-même : `loadCurrent` écrit la position atteinte avant de
recommencer la lecture, qui relit la vue — l'écriture en file y est déjà
(D16). Elle reprend donc à ce qu'elle vient d'écrire, pas à un signet plus
ancien (`relaunchingTheSameTrackWritesThenResumesFromIt`).

**L'avis n'est pas un snackbar.** iOS n'en a pas : c'est une bande de Sonic
(`BookmarkNoticeBar`, fond `sonicFloating`, filet, action en accent),
posée au-dessus du mini-lecteur de chaque onglet et de l'écran serveur, et
sous la barre du lecteur plein écran. Elle part seule après 10 s, comme le
`SnackbarDuration.Long` d'Android, sauf sous VoiceOver, où elle reste jusqu'à
ce qu'on la ferme (action d'accessibilité « Fermer ») ; son message est
annoncé. Le refus de l'effacement prend sa place (« Le signet n'a pas pu être
effacé. », « Réessayer »), et le réessai ne vaut que pour la lecture reprise.

**Les gestes de l'avis valent sous le compte ouvert, et tant qu'ils ont un
objet.** Trois écarts à Android, qui ne les couvre pas (son réessai garde le
compte de la reprise, sans session) :
- le compte quitté emporte les deux avis (`serverAccountChanged(to:)`) : la
  file orpheline finit son morceau, mais ses avis ne restent pas dans la
  session d'un autre — sous VoiceOver, sans minuterie, ils y resteraient ;
- « Depuis le début » revérifie le compte au toucher : une file orpheline
  continue d'écrire seule (plus bas), mais un geste de l'écran ne met rien
  en file sous un compte fermé ;
- « Réessayer » ne vaut que tant que l'échec est affiché, et une écriture du
  signet que la base prend depuis le retire (la base rétablie, une pause plus
  loin) : sinon le réessai effacerait la nouvelle progression, sans refaire
  le retour au début. L'effacement du terme, quand la base le prend, le
  retire aussi — il n'y a plus de signet à effacer, et une file arrêtée sur
  son dernier morceau ne recommence aucune lecture qui le retirerait
  d'elle-même ; refusé, l'échec reste, et le réessai garde son objet.
Éprouvé par `RemoteBookmarkTests.leavingTheAccountDropsTheResumeNotice`,
`leavingTheAccountDropsTheRemovalFailure`,
`aBookmarkWrittenAfterTheFailureDropsTheRetry`,
`aRemovalAtTheEndDropsTheRetry` et `aRefusedRemovalAtTheEndKeepsTheRetry`.

**Un ticket renouvelé reprend à la destination.** La reprise après
l'échéance du ticket et le réessai d'un item en échec redemandent un ticket
à `intendedPosition` — la cible d'un saut encore en vol, sinon la position —,
la même que garde le signet : l'item remplacé n'a pas toujours fini de
sauter, et le nouveau serait reparti d'avant le saut. Garde non éprouvée :
les items des tests achèvent tout saut sur-le-champ.

**Ce qu'est l'arrêt.** Il n'y a pas de service à arrêter : le signet s'écrit
quand la file est vidée (`clearQueue` : file orpheline, compte quitté,
ticket annulé), quand l'application passe en arrière-plan et à
`willTerminate`. La fin de file, elle, n'écrit pas : la dernière piste est
allée à son terme, écoutée, et son signet s'efface (`trackFinished`) — la
garde de la piste finie empêche ensuite toute réécriture. iOS ne promet pas
`willTerminate` à une application qui joue en arrière-plan, et la fermer
depuis le sélecteur la tue sans un mot : le passage en arrière-plan (écran
verrouillé, sélecteur) écrit donc aussi, et une fermeture forcée ne perd que
ce qui a été écouté depuis — pas d'écriture périodique, qui ferait une
requête par intervalle pendant tout un mix. Une application suspendue puis
tuée par le système ne reçoit rien, mais elle n'est suspendue qu'une fois le
son arrêté (`UIBackgroundModes: audio`) : la pause qui a précédé a écrit. Les pauses que le système impose —
une interruption (appel, alarme) et la sortie audio perdue (écouteurs
débranchés) — écrivent comme une pause demandée : `AVPlayer` s'y arrête de
lui-même, et le lecteur y passe par la pause du bouton.

**Une piste finie n'est pas réécrite.** Au terme d'une piste, son signet
s'efface, puis le chargement de la suivante écrirait la position de la piste
quittée — encore celle du terme, ou une position périmée. `PlayerBookmarks`
retient que la piste est finie, et n'écrit plus pour elle jusqu'à sa relance
(nouvelle lecture, ou reprise de la lecture).

**Une répétition part du début.** La même piste qui revient d'elle-même
après son terme (« Répéter le morceau », ou la file d'une seule piste qui
reboucle) ne relit pas son signet : elle est écoutée. Android relit le signet
une fois l'effacement fait ; si la base l'a refusé, il reprendrait au signet
— iOS part de 0, refus compris. Seule la fin naturelle le décide
(`afterNaturalEnd`) : un lancement explicite, même juste après le terme,
reprend au signet que la base n'a pas effacé, comme sur Android et comme
partout ailleurs dans la file. Le lecteur commence la nouvelle lecture avant
de reprendre la lecture, qui ferait sinon oublier le terme. Éprouvé par
`repeatAfterARefusedRemovalStartsFromTheBeginning` (les deux suites),
`RemoteBookmarkTests.repeatingASingleTrackQueueStartsFromTheBeginning` et
`explicitLaunchAfterTheEndResumesAtTheBookmarkLeft` (les deux suites).

**Une file orpheline écrit encore, sous son compte.** Quand la session
change, la file d'un compte quitté finit son morceau, puis se vide
(`serverAccountChanged(to:)`). Ses signets partent sous le compte et l'époque notés quand la
piste a commencé, comme le veut N3 d'Android : D18 les fait attendre le
retour de ce compte, sans jamais les envoyer sous un autre, et D8 bis les
refuse si ce compte a été effacé depuis. Ne rien écrire aurait perdu la
position d'un mix écouté jusqu'au bout de la session ; écrire sous le compte
ouvert l'aurait donnée à un autre. Éprouvé par
`PlayerBookmarksTests.orphanedQueueStillWritesUnderItsOwnAccount` et
`RemoteBookmarkTests.orphanedQueueWritesUnderItsOwnAccount`.

Pas de radio ni d'épisode : iOS n'en joue pas. Un fichier de l'appareil n'a
jamais de signet.

### Ce qui reste à Android ou à plus tard

- **Les fiches (D27)** : H2, avec la lecture du catalogue.
- **Les playlists du serveur** : ce lot les ignorait (D9) ; elles sont gardées
  depuis, avec le rattrapage que cela demandait
  ([`playlists-du-serveur-ios.md`](playlists-du-serveur-ios.md)). Les partages
  et la file du serveur restent ignorés, et le curseur avance sans eux : un
  lot qui les garderait devra faire reprendre un instantané à chaque compte.
  L'avertissement est aussi en tête de `Model/PersonalData.swift`.

## Ce qui n'est pas éprouvé

- **Une vraie restauration de sauvegarde.** Le test
  `SwiftDataPersonalDataRepositoryTests.directoryIsExcludedFromBackup` relit
  `isExcludedFromBackup` sur le dossier, par une URL neuve : l'exclusion est
  bien posée. Qu'iCloud ou une sauvegarde chiffrée par le Finder la respecte,
  et qu'une restauration ramène la session sans la base, ne se teste pas. Un
  transfert direct d'un appareil à l'autre n'est pas couvert non plus : s'il
  emportait la base avec la session, la file restaurée partirait.
- **Un vrai serveur.** Le client est éprouvé contre `StubServer`
  (`SyncClientTests`), la relève et la file contre `InMemoryPersonalDataSource`,
  qui rejoue les règles du serveur lues dans son code (identifiant d'opération
  reconnu avant l'entité, `cursor_expired` sous le plancher du journal,
  validation d'`after` et de `limit`).
- **La redirection d'un vrai relais.** `StubServer` simule une redirection
  vers un autre hôte, signalée puis livrée par son `URLProtocol` : le refus du
  délégué y rend le `3xx`. Le chargement HTTP du système fait de même (mesuré à
  la main sous iOS 26.5 et 27.2, contre des serveurs locaux), mais aucun test
  ne l'éprouve. Sont éprouvés un `302`, un `307` et un `308` pour
  l'authentification, un `307` seul pour une écriture, les écoutes et les
  paroles. Un `301` ou un `303` passe par le même refus sans test, comme toute
  redirection du ticket de flux.
- **Les courses entre fils.** Tout est sur le main actor, sauf les requêtes.
  Sont éprouvés, sur le faux serveur : un effacement pendant une relève
  (`erasureDiscardsARefreshInFlight`), pendant qu'une écriture obtient sa
  session ou pendant sa requête (`erasureDuringASendLeavesTheNewQueueAlone`,
  `erasureDuringTheRequestLeavesTheNewQueueAlone`), et une écriture remplacée
  avant son envoi (`writeReplacedWhileItsSessionIsObtainedDoesNotLeave`). Une
  session changée entre la lecture d'une écriture et son envoi repose sur
  `CatalogClient`, non éprouvée ici.
- **L'effacement inachevé (D8 ter)** est éprouvé par un « redémarrage » : une
  autre `ServerConnection` sur le même faux trousseau, un autre
  `PersonalDataStore` sur la même base (`ServerConnectionTests`,
  `AccountErasureTests`), comme Android. Ni la mort réelle du processus, ni
  le vrai trousseau : l'écriture commune repose sur un seul `SecItemUpdate`,
  dont l'atomicité n'est pas mesurée ici. Le faux trousseau range les mêmes
  octets que le vrai (`SessionRecord.encoded()`), le format s'éprouve donc
  avec lui.
- **Le retour à un binaire d'avant D8 ter** perd les fermetures pour
  effacer, sur le même trousseau. Il relit l'élément comme une simple
  connexion (`StoredConnection`) et ignore `erasures` : il ne les reprend
  pas, et la moindre écriture les retire — le premier renouvellement
  réécrit l'élément sans elles, une déconnexion le supprime (au lancement
  aussi, quand la marque de `SignOutMarker` est posée), et une connexion le
  remplace. Sans session, l'élément ne se décode plus pour lui : il démarre
  déconnecté, et la connexion suivante l'écrase. Réinstaller ensuite une
  version récente ne recrée pas les demandes perdues, et les données des
  comptes visés restent dans la base. Ce n'est pas un chemin d'utilisateur :
  rien n'est distribué (`CURRENT_PROJECT_VERSION` vaut encore 1, aucun build
  TestFlight), et seul un build de développement d'un commit plus ancien,
  installé par-dessus, y mène. D8 ter précède la première distribution :
  aucun binaire distribué n'ignorera les fermetures — ce qui compte, puisqu'un
  binaire distribué ne se corrige pas après coup. Désinstaller avant de revenir n'y change rien : le
  trousseau survit à la désinstallation (voir
  `ServerConnection.forgetStoredConnection`). Ce que l'App Store et
  TestFlight permettent pour revenir à un build plus ancien n'est pas
  vérifié ici.
- **Rien n'est vu à l'écran** pour le socle : il n'en a pas. Les
  sections de H3 et l'avis sont vus dans la galerie Debug, sur le faux
  serveur, pas sur une vraie session.
- **Les signets sur un appareil.** Les seuils et leur suivi s'éprouvent dans
  le harnais (`BookmarkRulesTests`, `PlayerBookmarksTests`), le câblage au
  lecteur sous Xcode (`RemoteBookmarkTests`), avec des items qui ne chargent
  jamais et des notifications postées par le test. Une vraie interruption
  audio, des écouteurs débranchés, `willTerminate` d'un vrai arrêt et le
  saut appliqué par `AVPlayer` dans un vrai flux ne le sont pas — ni, donc,
  la garde qui fait écrire la cible d'un saut encore en vol plutôt que la
  position d'avant (`pendingSeekTarget`) : avec les items des tests, le saut
  s'achève sur-le-champ.
