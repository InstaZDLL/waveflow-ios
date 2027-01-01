# Les paroles et la minuterie de veille sur iOS

Les règles des paroles sont celles d'Android, P1 à P19 de
[`docs/paroles.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/paroles.md),
qui font foi ; la minuterie de veille est celle de `SleepTimer.kt` et
`SleepTimerSheet.kt`. Cette note ne dit que ce qu'iOS adapte, et ce qui reste
à vérifier sur un vrai iPhone.

## Les paroles

### P2 — ce qu'AVFoundation rend des tags

Android lit les tags par Media3 ; iOS par `AVURLAsset.load(.metadata)`
(`EmbeddedLyricsReader`), sans bibliothèque de tags. Mesuré sur des fichiers
fabriqués par `EmbeddedLyricsReaderTests`, au simulateur (iOS 26.5 et 27.2)
et sur macOS :

| Conteneur | Entrée | Identifiant AVFoundation | Ce qu'il rend |
|---|---|---|---|
| ID3v2.3 et v2.4 (MP3) | `USLT` | `id3/USLT` | le texte, déjà décodé (UTF-8, UTF-16) |
| ID3v2.3 et v2.4 (MP3) | `SYLT` | `id3/SYLT` | le corps brut du cadre, en `dataValue` ; décodé par `EmbeddedLyrics.decodeSylt` |
| ID3v2.2 | `ULT`, `SLT` | `id3/ULT`, `id3/SLT` ; **aucun** sous iOS 26.5 | comme `USLT` et `SYLT` |
| MP4 (AAC, ALAC) | `©lyr` | `itsk/%A9lyr` (`.iTunesMetadataLyrics`) | le texte |
| FLAC | `LYRICS`, `UNSYNCEDLYRICS` | espace `vorb`, clé en capitales | le texte |

**Sous iOS 26.5, les cadres d'ID3v2.2 n'ont pas d'identifiant**
(`AVMetadataItem.identifier` vaut `nil`), en Latin-1 comme en UTF-16 ; leur
espace (`org.id3`), leur clé (`ULT`, `SLT`) et leur contenu sont bien là. Les
cadres ID3 se reconnaissent donc à leur clé, la même sur les deux versions.

L'espace des commentaires Vorbis n'a **aucune constante publique** : il se
reconnaît à son nom (`vorb`), et la clé, qu'AVFoundation rend en capitales
quelle que soit sa casse dans le fichier, se compare sans la casse. Un
changement d'AVFoundation sur ce point ferait tomber
`EmbeddedLyricsReaderTests` plutôt que les paroles en silence.

Le choix entre plusieurs tags — synchronisées devant simples, budget de
1 Mio par fichier, cadre de plus d'1 Mio ignoré — est celui d'Android, dans
`EmbeddedLyrics`, qui s'éprouve sous Linux.

Ce qui ne se lit pas : les fichiers Ogg (Vorbis, Opus), qu'AVFoundation
n'ouvre pas — la bibliothèque ne les compte de toute façon pas.

### P3 — le `.lrc` voisin

Les fichiers de l'appareil vivent tous dans le dossier `Documents` de
l'application : un `.lrc` posé à côté d'un morceau, par l'app Fichiers ou le
Finder (`UIFileSharingEnabled`, `LSSupportsOpeningDocumentsInPlace`), se lit
sans permission particulière (`SidecarLyrics`). Le nom en minuscules
(`Chanson.lrc`) est essayé avant les capitales (`Chanson.LRC`) : le système
de fichiers d'iOS distingue la casse.

**L'import ne propose que des fichiers audio** (`.fileImporter` sur
`.audio`) : un `.lrc` ne s'y choisit pas, et l'import renomme un doublon
(`Chanson 2.mp3`), ce qui le séparerait de son `.lrc`. Accepter les `.lrc`
à l'import est décidé, dans un lot à part ; d'ici là, le `.lrc` se dépose
par l'app Fichiers.

**Limite connue : un `.lrc` déposé après coup.** L'absence d'un fichier se
garde (P7), par l'identifiant du morceau, et un nouveau scan ne l'efface
pas : un `.lrc` déposé à côté d'un morceau déjà regardé sans paroles ne
paraît qu'une fois ce morceau sorti des 32 gardés, ou au lancement suivant.
Le lot de l'import des `.lrc` s'en chargera.

### P4 — la réponse du serveur est bornée

Au-delà de **2 Mio de JSON** (`LyricsListPayload.maxBytes`), la réponse n'est
pas lue : le morceau est dit sans paroles, comme un fichier de l'appareil
dont le `.lrc` voisin passe 1 Mio. La limite agit pendant la réception
(`OutgoingRequest.maxResponseBytes`) : le transfert s'arrête à la longueur
annoncée ou, si elle manque ou ment, au premier octet de trop, compté après
décompression. Un refus au corps trop gros garde son statut : un `429` reste
« pas maintenant ». Seules les paroles ont cette limite.

Le serveur borne un fichier de paroles à 1 Mio, soit 1,3 à 1,6 Mio de JSON en
lignes ordinaires ; une chanson tient en 5 à 25 Kio (calculé sur la forme de
la réponse). Il peut dépasser 2 Mio sans être fautif, puisqu'il rend toutes
les feuilles du morceau et étend les horodatages répétés jusqu'à 8 Mio : il
faudrait par exemple trois transcriptions de dix heures de parole. Ce
morceau-là se montrerait sans paroles.

### P4 bis — la file orpheline

Une file qui a quitté son compte — déconnexion, autre compte, même si le
premier revient (A → B → A) — ne demande pas de paroles, comme elle ne
demande ni ticket ni pochette (`QueueTrack.asksLyrics`, avec
`queueLeftItsAccount`). La zone le dit (« Paroles indisponibles. », « Ce
morceau vient d'un compte qui n'est plus celui de la lecture. ») et ne
propose que *Revenir à la pochette* : réessayer n'y changerait rien.

### P6 — l'écran ne cherche que ce qu'il montre

`LyricsFeed` (construit par `WaveFlowApp`, posé dans l'environnement) tient
le choix de montrer les paroles et ne cherche que si la zone des paroles est
à l'écran. iOS n'a pas de panneau de lecture : la zone n'existe que dans le
lecteur plein écran, et **pas en disposition compacte** (pochette en
vignette, sous 120 pt), où la pastille *Paroles* disparaît aussi. Le choix
tient quand on replie le lecteur ou qu'on passe en disposition compacte.

La disposition ne se sait qu'à la première mesure de la place de la
pochette : rien ne se cherche avant elle. Sans cette attente, un lecteur qui
s'ouvrait compact, paroles choisies, lançait une recherche aussitôt annulée,
qui appelait quand même la source (relevé au simulateur).

Ajout à P6 : **rien ne se cherche en arrière-plan** (`scenePhase`). Écran
verrouillé, le lecteur reste ouvert dans la hiérarchie, et chaque morceau
enchaîné demanderait des paroles que personne ne regarde. Android ne le
traite pas. L'état `inactive` (centre de contrôle, sélecteur d'apps) laisse
les paroles visibles, et ne coupe donc rien. Au retour au premier plan, le
morceau montré se cherche s'il n'est pas gardé (P7). Vu au simulateur en
quittant l'app et en y revenant ; l'écran verrouillé d'un vrai iPhone, avec
des morceaux qui s'enchaînent, reste à éprouver.

### P7 — ce qui se garde

Écart à P7 : **l'absence d'un morceau du serveur ne se garde pas**
(`LyricsRepository.keeps`). Le serveur cherche chez LRCLIB, et une recherche
de plus de 4 s n'arrive que dans la réponse suivante (guide de l'API) : la
redemander au prochain affichage des paroles est ce qui la fait paraître.
L'absence d'un fichier de l'appareil se garde, comme sur Android ; une panne
ne se garde jamais.

### P11 — le geste

Un appui sur la pochette la remplace par les paroles, sur toute la place que
la pochette avait et la largeur de la colonne ; un appui hors d'une ligne
ramène la pochette. La pastille *Paroles* du dock, à gauche de *Ensuite*,
fait la même bascule. La file s'ouvre en feuille par-dessus.

### P13 — la position suivie

L'observateur périodique du lecteur publie la position toutes les 500 ms,
comme Media3. Entre deux tics, la position est prolongée jusqu'au début de
la ligne suivante, au plus un tic (`LyricsRules.followedPosition`). iOS n'a
pas de vitesse de lecture : la prolongation est à vitesse 1.

### P15 — le parcours

Un parcours est un défilement en phase `.interacting` (`onScrollPhaseChange`) :
les défilements du suivi sont `.animating` et ne comptent pas. Un doigt posé
sans bouger (`.tracking`) n'en ouvre pas — un appui sur une ligne n'est pas
un parcours —, mais suspend la reprise d'un parcours en cours. Non vérifié :
le défilement au clavier et à trois doigts de VoiceOver, qui pourraient ne
pas passer par `.interacting`.

### P19 — VoiceOver

Une ligne synchronisée est un bouton : son texte, puis l'indice « Aller à
1 minute 23 secondes » (la durée dite, pas « 1:23 ») ; la chantée est
sélectionnée ; une ligne vide se lit « Passage instrumental » plutôt que
« note de musique ». La zone a l'action *Revenir à la pochette*, la pochette
l'action *Afficher les paroles*. Le texte suit Dynamic Type ; aux tailles
d'accessibilité, le dock passe en colonne.

## La minuterie de veille

Les durées (5, 15, 30, 45, 60 minutes), « Annuler la minuterie », la pause
sèche à l'échéance et l'arrondi du temps restant à la minute supérieure sont
ceux d'Android. Ce qui change :

- **Un menu plutôt qu'une feuille.** « Minuterie de veille », dans « Plus »
  du lecteur, est un sous-menu natif : les durées, le temps restant en tête,
  « Annuler la minuterie ». Une minuterie qui court se dit entre les durées
  du sillage (« Veille »), comme sur Android, et la pastille ouvre le même
  menu, qui dit le temps restant.
- **Le contrôleur la porte.** `PlaybackController.sleepTimer` (`SleepTimer`)
  vit aussi longtemps que l'app, jamais dans une vue ; l'échéance est un
  instant de l'horloge continue (`ContinuousClock`, qui compte la veille de
  l'appareil comme `elapsedRealtime`), et rien ne la déplace : changer de
  morceau, mettre en pause ou reprendre.
- **Rien ne garde l'app éveillée.** L'attente est une tâche suspendue. Tant
  que la musique joue, le mode d'arrière-plan `audio` laisse tourner l'app et
  l'échéance tombe à l'heure, écran verrouillé compris. Quand rien ne joue,
  iOS suspend l'app, et l'attente avec elle.
- **Un réveil en retard arrête quand même, sauf ce qu'on vient de lancer.**
  Une app suspendue se réveille après l'échéance. Un lancement de
  l'utilisateur — reprise, nouvelle file, suivant, précédent, appui dans la
  file, lecture à l'écran verrouillé — consomme une échéance déjà passée
  (`settleBeforeExplicitStart`) : le réveil, qui peut le suivre, ne coupe pas
  ce qu'il a relancé. « Précédent » qui rembobine ne lance rien, et n'y
  touche pas plus qu'un saut. Tout le reste s'arrête, quel que soit le retard : le
  morceau suivant ou la répétition que le lecteur enchaîne de lui-même, dont
  le ticket, attendu sans aucun son, a pu laisser iOS suspendre l'app.
  Android n'a pas ce cas : son processus n'est pas suspendu.
- **Rien ne se lance après l'échéance sans un geste.** Au réveil, le ticket
  peut être traité avant la minuterie ; et l'attente a une seconde de
  tolérance, où un morceau peut finir. Le lecteur lit donc l'échéance
  elle-même (`SleepTimer.isDue`) au seul endroit qui met `AVPlayer` en
  lecture (`launchUnlessDue`) : ticket, fichier local ou répétition, rien ne
  commence pour être coupé aussitôt. Ce qui a été lancé **avant** l'échéance
  — un item qui se chargeait encore quand l'app a été suspendue — n'est
  arrêté qu'au réveil de la minuterie : un bref son reste possible.
- **Une fin de morceau déjà en attente n'enchaîne pas après la pause.** Le
  réveil efface l'échéance en mettant en pause ; une fin de morceau qui
  attendait sur le fil principal à cet instant arrive donc après elle. Le
  lecteur retient que la lecture n'est plus voulue (`wantsToPlay`, baissée
  par toute pause : minuterie, bouton, écran verrouillé, système) : le
  morceau compte comme fini, la file avance, et le suivant se charge en
  pause, à 0:00 — ou à son signet, pour une piste longue du serveur. Sans
  morceau suivant : répété, le morceau revient à 0:00, en pause ; au bout de
  la file, sans répétition, la lecture s'arrête et le dernier morceau reste,
  à 0:00 (« Écoute terminée »). Media3
  donne le même arrêt net : en pause, il n'avance pas au morceau suivant
  (`ExoPlayerImplInternal.shouldAdvancePlayingPeriod`, lu dans la 1.11.1
  qu'utilise Android), et une transition déjà passée laisse le suivant en
  pause à son début.
- **Interruption audio.** Le début de l'interruption met en pause comme le
  bouton — sur un appareil, `AVPlayer` s'est déjà arrêté de lui-même. Android
  fait autrement : la perte passagère du focus audio suspend la lecture sans
  baisser `playWhenReady`, et elle reprend seule. Une échéance tombée
  pendant un appel n'y change rien, et la fin de l'interruption, même avec
  « reprendre », ne relance rien (aucune reprise automatique dans l'app aujourd'hui, et une future
  reprise devra regarder la minuterie). `SleepTimerPlaybackTests` poste le
  début et la fin de l'interruption ; le vrai appel reste à éprouver.
- **Le temps restant suit l'horloge** dans le menu comme dans la valeur de la
  pastille pour VoiceOver (`SleepTimerClock`) : SwiftUI bâtit un menu quand
  sa vue se redessine, pas à son ouverture.

### À vérifier sur un vrai iPhone

- L'échéance à l'heure, écran verrouillé, après 15 minutes et plus de
  lecture : le simulateur ne suspend pas une app comme un iPhone.
- Le réveil en retard après une suspension réelle (pause, écran verrouillé,
  échéance passée, puis lecture relancée de l'écran verrouillé) : la lecture
  ne doit pas s'arrêter.
- L'app suspendue entre deux morceaux du serveur, réseau lent, l'échéance
  passée entre-temps : rien ne doit jouer au retour.
- Une échéance pendant un vrai appel : la lecture reste en pause à la fin de
  l'appel.
- La consommation : aucune activité de l'app pendant la pause.
