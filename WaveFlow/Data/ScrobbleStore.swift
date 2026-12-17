import Foundation
import Observation

/// Ce qui prévient l'envoi des écoutes que le réseau est revenu (N12).
///
/// Un réveil seulement, jamais la preuve que le serveur répond : une tournée
/// part, et c'est sa réponse qui tranche. Le vrai est `NetworkReturnMonitor`
/// (`NWPathMonitor`), absent hors des plateformes d'Apple.
@MainActor
protocol NetworkReturnWatch: AnyObject {

    /// Commence à suivre le réseau ; `onReturn` est appelé à chaque retour —
    /// un réseau utilisable qui apparaît, autre que celui du moment ou le même
    /// après sa perte. L'état du départ n'est pas un retour.
    func start(_ onReturn: @escaping @MainActor () -> Void)

    func stop()
}

/// Ce qu'on retient d'un chemin du réseau pour reconnaître un retour : s'il
/// est utilisable, et les sortes d'interfaces que ses connexions peuvent
/// emprunter (`usesInterfaceType`).
///
/// Pas la première interface disponible : la liste peut garder le Wi-Fi en
/// tête pendant que le chemin passe au réseau mobile. `usesInterfaceType` ne
/// désigne pas pour autant l'interface qui porte le trafic — il peut en
/// nommer plusieurs, ou celles d'un tunnel : une bascule qui laisse le même
/// ensemble ne se voit pas. C'est un indice de retour, comme tout ce
/// réveil.
nonisolated struct NetworkPathState: Equatable, Sendable {

    /// Les sortes d'interfaces de `NWInterface.InterfaceType`, sans `Network`,
    /// absent du harnais Linux.
    enum Interface: CaseIterable, Sendable {
        case wifi, cellular, wiredEthernet, loopback, other
    }

    let usable: Bool
    let routes: Set<Interface>

    /// - Parameter uses: vrai si le chemin emprunte une interface de cette
    ///   sorte (`NWPath.usesInterfaceType`).
    init(usable: Bool, uses: (Interface) -> Bool) {
        self.usable = usable
        self.routes = Set(Interface.allCases.filter(uses))
    }
}

/// Reconnaît un retour du réseau dans la suite des chemins livrés (N12).
///
/// Un retour, c'est un chemin utilisable après un chemin qui ne l'était pas,
/// ou dont les interfaces possibles ont changé — le Wi-Fi qui prend la main
/// sur le réseau mobile, ou l'inverse. Le premier chemin livré, celui
/// du départ, n'en est pas un.
nonisolated struct NetworkReturnRule: Sendable {

    private var last: NetworkPathState?

    init() {}

    /// Retient `path` et dit s'il est un retour.
    mutating func receive(_ path: NetworkPathState) -> Bool {
        defer { last = path }
        guard let last, path.usable else { return false }
        return !last.usable || last.routes != path.routes
    }
}

/// Les écoutes des morceaux du serveur, mises en file sur l'appareil puis
/// envoyées au serveur, et le signal « en cours d'écoute ».
///
/// Les règles sont N1 à N18 d'Android (`../waveflow-android/docs/ecoutes-vers-le-serveur.md`),
/// N17 remplacée ; ce qu'iOS en adapte est dans
/// `docs/ecoutes-vers-le-serveur-ios.md`. Construit une fois par
/// `WaveFlowApp`, nourri par `PlaybackController` ([record(trackID:as:)],
/// [announceNowPlaying(_:)]) et tenu au courant du compte de la session par
/// `RootView` ([update(account:)]), comme `PersonalDataStore`.
///
/// - **La file** : chaque écoute entre sur disque avant son premier essai
///   (N5), sous le compte de son morceau (N3). Elle ne part que vers ce
///   compte, quand sa session est ouverte : une file orpheline ou un compte
///   quitté gardent leurs écoutes jusqu'à son retour.
/// - **L'envoi** ([flush()]) : une tournée à la fois, la plus ancienne
///   d'abord, et le premier échec l'arrête (N10). La suivante attend de 30 s
///   à 30 min (N11), ou part plus tôt sur un réveil : une écoute notée, une
///   session ouverte, le lancement, le retour au premier plan, ou le retour
///   du réseau pendant l'attente (N12).
/// - **Le signal** ([announceNowPlaying(_:)]) : sans file ni second essai,
///   un seul en vol (N16, N18).
///
/// L'envoi vit dans l'application (N13) : iOS la suspend en arrière-plan hors
/// lecture, et ce qui reste en file repart au lancement suivant ou au retour
/// au premier plan.
///
/// Sans SwiftUI ni réseau : il s'éprouve dans le harnais Linux, sur
/// `InMemoryScrobbleDestination` et un `ScrobbleFile` temporaire.
///
/// Observable seulement pour entrer dans l'environnement de `RootView` :
/// aucun écran ne montre la file, d'où l'état entier en
/// `@ObservationIgnored`.
@Observable
@MainActor
final class ScrobbleStore {

    /// Le compte de la session, `nil` sans session.
    @ObservationIgnored private(set) var account: CatalogAccount?

    @ObservationIgnored private let destination: any ScrobbleDestination
    @ObservationIgnored private let storage: any ScrobbleStorage
    @ObservationIgnored private let network: (any NetworkReturnWatch)?
    @ObservationIgnored private let retryPause: (Duration) async throws -> Void
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let clock: () -> ContinuousClock.Instant

    /// La file telle qu'elle est sur disque ; `nil` tant qu'elle ne s'est pas
    /// lue — rien ne l'écrit alors, pour ne jamais remplacer à l'aveugle une
    /// file qu'on n'a pas su lire.
    @ObservationIgnored private var stored: ScrobbleQueue?

    // Les boucles en cours. Lues par les tests pour attendre leur fin.
    @ObservationIgnored private(set) var flushTask: Task<Void, Never>?
    @ObservationIgnored private(set) var retryTask: Task<Void, Never>?
    @ObservationIgnored private var flushAgain = false

    /// L'attente après le prochain échec (N11).
    @ObservationIgnored private(set) var retryDelay = ScrobbleStore.minRetryDelay

    /// Après une route `/scrobbles` absente, le compte (sa clé) et l'échéance
    /// du délai en cours : d'ici là, les réveils de N12 ne relancent rien
    /// pour lui. Sinon chaque écoute notée — toutes les quelques minutes
    /// pendant l'écoute — vaudrait un envoi et une vérification à un serveur
    /// qui ne connaît pas la route. Seuls la fin de l'attente, l'ouverture
    /// d'un compte et le lancement (l'état ne vit qu'en mémoire) la lèvent.
    ///
    /// Mesurée sur une horloge monotone, jamais à l'heure murale : une
    /// horloge réglée en avant laisserait passer un réveil avant le délai,
    /// réglée en arrière ferait attendre au-delà. Consommée au début de chaque
    /// tournée, et reposée seulement par une tournée qui trouve encore la
    /// route absente : aucune échéance ne survit à la tournée qui la suit, ni
    /// donc à l'attente qui l'annonçait.
    @ObservationIgnored private(set) var quietUntil: (key: String, deadline: ContinuousClock.Instant)?

    /// Un compte s'est ouvert pendant la tournée : elle ne pose pas
    /// d'échéance, la reconnexion l'a levée avant qu'elle finisse.
    @ObservationIgnored private var quietLiftedDuringRound = false

    /// Le réseau est suivi : de la première écoute envoyée d'une tournée
    /// jusqu'à une file vide ou une session bloquée (N12).
    @ObservationIgnored private(set) var isWatchingNetwork = false

    /// Le réseau est revenu pendant l'envoi en cours.
    @ObservationIgnored private var networkReturned = false

    /// Les signaux « en cours d'écoute » partis et pas encore finis (N18).
    @ObservationIgnored private var announcements: [UUID: Task<Void, Never>] = [:]

    /// N11 : l'attente après un échec double de 30 s à 30 min.
    static let minRetryDelay = Duration.seconds(30)
    static let maxRetryDelay = Duration.seconds(30 * 60)

    /// - Parameter retryPause: l'attente d'avant une nouvelle tournée, après
    ///   un échec. Elle doit lever `CancellationError` quand sa tâche est
    ///   annulée, comme `Task.sleep` : un réveil l'interrompt.
    /// - Parameter now: l'heure murale, celle de `played_at`.
    /// - Parameter clock: l'horloge monotone de l'échéance d'une route
    ///   absente — `ContinuousClock`, celle de `Task.sleep`, qui court aussi
    ///   pendant la veille de l'appareil.
    init(
        destination: any ScrobbleDestination,
        storage: any ScrobbleStorage,
        network: (any NetworkReturnWatch)? = nil,
        retryPause: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping () -> Date = { Date() },
        clock: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
    ) {
        self.destination = destination
        self.storage = storage
        self.network = network
        self.retryPause = retryPause
        self.now = now
        self.clock = clock
    }

    /// Les écoutes en attente, tous comptes confondus, la plus ancienne
    /// d'abord. Pour les tests.
    var pending: [PendingScrobble] { queue()?.scrobbles ?? [] }

    // MARK: - Compte

    /// Le compte de la session courante, ou `nil` sans session. Son ouverture
    /// relance une tournée (N12) ; le même compte ne fait rien — c'est ce
    /// qu'est un jeton rafraîchi. Une déconnexion ne vide rien (N3).
    func update(account next: CatalogAccount?) {
        guard next != account else { return }
        account = next
        // Une reconnexion peut viser un serveur mis à jour : l'échéance d'une
        // route absente tombe.
        quietUntil = nil
        if flushTask != nil { quietLiftedDuringRound = true }
        if next != nil { flush() }
    }

    // MARK: - Écoutes

    /// Note une écoute terminée du morceau `trackID` du serveur, faite à
    /// l'instant sous `account` — le compte de la file, sous lequel son flux a
    /// été ouvert (N3) —, puis relance l'envoi (N12).
    ///
    /// Le compte n'a pas à être ouvert : une file orpheline joue son morceau
    /// jusqu'au bout, et l'écoute attend le retour de son compte, comme le
    /// signet de la même piste (D18).
    ///
    /// - Returns: `false` pour un identifiant qui n'est pas un UUID (N2), ou si
    ///   la file ne s'écrit pas — l'écoute est alors perdue pour le serveur,
    ///   pas la lecture.
    @discardableResult
    func record(trackID: String, as account: CatalogAccount) -> Bool {
        guard PendingScrobble.acceptsTrackID(trackID), var queue = queue() else { return false }
        queue.enqueue(PendingScrobble(account: account, trackID: trackID, playedAt: now()))
        // Sur disque avant le premier essai (N5).
        do {
            try storage.save(queue.scrobbles)
        } catch {
            return false
        }
        stored = queue
        flush()
        return true
    }

    // MARK: - Envoi

    /// Relance une tournée sans attendre (N12). Interrompt l'attente qui
    /// suit un échec ; pendant une tournée, en relance une autre à sa fin.
    func flush() {
        // Un serveur sans route : les réveils attendent l'échéance, et
        // l'attente en cours continue.
        guard !isQuiet else { return }
        startFlush()
    }

    /// L'échéance d'une route absente tient encore pour le compte ouvert.
    private var isQuiet: Bool {
        guard let quietUntil, let account, quietUntil.key == account.storageKey else { return false }
        return clock() < quietUntil.deadline
    }

    private func startFlush() {
        retryTask?.cancel()
        retryTask = nil
        if flushTask != nil {
            flushAgain = true
            return
        }
        flushTask = Task { await runFlushes() }
    }

    /// Comment finit une tournée.
    private enum RoundOutcome {

        /// Plus rien à envoyer pour le compte ouvert.
        case emptied

        /// Pas de session, ou la session refuse : on attend un réveil.
        case blocked

        /// Le serveur n'a pas pris l'écoute de tête : nouvelle tournée après
        /// l'attente.
        case failed

        /// La route `/scrobbles` manque, la piste existant au catalogue :
        /// nouvelle tournée après l'attente, et aucun réveil avant.
        case routeMissing
    }

    private func runFlushes() async {
        var outcome = RoundOutcome.emptied
        repeat {
            flushAgain = false
            quietLiftedDuringRound = false
            // La tournée consomme l'échéance : seule une route encore absente
            // la repose.
            quietUntil = nil
            let roundAccount = account
            outcome = await sendRound()
            if outcome == .routeMissing, !quietLiftedDuringRound, let roundAccount {
                quietUntil = (roundAccount.storageKey, clock().advanced(by: retryDelay))
            }
            // Un réveil reçu pendant une tournée qui a trouvé la route absente
            // attend l'échéance comme les autres.
        } while flushAgain && !isQuiet
        flushTask = nil
        guard outcome == .failed || outcome == .routeMissing else {
            // L'application ne tient pas de suivi du système pour une file
            // vide ou une session qui refuse (N12).
            stopWatchingNetwork()
            return
        }
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, Self.maxRetryDelay)
        // Le réseau revenu pendant la requête qui vient d'échouer : la
        // requête est peut-être partie sur celui d'avant (N12).
        if networkReturned, !isQuiet {
            networkReturned = false
            return flush()
        }
        networkReturned = false
        retryTask = Task { [retryPause] in
            do {
                try await retryPause(delay)
            } catch {
                return
            }
            // Annulée entre la fin de l'attente et sa reprise : une tournée
            // l'a remplacée. Garde non éprouvée, comme celle de
            // `PersonalDataStore` : la course tient entre deux tours du main
            // actor.
            guard !Task.isCancelled else { return }
            self.retryTask = nil
            // L'attente fait foi : la tournée qui part consomme l'échéance.
            self.startFlush()
        }
    }

    /// Envoie les écoutes du compte ouvert, la plus ancienne d'abord, jusqu'à
    /// vider sa file ou au premier échec (N10).
    private func sendRound() async -> RoundOutcome {
        while true {
            // Une écoute ne part que vers le compte qui l'a faite (N3).
            guard let account else { return .blocked }
            guard let queue = queue() else { return .failed }
            guard let scrobble = queue.next(for: account) else { return .emptied }

            watchNetwork()
            do {
                try await destination.submit(scrobble.under(account))
            } catch {
                switch Self.outcome(of: error) {
                case .blocked:
                    return .blocked
                case .stays:
                    return .failed
                case .abandoned:
                    // 409 `conflict` : la renvoyer n'y changerait rien.
                    update { $0.remove(scrobble.operationID) }
                    retryDelay = Self.minRetryDelay
                    continue
                case .checkTrack:
                    switch await trackOutcome(of: scrobble, under: account) {
                    case .abandoned:
                        update { $0.remove(scrobble.operationID) }
                        retryDelay = Self.minRetryDelay
                        continue
                    case .blocked:
                        return .blocked
                    case .routeMissing:
                        return .routeMissing
                    // La réponse ne tranche pas : la tournée s'arrête, et la
                    // suivante attend son délai.
                    case .stays, .counted, .checkTrack:
                        return .failed
                    }
                case .counted:
                    update { $0.countFailure(scrobble.operationID) }
                    return .failed
                case .routeMissing:
                    // Seule la vérification de la piste le conclut.
                    return .routeMissing
                }
            }
            update { $0.remove(scrobble.operationID) }
            retryDelay = Self.minRetryDelay
        }
    }

    /// Ce qu'un échec décide de l'écoute : le tableau de N8.
    private enum FailureOutcome {

        /// Elle reste, sans essai compté, jusqu'à un réveil.
        case blocked

        /// Elle reste, sans essai compté ; nouvelle tournée après l'attente.
        case stays

        /// Elle sort de la file.
        case abandoned

        /// Elle reste, un essai compté (N9).
        case counted

        /// Le `404` du serveur : la piste a disparu, ou la route manque — le
        /// catalogue tranche.
        case checkTrack

        /// La piste existe : c'est la route qui manque. Elle reste, sans essai
        /// compté, et les réveils attendent l'échéance.
        case routeMissing
    }

    /// Ce que décide la vérification au catalogue du morceau de `scrobble`,
    /// sous `account`, après le `404` de son envoi.
    ///
    /// Décision de l'utilisatrice : dans le doute, l'écoute reste. Seul le
    /// `404` du catalogue la fait sortir ; une piste présente dit que la
    /// route `/scrobbles` manque, et l'écoute attend, sans essai compté. Une
    /// vérification à la fois — la tournée en cours —, jamais sous un autre
    /// compte : le client lève alors `CancellationError`.
    private func trackOutcome(of scrobble: PendingScrobble, under account: CatalogAccount) async -> FailureOutcome {
        do {
            switch try await destination.trackPresence(trackID: scrobble.trackID, for: account) {
            case .gone: return .abandoned
            case .present: return .routeMissing
            }
        } catch {
            switch error {
            // Une autre session, une déconnexion, un refus : comme pour
            // l'envoi, l'écoute attend sa session.
            case is CancellationError, ServerError.unauthorized, ServerError.forbidden: return .blocked
            // Pas de réseau, 429, 5xx : la vérification se refera au délai
            // suivant. Tout le reste — 404 sans code, redirection, corps
            // illisible, session indisponible — ne tranche pas : l'écoute
            // reste par précaution.
            default: return .stays
            }
        }
    }

    private static func outcome(of error: any Error) -> FailureOutcome {
        switch error {
        // Une autre session, une déconnexion, ou un 401 refusé encore après
        // son renouvellement, un 403 : l'écoute attend sa session.
        case is CancellationError: .blocked
        case ServerError.unauthorized, ServerError.forbidden: .blocked
        // Le 404 du serveur dit la piste disparue ou la route absente : le
        // catalogue tranche ([trackOutcome]).
        case ServerError.notFound: .checkTrack
        // L'identifiant d'opération sert déjà à autre chose. Jamais sur le
        // 409 seul : un code inconnu ou `cursor_expired` tombent avec les
        // échecs comptés.
        case ServerError.operationConflict: .abandoned
        // Un 404 sans le code `not_found` du serveur — un relais, un serveur
        // sans la route — ne parle pas de la piste : l'écoute reste, sans
        // essai compté, comme une redirection (écart à N8).
        case ServerError.unexpected(status: 404, _): .stays
        // 429, 503, et 502 ou 504 d'un relais qui ne joint pas le serveur.
        case let error as ServerError where error.isRetriable: .stays
        // Une redirection n'est jamais suivie, ni une écoute remise : le
        // serveur ne l'a pas vue, et elle n'y est pour rien.
        case ServerError.redirected: .stays
        // La session n'a pas pu être obtenue sans être refusée : l'écoute
        // n'est pas partie.
        case is SessionUnavailable: .stays
        // Un 2xx qui n'est pas le 204 attendu — la page d'un relais — ou un
        // 3xx rendu tel quel : rien ne dit que le serveur l'a reçue.
        case ServerError.unexpected(let status, _) where (200..<400).contains(status): .stays
        // Pas de réseau, serveur éteint, coupure : une semaine sans réseau ne
        // perd aucune écoute (N9).
        case is URLError: .stays
        // 500, 400, 422 — une horloge en avance de plus de cinq minutes, que
        // le temps résout —, réponse illisible.
        default: .counted
        }
    }

    // MARK: - Réseau

    /// Ouvre le suivi du réseau s'il ne l'est pas, puis oublie les retours vus
    /// jusque-là : seul compte un réseau qui revient pendant cette requête-ci
    /// ou pendant l'attente qui la suit (N12).
    private func watchNetwork() {
        if !isWatchingNetwork, let network {
            isWatchingNetwork = true
            network.start { [weak self] in self?.networkDidReturn() }
        }
        networkReturned = false
    }

    private func stopWatchingNetwork() {
        guard isWatchingNetwork else { return }
        isWatchingNetwork = false
        network?.stop()
    }

    /// Pendant l'attente, une tournée part ; pendant une requête, elle partira
    /// si celle-ci échoue.
    private func networkDidReturn() {
        guard isWatchingNetwork else { return }
        if retryTask != nil {
            flush()
        } else if flushTask != nil {
            networkReturned = true
        }
    }

    // MARK: - En cours d'écoute

    /// Signale que `track` vient de commencer à jouer (N14), sous son compte
    /// (N15).
    ///
    /// Un seul signal en vol (N18) : celui-ci annule ceux qui courent encore,
    /// et ne part qu'une fois **tous** finis — un signal annulé pendant qu'il
    /// attend son prédécesseur finit aussitôt, et ne doit pas laisser passer
    /// le suivant avant ce prédécesseur. Seul l'envoi s'annule : un
    /// renouvellement du jeton en cours va à son terme, `ServerConnection` le
    /// menant hors de la tâche de l'appelant.
    ///
    /// Au mieux (N16) : un échec — injoignable, refus, panne, redirection —
    /// n'a pas de suite. L'état en cours expire seul sur le serveur, et le
    /// prochain début ou la prochaine reprise le reposent.
    func announceNowPlaying(_ track: RemoteTrack) {
        let previous = Array(announcements.values)
        withdrawNowPlaying()
        guard PendingScrobble.acceptsTrackID(track.song.id) else { return }
        let id = UUID()
        announcements[id] = Task { [destination] in
            defer { self.announcements[id] = nil }
            for announcement in previous { await announcement.value }
            guard !Task.isCancelled else { return }
            try? await destination.announceNowPlaying(trackID: track.song.id, for: track.account)
        }
    }

    /// Le signal encore en vol est périmé : un autre morceau commence, ou la
    /// file se vide. Un fichier de l'appareil ne remplace rien sur le
    /// serveur, mais rend tout de même périmé celui du morceau quitté.
    func withdrawNowPlaying() {
        announcements.values.forEach { $0.cancel() }
    }

    /// Les signaux partis ou en attente de leur prédécesseur, pas encore
    /// finis — point d'accroche des tests.
    var announcementsInProgress: Int { announcements.count }

    /// Attend la fin des signaux en vol — point d'accroche des tests.
    func waitForAnnouncements() async {
        while let announcement = announcements.values.first {
            await announcement.value
        }
    }

    // MARK: - Stockage

    /// La file, lue du disque à la première demande — et de nouveau tant
    /// qu'elle ne s'est pas lue.
    private func queue() -> ScrobbleQueue? {
        if let stored { return stored }
        guard let scrobbles = try? storage.load() else { return nil }
        let queue = ScrobbleQueue(scrobbles)
        stored = queue
        return queue
    }

    /// Change la file et l'écrit.
    ///
    /// Une écriture refusée laisse la mémoire en avance sur le disque : une
    /// écoute reçue y resterait, et repartirait au lancement suivant avec son
    /// identifiant d'opération — le serveur la reconnaîtrait (N6). Un essai
    /// compté perdu n'en coûte qu'un de plus.
    private func update(_ change: (inout ScrobbleQueue) -> Void) {
        guard var queue = queue() else { return }
        change(&queue)
        stored = queue
        try? storage.save(queue.scrobbles)
    }
}
