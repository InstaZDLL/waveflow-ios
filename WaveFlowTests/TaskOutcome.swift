import Foundation

/// Ce que rend `task`, ou `nil` si le test est annulé avant — par sa limite
/// de temps.
///
/// La limite annule le test, pas les tâches qu'il a lancées, et
/// `await task.value` ne l'écoute pas : un retrait qui laisse une attente
/// sans réponse pendrait l'hôte au lieu de faire tomber le test. Ici,
/// l'annulation rend la main tout de suite, et annule aussi `task`.
///
/// Une tâche qui rend elle-même un optionnel donne un double optionnel :
/// `.some(nil)` est le `nil` qu'elle a rendu, `nil` l'abandon.
func outcome<T: Sendable>(_ task: Task<T, Never>) async -> T? {
    let settled = Settled<T>()
    Task { settled.resume(await task.value) }
    return await withTaskCancellationHandler {
        await settled.value()
    } onCancel: {
        task.cancel()
        // Hors du main actor, parfois avant que l'attente soit posée : le
        // saut vers lui passe après elle.
        Task { @MainActor in settled.resume(nil) }
    }
}

/// Une valeur rendue une fois, à qui l'attend ou à qui viendra la chercher.
private final class Settled<T: Sendable> {

    private var done = false
    private var result: T?
    private var continuation: CheckedContinuation<T?, Never>?

    func resume(_ value: T?) {
        guard !done else { return }
        done = true
        result = value
        continuation?.resume(returning: value)
        continuation = nil
    }

    func value() async -> T? {
        if done { return result }
        return await withCheckedContinuation { continuation = $0 }
    }
}
