import Foundation

/// Les relevés complets commencés depuis la dernière relève par le flux, par
/// bibliothèque, et celles que trois essais n'ont pas suffi à relever (U15).
/// Une référence : une tournée les laisse à la suivante.
@MainActor
final class CatalogSurveyAttempts {

    private(set) var counts: [String: Int] = [:]
    private(set) var paused: Set<String> = []

    /// Un relevé commence depuis la première ligne.
    func begin(_ id: String) { counts[id, default: 0] += 1 }

    /// Un relevé interrompu reprend : c'est encore son essai, le premier si le
    /// processus a oublié les autres.
    func resume(_ id: String) { counts[id] = max(counts[id, default: 0], 1) }

    func succeed(_ id: String) { counts[id] = nil }

    func pause(_ id: String) {
        counts[id] = nil
        paused.insert(id)
    }

    /// Un accord les relance : leurs essais repartent de zéro.
    func allow(_ ids: Set<String>) {
        for id in ids { counts[id] = nil }
        paused.subtract(ids)
    }

    func reset() {
        counts = [:]
        paused = []
    }
}

/// Une tournée de relève d'un compte : le flux d'événements de ses
/// bibliothèques, puis les relevés complets que le réseau ou un accord permet,
/// ou l'estimation qui précède cet accord.
///
/// Les requêtes partent du main actor, où vit la session ; la base travaille
/// hors de lui. Chaque étape s'arrête en levant : [CatalogCopyStop] n'est pas
/// une panne, [CatalogCopyUnavailable] est celle de l'appareil, tout le reste
/// celle du serveur.
@MainActor
final class CatalogCopyRound {

    private let account: CatalogAccount
    private let source: any CatalogCopySource
    private let repository: any CatalogCopyRepository
    private let attempts: CatalogSurveyAttempts
    private let consent: CatalogSurveyConsent
    private let occasion: () -> CatalogCopyOccasion
    private let isCurrent: () -> Bool
    private let onLibraries: ([CopiedLibrary]) -> Void

    /// Pris au départ, avant la première requête : ce que la tournée a lu avant
    /// un effacement du compte ne s'écrit pas après lui (D6).
    private let lease: CatalogCopyLease

    /// L'occasion où la dernière requête est partie ; `nil` avant la première.
    private(set) var lastOccasion: CatalogCopyOccasion?

    /// U15.
    static let maxAttempts = 3

    private static let pageSize = CatalogPage.maxSize

    init(
        account: CatalogAccount,
        source: any CatalogCopySource,
        repository: any CatalogCopyRepository,
        attempts: CatalogSurveyAttempts,
        consent: CatalogSurveyConsent,
        occasion: @escaping () -> CatalogCopyOccasion,
        isCurrent: @escaping () -> Bool,
        onLibraries: @escaping ([CopiedLibrary]) -> Void,
    ) {
        self.account = account
        self.source = source
        self.repository = repository
        self.attempts = attempts
        self.consent = consent
        self.occasion = occasion
        self.isCurrent = isCurrent
        self.onLibraries = onLibraries
        lease = repository.lease(for: account.storageKey)
    }

    // MARK: - Ce qui est à faire

    /// Retire au passage de l'accord et de la demande les relevés qui n'ont plus
    /// lieu d'être : l'un a pu aboutir à l'instant où l'utilisateur répondait.
    func hasSurveyToRun() async throws -> Bool {
        try await librariesLimitingConsent().contains(where: canSurvey)
    }

    private func librariesLimitingConsent() async throws -> [CopiedLibrary] {
        let libraries = try await libraries()
        consent.limit(to: libraries.filter(\.needsSurvey))
        return libraries
    }

    /// Vrai si le relevé complet de `library` peut partir ou continuer sur le
    /// réseau du moment (U14).
    private func canSurvey(_ library: CopiedLibrary) -> Bool {
        guard library.needsSurvey, !attempts.paused.contains(library.id) else { return false }
        return switch occasion().link.link {
        case .free: true
        case .metered: consent.covers(library.id)
        case .absent: false
        }
    }

    // MARK: - Flux d'événements

    /// Rattrape chaque copie que sa bibliothèque a dépassée. Sans rien de neuf,
    /// elle ne coûte que la liste des bibliothèques (C6).
    func followEvents() async throws {
        let heads = try await readHeads()
        for library in try await libraries() {
            guard !library.needsSurvey, let head = heads[library.id], let cursor = library.cursor else { continue }
            if head < cursor {
                // Le serveur est reparti d'une sauvegarde : son flux n'est plus
                // celui que la copie a suivi.
                try await markStale(library)
            } else if head > cursor {
                try await catchUp(library, from: cursor)
            }
        }
    }

    private func markStale(_ library: CopiedLibrary) async throws {
        try await store { try $0.markStale(library, lease: $1) }
        _ = try await libraries()
    }

    private func catchUp(_ library: CopiedLibrary, from start: Int64) async throws {
        var library = library
        var cursor = start
        while true {
            let page: LibraryEventsPage
            do {
                page = try await ask { [cursor, id = library.id] in
                    try await source.events(inLibrary: id, after: cursor, limit: Self.pageSize, for: account)
                }
            } catch ServerError.operationConflict {
                // Trop ancien : la copie reste, et attend un relevé complet.
                return try await markStale(library)
            } catch ServerError.notFound {
                // Le compte n'en est plus : la prochaine liste des
                // bibliothèques la retirera.
                return
            }
            // Un curseur qui n'avance pas, avec des pages annoncées encore,
            // relirait la même sans fin.
            if page.hasMore, page.nextCursor <= cursor { throw ServerError.unexpected(status: 200, code: nil) }
            cursor = page.nextCursor
            library.cursor = cursor
            try await apply(page, to: library)
            if !page.hasMore { return }
        }
    }

    /// Relit ce que `page` nomme, puis l'écrit avec son curseur, que porte
    /// `library`.
    private func apply(_ page: LibraryEventsPage, to library: CopiedLibrary) async throws {
        // Seule la dernière action sur une entité compte : sa fiche relue porte
        // déjà les autres.
        var removals: [ServerEntity: Bool] = [:]
        for event in page.events { removals[event.entity] = event.isRemoval }
        let named = CatalogRecordIDs(removals.keys)
        let toRead = CatalogRecordIDs(removals.filter { !$0.value }.keys)

        let records = try await completed(try await read(toRead), asked: toRead, for: library)
            .inLibrary(library.id)
        // Une entité nommée dont aucune fiche ne revient n'est plus au
        // compte : supprimée, ou un titre devenu un autre fichier d'un autre
        // (C2).
        let removed = named.subtracting(records.ids)
        try await store { try $0.apply(records, removing: removed, advancing: library, isLast: !page.hasMore, lease: $1) }
    }

    /// Ajoute à `records` les albums et les artistes qu'elles citent et que la
    /// copie n'a pas : le serveur peut n'annoncer qu'un titre qui revient (C4).
    ///
    /// La boucle finit : ce qui a été demandé une fois ne l'est plus, et rien
    /// d'autre n'entre ([read(_:)]).
    private func completed(
        _ records: CatalogRecords,
        asked: CatalogRecordIDs,
        for library: CopiedLibrary,
    ) async throws -> CatalogRecords {
        var records = records
        var asked = asked
        while true {
            let cited = records.cited.subtracting(asked)
            let missing = try await store { repository, _ in try repository.missing(cited, in: library) }
            if missing.isEmpty { return records }
            asked = asked.union(missing)
            records = records + (try await read(missing))
        }
    }

    /// Les fiches de `ids`, et elles seules : une fiche que personne n'a
    /// demandée en ferait relire d'autres.
    private func read(_ ids: CatalogRecordIDs) async throws -> CatalogRecords {
        var records = CatalogRecords()
        for chunk in ids.chunks(of: Self.pageSize) {
            let answer = try await ask { try await source.records(chunk, for: account) }
            records = records + answer.named(in: chunk)
        }
        return records
    }

    // MARK: - Estimation

    /// La demande à montrer avant de relever sur un réseau facturé ; `nil` si
    /// aucun relevé complet n'attend (U14, Q14).
    ///
    /// Elle n'écrit aucune ligne, et ce qui ne tient pas dans son budget manque
    /// à la demande plutôt que de l'empêcher.
    func estimate() async throws -> CatalogSurveyRequest? {
        let transfer = CatalogTransfer(budget: CatalogSurveyVolume.estimateBudget)
        let heads = try await withinBudget { try await readHeads(metering: transfer) }
        let due = try await libraries().filter(\.needsSurvey).map { $0.resumed(under: heads ?? [:]) }
        guard !due.isEmpty else { return nil }

        var measures = CatalogMeasures()
        guard heads != nil, let songs = try await withinBudget({ try await countSongs(of: due, metering: transfer) })
        else { return CatalogSurveyRequest(for: due, measures: measures) }
        measures.songs = songs
        // Une liste dont l'échantillon n'a pas tenu reste sans poids, et le
        // volume inconnu.
        _ = try await withinBudget {
            for list in CatalogList.allCases {
                let page = try await ask {
                    try await source.page(
                        of: list,
                        inLibrary: nil,
                        offset: 0,
                        limit: CatalogSurveyVolume.sampleSize,
                        for: account,
                        metering: transfer,
                    )
                }
                measures.weights.sample(page.weight, of: list)
            }
        }
        return CatalogSurveyRequest(for: due, measures: measures)
    }

    private func countSongs(
        of libraries: [CopiedLibrary],
        metering transfer: CatalogTransfer,
    ) async throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for library in libraries {
            counts[library.id] = try await ask {
                try await source.songCount(inLibrary: library.id, for: account, metering: transfer)
            }
        }
        return counts
    }

    /// `nil` si le budget a coupé `read`.
    private func withinBudget<Answer>(_ read: () async throws -> Answer) async throws -> Answer? {
        do {
            return try await read()
        } catch is CatalogTransfer.Exceeded {
            return nil
        }
    }

    // MARK: - Relevé complet

    /// Relève chaque bibliothèque qui l'attend, tant que le réseau le permet.
    func runSurveys(onStart: () -> Void) async throws {
        for library in try await libraries() where canSurvey(library) {
            onStart()
            try await survey(library.id)
        }
    }

    /// Relève `id` jusqu'à ce que sa tête n'ait pas bougé pendant la lecture,
    /// en trois essais au plus (U15).
    private func survey(_ id: String) async throws {
        var head = try await readHeads(metering: agreedTransfer)[id]
        while let current = head {
            guard var read = try await readAll(id, head: current) else { return }
            head = try await readHeads(metering: agreedTransfer)[id]
            guard head == current else { continue }
            // Renommée pendant le relevé, sans que sa tête bouge : la ligne lue
            // au départ remettrait l'ancien nom.
            if let name = try await libraries().first(where: { $0.id == id })?.name { read.name = name }
            try await store { [read] in try $0.publish(read, lease: $1) }
            attempts.succeed(id)
            // La demande aussi : elle ne propose plus que ce qui reste dû.
            _ = try await librariesLimitingConsent()
            return
        }
    }

    /// Ce qui compte une requête sous l'accord : sur un réseau facturé
    /// seulement. Une requête partie sur lui compte en entier, même s'il change
    /// avant la fin de sa réponse.
    private var agreedTransfer: CatalogTransfer? {
        occasion().link.link == .metered ? consent.agreement?.transfer : nil
    }

    /// Un essai sur `head` ; `nil` s'il s'arrête avant sa dernière ligne.
    private func readAll(_ id: String, head: Int64) async throws -> CopiedLibrary? {
        // Relue : la lecture des têtes a pu la retirer.
        guard let known = try await libraries().first(where: { $0.id == id }),
              var library = try await resumedOrBegun(known, head: head)
        else { return nil }
        for list in CatalogList.allCases {
            while !library[list].isDone {
                guard let advanced = try await readPage(of: list, in: library) else { return nil }
                library = advanced
            }
        }
        return library
    }

    /// Le relevé interrompu, s'il a commencé sur `head` ; sinon un nouveau,
    /// depuis la première ligne.
    ///
    /// - Returns: `nil` après trois essais : la bibliothèque attend la
    ///   prochaine relève, et ce qui était lu, sans valeur, s'en va.
    private func resumedOrBegun(_ library: CopiedLibrary, head: Int64) async throws -> CopiedLibrary? {
        if library.draft != nil, library.head == head {
            attempts.resume(library.id)
            return library
        }
        guard attempts.counts[library.id, default: 0] < Self.maxAttempts else {
            try await store { try $0.abandonSurvey(of: library, lease: $1) }
            attempts.pause(library.id)
            consent.end(for: library.id)
            _ = try await libraries()
            return nil
        }
        attempts.begin(library.id)
        return try await store { try $0.beginSurvey(of: library, head: head, lease: $1) }
    }

    /// Lit et écrit une page, à la taille que le réseau du moment permet (Q13).
    ///
    /// - Returns: `nil` si le relevé s'arrête ici, pour reprendre à cette ligne :
    ///   le réseau est devenu facturé sans accord, ou le plafond est atteint.
    private func readPage(of list: CatalogList, in library: CopiedLibrary) async throws -> CopiedLibrary? {
        let offset = library[list].read
        var limit = Self.pageSize
        // Sans lui, la page refuse elle-même un réseau facturé : une page de 500
        // n'a pas été taillée pour le forfait, même sous un accord.
        var transfer: CatalogTransfer?
        if occasion().link.link == .metered {
            guard let agreement = consent.agreement, agreement.libraries.contains(library.id) else { return nil }
            guard agreement.remaining > 0 else {
                try await askAgain(after: agreement)
                return nil
            }
            limit = CatalogSurveyVolume.pageSize(
                remaining: agreement.remaining,
                reference: agreement.measures.weights.reference(of: list),
            )
            transfer = agreement.transfer
        }
        let page = try await ask { [limit, transfer] in
            try await source.page(
                of: list,
                inLibrary: library.id,
                offset: offset,
                limit: limit,
                for: account,
                metering: transfer,
            )
        }
        consent.observe(page.weight, of: list)
        var advanced = library
        advanced[list] = CopiedLibrary.Progress(read: offset + page.count, isDone: page.count < limit)
        let records = page.records.inLibrary(library.id)
        try await store { [advanced] in try $0.writePage(records, advancing: advanced, lease: $1) }
        return advanced
    }

    /// Le plafond est atteint : l'accord prend fin, et un nouveau se demande sur
    /// ce qui reste (Q10). Tout reste si la tête a bougé : elle se relit donc,
    /// pour quelques centaines d'octets que le transfert compte.
    private func askAgain(after agreement: CatalogSurveyConsent.Agreement) async throws {
        let heads = try await readHeads(metering: agreement.transfer)
        let left = try await libraries()
            .filter { agreement.libraries.contains($0.id) }
            .map { $0.resumed(under: heads) }
        // Le compte a pu quitter ses bibliothèques : plus rien à redemander.
        consent.ask(left.isEmpty ? nil : CatalogSurveyRequest(
            for: left,
            measures: agreement.measures,
            alreadyReceived: agreement.alreadyReceived + agreement.transfer.received,
        ))
    }

    // MARK: - Requêtes et base

    /// La tête du flux de chaque bibliothèque du compte ; la copie s'aligne sur
    /// leur liste.
    private func readHeads(metering transfer: CatalogTransfer? = nil) async throws -> [String: Int64] {
        let present = try await ask { try await source.libraries(for: account, metering: transfer) }
        try await store { try $0.align(present, lease: $1) }
        _ = try await libraries()
        let heads = Dictionary(present.map { ($0.id, $0.head) }, uniquingKeysWith: { first, _ in first })
        consent.heads = heads
        return heads
    }

    /// Les bibliothèques telles que la base les garde, montrées au passage.
    private func libraries() async throws -> [CopiedLibrary] {
        let libraries = try await store { try $0.libraries(of: $1.account) }
        onLibraries(libraries)
        return libraries
    }

    /// Une requête, tant que la session n'a pas changé. Sans réseau, elle ne
    /// part pas : elle échouerait comme si le serveur ne répondait pas. Un échec
    /// remonte tel quel : [lastOccasion] dit sous quelle occasion elle est partie, et le
    /// store retente aussitôt celle que le réseau perdu ou la suspension a
    /// coupée (C7).
    private func ask<Answer>(_ request: () async throws -> Answer) async throws -> Answer {
        guard isCurrent() else { throw CatalogCopyStop.session }
        let start = occasion()
        guard start.link.link != .absent else { throw CatalogCopyStop.network }
        lastOccasion = start
        do {
            let answer = try await request()
            guard isCurrent() else { throw CatalogCopyStop.session }
            return answer
        } catch is MeteredNetworkRefused {
            throw CatalogCopyStop.network
        }
    }

    /// Un travail de la base, hors du fil principal. Une session changée
    /// pendant ce temps arrête la tournée avant qu'elle montre les
    /// bibliothèques d'un autre compte (garde non éprouvée).
    private func store<Result: Sendable>(
        _ work: @escaping @Sendable (any CatalogCopyRepository, CatalogCopyLease) throws -> Result,
    ) async throws -> Result {
        let result = try await Self.perform(work, on: repository, lease)
        guard isCurrent() else { throw CatalogCopyStop.session }
        return result
    }

    @concurrent
    private nonisolated static func perform<Result: Sendable>(
        _ work: @Sendable (any CatalogCopyRepository, CatalogCopyLease) throws -> Result,
        on repository: any CatalogCopyRepository,
        _ lease: CatalogCopyLease,
    ) async throws -> Result {
        do {
            return try work(repository, lease)
        } catch let erased as CatalogCopyErased {
            throw erased
        } catch {
            throw CatalogCopyUnavailable(underlying: error)
        }
    }
}

private nonisolated extension CatalogRecordIDs {

    init(_ entities: some Sequence<ServerEntity>) {
        for entity in entities {
            switch entity.kind {
            case .track: songs.insert(entity.id)
            case .album: albums.insert(entity.id)
            case .artist: artists.insert(entity.id)
            }
        }
    }
}
