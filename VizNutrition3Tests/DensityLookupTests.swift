import XCTest
import CoreGraphics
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

/// Pins the no-scale consumed math: consumed_i = max(0, Vbefore − Vafter) × ρ_mean.
/// `canonicalKey` may resolve a test name to a real density-DB entry (head-noun
/// token match), so after-volume dictionaries are keyed via `vm.canonicalKey`
/// rather than raw literals — matching what `compute()` does with real scans.
@MainActor
final class ConsumedNoWeightMathTests: XCTestCase {

    private func component(_ name: String, volume: Double, density: Double?) -> FoodComponentResult {
        FoodComponentResult(
            food: FoodIdentification(
                name: name,
                normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                isGranular: false
            ),
            volumeCM3: volume,
            densityEntry: density.map {
                DensityEntry(
                    name: name,
                    density_mean: $0,
                    density_min: $0 * 0.8,
                    density_max: $0 * 1.2,
                    variance: 0.01,
                    algorithm: "voxel",
                    aliases: nil
                )
            }
        )
    }

    func testVolumeDifferenceTimesDensity() {
        let vm = ConsumedViewModel()
        let masses = vm.volumeConsumedMasses(
            before: [component("zz-test-curry", volume: 300, density: 0.8)],
            afterVolByKey: [vm.canonicalKey("zz-test-curry"): 100]
        )
        XCTAssertEqual(masses.count, 1)
        XCTAssertEqual(masses[0], 160, accuracy: 1e-9)  // (300 − 100) × 0.8
    }

    func testUnmatchedAfterKeyMeansItemFinished() {
        let vm = ConsumedViewModel()
        let masses = vm.volumeConsumedMasses(
            before: [component("zz-test-rice", volume: 200, density: 0.73)],
            afterVolByKey: [:]
        )
        XCTAssertEqual(masses[0], 200 * 0.73, accuracy: 1e-9)
    }

    func testAfterVolumeOvershootClampsToZero() {
        // After scan reading larger than before (registration noise) must not
        // produce a negative consumed mass.
        let vm = ConsumedViewModel()
        let masses = vm.volumeConsumedMasses(
            before: [component("zz-test-soup", volume: 150, density: 1.0)],
            afterVolByKey: [vm.canonicalKey("zz-test-soup"): 220]
        )
        XCTAssertEqual(masses[0], 0, accuracy: 1e-9)
    }

    func testDefaultDensityWhenNoEntry() {
        let vm = ConsumedViewModel()
        let masses = vm.volumeConsumedMasses(
            before: [component("zz-test-mystery", volume: 100, density: nil)],
            afterVolByKey: [:]
        )
        XCTAssertEqual(masses[0], 100 * 0.9, accuracy: 1e-9)
    }

    func testMultiFoodTotalIsSumOfPerFood() {
        let vm = ConsumedViewModel()
        let masses = vm.volumeConsumedMasses(
            before: [
                component("zz-test-curry", volume: 300, density: 0.8),
                component("zz-test-rice", volume: 200, density: 0.73)
            ],
            afterVolByKey: [vm.canonicalKey("zz-test-curry"): 100]   // rice finished
        )
        XCTAssertEqual(masses.reduce(0, +), 160 + 146, accuracy: 1e-9)
    }
}

/// Pins the home-screen mode metadata the two dropdown sections iterate over.
final class ScanQualityMetadataTests: XCTestCase {

    func testAllCasesCoverFourModes() {
        XCTAssertEqual(ScanQuality.allCases.count, 4)
        XCTAssertEqual(ScanQuality.allCases, [.quick, .topSide, .topOblique, .photoOnly])
    }

    func testDisplayNamesAreUnique() {
        let names = ScanQuality.allCases.map { $0.displayName }
        XCTAssertEqual(Set(names).count, names.count)
    }

    func testPhotoOnlyIsTheOnlyNoWeightMode() {
        XCTAssertEqual(ScanQuality.allCases.filter { !$0.requiresWeight }, [.photoOnly])
    }
}
