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

/// Pins label-serving grams on the two mass paths: the weighted split
/// (`weightedSplit`, which holds a counted label item FIXED and shares the
/// rest of the scale total among the other foods) and the no-scale fused
/// masses (`anchoredConsumedMasses`). A weighted plate with no label pin must
/// take the standard split EXACTLY — byte-identical to the previous build.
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

    /// Countable label pin: `pieces` × 34/3 g (a "3 cookies (34g)" serving).
    private func cookiePin(_ pieces: Double, _ source: PieceSource = .counted) -> RowPin {
        .label(LabelPin(perPieceGrams: 34.0 / 3, unit: "cookies", piecesEaten: pieces, source: source))
    }

    private func inputs(_ before: [FoodComponentResult], after: [String: Double] = [:], total: Double,
                        fused: [Double]? = nil, state: WeightedAfterState = .scanned) -> WeightedSplitInputs {
        WeightedSplitInputs(total: total, before: before, afterVolByKey: after, fusedWeights: fused, afterState: state)
    }

    func testMixedPlateFixesTheLabelRowAndSplitsTheRestByFusedWeights() {
        // The label says 3 cookies (34 g) were eaten: they get exactly 34 g,
        // and the two other foods share the remaining 66 g by their fused
        // weights 60 : 30 — their own ratio, not diluted by the cookies'.
        let r = vm.weightedSplit(inputs([cookies, apple, rice], total: 100, fused: [60, 60, 30]),
                                 rows: [WeightedRowInput(pin: cookiePin(3)), WeightedRowInput(), WeightedRowInput()])
        XCTAssertFalse(r.hybrid)
        XCTAssertEqual(r.consumed[0], 34, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[1], 44, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[2], 22, accuracy: 1e-9)
        XCTAssertEqual(r.rowBranch, [.labelFixed, .fusedProportional, .fusedProportional])
        XCTAssertEqual(r.plateBranch, .fusedProportional)
        XCTAssertEqual(r.consumed.reduce(0, +), 100, accuracy: 1e-9, "the scale total is still honoured")
        XCTAssertEqual(r.warnings, [nil, nil, nil])
    }

    func testMixedPlateWithoutFusedWeightsSplitsTheRestByVolume() {
        // No usable fusion — nil, all-zero, or the wrong length — the free
        // rows fall back to volume × density (90 : 90).
        for fused in [nil, [0, 0, 0], [60]] as [[Double]?] {
            let r = vm.weightedSplit(inputs([cookies, apple, rice], total: 100, fused: fused),
                                     rows: [WeightedRowInput(pin: cookiePin(3))])
            XCTAssertEqual(r.consumed[0], 34, accuracy: 1e-9, "\(String(describing: fused))")
            XCTAssertEqual(r.consumed[1], 33, accuracy: 1e-9, "\(String(describing: fused))")
            XCTAssertEqual(r.consumed[2], 33, accuracy: 1e-9, "\(String(describing: fused))")
            XCTAssertEqual(r.rowBranch, [.labelFixed, .volumeProportional, .volumeProportional])
        }
    }

    func testHybridRemainderUsesTheFreeRowsVolumeDifference() {
        // Two cookies eaten by the counts (22.67 g). Of the free rows the
        // apple reappears after the meal (1 of 2 keys → hybrid): apple ΔV
        // 50 × 0.9 = 45, rice finished 100 × 0.9 = 90.
        let r = vm.weightedSplit(inputs([cookies, apple, rice], after: leftovers, total: 100),
                                 rows: [WeightedRowInput(pin: cookiePin(2))])
        XCTAssertTrue(r.hybrid)
        XCTAssertEqual(r.consumed[0], 2 * 34.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[1], (100 - 68.0 / 3) * 45 / 135, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[2], (100 - 68.0 / 3) * 90 / 135, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[1], 25.7778, accuracy: 1e-4)
        XCTAssertEqual(r.consumed[2], 51.5556, accuracy: 1e-4)
        XCTAssertEqual(r.rowBranch, [.labelFixed, .leftoversHybrid, .leftoversHybrid])
    }

    func testUncountedLeftoversFixAtTheVolumeFractionOfServed() {
        // 3 cookies served, still on the plate (40 of 100 cm³ left) but the
        // after count failed: 60% of the volume is gone → 1.8 pieces, 20.4 g.
        let pin = ConsumedViewModel.labelPin(anchor: (34.0 / 3, "cookies", 3, nil), presentAfter: true,
                                             afterState: .scanned, volume: 100, volumeAfter: 40)
        XCTAssertEqual(pin?.source, .volumeFraction)
        XCTAssertEqual(pin?.piecesEaten ?? 0, 1.8, accuracy: 1e-9)
        XCTAssertEqual(pin?.grams ?? 0, 20.4, accuracy: 1e-9)
        let r = vm.weightedSplit(inputs([cookies, apple], after: leftovers, total: 100),
                                 rows: [WeightedRowInput(pin: pin.map(RowPin.label) ?? .free)])
        XCTAssertEqual(r.consumed[0], 20.4, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[1], 79.6, accuracy: 1e-9)
        // Zero pieces eaten is a real answer, not a fallback.
        let none = vm.weightedSplit(inputs([cookies, apple], after: leftovers, total: 100),
                                    rows: [WeightedRowInput(pin: cookiePin(0))])
        XCTAssertEqual(none.consumed[0], 0, accuracy: 1e-9)
        XCTAssertEqual(none.consumed[1], 100, accuracy: 1e-9)
    }

    func testNoPinsIsExactlyTheStandardSplit() {
        let allLeft = [vm.canonicalKey("zz-test-cookies"): 200.0, vm.canonicalKey("zz-test-apple"): 200.0]
        let onlyApple = [vm.canonicalKey("zz-test-apple"): 50.0]
        let cases: [(after: [String: Double], fused: [Double]?, total: Double)] = [
            ([:], nil, 158),
            ([:], [75, 25], 158),
            ([:], [0, 0], 42),
            (leftovers, nil, 158),
            (leftovers, [75, 25], 300),
            (onlyApple, [75, 25], 300),     // 1 of 2 keys matched → hybrid
            (allLeft, [75, 25], 100),       // every hybrid weight zero → proportional fallback on the fused weights
        ]
        let unusable = [WeightedRowInput(pin: .label(LabelPin(perPieceGrams: 10, unit: "x", piecesEaten: .nan,
                                                               source: .counted))),
                        WeightedRowInput(pin: .user(grams: .nan))]
        for (i, c) in cases.enumerated() {
            let keys = Set([cookies, apple].map { vm.canonicalKey($0.food.name) })
            let standard = vm.attributeDetailed(before: [cookies, apple], afterVolByKey: c.after, consumedMass: c.total,
                                                hybrid: ConsumedViewModel.wantsHybrid(beforeKeys: keys,
                                                                                      afterVolByKey: c.after),
                                                fusedWeights: c.fused)
            for rows in [[], [WeightedRowInput(), WeightedRowInput()], unusable] {
                let r = vm.weightedSplit(inputs([cookies, apple], after: c.after, total: c.total, fused: c.fused),
                                         rows: rows)
                XCTAssertEqual(r.consumed, standard.consumedMasses, "case \(i): masses")
                XCTAssertEqual(r.hybrid, standard.hybrid, "case \(i): hybrid")
                XCTAssertEqual(r.plateBranch, standard.branch, "case \(i): branch")
                XCTAssertEqual(r.rowBranch, [standard.branch, standard.branch], "case \(i): row branches")
                XCTAssertEqual(r.consumed.reduce(0, +), c.total, accuracy: 1e-9, "case \(i): total honoured")
            }
        }
    }

    func testMixedPlateFreeRowsKeepTheirRatioAndShareTheRemainder() {
        // Standard weights are 90/90/90. Holding the cookies at 34 g leaves
        // the other two in their 1:1 ratio, sharing 158 − 34 = 124 g.
        let standard = vm.weightedSplit(inputs([cookies, apple, rice], total: 158), rows: [])
        let pinned = vm.weightedSplit(inputs([cookies, apple, rice], total: 158),
                                      rows: [WeightedRowInput(pin: cookiePin(3))])
        XCTAssertEqual(standard.consumed[1], 158.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(pinned.consumed[0], 34, accuracy: 1e-9)
        XCTAssertEqual(pinned.consumed[1], 62, accuracy: 1e-9)
        XCTAssertEqual(pinned.consumed[2], 62, accuracy: 1e-9)
        XCTAssertEqual(pinned.consumed[1] / standard.consumed[1], 1.177215, accuracy: 1e-6,
                       "free items scale by remainder ÷ their old share only")
        XCTAssertEqual(pinned.consumed.reduce(0, +), 158, accuracy: 1e-9, "scale total untouched")
        XCTAssertEqual(pinned.remainder, 124, accuracy: 1e-9)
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

/// The `[Mass]` / `[Plate]` provenance lines: pure formatting over
/// `MassDiagnostics` and the plate totals, pinned field by field so the log
/// stays greppable and the implied-density term always names its denominator.
final class MassLogFormatterTests: XCTestCase {

    /// The worked-example apple on a weighted plate: fused split, LLM used.
    private func fusedApple() -> MassDiagnostics {
        var d = MassDiagnostics()
        d.method = "topside"
        d.volumeCM3PhotoOnly = 206.1
        d.densityPrior = 0.82
        d.densitySource = "curated:apple"
        d.llmGrams = 150
        d.fusedGrams = 163.58
        d.usedLLM = true
        d.anchor = "scale"
        d.splitBranch = .fusedProportional
        return d
    }

    private func line(_ d: MassDiagnostics, volume: Double = 100, final: Double = 50, finished: Bool = false) -> String {
        MassLog.massLine(name: "x", volumeCM3: volume, volumeAfterCM3: 0, servedGrams: 90,
                         finalGrams: final, itemFinished: finished, diagnostics: d)
    }

    func testMassLineFieldOrderAndRealImpliedForFusedProportionalAndAnchored() {
        let apple = MassLog.massLine(name: "apple", volumeCM3: 206.1, volumeAfterCM3: 98,
                                     servedGrams: 169, finalGrams: 77.48, itemFinished: false,
                                     diagnostics: fusedApple())
        XCTAssertEqual(apple, "[Mass] apple · topside · V 206.1 · pvol 206.1 · Vafter 98.0 · ρ 0.820 curated:apple"
                       + " · llm 150.0 · fused 163.6 · served 169.0 · final 77.5 · flags LLM · anchor scale"
                       + " · split fusedProportional · implied 0.38 g/cm³ (final/V)",
                       "a fused proportional split: final ÷ V is informative (77.48 ÷ 206.1)")

        // A serving-anchored item reports a real ratio whatever the split arm.
        var oreo = fusedApple()
        oreo.anchored = true
        oreo.anchor = "serving"
        oreo.splitBranch = .leftoversHybrid
        let anchored = MassLog.massLine(name: "oreo", volumeCM3: 45, volumeAfterCM3: 0, servedGrams: 34,
                                        finalGrams: 34, itemFinished: true, diagnostics: oreo)
        XCTAssertTrue(anchored.hasSuffix("· anchor serving · split leftoversHybrid · implied 0.76 g/cm³ (final/V)"), anchored)
        XCTAssertTrue(anchored.contains(" · flags LLM,FIN,ANCH · "), anchored)
    }

    func testMassLineImpliedNamesTheDenominatorForVolumeSplits() {
        var d = MassDiagnostics()
        d.densityPrior = 0.9
        d.anchor = "scale"
        d.splitBranch = .volumeProportional
        XCTAssertTrue(line(d).hasSuffix("· split volumeProportional · implied =prior×k (over V)"), line(d))
        d.splitBranch = .leftoversHybrid
        XCTAssertTrue(line(d).hasSuffix("· split leftoversHybrid · implied =prior×k (over ΔV)"), line(d))
        d.splitBranch = .equalSplit
        XCTAssertTrue(line(d).hasSuffix("· split equalSplit · implied 0.50 g/cm³ (final/V)"),
                      "C ÷ n is independent of the prior, so the ratio is informative")

        // No scale, no LLM: geometry alone echoes the prior back — with a
        // per-item factor (1 − Vafter/V), never the plate-wide k a
        // volume-proportional split shares, so the two must not read alike.
        var geometry = MassDiagnostics()
        geometry.densityPrior = 0.9
        XCTAssertTrue(line(geometry).hasSuffix("· anchor none · split - · implied =prior×(1−Vafter/V)"), line(geometry))
        // No scale, LLM fused: the grams are independent of V × prior.
        var llm = geometry
        llm.anchor = "llm"
        llm.usedLLM = true
        XCTAssertTrue(line(llm).hasSuffix("· anchor llm · split - · implied 0.50 g/cm³ (final/V)"), line(llm))
    }

    func testMassLineDashesForMissingValuesAndJoinsFlags() {
        var bare = MassDiagnostics()
        bare.densityPrior = 0.9
        XCTAssertEqual(line(bare, final: 90),
                       "[Mass] x · - · V 100.0 · pvol - · Vafter 0.0 · ρ 0.900 - · llm - · fused - · served 90.0"
                       + " · final 90.0 · flags - · anchor none · split - · implied =prior×(1−Vafter/V)",
                       "unrecorded method/source, nil llm/fused, zero pvol and no flags all print as -")

        var all = bare
        all.usedLLM = true
        all.lowConfidence = true
        all.volumeMeasured = false
        all.anchored = true
        XCTAssertTrue(line(all, finished: true).contains(" · flags LLM,LOW,NOVOL,FIN,ANCH · "), line(all, finished: true))
        XCTAssertTrue(line(all, volume: 0).hasSuffix("· implied - (V 0)"), "no volume → no ratio")
    }

    func testPlateLineScaleDashForPhotoOnlyAndImpliedOverVolumeEaten() {
        let photo = MassLog.plateLine(mode: "Photo Only (No Scale)", scale: nil, ateGrams: 158, items: 3,
                                      volumeCM3: 416.1, photoVolumeCM3: 389.1, volumeEatenCM3: 233,
                                      servedGrams: 300, hybrid: true, splitBranch: nil, fusion: .fusedLowConfidence)
        XCTAssertEqual(photo, "[Plate] mode Photo Only (No Scale) · scale - · ate 158.0 · items 3 · ΣV 416.1"
                       + " · Σpvol 389.1 · ΣΔV 233.0 · Σserved 300.0 · hybrid Y · split - · fusion fusedLowConfidence"
                       + " · implied 0.68 g/cm³ (ate/ΣΔV)")

        let weighed = MassLog.plateLine(mode: "Photo + Weight", scale: (before: 660, after: 502), ateGrams: 158,
                                        items: 3, volumeCM3: 416.1, photoVolumeCM3: 389.1, volumeEatenCM3: 0,
                                        servedGrams: 300, hybrid: false, splitBranch: .volumeProportional, fusion: .none)
        XCTAssertTrue(weighed.hasPrefix("[Plate] mode Photo + Weight · scale 660→502 g · ate 158.0 · "), weighed)
        XCTAssertTrue(weighed.hasSuffix("· hybrid N · split volumeProportional · fusion none · implied - (ΣΔV 0)"), weighed)
        let weighedFused = MassLog.plateLine(mode: "Photo + Weight", scale: (before: 660, after: 502), ateGrams: 158,
                                             items: 3, volumeCM3: 416.1, photoVolumeCM3: 389.1, volumeEatenCM3: 233,
                                             servedGrams: 300, hybrid: true, splitBranch: .leftoversHybrid, fusion: .fused)
        XCTAssertTrue(weighedFused.hasSuffix("· hybrid Y · split leftoversHybrid · fusion fused · implied 0.68 g/cm³ (ate/ΣΔV)"),
                      "the H2 fusion runs on weighted plates too, and the line says so")

        XCTAssertEqual(MassLog.fusionName(.none), "none")
        XCTAssertEqual(MassLog.fusionName(.fused), "fused")
        XCTAssertEqual(MassLog.fusionName(.fusedLowConfidence), "fusedLowConfidence")
        XCTAssertEqual(MassLog.fusionName(.geometryOnly), "geometryOnly")
    }

    func testMassDiagnosticsDefaults() {
        let d = MassDiagnostics()
        XCTAssertEqual(d.method, "")
        XCTAssertEqual(d.volumeDebug, "")
        XCTAssertEqual(d.volumeCM3PhotoOnly, 0)
        XCTAssertTrue(d.volumeMeasured)
        XCTAssertEqual(d.densityPrior, 0)
        XCTAssertEqual(d.densitySource, "")
        XCTAssertEqual(d.servingSource, "")
        XCTAssertNil(d.llmGrams)
        XCTAssertNil(d.fusedGrams)
        XCTAssertFalse(d.usedLLM)
        XCTAssertFalse(d.lowConfidence)
        XCTAssertEqual(d.anchor, "none")
        XCTAssertNil(d.splitBranch, "an unset branch is no branch, never a default arm")
        XCTAssertFalse(d.anchored)
        XCTAssertEqual(d, MassDiagnostics())
    }

    /// A label row held at, or rescaled from, its counted pieces — and a row
    /// the slider set, or one the label rows left at 0 — got its grams from
    /// somewhere other than V × prior, so final ÷ V is a real ratio.
    func testLabelBranchesPrintARealRatio() {
        for branch in [SplitBranch.labelFixed, .labelScaled, .noRemainder, .userSet] {
            var d = MassDiagnostics()
            d.anchor = "scale"
            d.splitBranch = branch
            XCTAssertEqual(MassLog.impliedText(finalGrams: 50, volumeCM3: 100, diagnostics: d),
                           "0.50 g/cm³ (final/V)", "\(branch)")
        }
    }

    func testSplitLineFields() {
        let r = WeightedSplitResult(consumed: [74.9, 34, 49.1], served: [169, 34, 76.7],
                                    rowBranch: [.leftoversHybrid, .labelFixed, .leftoversHybrid],
                                    plateBranch: .leftoversHybrid, hybrid: true, warnings: [nil, nil, nil],
                                    userGrams: 0, labelGrams: 34, remainder: 124)
        XCTAssertEqual(MassLog.splitLine(r, total: 158),
                       "[Split] C 158.0 · user 0.0 ×0 · label 34.0 ×1 · remainder 124.0 over 2 · hybrid Y · split leftoversHybrid")
        let over = WeightedSplitResult(consumed: [18.9, 11.1, 0], served: [34, 20, 90],
                                       rowBranch: [.labelScaled, .labelScaled, .noRemainder],
                                       plateBranch: .labelScaled, hybrid: false, warnings: [nil, nil, nil],
                                       userGrams: 0, labelGrams: 54, remainder: -24)
        XCTAssertEqual(MassLog.splitLine(over, total: 30),
                       "[Split] C 30.0 · user 0.0 ×0 · label 54.0 ×2 · remainder -24.0 over 1 · hybrid N · split labelScaled")
    }
}

/// `ConsumedViewModel.massDiagnostics` — the per-item diagnostics fill that
/// `compute()` runs on every plate — pinned on its inputs: the anchor
/// derivation, the "serving" density-source override, the two-doubt
/// low-confidence rule and the fields carried verbatim from the frame. Pure,
/// so no view model and no actor.
final class MassDiagnosticsFillTests: XCTestCase {

    /// The worked-example apple as the density chain and estimator left it.
    private func frameItem(volume: Double = 206.1, density: Double? = 0.82) -> FoodComponentResult {
        var c = FoodComponentResult(
            food: FoodIdentification(name: "apple",
                                     normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     isGranular: false),
            volumeCM3: volume,
            densityEntry: density.map {
                DensityEntry(name: "apple", density_mean: $0, density_min: $0 * 0.8, density_max: $0 * 1.2,
                             variance: 0.01, algorithm: "voxel", aliases: nil)
            })
        c.volumeMethod = "topside"
        c.volumeDebug = "topside · mask · base 0.123"
        c.volumeCM3PhotoOnly = 198.4
        c.volumeMeasured = true
        c.densitySource = "curated:apple"
        return c
    }

    private func output(_ grams: Double, usedLLM: Bool = true, low: Bool = false) -> PhotoOnlyFusion.ItemOutput {
        PhotoOnlyFusion.ItemOutput(massGrams: grams, lowConfidence: low, usedLLM: usedLLM, debug: "")
    }

    private func fill(_ c: FoodComponentResult? = nil, servingAnchor: ServingAnchor? = nil,
                      anchorServing: ServingSize? = nil, overrideSource: NutritionOverrideSource? = nil,
                      llm: Double? = nil, fusion: PhotoOnlyFusion.ItemOutput? = nil, warning: String? = nil,
                      branch: SplitBranch? = nil, usesScale: Bool) -> MassDiagnostics {
        ConsumedViewModel.massDiagnostics(for: c ?? frameItem(), servingAnchor: servingAnchor,
                                          anchorServing: anchorServing, overrideSource: overrideSource,
                                          llmGrams: llm, fusion: fusion, anchorWarning: warning,
                                          splitBranch: branch, usesScale: usesScale)
    }

    private let pieces = ServingAnchor.pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 3, left: 0, appliedAtCompute: true)

    func testWeightedFusedItemCarriesTheFrameAndTheFusion() {
        let d = fill(llm: 150, fusion: output(163.58), branch: .fusedProportional, usesScale: true)
        XCTAssertEqual(d.method, "topside")
        XCTAssertEqual(d.volumeDebug, "topside · mask · base 0.123")
        XCTAssertEqual(d.volumeCM3PhotoOnly, 198.4)
        XCTAssertTrue(d.volumeMeasured)
        XCTAssertEqual(d.densityPrior, 0.82)
        XCTAssertEqual(d.densitySource, "curated:apple")
        XCTAssertEqual(d.servingSource, "")
        XCTAssertEqual(d.llmGrams, 150)
        XCTAssertEqual(d.fusedGrams, 163.58)
        XCTAssertTrue(d.usedLLM)
        XCTAssertFalse(d.lowConfidence)
        XCTAssertEqual(d.anchor, "scale", "with a scale the LLM shapes the split but never the total")
        XCTAssertEqual(d.splitBranch, .fusedProportional)
        XCTAssertFalse(d.anchored)

        var unmeasured = frameItem(volume: 30)
        unmeasured.volumeMeasured = false
        unmeasured.volumeMethod = ""
        let stub = fill(unmeasured, usesScale: true)
        XCTAssertFalse(stub.volumeMeasured)
        XCTAssertEqual(stub.method, "")
        XCTAssertNil(stub.splitBranch)
    }

    func testAnchorIsServingThenLLMThenScaleOrNothing() {
        XCTAssertEqual(fill(servingAnchor: pieces, fusion: output(40), branch: .leftoversHybrid, usesScale: true).anchor, "serving",
                       "a counted serving anchors even on a weighted plate")
        XCTAssertTrue(fill(servingAnchor: pieces, usesScale: true).anchored)
        XCTAssertEqual(fill(servingAnchor: pieces, usesScale: false).anchor, "serving")
        XCTAssertEqual(fill(fusion: output(150), usesScale: false).anchor, "llm")
        XCTAssertEqual(fill(fusion: output(150, usedLLM: false), usesScale: false).anchor, "none",
                       "a fusion that fell back to geometry anchored nothing")
        XCTAssertEqual(fill(usesScale: false).anchor, "none")
        XCTAssertEqual(fill(usesScale: true).anchor, "scale")
        XCTAssertEqual(fill(fusion: output(150), usesScale: true).anchor, "scale")
        // A serving learned only after compute never set these grams.
        let post = ServingAnchor.pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 3, left: nil, appliedAtCompute: false)
        let d = fill(servingAnchor: post, fusion: output(150), usesScale: false)
        XCTAssertFalse(d.anchored)
        XCTAssertEqual(d.anchor, "llm")
        // A density anchor swaps the prior, it does not anchor the grams.
        let density = ServingAnchor.density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: true)
        XCTAssertFalse(fill(servingAnchor: density, usesScale: true).anchored)
        XCTAssertEqual(fill(servingAnchor: density, usesScale: true).anchor, "scale")
    }

    func testDensitySourceNamesTheServingOnlyWhenItsDensityWasApplied() {
        let applied = ServingAnchor.density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: true)
        XCTAssertEqual(fill(servingAnchor: applied, usesScale: true).densitySource, "serving")
        let post = ServingAnchor.density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: false)
        XCTAssertEqual(fill(servingAnchor: post, usesScale: true).densitySource, "curated:apple",
                       "a serving learned after compute did not set the prior")
        XCTAssertEqual(fill(servingAnchor: pieces, usesScale: true).densitySource, "curated:apple",
                       "a pieces anchor leaves the chain's prior in place")
        let noEntry = fill(frameItem(density: nil), usesScale: true)
        XCTAssertEqual(noEntry.densityPrior, 0.9, "no entry → the 0.9 fallback the masses used")
        XCTAssertEqual(noEntry.densitySource, "curated:apple", "the tag is carried as recorded, whatever the entry")
    }

    func testServingSourceNamesTheWinnerAndItsServingLine() {
        let cookies = ServingSize(grams: 34, householdText: "3 COOKIES (34g)")
        XCTAssertEqual(fill(anchorServing: cookies, overrideSource: .brandRow, usesScale: true).servingSource,
                       "brandRow: 3 COOKIES (34g)")
        let gramsOnly = ServingSize(grams: 170, householdText: nil)
        XCTAssertEqual(fill(anchorServing: gramsOnly, overrideSource: .scan, usesScale: false).servingSource, "scan: 170 g")
        XCTAssertEqual(fill(anchorServing: cookies, overrideSource: nil, usesScale: false).servingSource, "?: 3 COOKIES (34g)")
        XCTAssertEqual(fill(overrideSource: .brandRow, usesScale: false).servingSource, "", "no anchorable serving, no line")
    }

    func testLowConfidenceIsEitherDoubt() {
        XCTAssertFalse(fill(fusion: output(150), usesScale: true).lowConfidence)
        XCTAssertTrue(fill(fusion: output(150, low: true), usesScale: true).lowConfidence,
                      "the fusion's geometry-vs-LLM gate fired")
        XCTAssertTrue(fill(warning: "Piece count looks off — check the pieces stepper", usesScale: true).lowConfidence,
                      "the anchor disagreed with every other estimate")
        XCTAssertTrue(fill(fusion: output(150, low: true), warning: "w", usesScale: false).lowConfidence)
        // The portion call failed on a weighted plate: no fusion output at
        // all, even though an llm figure may still be recorded beside it.
        let noFusion = fill(llm: 150, usesScale: true)
        XCTAssertFalse(noFusion.lowConfidence)
        XCTAssertNil(noFusion.fusedGrams)
        XCTAssertFalse(noFusion.usedLLM)
        XCTAssertEqual(noFusion.llmGrams, 150)
        XCTAssertEqual(noFusion.anchor, "scale")
    }

    func testFusionStateFromOutputs() {
        XCTAssertEqual(ConsumedViewModel.fusionState(of: []), .geometryOnly)
        XCTAssertEqual(ConsumedViewModel.fusionState(of: [output(10, usedLLM: false)]), .geometryOnly)
        XCTAssertEqual(ConsumedViewModel.fusionState(of: [output(10, usedLLM: false, low: true)]), .geometryOnly,
                       "an unmeasured volume flags the item, but no LLM ran, so nothing disagreed")
        XCTAssertEqual(ConsumedViewModel.fusionState(of: [output(10, usedLLM: false), output(20)]), .fused)
        XCTAssertEqual(ConsumedViewModel.fusionState(of: [output(10), output(20, low: true)]), .fusedLowConfidence)
        XCTAssertEqual(ConsumedViewModel.fusionState(of: [output(10, low: true), output(20, usedLLM: false)]), .fusedLowConfidence)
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

/// Pins the worked plate of ALGORITHM.md (§1.3 inputs, §1.4 steps 4, 7 and 8)
/// to the code with PURE inputs — never through `compute()` — so the
/// document's numbers and the shipping formulas cannot drift apart. Apple
/// 206.1 cm³ / ρ 0.82 / LLM 150 g; three Oreo cookies 45.0 / 0.90 (keyword
/// fallback) / 36 g; granola pvol 138.0 (V_raw 165.0) / 0.45 (curated) / 30 g;
/// after frame apple 98 / 80 g and granola 40 / 12 g, the Oreo absent; scale
/// 660 → 502 g. NEW = the granola's "1/2 cup (55g)" serving density in place
/// of the curated prior. If a value here stops reproducing, the DOC is what
/// gets corrected — the constants in `PhotoOnlyFusion` are golden-vector pinned.
@MainActor
final class AlgorithmDocWorkedExampleTests: XCTestCase {

    /// §1.4 step 5, NEW granola: ρ = 55 ÷ (0.5 × 236.588) = 0.464943 g/cm³.
    private let granolaServingDensity = 55.0 / (0.5 * 236.588)

    private func input(_ volume: Double, _ rho: Double, _ llm: Double, max densityMax: Double) -> PhotoOnlyFusion.ItemInput {
        PhotoOnlyFusion.ItemInput(volumeCM3: volume, densityMean: rho, volumeMeasured: true,
                                  llmGrams: llm, densityMax: densityMax)
    }

    private func component(_ name: String, volume: Double, density: Double) -> FoodComponentResult {
        FoodComponentResult(
            food: FoodIdentification(name: name,
                                     normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     isGranular: false),
            volumeCM3: volume,
            densityEntry: DensityEntry(name: name, density_mean: density, density_min: density * 0.8,
                                       density_max: density * 1.2, variance: 0.01, algorithm: "voxel", aliases: nil))
    }

    /// Step 7, before frame. OLD: the Oreo's δ = 45 − 36/0.90 = 5.0 pins the
    /// plate bias; the granola's V′ρ / llm = 59.85 / 30 fails the gate. NEW:
    /// the serving density (and its makeEntry ρ_max = 1.15 ρ) moves only the
    /// granola, because the Oreo still pins the bias.
    func testBeforeFrameFusionMatchesStep7() {
        let old = PhotoOnlyFusion.fuse(items: [
            input(206.1, 0.82, 150, max: 0.92),
            input(45.0, 0.90, 36, max: 1.20),
            input(138.0, 0.45, 30, max: 0.60),
        ])
        XCTAssertEqual(old.count, 3)
        XCTAssertEqual(old[0].massGrams, 163.59, accuracy: 0.01, "apple: exp((100·ln 164.90 + 9.1827·ln 150)/109.1827)")
        XCTAssertEqual(old[1].massGrams, 36.00, accuracy: 0.01, "oreo: V′ρ = 40 × 0.90 = llm exactly")
        XCTAssertEqual(old[2].massGrams, 35.22, accuracy: 0.01, "granola: σ_geom 0.60 blend of 59.85 g and 30 g")
        XCTAssertFalse(old[0].lowConfidence)
        XCTAssertFalse(old[1].lowConfidence)
        XCTAssertTrue(old[2].lowConfidence, "r = 1.995 is outside the 0.6–1.6 gate")
        XCTAssertTrue(old.allSatisfy(\.usedLLM))

        XCTAssertEqual(granolaServingDensity, 0.464943, accuracy: 1e-6)
        XCTAssertEqual(ServingSize(grams: 55, householdText: "1/2 cup (55g)").derivedDensity ?? 0,
                       granolaServingDensity, accuracy: 1e-12, "the doc's arithmetic is the model's")
        let granola = DensityDatabaseService.makeEntry(name: "granola (label serving)", density: granolaServingDensity)
        let new = PhotoOnlyFusion.fuse(items: [
            input(206.1, 0.82, 150, max: 0.92),
            input(45.0, 0.90, 36, max: 1.20),
            input(138.0, granola.density_mean, 30, max: granola.density_max),
        ])
        XCTAssertEqual(new[2].massGrams, 35.4876, accuracy: 0.001, "granola: g = 133 × 0.464943 = 61.84, r 2.06")
        XCTAssertTrue(new[2].lowConfidence, "still LOW")
        XCTAssertEqual(new[0].massGrams, old[0].massGrams, accuracy: 1e-9, "the Oreo pins the bias either way")
        XCTAssertEqual(new[1].massGrams, old[1].massGrams, accuracy: 1e-9)
    }

    /// Step 7, after frame: bias = min(98 − 80/0.82, 40 − 12/0.45) = 0.439;
    /// both items pass the gate. The density swap applies to the after frame
    /// too, which is why the leftover granola moves under NEW.
    func testAfterFrameFusionMatchesStep7() {
        let old = PhotoOnlyFusion.fuse(items: [input(98, 0.82, 80, max: 0.92), input(40, 0.45, 12, max: 0.60)])
        XCTAssertEqual(old.count, 2)
        XCTAssertEqual(old[0].massGrams, 80.00, accuracy: 0.01, "apple: V′ρ = 97.561 × 0.82 = llm exactly")
        XCTAssertEqual(old[1].massGrams, 17.22, accuracy: 0.01, "granola: σ_geom 0.10 blend of 17.80 g and 12 g")
        XCTAssertFalse(old[0].lowConfidence)
        XCTAssertFalse(old[1].lowConfidence)

        let granola = DensityDatabaseService.makeEntry(name: "granola (label serving)", density: granolaServingDensity)
        let new = PhotoOnlyFusion.fuse(items: [input(98, 0.82, 80, max: 0.92),
                                               input(40, granola.density_mean, 12, max: granola.density_max)])
        XCTAssertEqual(new[1].massGrams, 17.7446, accuracy: 0.001, "granola: g = 39.561 × 0.464943 = 18.39, r 1.53")
        XCTAssertFalse(new[1].lowConfidence)
        XCTAssertEqual(new[0].massGrams, 80.00, accuracy: 0.01)
    }

    /// Step 8b, OLD weighted plate: C = 158 g split by the leftovers hybrid
    /// on the legacy V_raw — (206.1 − 98) × 0.82, 45 × 0.90, (165 − 40) × 0.45
    /// over Σw 185.392 — and step 4's slab clamp on the granola's pvol.
    func testWeightedHybridSplitMatchesStep8AndSlabClampMatchesStep4() {
        let vm = ConsumedViewModel()
        let before = [component("apple", volume: 206.1, density: 0.82),
                      component("oreo cookies", volume: 45, density: 0.90),
                      component("granola", volume: 165, density: 0.45)]
        // The Oreo is absent from the after scan; the other two keys match.
        let leftovers = [vm.canonicalKey("apple"): 98.0, vm.canonicalKey("granola"): 40.0]
        let r = vm.attribute(before: before, afterVolByKey: leftovers, consumedMass: 158, hybrid: true)
        XCTAssertTrue(r.hybrid)
        XCTAssertEqual(r.consumedMasses.count, 3)
        XCTAssertEqual(r.consumedMasses[0], 75.54, accuracy: 0.01, "158 × 88.642 / 185.392")
        XCTAssertEqual(r.consumedMasses[1], 34.52, accuracy: 0.01, "158 × 40.500 / 185.392")
        XCTAssertEqual(r.consumedMasses[2], 47.94, accuracy: 0.01, "158 × 56.250 / 185.392")
        XCTAssertEqual(r.consumedMasses.reduce(0, +), 158, accuracy: 1e-9, "the scale total is honoured")
        XCTAssertEqual(vm.attributeDetailed(before: before, afterVolByKey: leftovers, consumedMass: 158, hybrid: true).branch,
                       .leftoversHybrid)

        // 88 cm² × 9 mm × 100 × 1.2 = 95.04 cm³ of slack: 138 sits inside [69.96, 165].
        XCTAssertEqual(MealAnalyzer.slabBoundedPhotoVolume(photoVolume: 138, rawVolume: 165,
                                                           footprintCellCM2: 88, raisedM: 0.009), 138)
    }

    /// Step 8b, NEW weighted plate: the Oreo's 3 counted pieces are held at
    /// 3 × 34/3 = 34 g; apple and granola share 158 − 34 = 124 g by their
    /// leftovers weights (2 of 2 free keys reappear → hybrid), with the
    /// granola on its label-serving density.
    func testWeightedPlateR1MatchesStep8bNew() {
        let vm = ConsumedViewModel()
        func plate(granolaDensity: Double) -> [FoodComponentResult] {
            [component("apple", volume: 206.1, density: 0.82),
             component("oreo cookies", volume: 45, density: 0.90),
             component("granola", volume: 165, density: granolaDensity)]
        }
        let leftovers = [vm.canonicalKey("apple"): 98.0, vm.canonicalKey("granola"): 40.0]
        XCTAssertEqual(Set(plate(granolaDensity: 0.45).map { vm.canonicalKey($0.food.name) }).count, 3)
        let pin = ConsumedViewModel.labelPin(anchor: (34.0 / 3, "cookies", 3, nil), presentAfter: false,
                                             afterState: .scanned, volume: 45, volumeAfter: 0)
        XCTAssertEqual(pin?.source, .absentAfter)
        func rows(_ pin: LabelPin?) -> [WeightedRowInput] {
            [WeightedRowInput(), WeightedRowInput(pin: pin.map(RowPin.label) ?? .free, labelServedGrams: 34),
             WeightedRowInput()]
        }
        func split(_ density: Double, _ pin: LabelPin?) -> WeightedSplitResult {
            vm.weightedSplit(WeightedSplitInputs(total: 158, before: plate(granolaDensity: density),
                                                 afterVolByKey: leftovers, fusedWeights: nil, afterState: .scanned),
                             rows: rows(pin))
        }

        let r = split(granolaServingDensity, pin)
        XCTAssertEqual(r.consumed[0], 74.90, accuracy: 0.01, "124 × 88.642 / 146.760")
        XCTAssertEqual(r.consumed[1], 34, accuracy: 1e-12, "3 × 11.333, exactly")
        XCTAssertEqual(r.consumed[2], 49.10, accuracy: 0.01, "124 × 58.118 / 146.760")
        XCTAssertEqual(r.consumed.reduce(0, +), 158, accuracy: 1e-9)
        XCTAssertEqual(r.rowBranch, [.leftoversHybrid, .labelFixed, .leftoversHybrid])
        XCTAssertTrue(r.hybrid)
        XCTAssertEqual(r.served[0], 169.00, accuracy: 0.01)
        XCTAssertEqual(r.served[1], 34.00, accuracy: 1e-12)
        XCTAssertEqual(r.served[2], 76.72, accuracy: 0.01)

        let noSwap = split(0.45, pin)
        XCTAssertEqual(noSwap.consumed[0], 75.86, accuracy: 0.01)
        XCTAssertEqual(noSwap.consumed[2], 48.14, accuracy: 0.01)

        let four = split(granolaServingDensity,
                         LabelPin(perPieceGrams: 34.0 / 3, unit: "cookies", piecesEaten: 4, source: .stepper))
        XCTAssertEqual(four.consumed[0], 68.05, accuracy: 0.01)
        XCTAssertEqual(four.consumed[1], 45.33, accuracy: 0.01)
        XCTAssertEqual(four.consumed[2], 44.62, accuracy: 0.01)

        // No pin: exactly the OLD split of the test above.
        let old = split(0.45, nil)
        let legacy = vm.attribute(before: plate(granolaDensity: 0.45), afterVolByKey: leftovers,
                                  consumedMass: 158, hybrid: true)
        XCTAssertEqual(old.consumed, legacy.consumedMasses)

        // Proportional fallback (the after scan matched nothing): the free
        // rows share 124 g by the fused masses, 163.59 : 35.49.
        let fallback = vm.weightedSplit(
            WeightedSplitInputs(total: 158, before: plate(granolaDensity: granolaServingDensity), afterVolByKey: [:],
                                fusedWeights: [163.5936, 36, 35.4876], afterState: .scanned),
            rows: rows(pin))
        XCTAssertEqual(fallback.consumed[0], 101.90, accuracy: 0.01)
        XCTAssertEqual(fallback.consumed[1], 34, accuracy: 1e-12)
        XCTAssertEqual(fallback.consumed[2], 22.10, accuracy: 0.01)
    }
}

/// Pins the claim the validation baseline rests on: on a weighted plate with
/// no label pin, the label-split work moves no number — `weightedSplit` with
/// every row free IS the standard split, and the fusion isolation collapses
/// to the single fuse the 09/18 build ran.
@MainActor
final class AnchorGateNeutralityTests: XCTestCase {
    private func comp(_ name: String, volume: Double) -> FoodComponentResult {
        FoodComponentResult(
            food: FoodIdentification(
                name: name,
                normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                isGranular: false),
            volumeCM3: volume,
            densityEntry: nil)
    }

    /// No pins — an empty row vector or every row `.free` — must leave the
    /// standard split untouched, bit for bit, on every split branch.
    func testNoPinsLeaveEverySplitBranchUnchanged() {
        let vm = ConsumedViewModel()
        let before = [comp("apple", volume: 120), comp("bagel", volume: 80)]
        let leftovers = [vm.canonicalKey("apple"): 40.0]
        let keys = Set(before.map { vm.canonicalKey($0.food.name) })

        for (label, after, fused) in [
            ("volumeProportional", [String: Double](), nil as [Double]?),
            ("fusedProportional", [String: Double](), [75, 25] as [Double]?),
            ("leftoversHybrid", leftovers, nil as [Double]?),
        ] {
            let hybrid = ConsumedViewModel.wantsHybrid(beforeKeys: keys, afterVolByKey: after)
            let base = vm.attributeDetailed(before: before, afterVolByKey: after,
                                            consumedMass: 158, hybrid: hybrid, fusedWeights: fused)
            XCTAssertEqual(base.branch.rawValue, label)
            for rows in [[], [WeightedRowInput(), WeightedRowInput()]] {
                let split = vm.weightedSplit(
                    WeightedSplitInputs(total: 158, before: before, afterVolByKey: after,
                                        fusedWeights: fused, afterState: .scanned),
                    rows: rows)
                XCTAssertEqual(base.branch, split.plateBranch, "\(label): branch changed")
                XCTAssertEqual(base.hybrid, split.hybrid, "\(label): hybrid flag changed")
                XCTAssertEqual(base.consumedMasses.count, split.consumed.count)
                for (i, m) in base.consumedMasses.enumerated() {
                    XCTAssertEqual(m, split.consumed[i], accuracy: 0, "\(label): mass \(i) moved with no pins")
                }
            }
        }
    }

    /// `attribute` must stay a pure pass-through of `attributeDetailed`.
    func testAttributeIsExactlyAttributeDetailedWithoutTheBranch() {
        let vm = ConsumedViewModel()
        let before = [comp("apple", volume: 120), comp("bagel", volume: 80)]
        let thin = vm.attribute(before: before, afterVolByKey: [:], consumedMass: 158, hybrid: false)
        let full = vm.attributeDetailed(before: before, afterVolByKey: [:], consumedMass: 158, hybrid: false)
        XCTAssertEqual(thin.consumedMasses, full.consumedMasses)
        XCTAssertEqual(thin.hybrid, full.hybrid)
    }

    /// With no density swap, the double-fuse isolation must collapse to the
    /// single fuse the 09/18 build ran.
    func testFuseIsolatingDensitySwapsCollapsesWithoutASwap() {
        let items = [
            PhotoOnlyFusion.ItemInput(volumeCM3: 120, densityMean: 0.9,
                                      volumeMeasured: true, llmGrams: 100, densityMax: 1.2),
            PhotoOnlyFusion.ItemInput(volumeCM3: 45, densityMean: 0.45,
                                      volumeMeasured: true, llmGrams: 36, densityMax: 0.8),
        ]
        let plain = PhotoOnlyFusion.fuse(items: items)

        // nil legacy vector -> identical
        let nilLegacy = ConsumedViewModel.fuseIsolatingDensitySwaps(items: items, legacyItems: nil)
        // legacy identical to items -> no slot marked swapped -> identical
        let sameLegacy = ConsumedViewModel.fuseIsolatingDensitySwaps(items: items, legacyItems: items)
        // wrong-length legacy -> guarded, identical
        let shortLegacy = ConsumedViewModel.fuseIsolatingDensitySwaps(items: items,
                                                                     legacyItems: [items[0]])

        for (label, out) in [("nil", nilLegacy), ("same", sameLegacy), ("short", shortLegacy)] {
            XCTAssertEqual(out.count, plain.count, "\(label): item count changed")
            for (i, o) in out.enumerated() {
                XCTAssertEqual(o.massGrams, plain[i].massGrams, accuracy: 0,
                               "\(label): mass \(i) differs from the single fuse")
                XCTAssertEqual(o.usedLLM, plain[i].usedLLM, "\(label): usedLLM \(i) differs")
                XCTAssertEqual(o.lowConfidence, plain[i].lowConfidence,
                               "\(label): lowConfidence \(i) differs")
            }
        }
    }
}

/// The weighted split's three cases — no label item, some, all — and its
/// guards: the scale total always holds, label rows are exact unless the
/// total forces a rescale, and slider grams are never rescaled. Pure inputs.
@MainActor
final class WeightedLabelSplitTests: XCTestCase {
    private let vm = ConsumedViewModel()

    private func comp(_ name: String, volume: Double = 100, density: Double = 0.9) -> FoodComponentResult {
        FoodComponentResult(
            food: FoodIdentification(name: name, normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     isGranular: false),
            volumeCM3: volume,
            densityEntry: DensityEntry(name: name, density_mean: density, density_min: density * 0.8,
                                       density_max: density * 1.2, variance: 0.01, algorithm: "voxel", aliases: nil))
    }

    private func label(_ grams: Double, pieces: Double = 1) -> WeightedRowInput {
        WeightedRowInput(pin: .label(LabelPin(perPieceGrams: grams / max(pieces, 1), unit: "piece",
                                              piecesEaten: pieces, source: .counted)))
    }

    private func split(_ before: [FoodComponentResult], _ rows: [WeightedRowInput], total: Double,
                       after: [String: Double] = [:], fused: [Double]? = nil,
                       state: WeightedAfterState = .scanned) -> WeightedSplitResult {
        vm.weightedSplit(WeightedSplitInputs(total: total, before: before, afterVolByKey: after,
                                             fusedWeights: fused, afterState: state), rows: rows)
    }

    func testWantsHybridIsTheMatchedKeyRule() {
        XCTAssertTrue(ConsumedViewModel.wantsHybrid(beforeKeys: ["a", "b"], afterVolByKey: ["a": 1]))
        XCTAssertFalse(ConsumedViewModel.wantsHybrid(beforeKeys: ["a", "b", "c"], afterVolByKey: ["a": 1]))
        XCTAssertFalse(ConsumedViewModel.wantsHybrid(beforeKeys: ["a"], afterVolByKey: [:]))
        XCTAssertFalse(ConsumedViewModel.wantsHybrid(beforeKeys: [], afterVolByKey: ["a": 1]))
        XCTAssertTrue(ConsumedViewModel.wantsHybrid(beforeKeys: ["a"], afterVolByKey: ["a": 0]),
                      "a key with 0 cm³ left still counts as matched")
    }

    func testHybridDecisionCountsOnlyTheFreeRowsKeys() {
        // Two finished label items, an apple with leftovers, finished rice.
        // Over the free rows' keys 1 of 2 matched → hybrid: apple ΔV 45,
        // rice 90 share 158 − 62 = 96. (Over all four keys it would be 1 of
        // 4 → proportional, 48 / 48.)
        let before = [comp("zz-test-oreo"), comp("zz-test-chips"), comp("zz-test-apple"), comp("zz-test-rice")]
        XCTAssertEqual(Set(before.map { vm.canonicalKey($0.food.name) }).count, 4)
        let after = [vm.canonicalKey("zz-test-apple"): 50.0]
        let r = split(before, [label(34), label(28)], total: 158, after: after)
        XCTAssertTrue(r.hybrid)
        XCTAssertEqual(r.consumed[0], 34, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[1], 28, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[2], 32, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[3], 64, accuracy: 1e-9)
    }

    func testFusedWeightsAreSubsetFromTheWholePlateFusion() {
        let before = [comp("apple", volume: 206.1, density: 0.82), comp("oreo cookies", volume: 45),
                      comp("granola", volume: 165, density: 0.465)]
        let r = split(before, [WeightedRowInput(), label(34, pieces: 3), WeightedRowInput()], total: 158,
                      fused: [163.5936, 36, 35.4876])
        XCTAssertEqual(r.consumed[0], 101.8961, accuracy: 1e-4)
        XCTAssertEqual(r.consumed[1], 34, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[2], 22.1039, accuracy: 1e-4)
        XCTAssertEqual(r.rowBranch, [.fusedProportional, .labelFixed, .fusedProportional])
    }

    func testRemainderWithEveryFreeWeightZeroFallsBackLikeTheStandardSplit() {
        // Apple and granola untouched after the meal: their leftovers
        // weights are 0, so the 6 g the label leaves go by V × ρ.
        let before = [comp("apple", volume: 206.1, density: 0.82), comp("oreo cookies", volume: 45),
                      comp("granola", volume: 165, density: 0.45)]
        let after = [vm.canonicalKey("apple"): 206.1, vm.canonicalKey("granola"): 165.0]
        let r = split(before, [WeightedRowInput(), label(34, pieces: 3), WeightedRowInput()], total: 40, after: after)
        XCTAssertEqual(r.consumed[0], 4.1686, accuracy: 1e-4)
        XCTAssertEqual(r.consumed[1], 34, accuracy: 1e-9)
        XCTAssertEqual(r.consumed[2], 1.8314, accuracy: 1e-4)
        XCTAssertEqual(r.rowBranch[0], .volumeProportional)
        XCTAssertFalse(r.hybrid)
    }

    func testLabelGramsAtTheScaleTotalLeaveTheRestZero() {
        let r = split([comp("zz-test-oreo"), comp("zz-test-apple"), comp("zz-test-rice")], [label(34)], total: 34)
        XCTAssertEqual(r.consumed, [34, 0, 0])
        XCTAssertEqual(r.rowBranch[0], .labelFixed)
        XCTAssertEqual(r.warnings, [nil, nil, nil])
    }

    func testOverTotalShrinksLabelRowsAndZeroesTheRest() {
        let r = split([comp("zz-test-oreo"), comp("zz-test-chips"), comp("zz-test-apple")],
                      [label(34), label(20)], total: 30)
        XCTAssertEqual(r.consumed[0], 18.8889, accuracy: 1e-4)
        XCTAssertEqual(r.consumed[1], 11.1111, accuracy: 1e-4)
        XCTAssertEqual(r.consumed[2], 0)
        XCTAssertEqual(r.consumed.reduce(0, +), 30, accuracy: 1e-9)
        XCTAssertEqual(r.rowBranch, [.labelScaled, .labelScaled, .noRemainder])
        XCTAssertEqual(r.plateBranch, .labelScaled)
        XCTAssertNotNil(r.warnings[0])
        XCTAssertNotNil(r.warnings[1])
        XCTAssertNil(r.warnings[2], "the free row is not what the user should fix")
        XCTAssertEqual(r.remainder, -24, accuracy: 1e-9)
    }

    func testAllLabelPlateScalesToTheScaleTotal() {
        let two = [comp("zz-test-oreo"), comp("zz-test-chips")]
        let up = split(two, [label(34), label(20)], total: 60)
        XCTAssertEqual(up.consumed[0], 37.7778, accuracy: 1e-4)
        XCTAssertEqual(up.consumed[1], 22.2222, accuracy: 1e-4)
        XCTAssertEqual(up.warnings, [nil, nil], "scaling up to the scale is the all-branded rule, not an error")
        XCTAssertEqual(up.rowBranch, [.labelScaled, .labelScaled])

        let exact = split(two, [label(34), label(20)], total: 54)
        XCTAssertEqual(exact.consumed, [34, 20])
        XCTAssertEqual(exact.rowBranch, [.labelFixed, .labelFixed])

        let down = split(two, [label(34), label(20)], total: 40)
        XCTAssertEqual(down.consumed[0], 25.1852, accuracy: 1e-4)
        XCTAssertEqual(down.consumed[1], 14.8148, accuracy: 1e-4)
        XCTAssertNotNil(down.warnings[0])
        XCTAssertNotNil(down.warnings[1])

        let one = split([comp("zz-test-oreo")], [label(34)], total: 158)
        XCTAssertEqual(one.consumed, [158])
    }

    func testAllLabelNothingEatenSplitsByServedLabelGrams() {
        let two = [comp("zz-test-oreo"), comp("zz-test-chips")]
        let zero = { (served: Double?) in
            WeightedRowInput(pin: .label(LabelPin(perPieceGrams: 10, unit: "piece", piecesEaten: 0, source: .counted)),
                             labelServedGrams: served)
        }
        let r = split(two, [zero(34), zero(20)], total: 10)
        XCTAssertEqual(r.consumed[0], 6.2963, accuracy: 1e-4)
        XCTAssertEqual(r.consumed[1], 3.7037, accuracy: 1e-4)
        XCTAssertNotNil(r.warnings[0])
        XCTAssertNotNil(r.warnings[1])
        let noServed = split(two, [zero(nil), zero(nil)], total: 10)
        XCTAssertEqual(noServed.consumed, [5, 5])
    }

    func testUserPinsAreNeverRescaled() {
        let three = [comp("zz-test-apple"), comp("zz-test-oreo"), comp("zz-test-rice")]
        let user = WeightedRowInput(pin: .user(grams: 100))
        let r = split(three, [user, label(34), WeightedRowInput()], total: 158)
        XCTAssertEqual(r.consumed, [100, 34, 24])
        XCTAssertEqual(r.rowBranch, [.userSet, .labelFixed, .volumeProportional])

        let tight = split(three, [user, label(34), WeightedRowInput()], total: 120)
        XCTAssertEqual(tight.consumed[0], 100)
        XCTAssertEqual(tight.consumed[1], 20, accuracy: 1e-9)
        XCTAssertEqual(tight.consumed[2], 0)
        XCTAssertNotNil(tight.warnings[1])
        XCTAssertNil(tight.warnings[0])

        let noFree = split(Array(three.prefix(2)), [user, label(34)], total: 158)
        XCTAssertEqual(noFree.consumed[0], 100)
        XCTAssertEqual(noFree.consumed[1], 58, accuracy: 1e-9)
        XCTAssertEqual(noFree.rowBranch, [.userSet, .labelScaled])

        let over = split([three[0], three[2]], [WeightedRowInput(pin: .user(grams: 200)), WeightedRowInput()],
                         total: 158)
        XCTAssertEqual(over.consumed, [158, 0])
        XCTAssertNotNil(over.warnings[0])
        XCTAssertEqual(over.consumed.reduce(0, +), 158, accuracy: 1e-9)
    }

    func testUnusablePinsFallBackToTheStandardSplit() {
        let two = [comp("zz-test-oreo"), comp("zz-test-apple")]
        let standard = split(two, [], total: 158)
        for pin in [
            RowPin.label(LabelPin(perPieceGrams: 10, unit: "x", piecesEaten: .nan, source: .counted)),
            .label(LabelPin(perPieceGrams: 0, unit: "x", piecesEaten: 3, source: .counted)),
            .label(LabelPin(perPieceGrams: 10, unit: "x", piecesEaten: -1, source: .counted)),
            .label(LabelPin(perPieceGrams: .infinity, unit: "x", piecesEaten: 1, source: .counted)),
            .user(grams: .nan),
        ] {
            let r = split(two, [WeightedRowInput(pin: pin)], total: 158)
            XCTAssertEqual(r.consumed, standard.consumed, "\(pin)")
            XCTAssertEqual(r.plateBranch, standard.plateBranch, "\(pin)")
        }
        let negative = split(two, [WeightedRowInput(pin: .user(grams: -5))], total: 158)
        XCTAssertEqual(negative.consumed, [0, 158])
    }

    func testServedRules() {
        let before = [comp("zz-test-apple", volume: 206.1, density: 0.82), comp("zz-test-oreo", volume: 45)]
        let after = [vm.canonicalKey("zz-test-apple"): 98.0]
        let rows = [WeightedRowInput(), WeightedRowInput(pin: .free, labelServedGrams: 34)]
        let scanned = split(before, rows, total: 158, after: after)
        XCTAssertEqual(scanned.served[0], 206.1 * 0.82, "volume × prior, bit for bit")
        XCTAssertEqual(scanned.served[1], 34, "the label's count × grams per piece")
        for state in [WeightedAfterState.declaredFinished, .scanned] {
            let finished = split(before, rows, total: 158, after: state == .scanned ? [:] : after, state: state)
            XCTAssertEqual(finished.served, finished.consumed, "\(state): a finished plate has no leftovers")
        }
        let failed = split(before, rows, total: 158, after: [:], state: .scanFailed)
        XCTAssertEqual(failed.served[0], 206.1 * 0.82, "a failed after scan is not a finished plate")
    }

    func testLabelPinRulesTable() {
        let a = (perPiece: 10.0, unit: "piece", before: 3.0, after: nil as Double?)
        func pin(_ anchor: (perPiece: Double, unit: String, before: Double, after: Double?) = a,
                 present: Bool = true, state: WeightedAfterState = .scanned,
                 v: Double = 100, va: Double = 40) -> LabelPin? {
            ConsumedViewModel.labelPin(anchor: anchor, presentAfter: present, afterState: state,
                                       volume: v, volumeAfter: va)
        }
        XCTAssertEqual(pin(state: .declaredFinished)?.piecesEaten, 3)
        XCTAssertEqual(pin(state: .declaredFinished)?.source, .declaredFinished)
        XCTAssertNil(pin(state: .scanFailed), "no after volumes: nothing says what was left")
        XCTAssertEqual(pin(present: false)?.piecesEaten, 3)
        XCTAssertEqual(pin(present: false)?.source, .absentAfter)
        XCTAssertEqual(pin((10, "piece", 3, 1))?.piecesEaten, 2)
        XCTAssertEqual(pin((10, "piece", 3, 1))?.source, .counted)
        XCTAssertEqual(pin((10, "piece", 3, 5))?.piecesEaten, 0, "more left than served is none eaten")
        XCTAssertEqual(pin()?.piecesEaten ?? 0, 1.8, accuracy: 1e-12)
        XCTAssertEqual(pin()?.source, .volumeFraction)
        XCTAssertNil(pin(v: 0))
        XCTAssertNil(pin(va: .nan))
        XCTAssertEqual(pin(va: 150)?.piecesEaten, 0)
        XCTAssertEqual(pin((10, "piece", 3, .nan))?.source, .volumeFraction, "a non-finite count is uncounted")
        XCTAssertNil(pin((0, "piece", 3, nil)))
        XCTAssertNil(pin((10, "piece", 0, nil)))
    }

    func testWeightedSplitAlwaysHonoursTheScaleTotal() {
        let three = [comp("zz-test-oreo"), comp("zz-test-apple"), comp("zz-test-rice")]
        let after = [vm.canonicalKey("zz-test-apple"): 50.0, vm.canonicalKey("zz-test-rice"): 100.0]
        let free = WeightedRowInput()
        let rowSets: [[WeightedRowInput]] = [
            [], [free, free, free], [label(34), free, free], [free, label(20), free], [label(200), free, free],
            [label(34), label(28), free], [label(34), label(28), label(10)],
            [label(0, pieces: 0), label(0, pieces: 0), label(0, pieces: 0)],
            [WeightedRowInput(pin: .label(LabelPin(perPieceGrams: 10, unit: "x", piecesEaten: .nan, source: .counted))),
             free, free],
            [WeightedRowInput(pin: .user(grams: 100)), free, free],
            [WeightedRowInput(pin: .user(grams: 100)), label(34), free],
            [WeightedRowInput(pin: .user(grams: 200)), free, free],
            [WeightedRowInput(pin: .user(grams: .nan)), free, free],
            [WeightedRowInput(pin: .user(grams: 50)), WeightedRowInput(pin: .user(grams: 50)),
             WeightedRowInput(pin: .user(grams: 50))],
        ]
        for afterVolumes in [[:], after] {
            for fused in [nil, [75, 25, 10]] as [[Double]?] {
                for (k, rows) in rowSets.enumerated() {
                    let r = split(three, rows, total: 158, after: afterVolumes, fused: fused)
                    XCTAssertEqual(r.consumed.reduce(0, +), 158, accuracy: 1e-9, "rows \(k)")
                    XCTAssertTrue(r.consumed.allSatisfy { $0.isFinite && $0 >= 0 }, "rows \(k)")
                    XCTAssertTrue(r.served.allSatisfy { $0.isFinite && $0 >= 0 }, "rows \(k)")
                    XCTAssertEqual(r.rowBranch.count, 3)
                }
            }
        }
    }
}
