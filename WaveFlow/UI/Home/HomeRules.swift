import Foundation

// Les règles de l'accueil qui ne dessinent rien : le salut et son heure, ce
// que contient l'appareil, quels blocs paraissent et avec quoi. Elles se
// calculent sans écran et s'éprouvent dans le harnais Linux — même partage
// que `HomeRules.kt` et `ResolvedResume.kt` sur Android.
//
// L'écran ne fait que lire `HomeContent` : chaque bloc n'y figure que s'il a
// de vraies données, et c'est ici que cela se décide.

// MARK: - Le salut

nonisolated enum HomeGreeting {

    /// Les paliers du salut : « Bonjour » de 5 h à 18 h, « Bonsoir » jusqu'à
    /// 23 h, « Bonne nuit » ensuite — les heures d'Android.
    static let morning = 5
    static let evening = 18
    static let night = 23

    /// Le salut de l'heure [hour], sans son point.
    static func text(forHour hour: Int) -> String {
        switch hour {
        case morning ..< evening: "Bonjour"
        case evening ..< night: "Bonsoir"
        default: "Bonne nuit"
        }
    }

    /// Le salut de [date], lu dans [calendar] (le fuseau de l'utilisateur).
    static func text(at date: Date, calendar: Calendar) -> String {
        text(forHour: calendar.component(.hour, from: date))
    }

    /// Le prochain instant, **strictement** après [date], où le salut peut
    /// changer : 5 h, 18 h, 23 h, ou minuit.
    ///
    /// Strictement : appelée à l'heure pile d'un palier, elle rend le
    /// suivant, et l'attente de l'écran ne repart pas pour zéro seconde en
    /// boucle. Minuit compte aussi, bien que le salut n'y change pas : c'est de
    /// là que se calculent les paliers du lendemain, et un changement d'heure
    /// dans la nuit les déplace.
    static func nextChange(after date: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: date)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? date.addingTimeInterval(86_400)
        let steps = [morning, evening, night].compactMap { hour in
            calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today)
        }
        return (steps + [tomorrow]).first { $0 > date } ?? tomorrow
    }

    /// Ce que contient l'appareil, sous le salut : « 42 titres · 5 albums sur
    /// l'appareil » ; rien sans morceau — une bibliothèque vide le dit plus
    /// bas, et « 0 titre » sous un salut n'apprendrait rien.
    static func summary(of library: Library) -> String? {
        guard !library.songs.isEmpty else { return nil }
        return "\(trackCountLabel(library.songs.count)) · \(albumCountLabel(library.albums.count)) sur l'appareil"
    }
}

// MARK: - Le module de lecture

/// Ce que montre le module de lecture, qui ne confond jamais deux choses.
nonisolated enum HomeModule: Hashable, Sendable {

    /// Le morceau que tient le lecteur, en lecture ou en pause.
    case nowPlaying(Song)

    /// Rien n'étant chargé : la dernière écoute réelle, à relancer dans son
    /// album.
    case resume(Resume)

    /// Ni morceau chargé ni historique : de quoi commencer, *Au hasard*.
    case start
}

/// Ce que la carte du morceau chargé dit de lui, au-dessus de son titre — le
/// `listeningState` d'Android.
nonisolated enum HomeListening: Hashable, Sendable {

    /// Le morceau joue, ou se charge pour jouer.
    case playing

    /// La file est allée au bout et n'a plus rien à jouer.
    case finished

    /// Tout le reste : une pause, un arrêt sur « suivant », une fin qu'une
    /// répétition allumée depuis rouvrirait.
    case paused

    var label: String {
        switch self {
        case .playing: "En écoute"
        case .finished: "Écoute terminée"
        case .paused: "En pause"
        }
    }

    /// L'état du lecteur, en trois mots.
    ///
    /// « Écoute terminée » demande le fait (la file allée au bout,
    /// `PlaybackController.reachedEnd`) **et** ce qu'il en reste à l'instant
    /// où l'on regarde, comme `playbackFinished` sur Android : rien qui suive
    /// dans l'ordre de traversée — l'aléatoire rebâti après la fin remet des
    /// morceaux devant —, et pas de répétition, qu'un appui sur lecture ferait
    /// repartir. iOS tient l'ordre réel de la file (`upcomingCount`) : pas de
    /// cas où il ne décrirait pas la file, contrairement au `playOrder` de
    /// Media3.
    static func of(
        isPlaying: Bool,
        reachedEnd: Bool,
        upcomingCount: Int,
        repeatMode: RepeatMode,
    ) -> HomeListening {
        if isPlaying { return .playing }
        if reachedEnd && upcomingCount == 0 && repeatMode == .off { return .finished }
        return .paused
    }
}

// MARK: - Les étagères

/// Ce qui montre une étagère : une pochette, ou le disque d'un artiste.
nonisolated enum ShelfPicture: Hashable, Sendable {
    case cover(URL?, seed: String)
    case portrait(name: String, URL?)
}

/// Une étagère de l'accueil : une catégorie de la bibliothèque, son compte, et
/// ce qu'elle contient.
nonisolated struct HomeShelf: Hashable, Identifiable, Sendable {

    let category: LibraryCategory

    /// « 9 albums » ; `nil` tant que le compte n'est pas connu (les playlists
    /// pendant leur première lecture, ou illisibles).
    let count: String?

    /// Trois images au plus ; vide, l'étagère montre l'icône de sa catégorie.
    let pictures: [ShelfPicture]

    var id: LibraryCategory { category }

    /// Les images qu'une étagère montre, au plus.
    static let previewCount = 3
}

// MARK: - La suggestion

/// La suggestion du jour telle que l'accueil la montre : la bande et sa ligne.
nonisolated struct HomeSuggestion: Hashable, Sendable {
    let band: SuggestionBand
    /// « Jamais écouté · ajouté le 28 nov. », `nil` sans rien à dire.
    let line: String?
}

// MARK: - La composition

/// L'accueil, composé : chaque bloc seulement s'il a de vraies données.
nonisolated struct HomeContent: Hashable, Sendable {

    /// L'état de la bibliothèque, qui décide du reste de la page.
    nonisolated enum Status: Hashable, Sendable {
        /// Première lecture : rien n'est encore connu.
        case loading
        /// Bibliothèque illisible, avec ce qu'en dit le scan.
        case failed(String)
        /// Lue, et vide.
        case empty
        case ready
    }

    let status: Status

    /// Sous le salut, ce que contient l'appareil.
    let summary: String?

    /// Le module de lecture ; `nil` quand il n'y a rien à y dire encore — un
    /// historique qui se lit, ou une bibliothèque vide sans morceau chargé.
    let module: HomeModule?

    let shelves: [HomeShelf]

    let suggestion: HomeSuggestion?

    /// Ajouts récents, les plus récents d'abord.
    let recentlyAdded: [Album]

    /// Écoutés récemment, sans l'album de la reprise quand sa carte le montre.
    let recentlyPlayed: [Album]

    /// Les albums du carrousel « Ajouts récents », au plus : ceux d'Android
    /// (`AJOUTS`).
    static let recentlyAddedCount = 6

    /// Compose l'accueil.
    ///
    /// - Parameters:
    ///   - history: l'historique, la plus récente écoute d'abord
    ///     (`PlayHistoryStore.entries`).
    ///   - historyIsLoading: sa première lecture n'est pas finie. Le module
    ///     se tait alors plutôt que de proposer *Au hasard* une fraction de
    ///     seconde avant la reprise.
    ///   - nowPlaying: le morceau que tient le lecteur, en lecture ou en pause.
    ///   - band: la suggestion du jour (`DailySuggestionStore.band`).
    ///   - playlists: le compte des playlists, s'il est connu.
    static func compose(
        library: Library,
        history: [PlayHistoryEntry],
        historyIsLoading: Bool,
        nowPlaying: Song?,
        band: SuggestionBand?,
        playlists: PlaylistListing,
    ) -> HomeContent {
        let status: Status = if let message = library.errorMessage {
            .failed(message)
        } else if library.isLoading && library.songs.isEmpty {
            .loading
        } else if library.songs.isEmpty {
            .empty
        } else {
            .ready
        }

        // Sans bibliothèque lisible, seul ce que tient le lecteur se montre : il
        // joue quand même. Pas de reprise, pas d'étagères, pas de suggestion —
        // ses morceaux ne se lanceraient pas (S26).
        guard status == .ready else {
            return HomeContent(
                status: status,
                summary: nil,
                module: nowPlaying.map(HomeModule.nowPlaying),
                shelves: [],
                suggestion: nil,
                recentlyAdded: [],
                recentlyPlayed: [],
            )
        }

        let resume = library.resume(from: history)
        let module: HomeModule? = if let nowPlaying {
            .nowPlaying(nowPlaying)
        } else if historyIsLoading {
            nil
        } else if let resume {
            .resume(resume)
        } else {
            .start
        }

        // La reprise, quand sa carte est à l'écran, montre déjà son album : il
        // ne revient pas dans la rangée. Un morceau chargé la cache, et
        // l'album y reprend sa place.
        let resumeShown: Resume? = if case .resume(let shown) = module { shown } else { nil }

        return HomeContent(
            status: status,
            summary: HomeGreeting.summary(of: library),
            module: module,
            shelves: shelves(of: library, playlists: playlists),
            suggestion: suggestion(band, library: library, history: history, module: module),
            // Seuls les albums datés : un album dont le système de fichiers
            // ne dit pas l'arrivée n'est pas un ajout récent, et une
            // bibliothèque sans aucune date n'aurait qu'un ordre alphabétique
            // à montrer sous ce titre.
            recentlyAdded: Array(library.albumsByRecentlyAdded.lazy.filter { $0.addedAt != nil }.prefix(recentlyAddedCount)),
            recentlyPlayed: library.recentlyPlayedAlbums(from: history, excluding: resumeShown?.album?.id),
        )
    }

    /// Les quatre étagères, dans l'ordre des pastilles de la bibliothèque.
    static func shelves(of library: Library, playlists: PlaylistListing) -> [HomeShelf] {
        let preview = HomeShelf.previewCount
        // Les pochettes des titres, une par image : les titres d'un même album
        // partagent la sienne, et trois fois la même ne montrerait rien. Une
        // boucle et non un `lazy.filter` : son prédicat, qui retient ce qu'il a
        // vu, serait rappelé à chaque relecture de la séquence.
        var seen: Set<String> = []
        var songCovers: [ShelfPicture] = []
        for song in library.songs where songCovers.count < preview {
            guard seen.insert(song.artworkURL?.absoluteString ?? "seed:\(song.artworkSeed)").inserted else { continue }
            songCovers.append(.cover(song.artworkURL, seed: song.artworkSeed))
        }

        return [
            HomeShelf(
                category: .albums,
                count: albumCountLabel(library.albums.count),
                pictures: library.albumsByRecentlyAdded.prefix(preview).map { .cover($0.artworkURL, seed: $0.title) },
            ),
            HomeShelf(
                category: .artists,
                count: artistCountLabel(library.artists.count),
                pictures: library.artists.prefix(preview).map { .portrait(name: $0.name, $0.artworkURL) },
            ),
            HomeShelf(category: .songs, count: trackCountLabel(library.songs.count), pictures: songCovers),
            HomeShelf(category: .playlists, count: playlistCount(playlists), pictures: []),
        ]
    }

    /// Le compte des playlists : connu dès la première lecture finie, zéro
    /// compris — l'étagère reste, c'est là qu'on va en créer une.
    private static func playlistCount(_ listing: PlaylistListing) -> String? {
        switch listing {
        case .list(let count): playlistCountLabel(count)
        case .empty: playlistCountLabel(0)
        case .loading, .failed: nil
        }
    }

    /// La suggestion, quand il y en a une à montrer.
    ///
    /// Elle s'efface tant que le module montre son morceau — chargé, ou à
    /// reprendre : il n'occupe pas deux places (#118 d'Android). Un morceau
    /// que la bibliothèque n'a plus ne se suggère pas : il ne se lancerait
    /// pas.
    static func suggestion(
        _ band: SuggestionBand?,
        library: Library,
        history: [PlayHistoryEntry],
        module: HomeModule?,
    ) -> HomeSuggestion? {
        guard let band, library.errorMessage == nil, library.songsByID[band.song.id] != nil else { return nil }
        switch module {
        case .nowPlaying(let song) where song.id == band.song.id: return nil
        case .resume(let resume) where resume.song.id == band.song.id: return nil
        default: break
        }
        return HomeSuggestion(band: band, line: band.line(recentlyPlayed: recentlyPlayedIDs(history, in: library)))
    }

    /// Les morceaux des écoutes récentes que l'accueil montre, reprise
    /// comprise : un *Jamais écouté* qui en fait partie se dit « Écouté
    /// récemment ». Les mêmes [Library.recentPlays] écoutes que la rangée,
    /// comme Android (`listenedIds`), et non tout l'historique.
    static func recentlyPlayedIDs(_ history: [PlayHistoryEntry], in library: Library) -> Set<String> {
        Set(history.prefix(Library.recentPlays).lazy.map(\.songID).filter { library.songsByID[$0] != nil })
    }
}

// MARK: - Mise en page

nonisolated enum HomeLayout {

    /// La colonne de l'accueil, au plus : sur un iPad ou un iPhone en
    /// paysage, la reprise étirée sur toute la largeur laisserait un grand
    /// vide entre la pochette et le disque.
    static let maxWidth = 840.0

    /// L'écart entre deux tuiles d'un carrousel.
    static let carouselSpacing = 12.0

    /// La largeur d'une tuile de carrousel pour une colonne de [width] pt :
    /// deux tuiles pleines et un peu plus du tiers de la troisième — le bord
    /// qui dit que la rangée défile —, bornée de 132 à 200 pt. La formule
    /// d'Android (`carouselTileWidth`).
    ///
    /// Aux tailles d'accessibilité ([accessibilitySize]), une tuile pleine et
    /// le même bord de la suivante, bornée de 132 à 320 pt : à 150 pt, le
    /// titre d'un album se coupait au milieu d'un mot (« Dough / nut », vu au
    /// simulateur). Divergence d'iOS : Android ne règle pas la tuile sur la
    /// taille du texte.
    static func tileWidth(forWidth width: Double, gutter: Double, accessibilitySize: Bool = false) -> Double {
        if accessibilitySize {
            let share = (width - gutter - carouselSpacing) / 1.35
            return min(max(share, 132), 320)
        }
        let share = (width - gutter - carouselSpacing * 2) / 2.35
        return min(max(share, 132), 200)
    }
}
