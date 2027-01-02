import Foundation

/// Le droit d'écrire sous un compte, pris avant la première requête d'une
/// relève : un effacement du compte le périme, et ce qu'elle a lu avant lui
/// est jeté (D6 de `donnees-personnelles.md`).
nonisolated struct CatalogCopyLease: Equatable, Sendable {
    /// [CatalogAccount.storageKey].
    let account: String
    let epoch: Int
}

/// Le compte a été effacé depuis que le droit d'écrire a été pris.
nonisolated struct CatalogCopyErased: Error {}

/// La copie du catalogue sur l'appareil.
///
/// Chaque écriture est une transaction : une page et sa progression, une page
/// du flux et son curseur, une publication entière. Leur ordre est l'affaire
/// de `CatalogCopyRound`.
///
/// Synchrone et sûre depuis tout fil, au contraire de `PersonalDataRepository`
/// qui vit sur le main actor : une bibliothèque de 20 000 titres s'y écrit et
/// s'y publie, ce que le fil principal n'a pas à attendre. L'époque d'un
/// compte vit donc ici, sous le même verrou que ses lignes : la vérifier et
/// écrire se font d'un bloc.
nonisolated protocol CatalogCopyRepository: AnyObject, Sendable {

    /// Le droit d'écrire sous `account`, jusqu'à son prochain effacement.
    func lease(for account: String) -> CatalogCopyLease

    /// Les bibliothèques connues de `account`, par identifiant.
    func libraries(of account: String) throws -> [CopiedLibrary]

    /// Aligne les bibliothèques du compte sur `present` : une nouvelle entre
    /// sans copie, une disparue sort avec la sienne.
    func align(_ present: [RemoteLibrary], lease: CatalogCopyLease) throws

    /// Commence un relevé de `library` depuis la première ligne, sur `head`. Ce
    /// qu'un relevé d'avant avait écrit sans aboutir s'en va.
    func beginSurvey(of library: CopiedLibrary, head: Int64, lease: CatalogCopyLease) throws -> CopiedLibrary

    /// Abandonne le relevé en cours ; la copie, s'il y en a une, reste.
    func abandonSurvey(of library: CopiedLibrary, lease: CatalogCopyLease) throws

    /// Écrit une page du relevé en cours et la progression que porte
    /// `library` (U15).
    func writePage(_ records: CatalogRecords, advancing library: CopiedLibrary, lease: CatalogCopyLease) throws

    /// Montre le relevé en cours à la place de la copie d'avant, qui s'en va
    /// (C5), ses absents décrochés et ses orphelins retirés (C4).
    func publish(_ library: CopiedLibrary, lease: CatalogCopyLease) throws

    /// La copie reste, et attend un relevé complet (C6).
    func markStale(_ library: CopiedLibrary, lease: CatalogCopyLease) throws

    /// Une page du flux et son curseur, que porte `library`.
    ///
    /// - Parameter isLast: vrai à la dernière page : les albums sans titre et
    ///   les artistes que rien ne cite sortent alors (C4). Avant, une page
    ///   suivante peut encore leur rendre un titre.
    func apply(
        _ records: CatalogRecords,
        removing removed: CatalogRecordIDs,
        advancing library: CopiedLibrary,
        isLast: Bool,
        lease: CatalogCopyLease,
    ) throws

    /// Ceux des albums et des artistes de `ids` que la copie de `library`
    /// n'a pas.
    func missing(_ ids: CatalogRecordIDs, in library: CopiedLibrary) throws -> CatalogRecordIDs

    /// Toute la copie montrée de `account` ; rien d'un relevé en cours (U13).
    func copy(of account: String) throws -> CatalogCopy

    /// Efface tout ce que `account` a ici, et lui seul (D8 bis). Les droits
    /// d'écrire pris avant sont périmés, même si l'effacement échoue.
    func erase(_ account: String) throws
}
