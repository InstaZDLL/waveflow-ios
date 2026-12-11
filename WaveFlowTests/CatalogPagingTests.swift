import Foundation
import Testing
@testable import WaveFlow

/// La règle de pagination du catalogue distant : une page en vol, la fin sur
/// une page courte, les réponses périmées ignorées, l'échec qui ne perd rien.
struct CatalogPagingTests {

    private struct Item: Identifiable, Hashable {
        let id: Int
    }

    private func items(_ range: Range<Int>) -> [Item] { range.map(Item.init) }

    /// `#require` ne sait pas appeler une méthode `mutating` : la demande est
    /// tirée d'abord, exigée ensuite.
    private func next(
        _ paging: inout CatalogPaging<Item>,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) throws -> CatalogPageRequest {
        let request = paging.nextPage()
        return try #require(request, sourceLocation: sourceLocation)
    }

    @Test func asksForTheFirstPageFromTheStart() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)

        let request = try next(&paging)

        #expect(request.offset == 0)
        #expect(request.limit == 3)
        #expect(paging.isLoading)
    }

    @Test func defaultsToPagesOfFifty() {
        #expect(CatalogPaging<Item>().pageSize == 50)
    }

    /// Le défilement redemande sans attendre : une seconde page au même offset
    /// afficherait la même page deux fois.
    @Test func asksForOnePageAtATime() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)

        _ = try next(&paging)

        let again = paging.nextPage()
        #expect(again == nil)
    }

    @Test func appendsPagesAndContinuesAfterThem() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)

        paging.receive(items(0..<3), for: try next(&paging))
        let second = try next(&paging)

        #expect(second.offset == 3)
        #expect(paging.items == items(0..<3))
        #expect(paging.endReached == false)
    }

    /// Le serveur ne dit pas combien il en reste : une page plus courte que
    /// demandée est le seul signal de fin.
    @Test func endsOnAShortPage() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)

        paging.receive(items(0..<3), for: try next(&paging))
        paging.receive(items(3..<5), for: try next(&paging))

        #expect(paging.endReached)
        #expect(paging.items == items(0..<5))
        #expect(paging.isLoading == false)
        let again = paging.nextPage()
        #expect(again == nil)
    }

    /// Une page pleine ne dit rien de la suite : il faut encore demander, et
    /// c'est la page vide qui suit qui termine.
    @Test func endsOnAnEmptyPageAfterAFullOne() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)

        paging.receive(items(0..<3), for: try next(&paging))
        paging.receive([], for: try next(&paging))

        #expect(paging.endReached)
        #expect(paging.items.count == 3)
    }

    @Test func tellsAnEmptyCatalogApartFromOneNotLoadedYet() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        #expect(paging.isEmptyCatalog == false)

        paging.receive([], for: try next(&paging))

        #expect(paging.isEmptyCatalog)
    }

    /// Un rechargement ou un autre compte : la réponse à une demande d'avant
    /// n'appartient plus à cette liste — elle pourrait être celle d'un autre
    /// compte.
    @Test func ignoresAPageAnsweringABygoneRequest() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        let before = try next(&paging)

        paging.reset()

        let accepted = paging.receive(items(0..<3), for: before)
        #expect(accepted == false)
        #expect(paging.items.isEmpty)
        #expect(paging.isLoading == false)
    }

    /// Le cas qui demande plus qu'un drapeau : après la remise à zéro, une
    /// nouvelle demande au même offset est en vol, et l'ancienne réponse ne
    /// doit pas passer pour elle.
    @Test func ignoresABygonePageEvenWhenANewOneIsInFlightAtTheSameOffset() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        let before = try next(&paging)
        paging.reset()
        let after = try next(&paging)

        #expect(before.offset == after.offset)
        let stale = paging.receive(items(10..<13), for: before)
        #expect(stale == false)
        #expect(paging.items.isEmpty)
        #expect(paging.isLoading)

        let acceptedNow = paging.receive(items(0..<3), for: after)
        #expect(acceptedNow)
        #expect(paging.items == items(0..<3))
    }

    @Test func ignoresAFailureAnsweringABygoneRequest() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        let before = try next(&paging)
        paging.reset()

        let noted = paging.fail(ServerError.unavailable, for: before)
        #expect(noted == false)
        #expect(paging.failure == nil)
    }

    /// Les pages déjà lues restent, et la page manquante se redemande au même
    /// offset.
    @Test func keepsWhatIsLoadedOnFailureAndRetriesTheSamePage() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        paging.receive(items(0..<3), for: try next(&paging))

        paging.fail(ServerError.unavailable, for: try next(&paging))

        #expect(paging.items == items(0..<3))
        #expect(paging.failure as? ServerError == .unavailable)
        #expect(paging.isLoading == false)
        #expect(paging.endReached == false)

        let retry = try next(&paging)
        #expect(retry.offset == 3)
        #expect(paging.failure == nil)
    }

    /// L'écran qui part annule sa page : rien à montrer, le serveur n'a rien
    /// refusé.
    @Test func doesNotReportACancellationAsAFailure() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)

        paging.fail(CancellationError(), for: try next(&paging))

        #expect(paging.failure == nil)
        #expect(paging.isLoading == false)
        let restart = paging.nextPage()
        #expect(restart?.offset == 0)
    }

    @Test func startsOverOnReset() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        paging.receive(items(0..<2), for: try next(&paging))
        #expect(paging.endReached)

        paging.reset()

        #expect(paging.items.isEmpty)
        #expect(paging.endReached == false)
        let restart = paging.nextPage()
        #expect(restart?.offset == 0)
    }

    /// Un album ajouté sur le serveur pendant le défilement décale tout d'un
    /// cran : la page suivante rend un élément déjà reçu. Une liste SwiftUI ne
    /// supporte pas deux fois le même identifiant — mais l'offset, lui, suit
    /// le serveur.
    @Test func dropsAnItemAlreadyReceivedButCountsItInTheOffset() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        paging.receive(items(0..<3), for: try next(&paging))

        paging.receive([Item(id: 2), Item(id: 3), Item(id: 4)], for: try next(&paging))

        #expect(paging.items == items(0..<5))
        #expect(paging.endReached == false)
        #expect(try next(&paging).offset == 6)
    }

    @Test func ignoresASecondAnswerToTheSameRequest() throws {
        var paging = CatalogPaging<Item>(pageSize: 3)
        let request = try next(&paging)

        paging.receive(items(0..<3), for: request)

        let accepted = paging.receive(items(3..<6), for: request)
        #expect(accepted == false)
        #expect(paging.items == items(0..<3))
    }
}
