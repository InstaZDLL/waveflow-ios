import Foundation

/// Une écoute terminée d'un morceau du serveur, en attente d'être envoyée
/// (`POST /api/v2/scrobbles`, `submission: true`).
///
/// Les règles sont celles d'Android, N1 à N16 de
/// `../waveflow-android/docs/ecoutes-vers-le-serveur.md` ; ce qu'iOS en adapte
/// est dans `docs/ecoutes-vers-le-serveur-ios.md`. La première : une écoute
/// du serveur ne part **qu'au serveur**. Elle n'entre pas dans l'historique
/// de l'appareil (`PlayHistoryStore`), qui reste celui des fichiers.
///
/// Le compte est rangé champ par champ plutôt qu'en `CatalogAccount`, qui
/// n'est pas `Codable` : sa conformité ne se synthétise que dans son propre
/// fichier, et le catalogue n'a pas à la porter pour la file.
nonisolated struct PendingScrobble: Codable, Hashable, Sendable {

    /// Tiré une fois, quand l'écoute entre en file, et renvoyé à chaque
    /// essai dans `X-WaveFlow-Operation-Id` (N6) : une écoute que le serveur
    /// a reçue sans que la réponse revienne n'y compte pas deux fois.
    let operationID: UUID

    /// L'origine du serveur du compte qui a fait l'écoute.
    private(set) var server: URL

    private(set) var username: String

    /// L'identifiant du morceau sur ce serveur : un UUID (N2).
    let trackID: String

    /// L'instant de l'écoute, en millisecondes depuis l'époque Unix — l'unité
    /// de `played_at`, que le serveur compare à sa propre horloge.
    let playedAtMs: Int64

    /// Les essais que le serveur a refusés pour une raison qui compte (N8,
    /// N9).
    private(set) var failures: Int

    init(operationID: UUID = UUID(), account: CatalogAccount, trackID: String, playedAt: Date, failures: Int = 0) {
        self.operationID = operationID
        self.server = account.server
        self.username = account.username
        self.trackID = trackID
        self.playedAtMs = Int64((playedAt.timeIntervalSince1970 * 1000).rounded())
        self.failures = failures
    }

    /// Le compte qui a fait l'écoute, le seul vers qui elle part (N3).
    var account: CatalogAccount { CatalogAccount(server: server, username: username) }

    /// La même écoute, sous `account` tel que la session l'écrit — le même
    /// compte à la clé près : l'envoi la compare à la session telle quelle.
    func under(_ account: CatalogAccount) -> PendingScrobble {
        var copy = self
        copy.server = account.server
        copy.username = account.username
        return copy
    }

    fileprivate mutating func countFailure() {
        failures += 1
    }

    /// Le serveur n'émet que des UUID : un autre identifiant serait refusé à
    /// chaque essai, et ne part donc jamais — écoute ou signal (N2, N14).
    static func acceptsTrackID(_ id: String) -> Bool {
        UUID(uuidString: id) != nil
    }
}

/// La file des écoutes à envoyer, tous comptes confondus, la plus ancienne
/// d'abord (N5 à N10).
///
/// Une valeur sans stockage ni réseau, comme `WriteQueue` : `ScrobbleStore`
/// la range sur disque avant tout essai et décide de chaque réponse.
nonisolated struct ScrobbleQueue: Equatable, Sendable {

    /// N7 : mille écoutes de vingt secondes au moins, plus de cinq heures de
    /// musique sans réseau ; au-delà, les plus récentes restent.
    static let capacity = 1_000

    /// N9 : au dixième essai compté, l'écoute est abandonnée.
    static let maxFailures = 10

    private(set) var scrobbles: [PendingScrobble]

    init(_ scrobbles: [PendingScrobble] = []) {
        self.scrobbles = scrobbles
    }

    /// Ajoute `scrobble` en queue ; une écoute de plus que [capacity] fait
    /// sortir la plus ancienne, quel que soit son compte, comme la table
    /// d'Android.
    mutating func enqueue(_ scrobble: PendingScrobble) {
        scrobbles.append(scrobble)
        if scrobbles.count > Self.capacity {
            scrobbles.removeFirst(scrobbles.count - Self.capacity)
        }
    }

    /// La plus ancienne écoute de `account`, la prochaine à partir (N10).
    /// Celles des autres comptes attendent le leur (N3).
    ///
    /// Comparée à la clé du compte (D1), pas aux adresses brutes : une écoute
    /// notée sous `https://hôte:443` est celle d'une session rouverte sous
    /// `https://hôte`, et attendrait sinon pour toujours.
    func next(for account: CatalogAccount) -> PendingScrobble? {
        scrobbles.first { $0.account.storageKey == account.storageKey }
    }

    /// Retire l'écoute — reçue, ou abandonnée. Sans effet si elle n'y est
    /// plus : le plafond a pu la faire sortir pendant son envoi.
    mutating func remove(_ operationID: UUID) {
        scrobbles.removeAll { $0.operationID == operationID }
    }

    /// Compte un essai refusé ; au [maxFailures]-ième, l'écoute sort.
    ///
    /// - Returns: `true` si elle est abandonnée.
    @discardableResult
    mutating func countFailure(_ operationID: UUID) -> Bool {
        guard let index = scrobbles.firstIndex(where: { $0.operationID == operationID }) else { return false }
        scrobbles[index].countFailure()
        guard scrobbles[index].failures >= Self.maxFailures else { return false }
        scrobbles.remove(at: index)
        return true
    }
}

/// Quand signaler au serveur le morceau « en cours d'écoute »
/// (`submission: false`, N14).
///
/// Le portage de `SignalEnCours` d'Android, avec la règle qui remplace N17 :
/// depuis waveflow-server#511, une écoute n'efface plus l'état en cours, qui
/// expire seul à sa réception, plus la durée du morceau, plus 60 s. Une pause
/// le laisse donc expirer, et **chaque vraie reprise** le renvoie.
///
/// - Un morceau qui commence — chargé, ou rejoué par la répétition — est une
///   nouvelle occurrence : il part au début réel du son, pas au chargement.
/// - Une pause — celle qu'on demande, ou celle qu'impose le système — arme
///   le signal suivant ; elle n'envoie rien.
/// - Un retour en arrière dans le morceau — saut de la barre ou de l'écran
///   verrouillé, « précédent » qui rembobine — arme aussi le signal : l'état
///   posé au début expirerait avant la fin de la réécoute. Un saut en avant
///   n'arme rien : il raccourcit ce qui reste à jouer. Android a le même trou,
///   que ce portage ferme.
/// - Un tampon qui se vide en pleine lecture n'est pas une pause : la reprise
///   du son ne renvoie rien, même au-delà de 60 s d'attente (non traité).
///
/// Une valeur sans minuterie ni lecteur, que `PlaybackController` nourrit :
/// c'est ce qui la rend vérifiable sans simulateur. Un fichier de l'appareil
/// ne part jamais : il n'a pas d'identifiant côté serveur.
nonisolated struct NowPlayingCue: Sendable {

    /// Le morceau du serveur de l'occurrence en cours, `nil` pour un fichier
    /// de l'appareil ou sans morceau.
    private var track: RemoteTrack?

    /// Le prochain début du son envoie le signal.
    private var armed = false

    init() {}

    /// Un morceau commence ou recommence : il part au début réel de son son.
    mutating func trackStarted(_ track: QueueTrack?) {
        self.track = track?.remoteTrack
        armed = self.track != nil
    }

    /// Le lecteur est mis en pause : la reprise renverra le signal.
    mutating func paused() {
        armed = track != nil
    }

    /// La position revient en arrière dans le même morceau : le son qui joue
    /// à cet endroit renverra le signal, tout de suite en lecture, à la
    /// reprise en pause.
    mutating func rewound() {
        armed = track != nil
    }

    /// Le son joue.
    ///
    /// - Returns: le morceau à signaler, une fois par début du son ou par
    ///   reprise ; `nil` sinon.
    mutating func playing() -> RemoteTrack? {
        guard armed, let track else { return nil }
        armed = false
        return track
    }
}

/// Où partent les écoutes et le signal « en cours d'écoute » :
/// `POST /api/v2/scrobbles`.
///
/// `ScrobbleStore` parle à ce protocole et jamais au client HTTP : c'est ce
/// qui le laisse tourner sur `InMemoryScrobbleDestination` dans les tests et
/// la galerie. Le client réel est `CatalogClient` (`Server/ScrobbleClient.swift`),
/// avec ses règles de session.
///
/// Les refus sont des `ServerError` ; une redirection n'est jamais suivie et
/// lève `.redirected` ; un renouvellement de session qui échoue sans refus
/// lève `SessionUnavailable`. Une connexion qui n'est pas au compte visé —
/// avant l'envoi comme pendant — lève `CancellationError` sans rien envoyer.
@MainActor
protocol ScrobbleDestination: AnyObject {

    /// Envoie l'écoute terminée `scrobble`, avec son identifiant d'opération,
    /// sous son compte seulement (N3, N6). Rend la main sur un `204`.
    func submit(_ scrobble: PendingScrobble) async throws

    /// Signale que le morceau `trackID` vient de commencer à jouer sous
    /// `account`, sans date ni identifiant d'opération (N14), au mieux : ni
    /// renvoi, ni rejeu après un refus (N16). Le compte est comparé à la
    /// session avant tout renouvellement du jeton (N15).
    func announceNowPlaying(trackID: String, for account: CatalogAccount) async throws

    /// Demande au catalogue si le morceau `trackID` existe encore, sous
    /// `account` seulement, après qu'une écoute a reçu le `404` du serveur :
    /// ce même `404` dit aussi une route `/scrobbles` absente. Toute autre
    /// réponse qu'un `200` lisible ou que le `404` du serveur est levée.
    func trackPresence(trackID: String, for account: CatalogAccount) async throws -> TrackPresence
}

/// Ce que le catalogue dit d'un morceau dont l'écoute a reçu un `404`.
nonisolated enum TrackPresence: Equatable, Sendable {

    /// Il existe : c'est la route des écoutes qui manque.
    case present

    /// Le serveur ne le trouve plus : l'écoute n'a plus où aller.
    case gone
}
