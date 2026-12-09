import Foundation

/*
 * L'arithmétique de la suggestion du jour et son épinglage, portés d'Android
 * (`suggestion/Tirage.kt` et `TirageDuJour.kt`), qui les tient lui-même du
 * bureau (`waveflow_core::home_suggestion`). Les règles citées (S1…S26) sont
 * celles de `docs/suggestion-du-jour.md` du dépôt Android, qui fait foi : une
 * règle qui change s'y change d'abord.
 *
 * Seul l'appareil est une source ici : la suggestion du serveur (S8, S18 à
 * S26) suppose un catalogue distant que l'application ne lit pas encore, et le
 * serveur reste une source séparée de la bibliothèque (RFC-003).
 */

/// Pourquoi l'accueil propose un morceau.
///
/// L'ordre des cas est celui du bureau et compte : il fixe la rotation (S1) et
/// entre dans la graine du tirage (S3) par sa valeur brute.
nonisolated enum SuggestionKind: Int, CaseIterable, Codable, Sendable {

    /// Écouté souvent, puis délaissé (S5).
    case forgotten = 0

    /// D'un artiste écouté ces jours-ci, pas entendu depuis un moment (S6).
    case inTheSpirit = 1

    /// Jamais lancé (S7).
    case neverPlayed = 2
}

/// Ce que la raison d'une suggestion dit, selon sa sorte ; le reste est `nil`.
///
/// Gardée avec l'épinglée (S9) : une suggestion revient avec la raison de son
/// tirage, même quand l'historique a changé depuis — un morceau oublié qu'on
/// vient d'écouter ne se dit pas « pas écouté depuis aujourd'hui ».
nonisolated struct SuggestionReason: Hashable, Codable, Sendable {

    /// *Oublié* : le nombre d'écoutes du morceau.
    var playCount: Int?

    /// *Oublié* : la dernière.
    var lastPlayedAt: Date?

    /// *Dans l'esprit* : l'artiste récent dont il vient.
    var anchorArtist: String?

    /// *Jamais écouté* : les écoutes de son artiste.
    var artistPlayCount: Int?

    /// *Jamais écouté* : son ajout à la bibliothèque, `nil` s'il n'est pas daté.
    var addedAt: Date?

    init(
        playCount: Int? = nil,
        lastPlayedAt: Date? = nil,
        anchorArtist: String? = nil,
        artistPlayCount: Int? = nil,
        addedAt: Date? = nil,
    ) {
        self.playCount = playCount
        self.lastPlayedAt = lastPlayedAt
        self.anchorArtist = anchorArtist
        self.artistPlayCount = artistPlayCount
        self.addedAt = addedAt
    }
}

/// La suggestion du jour : un morceau de la bibliothèque, et pourquoi lui.
nonisolated struct Suggestion: Hashable, Sendable {

    let kind: SuggestionKind
    let song: Song
    let reason: SuggestionReason

    /// Ce qu'on en garde pour la journée.
    var pinned: PinnedSuggestion {
        PinnedSuggestion(kind: kind, songID: song.id, reason: reason)
    }
}

/// Une suggestion telle qu'on la garde pour sa journée : le morceau par son
/// identifiant, relu dans la bibliothèque à chaque fois (S9).
nonisolated struct PinnedSuggestion: Hashable, Codable, Sendable {

    let kind: SuggestionKind
    let songID: String
    let reason: SuggestionReason

    /// La suggestion telle qu'elle revient, ou `nil` quand elle ne vaut plus :
    /// un morceau sorti de la bibliothèque (S9), ou une bibliothèque illisible,
    /// qui ne dit plus s'il y est (S26).
    func resolved(in library: Library) -> Suggestion? {
        guard library.errorMessage == nil, let song = library.songsByID[songID] else { return nil }
        return Suggestion(kind: kind, song: song, reason: reason)
    }
}

/// Où en est la suggestion du jour : le jour du tirage, les appuis sur « Autre
/// suggestion » depuis, et la suggestion qu'il a donnée (S9).
nonisolated struct DailyDraw: Hashable, Codable, Sendable {

    /// Les jours depuis le 1ᵉʳ janvier 1970 de la date **locale** (S2) — voir
    /// [day(of:in:)].
    let day: Int

    /// Positif ou nul.
    let presses: Int

    let pinned: PinnedSuggestion?

    static let maximumPresses = Int(Int32.max)

    init(day: Int, presses: Int = 0, pinned: PinnedSuggestion? = nil) {
        self.day = day
        self.presses = presses
        self.pinned = pinned
    }

    /// Le jour de calendrier de [date] dans [timeZone], compté depuis le
    /// 1ᵉʳ janvier 1970 (S2) — le `LocalDate.toEpochDay` d'Android.
    ///
    /// La date locale et non la date UTC : à 0 h 30 à Paris, c'est déjà le
    /// lendemain pour l'utilisateur, et la suggestion doit avoir changé. Le
    /// fuseau est un paramètre plutôt que celui du processus : l'appelant le
    /// relit à chaque calcul, pour qu'un voyageur change de jour avec lui.
    static func day(of date: Date, in timeZone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return daysFromCivil(year: components.year ?? 1970, month: components.month ?? 1, day: components.day ?? 1)
    }

    /// Les jours entre le 1ᵉʳ janvier 1970 et une date du calendrier
    /// grégorien proleptique, par l'algorithme `days_from_civil` de Howard
    /// Hinnant : du calcul entier, sans passer par un instant que l'heure
    /// d'été ou le fuseau pourraient décaler.
    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    /// Le tirage qui vaut pour [day] : [stored] s'il est de ce jour, sinon le
    /// premier du jour, sans appui ni épinglée — un tirage d'un autre jour est
    /// périmé (S10).
    static func current(_ stored: DailyDraw?, on day: Int) -> DailyDraw {
        if let stored, stored.day == day { return stored }
        return DailyDraw(day: day)
    }

    /// Après un appui sur « Autre suggestion » ce jour-là : un appui de plus,
    /// rien d'épinglé (S11).
    ///
    /// Plafonné au plus grand entier sur 32 bits, comme l'`Int` de Kotlin :
    /// le tirage n'en lit que ces 32 bits-là (voir `DailyDrawing.pickIndex`).
    static func afterPress(_ stored: DailyDraw?, on day: Int) -> DailyDraw {
        let current = current(stored, on: day)
        let presses = current.presses < maximumPresses ? current.presses + 1 : current.presses
        return DailyDraw(day: day, presses: presses)
    }

    /// Le tirage une fois [suggestion] épinglée — à condition que ce qui est
    /// enregistré soit encore [base], l'état d'après lequel elle a été tirée
    /// (S11). Sinon rien ne change : un appui arrivé entre le tirage et son
    /// écriture n'est pas écrasé, pas plus qu'un tirage du lendemain par celui
    /// de la veille.
    ///
    /// - Parameter today: le jour de l'horloge au moment d'écrire. Un tirage
    ///   enregistré pour un jour qui n'est pas encore arrivé — une horloge qui
    ///   avançait, puis remise à l'heure — est tenu pour périmé : le croire
    ///   bloquerait toute épinglée jusqu'à ce jour-là.
    static func pinning(
        _ stored: DailyDraw?,
        _ suggestion: PinnedSuggestion,
        drawnFrom base: DailyDraw,
        today: Int,
    ) -> DailyDraw? {
        let current = stored.flatMap { $0.day <= today ? $0 : nil }

        // Tiré pour un jour que l'horloge, revenue en arrière, n'a pas encore
        // atteint : l'écrire effacerait les appuis du jour.
        if base.day > today { return stored }

        // `current(_:on:)` tiendrait pour périmé un tirage du lendemain comme
        // un tirage d'hier.
        if let current, current.day > base.day { return current }

        if Self.current(current, on: base.day) == base {
            return DailyDraw(day: base.day, presses: base.presses, pinned: suggestion)
        }
        return current
    }
}

/// L'arithmétique du tirage, au bit près celle du bureau.
nonisolated enum DailyDrawing {

    /// Les sortes à essayer pour [day] après [presses] appuis sur « Autre
    /// suggestion », la première d'abord (S1). Les deux autres servent de repli
    /// quand elle n'a rien à offrir.
    ///
    /// Modulo euclidien, jamais négatif : le `rem_euclid` de Rust, le
    /// `floorMod` de Kotlin. Le `%` de Swift garde le signe du dividende.
    static func kindOrder(day: Int, presses: Int) -> [SuggestionKind] {
        let kinds = SuggestionKind.allCases
        let start = floorMod(day + presses, kinds.count)
        return (0..<kinds.count).map { kinds[(start + $0) % kinds.count] }
    }

    /// Le rang tiré parmi [count] morceaux de la courte liste (S3) : toujours
    /// le même pour le même jour, le même nombre d'appuis et la même sorte.
    /// Zéro pour une liste vide, comme le bureau.
    ///
    /// En non signé sur 64 bits, multiplications et additions comprises, pour
    /// tomber au bit près sur `pick_index` : le jour s'y lit en complément à
    /// deux, comme le `day as u64` de Rust. D'où les opérateurs `&*` et `&+`,
    /// qui débordent en tournant là où `*` et `+` arrêteraient l'application.
    static func pickIndex(count: Int, day: Int, presses: Int, kind: SuggestionKind) -> Int {
        guard count > 0 else { return 0 }
        let seed = UInt64(bitPattern: Int64(day)) &* dayMix
            &+ UInt64(UInt32(truncatingIfNeeded: presses)) &* pressMix
            &+ UInt64(kind.rawValue)
        return Int(splitmix64(seed) % UInt64(count))
    }

    /// Le mélangeur `splitmix64`, tel que le bureau l'écrit.
    static func splitmix64(_ input: UInt64) -> UInt64 {
        var z = input &+ dayMix
        z = (z ^ (z >> 30)) &* pressMix
        z = (z ^ (z >> 27)) &* finalMix
        return z ^ (z >> 31)
    }

    /// Les [limit] premiers éléments de [ranked], les meilleurs d'abord, en
    /// gardant au plus [perArtist] par artiste (S4). Un élément sans artiste
    /// n'est jamais plafonné.
    static func shortlist<Element, Artist: Hashable>(
        _ ranked: some Sequence<Element>,
        artistOf: (Element) -> Artist?,
        perArtist: Int,
        limit: Int,
    ) -> [Element] {
        var taken: [Artist: Int] = [:]
        var kept: [Element] = []

        for element in ranked {
            guard kept.count < limit else { break }
            guard let artist = artistOf(element) else {
                kept.append(element)
                continue
            }
            let already = taken[artist, default: 0]
            guard already < perArtist else { continue }
            taken[artist] = already + 1
            kept.append(element)
        }
        return kept
    }

    static func floorMod(_ value: Int, _ modulus: Int) -> Int {
        let remainder = value % modulus
        return remainder < 0 ? remainder + modulus : remainder
    }

    private static let dayMix: UInt64 = 0x9E37_79B9_7F4A_7C15
    private static let pressMix: UInt64 = 0xBF58_476D_1CE4_E5B9
    private static let finalMix: UInt64 = 0x94D0_49BB_1331_11EB
}
