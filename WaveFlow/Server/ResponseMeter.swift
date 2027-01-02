import Foundation

/// Compte les octets des corps de réponse tels qu'ils passent sur le réseau,
/// donc compressés, pour une requête et son rejeu (U14).
///
/// `URLSession` ne montre à l'app que des octets décompressés,
/// `countOfBytesReceived` compris (mesuré). Seules les métriques, livrées à la
/// fin de la tâche, disent ce que le forfait a payé : elles sont là quand
/// `data(for:)` rend la main, même en échec (mesuré sur une connexion coupée à
/// mi-corps), et quand `bytes(for:)` a tout rendu (mesuré) ; pas quand
/// l'appelant coupe lui-même la réponse.
///
/// Elle prend la place de `RedirectRefusal` comme délégué de la tâche, et
/// refuse donc les redirections comme lui.
///
/// `@unchecked Sendable` : `URLSession` l'appelle de sa propre file, et les deux
/// comptes ne se touchent que sous le verrou.
nonisolated final class ResponseMeter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    private let lock = NSLock()
    private var total: Int64 = 0
    private var last: Int64 = 0

    /// Ce que toutes les réponses ont pesé, le refus qui a fait rejouer compris.
    var received: Int64 { lock.withLock { total } }

    /// Ce que la dernière a pesé.
    var lastReceived: Int64 { lock.withLock { last } }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didFinishCollecting metrics: URLSessionTaskMetrics,
    ) {
        let bytes = metrics.transactionMetrics.reduce(0) { $0 + $1.countOfResponseBodyBytesReceived }
        lock.withLock {
            total += bytes
            last = bytes
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void,
    ) {
        completionHandler(nil)
    }
}
