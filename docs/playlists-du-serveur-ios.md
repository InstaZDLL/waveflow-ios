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
| K3, modifier : écritures, superposition, ajout | PL8 à PL16 | à faire |
| K4, partager | PL19 à PL21 | à faire |
| K5, la file de lecture laissée ailleurs, et sa révision | PL22 à PL27, PL29 à PL37 | à faire |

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
  suivantes sont décalées. K3 doit en tenir compte : un déplacement ou un
  retrait peut viser une autre piste que celle affichée.
- **Des tags corrigés au serveur** ne changent pas les titres rangés. Android
  lit ses fiches dans une table que le catalogue rafraîchit ; iOS les copie
  dans chaque playlist.
- **`coverVersion` à `nil`** peut venir d'un serveur d'avant la 2.6, mis à jour
  depuis : ce n'est pas « sans pochette ». Aucun écran ne s'en sert encore.

Tous trois se corrigent au changement suivant de la playlist, ou au prochain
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

## Ce qui n'est pas éprouvé

- **Un vrai serveur.** Les formes viennent du code de `waveflow-server`, au
  commit `cf2edacf` ; les tests les rejouent contre `StubServer` et
  `InMemoryPersonalDataSource`.
- **Un enregistrement de titres abîmé** dans la vraie base. Le message et sa
  réparation sont éprouvés sur le dépôt en mémoire.
