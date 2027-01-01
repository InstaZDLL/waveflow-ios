import SwiftUI

// Le cœur et « Noter… » des entités du serveur (D23 à D25), tels que les
// écrans du serveur et le lecteur les montrent. Ce qui s'offre, et quand, est
// décidé par `PersonalRules` ; ici, seulement le dessin et le geste. Chaque
// geste passe le compte que l'écran montrait : `PersonalDataStore` le refuse
// s'il n'est plus ouvert, et l'écran, qui ne lit que son état, ne montre alors
// rien de faux. Un geste refusé — un autre compte, ou une file qui ne prend
// rien (la base de repli, D21 bis) — se dit : sans quoi le cœur ou la note ne
// changeraient pas, sans un mot. Android le tait (il journalise seulement) ;
// ses playlists du serveur, elles, le disent, et c'est ce qu'on suit.

// MARK: - Le cœur

/// Le cœur d'une entité du serveur : plein et à l'accent quand elle est en
/// favori, au trait sinon. Le toucher pose ou retire le favori ; l'écriture
/// part en file, et le cœur change tout de suite, porté par l'état du store
/// (D16).
struct FavoriteButton: View {

    let marks: PersonalMarks

    /// La couleur du cœur vide ; celle du cœur plein est l'accent.
    var tint: Color = .sonicInk2

    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.favoriteRefused) private var favoriteRefused

    var body: some View {
        Button {
            if !personalData.toggleFavorite(marks.entity, as: marks.account) { favoriteRefused(()) }
        } label: {
            Image(systemName: marks.isFavorite ? "heart.fill" : "heart")
                .font(.title3.weight(.semibold))
                // Comme le chevron du lecteur : l'icône s'arrête au dernier
                // cran hors accessibilité, pour rester dans sa cible.
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(marks.isFavorite ? Color.sonicAccent : tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: SonicSpacing.minTarget, height: SonicSpacing.minTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Le geste qu'il fera, comme Android ; l'état se dit en valeur.
        .accessibilityLabel(marks.favoriteActionLabel)
        .accessibilityValue(marks.isFavorite ? "En favori" : "")
        .accessibilityShowsLargeContentViewer {
            Label(marks.favoriteActionLabel, systemImage: marks.isFavorite ? "heart.fill" : "heart")
        }
    }
}

// MARK: - « Noter… »

/// Ce qu'une feuille « Noter… » note, et sous quel compte (D25) : celui que
/// l'écran montrait quand on l'a ouverte.
struct RatingTarget: Hashable {
    let entity: ServerEntity
    /// Le titre de la piste ou de l'album, le nom de l'artiste.
    let title: String
    let account: CatalogAccount
}

extension EnvironmentValues {
    /// Ouvre « Noter… » ; posé par `ratingSheetHost()`.
    @Entry var openRating = RouteAction<RatingTarget>.none

    /// Dit qu'un cœur n'a rien écrit ; posé par `ratingSheetHost()`, qui
    /// tient l'alerte là où la feuille se tient : une par pile, une au
    /// lecteur, présentée par-dessus ce que l'utilisateur regarde.
    @Entry var favoriteRefused = RouteAction<Void>.none
}

extension View {

    /// Tient la feuille « Noter… » des vues qu'il enveloppe, et l'alerte d'un
    /// cœur refusé, et pose `openRating` et `favoriteRefused` dans leur
    /// environnement. Une fois par pile : les pages poussées en héritent.
    func ratingSheetHost() -> some View {
        modifier(RatingSheetHost())
    }
}

/// La feuille « Noter… » d'une pile, et ce qui la fait se cacher ou se
/// fermer (`PersonalRules.ratingSheet`) : elle se cache le temps d'un
/// chargement et revient avec lui ; une session fermée ou un autre compte la
/// ferment pour de bon.
private struct RatingSheetHost: ViewModifier {

    @Environment(PersonalDataStore.self) private var personalData
    @State private var target: RatingTarget?
    @State private var refusesFavorite = false

    func body(content: Content) -> some View {
        let presence = target.map {
            PersonalRules.ratingSheet(for: $0.entity, openedUnder: $0.account, in: personalData.state)
        }
        let isShown = if case .shown = presence { true } else { false }
        content
            .environment(\.openRating, RouteAction { target = $0 })
            .environment(\.favoriteRefused, RouteAction { refusesFavorite = true })
            .alert("Favoris", isPresented: $refusesFavorite) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Le favori n'a pas pu être enregistré.")
            }
            .sheet(isPresented: Binding(
                get: { isShown },
                // Seule une feuille montrée se ferme par le geste : quand
                // c'est le chargement qui la cache, la cible reste, et la
                // feuille revient avec lui.
                set: { if !$0, isShown { target = nil } },
            )) {
                if let target { RatingSheet(target: target) }
            }
            .onChange(of: presence) { _, presence in
                if presence == .closed { target = nil }
            }
            #if DEBUG
            // La galerie (`rate`) ouvre la feuille sans toucher l'écran.
            .task {
                if let requested = ServerGalleryPage.requestedRating { target = requested }
            }
            #endif
    }
}

/// Cinq étoiles, sur une feuille native : toucher une étoile pose sa note et
/// referme la feuille ; toucher celle de la note en cours l'efface (D25). Une
/// note que le store refuse laisse la feuille ouverte, et le dit : toucher une
/// étoile réessaie.
///
/// Le contenu défile : sur une fenêtre basse en grande police, un long titre
/// ne pousse pas les étoiles hors d'atteinte.
private struct RatingSheet: View {

    let target: RatingTarget

    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.dismiss) private var dismiss
    @State private var isRefused = false

    var body: some View {
        // Relue à chaque fois : la note montrée est celle du moment, écritures
        // en attente comprises.
        let rating = personalData.state.view?.rating(of: target.entity) ?? 0
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(target.title)
                            .sonicFont(.trackTitle)
                            .foregroundStyle(Color.sonicInk)
                            .sonicLineLimit(3)
                        Text(PersonalRules.ratingLabel(rating))
                            .sonicFont(.body)
                            .foregroundStyle(Color.sonicInk2)
                    }
                    .accessibilityElement(children: .combine)

                    HStack(spacing: 4) {
                        ForEach(1...PersonalRules.maxRating, id: \.self) { star in
                            starButton(star, rating: rating)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    if isRefused {
                        Text("La note n'a pas pu être enregistrée.")
                            .sonicFont(.body)
                            .foregroundStyle(Color.sonicInk)
                    }

                    Text("Touche la note en cours pour l'effacer.")
                        .sonicFont(.smallMeta)
                        .foregroundStyle(Color.sonicInk3)
                }
                .padding(.horizontal, SonicSpacing.gutter)
                .padding(.vertical, 8)
            }
            .navigationTitle("Noter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func starButton(_ star: Int, rating: Int) -> some View {
        let lit = star <= rating
        return Button {
            let isRated = personalData.rate(
                target.entity,
                stars: PersonalRules.rating(afterTouching: star, current: rating),
                as: target.account,
            )
            if isRated { dismiss() } else { isRefused = true }
        } label: {
            Image(systemName: lit ? "star.fill" : "star")
                .font(.title.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(lit ? Color.sonicAccent : Color.sonicInk3)
                .frame(minWidth: SonicSpacing.minTarget, minHeight: SonicSpacing.minTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(PersonalRules.starActionLabel(star, current: rating))
    }
}

// MARK: - La barre d'une page

extension View {

    /// Le cœur et l'étoile de « Noter… » dans la barre d'une page d'album ou
    /// d'artiste du serveur (D24), à côté du retour. À poser sur la page
    /// chargée seulement : en attente ou en échec, elle n'en montre pas.
    /// Rien sans vue prête du compte que la page montre.
    func personalToolbar(for entity: ServerEntity, title: String, shownAccount: CatalogAccount?) -> some View {
        modifier(PersonalToolbar(entity: entity, title: title, shownAccount: shownAccount))
    }
}

private struct PersonalToolbar: ViewModifier {

    let entity: ServerEntity
    let title: String
    let shownAccount: CatalogAccount?

    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.openRating) private var openRating
    @Environment(\.favoriteRefused) private var favoriteRefused

    func body(content: Content) -> some View {
        let marks = PersonalRules.marks(of: entity, in: personalData.state, shownAccount: shownAccount)
        content.toolbar {
            if let marks {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button(marks.favoriteActionLabel, systemImage: marks.isFavorite ? "heart.fill" : "heart") {
                        if !personalData.toggleFavorite(marks.entity, as: marks.account) { favoriteRefused(()) }
                    }
                    .tint(marks.isFavorite ? Color.sonicAccent : nil)
                    .accessibilityValue(marks.isFavorite ? "En favori" : "")

                    Button("Noter…", systemImage: marks.rating > 0 ? "star.fill" : "star") {
                        openRating(RatingTarget(entity: entity, title: title, account: marks.account))
                    }
                    .tint(marks.rating > 0 ? Color.sonicAccent : nil)
                    .accessibilityValue(PersonalRules.ratingLabel(marks.rating))
                }
            }
        }
    }
}

// MARK: - Les lignes de piste

/// Une ligne de piste du serveur, avec son menu : « Ajouter aux favoris » ou
/// « Retirer des favoris », « Noter… » (D24, D25), « Ajouter à une
/// playlist… » (PL15) et « Partager le lien » (PL19), précédés sur la page
/// d'une playlist de ce qu'on y fait du titre ([playlistActions]). Pas de cœur
/// sur la ligne. Sans vue prête du compte montré, pas de menu du tout.
struct RemoteTrackRow: View {

    let song: RemoteSong
    /// Le compte de l'écran qui montre la ligne.
    let shownAccount: CatalogAccount?
    var title: String?
    var subtitle: String?
    var duration: TimeInterval?
    var isCurrent = false
    var artwork: (url: URL?, seed: String)?
    var action: (() -> Void)?
    /// Ce que la page d'une playlist modifiable fait de ce titre (PL14).
    var playlistActions: PlaylistEntryActions?

    @Environment(CatalogStore.self) private var catalog
    @Environment(PersonalDataStore.self) private var personalData
    @Environment(\.openRating) private var openRating
    @Environment(\.favoriteRefused) private var favoriteRefused
    @Environment(\.pickServerPlaylist) private var pickPlaylist

    var body: some View {
        let entity = ServerEntity(.track, id: song.id)
        if let marks = PersonalRules.marks(of: entity, in: personalData.state, shownAccount: shownAccount) {
            TrackRow(
                title: title ?? song.title,
                subtitle: subtitle,
                duration: duration ?? song.duration,
                isCurrent: isCurrent,
                artwork: artwork,
                action: action,
            ) {
                if let playlistActions {
                    if let moveUp = playlistActions.moveUp {
                        Button("Monter", systemImage: "arrow.up", action: moveUp)
                    }
                    if let moveDown = playlistActions.moveDown {
                        Button("Descendre", systemImage: "arrow.down", action: moveDown)
                    }
                    Button(
                        "Retirer de la playlist…",
                        systemImage: "minus.circle",
                        role: .destructive,
                        action: playlistActions.remove,
                    )
                    Divider()
                }
                Button(marks.favoriteActionLabel, systemImage: marks.isFavorite ? "heart.slash" : "heart") {
                    if !personalData.toggleFavorite(entity, as: marks.account) { favoriteRefused(()) }
                }
                Button("Noter…", systemImage: "star") {
                    openRating(RatingTarget(entity: entity, title: song.title, account: marks.account))
                }
                Button("Ajouter à une playlist…", systemImage: "text.badge.plus") {
                    pickPlaylist(PlaylistPickTarget(song: song, account: marks.account))
                }
                Button("Partager le lien", systemImage: "square.and.arrow.up") {
                    catalog.shares.share(song, as: marks.account)
                }
            }
        } else {
            TrackRow(
                title: title ?? song.title,
                subtitle: subtitle,
                duration: duration ?? song.duration,
                isCurrent: isCurrent,
                artwork: artwork,
                action: action,
            )
        }
    }
}
