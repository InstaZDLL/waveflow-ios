import Foundation
import Testing
@testable import WaveFlow

/// Les règles des favoris et des notes (D23 à D27) : quand le cœur et
/// « Noter… » s'offrent, le toucher d'une étoile, la feuille qui se cache ou
/// se ferme, et ce que montre la pastille Favoris.
struct PersonalRulesTests {

    private typealias Fixture = RemoteCatalogFixture

    private let open = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "nayeon")
    private let other = CatalogAccount(server: URL(string: "https://music.exemple.com")!, username: "mara")

    private let track = ServerEntity(.track, id: "t1")
    private let album = ServerEntity(.album, id: "a1")
    private let artist = ServerEntity(.artist, id: "r1")

    private func view(
        of account: CatalogAccount? = nil,
        favorites: [ServerEntity] = [],
        ratings: [ServerEntity: Int] = [:],
        bookmarks: [ServerBookmark] = [],
        history: [ServerListen] = [],
    ) -> PersonalDataView {
        PersonalDataView(
            account: account ?? open,
            favorites: favorites.map { ServerFavorite(entity: $0, starredAt: nil, isPending: false) },
            ratings: ratings,
            bookmarks: bookmarks,
            history: history,
        )
    }

    private func bookmark(_ trackID: String, at positionMs: Int64) -> ServerBookmark {
        ServerBookmark(trackID: trackID, positionMs: positionMs, comment: nil, updatedAt: nil, isPending: false)
    }

    private func sections(_ state: PersonalDataState, cards: [ServerEntity: CardLookup] = [:]) -> FavoriteSections? {
        guard case .sections(let sections) = PersonalRules.favoritesBody(state: state, shownAccount: open, cards: cards)
        else { return nil }
        return sections
    }

    private func playing(_ songID: String, under account: CatalogAccount) -> QueueTrack {
        .remote(RemoteTrack(song: Fixture.song(songID), account: account))
    }

    // MARK: - Le cœur et la note

    @Test func marksReadTheViewOfTheShownAccount() {
        let state = PersonalDataState.ready(view(favorites: [album], ratings: [album: 4]))

        let marks = PersonalRules.marks(of: album, in: state, shownAccount: open)

        #expect(marks == PersonalMarks(entity: album, isFavorite: true, rating: 4, account: open))
        #expect(marks?.favoriteActionLabel == "Retirer des favoris")
        #expect(PersonalRules.marks(of: track, in: state, shownAccount: open)?.favoriteActionLabel == "Ajouter aux favoris")
    }

    /// D24 : une page d'un compte quitté n'offre rien au compte ouvert, et
    /// rien ne s'offre sans vue prête.
    @Test func marksAreOfferedOnlyForTheShownAccountOnceReady() {
        let ready = PersonalDataState.ready(view())

        #expect(PersonalRules.marks(of: album, in: ready, shownAccount: other) == nil)
        #expect(PersonalRules.marks(of: album, in: ready, shownAccount: nil) == nil)
        for state in [PersonalDataState.loading, .signedOut, .unreadable] {
            #expect(PersonalRules.marks(of: album, in: state, shownAccount: open) == nil)
        }
    }

    @Test func playerOffersMarksForATrackOfTheOpenAccountOnly() {
        let state = PersonalDataState.ready(view(favorites: [track]))

        let marks = PersonalRules.marks(ofPlaying: playing("t1", under: open), queueLeftItsAccount: false, in: state)
        #expect(marks == PersonalMarks(entity: track, isFavorite: true, rating: 0, account: open))

        // Lancé sous un autre compte, qui continue après la connexion à
        // celui-ci : son identifiant ne dit rien ici.
        #expect(PersonalRules.marks(ofPlaying: playing("t1", under: other), queueLeftItsAccount: false, in: state) == nil)
        // Un fichier de l'appareil n'a pas d'identifiant côté serveur (D23).
        let local = QueueTrack.local(SongFixture.song("a.m4a"))
        #expect(PersonalRules.marks(ofPlaying: local, queueLeftItsAccount: false, in: state) == nil)
        #expect(PersonalRules.marks(ofPlaying: nil, queueLeftItsAccount: false, in: state) == nil)
    }

    /// Une file orpheline finit son morceau sans rien offrir, même si son
    /// compte est revenu entre-temps.
    @Test func orphanedQueueOffersNothingEvenWhenItsAccountIsBack() {
        let state = PersonalDataState.ready(view())

        #expect(PersonalRules.marks(ofPlaying: playing("t1", under: open), queueLeftItsAccount: true, in: state) == nil)
    }

    /// D25 : toucher l'étoile de la note en cours l'efface.
    @Test func touchingTheCurrentStarClearsTheRating() {
        #expect(PersonalRules.rating(afterTouching: 3, current: 3) == 0)
        #expect(PersonalRules.rating(afterTouching: 4, current: 3) == 4)
        #expect(PersonalRules.rating(afterTouching: 1, current: 0) == 1)
        #expect(PersonalRules.rating(afterTouching: 5, current: 2) == 5)
    }

    @Test func ratingLabels() {
        #expect(PersonalRules.ratingLabel(0) == "Sans note")
        #expect(PersonalRules.ratingLabel(1) == "1 étoile")
        #expect(PersonalRules.ratingLabel(4) == "4 étoiles")
        #expect(PersonalRules.starActionLabel(2, current: 2) == "Effacer la note")
        #expect(PersonalRules.starActionLabel(3, current: 2) == "Noter 3 étoiles")
        #expect(PersonalRules.starActionLabel(1, current: 0) == "Noter 1 étoile")
    }

    /// D25 : la feuille garde le compte qui l'a ouverte ; elle se cache le
    /// temps d'un chargement, se ferme sans session ou sous un autre compte.
    @Test func ratingSheetHidesWhileLoadingAndClosesElsewhere() {
        func presence(_ state: PersonalDataState) -> RatingSheetPresence {
            PersonalRules.ratingSheet(for: album, openedUnder: open, in: state)
        }

        #expect(presence(.ready(view(ratings: [album: 2]))) == .shown(rating: 2))
        #expect(presence(.ready(view())) == .shown(rating: 0))
        #expect(presence(.loading) == .hidden)
        #expect(presence(.unreadable) == .hidden)
        #expect(presence(.signedOut) == .closed)
        #expect(presence(.ready(view(of: other, ratings: [album: 2]))) == .closed)
    }

    // MARK: - La pastille Favoris

    @Test func favoritesBodySaysWhatItCannotShow() {
        func body(_ state: PersonalDataState, shown: CatalogAccount? = nil) -> FavoritesBody {
            PersonalRules.favoritesBody(state: state, shownAccount: shown ?? open, cards: [:])
        }

        #expect(body(.loading) == .loading)
        #expect(body(.signedOut) == .signedOut)
        #expect(body(.unreadable) == .unreadable)
        #expect(body(.ready(view())) == .empty)
        #expect(PersonalRules.favoritesBody(state: .ready(view()), shownAccount: nil, cards: [:]) == .signedOut)
    }

    /// D26 : une session dont le compte n'est pas encore arrivé jusqu'à la vue
    /// lit encore — jamais les favoris de l'autre.
    @Test func viewOfAnotherAccountStillReads() {
        let state = PersonalDataState.ready(view(of: other, favorites: [album]))

        #expect(PersonalRules.favoritesBody(state: state, shownAccount: open, cards: [:]) == .loading)
    }

    /// Chaque sorte garde l'ordre de la vue : en attente en tête, puis le plus
    /// récent d'abord.
    @Test func favoritesAreSortedByKindInTheOrderOfTheView() {
        let tracks = [ServerEntity(.track, id: "t2"), ServerEntity(.track, id: "t1")]
        let state = PersonalDataState.ready(view(favorites: [tracks[0], album, artist, tracks[1]]))

        guard case .sections(let sections) = PersonalRules.favoritesBody(state: state, shownAccount: open, cards: [:]) else {
            Issue.record("Des sections étaient attendues")
            return
        }

        #expect(sections.tracks.map(\.entity) == tracks)
        #expect(sections.albums.map(\.entity) == [album])
        #expect(sections.artists.map(\.entity) == [artist])
    }

    /// D27 : une entité que le serveur ne connaît plus ne s'affiche pas ;
    /// s'il n'en reste aucune, la page est vide.
    @Test func absentCardsAreHidden() {
        let state = PersonalDataState.ready(view(favorites: [track, album]))

        let body = PersonalRules.favoritesBody(state: state, shownAccount: open, cards: [track: .absent])
        guard case .sections(let sections) = body else {
            Issue.record("Des sections étaient attendues")
            return
        }
        #expect(sections.tracks.isEmpty)
        #expect(sections.albums.map(\.entity) == [album])

        let none = PersonalRules.favoritesBody(state: state, shownAccount: open, cards: [track: .absent, album: .absent])
        #expect(none == .empty)
    }

    @Test func rowsSayWhatTheyKnowOfTheirCard() {
        let song = Fixture.song("t1", title: "Onde", artist: nil)
        let loaded = FavoriteRow(entity: track, lookup: .loaded(.track(song)))
        #expect(loaded.title == "Onde")
        #expect(loaded.subtitle == "Artiste inconnu")

        let waiting = FavoriteRow(entity: track, lookup: nil)
        #expect(waiting.title == "Chargement…")
        #expect(waiting.subtitle == nil)

        let failed = FavoriteRow(entity: track, lookup: .failed)
        #expect(failed.title == "Fiche indisponible")
        #expect(failed.subtitle == "Touche pour réessayer")
        #expect(failed.isUnavailable)
        // La vignette ne prend pas le libellé d'attente pour un nom.
        #expect(failed.pictureName == "")
        #expect(waiting.pictureName == "")
        #expect(loaded.pictureName == "Onde")

        // Une ligne d'album ouvre sa page, qui se charge d'elle-même : rien à
        // promettre de plus.
        #expect(FavoriteRow(entity: album, lookup: .failed).subtitle == nil)
        let albumRow = FavoriteRow(entity: album, lookup: .loaded(.album(Fixture.album("a1", title: "Marée", artist: "Mara"))))
        #expect(albumRow.title == "Marée")
        #expect(albumRow.subtitle == "Mara")
        let artistRow = FavoriteRow(entity: artist, lookup: .loaded(.artist(Fixture.artist("r1", name: "Zéphyr"))))
        #expect(artistRow.title == "Zéphyr")
        #expect(artistRow.subtitle == nil)
    }

    /// Une ligne de titre lance les titres lus, dans l'ordre de la page.
    @Test func playableTracksAreTheLoadedOnesInOrder() {
        let ids = ["t1", "t2", "t3"]
        let rows = [
            FavoriteRow(entity: ServerEntity(.track, id: ids[0]), lookup: .loaded(.track(Fixture.song(ids[0])))),
            FavoriteRow(entity: ServerEntity(.track, id: ids[1]), lookup: .failed),
            FavoriteRow(entity: ServerEntity(.track, id: ids[2]), lookup: .loaded(.track(Fixture.song(ids[2])))),
        ]
        let sections = FavoriteSections(tracks: rows, albums: [], artists: [])

        #expect(sections.playableTracks.map(\.id) == ["t1", "t3"])
    }

    // MARK: - « Reprendre » et l'historique

    /// D29 : les signets de la vue, dans son ordre, avant les favoris ; la
    /// ligne dit où elle reprendra, dès avant sa fiche, et la piste lue y
    /// forme la file.
    @Test func resumeListsTheBookmarksFirst() throws {
        let ids = ["t1", "t2", "t3"]
        let state = PersonalDataState.ready(view(
            favorites: [album],
            bookmarks: [bookmark(ids[0], at: 5_025_000), bookmark(ids[1], at: 754_000), bookmark(ids[2], at: 60_000)],
        ))
        let cards: [ServerEntity: CardLookup] = [
            ServerEntity(.track, id: ids[0]): .loaded(.track(Fixture.song(ids[0], title: "Mix"))),
            ServerEntity(.track, id: ids[1]): .absent,
        ]

        let sections = try #require(self.sections(state, cards: cards))

        #expect(sections.resume.map(\.entity.id) == ["t1", "t3"])
        #expect(sections.resume.map(\.subtitle) == ["Reprendre à 1:23:45", "Reprendre à 1:00"])
        #expect(sections.resume.map(\.title) == ["Mix", "Chargement…"])
        #expect(sections.resumableTracks.map(\.id) == ["t1"])
        #expect(sections.albums.map(\.entity) == [album])
        #expect(sections.history.isEmpty)
    }

    /// D28 : les 50 écoutes les plus récentes, chacune sa ligne — la même
    /// piste écoutée deux fois en fait deux —, celles que le serveur ne
    /// connaît plus retirées après le compte.
    @Test func historyShowsTheFiftyLatestListens() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let listens = (0..<60).map { index in
            ServerListen(trackID: index == 1 ? "t0" : "t\(index)", playedAt: start.addingTimeInterval(-Double(index)))
        }
        let cards: [ServerEntity: CardLookup] = [ServerEntity(.track, id: "t2"): .absent]
        let state = PersonalDataState.ready(view(history: listens))

        let sections = try #require(self.sections(state, cards: cards))

        #expect(PersonalRules.historyLimit == 50)
        #expect(sections.history.count == 49)
        #expect(sections.history.map(\.entity.id) == ["t0", "t0"] + (3..<50).map { "t\($0)" })
        #expect(Set(sections.history.map(\.id)).count == 49)
        // Une écoute n'est pas un signet : la ligne dit l'artiste.
        #expect(sections.history.allSatisfy { $0.bookmarkPosition == nil })
    }

    /// Un historique ou un signet seul suffit à remplir la page.
    @Test func historyOrBookmarksAloneAreNotAnEmptyPage() {
        let listened = PersonalDataState.ready(view(history: [ServerListen(trackID: "t1", playedAt: .now)]))
        let marked = PersonalDataState.ready(view(bookmarks: [bookmark("t1", at: 60_000)]))

        #expect(sections(listened)?.history.count == 1)
        #expect(sections(marked)?.resume.count == 1)
        #expect(PersonalRules.favoritesBody(
            state: listened,
            shownAccount: open,
            cards: [ServerEntity(.track, id: "t1"): .absent],
        ) == .empty)
    }

    /// Une ligne indisponible dit qu'on peut réessayer, même dans
    /// « Reprendre ».
    @Test func unavailableResumeRowOffersToRetry() {
        let row = FavoriteRow(entity: track, lookup: .failed, bookmarkPosition: .seconds(90))

        #expect(row.subtitle == "Touche pour réessayer")
        #expect(FavoriteRow(entity: track, lookup: nil, bookmarkPosition: .seconds(90)).subtitle == "Reprendre à 1:30")
    }

    @Test func settledLookupsAreNotAskedAgain() {
        #expect(CardLookup.loaded(.album(Fixture.album("a1"))).isSettled)
        #expect(CardLookup.absent.isSettled)
        #expect(!CardLookup.failed.isSettled)
    }
}
