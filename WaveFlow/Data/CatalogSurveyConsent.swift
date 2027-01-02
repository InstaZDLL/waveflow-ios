import Foundation

/// La demande de relever sur un réseau facturé, et l'accord qu'elle a reçu
/// (U14, Q10). Rien ne s'en garde : la fin de la session ou du processus les
/// termine.
///
/// Une référence, comme `CatalogSurveyAttempts` : l'utilisateur répond pendant
/// qu'une tournée court. Il n'y a jamais une demande et un accord à la fois.
@MainActor
final class CatalogSurveyConsent {

    /// Un accord donné. Il vaut pour ses relevés jusqu'à ce qu'ils aboutissent,
    /// essais refaits et reprises compris.
    struct Agreement {

        /// Celles dont le relevé n'a pas encore abouti.
        fileprivate(set) var libraries: Set<String>
        let cap: Int64

        /// Ce que ses relevés ont reçu, tous essais compris.
        let transfer = CatalogTransfer()
        let alreadyReceived: Int64
        fileprivate(set) var measures: CatalogMeasures

        var remaining: Int64 { cap - transfer.received }
    }

    private(set) var request: CatalogSurveyRequest?
    private(set) var agreement: Agreement?

    /// La tête de chaque bibliothèque, à leur dernière lecture.
    var heads: [String: Int64] = [:]

    private let onChange: (CatalogSurveyConsent) -> Void

    /// - Parameter onChange: appelé après chaque changement de la demande ou de
    ///   l'accord.
    init(onChange: @escaping (CatalogSurveyConsent) -> Void = { _ in }) { self.onChange = onChange }

    func covers(_ library: String) -> Bool { agreement?.libraries.contains(library) == true }

    /// Montre `next`, à la place de la demande ou de l'accord d'avant.
    func ask(_ next: CatalogSurveyRequest?) {
        agreement = nil
        request = next
        onChange(self)
    }

    /// - Returns: faux pour une demande remplacée ou déjà répondue : elle ne
    ///   donne rien.
    func accept(_ answered: CatalogSurveyRequest) -> Bool {
        guard answered.id == request?.id else { return false }
        agreement = Agreement(
            libraries: answered.libraries,
            cap: answered.cap,
            alreadyReceived: answered.alreadyReceived,
            measures: answered.measures,
        )
        request = nil
        onChange(self)
        return true
    }

    func decline(_ answered: CatalogSurveyRequest) {
        guard answered.id == request?.id else { return }
        ask(nil)
    }

    /// Une page reçue, qui dit mieux le poids des lignes.
    func observe(_ page: CatalogPageWeight, of list: CatalogList) {
        agreement?.measures.weights.observe(page, of: list)
    }

    /// Le relevé de `library` attend une autre occasion : son accord prend fin.
    func end(for library: String) {
        guard covers(library) else { return }
        keepAgreement(for: { $0 != library })
        onChange(self)
    }

    /// Ne garde que ce que `due` attend encore. Un accord qui nommerait un
    /// relevé abouti ne finirait pas, et servirait à un autre que personne n'a
    /// accepté. La demande se recompte sur les lignes écrites depuis, et reste
    /// la même si rien n'a changé : on y répond par elle.
    func limit(to due: [CopiedLibrary]) {
        guard agreement != nil || request != nil else { return }
        let ids = Set(due.map(\.id))
        keepAgreement(for: ids.contains)
        if let current = request {
            let left = due.filter { current.libraries.contains($0.id) }.map { $0.resumed(under: heads) }
            let next = CatalogSurveyRequest(
                for: left,
                measures: current.measures,
                alreadyReceived: current.alreadyReceived,
            )
            if left.isEmpty {
                request = nil
            } else if next.libraries != current.libraries || next.volume != current.volume {
                request = next
            }
        }
        onChange(self)
    }

    private func keepAgreement(for isKept: (String) -> Bool) {
        guard let libraries = agreement?.libraries.filter(isKept) else { return }
        if libraries.isEmpty { agreement = nil } else { agreement?.libraries = libraries }
    }
}
