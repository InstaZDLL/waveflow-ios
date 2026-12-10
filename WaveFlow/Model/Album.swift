import Foundation

/// Un album, tel que déduit des morceaux de la bibliothèque.
nonisolated struct Album: Identifiable, Hashable, Sendable {

    let id: String

    let title: String

    /// Artiste principal — celui du premier morceau ; les compilations
    /// afficheront donc l'artiste de leur première piste.
    let artist: String?

    let artworkURL: URL?

    /// Nombre de morceaux présents sur l'appareil, pas le nombre de pistes de
    /// l'album original.
    let trackCount: Int

    let duration: TimeInterval

    /// La plus récente des dates d'ajout de ses morceaux, `nil` si aucun
    /// n'est daté.
    ///
    /// La plus récente et non la plus ancienne, comme sur Android : un
    /// « ajout récent », c'est ce que l'utilisateur vient de mettre dans
    /// l'application. Un album importé d'un coup a de toute façon des dates
    /// voisines ; un vieil album qu'on complète remonte, ce qui est encore ce
    /// qu'on attend des derniers arrivés.
    let addedAt: Date?

    var displayArtist: String { artist.orUnknownArtist }
}
