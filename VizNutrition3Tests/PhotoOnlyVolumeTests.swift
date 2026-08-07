import XCTest
import simd
@testable import VizNutrition3

/// The photo-only volume correction, end to end at the estimator level: a base
/// plane locked below the true support adds footprint × offset phantom volume;
/// re-integrating from the corrected base recovers the analytic value. Also
/// pins the no-scale consumed path's volume selector.
final class PhotoOnlyVolumeTests: XCTestCase {

    private let estimator = TopSideVolume(sliceCount: 60)

    /// Box top face a×b at height h (what a top-down scan sees).
    private func boxCloud(a: Float, b: Float, h: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        var x = -a / 2
        while x <= a / 2 {
            var z = -b / 2
            while z <= b / 2 {
                pts.append(ColoredPoint(position: SIMD3<Float>(x, h, z), color: .zero))
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    /// Full sphere resting on the table (centre at height r) — the overhang case.
    private func sphereOnTableCloud(r: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho2 = x * x + z * z
                if rho2 <= r * r {
                    let dy = (r * r - rho2).squareRoot()
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, r + dy, z), color: .zero))
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, r - dy, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    func testLowBaseOverReadsBoxAndCorrectedBaseRecovers() {
        // 6×4×5 cm box = 120 cm³. A base 3 cm too low adds ~a·b·3 = 72 cm³.
        let cloud = boxCloud(a: 0.06, b: 0.04, h: 0.05)
        let analytic = 120.0

        let corrected = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3
        let overRead = estimator.computeVolume(from: cloud, baseY: -0.03).volumeCM3

        XCTAssertEqual(corrected, analytic, accuracy: analytic * 0.25)
        XCTAssertGreaterThan(overRead, corrected * 1.4,
                             "a 3 cm-low base must inflate the box volume by ~60%")
    }

    func testLowBaseOverReadsSphereAndCorrectedBaseRecovers() {
        // r = 3.5 cm sphere = 4/3·π·r³ ≈ 179.6 cm³.
        let r: Float = 0.035
        let cloud = sphereOnTableCloud(r: r)
        let analytic = Double(4.0 / 3.0 * .pi * pow(Double(r), 3)) * 1_000_000

        let corrected = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3
        let overRead = estimator.computeVolume(from: cloud, baseY: -0.03).volumeCM3

        XCTAssertEqual(corrected, analytic, accuracy: analytic * 0.30)
        XCTAssertGreaterThan(overRead, corrected * 1.25,
                             "a 3 cm-low base must inflate the sphere volume substantially")
    }

    // MARK: - No-scale consumed path volume selector

    @MainActor
    func testVolumeConsumedMassesUsesSelectorVolume() {
        let comp = FoodComponentResult(
            food: FoodIdentification(
                name: "zz-test-selector",
                normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                isGranular: false
            ),
            volumeCM3: 200,
            densityEntry: DensityEntry(
                name: "zz-test-selector",
                density_mean: 1.0,
                density_min: 0.8,
                density_max: 1.2,
                variance: 0.01,
                algorithm: "voxel",
                aliases: nil
            ),
            volumeCM3PhotoOnly: 120
        )
        let vm = ConsumedViewModel()

        // Default selector: legacy volume — the weighted path's view.
        let legacy = vm.volumeConsumedMasses(before: [comp], afterVolByKey: [:])
        XCTAssertEqual(legacy[0], 200, accuracy: 1e-9)

        // The PRODUCTION selector, both branches — pins that compute()'s
        // usesScale branch reads legacy volume and the no-scale branch reads
        // the support-base volume. Flipping the ternary in volumeSelector
        // fails both assertions.
        XCTAssertEqual(ConsumedViewModel.volumeSelector(usesScale: true)(comp), 200, accuracy: 1e-9)
        XCTAssertEqual(ConsumedViewModel.volumeSelector(usesScale: false)(comp), 120, accuracy: 1e-9)

        let photo = vm.volumeConsumedMasses(
            before: [comp], afterVolByKey: [:],
            volumeOf: ConsumedViewModel.volumeSelector(usesScale: false)
        )
        XCTAssertEqual(photo[0], 120, accuracy: 1e-9)
    }

    // MARK: - Fused before/after differencing (no-scale consumed flow)

    @MainActor
    func testFusedConsumedMassesDifferencePerKey() {
        let vm = ConsumedViewModel()
        let masses = vm.fusedConsumedMasses(
            beforeMasses: [200, 100],
            beforeKeys: ["curry", "rice"],
            afterMassByKey: ["curry": 50]   // rice finished
        )
        XCTAssertEqual(masses[0], 150, accuracy: 1e-9)
        XCTAssertEqual(masses[1], 100, accuracy: 1e-9)
    }

    @MainActor
    func testFusedConsumedMassesClampNegativeToZero() {
        // After scan fused heavier than before (registration/LLM noise) must
        // not produce negative consumed mass.
        let vm = ConsumedViewModel()
        let masses = vm.fusedConsumedMasses(
            beforeMasses: [80],
            beforeKeys: ["soup"],
            afterMassByKey: ["soup": 120]
        )
        XCTAssertEqual(masses[0], 0, accuracy: 1e-9)
    }

    @MainActor
    func testFusedConsumedMassesSharedKeySubtractsAggregate() {
        // Two before-items with the same canonical key both subtract the same
        // aggregated after mass — mirrors afterMassByKey accumulation.
        let vm = ConsumedViewModel()
        let masses = vm.fusedConsumedMasses(
            beforeMasses: [60, 40],
            beforeKeys: ["egg", "egg"],
            afterMassByKey: ["egg": 30]
        )
        XCTAssertEqual(masses[0], 30, accuracy: 1e-9)
        XCTAssertEqual(masses[1], 10, accuracy: 1e-9)
    }

    @MainActor
    func testSelectorFallsBackToLegacyWhenNoPhotoVolume() {
        let comp = FoodComponentResult(
            food: FoodIdentification(
                name: "zz-test-fallback",
                normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                isGranular: false
            ),
            volumeCM3: 90,
            densityEntry: nil
        )
        XCTAssertEqual(ConsumedViewModel.volumeSelector(usesScale: false)(comp), 90, accuracy: 1e-9)
    }

    // MARK: - H2 fused weights in the weighted consumed split

    @MainActor
    func testAttributeUsesFusedWeightsForProportionalSplit() {
        // Scale total 100 g. Volumes alone would split 50/50 (equal V×ρ), but
        // the fused weights say 3:1 — the H2 split must follow the fusion.
        let vm = ConsumedViewModel()
        let comp = { (name: String) -> FoodComponentResult in
            FoodComponentResult(
                food: FoodIdentification(
                    name: name,
                    normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                    isGranular: false),
                volumeCM3: 100,
                densityEntry: nil)
        }
        let result = vm.attribute(before: [comp("a"), comp("b")], afterVolByKey: [:],
                                  consumedMass: 100, hybrid: false,
                                  fusedWeights: [75, 25])
        XCTAssertEqual(result.consumedMasses[0], 75, accuracy: 1e-9)
        XCTAssertEqual(result.consumedMasses[1], 25, accuracy: 1e-9)
    }

    @MainActor
    func testAttributeIgnoresDegenerateFusedWeights() {
        // Zero-sum or wrong-length fused weights must fall back to volumes.
        let vm = ConsumedViewModel()
        let comp = { (name: String) -> FoodComponentResult in
            FoodComponentResult(
                food: FoodIdentification(
                    name: name,
                    normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                    isGranular: false),
                volumeCM3: 100,
                densityEntry: nil)
        }
        let zero = vm.attribute(before: [comp("a"), comp("b")], afterVolByKey: [:],
                                consumedMass: 100, hybrid: false, fusedWeights: [0, 0])
        XCTAssertEqual(zero.consumedMasses[0], 50, accuracy: 1e-9)
        let short = vm.attribute(before: [comp("a"), comp("b")], afterVolByKey: [:],
                                 consumedMass: 100, hybrid: false, fusedWeights: [75])
        XCTAssertEqual(short.consumedMasses[0], 50, accuracy: 1e-9)
    }

    // MARK: - Slab bound on the local-support correction

    func testSlabBoundFloorsArtifactLoss() {
        // Raw 70 cm³, footprint 20 cm², base raised 12 mm → the raise can
        // remove at most 20 cm² × 1.2 cm × 1.2 slack = 28.8 cm³. A
        // re-integration that came back with 23 cm³ (the 07/31 cherries
        // artifact) lost 47 — floor it at 41.2.
        let v = MealAnalyzer.slabBoundedPhotoVolume(
            photoVolume: 23, rawVolume: 70, footprintCellCM2: 20, raisedM: 0.012)
        // Float(0.012) → Double carries ~1e-7 of representation error.
        XCTAssertEqual(v, 70 - 20 * 0.012 * 100 * 1.2, accuracy: 1e-5)   // 41.2
    }

    func testSlabBoundInertOnPlausibleCorrection() {
        // Correction within the slab budget passes through untouched.
        let v = MealAnalyzer.slabBoundedPhotoVolume(
            photoVolume: 100, rawVolume: 120, footprintCellCM2: 30, raisedM: 0.010)
        XCTAssertEqual(v, 100, accuracy: 1e-9)
    }

    func testSlabBoundKeepsShrinkOnlyUpperClamp() {
        // Estimator flip reading HIGHER than raw still clamps down to raw.
        let v = MealAnalyzer.slabBoundedPhotoVolume(
            photoVolume: 130, rawVolume: 120, footprintCellCM2: 30, raisedM: 0.010)
        XCTAssertEqual(v, 120, accuracy: 1e-9)
    }

    func testSlabBoundNeverBelowFloorConstant() {
        // Tiny raw + huge slab: floor stays at the 0.1 cm³ measurement floor.
        let v = MealAnalyzer.slabBoundedPhotoVolume(
            photoVolume: 0.05, rawVolume: 5, footprintCellCM2: 100, raisedM: 0.04)
        XCTAssertEqual(v, 0.1, accuracy: 1e-9)
    }

    func testFootprintAreaMatchesBoxCloud() {
        // 6×4 cm box top face on a 1 cm grid: 24 cells when aligned, up to 35
        // when edges straddle cell borders.
        let area = MealAnalyzer.footprintAreaCM2(of: boxCloud(a: 0.06, b: 0.04, h: 0.05))
        XCTAssertGreaterThanOrEqual(area, 23.9)
        XCTAssertLessThanOrEqual(area, 35.1)
    }
}
