import Foundation

/// Ce qu'un morceau a laissé derrière lui : quand on l'a écouté, combien de
/// fois.
///
/// Une entrée par morceau et non un journal d'événements, comme la table
/// `play_history` d'Android : les deux questions qu'on pose à l'historique —
/// qu'ai-je écouté récemment, qu'est-ce que j'écoute le plus — ne demandent
/// qu'un compte et une date, et un journal grandirait sans fin. L'historique
/// reste ainsi borné par le nombre de morceaux distincts.
///
/// [songID] est l'identifiant de [Song] : le chemin relatif à `Documents`.
/// Contrairement à Android, qui préfixe `local:` ou `remote:` pour noter les
/// deux sources dans la même table, l'historique ne connaît que l'appareil :
/// le serveur est une source séparée (RFC-003), et ses écoutes ne partent
/// qu'à lui (`ScrobbleStore`), qui les garde dans son propre historique.
nonisolated struct PlayHistoryEntry: Hashable, Sendable {

    let songID: String

    let lastPlayedAt: Date

    /// Une écoute au moins : une entrée n'existe qu'à partir de la première.
    let playCount: Int
}

/// Ce qui fait d'un morceau lancé un morceau *écouté*.
///
/// Portage du `ListeningCounter` d'Android : **vingt secondes du morceau
/// parcourues en lecture**, en une fois ou en plusieurs, sauts exclus. Assez
/// pour distinguer une écoute d'un survol, assez peu pour qu'un morceau court
/// compte quand même. Un morceau sauté avant n'entre pas dans l'historique.
///
/// Le compte se fait sur la **position** du lecteur, pas sur l'horloge : la
/// pause, un tampon qui se remplit ou un morceau seulement chargé ne la font
/// pas avancer, et rien n'est compté. « Vingt secondes » est donc du temps du
/// morceau : à ×2, elles s'entendent en dix.
///
/// Une valeur sans minuterie, que le lecteur nourrit de ses positions : c'est
/// ce qui la rend vérifiable sans simulateur. Android doit réveiller son
/// compteur à l'échéance ; ici, l'observateur périodique d'`AVPlayer` livre
/// déjà la position toutes les demi-secondes.
///
/// Usage, depuis `PlaybackController` :
/// - à chaque morceau chargé, et au même morceau relancé par « répéter le
///   morceau » — la transition `REPEAT` de Media3, une autre écoute sur
///   Android —, appeler [start(_:at:)] ;
/// - à chaque saut demandé au lecteur (`seek`, depuis la barre, « précédent »
///   qui rembobine, la fin de file, ou la commande de l'écran verrouillé),
///   appeler [seekRequested(to:)], puis [seekFinished(_:at:)] dans
///   l'achèvement du saut. Un rembobinage n'est pas une nouvelle écoute :
///   sur Android aussi, revenir au début du même morceau est un saut, pas un
///   changement de piste ;
/// - à chaque position livrée par l'observateur périodique, appeler
///   [observe(position:)] ; quand il rend un morceau, l'écoute est acquise
///   et c'est le moment de l'enregistrer : l'historique de l'appareil
///   (`PlayHistoryStore.record(songID:)`) pour un fichier, le serveur
///   (`ScrobbleStore.record(trackID:as:)`) pour un morceau du serveur — et lui
///   seul, qui n'entre pas dans l'historique de l'appareil. Il ne le rend
///   qu'une fois par morceau chargé.
///
/// Le morceau est l'identifiant de la file ([QueueTrack.ID]) : le même seuil
/// vaut pour les deux sources, et un morceau du serveur porte le compte sous
/// lequel il a été lancé, celui de son écoute (N3 des écoutes).
nonisolated struct ListeningTally: Sendable {

    /// Le temps du morceau à parcourir pour qu'il compte comme écouté.
    ///
    /// La même valeur qu'Android (`DELAI_ECOUTE_MS`), pour que les deux
    /// historiques disent la même chose d'une même écoute.
    static let threshold: TimeInterval = 20

    /// La plus grande avance entre deux positions qui compte comme de la
    /// lecture. Au-delà, c'est un saut.
    ///
    /// Android est prévenu de chaque saut par Media3, et le lecteur d'ici
    /// prévient de même par [seekRequested(to:)]. Ce plafond n'est que le
    /// filet de ce qu'il ne signalerait pas : l'observateur périodique est
    /// aussi appelé quand le temps saute, et une avance d'un coup trop grande
    /// pour être de la lecture n'en est pas. Les positions
    /// arrivent toutes les 0,5 s, soit 1 s de morceau à ×2 ; trois secondes
    /// laissent de la marge à un fil principal un peu en retard, et un saut en
    /// avant plus court que cela est négligeable devant le seuil.
    ///
    /// Mesuré au simulateur (iOS 27.2) l'app en arrière-plan, audio en cours :
    /// 163 positions à 0,50 s d'écart en moyenne, 1,67 s au plus, au passage
    /// en arrière-plan. Une écoute y est donc comptée comme au premier plan.
    /// Non mesuré : l'écran verrouillé, que `simctl` ne sait pas provoquer —
    /// pour l'app, c'est le même état d'arrière-plan —, et l'appareil réel.
    ///
    /// Le revers, non éprouvé : un fil principal bloqué plus de trois secondes
    /// en pleine lecture perd ce tronçon. L'erreur va dans le sens prudent —
    /// une écoute comptée un peu tard, jamais une écoute inventée.
    static let maximumAdvance: TimeInterval = 3

    /// Un saut demandé au lecteur, que [seekFinished(_:at:)] reconnaît à son
    /// achèvement.
    struct Seek: Equatable, Sendable {
        fileprivate let number: Int
    }

    /// Le morceau en cours, `nil` avant le premier.
    private(set) var track: QueueTrack.ID?

    private var counted = false

    /// Ce qui a été parcouru du morceau, sauts exclus.
    private var covered: TimeInterval = 0

    /// La dernière position observée, d'où se mesure l'avance suivante.
    private var lastPosition: TimeInterval = 0

    /// Le dernier saut demandé, tant qu'il n'est pas achevé.
    private var pendingSeek: Seek?

    /// Le nombre de sauts demandés, qui numérote le suivant. Jamais remis à
    /// zéro, même par [start] : l'achèvement d'un saut demandé sur le morceau
    /// précédent ne doit pas passer pour celui d'un saut du nouveau.
    private var seekCount = 0

    init() {}

    /// Un morceau commence, ou recommence : le compte repart de zéro.
    ///
    /// Un saut encore en cours est oublié : `AVPlayer` l'abandonne quand on
    /// remplace l'item, et son achèvement, s'il arrive, ne doit pas laisser le
    /// compte suspendu sur le nouveau morceau.
    ///
    /// Pas d'attente comparable au changement d'item, contrairement au saut :
    /// relevé au simulateur sur « suivant » et sur la fin naturelle d'un
    /// morceau, la première position livrée après `replaceCurrentItem` est
    /// déjà celle du nouvel item, à 0.
    mutating func start(_ track: QueueTrack.ID?, at position: TimeInterval = 0) {
        self.track = track
        counted = false
        covered = 0
        lastPosition = position
        pendingSeek = nil
    }

    /// Le lecteur va sauter à [position] : jusqu'à l'achèvement du saut, rien
    /// de ce qu'il livre ne compte.
    ///
    /// Le pendant de la notification de saut de Media3. Le plafond
    /// [maximumAdvance] ne suffit pas seul : une suite de petits sauts en
    /// avant — dix fois deux secondes — passe chacun sous lui et ferait une
    /// écoute sans rien jouer.
    ///
    /// Signaler le saut à sa demande ne suffit pas non plus : `seek` est
    /// asynchrone, et l'observateur livre entre-temps une position de
    /// l'ancien endroit, d'où l'arrivée paraîtrait une avance de lecture.
    /// Relevé au simulateur à chaque saut : demande vers 4 s, position 2,38,
    /// puis 4,00 — 1,6 s comptée par saut, une écoute en quinze sauts.
    /// D'où l'attente de l'achèvement, rendu à [seekFinished(_:at:)].
    ///
    /// - Returns: le saut, à rendre à [seekFinished(_:at:)].
    mutating func seekRequested(to position: TimeInterval) -> Seek {
        seekCount += 1
        let seek = Seek(number: seekCount)
        pendingSeek = seek
        lastPosition = position
        return seek
    }

    /// Le saut [seek] est achevé, le lecteur est à [position] : la mesure
    /// repart de là, sans rien ajouter à ce qui a été parcouru.
    ///
    /// Achevé ou abandonné : `AVPlayer` appelle l'achèvement d'un saut que le
    /// suivant interrompt, ou qu'un changement d'item abandonne. Seul celui du
    /// dernier demandé lève l'attente — un saut interrompu par un autre laisse
    /// le compte suspendu jusqu'à la fin de celui-ci.
    ///
    /// Un achèvement qui ne viendrait jamais suspendrait le compte jusqu'au
    /// prochain [start]. Relevé au simulateur, il vient toujours : aussitôt
    /// sur un item pas encore prêt, en 64 ms sur un item illisible
    /// (`.failed`), et abandonné (`finished == false`) après « suivant ».
    ///
    /// - Returns: `true` si c'était le saut en cours, `false` pour un saut
    ///   interrompu ou abandonné — dont la cible ne dit plus où en est le
    ///   lecteur.
    @discardableResult
    mutating func seekFinished(_ seek: Seek, at position: TimeInterval) -> Bool {
        guard seek == pendingSeek else { return false }
        pendingSeek = nil
        lastPosition = position
        return true
    }

    /// Le saut en cours ne dira plus où est le lecteur : un saut différé —
    /// celui d'un morceau du serveur dont le ticket ne vaut plus, qui retire
    /// ou recharge l'item — prend sa place. Son achèvement, abandonné ou non,
    /// est alors refusé par [seekFinished(_:at:)], sans qu'un nouveau saut
    /// soit ouvert ni que le compte reste suspendu.
    mutating func abandonPendingSeek() {
        pendingSeek = nil
    }

    /// Ce qu'un déplacement dans la file fait au compte, hors chargement d'un
    /// item, que `PlaybackController` signale lui-même par [start] : tout
    /// item neuf est une nouvelle écoute.
    ///
    /// - `.restart`, « répéter le morceau » à la fin de celui-ci : une autre
    ///   écoute du même morceau, comme la transition `REPEAT` de Media3.
    /// - `.rewind`, « précédent » passé trois secondes, et `.stop`, la fin de
    ///   file : de simples sauts, signalés par [seekRequested(to:)]. Sur
    ///   Android aussi, revenir au début du même morceau ne change pas de
    ///   piste.
    /// - `.play` : rien ici, l'item chargé fait le [start].
    mutating func follow(_ step: PlaybackStep, track: QueueTrack.ID?) {
        switch step {
        case .restart: start(track)
        case .play, .rewind, .stop: break
        }
    }

    /// Note la position du lecteur.
    ///
    /// - Returns: le morceau quand cette position fait franchir le seuil,
    ///   `nil` sinon — et ensuite, jusqu'au prochain [start].
    mutating func observe(position: TimeInterval) -> QueueTrack.ID? {
        let advance = position - lastPosition
        lastPosition = position

        // Pendant un saut, la position vient de l'ancien endroit ou déjà du
        // nouveau : ni l'un ni l'autre n'est de la lecture.
        guard pendingSeek == nil else { return nil }

        // Un retour en arrière ne retire rien de ce qui a été écouté, un saut
        // en avant n'ajoute rien : seule une avance plausible compte.
        guard advance > 0, advance <= Self.maximumAdvance else { return nil }
        covered += advance

        guard let track, !counted, covered >= Self.threshold else { return nil }
        counted = true
        return track
    }
}

/// La reprise : la dernière écoute réelle encore dans la bibliothèque, et son
/// album pour la relancer dedans.
nonisolated struct Resume: Hashable, Sendable {

    let song: Song

    /// `nil` seulement si l'album manque à la bibliothèque, ce que le
    /// regroupement ne produit pas : chaque morceau y a le sien.
    let album: Album?
}

nonisolated extension Library {

    /// « Reprendre » : le plus récent morceau de l'historique encore présent.
    ///
    /// Un fichier effacé depuis ne se relance pas : on passe au suivant plutôt
    /// que de montrer une carte qui ne mènerait nulle part.
    ///
    /// - Parameter history: le plus récent d'abord, comme le rend le dépôt.
    func resume(from history: [PlayHistoryEntry]) -> Resume? {
        for entry in history {
            if let song = songsByID[entry.songID] {
                return Resume(song: song, album: album(song.albumId))
            }
        }
        return nil
    }

    /// Les écoutes que « Écoutés récemment » parcourt, au plus : le
    /// `HISTORIQUE` d'Android, reprise comprise.
    static let recentPlays = 21

    /// « Écoutés récemment » : les albums de l'historique, dans l'ordre où on
    /// les a écoutés, chacun une fois.
    ///
    /// - Parameter excluded: l'album de la reprise quand sa carte est à
    ///   l'écran : il y est déjà, la rangée ne le répète pas. Quand le lecteur
    ///   tient un morceau, la carte montre celui-ci et non la reprise : l'album
    ///   de la reprise revient alors dans la rangée — d'où un paramètre plutôt
    ///   qu'une exclusion systématique, comme le `listenedAlbums` d'Android.
    ///
    /// L'exclusion se fait avant la borne, et non après comme sur Android : la
    /// rangée garde ainsi ses [limit] albums au lieu d'en perdre un.
    ///
    /// Seules les [recentPlays] dernières écoutes comptent, comme sur Android
    /// (`HISTORIQUE`) : la rangée dit ce qu'on écoute en ce moment. Sans cette
    /// borne, quelqu'un qui enchaîne un même album remonterait l'historique
    /// jusqu'à des albums écoutés il y a des mois pour remplir la rangée.
    func recentlyPlayedAlbums(
        from history: [PlayHistoryEntry],
        excluding excluded: Album.ID? = nil,
        limit: Int = 10,
    ) -> [Album] {
        var seen: Set<Album.ID> = []
        var albums: [Album] = []

        for entry in history.prefix(Self.recentPlays) {
            guard albums.count < limit else { break }
            guard let song = songsByID[entry.songID],
                  song.albumId != excluded,
                  seen.insert(song.albumId).inserted,
                  let album = album(song.albumId)
            else { continue }
            albums.append(album)
        }
        return albums
    }
}
