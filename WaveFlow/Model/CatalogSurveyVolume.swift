import Foundation

// Ce que pèse un relevé complet sur un réseau facturé (U14, Q10 à Q14
// d'Android) : rien que des calculs, éprouvés dans le harnais Linux.

/// Les octets reçus sur un réseau facturé, d'une requête à l'autre :
/// compressés, corps des réponses seulement.
@MainActor
final class CatalogTransfer {

    /// Le plus qu'elle puisse recevoir ; `nil`, sans limite. Une réponse qui la
    /// passerait s'arrête en route et lève [Exceeded].
    let budget: Int64?

    private(set) var received: Int64 = 0

    init(budget: Int64? = nil) { self.budget = budget }

    /// Ce qui reste de [budget].
    var remaining: Int64? { budget.map { max(0, $0 - received) } }

    func add(_ bytes: Int64) { received += bytes }

    /// Une réponse ne tient pas dans [budget]. Ce qu'elle a déjà pesé n'est pas
    /// compté : rien d'autre ne doit partir sur ce transfert.
    nonisolated struct Exceeded: Error {}
}

/// Le poids compressé des lignes d'une page, estimé (Q13) : la taille de chaque
/// ligne dans le JSON, multipliée par le taux de compression de la page.
nonisolated struct CatalogPageWeight: Equatable, Sendable {

    var rows = 0
    var total = 0.0
    var heaviest = 0.0

    init() {}

    /// - Parameters:
    ///   - sizes: la taille de chaque ligne, en octets de JSON.
    ///   - body: celle de la réponse entière, décompressée.
    ///   - received: celle de la réponse telle qu'elle est passée sur le
    ///     réseau. Zéro, d'un cache ou d'une mesure absente, ne dit rien de la
    ///     compression : la page est alors tenue pour non compressée.
    init(sizes: [Int], body: Int, received: Int64) {
        let rate = body > 0 && received > 0 ? Double(received) / Double(body) : 1
        rows = sizes.count
        total = Double(sizes.reduce(0, +)) * rate
        heaviest = Double(sizes.max() ?? 0) * rate
    }

    static func + (lhs: CatalogPageWeight, rhs: CatalogPageWeight) -> CatalogPageWeight {
        var sum = lhs
        sum.rows += rhs.rows
        sum.total += rhs.total
        sum.heaviest = max(lhs.heaviest, rhs.heaviest)
        return sum
    }
}

/// Ce qu'on sait du poids des lignes, liste par liste (U14).
nonisolated struct CatalogListWeights: Equatable, Sendable {

    private var samples: [CatalogList: Double] = [:]
    private var seen: [CatalogList: CatalogPageWeight] = [:]

    /// La ligne la plus lourde déjà vue de `list` ; `nil` avant la première. Elle
    /// ne fait que monter.
    func reference(of list: CatalogList) -> Double? { seen[list]?.heaviest }

    /// Le poids moyen d'une ligne de `list` : celui de l'estimation, sinon celui
    /// des pages reçues.
    func average(of list: CatalogList) -> Double? {
        samples[list] ?? seen[list].map { $0.total / Double($0.rows) }
    }

    /// L'échantillon de l'estimation. Vide, il dit une liste vide : elle ne pèse
    /// rien.
    mutating func sample(_ page: CatalogPageWeight, of list: CatalogList) {
        samples[list] = page.rows == 0 ? 0 : page.total / Double(page.rows)
        observe(page, of: list)
    }

    mutating func observe(_ page: CatalogPageWeight, of list: CatalogList) {
        guard page.rows > 0 else { return }
        seen[list] = (seen[list] ?? CatalogPageWeight()) + page
    }
}

/// Les calculs de l'accord, sans état (U14).
nonisolated enum CatalogSurveyVolume {

    /// Les lignes de l'échantillon de l'estimation, par liste.
    static let sampleSize = 20

    /// Ce que l'estimation peut recevoir (Q14).
    static let estimateBudget: Int64 = 1_000_000

    /// Le plus petit plafond (Q10).
    static let smallestCap: Int64 = 5_000_000

    /// La taille de la page à demander sur un réseau facturé (Q13) :
    /// `min(500, max(1, ⌊remaining / (2 × reference)⌋))`.
    ///
    /// - Parameter reference: la ligne la plus lourde déjà vue de la liste.
    ///   `nil` tant qu'aucune n'est arrivée : la page n'en demande alors qu'une.
    static func pageSize(remaining: Int64, reference: Double?) -> Int {
        guard let reference else { return 1 }
        guard reference > 0 else { return CatalogPage.maxSize }
        return Int(min(max(Double(remaining) / (2 * reference), 1), Double(CatalogPage.maxSize)))
    }

    /// Une fois et demie `volume`, et jamais moins que [smallestCap] ; lui seul
    /// quand on ne sait pas.
    static func cap(for volume: Int64?) -> Int64 {
        guard let volume else { return smallestCap }
        return max(smallestCap, roundedUp(Double(volume) * 1.5))
    }

    /// Le poids des lignes qui restent, liste par liste.
    ///
    /// - Parameter rows: leur nombre ; `nil` s'il n'est pas connu.
    /// - Returns: `nil` si une liste qui reste a un nombre ou un poids inconnu.
    static func volume(of rows: [CatalogList: Int?], weights: CatalogListWeights) -> Int64? {
        var total = 0.0
        for (list, count) in rows where count != 0 {
            guard let count, let average = weights.average(of: list) else { return nil }
            total += Double(count) * average
        }
        return roundedUp(total)
    }

    /// Borné : un serveur peut annoncer plus de titres qu'un `Int64` n'en pèse,
    /// et la conversion arrêterait l'app.
    private static func roundedUp(_ bytes: Double) -> Int64 { Int64(exactly: bytes.rounded(.up)) ?? .max }
}

/// Ce que l'estimation a appris du catalogue, pour tailler les pages et compter
/// ce qui reste.
nonisolated struct CatalogMeasures: Equatable, Sendable {

    /// Le nombre de titres par bibliothèque ; vide s'il est inconnu.
    var songs: [String: Int] = [:]
    var weights = CatalogListWeights()
}

/// La confirmation à montrer avant de relever sur un réseau facturé (U14).
/// Elle se rend telle quelle à `CatalogCopyStore.accept(_:)` ou `decline(_:)`.
/// Les volumes sont en octets.
nonisolated struct CatalogSurveyRequest: Equatable, Identifiable, Sendable {

    /// Une demande remplacée, même par une autre qui dirait pareil, ne donne
    /// plus rien.
    let id = UUID()

    /// Le nombre exact de titres des bibliothèques à relever ; `nil` s'il n'a
    /// pas tenu dans le budget de l'estimation (Q14).
    let songs: Int?

    /// Ce qui reste à recevoir ; `nil` s'il est inconnu.
    let volume: Int64?

    /// Le transfert où le relevé s'arrêtera pour redemander.
    let cap: Int64

    /// Ce que les accords d'avant ont déjà reçu : plus que zéro, la demande
    /// vient d'un plafond atteint.
    let alreadyReceived: Int64

    let libraries: Set<String>
    let measures: CatalogMeasures

    /// - Parameter libraries: celles à relever, telles que leur relevé les
    ///   reprendra : leurs lignes déjà écrites ne se recomptent pas (Q10).
    init(for libraries: [CopiedLibrary], measures: CatalogMeasures, alreadyReceived: Int64 = 0) {
        let rows = CatalogList.allCases.map { list in
            (list, Self.sum(libraries.map { $0.rowsLeft(of: list, songs: measures.songs[$0.id]) }))
        }
        volume = CatalogSurveyVolume.volume(
            of: Dictionary(uniqueKeysWithValues: rows),
            weights: measures.weights,
        )
        songs = Self.sum(libraries.map { measures.songs[$0.id] })
        cap = CatalogSurveyVolume.cap(for: volume)
        self.alreadyReceived = alreadyReceived
        self.libraries = Set(libraries.map(\.id))
        self.measures = measures
    }

    /// `nil` si un des nombres manque, ou si leur somme ne tient pas.
    private static func sum(_ counts: [Int?]) -> Int? {
        counts.reduce(0) { total, count in
            guard let total, let count else { return nil }
            let (sum, overflows) = total.addingReportingOverflow(count)
            return overflows ? nil : sum
        }
    }
}

nonisolated extension CopiedLibrary {

    /// Telle que son relevé la reprendra : ce qu'il a déjà écrit ne sert que si
    /// sa tête est toujours celle de `heads` (U15).
    func resumed(under heads: [String: Int64]) -> CopiedLibrary {
        if draft != nil, head == heads[id] { return self }
        var library = self
        library.clearDraft()
        return library
    }

    /// Zéro pour une liste finie ; `nil` si le nombre de titres est inconnu.
    /// Chaque titre compte pour une ligne de chaque liste : le serveur ne donne
    /// pas le nombre d'albums ni d'artistes, d'ordinaire bien plus petit. Ce
    /// n'est pas une borne, un titre pouvant créditer plusieurs artistes : c'est
    /// le plafond qui en est une.
    fileprivate func rowsLeft(of list: CatalogList, songs: Int?) -> Int? {
        self[list].isDone ? 0 : songs.map { max(0, $0 - self[list].read) }
    }
}
