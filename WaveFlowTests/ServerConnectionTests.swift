import Foundation
import Testing
@testable import WaveFlow

/// La connexion au serveur : sa reprise, son ouverture, son rafraîchissement.
///
/// - Note: exclue du harnais Linux — elle passe par CryptoKit et par
///   l'interception d'`URLProtocol`.
///
/// La limite de temps fait d'une requête attendue qui ne vient pas un échec
/// nommé, au lieu d'un hôte de test pendu : elle annule le test, et
/// `StubServer.requestReceived` l'écoute.
@Suite(.timeLimit(.minutes(1)))
struct ServerConnectionTests {

    private let address = ServerAddress("https://music.example.com")!

    // MARK: - Reprise

    @Test func restoresTheStoredConnection() {
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage)

        connection.restore()

        #expect(connection.isConnected)
        #expect(connection.connection?.session.username == "listener")
    }

    /// Un trousseau illisible laisse démarrer déconnecté : la musique locale
    /// n'a que faire du serveur, et se reconnecter reste possible.
    @Test func startsDisconnectedWhenStorageCannotBeRead() {
        let connection = make(storage: InMemorySessionStorage(failing: KeychainError(status: -25300)))

        connection.restore()

        #expect(connection.isConnected == false)
    }

    /// L'application relit la session dès son lancement, et chaque écran du
    /// serveur la relit encore : une session déjà là n'est pas relue, ni
    /// remplacée par ce que le trousseau rendrait entre-temps.
    @Test func restoringAgainKeepsTheConnectionInHand() throws {
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage)
        connection.restore()
        try storage.save(SessionRecord(StoredConnection(
            address: address,
            session: ServerSession(
                accessToken: "wfa_autre",
                refreshToken: "wfr_autre",
                expiresAt: expiry,
                deviceId: UUID(),
                userId: UUID(),
                username: "autre",
            ),
        )))

        connection.restore()

        #expect(connection.connection?.session.username == "listener")
    }

    /// Illisible au lancement — le trousseau d'un appareil pas encore
    /// déverrouillé, par exemple —, la session est relue par l'écran qui
    /// suit, comme avant que le lancement ne la lise.
    @Test func laterRestoreReadsAStorageUnreadableAtLaunch() {
        let storage = RecoveringStorage(stored())
        let connection = make(storage: storage)
        connection.restore()
        #expect(connection.isConnected == false)

        storage.recover()
        connection.restore()

        #expect(connection.connection?.session.username == "listener")
    }

    // MARK: - Ouverture

    /// Le serveur se vérifie avant que le navigateur s'ouvre, par une requête
    /// sans jeton ni corps ; la connexion suit ensuite son cours. L'absence de
    /// cookie n'est pas éprouvée ici : la requête interceptée n'en montre pas,
    /// même avec un cookie de ce serveur posé dans la session (mesuré).
    @Test func checksTheServerBeforeOpeningTheBrowser() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(stub: stub)
        let browser = Browser()

        await connection.signIn(to: address, deviceName: "iPhone") { url in
            #expect(stub.served.map(\.url) == [URL(string: "https://music.example.com/health")])
            return try browser.authorize(url)
        }

        #expect(browser.opened == 1)
        #expect(connection.isConnected)
        #expect(connection.failure == nil)
        #expect(connection.isSigningIn == false)
        let check = try #require(stub.served.first)
        #expect(check.method == "GET")
        #expect(check.body == nil)
        #expect(check.headers["Authorization"] == nil)
    }

    /// iOS refuse « http:// » vers Internet : le navigateur, lui, l'ouvrirait,
    /// et un mot de passe y partirait en clair. Le vrai refus du système, sans
    /// réseau : il tombe avant la résolution du nom (voir `AppBundleTests`).
    @Test func clearTextRefusedByTheSystemNeverOpensTheBrowser() async throws {
        let connection = makeOnTheRealNetwork()
        let browser = Browser()

        await connection.signIn(to: try #require(clearText), deviceName: "iPhone", openBrowser: browser.authorize)

        #expect(browser.opened == 0)
        #expect(connection.failure == Self.clearTextRefused)
        #expect(connection.isSigningIn == false)
    }

    /// La vérification n'exclut pas un refus à l'échange : il se dit de même.
    @Test func clearTextRefusedAtTheExchangeSaysSo() async throws {
        let connection = makeOnTheRealNetwork()

        let authorization = connection.beginSignIn(to: try #require(clearText), deviceName: "iPhone")
        await connection.completeSignIn(callback: try Browser().authorize(authorization))

        #expect(connection.isConnected == false)
        #expect(connection.failure == Self.clearTextRefused)
    }

    /// Injoignable — ou l'accès au réseau local pas encore accordé : rien ne
    /// s'ouvre, et réessayer suffit.
    @Test func unreachableServerCanBeTriedAgain() async {
        let stub = StubServer()
        stub.fail(.cannotConnectToHost)
        let connection = make(stub: stub)
        let browser = Browser()

        await connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)

        #expect(browser.opened == 0)
        #expect(connection.failure == "Serveur injoignable. Vérifie l'adresse et le réseau, puis réessaie.")
        #expect(connection.isSigningIn == false)

        stub.respond(status: 200, body: Self.tokens)
        await connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)

        #expect(browser.opened == 1)
        #expect(connection.isConnected)
        #expect(connection.failure == nil)
    }

    /// Toute réponse prouve que le serveur se joint, y compris celle d'un
    /// serveur qui ne connaît pas la route.
    @Test(arguments: [401, 404, 500, 503])
    func anyAnswerOpensTheBrowser(status: Int) async {
        let stub = StubServer()
        let tokens = Self.tokens
        stub.respond { $0.url?.path == "/health" ? (status, Data()) : (200, tokens) }
        let connection = make(stub: stub)
        let browser = Browser()

        await connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)

        #expect(browser.opened == 1)
        #expect(connection.isConnected)
    }

    /// Une redirection est une réponse. Elle n'est pas suivie, et ne se dit
    /// pas ici : c'est l'échange qui la refuse.
    @Test func redirectedCheckOpensTheBrowserWithoutFollowing() async {
        let stub = StubServer()
        stub.redirect(path: "/health", to: elsewhere, status: 308)
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(stub: stub)
        let browser = Browser()

        await connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)

        #expect(browser.opened == 1)
        #expect(connection.isConnected)
        #expect(stub.served.map(\.url?.path) == ["/api/v2/oauth/token"])
    }

    /// L'écran fermé pendant la vérification : la requête s'arrête, rien ne
    /// s'ouvre ni ne se dit, et une nouvelle tentative reste possible.
    @Test func abandonedCheckOpensNothing() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        stub.hold(path: "/health")
        let connection = make(stub: stub)
        let browser = Browser()

        async let finished: Void = connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)
        try await stub.requestReceived()
        #expect(connection.isSigningIn)
        connection.abandonCheck()
        try await stub.requestStopped()
        await finished

        #expect(browser.opened == 0)
        #expect(connection.failure == nil)
        #expect(connection.isSigningIn == false)

        stub.releaseHeld()
        await connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)
        #expect(connection.isConnected)
    }

    /// L'écran qui disparaît derrière le navigateur n'annule rien.
    @Test func abandoningTheCheckSparesAnOpenBrowser() async {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(stub: stub)
        let browser = Browser()

        await connection.signIn(to: address, deviceName: "iPhone") { url in
            connection.abandonCheck()
            return try browser.authorize(url)
        }

        #expect(connection.isConnected)
    }

    /// Un second appui pendant la vérification n'en lance pas une autre, et
    /// n'ouvre pas un second navigateur.
    @Test func secondTapDoesNothing() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        stub.hold(path: "/health")
        let connection = make(stub: stub)
        let browser = Browser()

        async let first: Void = connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)
        try await stub.requestReceived()
        // Rend la main tout de suite : la retenue vaut encore.
        await connection.signIn(to: address, deviceName: "iPhone", openBrowser: browser.authorize)
        #expect(connection.isSigningIn)
        stub.releaseHeld()
        await first

        #expect(stub.served.count { $0.url?.path == "/health" } == 1)
        #expect(browser.opened == 1)
        #expect(connection.isConnected)
    }

    /// Le navigateur refermé ne dit rien, et rend le bouton.
    @Test func closingTheBrowserSaysNothing() async {
        let stub = StubServer()
        stub.respond(status: 200)
        let connection = make(stub: stub)

        await connection.signIn(to: address, deviceName: "iPhone") { _ in throw CancellationError() }

        #expect(connection.isConnected == false)
        #expect(connection.failure == nil)
        #expect(connection.isSigningIn == false)
        #expect(stub.served.map(\.url?.path) == ["/health"])
    }

    @Test func opensTheAuthorizationPageWithAFreshSecretEachTime() {
        let connection = make()

        let first = connection.beginSignIn(to: address, deviceName: "iPhone")
        let second = connection.beginSignIn(to: address, deviceName: "iPhone")

        #expect(first.path() == "/authorize")
        // Rouvrir le navigateur après un abandon ne doit pas rejouer l'état de
        // la tentative précédente, qu'une redirection tardive rapporterait.
        #expect(first.query() != second.query())
    }

    @Test func exchangesTheCodeAndKeepsTheConnection() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage()
        let connection = make(storage: storage, stub: stub)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))

        #expect(connection.connection?.session.accessToken == "wfa_abc")
        #expect(connection.connection?.address == address)
        #expect(connection.failure == nil)
        // Enregistrée, pas seulement affichée : sinon elle disparaîtrait au
        // prochain démarrage sans que personne ne sache pourquoi.
        #expect(try storage.load().connection?.session.accessToken == "wfa_abc")
    }

    @Test func refusesACallbackThatDoesNotAnswerTheRequest() async throws {
        let connection = make()
        _ = connection.beginSignIn(to: address, deviceName: "iPhone")

        await connection.completeSignIn(callback: callback(code: "un-code", state: "autre-chose"))

        #expect(connection.isConnected == false)
        #expect(connection.failure != nil)
    }

    /// Le code est consommé par sa première requête, même ratée : le secret
    /// tombe dès l'entrée, et un second retour n'a plus rien à échanger.
    @Test func forgetsTheSecretAfterOneAttempt() async throws {
        let stub = StubServer()
        stub.respond(status: 401, body: Data())
        let connection = make(stub: stub)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        let callback = callback(code: "un-code", state: state)

        await connection.completeSignIn(callback: callback)
        #expect(connection.failure == "Le serveur a refusé la connexion.")

        connection.dismissFailure()
        await connection.completeSignIn(callback: callback)

        #expect(connection.failure == "Aucune connexion n'était en cours.")
        // Le second retour n'a pas été jusqu'au serveur.
        #expect(stub.served.count == 1)
    }

    /// Un échange redirigé n'ouvre aucune session, même si l'autre origine
    /// rend des jetons, et l'écran dit quoi corriger : l'adresse saisie.
    @Test func redirectedExchangeOpensNoSession() async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/oauth/token", to: elsewhere, status: 308)
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage()
        let connection = make(storage: storage, stub: stub)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))

        #expect(connection.isConnected == false)
        #expect(connection.failure == "Le serveur renvoie vers une autre adresse. Vérifie l'adresse saisie.")
        #expect(try storage.load() == .empty)
        #expect(stub.served.isEmpty)
    }

    /// Un échange abandonné — navigateur refermé — ne doit pas rester ouvert :
    /// une redirection tardive n'aurait plus à être honorée.
    @Test func forgetsAnAbandonedSignIn() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(stub: stub)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        connection.cancelSignIn()

        await connection.completeSignIn(callback: callback(code: "un-code", state: state))

        #expect(connection.isConnected == false)
        #expect(connection.failure == "Aucune connexion n'était en cours.")
        #expect(stub.served.isEmpty)
    }

    /// Un échange qui aboutit après l'abandon de sa tentative n'a plus rien à
    /// installer — ni session, ni message d'erreur : celui-ci porterait sur
    /// une tentative que l'utilisateur a déjà quittée.
    @Test func ignoresAnExchangeThatLandsAfterItsAttemptWasAbandoned() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        stub.hold(path: "/api/v2/oauth/token")
        let storage = InMemorySessionStorage()
        let connection = make(storage: storage, stub: stub)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        async let finished: Void = connection.completeSignIn(callback: callback(code: "un-code", state: state))

        try await stub.requestReceived()
        connection.cancelSignIn()
        stub.releaseHeld()
        await finished

        #expect(connection.isConnected == false)
        #expect(connection.failure == nil)
        #expect(try storage.load() == .empty)
    }

    // MARK: - Déconnexion

    /// L'oubli local ne dépend pas de la réponse du serveur : l'utilisateur a
    /// demandé que cet appareil n'ait plus accès.
    @Test func signsOutEvenWhenTheServerRefuses() async throws {
        let stub = StubServer()
        stub.respond(status: 503)
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub)
        connection.restore()

        await connection.signOut()

        #expect(connection.isConnected == false)
        #expect(try storage.load() == .empty)
        // La révocation a tout de même été tentée.
        #expect(stub.served.first?.url?.path == "/api/v2/auth/logout")
    }

    /// Un trousseau qui refuse d'effacer ne rétablit pas la session quittée :
    /// ni à la reprise suivante de ce lancement — chaque écran du serveur
    /// rappelle `restore()` —, ni au démarrage suivant.
    @Test func doesNotRestoreASessionTheStorageCouldNotForget() async throws {
        let storage = InMemorySessionStorage(stored(), failingClears: KeychainError(status: -25308))
        let marker = InMemorySignOutMarker()
        let connection = make(storage: storage, marker: marker)
        connection.restore()

        await connection.signOut()
        connection.restore()

        #expect(connection.isConnected == false)
        let relaunched = make(storage: storage, marker: marker)
        relaunched.restore()
        #expect(relaunched.isConnected == false)
    }

    /// L'effacement refusé est retenté à la reprise suivante ; une fois
    /// accepté, plus rien ne reste à effacer.
    @Test func forgetsTheQuitSessionOnceTheStorageAccepts() async throws {
        let storage = InMemorySessionStorage(stored(), failingClears: KeychainError(status: -25308))
        let marker = InMemorySignOutMarker()
        let connection = make(storage: storage, marker: marker)
        connection.restore()
        await connection.signOut()
        try #require(try storage.load() != .empty)

        storage.acceptClears()
        make(storage: storage, marker: marker).restore()

        #expect(try storage.load() == .empty)
        #expect(marker.isSet == false)
    }

    /// Se reconnecter après une déconnexion restée due : la nouvelle session
    /// remplace l'ancienne dans le stockage, et le démarrage suivant la
    /// retrouve au lieu de l'oublier avec celle qu'on a quittée.
    @Test func keepsANewConnectionMadeAfterAPendingSignOut() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(failingClears: KeychainError(status: -25308))
        let marker = InMemorySignOutMarker(true)
        let connection = make(storage: storage, stub: stub, marker: marker)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))
        try #require(connection.isConnected)

        let relaunched = make(storage: storage, marker: marker)
        relaunched.restore()
        #expect(relaunched.connection?.session.accessToken == "wfa_abc")
    }

    // MARK: - Fermetures pour effacer (D8 ter)

    /// La session fermée et son compte parmi les fermetures partent dans une
    /// seule écriture : ils atteignent le trousseau ensemble, ou pas du tout.
    @Test func signOutForErasureWritesTheClosingWithTheClosedSession() {
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage)
        connection.restore()

        _ = connection.signOutLocally(erasingDataOf: listener)

        #expect(storage.writes == [SessionRecord(erasures: [listener])])
        #expect(connection.isConnected == false)
    }

    /// L'app tuée entre la fermeture et l'effacement : au « redémarrage » —
    /// une autre connexion sur le même trousseau, un autre store sur la même
    /// base —, le compte est effacé et sort des fermetures.
    @Test func relaunchErasesAnAccountClosedBeforeItsErasure() throws {
        let storage = InMemorySessionStorage(stored())
        let marker = InMemorySignOutMarker()
        let repository = InMemoryPersonalDataRepository(records: [listener.storageKey: Self.kept])
        let connection = make(storage: storage, marker: marker)
        connection.restore()
        _ = connection.signOutLocally(erasingDataOf: listener)

        let relaunched = make(storage: storage, marker: marker)
        let personalData = Self.personalData(on: repository)
        relaunched.restore(resumingErasures: { personalData.eraseData(of: $0, openings: personalData.openings(of: $0)) })

        #expect(repository.stored(listener.storageKey) == nil)
        #expect(try storage.load() == .empty)
        #expect(relaunched.isConnected == false)
    }

    /// Les comptes en fermeture sont effacés avant que la session relue
    /// paraisse : aucun écran, ni le store, ne la voient pendant ce temps.
    @Test func erasesBeforePublishingTheRelaunchedSession() throws {
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let repository = InMemoryPersonalDataRepository(records: [former.storageKey: Self.kept])
        let personalData = Self.personalData(on: repository)
        let relaunched = make(storage: storage)
        var connectedWhileErasing: [Bool] = []

        relaunched.restore(resumingErasures: { account in
            connectedWhileErasing.append(relaunched.isConnected)
            return personalData.eraseData(of: account, openings: personalData.openings(of: account))
        })

        #expect(connectedWhileErasing == [false])
        #expect(relaunched.connection?.session.username == "listener")
        #expect(repository.stored(former.storageKey) == nil)
        #expect(try storage.load() == SessionRecord(relaunched.connection))
    }

    /// Une reprise que la base refuse ne bloque pas la session, et sa
    /// fermeture attend le lancement suivant.
    @Test func refusedResumeStillPublishesTheSession() throws {
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let repository = InMemoryPersonalDataRepository(records: [former.storageKey: Self.kept])
        repository.writeFailure = CocoaError(.fileWriteUnknown)
        let personalData = Self.personalData(on: repository)
        let relaunched = make(storage: storage)

        relaunched.restore(resumingErasures: { personalData.eraseData(of: $0, openings: personalData.openings(of: $0)) })

        #expect(relaunched.connection?.session.username == "listener")
        #expect(repository.stored(former.storageKey) == Self.kept)
        #expect(try storage.load().erasures == [former])
    }

    /// Inaccessible au lancement, le trousseau est relu par l'écran qui suit :
    /// les fermetures sont reprises là, avant que la session paraisse.
    @Test func laterRestoreResumesTheErasuresOfAnInaccessibleLaunch() {
        let storage = RecoveringStorage(stored(), erasures: [former])
        let relaunched = make(storage: storage)
        var erased: [CatalogAccount] = []
        relaunched.restore(resumingErasures: { account in
            erased.append(account)
            return .erased
        })
        #expect(erased.isEmpty)

        storage.recover()
        relaunched.restore()

        #expect(erased == [former])
        #expect(relaunched.isConnected)
    }

    /// Une connexion faite avant qu'aucune relecture ait réussi reprend les
    /// effacements avant de paraître ; celui du compte qui se reconnecte est
    /// annulé, pas fait.
    @Test func signingInResumesTheErasuresOfAnInaccessibleLaunch() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = RecoveringStorage(nil, erasures: [listener, former])
        let connection = make(storage: storage, stub: stub)
        var erased: [CatalogAccount] = []
        connection.restore(resumingErasures: { account in
            erased.append(account)
            return .erased
        })
        storage.recover()

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))

        #expect(erased == [former])
        #expect(connection.connection?.session.username == "listener")
    }

    /// Se reconnecter au compte annule son effacement, dans la même écriture
    /// que la session ouverte ; les fermetures des autres comptes restent.
    @Test func reconnectingCancelsTheErasureInTheSameWrite() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(erasures: [listener, former])
        let connection = make(storage: storage, stub: stub)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))

        let opened = try #require(connection.connection)
        #expect(storage.writes == [SessionRecord(opened, erasures: [former])])
    }

    /// Un enregistrement qui ne se décode plus ne se relira jamais : une
    /// connexion l'écrase au lieu d'échouer pour toujours.
    @Test func signingInReplacesAnUnreadableRecord() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(stored())
        storage.corrupt()
        let connection = make(storage: storage, stub: stub)
        connection.restore()
        try #require(connection.isConnected == false)

        let state = try #require(stateParameter(of: connection.beginSignIn(to: address, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))

        #expect(connection.failure == nil)
        #expect(try storage.load().connection?.session.accessToken == "wfa_abc")
    }

    /// Une déconnexion simple ferme la session sans toucher aux fermetures.
    @Test func plainSignOutKeepsTheErasures() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let connection = make(storage: storage, stub: stub)
        connection.restore()

        await connection.signOut()

        #expect(try storage.load() == SessionRecord(erasures: [former]))
    }

    /// Le renouvellement réécrit la session prolongée avec les fermetures.
    @Test func refreshKeepsTheErasures() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let connection = make(storage: storage, stub: stub, now: expiry - 5)
        connection.restore()

        _ = try await connection.validSession()

        #expect(try storage.load().erasures == [former])
        #expect(try storage.load().connection?.session.refreshToken == "wfr_def")
    }

    /// Un trousseau qui ne rend plus ce qu'il a, mais en prendrait encore,
    /// n'est pas écrit à l'aveugle : la déconnexion pose la marque plutôt
    /// que de remplacer des fermetures qu'elle n'a pas lues.
    @Test func signOutDoesNotOverwriteWhatItCouldNotRead() async throws {
        let stub = StubServer()
        stub.respond(status: 204)
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let marker = InMemorySignOutMarker()
        let connection = make(storage: storage, stub: stub, marker: marker)
        connection.restore()
        storage.refuseReads(with: KeychainError(status: -25308))

        await connection.signOut()

        #expect(connection.isConnected == false)
        #expect(storage.writes.isEmpty)
        #expect(marker.isSet)
        storage.refuseReads(with: nil)
        #expect(try storage.load().erasures == [former])
    }

    /// De même au renouvellement : la session prolongée reste en mémoire, et
    /// les fermetures restent dans le trousseau.
    @Test func refreshDoesNotOverwriteWhatItCouldNotRead() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let connection = make(storage: storage, stub: stub, now: expiry - 5)
        connection.restore()
        storage.refuseReads(with: KeychainError(status: -25308))

        let session = try await connection.validSession()

        #expect(session.accessToken == "wfa_abc")
        #expect(storage.writes.isEmpty)
        storage.refuseReads(with: nil)
        #expect(try storage.load().erasures == [former])
        #expect(try storage.load().connection?.session.refreshToken == "wfr_stocke")
    }

    /// Une déconnexion restée due retire la session à la reprise, et
    /// seulement elle.
    @Test func pendingSignOutKeepsTheErasures() throws {
        let storage = InMemorySessionStorage(stored(), erasures: [former])
        let marker = InMemorySignOutMarker(true)
        let connection = make(storage: storage, marker: marker)

        connection.restore()

        #expect(connection.isConnected == false)
        #expect(try storage.load() == SessionRecord(erasures: [former]))
        #expect(marker.isSet == false)
    }

    // MARK: - Rafraîchissement

    @Test func usesAValidSessionWithoutTouchingTheNetwork() async throws {
        let stub = StubServer()
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry - 60)
        connection.restore()

        let session = try await connection.validSession()

        #expect(session.accessToken == "wfa_stocke")
        #expect(stub.served.isEmpty)
    }

    /// La marge : un jeton valable encore quelques secondes arriverait périmé,
    /// et le 401 qui suivrait coûterait un aller-retour de plus.
    @Test func refreshesAndPersistsTheRotatedPair() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry - 5)
        connection.restore()

        let session = try await connection.validSession()

        #expect(session.accessToken == "wfa_abc")
        #expect(try storage.load().connection?.session.refreshToken == "wfr_def")
    }

    /// Le jeton tourne : deux rafraîchissements concurrents en échangeraient
    /// deux, et le second invaliderait le premier.
    @Test func refreshesOnlyOnceForConcurrentCallers() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry)
        connection.restore()

        async let first = connection.validSession()
        async let second = connection.validSession()
        let sessions = try await [first, second]

        #expect(sessions.map(\.accessToken) == ["wfa_abc", "wfa_abc"])
        #expect(stub.served.count == 1)
    }

    /// Le trousseau peut refuser au pire moment : l'ancien jeton vient d'être
    /// dépensé, et le nouveau est la seule chose qui vaille. Le garder en
    /// mémoire quand même — sans quoi le prochain appel présenterait un jeton
    /// mort et se ferait déconnecter. Au pire, la connexion ne survivra pas au
    /// prochain démarrage.
    @Test func keepsARefreshedSessionTheKeychainRefused() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(stored(), failingWrites: KeychainError(status: -34018))
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        let session = try await connection.validSession()

        #expect(session.accessToken == "wfa_abc")
        #expect(connection.connection?.session.refreshToken == "wfr_def")
        // Sur disque, c'est bien l'ancienne qui est restée.
        #expect(try storage.load().connection?.session.accessToken == "wfa_stocke")
    }

    /// Une déconnexion demandée alors qu'un rafraîchissement est parti
    /// l'emporte.
    ///
    /// Ce test emprunte le chemin de l'annulation : la tâche est encore en vol
    /// quand la déconnexion l'annule. L'autre entrelacement — la tâche
    /// terminée, sa reprise en attente derrière la déconnexion — est celui que
    /// garde `validSession`, et je ne sais pas le forcer depuis un test : rien
    /// ne permet d'ordonner la fin d'une requête et la reprise de son
    /// appelant. La garde reste donc défensive, et c'est dit là-bas.
    @Test func signsOutWhileARefreshIsInFlight() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        // La réponse est retenue : savoir que la requête est partie ne suffit
        // pas si elle se termine dans la foulée. Seul le chemin du
        // rafraîchissement est bloqué — la déconnexion, elle, doit passer.
        stub.hold(path: "/api/v2/auth/refresh")

        async let refreshed: ServerSession = connection.validSession()

        try await stub.requestReceived()
        await connection.signOut()
        stub.releaseHeld()

        _ = try? await refreshed

        #expect(connection.isConnected == false)
        #expect(try storage.load() == .empty)
    }

    /// Une connexion faite pendant un rafraîchissement l'emporte sur lui.
    ///
    /// C'est le chemin qui éprouve vraiment les gardes de génération : se
    /// connecter ailleurs ne touche pas au rafraîchissement en cours, là où se
    /// déconnecter l'annule. Sans elles, la session rafraîchie de l'ancien
    /// serveur viendrait écraser la nouvelle — jetons d'un serveur, adresse
    /// d'un autre — et celui qui a rejoint repartirait avec.
    @Test func doesNotLetARefreshOverwriteAConnectionMadeMeanwhile() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path == "/api/v2/oauth/token"
                ? (200, Self.tokens(access: "wfa_neuf", refresh: "wfr_neuf"))
                : (200, Self.tokens(access: "wfa_rafraichi", refresh: "wfr_rafraichi"))
        }
        stub.hold(path: "/api/v2/auth/refresh")

        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        async let first: ServerSession = connection.validSession()
        try await stub.requestReceived()
        async let second: ServerSession = connection.validSession()

        // Rendre la main pour que le second appel démarre et rejoigne celui
        // qui court. Les deux tâches sont isolées au main actor : céder ici
        // les fait passer avant la reprise du test. Ce n'est pas une barrière
        // — il n'en existe pas pour observer une jonction — mais les deux
        // attentes en fin de test la constatent après coup.
        await Task.yield()

        // Une connexion neuve s'installe pendant que le rafraîchissement
        // attend.
        let other = try #require(ServerAddress("https://autre.example.com"))
        let state = try #require(stateParameter(of: connection.beginSignIn(to: other, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))
        #expect(connection.connection?.session.accessToken == "wfa_neuf")

        stub.releaseHeld()

        // Ni l'un ni l'autre ne rapporte la session rafraîchie.
        var handed: [ServerSession] = []
        if let session = try? await first { handed.append(session) }
        if let session = try? await second { handed.append(session) }
        #expect(handed.isEmpty)

        // Ces deux attentes prouvent ensemble que le second a bien rejoint le
        // rafraîchissement en cours, plutôt que d'être arrivé trop tard : une
        // seule requête est partie, donc il n'en a pas lancé une deuxième, et
        // s'il avait démarré après la connexion neuve il aurait trouvé une
        // session valide et l'aurait rendue — `handed` ne serait pas vide.
        let refreshes = stub.served.filter { $0.url?.path == "/api/v2/auth/refresh" }
        #expect(refreshes.count == 1)

        // Et la connexion neuve est intacte, en mémoire comme au trousseau.
        #expect(connection.connection?.address == other)
        #expect(connection.connection?.session.accessToken == "wfa_neuf")
        #expect(try storage.load().connection?.session.accessToken == "wfa_neuf")
    }

    /// Le refus d'un rafraîchissement lancé pour l'ancienne connexion
    /// n'efface pas la nouvelle, et ne dit pas « session refusée » à qui
    /// l'attendait : c'est une annulation, comme quand il réussit trop tard.
    @Test func cancelsTheCallersOfARefreshRefusedAfterTheConnectionChanged() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path == "/api/v2/oauth/token"
                ? (200, Self.tokens(access: "wfa_neuf", refresh: "wfr_neuf"))
                : (401, Data())
        }
        stub.hold(path: "/api/v2/auth/refresh")
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        let refreshing = Task { try await connection.validSession() }
        try await stub.requestReceived()

        let other = try #require(ServerAddress("https://autre.example.com"))
        let state = try #require(stateParameter(of: connection.beginSignIn(to: other, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))
        try #require(connection.connection?.address == other)
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await refreshing.value }
        #expect(connection.connection?.session.accessToken == "wfa_neuf")
        #expect(try storage.load().connection?.session.accessToken == "wfa_neuf")
    }

    /// De même pour un rafraîchissement en échec : le 503 de l'ancienne
    /// connexion n'a pas à s'afficher chez la nouvelle. Sans changement,
    /// `keepsTheConnectionWhenTheRefreshCannotReachTheServer` garde
    /// `.unavailable`.
    @Test func cancelsTheCallersOfARefreshThatFailedAfterTheConnectionChanged() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path == "/api/v2/oauth/token"
                ? (200, Self.tokens(access: "wfa_neuf", refresh: "wfr_neuf"))
                : (503, Data())
        }
        stub.hold(path: "/api/v2/auth/refresh")
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        let refreshing = Task { try await connection.validSession() }
        try await stub.requestReceived()

        let other = try #require(ServerAddress("https://autre.example.com"))
        let state = try #require(stateParameter(of: connection.beginSignIn(to: other, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))
        try #require(connection.connection?.address == other)
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await refreshing.value }
        #expect(connection.connection?.session.accessToken == "wfa_neuf")
    }

    /// La nouvelle connexion ne rejoint pas le rafraîchissement de
    /// l'ancienne : il échange le jeton d'un autre titulaire, et finit en
    /// annulation. Elle lance le sien.
    @Test func doesNotJoinTheRefreshOfAReplacedConnection() async throws {
        let stub = StubServer()
        stub.respond { request in
            request.url?.path == "/api/v2/oauth/token"
                // Une session à échéance dès son arrivée : la marge de
                // `isExpired` est de 30 s.
                ? (200, Self.tokens(access: "wfa_neuf", refresh: "wfr_neuf", expiresIn: 10))
                : (200, Self.tokens(access: "wfa_rafraichi", refresh: "wfr_rafraichi"))
        }
        stub.hold(path: "/api/v2/auth/refresh")
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry)
        connection.restore()

        let old = Task { try await connection.validSession() }
        try await stub.requestReceived()

        let other = try #require(ServerAddress("https://autre.example.com"))
        let state = try #require(stateParameter(of: connection.beginSignIn(to: other, deviceName: "iPhone")))
        await connection.completeSignIn(callback: callback(code: "un-code", state: state))
        try #require(connection.connection?.session.accessToken == "wfa_neuf")

        // Il a rejoint ou lancé le sien avant que la réponse retenue parte :
        // le test vérifie lequel des deux il a fait.
        let current = await started { try await connection.validSession() }
        stub.releaseHeld()

        await #expect(throws: CancellationError.self) { try await old.value }
        #expect(try await current.value.accessToken == "wfa_rafraichi")
        let refreshes = stub.served.filter { $0.url?.path == "/api/v2/auth/refresh" }
        #expect(refreshes.map { $0.url?.host() } == ["music.example.com", "autre.example.com"])
    }

    /// Une déconnexion qui s'intercale entre la fin d'un rafraîchissement en
    /// échec et la reprise de celui qui l'attendait : son 503 porte sur une
    /// connexion quittée, et devient une annulation.
    ///
    /// Les deux appelants se conduisent de même — se déconnecter dès qu'ils
    /// échouent, avant de rendre la main —, et l'ordre de leurs reprises
    /// n'est pas garanti : celui qui reprend le premier voit l'échec tel
    /// quel, puis se déconnecte, et l'autre doit renoncer sur une
    /// annulation, lequel que ce soit.
    @Test func cancelsACallerWhoseConnectionChangedAfterTheRefreshFailed() async throws {
        let stub = StubServer()
        stub.respond(status: 503)
        stub.hold(path: "/api/v2/auth/refresh")
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        let launcher = Task { await Self.signOutOnFailure(connection) }
        try await stub.requestReceived()
        let joiner = await started { await Self.signOutOnFailure(connection) }
        stub.releaseHeld()

        let seen = [await launcher.value, try await joiner.value]
        #expect(seen.filter { $0 as? ServerError == .unavailable }.count == 1)
        #expect(seen.filter { $0 is CancellationError }.count == 1)
        // Un seul rafraîchissement : le second a bien rejoint le premier.
        #expect(stub.served.filter { $0.url?.path == "/api/v2/auth/refresh" }.count == 1)
        #expect(connection.isConnected == false)
        #expect(try storage.load() == .empty)
    }

    /// Un vrai refus, sans rien d'autre : chacun de ceux qui attendaient
    /// l'entend, bien que le refus ait lui-même changé la connexion.
    @Test func tellsEveryCallerOfARejectedRefresh() async throws {
        let stub = StubServer()
        stub.respond(status: 401)
        stub.hold(path: "/api/v2/auth/refresh")
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry)
        connection.restore()

        let launcher = Task { try await connection.validSession() }
        try await stub.requestReceived()
        let joiner = await started { try await connection.validSession() }
        stub.releaseHeld()

        await #expect(throws: ServerError.unauthorized) { try await joiner.value }
        await #expect(throws: ServerError.unauthorized) { try await launcher.value }
        #expect(stub.served.filter { $0.url?.path == "/api/v2/auth/refresh" }.count == 1)
    }

    /// Une déconnexion pendant un rafraîchissement laisse l'application
    /// déconnectée, quels que soient les appelants en attente.
    ///
    /// Elle annule la tâche, donc les appelants renoncent sur l'annulation :
    /// ce test ne touche pas les gardes de génération — c'est le précédent qui
    /// s'en charge — et ne prétend pas non plus que le second ait rejoint,
    /// puisqu'un appelant arrivé trop tard trouverait de toute façon une
    /// connexion nulle. Il tient la garantie visible, rien de plus.
    @Test func leavesTheAppSignedOutWhenSignOutRacesARefresh() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        stub.hold(path: "/api/v2/auth/refresh")
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        async let first: ServerSession = connection.validSession()
        try await stub.requestReceived()
        async let second: ServerSession = connection.validSession()

        stub.releaseHeld()
        await connection.signOut()

        // Aucun des deux ne repart avec une session.
        var handed: [ServerSession] = []
        if let session = try? await first { handed.append(session) }
        if let session = try? await second { handed.append(session) }

        #expect(handed.isEmpty)
        #expect(connection.isConnected == false)
        #expect(try storage.load() == .empty)
    }

    /// Un jeton de rafraîchissement refusé est mort — révoqué, ou déjà échangé.
    /// Garder la connexion ferait boucler chaque appel sur le même refus.
    @Test func dropsTheConnectionWhenTheRefreshTokenIsRejected() async throws {
        let stub = StubServer()
        stub.respond(status: 401, body: Data())
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        await #expect(throws: ServerError.unauthorized) {
            try await connection.validSession()
        }

        #expect(connection.isConnected == false)
        #expect(try storage.load() == .empty)
    }

    /// Le même oubli quand le trousseau refuse d'effacer : la session au jeton
    /// mort ne revient pas à la reprise suivante.
    @Test func doesNotRestoreARejectedSessionTheStorageCouldNotForget() async throws {
        let stub = StubServer()
        stub.respond(status: 401, body: Data())
        let storage = InMemorySessionStorage(stored(), failingClears: KeychainError(status: -25308))
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()
        await #expect(throws: ServerError.unauthorized) {
            try await connection.validSession()
        }

        connection.restore()

        #expect(connection.isConnected == false)
    }

    /// Une panne de réseau n'est pas un refus : la session reste, et le
    /// prochain appel réessaiera.
    @Test func keepsTheConnectionWhenTheRefreshCannotReachTheServer() async throws {
        let stub = StubServer()
        stub.respond(status: 503)
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry)
        connection.restore()

        await #expect(throws: ServerError.unavailable) {
            try await connection.validSession()
        }

        #expect(connection.isConnected)
    }

    /// Une redirection non plus : le relais a répondu, pas le serveur. Suivie,
    /// le 401 de sa page de connexion ferait oublier une session encore
    /// valable.
    @Test(arguments: [302, 307, 308])
    func keepsTheConnectionWhenTheRefreshIsRedirected(_ status: Int) async throws {
        let stub = StubServer()
        stub.redirect(path: "/api/v2/auth/refresh", to: elsewhere, status: status)
        stub.respond(status: 401)
        let storage = InMemorySessionStorage(stored())
        let connection = make(storage: storage, stub: stub, now: expiry)
        connection.restore()

        await #expect(throws: ServerError.redirected) {
            try await connection.validSession()
        }

        #expect(connection.isConnected)
        #expect(try storage.load().connection?.session.refreshToken == "wfr_stocke")
        #expect(stub.served.isEmpty)
    }

    // MARK: - Jeton refusé

    /// L'adresse et la session viennent de la même lecture : un client ne
    /// présente jamais à un serveur le jeton d'un autre.
    @Test func handsTheSessionWithTheAddressItIsValidFor() async throws {
        let connection = make(storage: InMemorySessionStorage(stored()), now: expiry - 60)
        connection.restore()

        let current = try await connection.validConnection()

        #expect(current.address == address)
        #expect(current.session.accessToken == "wfa_stocke")
    }

    /// Deux appelants à l'échéance : un seul rafraîchissement, deux succès.
    /// Celui qui rejoint reprend avant celui qui a lancé ; installée par ce
    /// dernier, la connexion n'était pas encore en place, et le premier
    /// repartait sur une annulation.
    @Test func handsTheRefreshedConnectionToEveryConcurrentCaller() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry)
        connection.restore()

        async let first = connection.validConnection()
        async let second = connection.validConnection()
        let connections = try await [first, second]

        #expect(connections.map(\.session.accessToken) == ["wfa_abc", "wfa_abc"])
        #expect(connections.map(\.address) == [address, address])
        #expect(stub.served.count == 1)
    }

    /// Un jeton révoqué avant son échéance : l'horloge le croit bon, le
    /// serveur l'a refusé. Le périmer fait rafraîchir au prochain appel au
    /// lieu de le présenter de nouveau.
    @Test func refreshesAnAccessTokenTheServerRefused() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry - 60)
        connection.restore()

        connection.expireAccessToken("wfa_stocke")
        let session = try await connection.validSession()

        #expect(session.accessToken == "wfa_abc")
        #expect(stub.served.map { $0.url?.path() } == ["/api/v2/auth/refresh"])
    }

    /// Plusieurs requêtes refusées ensemble : la première a déjà obtenu le
    /// jeton suivant quand la dernière signale le sien. Le périmer encore en
    /// ferait échanger un troisième — et le jeton de rafraîchissement tourne.
    @Test func ignoresARefusalOfATokenAlreadyReplaced() async throws {
        let stub = StubServer()
        stub.respond(status: 200, body: Self.tokens)
        let connection = make(storage: InMemorySessionStorage(stored()), stub: stub, now: expiry - 60)
        connection.restore()
        connection.expireAccessToken("wfa_stocke")
        _ = try await connection.validSession()

        connection.expireAccessToken("wfa_stocke")
        let session = try await connection.validSession()

        #expect(session.accessToken == "wfa_abc")
        #expect(stub.served.count == 1)
    }

    // MARK: - Fixtures

    private let expiry = Date(timeIntervalSince1970: 10_000)

    private let elsewhere = URL(string: "https://ailleurs.example.com/connexion")!

    // `nonisolated` : appelée depuis les réponses du serveur simulé, qui sont
    // des closures `@Sendable` hors du main actor.
    private nonisolated static func tokens(access: String, refresh: String, expiresIn: Int = 900) -> Data {
        Data("""
            {
              "access_token": "\(access)",
              "refresh_token": "\(refresh)",
              "token_type": "Bearer",
              "expires_in": \(expiresIn),
              "user": {
                "id": "6BA7B810-9DAD-11D1-80B4-00C04FD430C8",
                "username": "listener",
                "role": "user"
              },
              "device_id": "6BA7B811-9DAD-11D1-80B4-00C04FD430C8"
            }
            """.utf8)
    }

    private static let tokens = Data("""
        {
          "access_token": "wfa_abc",
          "refresh_token": "wfr_def",
          "token_type": "Bearer",
          "expires_in": 900,
          "user": {
            "id": "6BA7B810-9DAD-11D1-80B4-00C04FD430C8",
            "username": "listener",
            "role": "user"
          },
          "device_id": "6BA7B811-9DAD-11D1-80B4-00C04FD430C8"
        }
        """.utf8)

    /// Le compte de `stored()`.
    private var listener: CatalogAccount { CatalogAccount(server: address.origin, username: "listener") }

    /// Un autre compte du même serveur, fermé pour effacer.
    private var former: CatalogAccount { CatalogAccount(server: address.origin, username: "ancien") }

    private static let kept = PersonalAccountData(cursor: 12)

    private static func personalData(on repository: InMemoryPersonalDataRepository) -> PersonalDataStore {
        PersonalDataStore(
            source: InMemoryPersonalDataSource(holder: nil),
            repository: repository,
            retryPause: { _ in try await Task.sleep(for: .seconds(1_000_000)) },
        )
    }

    private func stored() -> StoredConnection {
        StoredConnection(
            address: address,
            session: ServerSession(
                accessToken: "wfa_stocke",
                refreshToken: "wfr_stocke",
                expiresAt: expiry,
                deviceId: UUID(),
                userId: UUID(),
                username: "listener",
            ),
        )
    }

    private func make(
        storage: SessionStorage = InMemorySessionStorage(),
        stub: StubServer = StubServer(),
        now: Date = Date(timeIntervalSince1970: 0),
        marker: SignOutMarker = InMemorySignOutMarker(),
    ) -> ServerConnection {
        let session = stub.session
        return ServerConnection(
            storage: storage,
            signOutMarker: marker,
            now: { now },
            makeClient: { AuthClient(server: $0, session: session, now: { now }) },
        )
    }

    /// Lance `body` dans une tâche du main actor, et ne rend la main qu'une
    /// fois qu'elle s'est suspendue pour la première fois.
    ///
    /// Un rendez-vous plutôt qu'un `Task.yield()`, qui ne garantit rien. La
    /// tâche signale son départ puis entre dans `body` dans la même
    /// exécution, et le main actor ne passe à la reprise du test qu'une fois
    /// cette exécution suspendue : un appel à `validSession()` a alors
    /// rejoint le rafraîchissement en vol, ou lancé le sien.
    private func started<Value: Sendable>(
        _ body: @escaping @MainActor () async throws -> Value,
    ) async -> Task<Value, Error> {
        let (departure, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            signal.finish()
            return try await body()
        }
        for await _ in departure {}
        return task
    }

    /// Demande une session, et se déconnecte si elle ne vient pas. Rend
    /// l'échec vu.
    private static func signOutOnFailure(_ connection: ServerConnection) async -> (any Error)? {
        do {
            _ = try await connection.validSession()
            return nil
        } catch {
            await connection.signOut()
            return error
        }
    }

    /// Une adresse Internet en « http:// », qui n'existe nulle part.
    private let clearText = ServerAddress("http://waveflow.invalid")

    private static let clearTextRefused =
        "iOS refuse « http:// » vers cette adresse. Utilise « https:// », ou l'adresse IP du serveur sur ton réseau local."

    /// Sans serveur simulé : le refus attendu est celui du système, pas une
    /// erreur que le test aurait écrite.
    private func makeOnTheRealNetwork() -> ServerConnection {
        let session = URLSession(configuration: .ephemeral)
        return ServerConnection(
            storage: InMemorySessionStorage(),
            signOutMarker: InMemorySignOutMarker(),
            makeClient: { AuthClient(server: $0, session: session) },
        )
    }

    private func callback(code: String, state: String) -> URL {
        URL(string: "app.waveflow.ios://auth?code=\(code)&state=\(state)")!
    }

    private func stateParameter(of authorization: URL) -> String? {
        URLComponents(url: authorization, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "state" }?.value
    }
}

/// Le navigateur système, qui autorise toujours : il rend la redirection avec
/// l'état reçu, et compte ses ouvertures.
private final class Browser {

    private(set) var opened = 0

    func authorize(_ authorization: URL) throws -> URL {
        opened += 1
        let state = try #require(
            URLComponents(url: authorization, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "state" }?.value,
        )
        return try #require(URL(string: "app.waveflow.ios://auth?code=un-code&state=\(state)"))
    }
}

/// Un trousseau illisible jusqu'à [recover], puis normal.
private nonisolated final class RecoveringStorage: SessionStorage, @unchecked Sendable {

    private let lock = NSLock()
    private let stored: SessionRecord
    private var isReadable = false

    init(_ stored: StoredConnection?, erasures: [CatalogAccount] = []) {
        self.stored = SessionRecord(stored, erasures: erasures)
    }

    func recover() {
        lock.withLock { isReadable = true }
    }

    func load() throws -> SessionRecord {
        try lock.withLock {
            guard isReadable else { throw KeychainError(status: -25308) }
            return stored
        }
    }

    func save(_ record: SessionRecord) throws {}
}
