import Foundation
import Observation

/// Où en est la copie du catalogue du compte ouvert (U13).
nonisolated struct CatalogCopyState: Equatable, Sendable {

    /// Une bibliothèque du compte, telle que l'avis de la Bibliothèque la dit.
    struct Library: Equatable, Sendable {
        let id: String
        let name: String
        /// Faux tant qu'aucun relevé n'a abouti : rien d'elle ne se montre.
        let hasCopy: Bool
        let needsSurvey: Bool
        /// Trois essais n'ont pas suffi : elle attend la prochaine relève (U15).
        let isPaused: Bool
    }

    enum Activity: Equatable, Sendable {
        case idle, events, survey

        /// Ce qui précède une confirmation.
        case estimate
    }

    enum Failure: Equatable, Sendable {
        /// Le serveur ne se joint pas, ou a répondu ce qu'on ne sait pas lire.
        case server
        /// L'appareil refuse de lire ou d'écrire la copie.
        case device
    }

    /// `nil` sans session.
    var account: CatalogAccount?

    /// `nil` tant que la base ne les a pas rendues.
    var libraries: [Library]?

    var link = NetworkLink.absent
    var activity = Activity.idle
    var failure: Failure?

    /// La confirmation qui attend une réponse.
    var surveyRequest: CatalogSurveyRequest?

    /// Vrai tant qu'un relevé accepté n'a pas abouti.
    var isUnderAgreement = false

    /// Vrai si « Relever maintenant » a de quoi servir (Q8, Q11) : un relevé
    /// complet attend un réseau non facturé, et l'appareil en a un, facturé.
    var canSurveyNow: Bool {
        link == .metered
            && libraries?.contains(where: \.needsSurvey) == true
            && surveyRequest == nil
            && !isUnderAgreement
            && activity != .estimate
    }
}

/// Le moment où une requête part : le réseau, et le nombre de retours de
/// l'application d'arrière-plan.
///
/// Une panne ne se retente d'elle-même que sous une autre occasion (C7).
/// Android ne compte que le réseau ; iOS suspend l'application et coupe ses
/// requêtes en vol, ce qui n'est pas plus une panne du serveur.
nonisolated struct CatalogCopyOccasion: Equatable, Sendable {
    var link = NetworkLinkState()
    var returns = 0
}

/// Ce qui arrête une relève sans être une panne.
nonisolated enum CatalogCopyStop: Error, Equatable {
    /// La session n'est plus celle du départ, ou son compte a été effacé.
    case session
    /// Le réseau a manqué, ou changé : ce qui restait attend (C7).
    case network
}

/// L'appareil a refusé une lecture ou une écriture de la copie.
nonisolated struct CatalogCopyUnavailable: Error {
    let underlying: any Error
}

/// La copie du catalogue du compte ouvert, tenue à jour : par le flux
/// d'événements sur tout réseau, par des relevés complets sur un réseau non
/// facturé, ou facturé si l'utilisateur l'a accepté après une estimation
/// ([surveyNow()]).
///
/// Les règles sont U13 à U15 et C1 à C7 d'Android
/// (`../waveflow-android/docs/bibliotheque-unifiee.md`) ; ce qu'iOS adapte est
/// dans `docs/bibliotheque-unifiee-ios.md`. Aucun écran ne montre encore cette
/// copie.
///
/// Construit une fois par `WaveFlowApp`, et tenu au courant du compte par
/// `RootView` ([update(account:)]), comme `PersonalDataStore`. Les gestes ne
/// font que changer ce qui est voulu et réveiller la boucle : une seule
/// tournée à la fois (`CatalogCopyRound`), les réveils reçus pendant l'une se
/// fondant en une seule suivante. Une panne attend une autre occasion,
/// « Réessayer », ou une ouverture de la Bibliothèque passé le seuil de U14,
/// sans boucle de relance.
@Observable
@MainActor
final class CatalogCopyStore {

    private(set) var state = CatalogCopyState()

    /// Ce que la session en cours a de voulu et de su. Une autre session
    /// repart d'une mémoire neuve.
    private struct Memory {

        struct Failure {
            let cause: CatalogCopyState.Failure
            let occasion: CatalogCopyOccasion
            /// Vrai si la relève par le flux reste à refaire.
            let wantsEvents: Bool
            /// Vrai si c'est une estimation qui a échoué : seul « Réessayer » la
            /// relance.
            var wantsEstimate = false
        }

        var wantsEvents = false

        /// « Relever maintenant » attend son estimation, ou elle est en cours.
        var wantsEstimate = false

        /// Le début de la dernière relève par le flux, au sens du seuil de U14.
        var lastEvents: Duration?

        var failure: Failure?
    }

    @ObservationIgnored private let source: any CatalogCopySource
    @ObservationIgnored private let repository: any CatalogCopyRepository
    @ObservationIgnored private let network: any NetworkLinkWatch
    @ObservationIgnored private let now: () -> Duration

    /// Avance à chaque session : ce qu'une tournée de la précédente voudrait
    /// noter ne compte plus.
    @ObservationIgnored private var session = 0
    @ObservationIgnored private var memory = Memory()
    @ObservationIgnored private var attempts = CatalogSurveyAttempts()
    @ObservationIgnored private var consent = CatalogSurveyConsent()
    @ObservationIgnored private var occasion = CatalogCopyOccasion()
    @ObservationIgnored private var isWatchingNetwork = false
    @ObservationIgnored private var isInBackground = false

    /// La boucle en cours, lue par les tests pour attendre sa fin.
    @ObservationIgnored private(set) var roundTask: Task<Void, Never>?
    @ObservationIgnored private var roundAgain = false

    /// U14 : l'âge d'une relève au-delà duquel l'ouverture de la Bibliothèque
    /// en relance une.
    static let freshness = Duration.seconds(15 * 60)

    /// - Parameter now: une horloge qui ne recule pas, et qui compte la veille
    ///   de l'appareil.
    init(
        source: any CatalogCopySource,
        repository: any CatalogCopyRepository,
        network: any NetworkLinkWatch,
        now: @escaping () -> Duration = CatalogCopyStore.elapsed,
    ) {
        self.source = source
        self.repository = repository
        self.network = network
        self.now = now
    }

    private nonisolated static let start = ContinuousClock.now

    /// Le temps passé depuis un instant de ce lancement.
    private nonisolated static func elapsed() -> Duration { start.duration(to: .now) }

    // MARK: - Ce qui relance

    /// Le compte de la session courante, ou `nil` sans session. Son ouverture
    /// demande une relève (U14) ; le même compte ne fait rien. Une déconnexion
    /// garde la copie pour son retour (C1).
    func update(account next: CatalogAccount?) {
        guard next != state.account else { return }
        session += 1
        memory = Memory()
        memory.wantsEvents = next != nil
        attempts = CatalogSurveyAttempts()
        consent = CatalogSurveyConsent { [weak self] in self?.show($0) }
        state = CatalogCopyState(account: next, link: occasion.link.link)
        watchNetwork(next != nil)
        wake()
    }

    /// La Bibliothèque s'ouvre : une relève part si la dernière date de plus de
    /// quinze minutes (U14).
    func libraryOpened() {
        guard state.account != nil else { return }
        if let last = memory.lastEvents, now() - last <= Self.freshness { return }
        memory.wantsEvents = true
        wake()
    }

    /// L'application passe en arrière-plan : iOS peut la suspendre.
    func enteredBackground() { isInBackground = true }

    /// L'application redevient active. De retour d'arrière-plan, c'est une autre
    /// occasion, où un relevé que la suspension a coupé reprend, et où une
    /// panne se retente ; après le centre de contrôle ou une alerte du système,
    /// qui ne suspendent rien, ce n'en est pas une.
    func returnedToForeground() {
        guard isInBackground else { return }
        isInBackground = false
        occasion.returns += 1
        wake()
    }

    /// « Réessayer » : relance ce qui a échoué. C'est l'estimation seule quand
    /// c'est elle ; sinon la relève par le flux part avec.
    func retry() {
        guard state.account != nil else { return }
        let failure = memory.failure
        let isEstimate = failure?.wantsEstimate == true
        memory.wantsEstimate = memory.wantsEstimate || isEstimate
        memory.wantsEvents = memory.wantsEvents || !isEstimate || failure?.wantsEvents == true
        forgetFailure()
        wake()
    }

    // MARK: - Relever sur un réseau facturé

    /// « Relever maintenant » : estime le volume, puis pose une demande dans
    /// l'état (U14). Rien ne se relève avant [accept(_:)], sauf si le réseau
    /// n'est plus facturé quand vient le tour de l'estimation : le relevé part
    /// alors sans elle. Un second appui n'en lance pas une deuxième.
    func surveyNow() {
        guard state.account != nil, consent.agreement == nil, consent.request == nil else { return }
        dropFailure()
        memory.wantsEstimate = true
        wake()
    }

    /// Donne l'accord que `request` propose. Une demande remplacée, déjà
    /// répondue ou d'une session fermée ne donne rien.
    @discardableResult
    func accept(_ request: CatalogSurveyRequest) -> Bool {
        guard consent.accept(request) else { return false }
        attempts.allow(request.libraries)
        dropFailure()
        wake()
        return true
    }

    /// Referme `request` : les relevés attendent toujours un réseau non facturé.
    func decline(_ request: CatalogSurveyRequest) { consent.decline(request) }

    /// Oublie la panne sans refaire la relève par le flux qu'elle a pu
    /// emporter : l'utilisateur a demandé autre chose, qu'un flux en panne ne
    /// doit pas bloquer. La prochaine ouverture de la Bibliothèque la refera.
    private func dropFailure() {
        if memory.failure?.wantsEvents == true { memory.lastEvents = nil }
        forgetFailure()
    }

    private func show(_ consent: CatalogSurveyConsent) {
        // Celui d'une session d'avant, que sa tournée finit de tenir. Garde non
        // éprouvée : cette tournée s'arrête avant d'y toucher.
        guard consent === self.consent else { return }
        if state.surveyRequest != consent.request { state.surveyRequest = consent.request }
        let isUnderAgreement = consent.agreement != nil
        if state.isUnderAgreement != isUnderAgreement { state.isUnderAgreement = isUnderAgreement }
    }

    // MARK: - Réseau

    /// Sans session, rien n'attend le réseau : il ne se suit pas.
    private func watchNetwork(_ isNeeded: Bool) {
        guard isNeeded != isWatchingNetwork else { return }
        isWatchingNetwork = isNeeded
        if isNeeded {
            network.start { [weak self] in self?.networkChanged(to: $0) }
        } else {
            network.stop()
            networkChanged(to: NetworkLinkState(network: occasion.link.network))
        }
    }

    private func networkChanged(to link: NetworkLinkState) {
        guard link != occasion.link else { return }
        occasion.link = link
        if state.link != link.link { state.link = link.link }
        wake()
    }

    // MARK: - Boucle

    private func wake() {
        guard state.account != nil else { return }
        guard roundTask == nil else {
            roundAgain = true
            return
        }
        roundTask = Task {
            repeat {
                roundAgain = false
                await runRound()
            } while roundAgain
            roundTask = nil
        }
    }

    /// Une tournée : ce qui est voulu et que l'occasion permet. Ses échecs se
    /// rangent dans la mémoire, jamais chez l'appelant.
    private func runRound() async {
        guard let account = state.account else { return }
        let session = session
        let start = occasion
        // Une panne d'une autre occasion se retente ; celle de celle-ci tient.
        var isHeldByFailure = memory.failure != nil
        if let failure = memory.failure, failure.occasion != start {
            memory.wantsEvents = memory.wantsEvents || failure.wantsEvents
            isHeldByFailure = false
            // Celle d'une estimation reste dite, elle que rien ne relance :
            // la confirmation s'ouvrirait longtemps après l'appui.
            if !failure.wantsEstimate { forgetFailure() }
        }
        // Prise en une fois : une demande reçue pendant la tournée en vaut une
        // autre.
        var wantsEvents = memory.wantsEvents
        memory.wantsEvents = false
        // Celle-ci reste voulue jusqu'à son issue : un second appui n'en lance
        // pas une autre.
        var wantsEstimate = memory.wantsEstimate

        let round = CatalogCopyRound(
            account: account,
            source: source,
            repository: repository,
            attempts: attempts,
            consent: consent,
            occasion: { [self] in occasion },
            isCurrent: { [self] in self.session == session },
            onLibraries: { [self] in show($0) },
        )
        do {
            let hasSurvey = try await round.hasSurveyToRun()
            if wantsEvents || wantsEstimate || (hasSurvey && !isHeldByFailure) {
                guard occasion.link.link != .absent else { throw CatalogCopyStop.network }
                if wantsEvents {
                    memory.lastEvents = now()
                    attempts.reset()
                    state.activity = .events
                    try await round.followEvents()
                    wantsEvents = false
                }
                // Le réseau a pu changer pendant le flux.
                if wantsEstimate, occasion.link.link == .absent { throw CatalogCopyStop.network }
                if wantsEstimate, occasion.link.link == .metered {
                    state.activity = .estimate
                    let request = try await round.estimate()
                    guard self.session == session else { throw CatalogCopyStop.session }
                    memory.wantsEstimate = false
                    consent.ask(request)
                } else {
                    // Un appui reçu pendant ces relevés en demande une autre.
                    if wantsEstimate { memory.wantsEstimate = false }
                    wantsEstimate = false
                    try await round.runSurveys { [self] in state.activity = .survey }
                }
                if self.session == session { forgetFailure() }
            }
        } catch {
            if self.session == session {
                settle(error, of: round, from: start, wantsEvents: wantsEvents, wantsEstimate: wantsEstimate)
            }
        }
        if self.session == session, state.activity != .idle { state.activity = .idle }
    }

    private func settle(
        _ error: any Error,
        of round: CatalogCopyRound,
        from start: CatalogCopyOccasion,
        wantsEvents: Bool,
        wantsEstimate: Bool,
    ) {
        if wantsEstimate { memory.wantsEstimate = false }
        switch error {
        case CatalogCopyStop.network where wantsEstimate:
            // Le réseau a manqué à l'estimation : elle ne l'attend pas, et le
            // dit.
            memory.wantsEvents = memory.wantsEvents || wantsEvents
            fail(.server, at: round.lastOccasion ?? start, wantsEvents: wantsEvents, wantsEstimate: true)
        case CatalogCopyStop.network, CatalogCopyStop.session, is CancellationError, is CatalogCopyErased:
            // Ce qui restait attend un réveil : le réseau qui revient, le
            // compte qui change. Aucun n'est demandé d'ici.
            memory.wantsEvents = memory.wantsEvents || wantsEvents
        default:
            // L'occasion de la dernière requête, pas celle où sa réponse est
            // arrivée : elle a pu changer entre les deux (C7).
            let cause: CatalogCopyState.Failure = error is CatalogCopyUnavailable ? .device : .server
            fail(
                cause,
                at: round.lastOccasion ?? start,
                // Une base abîmée repart vide : seule la relève par le flux y
                // remet les bibliothèques (C1).
                wantsEvents: wantsEvents || cause == .device,
                wantsEstimate: wantsEstimate,
            )
        }
    }

    private func fail(
        _ cause: CatalogCopyState.Failure,
        at occasion: CatalogCopyOccasion,
        wantsEvents: Bool,
        wantsEstimate: Bool,
    ) {
        memory.failure = Memory.Failure(
            cause: cause,
            occasion: occasion,
            wantsEvents: wantsEvents,
            wantsEstimate: wantsEstimate,
        )
        state.failure = cause
    }

    private func forgetFailure() {
        memory.failure = nil
        if state.failure != nil { state.failure = nil }
    }

    private func show(_ libraries: [CopiedLibrary]) {
        let shown = libraries.map {
            CatalogCopyState.Library(
                id: $0.id,
                name: $0.name,
                hasCopy: $0.copy != nil,
                needsSurvey: $0.needsSurvey,
                isPaused: attempts.paused.contains($0.id),
            )
        }
        if state.libraries != shown { state.libraries = shown }
    }
}
