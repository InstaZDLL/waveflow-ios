# Les playlists du serveur, côté iOS

La spec qui fait foi est celle d'Android :
[`docs/playlists-du-serveur.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/playlists-du-serveur.md),
règles PL1 à PL37. Ce document ne dit que ce qu'iOS en adapte, et pourquoi.
Une règle qui n'y figure pas s'applique telle quelle, une fois son lot fait.
Le socle — projection, relève, file d'écritures — est celui de
[`donnees-personnelles-ios.md`](donnees-personnelles-ios.md).

## Les lots

| Lot | Règles | État |
|---|---|---|
| K1, le socle : playlists et titres gardés, relève, rattrapage | PL3 à PL7, PL28 | fait |
| K2, écouter : liste, page, playlists intelligentes | PL1, PL2, PL17, PL18, et la lecture de PL14 | fait |
| K3, modifier : écritures, superposition, ajout | PL8 à PL16 | fait |
| K4, partager | PL19 à PL21, et le bouton « Partager le lien » de PL14 | fait |
| K5, la file de lecture laissée ailleurs, et sa révision | PL22 à PL27, PL29 à PL37 | fait |

Trois choix du mainteneur, le 1er janvier 2027 :

- **Une pastille « Playlists » dans l'écran du serveur**, à côté d'Albums,
  Artistes et Favoris, et non une section dans la vue Playlists de l'appareil
  (PL1) : sur iOS, la source est un mode, et aucune pile ne mêle les deux. La
  bibliothèque unifiée les rapprochera.
- **La feuille de partage du système** pour « Partager le lien » (PL19), qui
  copie aussi ; Android copie seulement.
- **La file de l'iPhone part au serveur comme sur Android** (PL24).

## Ce qu'iOS adapte dans le socle

### La liste avec le compte, les titres à côté (PL3, PL28)

Android a deux tables pour les playlists et range les fiches de leurs pistes
dans celle de D27. iOS garde un enregistrement par compte, récrit d'un bloc à
chaque cœur touché, et pas de fiches sur disque (`FavoriteCards` est en
mémoire). Les playlists se partagent donc en deux :

- **ce qu'une liste en montre** (`ServerPlaylist` : nom, nombre de titres,
  durée, date) est dans la projection du compte, et suit ses règles ;
- **les titres**, fiches entières et dans l'ordre affiché, sont dans un
  enregistrement par playlist (`PersonalPlaylistRecord`). Une playlist s'ouvre
  donc hors ligne. **L'écouter demande toujours le serveur** : iOS n'écrit
  aucun son sur l'appareil, et chaque morceau attend son ticket (écart à PL3).
  Un titre présent dans deux playlists est rangé deux fois.

Les deux partent dans **une même sauvegarde** (`PlaylistSongsChange`) : ni la
page du journal, ni l'instantané, ni l'effacement d'un compte ne se voient à
moitié. L'effacement retire les enregistrements un à un plutôt que par une
requête par table, pour tenir cette même sauvegarde.

Mesuré sur un Mac M2, en release, pour 10 000 titres en 50 playlists
(12 Mo de réponse) : 70 ms pour lire l'instantané, 30 ms pour encoder les
titres (4 Mo rangés), hors écriture de la base. C'est sur le main actor, une
fois par instantané. Mesure faite à la main, hors du dépôt ; ni une playlist
seule, ni un iPhone n'ont été mesurés.

La base gagne sa seconde table à l'ouverture, par la migration légère de
SwiftData : une base d'avant garde son enregistrement, file d'écritures
comprise (`storeFromBeforePlaylistsKeepsItsQueue`).

### Le rattrapage se lit dans la projection (PL6)

Android efface tous les curseurs dans la migration de sa base. iOS n'a pas de
migration à écrire : une projection d'avant les playlists n'a pas le champ, et
se relit avec `playlists` à `nil`. La relève ignore alors son curseur et prend
un instantané ; les favoris, les notes et la file restent jusqu'à lui. Un
instantané pose toujours la liste, vide s'il le faut : le rattrapage ne se
fait qu'une fois, et un échec le laisse à faire.

`nil` sert aussi l'affichage : « pas encore lues » n'est pas « aucune ».

### Une absence doit venir du serveur (PL5)

À la relecture d'une playlist changée, un `404` la retire de l'appareil, et le
journal ne la ramènera pas. Android prend tout `404` ; iOS n'accepte que celui
qui porte le code `not_found`, et sépare celui d'`auth/refresh`
(`SessionUnavailable`). Un relais qui répond `404` à tout fait échouer la
relève, au lieu de vider la liste. Une réponse qui décrit une autre playlist
que celle demandée fait de même, et une redirection, que la relecture ne suit
pas : le serveur dit aussi `not_found` d'un chemin qu'il ne connaît pas.

Une playlist changée puis supprimée dans la même page n'est pas redemandée :
le serveur ne réemploie pas ses identifiants.

## Ce qu'une playlist gardée peut avoir de périmé

Elle vaut ce que le serveur montrait à sa dernière lecture, et le journal ne
dit pas tout :

- **Un fichier disparu ou revenu** n'y fait aucun événement `playlist` : le
  serveur ne montre plus la piste, l'iPhone la garde, et les positions des
  suivantes sont décalées. Un déplacement ou un retrait y est alors refusé,
  et le refus fait relire la playlist (plus bas).
- **Des tags corrigés au serveur** ne changent pas les titres rangés. Android
  lit ses fiches dans une table que le catalogue rafraîchit ; iOS les copie
  dans chaque playlist.
- **`coverVersion` à `nil`** peut venir d'un serveur d'avant la 2.6, mis à jour
  depuis : ce n'est pas « sans pochette ». Aucun écran ne s'en sert encore.

Tous se corrigent au changement suivant de la playlist, ou au prochain
instantané.

## Ce qu'iOS adapte pour écouter

- **La pastille « Playlists »** est entre Artistes et Favoris. Son ouverture
  relance la relève, comme celle des favoris, et relit les intelligentes.
- **La pochette d'une ligne** est celle du premier titre, comme sur Android,
  qui la prend dans ses fiches. iOS devrait décoder tous les titres pour une
  vignette : l'empreinte est donc gardée avec la playlist (`artworkHash`). Une
  projection écrite par K1 ne l'a pas ; ses playlists ne sont pas relues, et
  la relève reprend un instantané, comme pour PL6. Les favoris, les notes et
  la file d'écritures restent.
- **« Pas encore lues » se dit.** Un compte dont la première relève échoue
  n'a pas de playlists, sans qu'on sache s'il en a : la pastille dit qu'elles
  n'ont pas pu être lues, avec « Réessayer ». « Aucune playlist sur ce compte »
  attend aussi la réponse des intelligentes, qui paraîtraient sinon juste
  après. Leur échec reste muet, comme sur Android, sauf quand le compte n'a
  aucune autre playlist à montrer : il se dit alors de la même façon, et
  « Réessayer » relit les deux.
- **Des titres gardés qui ne se lisent plus** se disent sur la page. Le journal
  ne les ramènerait pas tant que la playlist ne change pas : « Réessayer »
  (`PersonalDataStore.rereadPlaylists`) fait reprendre un instantané, et reste
  dû si la relève échoue, tant que l'app n'est pas fermée.
- **Une intelligente disparue** ne se dit telle que sur un `404` portant
  `not_found`, comme à la relève ; Android prend tout `404`.

## Ce qu'iOS adapte pour modifier

- **Une écriture porte la fiche du titre**, et non son seul identifiant :
  iOS ne range pas de fiches (D27), et un titre ajouté hors ligne se montre
  quand même. Le « Titre indisponible » de PL13 n'a donc pas lieu d'être.
- **Un geste refusé fait relire la playlist** (PL11). Android réveille la
  relève, qui ne relit que ce que le journal dit changé ; or un fichier
  disparu du serveur n'y fait aucun événement, et le même geste serait refusé
  sans fin. Toute écriture de playlist abandonnée (`404`, `409` d'un geste
  gardé, `422`, dixième essai) rend donc la playlist **due** : la relève
  suivante la demande, journal ou pas. C'est rangé avec le curseur
  (`duePlaylists`), et l'app relancée s'en souvient.
- **Une relecture ambiguë est laissée.** Un geste parti dont la réponse n'est
  pas arrivée, avant ou pendant la relecture de sa playlist, peut être déjà
  dans ce que rend le serveur : rejoué par-dessus, un titre ajouté paraîtrait
  deux fois, et en retirer un des deux retirerait le seul. Les titres rangés
  restent donc, avec les gestes par-dessus, et la playlist reste due jusqu'à
  la relève qui suit la réponse. Les gestes restent permis, hors ligne
  compris. En contrepartie, ce qu'un autre appareil a changé à cette playlist
  attend aussi. PL13 ne parle que des écritures remises.
- **Une création remise garde l'identifiant rendu** : ramenée par une page du
  journal, la playlist ne se montre plus aussi « En attente », même si la page
  suivante échoue.
- **Rien ne part sur un autre titre que celui de l'écran.** La liste peut
  changer pendant qu'une confirmation est ouverte : le store compare la piste
  à la place dite avant d'écrire, et l'écran dit que la playlist vient de
  changer. Avec des doublons, la limite de PL10 reste : la piste est la bonne,
  pas forcément l'occurrence.
- **La remise se lit dans la réponse.** Ces routes rendent la playlist (`201`
  à la création, `200` ensuite), et non le `204` des favoris. Un `2xx` qui ne
  décrit pas la playlist visée, comme la page d'un relais, laisse l'écriture en
  file (`WriteAnswer`).
- **Le glisser natif, sous « Modifier »** (écart à PL14, qui s'en passe). La
  raison d'Android ne vaut pas ici : sa poignée suit un titre par son
  identifiant, `onMove` donne des positions. Une ligne lâchée fait un seul
  déplacement. « Monter » et « Descendre » restent dans le menu d'un titre, que
  VoiceOver ouvre ; un balayage offre « Retirer », qui demande la même
  confirmation.
- **Les confirmations sont des alertes** : iOS 26 accroche un
  `confirmationDialog` à la vue qui le porte, et sa bulle désignait la
  pochette plutôt que le titre visé.
- **Un nom trop long se dit** (200 caractères au plus, comptés comme le
  serveur), au lieu d'être refusé à chaque essai.

## Ce qu'iOS adapte pour partager

- **Le lien s'ouvre dans la feuille de partage** (PL19), sous le nom de ce
  qu'il partage, titre seul compris ; la description envoyée au serveur, elle,
  reste celle d'Android. « Copier » y est toujours.
- **Un seul partage à la fois**, et un second appui sur le même avant que sa
  feuille paraisse n'en crée pas un autre. Un autre partage remplace le premier : le
  lien du premier, s'il est né au serveur, n'est donné à personne.
- **Une playlist intelligente ne se partage pas en entier**, comme sur Android,
  dont la page n'a que Lire et Aléatoire (PL17). Chacun de ses titres se partage
  depuis son menu.
- **Quitter l'écran du serveur abandonne la demande**, comme changer de compte
  (PL21) : la feuille s'ouvrirait sinon sur la bibliothèque de l'appareil, ou
  d'elle-même au retour.
- **« Réessayer » renvoie la même demande**, et ne s'offre donc pas quand le
  serveur la refuserait encore : titre disparu, refus, identifiant d'opération
  déjà pris (`409 conflict`), session expirée, pas d'adresse publique.
- **La feuille est présentée par UIKit**, pas logée dans une `.sheet`, où sa
  première ouverture tombait du haut de l'écran. iOS la prépare avant de la
  montrer, des secondes au premier partage : un lien oublié ou remplacé
  entre-temps ferme la sienne dès qu'elle paraît.
- **Un titre disparu se dit** (`404` portant `not_found`) ; le `404` d'un
  relais reste un échec ordinaire.

## Ce qu'iOS adapte pour la file de lecture

- **Rien n'efface la file au serveur.** Le vidage de PL25 et PL30 vient, sur
  Android, des titres retirés un à un de la file. iOS n'a pas ce geste : la
  file ne s'y vide que quand son compte est quitté (session fermée, autre
  compte). Envoyer ce vidage effacerait, à la reconnexion, ce que les autres
  appareils ont à reprendre. Le jour où un geste videra la file, PL25 et PL30
  seront à porter avec lui.
- **Rien ne repart si rien n'a bougé.** L'arrêt du service d'Android est ici le
  passage en arrière-plan et la fin de l'application. Le premier est fréquent :
  une app en pause depuis le matin, rouverte puis quittée, remettrait sa vieille
  file à la place de celle jouée ailleurs entre-temps. La révision ne l'évite
  qu'une fois, puisqu'un `412` la fait oublier (PL33). La pause et la sortie
  n'envoient donc que ce qui a changé depuis le dernier envoi — le lecteur
  avance encore d'une fraction de seconde après la pause, et moins d'une seconde
  ne compte pas ; une piste qui commence part toujours.
- **La file proposée se relit aussi au retour de l'arrière-plan**, pastille
  ouverte, et pas au retour d'une page de playlist, où Android la relit : la
  ligne y disparaîtrait un instant à chaque fois.
- **Une file remise quitte la file d'écritures aussitôt**, dans la sauvegarde
  qui avance la révision (PL32). Android la garde « remise » jusqu'à la relève
  que la remise réveille ; rien ne la ramènerait à l'affichage, et il en part une
  à chaque morceau : iOS ne réveille pas de relève pour elle.
- **La révision vit dans l'enregistrement du compte**, avec la file
  d'écritures, et non dans une table à part (PL36, PL37) : c'est la même
  sauvegarde, et l'effacement du compte l'emporte.
- **Une file reprise à son signet part à la position du signet**, celle où la
  piste commence vraiment.
- **Au bout de la file, le dernier titre part à 0:00**, comme l'écran le
  montre ; il se reprendrait sinon à sa dernière seconde.
- **Le nom de l'appareil est « iPhone »** : iOS ne donne plus le nom choisi par
  l'utilisateur sans une autorisation d'Apple. Deux iPhone ne se distinguent
  donc pas.

Mesuré sur un Mac M2, en release, pour une file de 10 000 titres, le plafond du
serveur : 390 Ko dans l'enregistrement du compte tant qu'elle attend, et 4 ms
sur le main actor pour la mettre en file, hors écriture de la base. Mesure faite
à la main, hors du dépôt ; un iPhone n'a pas été mesuré.

## Ce qui n'est pas éprouvé

- **La file entre deux vrais appareils** : ni l'envoi, ni le `412`, ni la
  reprise n'ont été essayés contre un vrai serveur.
- **L'envoi quand iOS suspend l'application** aussitôt en arrière-plan : la file
  est sur disque, et part au retour si la requête n'a pas eu le temps.
- **La feuille de partage**, qu'aucun test n'atteint : son ouverture, le lien
  oublié pendant qu'elle se prépare et celui qui en remplace un autre ont été
  essayés au simulateur seulement (iOS 27.2). L'oubli en quittant l'écran du
  serveur tient à `onDisappear`, non essayé.
- **Un vrai serveur.** Les formes viennent du code de `waveflow-server`, au
  commit `cf2edacf` ; les tests les rejouent contre `StubServer` et
  `InMemoryPersonalDataSource`.
- **Un enregistrement de titres abîmé** dans la vraie base. Le message et sa
  réparation sont éprouvés sur le dépôt en mémoire.
