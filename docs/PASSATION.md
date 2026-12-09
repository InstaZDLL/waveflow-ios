# Passation — waveflow-ios

État du chantier, lu **en entier** par chaque agent au démarrage. `CLAUDE.md` fait autorité sur l'architecture, les commandes, les conventions et les pièges du code ; ce document dit **où en est le travail** et comment il s'organise. Il est tenu par le coordinateur, et c'est le seul fichier qui se commite directement sur `main`.

## État de `main`

- `main` à `8fba727` (9 décembre 2026). Aucune PR ouverte, aucune issue ouverte.
- **Partie locale complète** : bibliothèque, albums, artistes, recherche, lecture avec file tenue à la main, playlists (création, renommage, suppression, ajout depuis n'importe quelle liste, glisser-déposer).
- **Source serveur, trois tranches fusionnées** : #20 (primitives : `ServerAddress`, `ServerError`, `PKCE`, `AuthClient`), #22 (`SessionStorage` dans le trousseau, `ServerConnection`), #23 (écran de connexion par `ASWebAuthenticationSession`, sélecteur de source). L'app sait se connecter et garder la session ; elle ne lit encore rien du serveur.
- **Sonic Editorial, phase 1 fusionnée** (#34) : jetons (`UI/Sonic/`), typographie DM Sans + Playfair, composants partagés (`UI/Components/`), palette posée sur les écrans existants sans changer leur mise en page, galerie Debug (`-SonicGallery <page>`). Spec des adaptations iOS : `docs/design/sonic-editorial-ios.md` ; la spec de référence reste celle d'Android (`../waveflow-android/docs/design/sonic-editorial.md`).
- **Outils** : Xcode 27.2, simulateurs iOS 26.5 et 27.2. Le harnais Linux est vert : 153 tests ; 230 sous Xcode.

### Avertissements de référence (build propre de `main`)

**Aucun** depuis #33 (9 décembre 2026), qui a corrigé les cinq apparus avec Xcode 27. Une branche n'en ajoute aucun : `checks.sh build` doit afficher `avertissements : 0`. Ceux des fichiers de test ne sortent qu'au build des cibles de test (`build-for-testing`, que fait `checks.sh`), pas au build de l'app seule.

## Feuille de route

1. ~~**Avertissements Xcode 27**~~ — fait : #33. La cible de déploiement reste iOS 26.5.
2. **Sonic Editorial**, la direction artistique d'Android V3 adaptée en SwiftUI, en quatre phases :
   - ~~fondations du design system~~ — fait : #34 ;
   - adaptation des écrans (accueil, bibliothèque, albums, playlists, lecteur, mini-lecteur) ;
   - validation visuelle sur simulateur : clair et sombre, accessibilité, comparaison avec Android V3 ;
   - seulement ensuite, le catalogue distant (point 3).

   Règles tranchées : le verre natif d'iOS 26 sert la navigation (barre d'onglets, barres de navigation, menus, sheets, popovers), jamais le contenu ; le mini-lecteur est Sonic avec un verre natif maîtrisé ; aucun Liquid Glass recréé à la main ; pas de repli avant iOS 26 (cible 26.5) ; Dynamic Type, VoiceOver, « Réduire les animations » et « Réduire la transparence » respectés. La spec iOS ne documente que les adaptations, sans recopier celle d'Android.

   Décisions **à faire remonter** : les chiffres tabulaires (DM Sans variable n'a pas de `tnum`, sur iOS comme sur Android : les durées changent de largeur) ; deux contrastes faux dans la spec Android (`ink` sur `canvas` en clair, 15,35:1 ; `ink3` sur `floating` en sombre, 4,6:1), à signaler à l'agent Android.
3. **Catalogue distant** (serveur WaveFlow v2.5 stable), en deux temps :
   - lecture seule sans audio : `/api/v2/libraries`, `/tracks`, `/albums`, `/artists`, `/search`. Exerce le client authentifié, le rafraîchissement sur 401 et la pagination sans toucher à `AVPlayer` ;
   - pochettes (`/artwork/{hash}`) et lecture (`stream?format=raw` avec en-tête `Bearer` — les tickets scellés sont réservés aux navigateurs).
4. **Synchronisation des données utilisateur** : `/sync/snapshot` → curseur → `/sync/changes` → ack. Le WebSocket n'est qu'un réveil, jamais une livraison d'état.

Décisions déjà prises : Authorization Code + PKCE par le navigateur système (aucun formulaire de mot de passe) ; sélecteur de source en tête d'écran, ni onglet en plus ni listes mêlées (RFC-003 interdit la fusion des catalogues tant que le rapprochement par empreinte n'existe pas).

Décisions **à faire remonter, pas à deviner** : la pagination (l'API pagine par `offset`/`limit`, 500 au plus, là où les écrans trient, regroupent et filtrent un tableau complet en mémoire) ; le mini-lecteur côté serveur (l'écran serveur est unique : ni onglets ni mini-lecteur).

## Vagues

| Vague | Cartes | État |
|---|---|---|
| 0 | Outillage : skill `wi-worker`, scripts, relecteur `wi-reviewer`, ce document | en cours |
| Sonic 1 | Fondations de Sonic Editorial (un ouvrier, slot 1) | fusionnée : #34 |

Issues hors vague : aucune.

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
5. Sur « PR N validé » de l'utilisateur : `bkt pr decline <n°> --repo waveflow-ios` (**jamais de merge sur Bitbucket**), puis `git push git@ssh.bitbucket.org:waveflow-groupe/waveflow-ios.git --delete <branche>`.
6. PR GitHub ; l'utilisateur fusionne.

La revue locale `coderabbit review --agent --use-credits` sur le diff exact reste due avant **chaque** push. Côté GitHub, CodeRabbit ne relit pas de lui-même (dépôt sous les 10 étoiles) : la case « Trigger review » de son commentaire, c'est l'utilisateur qui la coche s'il le veut. Une PR de revue Bitbucket ne fusionne jamais : elle se refuse. Les bumps Dependabot ne passent pas par ce circuit : CI verte sur GitHub, puis l'utilisateur fusionne. Ce document, seul commit permis sur `main`, se pousse sur `origin` **et** sur Bitbucket.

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
- **Une image remplie déborde de son cadre** si l'on rogne l'image elle-même : `scaledToFill` lui donne la taille remplie. Poser l'image en `overlay` d'un `Color.clear` qui prend le cadre, puis rogner (vu au simulateur sur la galerie, page `images`). L'ancien `ArtworkView`, encore utilisé par les écrans, a le même motif : à remplacer par `Artwork` en phase 2.
- **`sim.sh shot` juste après un lancement** peut rendre l'écran de lancement blanc, jugé stable à tort : reprendre une capture avant de conclure. Défaut d'outillage connu, à corriger.

## Conventions

Tout en français (commentaires, interface au tutoiement, commits, PR) ; identifiants et noms de tests en anglais. Commits conventionnels signés, sans aucune trace de l'outil. Branche + PR pour tout, sauf ce document. Détail dans `CLAUDE.md`.

## En suspens hors chantier

`main` n'a ni protection de branche ni `CODEOWNERS` : cela demande un accès admin, à l'utilisateur. Les workflows sont déjà taillés pour (jobs sautés plutôt que workflows filtrés).
