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

/// Pins the serving-anchor overlays on the two mass paths: the weighted split
/// (`attribute`) and the no-scale fused masses (`anchoredConsumedMasses`).
/// Nil anchor vectors must take the legacy path EXACTLY — a weighted plate
/// with no branded/label item is byte-identical to the previous build.
@MainActor
final class ServingAnchorAttributionTests: XCTestCase {

    private func component(_ name: String, volume: Double, density: Double?) -> FoodComponentResult {
        FoodComponentResult(
            food: FoodIdentification(
                name: name,
                normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                isGranular: false
            ),
            volumeCM3: volume,
            densityEntry: density.map {
                DensityEntry(name: name, density_mean: $0, density_min: $0 * 0.8, density_max: $0 * 1.2,
                             variance: 0.01, algorithm: "voxel", aliases: nil)
            }
        )
    }

    private let vm = ConsumedViewModel()
    private lazy var cookies = component("zz-test-cookies", volume: 100, density: 0.9)   // 90 g by volume
    private lazy var apple = component("zz-test-apple", volume: 100, density: 0.9)       // 90 g by volume
    private lazy var rice = component("zz-test-rice", volume: 100, density: 0.9)         // 90 g by volume
    /// Leftovers: 40 cm³ of cookies (54 g eaten by volume), 50 cm³ of apple (45 g).
    private lazy var leftovers = [vm.canonicalKey("zz-test-cookies"): 40.0, vm.canonicalKey("zz-test-apple"): 50.0]

    func testProportionalSplitUsesAnchoredServedWeight() {
        // Fused weights say 50/50; the label says 34 g of cookies were served.
        let r = vm.attribute(before: [cookies, apple], afterVolByKey: [:], consumedMass: 100, hybrid: false,
                             fusedWeights: [60, 60], anchoredServed: [34, nil], anchoredEaten: [nil, nil])
        XCTAssertFalse(r.hybrid)
        XCTAssertEqual(r.consumedMasses[0], 100 * 34 / 94, accuracy: 1e-9)
        XCTAssertEqual(r.consumedMasses[1], 100 * 60 / 94, accuracy: 1e-9)
        XCTAssertEqual(r.consumedMasses.reduce(0, +), 100, accuracy: 1e-9, "the scale total is still honoured")
    }

    func testProportionalSplitAnchorsWithoutFusedWeights() {
        // No LLM estimate: the anchor overlays the volume × density weights.
        let r = vm.attribute(before: [cookies, apple], afterVolByKey: [:], consumedMass: 100, hybrid: false,
                             fusedWeights: nil, anchoredServed: [34, nil], anchoredEaten: nil)
        XCTAssertEqual(r.consumedMasses[0], 100 * 34 / 124, accuracy: 1e-9)
        XCTAssertEqual(r.consumedMasses[1], 100 * 90 / 124, accuracy: 1e-9)
        // Degenerate fused weights fall back to volumes, then the overlay applies.
        let zero = vm.attribute(before: [cookies, apple], afterVolByKey: [:], consumedMass: 100, hybrid: false,
                                fusedWeights: [0, 0], anchoredServed: [34, nil], anchoredEaten: nil)
        XCTAssertEqual(zero.consumedMasses[0], 100 * 34 / 124, accuracy: 1e-9)
    }

    func testHybridSplitUsesPiecesEatenWhenCounted() {
        // Two cookies eaten (22.67 g by the label) replace the 54 g volume difference.
        let r = vm.attribute(before: [cookies, apple], afterVolByKey: leftovers, consumedMass: 100, hybrid: true,
                             anchoredServed: [34, nil], anchoredEaten: [22.67, nil])
        XCTAssertTrue(r.hybrid)
        XCTAssertEqual(r.consumedMasses[0], 100 * 22.67 / (22.67 + 45), accuracy: 1e-9)
        XCTAssertEqual(r.consumedMasses[1], 100 * 45 / (22.67 + 45), accuracy: 1e-9)
    }

    func testHybridSplitKeepsVolumeDiffWhenAfterUncounted() {
        // Served anchored but the after count failed: the leftovers path
        // keeps its own before − after volume weight for that item.
        let r = vm.attribute(before: [cookies, apple], afterVolByKey: leftovers, consumedMass: 100, hybrid: true,
                             anchoredServed: [34, nil], anchoredEaten: [nil, nil])
        XCTAssertTrue(r.hybrid)
        XCTAssertEqual(r.consumedMasses[0], 100 * 54 / 99, accuracy: 1e-9)
        XCTAssertEqual(r.consumedMasses[1], 100 * 45 / 99, accuracy: 1e-9)
        // Zero pieces eaten is a real answer, not a fallback.
        let none = vm.attribute(before: [cookies, apple], afterVolByKey: leftovers, consumedMass: 100, hybrid: true,
                                anchoredServed: [34, nil], anchoredEaten: [0, nil])
        XCTAssertEqual(none.consumedMasses[0], 0, accuracy: 1e-9)
        XCTAssertEqual(none.consumedMasses[1], 100, accuracy: 1e-9)
    }

    func testLegacyAttributeIsByteIdenticalWithoutAnchors() {
        let allLeft = [vm.canonicalKey("zz-test-cookies"): 200.0, vm.canonicalKey("zz-test-apple"): 200.0]
        let cases: [(after: [String: Double], hybrid: Bool, fused: [Double]?, total: Double)] = [
            ([:], false, nil, 158),
            ([:], false, [75, 25], 158),
            ([:], false, [0, 0], 42),
            (leftovers, true, nil, 158),
            (leftovers, true, [75, 25], 300),
            (leftovers, false, [75, 25], 300),
            ([:], true, nil, 100),            // hybrid asked for, nothing left → hybrid weights are the full volumes × ρ
            (allLeft, true, [75, 25], 100),   // every weight zero → proportional fallback on the fused weights
        ]
        for (i, c) in cases.enumerated() {
            let legacy = vm.attribute(before: [cookies, apple], afterVolByKey: c.after, consumedMass: c.total,
                                      hybrid: c.hybrid, fusedWeights: c.fused)
            let nilVectors = vm.attribute(before: [cookies, apple], afterVolByKey: c.after, consumedMass: c.total,
                                          hybrid: c.hybrid, fusedWeights: c.fused,
                                          anchoredServed: nil, anchoredEaten: nil)
            let nilSlots = vm.attribute(before: [cookies, apple], afterVolByKey: c.after, consumedMass: c.total,
                                        hybrid: c.hybrid, fusedWeights: c.fused,
                                        anchoredServed: [nil, nil], anchoredEaten: [nil, nil])
            XCTAssertEqual(legacy.consumedMasses, nilVectors.consumedMasses, "case \(i): nil vectors")
            XCTAssertEqual(legacy.consumedMasses, nilSlots.consumedMasses, "case \(i): nil slots")
            XCTAssertEqual(legacy.hybrid, nilVectors.hybrid, "case \(i)")
            XCTAssertEqual(legacy.hybrid, nilSlots.hybrid, "case \(i)")
            XCTAssertEqual(legacy.consumedMasses.reduce(0, +), c.total, accuracy: 1e-9, "case \(i): total honoured")
        }
    }

    func testMixedPlateMovesUnanchoredOnlyThroughDenominator() {
        // Legacy proportional weights are 90/90/90. Anchoring the cookies at
        // 34 g must leave the two unanchored items in their 1:1 ratio, moving
        // both only through the shared denominator (the scale total is fixed).
        let legacy = vm.attribute(before: [cookies, apple, rice], afterVolByKey: [:], consumedMass: 158, hybrid: false)
        let anchored = vm.attribute(before: [cookies, apple, rice], afterVolByKey: [:], consumedMass: 158, hybrid: false,
                                    anchoredServed: [34, nil, nil], anchoredEaten: nil)
        XCTAssertEqual(legacy.consumedMasses[1], 158.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(anchored.consumedMasses[0], 158 * 34 / 214, accuracy: 1e-9)
        XCTAssertEqual(anchored.consumedMasses[1], 158 * 90 / 214, accuracy: 1e-9)
        XCTAssertEqual(anchored.consumedMasses[2], anchored.consumedMasses[1], accuracy: 1e-9)
        XCTAssertEqual(anchored.consumedMasses[1] / legacy.consumedMasses[1], 270.0 / 214, accuracy: 1e-9,
                       "unanchored items scale by the denominator ratio only")
        XCTAssertEqual(anchored.consumedMasses.reduce(0, +), 158, accuracy: 1e-9, "scale total untouched")
    }

    func testNoScaleOverlayLeavesUnanchoredItemsUntouched() {
        let r = vm.anchoredConsumedMasses(fusedServed: [80, 120, 50], fusedConsumed: [60, 100, 50],
                                          anchoredServed: [34, nil, nil], anchoredEaten: [22.67, nil, nil])
        XCTAssertEqual(r.served, [34, 120, 50])
        XCTAssertEqual(r.consumed, [22.67, 100, 50], "no shared total on a no-scale plate: the others do not move at all")
        // All-nil anchors: exact passthrough.
        let p = vm.anchoredConsumedMasses(fusedServed: [80, 120], fusedConsumed: [60, 100],
                                          anchoredServed: [nil, nil], anchoredEaten: [nil, nil])
        XCTAssertEqual(p.served, [80, 120])
        XCTAssertEqual(p.consumed, [60, 100])
        // Short anchor vectors never index out of range.
        let short = vm.anchoredConsumedMasses(fusedServed: [80, 120], fusedConsumed: [60, 100],
                                              anchoredServed: [34], anchoredEaten: [])
        XCTAssertEqual(short.served, [34, 120])
        XCTAssertEqual(short.consumed[0], 34 * 0.75, accuracy: 1e-9)
        XCTAssertEqual(short.consumed[1], 100)
    }

    func testNoScaleOverlayUsesFusedFractionAndGuardsZero() {
        // Served anchored, leftovers present but uncounted → served × the fused eaten fraction.
        let r = vm.anchoredConsumedMasses(fusedServed: [80], fusedConsumed: [60], anchoredServed: [34], anchoredEaten: [nil])
        XCTAssertEqual(r.served[0], 34)
        XCTAssertEqual(r.consumed[0], 34 * 0.75, accuracy: 1e-9)
        // Fraction clamps: consumed above served → 1, negative → 0.
        XCTAssertEqual(vm.anchoredConsumedMasses(fusedServed: [50], fusedConsumed: [70], anchoredServed: [34], anchoredEaten: [nil]).consumed[0], 34)
        XCTAssertEqual(vm.anchoredConsumedMasses(fusedServed: [50], fusedConsumed: [-5], anchoredServed: [34], anchoredEaten: [nil]).consumed[0], 0)
        // Zero or non-finite fused served → fraction 1, never NaN.
        let zero = vm.anchoredConsumedMasses(fusedServed: [0], fusedConsumed: [0], anchoredServed: [34], anchoredEaten: [nil])
        XCTAssertEqual(zero.consumed[0], 34)
        let nan = vm.anchoredConsumedMasses(fusedServed: [.nan], fusedConsumed: [.nan], anchoredServed: [34], anchoredEaten: [nil])
        XCTAssertEqual(nan.consumed[0], 34)
        XCTAssertFalse(nan.consumed[0].isNaN)
        let inf = vm.anchoredConsumedMasses(fusedServed: [.infinity], fusedConsumed: [10], anchoredServed: [34], anchoredEaten: [nil])
        XCTAssertEqual(inf.consumed[0], 0, "10 / ∞ = 0 eaten fraction")
    }

    func testAnchoringGateIsFalseWithoutBrandedItems() {
        let egg = FoodIdentification(name: "zz-test-egg",
                                     normalizedBoundingBox: CGRect(x: 0, y: 0, width: 0.5, height: 0.5), isGranular: false)
        let yogurt = FoodIdentification(name: "zz-test-yogurt",
                                        normalizedBoundingBox: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), isGranular: false)
        let usda = NutritionPer100g(foodName: "yogurt", calories: 59, protein: 10, carbohydrates: 3.6, fat: 0.7, fiber: 0,
                                    fdcId: 170903, matchedDescription: "Yogurt, Greek, plain, nonfat")
        let label = NutritionPer100g(foodName: "x", calories: 480, protein: 5, carbohydrates: 70, fat: 20, fiber: 2,
                                     matchedDescription: "Chocolate Sandwich Cookies", source: .nutritionLabel, sourceDetail: "Oreo")
        let losingScan = LabelScanOutcome(nutrition: label, warnings: [], productName: "Chocolate Sandwich Cookies",
                                          barcodeProduct: nil, servingSize: ServingSize(grams: 34, householdText: "3 cookies"))
        // A plain food plus a generic USDA suggestion that beat a carried scan: nothing anchors.
        vm.confirmBeforeFoods([
            ConfirmedFood(food: egg, resolution: FoodResolution(chosenName: egg.name)),
            ConfirmedFood(food: yogurt, resolution: FoodResolution(chosenName: yogurt.name, override: usda,
                                                                   labelScan: losingScan, overrideSource: .suggestion)),
        ])
        let resolutions = [egg, yogurt].map { vm.resolutions[vm.canonicalKey($0.name)] }
        XCTAssertNotNil(resolutions[1]?.labelScan, "the losing scan is carried…")
        XCTAssertFalse(ServingAnchoredMass.gate(resolutions), "…but never flips the gate")
        XCTAssertFalse(ServingAnchoredMass.gate([nil, nil]))

        // A Branded row whose serving is not metric (oz) has nothing to anchor with either.
        let ounces = BrandedFood(fdcId: 1, description: "X", brandOwner: nil, brandName: nil, gtinUpc: nil,
                                 servingSize: 1, servingSizeUnit: "oz", householdServingFullText: "1 bar",
                                 nutrition: NutritionPer100g(foodName: "x", calories: 1, protein: 0, carbohydrates: 0, fat: 0, fiber: 0))
        XCTAssertFalse(ServingAnchoredMass.gate([FoodResolution(chosenName: "bar", override: ounces.nutrition,
                                                                brandRow: ounces, overrideSource: .brandRow)]))

        // The same plate with the scan winning on the yogurt opens the gate.
        vm.confirmBeforeFoods([
            ConfirmedFood(food: egg, resolution: FoodResolution(chosenName: egg.name)),
            ConfirmedFood(food: yogurt, resolution: FoodResolution(chosenName: yogurt.name, override: label,
                                                                   labelScan: losingScan, overrideSource: .scan)),
        ])
        XCTAssertTrue(ServingAnchoredMass.gate([egg, yogurt].map { vm.resolutions[vm.canonicalKey($0.name)] }))
    }

    func testDensitySwapNeverMovesUnanchoredFusedMasses() {
        // Every prior 0.9. The label says the first item is "1 cup (30g)" →
        // ρ 0.127: its llm/ρ balloons, its delta collapses, and a plate-wide
        // fusion would drop the shared base-plane bias from 11.1 cm³ to 0 —
        // lifting BOTH unanchored items (80 → 89.1 g, 124.6 → 133.7 g).
        func input(_ v: Double, _ rho: Double, _ llm: Double) -> PhotoOnlyFusion.ItemInput {
            PhotoOnlyFusion.ItemInput(volumeCM3: v, densityMean: rho, volumeMeasured: true, llmGrams: llm, densityMax: rho * 1.15)
        }
        let legacy = [input(200, 0.9, 30), input(100, 0.9, 80), input(150, 0.9, 120)]
        let swapped = [input(200, 0.127, 30), legacy[1], legacy[2]]
        let legacyFused = PhotoOnlyFusion.fuse(items: legacy)
        let naive = PhotoOnlyFusion.fuse(items: swapped)
        XCTAssertEqual(legacyFused[1].massGrams, 80.0, accuracy: 0.01, "bias 11.1 cm³: V' 88.9 × 0.9 = 80 g, LLM 80 g")
        XCTAssertEqual(legacyFused[2].massGrams, 124.57, accuracy: 0.01)
        XCTAssertEqual(naive[1].massGrams, 89.11, accuracy: 0.01, "the coupling this guards against is real…")
        XCTAssertEqual(naive[2].massGrams, 133.67, accuracy: 0.01, "…on every unanchored item")

        let isolated = ConsumedViewModel.fuseIsolatingDensitySwaps(items: swapped, legacyItems: legacy)
        XCTAssertEqual(isolated.count, 3)
        for i in 1...2 {
            XCTAssertEqual(isolated[i].massGrams, legacyFused[i].massGrams, "unanchored item \(i) is byte-identical to the unanchored plate")
            XCTAssertEqual(isolated[i].lowConfidence, legacyFused[i].lowConfidence)
            XCTAssertEqual(isolated[i].usedLLM, legacyFused[i].usedLLM)
            XCTAssertEqual(isolated[i].debug, legacyFused[i].debug)
        }
        XCTAssertEqual(isolated[0].massGrams, naive[0].massGrams, "the swapped item is fused at its own density")
        XCTAssertEqual(isolated[0].massGrams, 28.86, accuracy: 0.01)
        XCTAssertEqual(isolated[0].debug, naive[0].debug)

        // Nil legacy — no anchoring — is the single pre-anchor call, exactly.
        let single = ConsumedViewModel.fuseIsolatingDensitySwaps(items: legacy, legacyItems: nil)
        // Identical priors both ways: nothing swapped, the plain fuse.
        let same = ConsumedViewModel.fuseIsolatingDensitySwaps(items: legacy, legacyItems: legacy)
        for i in 0..<3 {
            XCTAssertEqual(single[i].massGrams, legacyFused[i].massGrams)
            XCTAssertEqual(single[i].debug, legacyFused[i].debug)
            XCTAssertEqual(same[i].massGrams, legacyFused[i].massGrams)
            XCTAssertEqual(same[i].debug, legacyFused[i].debug)
        }
        // A length mismatch cannot be aligned: the swapped plate stands alone.
        let mismatch = ConsumedViewModel.fuseIsolatingDensitySwaps(items: swapped, legacyItems: Array(legacy.prefix(2)))
        XCTAssertEqual(mismatch[1].massGrams, naive[1].massGrams)
    }

    func testAfterPieceCountsPoisonPartiallyCountedKeys() {
        let counts = ConsumedViewModel.pieceCountsByKey(keys: ["cookies", "cookies", "bagel", "muffin", "apple"],
                                                        counts: [2, 1, nil, 3, nil])
        XCTAssertEqual(counts["cookies"], 3, "two counted segments of one food sum")
        XCTAssertNil(counts["bagel"], "an uncounted segment poisons its key")
        XCTAssertEqual(counts["muffin"], 3)
        XCTAssertNil(counts["apple"])
        XCTAssertEqual(counts.count, 2)
        let partial = ConsumedViewModel.pieceCountsByKey(keys: ["cookies", "cookies"], counts: [2, nil])
        XCTAssertNil(partial["cookies"], "a half-counted key is reported as uncounted, never as its partial sum")
        XCTAssertEqual(ConsumedViewModel.pieceCountsByKey(keys: ["x"], counts: [0])["x"], 0, "zero is a real count")
        XCTAssertTrue(ConsumedViewModel.pieceCountsByKey(keys: [], counts: []).isEmpty)
    }

    func testAfterScanShowsIsTheExactNegationOfTheLegacyFinishedTest() {
        let after: [String: Double] = ["a": 5, "b": 0, "c": -1, "d": .nan, "e": .infinity]
        for key in ["a", "b", "c", "d", "e", "missing"] {
            let legacyFinished = (after[key] ?? 0) <= 0
            XCTAssertEqual(ConsumedViewModel.afterScanShows(key, in: after), !legacyFinished, key)
        }
        XCTAssertTrue(ConsumedViewModel.afterScanShows("a", in: after))
        XCTAssertFalse(ConsumedViewModel.afterScanShows("b", in: after))
        XCTAssertFalse(ConsumedViewModel.afterScanShows("c", in: after))
        XCTAssertTrue(ConsumedViewModel.afterScanShows("d", in: after), "NaN reads as present — not finished — exactly as before")
        XCTAssertTrue(ConsumedViewModel.afterScanShows("e", in: after))
        XCTAssertFalse(ConsumedViewModel.afterScanShows("missing", in: after))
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
