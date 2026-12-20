import Foundation

/// Refuse de suivre une redirection : la tâche rend le 3xx lui-même.
///
/// Partagé par `CatalogClient` — les écritures, le ticket de flux, les
/// lectures qui le demandent — et `AuthClient` : le même refus, reconnu par la
/// même règle ([caught(_:to:)]) et levé en `ServerError.redirected`.
///
/// La variante à gestionnaire de fin plutôt que la variante `async` : sous
/// les réglages du projet, le pont Objective-C de cette dernière fait planter
/// le compilateur (Xcode 27, mesuré).
nonisolated final class RedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {

    static let shared = RedirectRefusal()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void,
    ) {
        completionHandler(nil)
    }

    /// `response` est-elle une redirection, et non la réponse de l'adresse
    /// demandée par `request` ? Le 3xx refusé ci-dessus, ou, si une
    /// redirection a malgré tout été suivie, une réponse venue d'une autre
    /// adresse.
    ///
    /// À l'écriture près (`isSameEndpoint`) : le système peut réécrire une
    /// adresse sans l'avoir quittée. Une réponse sans adresse n'est pas
    /// reconnue, et compte pour une redirection.
    static func caught(_ response: URLResponse, to request: URLRequest) -> Bool {
        if let status = (response as? HTTPURLResponse)?.statusCode, (300..<400).contains(status) { return true }
        guard let asked = request.url, let answered = response.url else { return true }
        return !answered.isSameEndpoint(as: asked)
    }
}
