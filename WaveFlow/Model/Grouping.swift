import Foundation

/// Regroupements dérivés de la bibliothèque.
///
/// Albums et artistes sont calculés à partir de la liste de morceaux plutôt
/// que lus d'une seconde source : la bibliothèque complète est déjà en mémoire
/// (elle sert de file de lecture), un second index n'apporterait qu'un état de
/// plus à tenir synchronisé.
///
/// Les trois listes se rangent par le tri commun (`SharedSort.swift`), une
/// valeur absente en dernier, les égalités départagées par l'identifiant.
nonisolated extension Array where Element == Song {

    /// Les morceaux par titre : l'ordre de la bibliothèque.
    func sortedByTitle() -> [Song] {
        sorted { $0.id < $1.id }.sortedByKey { TitleKey($0.title) }
    }

    func toAlbums() -> [Album] {
        Dictionary(grouping: self, by: \.albumId)
            .sorted { $0.key < $1.key }
            // Sur le tag et non sur le titre affiché : « Album inconnu » est
            // une absence, pas un nom en A.
            .sortedByKey { $0.value[0].album?.nonBlank.map(NameKey.init) }
            .map { albumId, songs in
                let first = songs[0]
                return Album(
                    id: albumId,
                    title: first.displayAlbum,
                    // L'artiste du regroupement, pas le crédit complet de la
                    // première piste : la carte d'album afficherait sinon
                    // « NAYEON, Wonstein » selon l'ordre du scan.
                    artist: first.collectionArtist,
                    artworkURL: songs.lazy.compactMap(\.artworkURL).first,
                    trackCount: songs.count,
                    duration: songs.reduce(0) { $0 + $1.duration },
                    addedAt: songs.lazy.compactMap(\.addedAt).max(),
                )
            }
    }

    func toArtists() -> [Artist] {
        Dictionary(grouping: self, by: \.artistId)
            .sorted { $0.key < $1.key }
            .sortedByKey { $0.value[0].collectionArtist?.nonBlank.map(NameKey.init) }
            .map { artistId, songs in
                Artist(
                    id: artistId,
                    name: songs[0].displayCollectionArtist,
                    albumCount: Set(songs.map(\.albumId)).count,
                    trackCount: songs.count,
                    artworkURL: songs.lazy.compactMap(\.artworkURL).first,
                    isUnknown: songs[0].collectionArtist?.nonBlank == nil,
                )
            }
    }
}
