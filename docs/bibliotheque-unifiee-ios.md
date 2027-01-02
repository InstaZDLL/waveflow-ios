# La bibliothèque unifiée, côté iOS

La spec qui fait foi est celle d'Android :
[`docs/bibliotheque-unifiee.md`](https://github.com/InstaZDLL/waveflow-android/blob/main/docs/bibliotheque-unifiee.md),
règles U1 à U24 et C1 à C7. Ce document ne dit que ce qu'iOS en adapte, et
pourquoi. Une règle qui n'y figure pas s'applique telle quelle, une fois son lot
fait.

## Les lots

| Lot | Ce qu'il apporte | État |
|---|---|---|
| L1, le tri commun | `SharedSort`, les ordres du bureau et d'Android | fait |
| L2, la copie du catalogue et sa relève automatique, sans écran | U13 à U15, C1 à C7 | fait |
| L3, le relevé sur le forfait : estimation, accord, plafond, sans écran | U14, Q8 à Q14 | fait |
| L4, le filtre et les listes mêlées | | à faire |
| L5, la recherche | | à faire |
| L6, l'écran Serveur disparaît | | à faire |

Un choix du mainteneur s'écarte d'Android (U23) : une fois tout livré, **l'écran
Serveur disparaît**. Les playlists du serveur passent sous celles de l'appareil
dans la pastille Playlists, les Favoris deviennent une pastille de la
Bibliothèque, la connexion et le compte vont dans les Réglages, et le bouton de
bascule s'en va. Rien ne quitte l'écran Serveur avant d'avoir sa place ailleurs.

## La copie du catalogue (L2)

Rien ne la montre encore. Elle se tient à jour seule, dès qu'un compte est
ouvert.

### SQLite, et non SwiftData (C1)

Le reste de l'app range ses données par SwiftData. La copie ne s'y prête pas :
elle se remplit et se publie par dizaines de milliers de lignes, hors du fil
principal, par des requêtes qui comparent deux tables. `SQLiteCatalogCopyRepository`
emploie le SQLite du système, sans dépendance.

- Le fichier est `Application Support/CatalogCopy/CatalogCopy.sqlite`, son
  dossier exclu des sauvegardes. Pas `Caches`, que le système vide sans prévenir.
- Aucune migration : un fichier illisible, ou dont les tables ne sont pas mot
  pour mot celles de l'app, se supprime et se recrée vide. Changer une table
  suffit, sans numéro de version.
- Ce qui s'efface s'écrase (`secure_delete`), et le journal se vide à
  l'effacement d'un compte ; celui du dernier compte emporte le fichier.

### L'effacement d'un compte

Il passe par `PersonalDataStore.eraseData(of:openings:)`, comme le reste. Deux
bases, donc deux écritures : si l'une refuse, l'autre s'efface quand même, et
l'effacement entier se reprend (D8 ter). L'époque de la copie est tenue par son
dépôt, sous le verrou de ses écritures (`CatalogCopyLease`) : une page lue avant
l'effacement ne s'écrit jamais après lui.

### Ce qu'est un réseau facturé (U14)

Android demande au système si le réseau est « facturé ». iOS le dit en deux
mots : « cher » (`isExpensive` : cellulaire, partage de connexion) et « mode
données réduites » (`isConstrained`, que l'utilisateur pose sur un Wi-Fi). L'un
ou l'autre suffit.

Hors d'un accord (L3, plus bas), chaque page d'un relevé complet refuse en plus ces réseaux dans sa propre
requête (`allowsExpensiveNetworkAccess`, `allowsConstrainedNetworkAccess`) : le
réseau peut changer entre le dernier regard et l'envoi. Ce refus
(`MeteredNetworkRefused`) n'est pas une panne. Le flux d'événements et les
relectures partent sur tout réseau.

### Le retour au premier plan (C7)

Sur Android, le processus continue en arrière-plan. Hors lecture, iOS suspend
l'app et coupe ses requêtes : le relevé s'arrête, et sa page en vol échoue. Un
retour d'arrière-plan vaut donc un autre réseau (`CatalogCopyOccasion`) : le relevé reprend à la
ligne où il en était, et une panne se retente. Il ne relance pas de relève par
le flux à lui seul ; revenir **sur la Bibliothèque** l'ouvre, au seuil de quinze
minutes de U14. Le centre de contrôle ou une alerte, qui ne suspendent rien, ne
comptent pas pour un retour.

Hors lecture, un relevé n'avance donc que l'app ouverte. Une tâche d'arrière-plan
(`BGProcessingTask`) est possible plus tard ; rien ne l'exige, le relevé se
reprenant.

### Ce que la copie ne garde pas

Le ReplayGain, qu'iOS n'emploie pas encore. L'ajouter est une colonne de plus,
donc une base recréée et un relevé complet.

## Le relevé sur le forfait (L3)

`CatalogCopyStore.surveyNow()` est « Relever maintenant » : il estime, puis pose
une demande dans l'état (`surveyRequest`), que `accept(_:)` ou `decline(_:)`
reçoivent telle quelle. L'estimation, l'accord, le plafond et la taille des pages
sont ceux d'Android (Q8 à Q14) ; les calculs sont dans `CatalogSurveyVolume`,
l'accord dans `CatalogSurveyConsent`. Aucun écran ne l'appelle encore : le bouton
et la confirmation viennent avec L4.

### Compter les octets du forfait

Android compte les octets compressés un à un, pendant qu'ils arrivent.
`URLSession` ne montre à l'app que des octets déjà décompressés,
`countOfBytesReceived` compris ; seules les métriques de la tâche, livrées à sa
fin, disent ce qui est passé sur le réseau (mesuré : 481 987 octets reçus pour
2 688 890 montrés). Deux conséquences :

- **Le transfert se compte requête par requête** (`ResponseMeter`), échec
  compris. Une requête partie sur un réseau facturé compte en entier, même si le
  réseau change avant la fin de sa réponse ; partie sur un réseau libre, elle ne
  compte pas. Le plafond se vérifiant entre deux pages (Q12), il n'en demande pas
  plus. L'estimation, elle, compte toutes ses requêtes : si un réseau libre
  arrive pendant qu'elle court, le relevé part aussitôt après et sa demande se
  retire.
- **Le budget d'un Mo de l'estimation (Q14) borne des octets décompressés.** Rien
  d'autre ne se voit en route, et ils sont toujours plus nombreux que ceux du
  réseau : le budget n'est donc jamais dépassé, mais une réponse peut s'arrêter
  plus tôt que sur Android. Il faudrait des milliers de dossiers dans une
  bibliothèque pour que son nombre de titres manque à la demande.

### Une page qui refuse le forfait, même sous un accord

Partie sur un réseau libre, une page de 500 lignes n'a pas été taillée pour le
forfait. Android la coupe si le réseau devient facturé en route ; sur iOS, la
requête refuse elle-même ce réseau, et la page se redemande à la bonne taille.

### Ce qu'un flux en panne ne bloque pas

« Relever maintenant » oublie la panne affichée. Si elle emportait une relève par
le flux, celle-ci revient à la prochaine ouverture de la Bibliothèque, sans
attendre les quinze minutes ; Android attend le seuil.
