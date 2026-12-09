import Foundation

/// Une suggestion tirée, et ce qu'en fait l'accueil.
nonisolated struct DrawnSuggestion: Hashable, Sendable {

    /// `nil` quand aucune sorte n'a rien à offrir (S13) : pas de bande.
    let suggestion: Suggestion?

    /// Faux quand la bibliothèque n'est pas encore chargée ou qu'elle est
    /// illisible (S8, S26) : le tirage se montre, mais ne s'épingle pas.
    let isComplete: Bool

    /// Vrai quand c'est l'épinglée qui revient, sans tirage.
    let isPinned: Bool
}

nonisolated enum DailySuggestion {

    /// La suggestion du jour et du nombre d'appuis de [draw].
    ///
    /// L'épinglée revient telle quelle tant qu'elle vaut encore (S9) ; sinon un
    /// nouveau tirage est fait, chaque sorte essayée dans l'ordre de S1.
    ///
    /// Une fonction pure, qui ne lit ni horloge ni stockage : `now` date les
    /// fenêtres de S5 et S6, le jour vient de [draw]. Elle parcourt toute la
    /// bibliothèque pour *Dans l'esprit* et *Jamais écouté* ; l'appelant
    /// décide sur quel fil.
    ///
    /// - Parameter history: les entrées de l'historique, la plus récente
    ///   d'abord ; l'appelant les borne (S17).
    static func draw(
        _ draw: DailyDraw,
        library: Library,
        history: [PlayHistoryEntry],
        now: Date,
    ) -> DrawnSuggestion {
        if let pinned = draw.pinned?.resolved(in: library) {
            return DrawnSuggestion(suggestion: pinned, isComplete: true, isPinned: true)
        }

        // S8 : au premier chargement, la bibliothèque est vide sans l'être.
        // Rien n'est tiré, et rien ne s'épingle.
        if library.isLoading && library.songs.isEmpty {
            return DrawnSuggestion(suggestion: nil, isComplete: false, isPinned: false)
        }

        // S26 : une bibliothèque illisible garde les morceaux de sa dernière
        // lecture réussie, qui ne disent plus ce que l'appareil contient. Sans
        // serveur, il n'y a alors rien à tirer.
        guard library.errorMessage == nil else {
            return DrawnSuggestion(suggestion: nil, isComplete: false, isPinned: false)
        }

        let candidates = SuggestionCandidates(library: library, history: history, now: now)
        for kind in DailyDrawing.kindOrder(day: draw.day, presses: draw.presses) {
            let shortlist = candidates.shortlist(kind)
            guard !shortlist.isEmpty else { continue }
            let index = DailyDrawing.pickIndex(count: shortlist.count, day: draw.day, presses: draw.presses, kind: kind)
            return DrawnSuggestion(suggestion: shortlist[index], isComplete: true, isPinned: false)
        }
        return DrawnSuggestion(suggestion: nil, isComplete: true, isPinned: false)
    }

    /// La courte liste d'une sorte, la meilleure d'abord (S4 à S7) : ce parmi
    /// quoi l'on tire. Exposée pour les tests de chaque sorte.
    static func shortlist(
        _ kind: SuggestionKind,
        library: Library,
        history: [PlayHistoryEntry],
        now: Date,
    ) -> [Suggestion] {
        SuggestionCandidates(library: library, history: history, now: now).shortlist(kind)
    }

    // MARK: - Seuils, ceux du bureau

    static let day: TimeInterval = 86_400

    /// S5 : écouté au moins autant de fois…
    static let forgottenMinimumPlays = 3

    /// … et pas du tout depuis autant de jours.
    static let forgottenAfterDays = 60.0

    /// S6 : jusqu'où remonte « ce qu'on écoute ces jours-ci ».
    static let recentDays = 14.0

    /// S6 : un morceau *Dans l'esprit* n'a pas été entendu depuis autant de jours.
    static let freshnessDays = 30.0

    /// S6 : les artistes qui résument l'écoute récente.
    static let recentArtists = 5

    /// S4 : les morceaux parmi lesquels on tire.
    static let shortlistSize = 20

    /// S4 : les places d'un même artiste dans la courte liste.
    static let perArtist = 2

    /// S4 : les candidats retenus avant la courte liste (`POOL_LIMIT` du bureau),
    /// pour « Oubliée » et « Jamais écoutée » seulement.
    ///
    /// « Dans l'esprit » n'a pas de coupe (S17), comme `dansLEsprit` d'Android :
    /// le bureau ne coupe les siens que pour borner sa requête. La couper ici
    /// changerait le tirage — 400 morceaux classés par identifiant peuvent
    /// venir tous d'un même artiste, et la courte liste, à deux par artiste,
    /// n'en garderait que deux.
    static let pool = 400

    /// S17 : les entrées de l'historique que la suggestion parcourt, au plus.
    static let historyLimit = 20_000
}

nonisolated extension Song {

    /// L'artiste qui compte pour la suggestion, `nil` quand le fichier n'en
    /// porte pas.
    ///
    /// L'artiste du regroupement ([collectionArtist]) et non le crédit complet :
    /// c'est lui qui fait les albums et les artistes de la bibliothèque, et
    /// « NAYEON, Felix of Stray Kids » ne doit pas compter comme un artiste à
    /// part. Un morceau sans tag tombe dans l'artiste inconnu, qui n'est pas
    /// un artiste (E6 d'Android) : jamais plafonné, jamais parmi les récents,
    /// et à zéro écoute d'artiste.
    var suggestionArtist: String? {
        collectionArtist?.nonBlank == nil ? nil : artistId
    }
}

/// L'historique rapproché de la bibliothèque, et les courtes listes de chaque
/// sorte (S4 à S7).
///
/// À égalité, l'identifiant du morceau départage, comme sur Android — ici le
/// chemin relatif, comparé par le `<` de `String` (l'ordre Unicode, qui ne
/// dépend pas de la langue de l'appareil : le tirage doit être le même
/// partout).
private nonisolated struct SuggestionCandidates {

    private let library: Library
    private let now: Date

    /// Chaque morceau écouté, par identifiant.
    private let bySong: [String: PlayHistoryEntry]

    /// Les morceaux écoutés encore dans la bibliothèque, le plus récent d'abord.
    private let presentListens: [(song: Song, entry: PlayHistoryEntry)]

    init(library: Library, history: [PlayHistoryEntry], now: Date) {
        self.library = library
        self.now = now
        // La première vue gagne : le dépôt n'en rend qu'une par morceau, et si
        // un doublon passait, ce serait la plus récente.
        self.bySong = Dictionary(history.map { ($0.songID, $0) }, uniquingKeysWith: { first, _ in first })
        self.presentListens = history.compactMap { entry in
            library.songsByID[entry.songID].map { (song: $0, entry: entry) }
        }
    }

    func shortlist(_ kind: SuggestionKind) -> [Suggestion] {
        switch kind {
        case .forgotten: forgotten()
        case .inTheSpirit: inTheSpirit()
        case .neverPlayed: neverPlayed()
        }
    }

    private func daysAgo(_ days: Double) -> Date {
        now.addingTimeInterval(-days * DailySuggestion.day)
    }

    /// S5 : écouté au moins trois fois, et pas depuis soixante jours.
    private func forgotten() -> [Suggestion] {
        let before = daysAgo(DailySuggestion.forgottenAfterDays)
        let ranked = presentListens
            .filter { $0.entry.playCount >= DailySuggestion.forgottenMinimumPlays && $0.entry.lastPlayedAt < before }
            .sorted { lhs, rhs in
                if lhs.entry.playCount != rhs.entry.playCount { return lhs.entry.playCount > rhs.entry.playCount }
                if lhs.entry.lastPlayedAt != rhs.entry.lastPlayedAt { return lhs.entry.lastPlayedAt < rhs.entry.lastPlayedAt }
                return lhs.song.id < rhs.song.id
            }
            .prefix(DailySuggestion.pool)

        return DailyDrawing.shortlist(
            ranked,
            artistOf: { $0.song.suggestionArtist },
            perArtist: DailySuggestion.perArtist,
            limit: DailySuggestion.shortlistSize,
        ).map { listen in
            Suggestion(
                kind: .forgotten,
                song: listen.song,
                reason: SuggestionReason(playCount: listen.entry.playCount, lastPlayedAt: listen.entry.lastPlayedAt),
            )
        }
    }

    /// S6 : d'un des artistes écoutés ces deux semaines, pas entendu depuis
    /// trente jours.
    ///
    /// Comme sur Android (E1), on compte les morceaux de l'artiste écoutés dans
    /// la fenêtre, faute d'un journal qui compterait chaque écoute.
    private func inTheSpirit() -> [Suggestion] {
        let since = daysAgo(DailySuggestion.recentDays)
        var recentSongs: [String: Int] = [:]
        var names: [String: String] = [:]

        for listen in presentListens where listen.entry.lastPlayedAt >= since {
            guard let artist = listen.song.suggestionArtist else { continue }
            recentSongs[artist, default: 0] += 1
            // L'historique arrive le plus récent d'abord : l'artiste est nommé
            // comme sa dernière écoute l'écrit. Android prend le premier venu
            // d'une table de hachage, sans ordre défini.
            if names[artist] == nil { names[artist] = listen.song.displayCollectionArtist }
        }
        guard !recentSongs.isEmpty else { return [] }

        let recent = Set(
            recentSongs
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(DailySuggestion.recentArtists)
                .map(\.key),
        )

        let fresh = daysAgo(DailySuggestion.freshnessDays)
        let ranked = library.songs
            .filter { song in
                guard let artist = song.suggestionArtist, recent.contains(artist) else { return false }
                guard let entry = bySong[song.id] else { return true }
                return entry.lastPlayedAt < fresh
            }
            .sorted { $0.id < $1.id }

        return DailyDrawing.shortlist(
            ranked,
            artistOf: \.suggestionArtist,
            perArtist: DailySuggestion.perArtist,
            limit: DailySuggestion.shortlistSize,
        ).map { song in
            Suggestion(
                kind: .inTheSpirit,
                song: song,
                reason: SuggestionReason(anchorArtist: song.suggestionArtist.flatMap { names[$0] }),
            )
        }
    }

    /// S7 : jamais lancé, le dernier ajouté de chaque artiste.
    private func neverPlayed() -> [Suggestion] {
        var artistPlays: [String: Int] = [:]
        for listen in presentListens {
            guard let artist = listen.song.suggestionArtist else { continue }
            artistPlays[artist, default: 0] += listen.entry.playCount
        }

        func plays(of song: Song) -> Int {
            song.suggestionArtist.flatMap { artistPlays[$0] } ?? 0
        }

        let ranked = Self.latestPerArtist(library.songs.filter { bySong[$0.id] == nil })
            .sorted { lhs, rhs in
                let (left, right) = (plays(of: lhs), plays(of: rhs))
                if left != right { return left > right }
                return Self.isMoreRecentlyAdded(lhs, than: rhs)
            }
            .prefix(DailySuggestion.pool)

        return DailyDrawing.shortlist(
            ranked,
            artistOf: \.suggestionArtist,
            perArtist: 1,
            limit: DailySuggestion.shortlistSize,
        ).map { song in
            Suggestion(
                kind: .neverPlayed,
                song: song,
                reason: SuggestionReason(artistPlayCount: plays(of: song), addedAt: song.addedAt),
            )
        }
    }

    /// Le dernier ajouté de chaque artiste ; un morceau sans artiste fait son
    /// propre groupe (S7 et E6).
    private static func latestPerArtist(_ songs: [Song]) -> [Song] {
        var latest: [String: Song] = [:]
        var withoutArtist: [Song] = []

        for song in songs {
            guard let artist = song.suggestionArtist else {
                withoutArtist.append(song)
                continue
            }
            if let held = latest[artist], !isMoreRecentlyAdded(song, than: held) { continue }
            latest[artist] = song
        }
        // L'ordre de sortie importe peu, le tri qui suit départage tout ; on
        // le fixe quand même pour qu'aucun résultat ne dépende du hachage.
        return latest.values.sorted { $0.id < $1.id } + withoutArtist
    }

    /// Le plus récemment ajouté d'abord ; un morceau non daté après les autres ;
    /// à égalité, le plus petit identifiant.
    private static func isMoreRecentlyAdded(_ lhs: Song, than rhs: Song) -> Bool {
        let (left, right) = (lhs.addedAt ?? .distantPast, rhs.addedAt ?? .distantPast)
        return left != right ? left > right : lhs.id < rhs.id
    }
}
