import XCTest
@testable import VizNutrition3

/// Token-overlap matching in the density DB. The old substring matcher returned
/// the *grapes* density for "grape tomato"; these tests pin head-noun weighting.
final class DensityLookupTests: XCTestCase {

    private func entry(
        _ name: String,
        mean: Double,
        aliases: [String]? = nil
    ) -> DensityEntry {
        DensityEntry(
            name: name,
            density_mean: mean,
            density_min: mean * 0.8,
            density_max: mean * 1.2,
            variance: mean * 0.08,
            algorithm: "voxel",
            aliases: aliases
        )
    }

    private lazy var service = DensityDatabaseService(testEntries: [
        entry("grapes", mean: 0.60, aliases: ["grape"]),
        entry("tomato", mean: 0.95, aliases: ["cherry tomato", "roma tomato"]),
        entry("white rice cooked", mean: 0.73, aliases: ["rice", "steamed rice"]),
        entry("chicken breast cooked", mean: 1.02, aliases: ["grilled chicken", "chicken"])
    ])

    func testExactNameMatch() {
        XCTAssertEqual(service.lookup(foodName: "white rice cooked")?.name, "white rice cooked")
    }

    func testHeadNounBeatsModifierMatch() {
        // "grape tomato" — head noun is "tomato"; the grape hit is incidental.
        XCTAssertEqual(service.lookup(foodName: "grape tomato")?.name, "tomato")
    }

    func testStateWordsExcludedFromHeadNoun() {
        // Head noun of "grilled chicken breast sliced" should skip "sliced"
        // (a state word) and land on "breast"/"chicken" tokens.
        XCTAssertEqual(service.lookup(foodName: "chicken breast grilled sliced")?.name, "chicken breast cooked")
    }

    func testAliasMatch() {
        XCTAssertEqual(service.lookup(foodName: "steamed rice")?.name, "white rice cooked")
    }

    func testNoMatchReturnsNil() {
        XCTAssertNil(service.lookup(foodName: "chocolate lava cake"))
    }

    // MARK: - FAO/INFOODS local tier

    func testFAOTierMatchesAndRequiresHeadNoun() {
        let svc = DensityDatabaseService(
            testEntries: [],
            testFAOEntries: [
                entry("Watermelon, raw", mean: 0.60),
                entry("Mustard, yellow, prepared", mean: 1.01)
            ]
        )
        XCTAssertEqual(svc.lookupFAO(foodName: "raw watermelon")?.name, "Watermelon, raw")
        // "yellow mango" shares only the modifier "yellow" with mustard — must miss.
        XCTAssertNil(svc.lookupFAO(foodName: "yellow mango"))
        // Curated list stays empty → main lookup misses too.
        XCTAssertNil(svc.lookup(foodName: "raw watermelon"))
    }

    func testFallbackEntryCategories() {
        let salad = service.fallbackEntry(for: "caesar salad")
        XCTAssertEqual(salad.density_mean, 0.25, accuracy: 1e-9)
        XCTAssertEqual(salad.algorithm, "chbs")

        let soup = service.fallbackEntry(for: "tomato soup")
        XCTAssertEqual(soup.density_mean, 1.02, accuracy: 1e-9)

        let unknown = service.fallbackEntry(for: "mystery dish")
        XCTAssertEqual(unknown.density_mean, 0.90, accuracy: 1e-9)
        // Generic fallback must carry a wide σ so the optimizer flexes it first.
        XCTAssertGreaterThanOrEqual(unknown.variance, 0.15)
    }

    func testFallbackBoundsStayInPlausibleFoodRange() {
        // Nothing the fallback produces should exceed the 1.4 g/cm³ plausibility
        // ceiling used to reject bad API densities.
        for name in ["caesar salad", "tomato soup", "grilled fish", "fried rice", "mystery dish"] {
            let e = service.fallbackEntry(for: name)
            XCTAssertLessThanOrEqual(e.density_max, 1.4, "\(name) fallback max out of range")
            XCTAssertGreaterThan(e.density_min, 0, "\(name) fallback min out of range")
        }
    }
}
