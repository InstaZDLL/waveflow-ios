import Foundation
import Observation

/// La connexion au serveur WaveFlow : ce que l'application en sait, et ce
/// qu'elle sait en faire.
///
/// Porté au niveau de l'application comme les autres stores : le catalogue
/// distant, la lecture en flux et la synchronisation liront tous la même
/// session, et chacun ouvrant la sienne multiplierait les rafraîchissements
/// concurrents d'un jeton que le serveur fait tourner.
///
/// Il ne connaît ni `ASWebAuthenticationSession` ni la moindre vue : il rend
/// l'adresse à ouvrir et lit le retour. C'est ce qui le rend vérifiable sans
/// navigateur.
@Observable
@MainActor
final class ServerConnection {

    /// La connexion en cours, si elle existe.
    private(set) var connection: StoredConnection?

    /// Dernier échec de connexion, à montrer une fois puis à oublier.
    private(set) var failure: String?

    var isConnected: Bool { connection != nil }

    /// Le secret de l'échange en cours. Retenu entre l'ouverture du navigateur
    /// et le retour de la redirection, et jamais au-delà.
    private var pending: (pkce: PKCE, address: ServerAddress)?

    /// Rafraîchissement en vol, avec la génération pour laquelle il a été
    /// lancé. Voir [validConnection].
    private var refreshing: (task: Task<StoredConnection, Error>, generation: Int)?

    /// La génération qu'un refus du rafraîchissement a produite en oubliant
    /// la connexion. Voir [settled].
    private var refusedGeneration: Int?

    /// Change dès que la connexion cesse d'être celle qu'elle était :
    /// déconnexion, refus définitif, ou connexion à un autre serveur. Un
    /// rafraîchissement n'y touche pas — il prolonge la même connexion.
    ///
    /// Comparer la connexion elle-même ne suffirait pas : celui qui rejoint un
    /// rafraîchissement en cours la retrouve remplacée par sa version
    /// rafraîchie, qu'il n'a pourtant aucune raison de refuser.
    private var generation = 0

    /// Change à chaque tentative de connexion ouverte, abandonnée ou terminée.
    /// Un échange qui aboutit après coup n'a plus rien à installer.
    private var signInAttempt = 0

    /// Vrai de l'appui sur « Se connecter » à la fin de l'échange. Voir
    /// [signIn].
    private(set) var isSigningIn = false

    /// La vérification du serveur en vol, avant l'ouverture du navigateur.
    /// Voir [abandonCheck].
    private var checking: Task<Void, Error>?

    /// L'effacement des comptes en fermeture, à faire à la prochaine lecture
    /// réussie de l'enregistrement, avant d'en publier la session (D8 ter).
    /// Retenu tant qu'aucune lecture n'a réussi : un trousseau inaccessible
    /// au lancement ne fait pas publier, à la reprise d'un écran, une session
    /// dont les fermetures n'auraient pas été reprises.
    private var pendingErasures: (@MainActor (CatalogAccount) -> PersonalDataErasure)?

    private let storage: SessionStorage
    private let signOutMarker: SignOutMarker
    private let makeClient: @Sendable (ServerAddress) -> AuthClient
    private let now: @Sendable () -> Date

    init(
        storage: SessionStorage = KeychainSessionStorage(),
        signOutMarker: SignOutMarker = UserDefaultsSignOutMarker(),
        now: @escaping @Sendable () -> Date = { Date() },
        makeClient: @escaping @Sendable (ServerAddress) -> AuthClient = { AuthClient(server: $0) },
    ) {
        self.storage = storage
        self.signOutMarker = signOutMarker
        self.now = now
        self.makeClient = makeClient
    }

    // MARK: - Reprise

    /// Relit la connexion enregistrée. Idempotent.
    ///
    /// Un stockage illisible laisse l'application démarrer déconnectée plutôt
    /// que de la faire tomber : la musique locale n'a que faire du serveur, et
    /// se reconnecter reste possible.
    ///
    /// Une déconnexion que le stockage n'a pas pu effacer passe avant : la
    /// session qu'il garde a été quittée, et la relire la rétablirait — dans
    /// ce lancement, puisque chaque écran du serveur rappelle `restore()`,
    /// comme au suivant. Le retrait est retenté à la place, sans toucher aux
    /// fermetures pour effacer.
    ///
    /// - Parameter erase: l'effacement des données d'un compte — celui de
    ///   `PersonalDataStore`, que `WaveFlowApp` passe au lancement. Chaque
    ///   compte en fermeture pour effacer est effacé **avant** que la session
    ///   relue soit publiée (D8 ter) : aucun écran ne la voit, et la relève
    ///   comme la file d'écritures n'ont rien à faire sans elle. Tout se fait
    ///   ici, sans suspension, sur le main actor : aucune connexion,
    ///   déconnexion ni renouvellement ne passe entre la lecture, les
    ///   effacements et la publication. Les comptes effacés sortent des
    ///   fermetures ; ce qui échoue attend le lancement suivant, et la
    ///   session se publie quand même. Un enregistrement illisible n'efface
    ///   rien : une lecture ratée ne dit pas quels comptes ont été fermés.
    func restore(resumingErasures erase: (@MainActor (CatalogAccount) -> PersonalDataErasure)? = nil) {
        if let erase { pendingErasures = erase }
        guard connection == nil else { return }
        guard let stored = try? storage.load() else { return }

        var record = resumingPendingErasures(stored)
        let signedOut = signOutMarker.isSet
        if signedOut { record = record.closing() }
        // Une écriture refusée laisse la marque posée ; la session quittée
        // n'est pas publiée pour autant, `record` n'en a plus. Les comptes
        // effacés restent alors parmi les fermetures du stockage : le
        // lancement suivant les efface de nouveau, sans rien y trouver.
        if record == stored || (try? storage.save(record)) != nil {
            if signedOut { signOutMarker.set(false) }
        }
        connection = record.connection
    }

    func dismissFailure() { failure = nil }

    // MARK: - Connexion

    /// Se connecte à `address` : vérifie que le serveur se joint, ouvre le
    /// navigateur, échange ce qu'il rapporte.
    ///
    /// La vérification passe **avant** le navigateur pour deux raisons. iOS
    /// refuse « http:// » hors du réseau local, mais à l'application
    /// seulement : le navigateur laisserait taper un mot de passe, en clair,
    /// avant que l'échange échoue. Et la demande d'accès au réseau local naît
    /// de la première requête de l'application, qu'iOS peut refuser sans
    /// attendre la réponse : ce serait l'échange, dont le code ne sert qu'une
    /// fois.
    ///
    /// Un second appel pendant le premier ne fait rien : un double appui
    /// n'ouvre ni deux vérifications, ni deux navigateurs.
    ///
    /// - Parameter openBrowser: ouvre l'adresse d'autorisation et rend la
    ///   redirection ; lève si la personne referme le navigateur.
    func signIn(
        to address: ServerAddress,
        deviceName: String,
        openBrowser: (URL) async throws -> URL,
    ) async {
        guard !isSigningIn else { return }
        isSigningIn = true
        defer { isSigningIn = false }

        guard await canReach(address) else { return }

        let authorization = beginSignIn(to: address, deviceName: deviceName)
        do {
            let callback = try await openBrowser(authorization)
            await completeSignIn(callback: callback)
        } catch {
            // Navigateur refermé, le plus souvent. Rien à signaler : l'écran
            // revient au formulaire, ce qui dit déjà que rien n'a eu lieu. La
            // tentative est abandonnée pour qu'une redirection tardive ne
            // puisse plus rien installer.
            cancelSignIn()
        }
    }

    /// Abandonne la vérification en vol : l'écran de connexion a laissé la
    /// place à un autre, et le navigateur ne doit plus s'ouvrir.
    ///
    /// Sans effet une fois la vérification finie : l'écran qui disparaîtrait
    /// derrière le navigateur n'annule pas la connexion.
    func abandonCheck() {
        checking?.cancel()
    }

    /// Le serveur se joint-il ? Sinon, [failure] dit pourquoi — sauf après un
    /// abandon, dont personne n'attend de message.
    private func canReach(_ address: ServerAddress) async -> Bool {
        failure = nil
        let client = makeClient(address)
        let check = Task { try await client.reach() }
        checking = check
        defer { checking = nil }

        do {
            try await check.value
            // Une réponse arrivée juste avant l'abandon n'ouvre rien : annuler
            // une tâche déjà finie se lit quand même dans `isCancelled`
            // (mesuré). Garde non éprouvée par un test, qui ne saurait pas
            // glisser l'abandon entre la réponse et cette ligne.
            return !check.isCancelled
        } catch {
            if !check.isCancelled { failure = Self.unreachableMessage(for: error) }
            return false
        }
    }

    /// Prépare un échange et rend l'adresse à ouvrir dans le navigateur.
    ///
    /// Chaque appel tire un secret neuf : rouvrir le navigateur après un
    /// abandon ne doit pas rejouer l'état de la tentative précédente, qu'une
    /// redirection tardive pourrait encore rapporter.
    func beginSignIn(to address: ServerAddress, deviceName: String) -> URL {
        let pkce = PKCE()
        pending = (pkce, address)
        signInAttempt += 1
        failure = nil

        return makeClient(address).authorizationURL(for: pkce, deviceName: deviceName)
    }

    /// Termine l'échange à partir de la redirection.
    ///
    /// Le code est consommé par cette requête, réussie ou non : en cas
    /// d'échec, il faut relancer l'autorisation, jamais rejouer le même code.
    /// D'où l'abandon du secret dès l'entrée.
    func completeSignIn(callback: URL) async {
        guard let pending else {
            failure = "Aucune connexion n'était en cours."
            return
        }
        self.pending = nil

        guard let code = AuthClient.authorizationCode(from: callback, matching: pending.pkce) else {
            failure = "La réponse du serveur ne correspond pas à la demande."
            return
        }

        // L'échange peut durer, et la tentative être abandonnée entre-temps —
        // ou remplacée par une autre. Ce qui en revient alors n'a plus à
        // s'installer, ni même à se plaindre : le message porterait sur une
        // tentative que l'utilisateur a déjà quittée.
        let attempt = signInAttempt

        do {
            let session = try await makeClient(pending.address).exchange(code: code, with: pending.pkce)
            guard attempt == signInAttempt else { return }
            try persist(StoredConnection(address: pending.address, session: session))
        } catch {
            guard attempt == signInAttempt else { return }
            failure = Self.message(for: error)
        }
    }

    /// Abandonne un échange commencé — navigateur refermé, connexion annulée.
    func cancelSignIn() {
        pending = nil
        signInAttempt += 1
    }

    // MARK: - Déconnexion

    /// Révoque la session et l'oublie.
    ///
    /// L'oubli local ne dépend pas de la réponse du serveur : l'utilisateur a
    /// demandé que cet appareil n'ait plus accès, et lui laisser des jetons
    /// parce que le réseau manquait serait le contraire.
    func signOut() async {
        await signOutLocally()?()
    }

    /// Oublie la session tout de suite, sans rien attendre du réseau, et rend
    /// sa révocation au serveur, à lancer — `nil` sans session.
    ///
    /// Ce qu'il faut à qui a quelque chose à faire *après* la fermeture et
    /// qui ne doit pas dépendre du serveur : l'effacement des données du
    /// compte (D8 bis) ne peut pas attendre un `POST auth/logout` qui ne
    /// répond pas — l'app peut être tuée avant.
    ///
    /// - Parameter account: le compte dont les données vont être effacées
    ///   (« Se déconnecter et effacer ses données ») : il entre parmi les
    ///   fermetures pour effacer **dans la même écriture que la session
    ///   fermée** (D8 ter). Les deux atteignent le trousseau ensemble, ou pas
    ///   du tout ; un processus tué avant l'effacement le verra repris au
    ///   lancement suivant. Une écriture refusée ne confirme rien.
    func signOutLocally(erasingDataOf account: CatalogAccount? = nil) -> (@MainActor () async -> Void)? {
        guard let connection else { return nil }
        self.connection = nil
        generation += 1
        signInAttempt += 1
        refreshing?.task.cancel()
        refreshing = nil
        forgetStoredConnection(erasingDataOf: account)

        let client = makeClient(connection.address)
        return { await client.logout(connection.session) }
    }

    // MARK: - Usage

    /// Une session utilisable, rafraîchie si besoin.
    ///
    /// Un seul rafraîchissement en vol : le jeton **tourne**, donc deux appels
    /// concurrents en échangeraient deux et le second invaliderait le premier.
    /// Les appelants qui arrivent pendant celui qui court attendent son
    /// résultat au lieu d'en lancer un autre. Voir [validConnection].
    func validSession() async throws -> ServerSession {
        try await validConnection().session
    }

    /// Une session utilisable et l'adresse où elle vaut, lues ensemble.
    ///
    /// Ce qu'il faut à qui envoie une requête : demander l'adresse à part
    /// permettrait d'adresser à un serveur le jeton d'un autre, si la
    /// connexion change entre les deux lectures.
    ///
    /// La connexion rafraîchie est installée **par la tâche de
    /// rafraîchissement elle-même**, avant qu'elle rende la main. Installée
    /// par l'appelant qui l'a lancée, elle ne l'était qu'à la reprise de
    /// celui-ci — et celui qui avait rejoint reprend le premier : il trouvait
    /// une connexion encore périmée à côté de la session neuve. Désormais,
    /// quiconque voit la tâche finie voit aussi la connexion en place.
    func validConnection() async throws -> StoredConnection {
        guard let connection else { throw ServerError.unauthorized }
        guard connection.session.isExpired(at: now()) else { return connection }

        let generation = self.generation

        // Celui qui rejoint passe la même garde que celui qui a lancé : sans
        // elle, une déconnexion survenue pendant l'attente le laisserait
        // repartir avec des jetons dont plus personne ne veut.
        //
        // On ne rejoint qu'un rafraîchissement de la même génération : celui
        // d'une connexion remplacée échange le jeton de l'ancien titulaire, et
        // le rejoindre rendrait sa `CancellationError` — ou, s'il a déjà
        // réussi sans avoir été effacé, la connexion de l'ancien titulaire.
        let task: Task<StoredConnection, Error>
        if let refreshing, refreshing.generation == generation {
            task = refreshing.task
        } else {
            task = refresh(connection, from: generation)
            refreshing = (task, generation)
        }
        // Seulement si c'est encore la nôtre : une déconnexion suivie d'une
        // reconnexion peut en avoir lancé une autre pendant l'attente, et
        // l'effacer laisserait le prochain appelant en démarrer une troisième
        // — deux rafraîchissements concurrents sur un jeton qui tourne.
        defer { if refreshing?.task == task { refreshing = nil } }

        let refreshed: StoredConnection
        do {
            refreshed = try await task.value
        } catch {
            throw settled(error, from: generation)
        }
        return try stillCurrent(refreshed, from: generation)
    }

    /// Tient pour périmé un jeton d'accès que le serveur vient de refuser.
    ///
    /// Un jeton peut être révoqué avant son échéance — depuis un autre
    /// appareil, par exemple : l'horloge le croit bon, le serveur répond 401.
    /// Le prochain [validSession] le rafraîchit au lieu de le présenter de
    /// nouveau. Sans effet si la session a changé depuis : un autre appelant
    /// a déjà obtenu le jeton suivant, et le périmer en ferait échanger un
    /// troisième.
    ///
    /// En mémoire seulement : le rafraîchissement qui suivra enregistrera la
    /// paire neuve, et l'ancienne relue au démarrage suivant se ferait refuser
    /// de la même façon.
    func expireAccessToken(_ accessToken: String) {
        guard let connection, connection.session.accessToken == accessToken else { return }
        let session = connection.session
        self.connection = StoredConnection(
            address: connection.address,
            session: ServerSession(
                accessToken: session.accessToken,
                refreshToken: session.refreshToken,
                expiresAt: .distantPast,
                deviceId: session.deviceId,
                userId: session.userId,
                username: session.username,
            ),
        )
    }

    /// L'effacement de `account`, fait sur le moment : son compte sort des
    /// fermetures pour effacer (D8 ter).
    ///
    /// À n'appeler que pour un effacement fait (`PersonalDataErasure.erased`) :
    /// un compte rouvert depuis sa fermeture voit le sien abandonné, et une
    /// nouvelle fermeture du même compte reste alors à reprendre. Un
    /// enregistrement illisible ou une écriture refusée laissent la
    /// fermeture : le lancement suivant efface de nouveau, sans rien trouver.
    func erasureDone(of account: CatalogAccount) {
        guard let record = try? storage.load() else { return }
        let next = record.erased(account)
        guard next != record else { return }
        try? storage.save(next)
    }

    // MARK: - Interne

    /// Échange le jeton de rafraîchissement, puis installe la connexion
    /// prolongée — ou oublie la connexion si le serveur refuse.
    ///
    /// Si la connexion a changé pendant l'échange, rien n'est installé ni
    /// oublié, et la tâche lève `CancellationError`, quelle que soit la
    /// réponse : acceptée, refusée ou en échec.
    ///
    /// Sur le main actor, comme tout ce type : l'installation se fait dans la
    /// tâche, avant qu'elle rende sa valeur. Voir [validConnection].
    private func refresh(
        _ connection: StoredConnection,
        from generation: Int,
    ) -> Task<StoredConnection, Error> {
        Task { [makeClient] in
            do {
                let session = try await makeClient(connection.address).refresh(connection.session)

                // La connexion a pu changer pendant l'attente — déconnexion, ou
                // connexion à un autre serveur. Réinstaller la session ici la
                // ressusciterait dans le premier cas, et dans le second poserait
                // les jetons d'un serveur sous l'adresse d'un autre.
                guard self.generation == generation else { throw CancellationError() }

                let refreshed = StoredConnection(address: connection.address, session: session)
                self.connection = refreshed

                // L'enregistrement passe après, et son échec ne fait pas échouer
                // l'appel — contrairement à la connexion initiale. À ce stade
                // l'ancien jeton de rafraîchissement est déjà consommé : refuser
                // le nouveau parce que le trousseau n'a pas voulu de lui
                // laisserait une session morte en mémoire, et le prochain appel
                // se ferait refuser pour de bon. Au pire la connexion ne
                // survivra pas au prochain démarrage.
                //
                // Les fermetures pour effacer restent telles qu'elles sont :
                // relues juste avant, réécrites avec la session prolongée.
                // Un trousseau inaccessible ne reçoit rien plutôt que de les
                // perdre.
                if let record = try? self.recordForWriting() {
                    try? self.storage.save(record.refreshing(refreshed))
                }

                return refreshed
            } catch ServerError.unauthorized {
                // Le jeton de rafraîchissement est mort — révoqué, ou déjà
                // échangé. Rien ne le ranimera : garder la connexion ferait
                // boucler chaque appel sur le même refus.
                //
                // À condition que le refus porte encore sur la connexion
                // courante : se déconnecter puis se reconnecter pendant
                // l'attente ferait autrement effacer la nouvelle session sur un
                // refus adressé à l'ancienne. Et ceux qui attendaient renoncent
                // alors sur une annulation, comme pour un rafraîchissement
                // réussi trop tard : « session refusée » parlerait d'une
                // connexion que l'application a déjà quittée, à qui vient
                // peut-être d'en ouvrir une autre.
                guard self.generation == generation else { throw CancellationError() }
                self.connection = nil
                self.generation += 1
                refusedGeneration = self.generation
                forgetStoredConnection()
                throw ServerError.unauthorized
            } catch {
                // Serveur indisponible, réseau coupé, redirection refusée (un
                // relais a répondu, pas le serveur) : sans changement de
                // connexion, l'échec reste tel quel — réessayable, et la
                // connexion gardée. Après un changement, il porte sur une
                // connexion quittée, comme le refus ci-dessus, et l'attendre
                // depuis la nouvelle n'a pas à l'afficher.
                guard self.generation == generation else { throw CancellationError() }
                throw error
            }
        }
    }


    /// Retient une connexion neuve, sur disque puis en mémoire.
    ///
    /// L'écriture d'abord : à la connexion, un trousseau qui refuse doit se
    /// dire tout de suite plutôt que de laisser une session qui aura disparu au
    /// prochain démarrage sans que personne ne sache pourquoi. Rien n'est perdu
    /// à recommencer — le raisonnement s'inverse au rafraîchissement, où
    /// l'ancien jeton est déjà dépensé ; voir [validSession].
    ///
    /// Le compte ouvert sort des fermetures pour effacer dans la même
    /// écriture (D8 ter) : une reconnexion annule son effacement, durablement.
    /// Celles des autres comptes restent.
    ///
    /// Si aucune relecture n'a encore réussi depuis le lancement (un trousseau
    /// inaccessible jusque-là), la reprise des effacements se fait ici, avant
    /// que la session neuve paraisse — après l'annulation de celui du compte
    /// qui se reconnecte.
    private func persist(_ connection: StoredConnection) throws {
        try storage.save(resumingPendingErasures(recordForWriting().opening(connection)))
        // La connexion enregistrée est désormais celle-ci : il n'y a plus de
        // session quittée à effacer, et la laisser marquée ferait oublier la
        // nouvelle au prochain démarrage.
        signOutMarker.set(false)
        // Le rafraîchissement de l'ancienne connexion n'est plus à rejoindre :
        // [validConnection] ne le ferait de toute façon pas — il n'est pas de
        // cette génération —, mais rien ne sert de le retenir.
        refreshing = nil
        self.connection = connection
        generation += 1
    }

    /// Efface la connexion enregistrée, ou marque la déconnexion comme due si
    /// le stockage refuse.
    ///
    /// Ni erreur levée ni message : la connexion est déjà quittée en mémoire,
    /// et la marque empêche toute reprise de la rétablir. Il ne reste que des
    /// jetons inutilisés dans le trousseau, que la prochaine reprise tente à
    /// nouveau d'effacer — et que la révocation de `signOut()` a déjà rendus
    /// caducs côté serveur quand le réseau répondait.
    ///
    /// Limite connue : le trousseau survit à la désinstallation de
    /// l'application, pas `UserDefaults`. Réinstallée avant que l'effacement
    /// ait abouti, elle relirait la session quittée — révoquée si le réseau
    /// répondait à la déconnexion, et refusée alors au premier
    /// rafraîchissement.
    ///
    /// Les fermetures pour effacer restent ; `account` s'y ajoute, dans la
    /// même écriture que la session retirée.
    private func forgetStoredConnection(erasingDataOf account: CatalogAccount? = nil) {
        do {
            try storage.save(recordForWriting().closing(erasingDataOf: account))
            signOutMarker.set(false)
        } catch {
            signOutMarker.set(true)
        }
    }

    /// `record` après la reprise des effacements en attente (D8 ter), s'il y
    /// en a une : elle ne se fait qu'une fois, à la première lecture réussie.
    private func resumingPendingErasures(_ record: SessionRecord) -> SessionRecord {
        guard let erase = pendingErasures else { return record }
        pendingErasures = nil
        return record.resumingErasures(erase)
    }

    /// L'enregistrement à changer, relu juste avant chaque écriture pour
    /// qu'elle garde ce qu'elle ne touche pas : la session pour une
    /// fermeture, les fermetures pour une session.
    ///
    /// Un enregistrement qui ne se décode plus repart de rien : il ne se
    /// relira jamais, et refuser de l'écraser empêcherait toute connexion. Ses
    /// fermetures, illisibles, sont perdues de toute façon. Un trousseau
    /// inaccessible, lui, lève : écrire sans l'avoir lu les effacerait.
    private func recordForWriting() throws -> SessionRecord {
        do {
            return try storage.load()
        } catch is UnreadableSessionRecord {
            return .empty
        }
    }

    /// L'échec d'un rafraîchissement tel que l'appelant lancé à `generation`
    /// doit le voir.
    ///
    /// La tâche contrôle la génération quand la réponse arrive, mais
    /// l'appelant ne reprend qu'après : une déconnexion ou une autre
    /// connexion peuvent s'intercaler. L'échec porte alors sur une connexion
    /// quittée, et devient une annulation.
    ///
    /// Sauf le refus de ce rafraîchissement-là : en oubliant la connexion, il
    /// a lui-même avancé la génération d'un cran. Tant que rien d'autre n'est
    /// venu depuis, c'est un vrai refus, et il remonte tel quel.
    private func settled(_ error: any Error, from generation: Int) -> any Error {
        if self.generation == generation { return error }
        if case ServerError.unauthorized = error,
           self.generation == generation + 1,
           refusedGeneration == self.generation {
            return error
        }
        return CancellationError()
    }

    /// Rend la connexion rafraîchie si elle prolonge encore celle de
    /// l'application, et abandonne sinon.
    ///
    /// L'échec est une annulation et non un refus : le serveur n'a rien
    /// refusé, c'est l'état local qui est passé à autre chose.
    private func stillCurrent(_ connection: StoredConnection, from generation: Int) throws -> StoredConnection {
        guard self.generation == generation else { throw CancellationError() }
        return connection
    }

    /// Ce que l'écran de connexion dit d'un serveur qui ne se joint pas. Les
    /// mots d'Android, au tutoiement, pour tout ce qui n'est pas le refus
    /// d'iOS : l'accès au réseau local refusé ne s'y distingue pas d'une panne.
    private static func unreachableMessage(for error: Error) -> String {
        isClearTextRefusal(error)
            ? clearTextRefused
            : "Serveur injoignable. Vérifie l'adresse et le réseau, puis réessaie."
    }

    private static let clearTextRefused =
        "iOS refuse « http:// » vers cette adresse. Utilise « https:// », ou l'adresse IP du serveur sur ton réseau local."

    /// App Transport Security : « http:// » n'est permis que sur le réseau
    /// local (`Info.plist`).
    private static func isClearTextRefusal(_ error: Error) -> Bool {
        (error as? URLError)?.code == .appTransportSecurityRequiresSecureConnection
    }

    /// Ce que l'écran de connexion dit d'un échange en échec.
    ///
    /// Pour [completeSignIn] seulement : une adresse vient d'être saisie, et
    /// demander de la vérifier a un sens. Un renouvellement, lui, lève son
    /// erreur à l'appelant sans passer ici.
    private static func message(for error: Error) -> String {
        switch error {
        case ServerError.unauthorized:
            "Le serveur a refusé la connexion."
        case ServerError.notFound:
            "Ce serveur ne propose pas WaveFlow à cette adresse."
        case ServerError.redirected:
            // Jamais suivie : c'est à l'utilisateur de corriger l'adresse,
            // comme sur Android. Celle que le relais désigne ne se montre pas.
            "Le serveur renvoie vers une autre adresse. Vérifie l'adresse saisie."
        case let error as ServerError where error.isRetriable:
            "Le serveur n'est pas disponible. Réessaie dans un instant."
        case let error where isClearTextRefusal(error):
            // La vérification l'a normalement déjà dit ; rien ne garantit
            // que les deux requêtes reçoivent la même réponse du système.
            clearTextRefused
        case is KeychainError:
            "La connexion n'a pas pu être enregistrée sur cet appareil."
        default:
            "La connexion a échoué."
        }
    }
}
