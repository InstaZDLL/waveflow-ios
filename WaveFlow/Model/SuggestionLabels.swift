import Foundation

/*
 * Les mots de la suggestion du jour, portés d'Android (`suggestion/Libelles.kt`
 * et `ui/home/SuggestionOfTheDay.kt`) : trois tournures par sorte, deux ou trois
 * par raison, choisies pour que la suggestion garde ses mots toute la journée
 * (S15).
 *
 * Mêmes phrases qu'Android, au tutoiement de l'application iOS là où Android
 * vouvoie (« Tu l'adorais » pour « Vous l'adoriez ») : l'interface iOS tutoie
 * partout, et une bande qui vouvoierait détonnerait sous un salut qui tutoie.
 * La formule du choix, elle, est la même au chiffre près.
 */

nonisolated extension Song {

    /// Ce que le morceau met dans le choix des tournures (S15).
    ///
    /// Android y met l'identifiant numérique du `MediaStore`, qu'iOS n'a pas.
    /// L'identifiant d'ici est une chaîne : on en prend l'empreinte
    /// `String.hashCode` de Java, celle qu'Android prend déjà pour une piste du
    /// serveur. Elle est fixée par sa définition, donc la même d'un lancement
    /// à l'autre — ce que le `hashValue` de Swift, tiré au hasard à chaque
    /// lancement, ne garantit pas : les mots changeraient à chaque ouverture.
    var labelKey: Int {
        var hash: Int32 = 0
        for unit in id.utf16 { hash = 31 &* hash &+ Int32(unit) }
        return Int(hash)
    }
}

nonisolated enum SuggestionLabels {

    /// Le surtitre de la bande.
    static let title = "SUGGESTION DU JOUR"

    /// Le libellé du bouton qui tire une autre suggestion, celui du bureau.
    static let another = "Autre suggestion"

    /// La tournure à prendre parmi [count], numérotées à partir de 1 (S15) :
    /// liée au tirage et au morceau, positive même pour une clé négative.
    static func phrasing(day: Int, presses: Int, key: Int, salt: Int, count: Int) -> Int {
        DailyDrawing.floorMod((day + presses) * 7 + key * 13 + salt, count) + 1
    }

    // MARK: - Les tournures

    static let forgottenKinds = ["Tu l'adorais", "Un favori un peu oublié", "Ça te revient ?"]
    static let inTheSpiritKinds = ["Dans la lignée de tes écoutes", "Pile dans ton humeur", "Dans le ton du moment"]
    static let neverPlayedKinds = ["Jamais écouté", "Il t'attend dans la bibliothèque", "Une première écoute"]

    static let forgottenReasons: [(Int, String) -> String] = [
        { count, month in "\(Self.count(count)) \(count <= 1 ? "écoute" : "écoutes") · dernière écoute en \(month)" },
        { count, month in "Écouté \(Self.count(count)) fois, la dernière en \(month)" },
    ]

    static let inTheSpiritReasons: [(String) -> String] = [
        { artist in "Parce que tu écoutes \(artist) en ce moment" },
        { artist in "Si \(artist) te plaît en ce moment, essaie ceci" },
        { artist in "Dans l'esprit de \(artist)" },
    ]

    static let listenedArtistReasons: [(String) -> String] = [
        { artist in "De \(artist), que tu écoutes souvent" },
        { artist in "Tu aimes \(artist), mais tu n'as pas encore écouté ce titre" },
    ]

    static let addedReasons: [(String) -> String] = [
        { date in "Ajouté le \(date), jamais lancé" },
        { date in "Dans ta bibliothèque depuis le \(date), toujours pas écouté" },
    ]

    /// Ce qui remplace la ligne d'un *Jamais écouté* qu'on vient d'écouter :
    /// la raison retenue au tirage (S9) date d'avant.
    static let playedSince = "Écouté récemment"

    // MARK: - Les sels de S15

    static let kindSalt = 0
    static let forgottenSalt = 1
    static let inTheSpiritSalt = 2
    static let listenedArtistSalt = 3
    static let addedSalt = 4

    // MARK: - Les comptes

    /// « 1 031 » : les milliers séparés par une espace insécable (U+00A0),
    /// comme les comptes du reste de l'interface. Pas l'espace fine
    /// (U+202F) du français soigné : DM Sans n'en a pas le glyphe, et elle
    /// s'affichait sans largeur.
    ///
    /// La règle de `formatCount` (`UI/Labels.swift`), le formateur des
    /// comptes de l'interface, redite ici en quelques lignes : `Model/` est
    /// du domaine pur et n'importe rien de l'interface. Les deux copies
    /// doivent rendre le même texte, ce que `SuggestionLabelsTests` vérifie.
    /// Pas de `NumberFormatter` non plus, dont le séparateur suit les données
    /// de langue du système : U+202F pour `fr_FR` (mesuré sur macOS 27).
    static func count(_ value: Int) -> String {
        let digits = String(value.magnitude)
        var grouped = ""
        for (index, digit) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 { grouped.append("\u{00A0}") }
            grouped.append(digit)
        }
        return value < 0 ? "-" + grouped : grouped
    }

    // MARK: - Les dates

    /// « novembre 2026 » : le mois long et l'année du bureau.
    static func monthAndYear(_ date: Date, in timeZone: TimeZone) -> String {
        format(date, "MMMM yyyy", timeZone)
    }

    /// « 26 novembre 2026 » : la date longue du bureau.
    static func longDate(_ date: Date, in timeZone: TimeZone) -> String {
        format(date, "d MMMM yyyy", timeZone)
    }

    /// « 28 nov. », insécable : la date ne se coupe pas en fin de ligne.
    static func shortDate(_ date: Date, in timeZone: TimeZone) -> String {
        format(date, "d MMM", timeZone).replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    /// Le français est fixé, pas pris de l'appareil : toute l'interface est
    /// écrite en français, et un « 28 Nov » anglais au milieu d'une phrase
    /// française serait la seule chose traduite.
    private static func format(_ date: Date, _ pattern: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "fr_FR")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

nonisolated extension Suggestion {

    /// La sorte, dans la voix éditoriale (« Tu l'adorais »).
    func kindLabel(day: Int, presses: Int) -> String {
        let phrasings = switch kind {
        case .forgotten: SuggestionLabels.forgottenKinds
        case .inTheSpirit: SuggestionLabels.inTheSpiritKinds
        case .neverPlayed: SuggestionLabels.neverPlayedKinds
        }
        return pick(phrasings, day: day, presses: presses, salt: SuggestionLabels.kindSalt)
    }

    /// La phrase qui dit pourquoi, ou `nil` quand la sorte n'a pas de quoi la
    /// dire — un morceau non daté qu'on n'a jamais lancé, par exemple (S7).
    ///
    /// - Parameter timeZone: celui de l'utilisateur, pour le mois et la date.
    func reasonText(day: Int, presses: Int, timeZone: TimeZone) -> String? {
        switch kind {
        case .forgotten:
            // Les deux tournures disent le mois : sans lui, pas de raison
            // plutôt qu'une phrase qui s'arrête sur « en ». Le cas ne vient que
            // d'une épinglée abîmée, le tirage écrivant toujours les deux.
            guard let count = reason.playCount, let last = reason.lastPlayedAt else { return nil }
            let phrasing = pick(SuggestionLabels.forgottenReasons, day: day, presses: presses, salt: SuggestionLabels.forgottenSalt)
            return phrasing(count, SuggestionLabels.monthAndYear(last, in: timeZone))

        case .inTheSpirit:
            guard let artist = reason.anchorArtist else { return nil }
            return pick(SuggestionLabels.inTheSpiritReasons, day: day, presses: presses, salt: SuggestionLabels.inTheSpiritSalt)(artist)

        case .neverPlayed:
            // L'artiste du regroupement, là où Android nomme le crédit complet
            // du fichier : c'est par lui que ses écoutes ont été comptées.
            if isReasonedByListenedArtist {
                let phrasing = pick(SuggestionLabels.listenedArtistReasons, day: day, presses: presses, salt: SuggestionLabels.listenedArtistSalt)
                return phrasing(song.displayCollectionArtist)
            }
            guard let added = reason.addedAt else { return nil }
            let phrasing = pick(SuggestionLabels.addedReasons, day: day, presses: presses, salt: SuggestionLabels.addedSalt)
            return phrasing(SuggestionLabels.longDate(added, in: timeZone))
        }
    }

    /// La raison est-elle la date d'ajout (« Ajouté le 26 novembre 2026, jamais
    /// lancé ») ? C'est celle d'un *Jamais écouté* daté dont l'artiste n'a pas
    /// encore été écouté ; l'autre nomme l'artiste, sans date.
    var isReasonedByAddition: Bool {
        kind == .neverPlayed && !isReasonedByListenedArtist && reason.addedAt != nil
    }

    /// Un *Jamais écouté* dont l'artiste, connu, a déjà été écouté.
    private var isReasonedByListenedArtist: Bool {
        kind == .neverPlayed && (reason.artistPlayCount ?? 0) > 0 && song.suggestionArtist != nil
    }

    private func pick<T>(_ phrasings: [T], day: Int, presses: Int, salt: Int) -> T {
        let rank = SuggestionLabels.phrasing(day: day, presses: presses, key: song.labelKey, salt: salt, count: phrasings.count)
        return phrasings[rank - 1]
    }
}

/// La suggestion du jour, prête à dessiner.
///
/// Les mots sont choisis une fois, au tirage, pour le jour et le nombre
/// d'appuis qui l'ont produite : ils ne changent pas dans la journée (S15).
nonisolated struct SuggestionBand: Hashable, Sendable {

    let song: Song

    let kind: SuggestionKind

    /// La sorte dans l'une de ses tournures (« Tu l'adorais »).
    let kindLabel: String

    /// La phrase longue qui dit pourquoi, `nil` quand la sorte n'a pas de quoi
    /// la dire.
    let reason: String?

    /// La raison telle que la bande la dit (voir [line(recentlyPlayed:)]) :
    /// « ajouté le 28 nov. » quand c'est la date d'ajout, la phrase longue
    /// sinon. Formatée ici, avec le fuseau du tirage comme `reason`, plutôt
    /// qu'à chaque lecture de la ligne : un `DateFormatter` coûte, et la vue
    /// peut relire la ligne bien plus souvent que la suggestion ne change.
    let shortReason: String?

    init(_ suggestion: Suggestion, day: Int, presses: Int, timeZone: TimeZone) {
        self.song = suggestion.song
        self.kind = suggestion.kind
        self.kindLabel = suggestion.kindLabel(day: day, presses: presses)
        self.reason = suggestion.reasonText(day: day, presses: presses, timeZone: timeZone)
        let addedAt = suggestion.isReasonedByAddition ? suggestion.reason.addedAt : nil
        self.shortReason = addedAt.map { "ajouté le " + SuggestionLabels.shortDate($0, in: timeZone) } ?? reason
    }

    /// La graine de la pochette de secours : la même qu'Android (l'album,
    /// sinon le titre), pour que la teinte tirée soit la même sur les deux.
    var artworkSeed: String { song.album ?? song.title }

    /// La ligne de la bande : la sorte et une raison courte, « Jamais écouté ·
    /// ajouté le 28 nov. ».
    ///
    /// Un *Jamais écouté* qu'on a écouté depuis le tirage se dit « Écouté
    /// récemment » : sa raison date d'avant. Seule la raison par la date
    /// d'ajout raccourcit — la phrase longue du bureau (« Dans ta bibliothèque
    /// depuis le 28 novembre 2026, toujours pas écouté ») ne tient pas à côté
    /// de la sorte ; les autres sont déjà courtes, et restent celles du bureau.
    ///
    /// - Parameter recentlyPlayed: les morceaux de l'historique récent — ceux
    ///   que l'accueil montre, reprise comprise.
    func line(recentlyPlayed: Set<String>) -> String? {
        if kind == .neverPlayed, recentlyPlayed.contains(song.id) { return SuggestionLabels.playedSince }

        let line = [kindLabel, shortReason].compactMap { $0 }.joined(separator: " · ")
        return line.isEmpty ? nil : line
    }
}
