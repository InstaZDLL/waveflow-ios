# Essayer WaveFlow sur un iPhone

L'app n'a encore tourné qu'au simulateur. Cette note dit comment l'installer
sur un iPhone, puis ce qu'il faut y essayer : des choses que le simulateur ne
montre pas, ou montre mal.

## Installer l'app

Il faut un iPhone sous **iOS 26.5 ou plus récent**, son câble, et Xcode.

1. Dans Xcode, *Settings… → Accounts* : ajoute ton compte Apple, celui de
   l'équipe `2TB8A2A27V`.
2. Branche l'iPhone, déverrouille-le et accepte de faire confiance au Mac.
3. Sur l'iPhone, *Réglages → Confidentialité et sécurité → Mode développeur* :
   active-le, laisse l'iPhone redémarrer, puis confirme avec ton code. (La
   ligne n'apparaît qu'une fois l'iPhone jumelé à Xcode, donc après l'étape 2,
   Xcode ouvert.)
4. Ouvre `WaveFlow.xcodeproj`, choisis ton iPhone en haut de la fenêtre, puis
   *Product → Run*. Xcode crée lui-même le certificat « Apple Development » et
   le profil ; s'il demande l'accès au trousseau du Mac, accepte.

Le projet porte déjà l'équipe et la signature automatique : il n'y a rien à
régler, et rien de ce qu'Xcode crée n'entre dans le dépôt. Un certificat
« Developer ID Application » ne sert pas ici : il signe des apps pour Mac.

Pour les essais écran verrouillé, lance l'app **depuis l'iPhone**, pas depuis
Xcode, et débranche le câble : tant que Xcode suit l'app, iOS ne la suspend
pas comme d'habitude.

## Quelle adresse pour le serveur

Le plus simple est l'adresse `https://` que tu ouvres d'habitude dans un
navigateur : elle marche partout, à la maison comme dehors.

Une adresse locale se tape en entier, `http://` et **port** compris :
`http://192.168.1.10:4533`, avec l'IP de ton serveur à la place.

- `http://` : si tu ne l'écris pas, l'app essaie en `https://`, et un serveur
  local n'y répond en général pas.
- `:4533` : c'est le port de WaveFlow, sauf si tu l'as changé. Sans lui, l'app
  dit « Serveur injoignable » à chaque essai, ou ouvre la page d'un autre
  service de la même machine. On ne l'omet que si un relais
  (Caddy, nginx…) répond à cette adresse sur les ports habituels, 80 pour
  `http://` et 443 pour `https://`.

| Adresse | Avec `http://` | Avec `https://` |
|---|---|---|
| IP du réseau local (`192.168.…`, `10.…`, `172.16.…` à `172.31.…`) | oui | si certificat |
| nom en `.local` (`mon-mac.local`) | oui | si certificat |
| nom sans point (`nas`) | oui | si certificat |
| adresse Internet, nom ou IP | **refusée par iOS** | si certificat |
| IP d'un VPN de type Tailscale (`100.64.…` à `100.127.…`) | **refusée par iOS** | si certificat |
| nom à points du réseau local (`nas.lan`, `serveur.home.arpa`) | **refusée par iOS** | si certificat |

« Si certificat » : le serveur, ou le relais devant lui, doit présenter un
certificat reconnu par l'iPhone **pour cette adresse-là**. C'est le cas d'une
adresse publique qui s'ouvre sans avertissement dans Safari ; rarement celui
d'une IP ou d'un nom local. Sinon l'app dit aussi « Serveur injoignable ».

**Si ton serveur a une adresse publique**, il peut refuser les autres. Quand
son réglage `WAVEFLOW_PUBLIC_URL` est rempli, on ne se connecte que depuis
cette adresse : par l'IP locale, la page de connexion s'ouvre, mais refuse la
connexion en disant que le serveur n'accepte pas cette adresse (avant sa
version 2.4, en parlant à tort d'un mauvais mot de passe). Ce n'est pas un
défaut de l'app.

Mesuré au simulateur, sous iOS 26.5 et 27.2, avec un faux serveur : les
requêtes de l'app comme la lecture du son suivent la même règle. Pour les noms
en `.local` et sans point, seule la règle d'iOS a été vue — il les laisse
passer ; aucun échange n'a pu être mené au bout, le Mac ne laissant pas le
simulateur chercher ces noms. Un iPhone, lui, peut le montrer.

## Les essais

Pour chacun : le geste, puis ce qu'on doit voir. « Le serveur » est le tien.

### 1. Se connecter au serveur

Ces essais se font **déconnecté** : c'est là que l'app demande une adresse. Si
le catalogue paraît, va d'abord dans *Compte → Se déconnecter*. Supprimer puis
réinstaller l'app n'y change rien : elle se souvient en général de la
connexion, alors que la musique importée et les playlists sont perdues.

| Geste | Ce qu'on doit voir |
|---|---|
| Écran Serveur, ton adresse `https://` habituelle, *Se connecter* | Le navigateur s'ouvre, tu te connectes, l'app revient seule et le catalogue paraît |
| La même adresse `https://`, en 5G | La connexion et la lecture marchent hors de la maison |
| Wi-Fi de la maison, adresse locale avec son port, par exemple `http://192.168.1.10:4533`, *Se connecter* | **Avant** le navigateur, iOS demande une fois l'accès au réseau local, avec la phrase « WaveFlow se connecte à ton serveur de musique quand il est sur ton réseau local. » : accepte. **Il est possible que l'app dise alors « Serveur injoignable. »**, iOS refusant parfois avant ta réponse : touche *Se connecter* une seconde fois, l'adresse est restée. Si le message revient encore, vérifie l'adresse et son port. Puis le navigateur s'ouvre, tu te connectes et le catalogue paraît — **sauf si le serveur n'accepte que son adresse publique** (voir plus haut) : la page refuse alors la connexion, c'est normal, ferme-la. Note ce qui s'est passé |
| La même chose avec le nom en `.local` du serveur, s'il en a un, port compris (`http://mon-mac.local:4533`) | Pareil |
| Après l'essai de l'adresse locale : dans *Réglages → Confidentialité et sécurité → Réseau local*, **éteins** WaveFlow, reviens dans l'app et retente la même adresse | L'app dit « Serveur injoignable. Vérifie l'adresse et le réseau, puis réessaie. », et le navigateur ne s'ouvre pas. Rallume WaveFlow au même endroit : le navigateur s'ouvre à l'essai suivant |
| Adresse `http://example.com` | L'app dit qu'iOS refuse « http:// » vers cette adresse, et le navigateur ne s'ouvre pas |
| Une adresse locale où rien ne répond, par exemple la tienne avec un port faux (`:4599`) | « Serveur injoignable… » en une dizaine de secondes au plus, adresse gardée |

### 2. Écouter, écran verrouillé

| Geste | Ce qu'on doit voir |
|---|---|
| Lance un album du serveur, verrouille l'iPhone | Le son continue. L'écran verrouillé montre le titre, l'artiste et la **pochette** |
| Sur l'écran verrouillé : pause, lecture, suivant, précédent, avancer dans la barre | Chaque bouton agit tout de suite, et la barre suit |
| Laisse trois morceaux s'enchaîner sans toucher l'iPhone | Les morceaux s'enchaînent ; titre et pochette changent avec eux |
| Les mêmes gestes avec un fichier de l'iPhone | Pareil |
| Pendant un morceau du serveur, déconnecte-toi (*Compte → Se déconnecter*), puis verrouille | Le morceau va au bout, sans sa pochette sur l'écran verrouillé, puis la lecture s'arrête |
| Mode Avion au milieu d'un morceau du serveur, puis retour du réseau | L'app ne plante pas. Note si le son reprend, s'arrête, ou passe au suivant |

### 3. Appels, écouteurs, pauses

| Geste | Ce qu'on doit voir |
|---|---|
| Fais-toi appeler pendant la lecture, réponds, raccroche | Le son s'arrête à l'appel et **reste en pause** après ; *Lecture* le relance |
| Retire ou éteins les écouteurs pendant la lecture | Pause, rien ne sort du haut-parleur |
| Appuie sur pause à la toute fin d'un morceau, plusieurs fois | La pause tient. Note si le morceau suivant démarre quand même |

### 4. Reprendre un morceau long (10 minutes ou plus, du serveur)

| Geste | Ce qu'on doit voir |
|---|---|
| Écoute-le deux minutes, mets en pause, lance autre chose, puis relance-le | Il reprend où tu étais, avec l'avis « Repris à … » et *Depuis le début* |
| Écoute-le deux minutes et quitte l'app sans mettre en pause (écran d'accueil), puis ferme-la de force, rouvre-la et relance ce morceau : *Serveur → Favoris*, sous « Reprendre » | À la réouverture, rien ne joue et la file est vide, c'est normal. Relancé, le morceau reprend près de l'endroit où tu as **quitté l'app** ; ce qui a joué ensuite en arrière-plan est perdu, c'est connu |
| Pendant ce morceau, reçois un appel, puis relance le morceau plus tard | Il reprend où l'appel l'a coupé |
| Saute loin dans la barre | Le son repart au bon endroit, en quelques secondes au plus |

### 5. La minuterie de veille

Elle est dans le lecteur, menu *Plus → Minuterie de veille*.

| Geste | Ce qu'on doit voir |
|---|---|
| 15 minutes, verrouille l'iPhone, laisse jouer | Le son s'arrête à l'heure dite, à quelques secondes près |
| 5 minutes, pause, verrouille, attends 10 minutes, puis *Lecture* depuis l'écran verrouillé | La lecture reprend et **ne s'arrête pas** |
| 5 minutes, sur un album du serveur avec un réseau lent, iPhone verrouillé, jusqu'après l'échéance | Le son s'arrête, et rien ne repart ensuite. Au pire, un bref son au réveil : note-le |
| 5 minutes, et un appel en cours au moment de l'échéance | Après l'appel, la lecture reste en pause |

### 6. Les paroles

| Geste | Ce qu'on doit voir |
|---|---|
| Paroles ouvertes, verrouille l'iPhone, laisse deux morceaux du serveur s'enchaîner, regarde le journal du serveur | Aucune demande de paroles (`/lyrics`) pendant que l'écran est verrouillé ; celles du morceau en cours arrivent au déverrouillage |
| VoiceOver activé, fais défiler les paroles à trois doigts | Elles défilent et ne reviennent pas aussitôt à la ligne chantée |
| Avec un clavier Bluetooth, si tu en as un : les flèches dans les paroles | Pareil |

### 7. Les écoutes envoyées au serveur

| Geste | Ce qu'on doit voir |
|---|---|
| Écoute un morceau du serveur plus de 20 secondes, iPhone verrouillé | Le serveur montre « en cours d'écoute », puis l'écoute dans son historique |
| Mets en pause, puis reprends ; fais de même avec un appel | « En cours d'écoute » revient à la reprise |
| Lance un morceau du serveur, passe en mode Avion **après** qu'il a commencé, écoute plus de 20 secondes, puis rallume le réseau | L'écoute arrive au serveur sans rien faire ; sinon, en rouvrant l'app |
| Pendant la lecture, sors de la maison (Wi-Fi vers 5G), avec un serveur en `https://` | La lecture et les écoutes continuent |
| Comme plus haut en mode Avion, mais ferme l'app de force avant de rallumer le réseau, puis rouvre-la | L'écoute arrive quand même, une seule fois |

### 8. Le reste

| Geste | Ce qu'on doit voir |
|---|---|
| Importe des fichiers par **+** dans l'app | Ils paraissent dans la bibliothèque en quelques secondes |
| Ensuite, dépose-en d'autres par l'app Fichiers, *Sur mon iPhone → WaveFlow* | Pareil. Fais-le après l'import : iOS peut ne pas montrer le dossier WaveFlow tant qu'il est vide. Si tu regardes avant, note s'il y est |
| Parcours toute l'app, en clair puis en sombre, dans les deux sens de l'iPhone | Textes nets, rien de coupé, défilement fluide |
| Active VoiceOver (*Réglages → Accessibilité*) et parcours l'accueil, un album, le lecteur | Chaque élément se dit en français et se laisse actionner |
| Cherche un titre sur l'iPhone, passe la source à *Serveur*, puis reviens à *Sur l'iPhone* | La recherche et le défilement repartent à zéro : défaut connu, ne le note pas |
| *Se déconnecter et effacer ses données*, ferme aussitôt l'app de force, rouvre-la, reconnecte-toi | Les favoris et notes reviennent **du serveur** ; rien n'a planté |
| Joue une heure, écran verrouillé, puis laisse en pause une heure ; regarde *Réglages → Batterie* | Presque aucune activité de WaveFlow pendant la pause |

## Noter ce qui ne va pas

Le geste exact, l'heure, la version d'iOS, et le réseau (Wi-Fi ou 5G). Une
capture d'écran aide, sauf si un mot de passe y est visible.

## D'où viennent ces essais

`docs/PASSATION.md` (« À éprouver sur un vrai iPhone » et les défauts notés),
`docs/paroles-ios.md` (« À vérifier sur un vrai iPhone »),
`docs/ecoutes-vers-le-serveur-ios.md` (« Ce qui n'est pas éprouvé »), et les
règles réseau posées avec cette note. Ce qu'Apple dit de la demande d'accès
au réseau local, première connexion comprise, est dans sa note technique
[TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) ;
le simulateur ne montre pas cette demande. Restent sans geste simple, donc hors de
la liste : une restauration de sauvegarde, un transfert d'iPhone, un refus du
trousseau, et une purge du cache des pochettes par le système.
