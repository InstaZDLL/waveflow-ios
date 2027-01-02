import Foundation
import Testing
@testable import WaveFlow

/// Les calculs d'un relevé sur un réseau facturé : plafond, taille de page et
/// ce qui reste (U14, Q10 à Q13).
@MainActor
struct CatalogSurveyVolumeTests {

    @Test func pageWeighsHalfOfWhatIsLeft() {
        #expect(CatalogSurveyVolume.pageSize(remaining: 1_000_000, reference: 2_000) == 250)
        #expect(CatalogSurveyVolume.pageSize(remaining: 999_999, reference: 2_000) == 249)
        #expect(CatalogSurveyVolume.pageSize(remaining: 8_000_000, reference: 400) == 500)
    }

    @Test func pageAsksForARowAtLeast() {
        #expect(CatalogSurveyVolume.pageSize(remaining: 100, reference: 5_000) == 1)
        #expect(CatalogSurveyVolume.pageSize(remaining: 5_000_000, reference: nil) == 1)
        // Une liste dont les lignes ne pèsent rien ne se divise pas.
        #expect(CatalogSurveyVolume.pageSize(remaining: 5_000_000, reference: 0) == 500)
    }

    @Test func capIsOnceAndAHalfTheVolume() {
        #expect(CatalogSurveyVolume.cap(for: 8_000_001) == 12_000_002)
        #expect(CatalogSurveyVolume.cap(for: 1_000) == 5_000_000)
        #expect(CatalogSurveyVolume.cap(for: nil) == 5_000_000)
        #expect(CatalogSurveyVolume.cap(for: .max) == .max)
    }

    @Test func pageWeighsWhatTheNetworkCarried() {
        let page = CatalogPageWeight(sizes: [100, 300], body: 500, received: 250)
        #expect(page.total == 200)
        #expect(page.heaviest == 150)
        // Rien de mesuré : la page est tenue pour non compressée, jamais pour
        // gratuite.
        #expect(CatalogPageWeight(sizes: [100, 300], body: 500, received: 0).total == 400)
    }

    /// La référence ne fait que monter, liste par liste ; l'échantillon garde la
    /// moyenne.
    @Test func referenceOnlyRises() {
        var weights = CatalogListWeights()
        #expect(weights.reference(of: .songs) == nil)
        #expect(weights.average(of: .songs) == nil)

        weights.sample(page(100, 300), of: .songs)
        weights.observe(page(50), of: .songs)
        #expect(weights.reference(of: .songs) == 300)
        weights.observe(page(900), of: .songs)
        #expect(weights.reference(of: .songs) == 900)
        #expect(weights.average(of: .songs) == 200)

        // Sans échantillon, les pages reçues font la moyenne.
        weights.observe(page(10), of: .albums)
        weights.observe(page(20, 30), of: .albums)
        #expect(weights.average(of: .albums) == 20)
        #expect(weights.reference(of: .artists) == nil)
    }

    @Test func emptyListWeighsNothing() {
        var weights = CatalogListWeights()
        weights.sample(page(), of: .songs)
        #expect(weights.average(of: .songs) == 0)
        #expect(weights.reference(of: .songs) == nil)
    }

    @Test func volumeCountsTheListsThatRemain() {
        var weights = CatalogListWeights()
        weights.sample(page(400), of: .songs)
        weights.sample(page(100), of: .albums)

        #expect(CatalogSurveyVolume.volume(of: [.songs: 10, .albums: 3, .artists: 0], weights: weights) == 4_300)
        // Une liste qui reste, sans poids ou sans nombre.
        #expect(CatalogSurveyVolume.volume(of: [.songs: 10, .artists: 1], weights: weights) == nil)
        #expect(CatalogSurveyVolume.volume(of: [.songs: nil], weights: weights) == nil)
        // Ce qu'un serveur peut annoncer n'arrête pas l'app.
        #expect(CatalogSurveyVolume.volume(of: [.songs: .max], weights: weights) == .max)
    }

    @Test func absurdSongCountsAreUnknown() {
        let libraries = ["a", "b"].map { CopiedLibrary(account: "x", id: $0, name: $0) }
        let request = CatalogSurveyRequest(for: libraries, measures: CatalogMeasures(songs: ["a": .max, "b": 1]))
        #expect(request.songs == nil)
        #expect(request.volume == nil)
    }

    @Test func budgetNeverGoesBelowZero() {
        let transfer = CatalogTransfer(budget: 100)
        transfer.add(60)
        #expect(transfer.remaining == 40)
        transfer.add(60)
        #expect(transfer.remaining == 0)
        #expect(CatalogTransfer().remaining == nil)
    }

    private func page(_ sizes: Int...) -> CatalogPageWeight {
        CatalogPageWeight(sizes: sizes, body: 1, received: 1)
    }
}
