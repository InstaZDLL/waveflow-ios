# Sonic Editorial sur iOS

Sonic Editorial est la direction artistique commune de WaveFlow Android et
iOS (décision du 9 décembre 2026). Sa spec fait foi, et ce document ne la
recopie pas :
[`sonic-editorial.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/design/sonic-editorial.md)
(waveflow-android) — principes, couleur et contrastes, typographie, formes,
mouvement, le sillage, composants, écrans.

Ici, **seulement ce qu'iOS adapte**. Le but n'est ni un portage pixel par
pixel ni un clone d'Apple Music : une app WaveFlow qui semble conçue pour
iOS. Le jour où Sonic Editorial deviendra une spec commune WaveFlow Mobile,
chaque section ci-dessous deviendra la colonne iOS du tableau correspondant.

Cible : **iOS 26.5**. Aucun repli antérieur à iOS 26 n'est prévu ni
nécessaire : le verre natif, `tabViewBottomAccessory` et les API de
navigation d'iOS 26 sont tenus pour acquis.

## 1. Le verre sert la navigation, le ton sert le contenu

La spec Android pose « profondeur par le ton, pas de verre ». iOS 26 apporte
Liquid Glass à tous ses contrôles de navigation ; on ne le combat pas, on ne
le refait pas non plus.

| Ce qui est | Qui le dessine | Matière |
| --- | --- | --- |
| Barre d'onglets, barres de navigation, barre de recherche | iOS | verre natif |
| Menus contextuels, `Menu`, sheets, popovers, alertes | iOS | verre natif |
| Le mini-lecteur (`tabViewBottomAccessory`) | iOS, contenu WaveFlow | verre natif |
| Pages, listes, grilles, pochettes, Now Playing, accueil | WaveFlow | **le ton de Sonic** |

Règles :

- **Ne jamais recréer le verre à la main** (`.ultraThinMaterial` en guise de
  barre, flou maison) : il ne suivrait ni les réglages d'accessibilité ni
  les évolutions du système.
- Le contenu garde les trois niveaux de Sonic : la toile (`canvas`) sous ce
  qui défile, la surface (`surface`) pour une mise en avant ou une pastille,
  `floating` pour ce que **l'app** fait flotter elle-même. Les sheets et
  menus natifs gardent leur matière : `floating` ne les repeint pas.
- `raised` (la barre du dock sur Android) n'a pas d'emploi sur iOS tant que
  la barre d'onglets est native. Le jeton existe pour la parité.

## 2. Unités

- **dp → pt** à raison d'un pour un : les rayons, gouttières et tailles de
  la spec se lisent en points.
- **Cibles : 44 pt** (HIG d'Apple) au lieu de 48 dp. Le bouton de lecture du
  lecteur reste à 72 pt, la ligne de liste à 56 pt.
- **sp → styles Dynamic Type** : chaque rôle de texte garde la taille de la
  spec à la taille de texte par défaut, et suit la courbe d'un style système
  (`@ScaledMetric(relativeTo:)`), celui dont la taille par défaut est la plus
  proche :

  | Rôle Sonic | Taille | Graisse | Suit |
  | --- | --- | --- | --- |
  | Titre d'écran | 32 | 640 | `.largeTitle` |
  | Mise en avant | 26 | 620 | `.title` |
  | Section | 20 | 600 | `.title3` |
  | Titre de piste | 16 | 560 | `.callout` |
  | Titre du mini-lecteur | 15 | 560 | `.subheadline` |
  | Corps / métadonnées | 14 | 480 | `.subheadline` |
  | Petite métadonnée | 13 | 500, chiffres tabulaires (voir écarts) | `.footnote` |
  | Étiquette | 12 | 620, capitales | `.caption` |
  | Salut (Playfair italique) | 30 | 400 | `.title` |

  « Rien sous 12 » vaut à la taille par défaut ; aux tailles réduites de
  Dynamic Type, le texte suit le système vers le bas, comme le texte du
  système lui-même.

## 3. Typographie

- **DM Sans variable** (`DMSans[opsz,wght]`) et **Playfair Display italique**
  sont embarquées (`WaveFlow/Resources/Fonts/`, déclarées dans `UIAppFonts`
  d'`Info.plist` — aucune clé `INFOPLIST_KEY_*` ne couvre `UIAppFonts`).
  Le texte de leur licence OFL est livré avec elles, dans le bundle ; la
  notice de provenance est dans `licences/polices/`.
- SwiftUI n'expose pas les axes d'une police variable : `Font.custom` donne
  l'instance par défaut, et `.weight(_:)` ne connaît que les neuf graisses
  nommées. Les axes passent par CoreText (`kCTFontVariationAttribute`) :
  graisse `wght` à la valeur de la spec (480, 560, 620, 640 compris) et taille
  optique `opsz` réglée sur la **taille affichée**, Dynamic Type compris
  (bornée à 9…40). Vérifié par `SonicTypographyTests`, qui lit les axes de la
  police obtenue — et son nom de famille, une police absente étant remplacée
  en silence.
- **Texte en gras** (Accessibilité) : le système épaissit son texte, pas une
  police embarquée. Sonic ajoute 200 à la graisse quand
  `legibilityWeight == .bold` — le pas du régulier au demi-gras du système.
- L'étiquette s'écrit en capitales par `.textCase(.uppercase)` : le texte
  reste en casse normale pour VoiceOver.

## 4. Couleur

Les valeurs et les contrastes sont ceux de la spec. Sur iOS :

- **Couleurs dynamiques en code**, pas d'asset catalog : la valeur n'existe
  qu'à un endroit (`SonicPalette.swift`, Foundation pur), et le test de
  contraste lit celle que l'app affiche, sous Linux comme sur Mac.
- **`AccentColor`** reste dans l'asset catalog — iOS la lit lui-même pour ce
  qu'il dessine sans l'app (alertes, sélecteur de fichiers). `SonicThemeTests`
  vérifie, sur le catalogue compilé, qu'elle égale l'accent de Sonic dans les
  deux apparences.
- **Les styles hiérarchiques d'iOS portent les encres de Sonic** :
  `sonicPage()`, posé sur le contenu de chaque écran, pointe `.primary`,
  `.secondary` et `.tertiary` sur `ink`, `ink2` et `ink3`. Un écran continue
  d'écrire `.foregroundStyle(.secondary)` ; Sonic lui donne sa valeur. Pas à
  la racine : les boutons natifs des barres lisent aussi ce style, et
  passaient de l'accent à l'encre. `sonicTheme()`, à la racine, ne pose que
  la teinte. Même mécanisme dans un `Form` : ses boutons perdaient l'accent,
  et le bouton destructif son rouge. Un écran en `Form` pose donc
  `sonicFormPage()` — la toile, sans les encres.
- **La toile sous les listes** : `sonicPage()` cache le fond des vues qui
  défilent, mais une `List` en `.plain` peint encore chaque ligne du fond du
  système ; `listRowBackground` ne se transmet pas depuis la liste, d'où
  `sonicRow()` sur chaque ligne (fond transparent, séparateur `hairline`).
- **Encre sur l'accent** : iOS écrit en blanc le libellé d'un bouton
  `.borderedProminent` et d'une action de balayage, quelle que soit
  l'apparence. Sur l'accent vif du sombre, le blanc ne tient que 1,9:1 :
  - les boutons pleins prennent `onAccent` (`sonicProminentButton()`) ;
  - les actions de balayage, dont iOS ne laisse pas choisir l'encre, prennent
    l'accent du clair dans les deux apparences (`sonicAccentUnderWhite`,
    5,5:1) ; celle qui retire sans le rôle destructif, un rouge plus sombre
    que celui du système (`sonicDestructiveUnderWhite`, 5,6:1).

### Écarts relevés dans la spec

Mesurés par `SonicPaletteTests` sur les valeurs de la spec :

- `ink` sur `canvas` en clair : **15,35:1**, annoncé 15,4 (arrondi) ;
- `ink3` sur `floating` en sombre : **4,6:1**, annoncé 4,0. La règle « jamais
  `ink3` sur `floating` en sombre » reste prudente, mais son motif chiffré est
  faux.

Les deux chiffres sont à corriger dans la spec Android.

Et un écart de police, mesuré par `SonicTypographyTests` : la spec veut des
**chiffres tabulaires** pour la petite métadonnée, mais le DM Sans variable
(le même fichier sur les deux plateformes) n'a pas la fonction `tnum`, ni
aucun jeu stylistique à chasse fixe. iOS la demande comme Android, sans
effet : à 13 pt, « 1111 » mesure 17,4 pt et « 0000 » 35,6 pt, et une durée
qui défile fait bouger ce qui la suit. `.monospacedDigit()` de SwiftUI n'y
change rien : il ne fait que demander `tnum` (mesuré sur la vue elle-même,
et visible dans la galerie, page `type`).

iOS le résout sans changer de police : **`SonicCounter`** pose chaque
chiffre de DM Sans, centré, dans une cellule de la largeur du plus large des
dix (`SonicFonts.digitCell(of:)`, lue dans la police à la taille affichée,
Dynamic Type et « Texte en gras » compris) — ce que fait `tnum` dans une
police qui l'a. Les deux-points et le moins gardent leur avance. Emprunter
les chiffres d'une autre police aurait juré avec ceux de DM Sans. Tout ce
qui défile ou s'aligne en colonne s'écrit ainsi : les temps du sillage, la
durée d'une ligne de titre. `SonicTypographyTests` vérifie que deux durées
de même forme ont la même largeur, quels que soient leurs chiffres. Android
peut reprendre la même idée.

### La marque

Le kit du logo fait foi (son guide d'usage n'est pas dans ce dépôt ; le même dessin
sert au bureau et à Android). À plat : ni dégradé, ni ombre, ni contour ajouté.
Un écart, commun aux trois applications : le guide écarte toute pulsation, et le W
respire pendant une attente.

- **Icône de l'app** (`AppIcon`) : le W de petite taille, au trait de 46 sur
  256, blanc sur le vert de la marque (`#10B981`) ; menthe (`#34D399`) sur encre
  (`#0F1A17`) en sombre ; blanc sur noir pour le mode teinté, qu'iOS colore. Un
  catalogue d'images et non un fichier d'Icon Composer, dont les couches
  recevraient le relief de Liquid Glass que le guide refuse.
- **`WaveFlowSymbol`**, le W seul, dans l'accent de Sonic ou, en pause et devant une
  absence de paroles, dans l'encre 3 : l'étiquette « En lecture » du lecteur, le
  morceau en cours de la file, les messages des paroles. Il ne respire que pendant une
  recherche de paroles. Dans la file, il se pose sur la vignette voilée à 85 %, là où
  Android s'arrête à 45 % : le W y garde 3:1 sur toute pochette. `WaveMark`, la
  petite onde, reste l'ornement : elle souligne le salut et marque le morceau courant
  des autres listes.
- **`WaveFlowLogo`**, symbole et nom, aux couleurs de la marque : « À propos »
  des réglages et la page de connexion au serveur. 30 pt de haut au moins.
- **Écran de lancement** : le W sur la toile de Sonic, clair ou sombre selon le
  système — le thème choisi dans l'app n'y peut rien, iOS le dessine avant elle.

## 5. Mouvement et accessibilité

La courbe `(0.22, 1, 0.36, 1)` et ses durées (180 / 320 / 900 ms) sont celles
de la spec (`Animation.sonicTone`, `.sonicShape(reduceMotion:)`,
`.sonicLight`).

- **Réduire les animations** (`accessibilityReduceMotion`) — la règle de la
  spec : le sillage reste droit, la pochette ne recule plus, les fondus
  restent. Ce qui bouge de forme ou de place saute à sa place
  (`.sonicShape` rend `nil`) ; l'anneau d'attente du bouton de lecture ne
  tourne plus, il bat en fondu.
- **Réduire la transparence** (`accessibilityReduceTransparency`) : le verre
  natif s'en charge seul. Le contenu de Sonic n'a aucun matériau ; ses
  voiles — les pistes des deux sillages (encre à 14 %), celle de l'anneau
  d'attente (accent à 18 %), la toile sous le W de la file (85 %) et le halo de
  la tête du sillage — y deviennent opaques (les pistes, composées sur la toile,
  et la toile elle-même, qui cache alors la pochette) ou disparaissent (le halo).
  Le filet (`hairline`, 8 %) reste tel quel : un trait d'un point posé sur la
  toile opaque, où rien ne passe derrière lui.
- **VoiceOver** :
  - le sillage est **un élément ajustable** : « Position dans le morceau »,
    sa valeur en toutes lettres (« 1 minute 23 secondes sur 4 minutes
    5 secondes » — « 1:23 » se lit mal à voix haute), et un balayage vertical
    avance ou recule de 5 secondes, le pas du clavier sur Android ;
  - une ligne de titre est un arrêt (titre, seconde ligne, durée), son menu un
    autre ; le morceau courant s'annonce « Morceau courant » ;
  - une bascule (`ToggleIcon`) porte le trait `isToggle` et son état ;
  - un titre de section est un en-tête (rotor) ;
  - pochettes, portraits d'artiste et onde sont muets : ce qu'ils montrent est
    écrit à côté.
- **Dynamic Type** : voir § 2 ; les lignes grandissent plutôt que de couper.
  Aux tailles d'accessibilité, la durée d'une ligne de titre (ou l'onde du
  morceau courant) passe sous le texte, qui reprend toute la largeur : à
  côté, elle coupait les titres au milieu d'un mot (§ 12).

## 6. Gestes et présentations

- **Retour** : le geste de bord natif de `NavigationStack`. Rien ne le
  remplace ni ne le bloque.
- **La file** : une sheet native (détentes moyenne et grande, glisser pour
  fermer, verre gardé), ouverte par la suite du lecteur. Les précédents
  repliés, le morceau en cours, ce qui suit — dans l'ordre réel de lecture,
  que tient `PlaybackQueue` (aléatoire et répétition compris). Un appui
  joue une ligne. Ni paroles ni « Plus » : les paroles prennent la place de
  la pochette du lecteur, la minuterie vit dans le « Plus » du lecteur, et
  iOS n'a ni vitesse ni boucle A-B — la feuille n'aurait rien d'autre à
  offrir, et sa place reste vide pour garder le contexte au centre.
- **Les paroles** (P11 à P19 d'Android, adaptations dans
  `docs/paroles-ios.md`) : un appui sur la pochette la remplace par les
  paroles, qui prennent la largeur de la colonne et toute la hauteur de la
  pochette ; un appui hors d'une ligne ramène la pochette. La pastille
  *Paroles* du dock fait la même bascule ; en disposition compacte, ni
  pastille ni paroles. La ligne chantée est pleine en `feature`, un peu plus
  grande ; les autres s'effacent avec la distance (74, 54, 38 %, 50 % pour la
  tout juste chantée, 30 % avant), l'opacité seule, sans accent ni flou. Un
  appui sur une ligne y déplace la lecture ; un défilement au doigt suspend
  le suivi, qu'une pastille *Revenir à la ligne* ou cinq secondes sans
  défilement rétablissent. Des paroles simples se lisent en `section`, sans
  ligne chantée. Les bords haut et bas s'effacent en fondu sur 40 pt. Les
  notes vides (recherche, absence, panne avec *Réessayer*) reprennent la
  vague de `EmptyState`.
- **La minuterie de veille** : « Minuterie de veille » est un sous-menu du
  « Plus » du lecteur, toujours présent — les durées, l'état en tête,
  « Annuler la minuterie » en destructif. Tant qu'elle court, une pastille
  compacte à l'accent (« Veille », sans les minutes) se pose entre les deux
  durées du sillage, comme sur Android, et rouvre le même menu, qui dit le
  temps restant. Quand les durées du morceau, à la taille de texte choisie,
  ne lui laissent pas sa place, elle passe sur sa propre ligne, dessous
  (#144 d'Android) ; cette place est réservée sans minuterie aussi, et rien ne
  bouge quand on l'allume. Entre les durées, sa cible de 44 pt commence 4 pt
  sous le trait et prend 18 pt au bas de la zone du sillage, qui garde ce bas
  de part et d'autre de la pastille ; sur sa propre ligne, elle commence au
  moins 22 pt sous le trait, hors de cette zone. Dans les deux cas, la zone
  remonte de 18 pt au-dessus du trait.
- **Menus de ligne** : le menu « ⋯ » de `TrackRow` est le chemin visible ;
  l'appui long (`contextMenu`) et le balayage (`swipeActions`) restent les
  gestes d'iOS pour les mêmes actions.
- **Now Playing** est présenté en `fullScreenCover`, fermé par le chevron,
  par un glissement vers le bas sur la pochette, ou par le geste
  d'échappement de VoiceOver. Il honore l'apparence du système : la nappe
  (`Atmosphere`) est sombre en sombre et pâle en clair, avec les clartés et
  vivacités d'Android, et `AtmosphereTests` vérifie sous Linux que `ink2`
  garde 4,5:1 au cœur de la nappe pour toute teinte. La pochette prend la
  hauteur que le titre et le pont lui laissent ; sous 120 pt, la disposition
  devient compacte (vignette de 96 pt à côté du titre), et le pont défile
  s'il dépasse encore. Un balayage horizontal sur la pochette change de
  morceau ; pour VoiceOver, ce sont des actions de la pochette.
- **Le mini-lecteur** garde le verre du système (`tabViewBottomAccessory`) et
  porte le contenu de Sonic : vignette, titre et artiste en DM Sans, disque
  de l'accent, suivant, sillage compact sous le texte. Un appui ouvre le
  lecteur, un balayage horizontal change de morceau — un `DragGesture` posé
  sur le contenu, que l'accessoire laisse passer. Barre d'onglets réduite
  (`.inline`), il ne garde que la vignette, le titre et le disque. Le
  balayage vers le haut d'Android n'a pas d'équivalent : l'accessoire est
  collé à la barre, et un appui suffit. Son texte s'arrête à la taille par
  défaut, comme les libellés de la barre d'onglets : l'accessoire a une
  hauteur fixe, et aux tailles d'accessibilité un appui long montre le grand
  aperçu du contenu, celui des barres du système.

## 7. Où vit quoi

| Fichier | Contenu |
| --- | --- |
| `UI/Sonic/SonicPalette.swift` | jetons, contraste WCAG, rayons, espace, mouvement, teinte de repli (Foundation, harnais Linux) |
| `UI/Sonic/SonicTheme.swift` | `Color.sonic…`, `Animation.sonic…`, `sonicTheme()`, `sonicPage()`, `sonicFormPage()`, `sonicRow()`, `sonicProminentButton()` |
| `UI/Sonic/SonicTypography.swift` | rôles de texte, `sonicFont(_:)`, `SonicCounter` (chiffres à chasse fixe) |
| `UI/Player/Atmosphere.swift` | la recette de la nappe de la pochette (Foundation, harnais Linux) |
| `UI/Components/` | `Sillage`, `CompactSillage`, `PlayButton`, `ToggleIcon`, `TrackRow`, `AlbumTile`, `ArtistPortrait`, `Artwork` / `FallbackArtwork`, `SectionTitle`, `SonicPill`, `PrimaryPill`, `EmptyState`, `WaveMark`, `WaveFlowSymbol` et `WaveFlowLogo` (la marque, § 4), et la respiration du W (`SymbolBreath.swift`, Foundation, harnais Linux) |
| `UI/Debug/SonicGallery.swift` | la galerie (Debug seulement) |
| `UI/Home/` | l'onglet Accueil (`HomeScreen`, `SuggestionOfTheDay`) et ses règles : salutation, blocs montrés, étagères (`HomeRules.swift`, Foundation, harnais Linux) |
| `UI/Settings/` | la page Réglages (`SettingsScreen`) et le choix du thème (`ThemeChoice.swift`, Foundation, harnais Linux) |
| `UI/Library/` | l'onglet Bibliothèque ; `CategorySelector` (dans `Pills.swift`), `CollectionRow`, `LibraryTrackRow` ; les règles de tri et de compte (`LibraryRules.swift`, Foundation, harnais Linux) |
| `UI/Browse/` | la page d'un album, d'un artiste, d'une playlist (`CollectionPage`), ses routes (`BrowseRoute`, `BrowseStack`) et les règles du repli (`CollectionRules.swift`, Foundation, harnais Linux) |
| `UI/Server/` | l'écran Serveur : la connexion (`ServerScreen`), le catalogue distant (`ServerCatalogScreen`, `RemoteRoute`), les pages d'album et d'artiste du serveur (`RemotePages.swift`), celles de ses playlists (`ServerPlaylistPages.swift`) et ce qui les modifie (`ServerPlaylistEditing.swift`), le store du catalogue (`CatalogStore.swift`) et ses règles (`CatalogRules.swift`), tous deux Foundation et `Observation`, harnais Linux |
| `UI/Debug/ServerGallery.swift` | les pages `server…` de la galerie (Debug seulement) |
| `UI/Player/` | le lecteur plein écran, la nappe (`Atmosphere.swift`), les paroles (`LyricsPane`, et leurs règles `LyricsRules.swift` et `LyricsFeed.swift`, Foundation et `Observation`, harnais Linux) et le menu de la minuterie (`SleepTimerMenu`) |

La pochette de secours et le portrait d'un artiste tirent leur teinte du
`hashCode` de Java (`SonicSeed.javaHash`), pas du `hashValue` de Swift,
ensemencé au hasard à chaque lancement : un album sans pochette a la même
teinte d'une ouverture à l'autre, et la même que sur Android.

## 8. Voir les composants

Une galerie, **Debug seulement**, inaccessible depuis l'interface : elle ne
s'ouvre que par un argument de lancement.

```bash
xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery controls
```

`--terminate-running-process` relance l'app si elle tourne déjà : sans lui,
le nouvel argument n'est pas lu. Pages : `palette`, `type` (avec la comparaison `.monospacedDigit()` /
`SonicCounter`), `controls`,
`rows`, `tiles`, `images` (des pochettes réelles non carrées, dessinées au
lancement), `form` (seule : un `Form` défile lui-même) ; sans page, toutes
les autres défilent ; sur `controls`, la position du
sillage avance comme dans le lecteur.

Deux pages montrent l'accueil, seules et en plein écran, sur une
bibliothèque de neuf morceaux fixés dans le code (pochettes dessinées au
lancement, rien à déposer) : `home` avec un historique — la carte
« Reprendre » et « Écoutés récemment » —, `homestart` sans historique, avec
la carte de départ.

Quatre pages montrent le lecteur en vrai, chacune seule et en plein écran —
jamais dans le défilé sans page : elles jouent une file de six morceaux de
`Documents/01.m4a` à `06.m4a`, à y déposer (n'importe quel son fait
l'affaire, du silence compris), avec des pochettes dessinées au lancement. `player`
ouvre Now Playing sur le premier, `bare` sur le morceau sans pochette, `queue`
présente la file d'attente après un saut, `mini` pose le mini-lecteur dans le
vrai `tabViewBottomAccessory` d'un `TabView`. Le mot `paused` ajouté après la
page met la lecture en pause, pour voir la pochette en retrait. Sur `player`,
`lyrics` ouvre les paroles synchronisées du premier morceau (une ligne
toutes les 4 s, à suivre sans rien déposer d'autre), `lyricsplain` des
paroles simples, `lyricsnone` un morceau qui n'en a pas, `lyricsfail` la
panne du serveur sur un album du catalogue d'essai ; `sleep` arme une
minuterie de 15 minutes, pour voir sa pastille sous le sillage. Ces paroles sont
fixées dans le code, sans fichier ni serveur :

```bash
xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery bare paused
xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery player lyrics sleep
```

Quatre pages montrent le catalogue du serveur, seules et en plein écran,
sur `InMemoryCatalogSource` — aucun réseau, aucune session : 130 albums
(un titre trop long pour une ligne, un album sans artiste) et 72 artistes,
dont deux sans album, servis par pages de 50 après 600 ms. `server` les
montre tous ; `serverfail` rate la première page des albums, une fois, puis
« Réessayer » la relit ; `serverfailmore` rate la deuxième, au pied de la
grille ; `serverempty` n'a rien. Des mots ajoutés après la page ouvrent un
état : `artists` (la pastille Artistes), `playlists` (la pastille Playlists ;
avec `noplaylists`, `playlistsnever` ou `unreadable`, ses états vides),
`playlist:<n>` et `smart:<n>` (leurs pages, 0 à 3 ; `songslost` pour des
titres illisibles), `pick` (« Ajouter à une playlist »), `offline` (rien ne
part : une playlist créée reste « En attente »), `search:<requête>`,
`album:<id>` et `artist:<id>` (`album-4`, `artist-1`, `guest-Zéphyr` pour
un artiste sans album), `account`, `playing` (une file de la page
`player`, pour voir le mini-lecteur côté serveur) et `end` : la grille
descend à sa dernière rangée à chaque page reçue, ce qui demande la suite
comme sous le doigt — la pagination sans toucher l'écran.

```bash
xcrun simctl launch --terminate-running-process <udid> app.waveflow.WaveFlow -SonicGallery server end
```

Hors galerie, l'argument `-SonicScreen` ouvre l'app réelle sur un écran
donné ; `settings` pousse les Réglages dans la pile de l'accueil.

L'apparence, la taille de texte et « Réduire les animations » se
règlent sur le simulateur, comme un utilisateur le ferait :

```bash
xcrun simctl ui <udid> appearance dark
xcrun simctl ui <udid> content_size accessibility-extra-large
```

`simctl ui` ne connaît pas « Réduire les animations » : on écrit le réglage,
puis on prévient le système, et l'app ouverte le reçoit sans relancement —
ce qui montre aussi qu'un composant suit la bascule en cours d'affichage :

```bash
xcrun simctl spawn <udid> defaults write com.apple.Accessibility ReduceMotionEnabled -bool true
xcrun simctl spawn <udid> notifyutil -p com.apple.accessibility.reduce.motion.status
```

## 9. Étapes

1. **Fondations** (ce document) : jetons, typographie, composants partagés, la
   palette appliquée aux écrans existants — couleurs et fonds, pas de mise en
   page. Le mini-lecteur et Now Playing gardent leur composition.
2. Adaptation des écrans : Now Playing et mini-lecteur (faits, § 6),
   bibliothèque et albums (faits, § 10), accueil et réglages (faits, § 11).
3. Validation visuelle sur simulateur (faite, § 12).
4. Catalogue distant du serveur WaveFlow : écrans faits et branchés sur le
   client réseau (§ 13) ; l'essai sur un vrai serveur reste à faire.

## 10. Bibliothèque et pages de collection

Les sections « Bibliothèque » et « Album » de la spec, sur iOS :

- **Trois onglets**, Accueil, Bibliothèque et Recherche
  (`Tab(role: .search)`), dans la barre d'onglets native, comme les trois
  destinations d'Android ; iOS n'a pas d'onde sous l'onglet ouvert, la barre
  native dit elle-même où l'on est.
- **Les pastilles sont un état de l'écran**, pas une route : iOS n'a pas la
  mort de processus d'Android à traverser. La pastille ouverte et le tri de
  chaque catégorie vivent dans `RootView`, comme les piles : passer côté
  serveur retire les onglets de la hiérarchie, et le retour les ramènerait
  sinon à leur début. Le mini-lecteur, lui, ne les touche pas : il s'allume
  par `tabViewBottomAccessory(isEnabled:)`, sans changer l'identité du
  `TabView`.
- **Les playlists sont la quatrième pastille**, sur la même page (Android
  leur donne un écran que la pastille ouvre). Elles n'ont pas de tri : la
  place du menu de tri sert à « Nouvelle playlist ».
- **« Ajout récent »** est proposé aux albums et aux titres, en troisième
  position comme sur Android (`LibraryCategory.sortOrders`), pas aux artistes.
  Le plus récent d'abord : un titre est daté par l'arrivée de son fichier
  (`Song.addedAt`), un album par son titre le plus récent ; ce qui n'a pas de
  date lisible passe en fin de liste, dans l'ordre de la bibliothèque.
- **Une seule surface qui défile** : une `List`, pour son recyclage sur des
  milliers de titres, ses balayages et ses menus. La grille d'albums y est
  découpée en rangées (deux colonnes sur un iPhone, davantage dès que des
  tuiles de 150 pt tiennent ; aux tailles d'accessibilité, des tuiles de
  300 pt, donc une colonne sur un iPhone, § 12).
- **Le titre d'écran est dans la page**, en DM Sans ; la barre de navigation
  native n'affiche le nom qu'une fois le titre passé dessous. Même chose sur
  la page d'un album, où le nom entre dans la barre sur la fin du repli de la
  pochette (65 %), comme sur Android.
- **La barre reste native** : pas de barre maison qui prend un fond opaque
  au repli, comme `CollectionBar` sur Android. Le verre d'iOS 26 et son
  effet de bord font ce travail, et le retour garde son geste de bord.
- **La nappe** de la page d'album suit la recette du lecteur : la couleur
  d'ensemble de la pochette (`ArtworkAccent`), ramenée par `Atmosphere` à une
  clarté fixée par l'apparence, à la même opacité au cœur — la seconde encre
  y garde donc 4,5:1 pour toute teinte. Sans pochette lisible, le ton par
  défaut de Sonic (`atmosphere`). Elle déborde sous la barre jusqu'en haut de
  l'écran, et défile avec l'en-tête.
- **Le compte et le tri** partagent une rangée sous les pastilles ; aux
  tailles d'accessibilité, la commande passe sous le compte plutôt que de le
  couper en plein mot.
- **Les lignes s'ouvrent par un bouton**, pas un `NavigationLink` : le lien
  de `List` ajoute un chevron que Sonic n'a pas. Les pages s'ouvrent par
  `openRoute` (environnement), ce qui laisse un menu de ligne (« Voir
  l'album ») ouvrir une page sans recevoir la pile.
- **Pas de mise en page large, pour l'instant.** Android passe les lignes
  (artistes, titres, playlists) sur deux colonnes dès 680 dp, et met la
  pochette de l'en-tête à côté du nom dès 600 dp (`COLLECTION_SIDE_BY_SIDE`).
  iOS ne reprend ni l'un ni l'autre : les lignes restent sur une colonne et
  l'en-tête empilé, en paysage compris (l'app ne vise que l'iPhone). Seule la
  grille d'albums gagne des colonnes avec la largeur — celle du contenu,
  marges de sécurité retirées.
- **Menus de ligne** : *Ajouter à une playlist*, *Voir l'album*, *Voir
  l'artiste* ; la page d'un album n'a pas « Voir l'album », celle d'un artiste
  pas « Voir l'artiste ». Sur la page d'une playlist, *Retirer de la
  playlist* remplace l'ajout, et le mode édition réordonne et retire.

## 11. Accueil et réglages

Les sections « Accueil » et « Réglages » de la spec, sur iOS :

- **L'accueil est le premier onglet**, ouvert au lancement. Sa colonne reste
  centrée et bornée (840 pt), comme sur Android.
- **Chaque bloc n'apparaît qu'avec des données réelles.** Une bibliothèque
  vide ne montre que la salutation et l'invitation à importer ; une
  bibliothèque illisible, son erreur et « Réessayer ». Dans ces deux cas,
  comme pendant la lecture qui suit « Réessayer » — l'échec a vidé la
  bibliothèque, la page attend de nouveau —, la carte « En écoute » reste
  au-dessus si le lecteur tient encore un morceau (S26 d'Android) : ce qui
  joue ne disparaît pas avec la bibliothèque.
- **La salutation** (Playfair italique, soulignée de l'onde) change seule au
  palier suivant — 5 h, 18 h, 23 h, minuit — sans attendre un
  rafraîchissement : l'écran dort jusqu'à l'heure du prochain changement, et
  relit l'heure à chaque apparition, au retour au premier plan et à un
  changement d'heure du système (fuseau, heure d'été). Le
  contenu de l'appareil se lit dessous. **Les réglages s'ouvrent par la roue
  posée à sa droite**, dans le contenu, et non dans la barre : la barre porte
  déjà le sélecteur de source, et le titre « Accueil » n'y entre qu'une fois
  la salutation passée dessous.
- **Le module de lecture** montre une seule carte, par priorité : « En
  écoute » (avec sa progression, ouvre le lecteur), puis « Reprendre » (le
  dernier morceau de l'historique, relancé dans son album), puis la carte de
  départ et son action *Au hasard*. Tant que l'historique se charge, il ne
  montre rien : la carte de départ ne doit pas clignoter avant « Reprendre ».
  La carte de départ dit « Ta musique est là. » : le tutoiement du reste de
  l'interface iOS remplace le « Votre » d'Android.
- **Les étagères** (Albums, Artistes, Titres, Playlists) portent leur compte
  et ouvrent la pastille correspondante de la Bibliothèque, qui change
  d'onglet.
- **La suggestion du jour** disparaît quand son morceau est déjà celui du
  module de lecture. Elle change à minuit sans relancement : le dépôt suit
  `NSCalendarDayChanged`, et `RootView` la relit au retour au premier plan,
  quel que soit l'onglet ouvert. C'est aussi `RootView` qui lui passe la
  bibliothèque et l'historique, même en mode serveur, où l'accueil n'est plus
  à l'écran. Rien ne se tire ni ne s'épingle avant la première lecture de
  l'historique : sur un historique vide qui n'est que l'attente, un morceau
  déjà écouté resterait « Jamais écouté » toute la journée. Seule l'épinglée
  du jour, qui ne le consulte pas, se montre pendant ce temps.
- **« Ajouts récents »** ne montre que les albums dont la date d'ajout se lit :
  un album sans date n'est pas récent, il serait seulement en fin de liste.
  *Tout voir* ouvre la pastille Albums.
- **« Écoutés récemment »** ne répète pas l'album de la carte « Reprendre ».
- **Les réglages sont un `Form`** (`sonicFormPage()`), poussé dans la pile de
  l'accueil, en trois sections : *Apparence* (Système, Clair, Sombre, gardé
  dans `UserDefaults` et posé sur les fenêtres par
  `overrideUserInterfaceStyle` — `preferredColorScheme(nil)` laissait le
  lecteur ouvert dans l'ancien thème),
  *Serveur* (« Compte » quand une session existe, sinon « Se connecter à un
  serveur » ; les deux passent la source en mode serveur) et *À propos* (la
  version). Pas de section *Son* pour l'instant. Comme l'écran Serveur, la
  page porte son titre en tête du formulaire, en DM Sans
  (`FormScreenTitle`) : la barre native, en ligne, garde le retour et ne
  reçoit le nom qu'une fois le titre passé dessous.
- **Accessibilité** : la pochette des cartes passe de 96 à 64 pt aux grandes
  tailles de texte, pour laisser la place aux titres ; aux tailles
  d'accessibilité, « Reprendre » et la suggestion du jour posent leur texte
  sous la pochette, le disque à droite de celle-ci — entre les deux, le
  texte se coupait au milieu d'un mot (§ 12) ; chaque bouton de
  lecture se nomme (« Reprendre … », « Écouter … ») ; seule la nappe des
  cartes s'anime, d'un fondu de couleur que « Réduire les animations »
  garde, comme dans le lecteur.

## 12. Validation sur simulateur

Étape 3 de § 9, faite le 11 décembre 2026 sur l'app réelle (pas la
galerie), au simulateur iPhone 17 Pro, iOS 27.2. **Aucune capture d'Android
n'existe sur ce Mac** : chaque écran a été confronté à la spec d'Android et,
quand elle ne suffisait pas, à son code (`app/src/main/java/app/waveflow/ui/`),
jamais à une image. Rien n'y a été mesuré des performances. L'iPad en était
exclu ; il est depuis hors de la cible (iPhone seul).

### Méthode

- **Données** fabriquées dans le dossier `Documents` du simulateur, jamais
  dans le dépôt : du silence AAC tagué, comme `LibraryScannerTests`, en
  trois jeux — dix-neuf titres sur cinq albums (dont un sans pochette et des
  invités en `feat.`) ; un seul titre ; et un jeu extrême de 1 031 titres
  (un album de 1 000 pistes, un titre d'une heure au nom de 140 caractères,
  un artiste et un album aussi longs, une pochette de 900 × 400, un fichier
  sans aucun tag, un sans artiste, un de trois secondes, du coréen, du
  japonais, du chinois, de l'arabe, du russe, du hindi et des emoji).
- **Conditions** posées comme un utilisateur : `simctl ui` pour l'apparence,
  la taille de texte et « Augmenter le contraste » ;
  `defaults write com.apple.Accessibility` suivi de la notification du
  système pour « Texte en gras », « Réduire les animations » et « Réduire la
  transparence ». Les états s'atteignent par `-SonicScreen` puis au toucher.
- **Les captures** ne sont pas dans le dépôt.

### Par écran

Sauf mention, chaque écran a été vu en clair et en sombre, aux tailles de
texte listées sous *Par condition*, sans défaut.

| Écran | Vu | Corrigé | Reste |
| --- | --- | --- | --- |
| Accueil vide, en lecture de la bibliothèque, sans historique (carte de départ), avec « Reprendre », avec « En écoute », avec la suggestion | les six états ; données extrêmes ; une seule entrée | « Reprendre » et la suggestion coupaient leurs mots aux tailles d'accessibilité : empilées (`e43c239`) ; empilée, « Reprendre » gardait sa nappe au centre d'une carte en ligne, sur le titre : centrée sur la pochette où qu'elle soit (`e4f4b34`), rendu en ligne inchangé ; « En écoute », de même disposition (pochette, texte, chevron), coupait son surtitre aux mêmes tailles : empilée, le chevron dans le coin (`64c2235`), et sa nappe passe au même fond, centrée sur la pochette — vue en `accessibility-extra-extra-extra-large`, en clair et en sombre (`d1ff50d`) ; la tuile du carrousel s'élargit aux mêmes tailles (`dfbf4d3`, *Décisions*, 1) | — |
| Bibliothèque : quatre pastilles, chaque tri, états vides | les tris de chaque pastille (Titre · Artiste · Ajout récent, Nom · Nombre de titres, aucun pour les playlists) ; vides ; 1 031 titres | lignes de titre coupées en plein mot aux tailles d'accessibilité (« Dough / nut ») : la durée passe sous le texte (`bc2b694`) ; grille d'albums à une colonne aux mêmes tailles (`0d28a9b`) ; « 1 031 titres » (`0303e95`, `14cd5ee`) | — |
| Pages d'album, d'artiste, de playlist | nappe, repli, lignes, mode édition et menu de la playlist (Renommer, Supprimer en rouge) ; nom de 110 caractères coupé à trois lignes ; pochette non carrée | les lignes, par `TrackRow` | — |
| Recherche : vide, sans résultat, avec résultats | les trois ; arabe ; bibliothèque vide | les lignes, par `TrackRow` | champ au-dessus du titre, gardé (*Décisions*, 4) ; aux tailles d'accessibilité, le champ natif s'affiche vide tant qu'il n'a pas le focus (focalisé, il montre la requête) — rendu d'iOS 27.2, pas de l'app |
| Lecteur plein écran | lecture, pause (pochette en retrait, « EN PAUSE »), disposition compacte dès `accessibility-medium` avec un titre d'une heure, « File » en fin de file | — | un mot plus long que la ligne (« déraisonnablement ») se coupe : inévitable sans césure |
| File | sheet native, « En cours », « À suivre · 18 morceaux » | — | — |
| Mini-lecteur | clair, sombre, données longues ; son texte s'arrête à la taille par défaut (§ 6) | — | — |
| Réglages | clair, sombre, `extra-small`, `accessibility-extra-extra-extra-large` ; repli pas à pas | grand titre natif en SF Pro : titre dans la page, en DM Sans (`33f5bae`) ; la marge haute de la première section d'un `Form` décalait le titre de 35 pt sous celui de la Bibliothèque et faisait entrer le nom dans la barre avant que le titre soit passé dessous : retirée (`84f59bb`) | — |
| Serveur sans session | formulaire vide (bouton grisé), adresse valide (bouton à l'accent, non touché), adresse sans hôte validée au clavier (alerte « Adresse »), source, clair et sombre | lignes laissées en SF Pro, site jumeau de `0356c49` : rôles de Sonic (`48b7c22`) ; titre dans la page, comme les Réglages (`33f5bae`) | l'état connecté n'a pas pu être vu (il demande une session) |
| Import | sélecteur de fichiers, clair et sombre : il suit le thème et l'accent | — | — |
| « Bibliothèque illisible » | **non atteint** dans l'app réelle : un `Documents` sans droits de lecture (`chmod 000`) donne « Aucune musique », le scanner rendant une liste vide sans erreur ; l'état n'est lu que dans le code | — | comportement de `Data/`, hors de cette passe |
| « Lecture de la bibliothèque… » | **non capturé** (il ne dure que le premier scan) ; lu dans le code | — | — |
| Menus de ligne, sheets | menu « ⋯ » (Ajouter à une playlist…, Voir l'album, Voir l'artiste), alerte « Nouvelle playlist », sheet « Ajouter à… » vide et avec une playlist | sheet : lignes en DM Sans, et nom d'une playlist dans l'accent (le style hiérarchique `.primary` d'un libellé de bouton y désigne la teinte) remis à l'encre, en seconde encre quand le morceau y est déjà (`98ec597`) | dans l'alerte, « Créer » inactif (nom vide) a l'air actif ; il ne fait rien — rendu du système |

### Par condition

- **Clair et sombre** : tous les écrans ci-dessus.
- **Dynamic Type** : `extra-small`, `large`, `accessibility-medium`,
  `accessibility-large` et `accessibility-extra-extra-extra-large` ; et
  `extra-extra-extra-large` pour l'accueil seulement, la taille où la
  pochette des cartes passe de 96 à 64 pt — « Reprendre » et la suggestion
  y restent en ligne, sans mot coupé. Les autres tailles n'ont pas été vues.
  Les défauts corrigés n'apparaissaient qu'aux tailles d'accessibilité.
- **Texte en gras** : accueil, titres, album, lecteur — DM Sans et Playfair
  prennent la graisse ajoutée (§ 3).
- **Réduire les animations** : le sillage du lecteur reste droit, et ondule
  de nouveau une fois le réglage retiré ; en pause, la pochette en retrait et
  « EN PAUSE » restent lisibles.
- **Réduire la transparence** : barre d'onglets, boutons de barre et
  mini-lecteur deviennent opaques d'eux-mêmes ; la piste du sillage reste
  lisible.
- **Augmenter le contraste** : seuls les contrôles natifs changent (boutons
  de barre et barre d'onglets). Les jetons de Sonic n'ont pas de variante à
  contraste renforcé ; leurs contrastes tiennent déjà l'AA (§ 4). Voir
  *Décisions*, 5.
- **VoiceOver** : relu dans le code, pas écouté — libellé de chaque bouton
  à icône (réglages, autre suggestion, options d'une ligne, réduire le
  lecteur, morceau suivant, trier par), bascules (`isToggle` et état),
  en-têtes (salut, titres d'écran et de section, surtitre de la
  suggestion), une ligne un arrêt et son menu un autre, disques nommés
  (« Reprendre … », « Écouter … »), valeurs dites en toutes lettres. Les
  dispositions empilées gardent l'ordre de lecture d'avant : le texte, puis
  le disque. **VoiceOver réel non vérifié** : ni écoute, ni
  `performAccessibilityAudit()` (les tests UI sont hors de la CI).
- **Données extrêmes** : noms longs coupés par « … » au bout de leur nombre
  de lignes, tags manquants (« sans-titre », « Album inconnu », « Artiste
  inconnu », « ? »), écritures non latines (DM Sans n'a pas leurs glyphes :
  la police du système les rend), emoji, durée d'une heure (« 1:02:05 »,
  « 1 h 02 »), une seule entrée (singuliers), 1 031 titres.

### Décisions

Les questions que la passe a soulevées, tranchées le 11 décembre 2026 :

1. **La tuile d'album aux tailles d'accessibilité** coupait son nom en plein
   mot (« Dough / nut ») : deux colonnes de 150 pt, ou 132 à 200 pt de
   carrousel, ne tiennent pas un mot de huit lettres à ces tailles. Android
   garde deux colonnes, mais sa police plafonne à 2×. La grille de la
   bibliothèque passe à des tuiles de 300 pt au moins, une colonne sur un
   iPhone (`LibraryGrid`, `0d28a9b`) ; la tuile du carrousel de l'accueil
   s'élargit aux mêmes tailles (`HomeLayout.tileWidth`, `dfbf4d3`).
2. **Les comptes** s'écrivent à la française, « 1 031 titres », les milliers
   séparés par une espace insécable (U+00A0) : `formatCount`, dans
   `Labels.swift`, sert les libellés de compte de l'interface — titres,
   albums, artistes, playlists, file, « Piste 2 sur 1 031 » (`0303e95`,
   `14cd5ee`) —, et le rapport d'un import en partie raté, « 3 importé(s),
   1 en échec. » (`RootView`, `171dc54`). Le nombre d'écoutes de la
   suggestion du jour (`Model/SuggestionLabels.swift`, `061459d`) suit la
   même règle par une copie, `Model/` n'important rien de l'interface ;
   `SuggestionLabelsTests` tient les deux égales (`f73d181`).
   L'espace *fine* insécable (U+202F), choisie d'abord, ne se voyait pas :
   DM Sans n'en a pas le glyphe, et la police de repli de CoreText la rend
   sans largeur (« 1031 » mesure 28,4 pt à 17 pt avec ou sans elle, 32,2 pt
   avec U+00A0) ; d'où l'espace insécable ordinaire, que DM Sans a. Android
   écrit encore « 1031 titres » : l'écart est à y reporter.
3. **Le titre de Réglages et de Serveur** est dans la page, en DM Sans, comme
   celui de la Bibliothèque et de la Recherche (`FormScreenTitle`,
   `33f5bae`). La barre native reste, pour le retour et le sélecteur de
   source.
4. **Le champ de recherche** reste au-dessus du titre « Recherche » : c'est
   la disposition native de `searchable`, gardée.
5. **« Augmenter le contraste »** : des variantes renforcées des jetons de
   Sonic sont une suite, à définir d'abord dans la spec d'Android.

### Hors de portée du simulateur

VoiceOver écouté, un appareil physique (rendu des polices, verre, haptique),
les performances, l'état connecté au serveur.

## 13. Catalogue distant

La vue Serveur de la spec d'Android, une fois connecté, sur iOS :

- **La source reste un mode** : `RootView` montre les onglets locaux *ou*
  l'écran du serveur, jamais les deux mêlés (RFC-003). L'écran du serveur
  est unique, sans barre d'onglets : une pile (`ServerCatalogScreen`) dont
  la racine porte le titre « Serveur », le champ de recherche et les
  pastilles Albums · Artistes · Playlists · Favoris. Sa pile (`[RemoteRoute]`) et sa pastille
  vivent dans `RootView`, comme celles des onglets ; une déconnexion la
  ramène à sa racine.
- **Des routes à part** : `RemoteRoute` et `openRemoteRoute`, pas des cas de
  plus dans `BrowseRoute` — les pages de l'appareil relisent la `Library`,
  celles-ci le catalogue. Une page d'album ou d'artiste porte le serveur
  d'où elle a été ouverte, et se ferme (« Session fermée… », « Cette page
  venait d'un autre serveur… ») plutôt que de demander son identifiant à un
  autre serveur.
- **Le champ de recherche est celui d'iOS**, dans le tiroir de la barre et
  toujours visible (`searchable`, `.navigationBarDrawer`) : sur Android
  c'est une surface de la page, mais sur iOS la barre de recherche est de
  la navigation (§ 1). Les résultats — titres, albums, artistes, une page
  de 50 au plus par sorte, sans pagination, comme Android — remplacent les
  listes dès la première lettre, après 300 ms sans frappe. **Écart**,
  gardé et à reporter sur Android : « Recherche sur le serveur… »
  s'affiche dès la frappe, délai compris ; Android montre « Aucun
  résultat » pendant ce délai, ce qui ment une fraction de seconde.
  La requête survit à un changement d'utilisateur sur le même serveur,
  où elle repart ; une déconnexion ou un autre serveur l'efface, champ
  compris, pour qu'un serveur ne reçoive jamais un texte tapé pour un
  autre.
- **Le compte est une page de la pile**, ouverte par le bouton de barre
  (`person.crop.circle`, l'icône de compte d'Android) : serveur,
  utilisateur, « Se déconnecter » et « Se déconnecter et effacer ses
  données » (D8 bis), deux boutons destructifs du `Form`. Le second passe
  par une confirmation native (`confirmationDialog`, le texte d'Android) ;
  son échec se dit dans une alerte de l'écran serveur, avec « Réessayer »,
  puisque la déconnexion a déjà refermé la page. La ligne « Compte » des
  réglages l'ouvre aussi, en passant en mode serveur.
- **La grille d'albums** est celle de la bibliothèque (`LibraryGrid`, une
  colonne aux tailles d'accessibilité), les artistes en lignes. La page
  suivante se demande quand une rangée parmi les cinq derniers éléments
  paraît (`CatalogPrefetch`, `PREFETCH_DISTANCE` d'Android) ; le pied dit
  « Chargement de la suite », ou l'échec et « Réessayer », sans effacer ce
  qui est déjà là. Une page pleine faite de doublons — le serveur a inséré
  une page d'éléments avant la zone lue — ne fait paraître aucune rangée :
  la suivante part d'elle-même, quatre pages sans nouveauté d'affilée au
  plus, puis la suite attend une rangée qui reparaît.
- **Les échecs se disent comme sur Android** : « Session expirée »,
  « Serveur injoignable », sinon « Le serveur n'a pas pu répondre. » —
  un album disparu du serveur (404) compris, avec « Réessayer ». Une
  recherche en échec n'a pas de « Réessayer » : la frappe suivante la
  relance. Une requête que le client abandonne de lui-même
  (`CancellationError` sans changement de compte) est un échec
  réessayable, jamais une attente sans fin.
- **Les pochettes sont celles du serveur** (`/artwork/{hash}`), partout où
  le catalogue en montre une : grille et lignes, recherche, en-tête des
  pages d'album et d'artiste, dont la nappe se teinte de la pochette comme
  celle d'un album de l'appareil. Elles s'affichent comme les pochettes
  locales — la pochette de secours, puis l'image une fois chargée, sans
  indicateur de chargement. Sans pochette, en échec ou devant une image
  illisible, la **pochette de secours** reste, sans message ; sa teinte
  vient du **titre**, comme `coverSeed` d'Android, et non de l'identifiant
  (décidé) — une même pochette pour un même album, de part et d'autre.
- **Les morceaux se jouent** : la page d'un album du serveur a « Lire » et
  « Aléatoire », et une piste touchée lance l'album à partir d'elle,
  allumée en accent comme la piste courante de l'appareil. Un titre touché
  dans la recherche se joue **seul**, comme sur Android. La page d'un artiste montre ses albums, l'année sous chaque
  tuile, **sans** « Lire » ni « Aléatoire », comme Android (décidé) : le
  serveur rend ses albums, pas ses pistes. Les albums où il n'est
  qu'invité (`appearsOn`) ne sont pas montrés, pas plus que sur Android
  (décidé : pas maintenant).
- **La lecture du serveur** suit les règles du lecteur de l'appareil :
  lecteur plein écran, mini-lecteur, écran verrouillé et commandes
  distantes. Le lecteur y nomme la source « Serveur » quand le morceau n'a
  pas d'album. Une file ne mêle jamais les deux sources : lancer l'une
  remplace l'autre. Le flux est l'**original**, sans transcodage ni réglage
  de qualité (décidé) ; un original qu'iOS ne sait pas lire (Opus dans
  Ogg) s'arrête comme un fichier local illisible, sans bloquer la file.
  L'écran verrouillé montre la pochette du serveur, celle des écrans du
  catalogue : tout de suite si elle est déjà chargée, sinon à son arrivée,
  jamais sur le morceau d'après ; sans pochette ou en échec, aucune, comme
  un morceau local sans pochette. Le lecteur de l'app (mini-lecteur, plein
  écran et sa nappe, file) la montre de même. Sous un autre compte que
  celui de la file, aucune pochette n'est demandée. Une écoute
  distante ne compte nulle part (décidé) : ni « Reprendre », ni « Écoutés
  récemment », ni la suggestion du jour, ni le serveur.
- **Le compte quitté** : à une déconnexion ou un changement de compte ou
  de serveur, le morceau du serveur en cours va au bout, puis la lecture
  s'arrête et la file se vide, même si l'on revient au même compte
  entre-temps ; « suivant » ou « précédent » la vident aussitôt (décidé).
  Ce dernier morceau se reprend et se parcourt sans nouveau ticket, et
  finit sans sa pochette, dans l'app comme à l'écran verrouillé. Aucun ticket ne part sous un autre compte que celui
  de la file.
- **Le mini-lecteur reste** côté serveur : ce qui joue peut venir de
  l'appareil, et le cacher obligerait à revenir aux onglets locaux pour
  mettre en pause.
  Sans barre d'onglets pour le porter, il se pose en bas de l'écran
  (`floatingMiniPlayer`, un `safeAreaInset`), dans le verre natif
  (`glassEffect(.regular.interactive())` en capsule) — le même que celui de
  `tabViewBottomAccessory`, pas un verre recréé. Le `TabView` local, lui, ne
  change pas d'identité (§ 10).
- **Les favoris et les notes** (D23 à D28 d'Android) : le verre natif sert
  leurs gestes, le contenu reste Sonic.
  - Le **cœur** de Now Playing est à droite du titre, au trait en
    deuxième encre, plein à l'accent en favori. « Noter… » vit dans
    **« Plus »** (`ellipsis`), à la place restée vide à droite de la barre
    du lecteur : c'est le menu des options de Now Playing d'Android. Sans
    rien à offrir — un fichier de l'appareil, un morceau d'un autre compte,
    une file orpheline —, la place reste vide.
  - La barre d'une page d'album ou d'artiste du serveur, une fois chargée,
    porte le cœur et l'étoile comme **boutons de barre natifs** (verre
    d'iOS 26, teinte d'accent quand ils sont allumés), à droite du retour.
  - Une ligne de piste du serveur a un **menu ⋮** (album, recherche,
    Favoris) : « Ajouter aux favoris » ou « Retirer des favoris »,
    « Noter… ». Pas de cœur sur la ligne, pas d'étoiles dans les listes.
  - « Noter… » est une **feuille native** (détentes moyenne et grande,
    bouton de fermeture du système) : le titre, la note dite en toutes lettres, cinq
    étoiles d'au moins 44 pt à l'accent, et « Touche la note en cours pour
    l'effacer. ». Le contenu défile.
  - La pastille **Favoris** est dans l'écran serveur, à côté d'Albums et
    Artistes — **écart** : Android la met dans la bibliothèque, après
    Playlists, mais sur iOS le serveur est un écran à part, sans les
    pastilles de l'appareil. Sections Titres, Albums, Artistes (titres de
    section de Sonic, lignes de la recherche) ; « Chargement… » ou « Fiche
    indisponible / Touche pour réessayer » tant que la fiche manque. Les
    fiches ne sont gardées qu'en mémoire, le temps de la session
    (**écart** : Android les range sur disque, par compte) : hors réseau,
    les lignes disent « Fiche indisponible ».
- **Un changement de compte repart de zéro** : `CatalogStore` suit le
  compte de la session (serveur et utilisateur, pas le jeton), vide listes,
  recherche et pages, puis relit la première page. Une réponse arrivée pour
  l'ancien compte est ignorée.

Vu au simulateur le 11 décembre 2026, sur la galerie (pas de vrai serveur) :
grille, chargement, échec de la première page et de la deuxième, catalogue
vide, artistes, recherche, page d'album (titre long sur plusieurs lignes,
invité en `feat.`), page d'artiste, artiste sans album, page du compte,
mini-lecteur côté serveur ; en clair et en sombre, et en
`accessibility-extra-extra-extra-large` (grille sur une colonne). La
pagination a été suivie jusqu'au 130ᵉ album par le mot `end`. **Non vu** :
l'appui sur « Réessayer » et le défilement au doigt, la ligne « Compte »
des réglages (elle demande une session), et tout l'écran contre un vrai
serveur.

Vu au simulateur le 12 décembre 2026, sur la galerie (`remote:<id>` lance
l'album comme son bouton « Lire ») : « Lire » et « Aléatoire » sur la page
d'album, la piste en cours à l'accent, le mini-lecteur sur le morceau du
serveur arrêté faute de vrai flux, la page d'artiste sans boutons ; en
clair et en sombre. **Non vu** : le lecteur plein écran et sa file, le
titre de la recherche joué seul (ils demandent un appui), l'écran
verrouillé, et un vrai flux du serveur.

Vu au simulateur le 13 décembre 2026, sur la galerie (`favorites`,
`nofavorites`, `personalloading`, `unreadable`, `cardsfail`, `rate`,
`nowplaying`), en clair et en sombre : la pastille Favoris prête, vide, en
lecture, illisible avec « Réessayer », et ses lignes sans fiche ; le cœur et
l'étoile allumés dans la barre d'une page d'album ; la feuille « Noter… » ;
le cœur et « Plus » du lecteur plein écran ; les deux boutons de la page
Compte. **Non vu** : le menu ⋮ d'une ligne de piste, la confirmation et
l'alerte de l'effacement (ils demandent un appui).
