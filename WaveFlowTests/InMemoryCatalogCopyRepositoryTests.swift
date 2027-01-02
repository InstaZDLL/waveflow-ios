import Foundation
import Testing
@testable import WaveFlow

/// La base en mémoire de la copie du catalogue, qui sert à toute la suite de la
/// relève : elle tient le même contrat que la vraie.
struct InMemoryCatalogCopyRepositoryTests {

    @Test(arguments: CatalogCopyContract.allCases)
    func keepsTheContract(_ clause: CatalogCopyContract) throws {
        try clause.check(InMemoryCatalogCopyRepository())
    }

    /// Ce qu'un test pose pour dire « l'appareil refuse » vaut pour tout.
    @Test func refusesEverythingWhenTheDeviceDoes() {
        let repository = InMemoryCatalogCopyRepository()
        repository.failure = CocoaError(.fileWriteOutOfSpace)

        #expect(throws: CocoaError.self) { try repository.libraries(of: "a") }
        #expect(throws: CocoaError.self) { try repository.align([], lease: repository.lease(for: "a")) }
        #expect(throws: CocoaError.self) { try repository.erase("a") }
    }
}
