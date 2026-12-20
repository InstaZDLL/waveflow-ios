import Foundation

/// Les paroles d'un morceau, prêtes à afficher, quelle que soit leur source.
///
/// D'où elles viennent et comment le format LRC se lit : les règles P1 à P10
/// d'Android (`../waveflow-android/docs/paroles.md`), qui font foi ;
/// `docs/paroles-ios.md` ne dit que ce qu'iOS adapte.
nonisolated enum Lyrics: Equatable, Sendable {

    /// Des paroles synchronisées : chaque ligne sait quand elle se chante.
    /// Jamais vide, rangée par instant croissant — l'ordre du texte départage
    /// les égalités. Une ligne au texte vide dit que la précédente est finie
    /// (un pont instrumental).
    case synced([SyncedLine])

    /// Des paroles sans instants : un texte, ligne à ligne. Jamais vide, sans
    /// ligne vide en tête ni en queue ; celles du milieu séparent les
    /// strophes.
    case plain([String])
}

/// Une ligne de paroles synchronisées : son début dans le morceau, en
/// millisecondes — l'unité du format et du serveur —, et son texte.
nonisolated struct SyncedLine: Equatable, Sendable {
    let start: Int
    let text: String
}

/// Ce que la recherche des paroles d'un morceau a donné (P17).
///
/// L'absence et la panne ne se confondent pas : un morceau sans paroles n'en
/// aura pas davantage à la prochaine demande, un serveur qui n'a pas répondu,
/// peut-être — et un `429` n'a jamais dit qu'il n'y en avait pas.
nonisolated enum LyricsResult: Equatable, Sendable {

    /// Le morceau a des paroles.
    case found(Lyrics)

    /// Il n'en a pas : ni dans son fichier ni à côté, ou le serveur n'en
    /// connaît pas. `absent` plutôt que le `None` d'Android : un `.none`
    /// se confondrait avec l'optionnel vide là où le résultat est attendu.
    case absent

    /// Le serveur n'a pas pu répondre : on ne sait pas, et on peut
    /// réessayer.
    case unavailable
}
