import XCTest
@testable import VizNutrition3

/// Pins `PhotoOnlyFusion` to the validated Python implementation
/// (scripts/simulate_photoonly_fusion.py). The golden vectors below are that
/// script's output — regenerate them there if the constants ever change, never
/// by hand.
final class PhotoOnlyFusionTests: XCTestCase {

    private func item(v: Double, rho: Double, measured: Bool = true, llm: Double?) -> PhotoOnlyFusion.ItemInput {
        PhotoOnlyFusion.ItemInput(volumeCM3: v, densityMean: rho, volumeMeasured: measured, llmGrams: llm)
    }

    private func assertMass(_ out: PhotoOnlyFusion.ItemOutput, _ expected: Double,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(out.massGrams, expected, accuracy: max(abs(expected) * 1e-6, 1e-9),
                       file: file, line: line)
    }

    // MARK: - Golden vectors (Python harness output)

    func testGoldenBrokenBaseTwoItems() {
        let out = PhotoOnlyFusion.fuse(items: [
            item(v: 216, rho: 0.62, llm: 30),
            item(v: 148, rho: 0.93, llm: 40),
        ])
        assertMass(out[0], 36.381222)
        XCTAssertTrue(out[0].lowConfidence)
        XCTAssertTrue(out[0].usedLLM)
        assertMass(out[1], 40.0)
        XCTAssertFalse(out[1].lowConfidence)
    }

    func testGoldenGoodBaseTwoItems() {
        let out = PhotoOnlyFusion.fuse(items: [
            item(v: 61, rho: 0.89, llm: 50),
            item(v: 86, rho: 0.81, llm: 65),
        ])
        assertMass(out[0], 50.0)
        XCTAssertFalse(out[0].lowConfidence)
        assertMass(out[1], 65.691730)
        XCTAssertFalse(out[1].lowConfidence)
    }

    func testGoldenSingleItemNoBias() {
        let out = PhotoOnlyFusion.fuse(items: [item(v: 184, rho: 1.03, llm: 45)])
        assertMass(out[0], 62.840061)
        XCTAssertTrue(out[0].lowConfidence)
    }

    func testGoldenNilLLMFallsBackToGeometryExactly() {
        let out = PhotoOnlyFusion.fuse(items: [
            item(v: 120, rho: 0.95, llm: nil),
            item(v: 80, rho: 1.00, llm: 90),
        ])
        // Item without an LLM estimate: exactly today's math, no fusion residue.
        XCTAssertEqual(out[0].massGrams, 120 * 0.95, accuracy: 1e-12)
        XCTAssertFalse(out[0].usedLLM)
        XCTAssertFalse(out[0].lowConfidence)
        assertMass(out[1], 80.796423)
    }

    func testGoldenUnmeasuredUsesLLM() {
        let out = PhotoOnlyFusion.fuse(items: [
            item(v: 100, rho: 0.90, measured: false, llm: 55),
            item(v: 150, rho: 0.95, llm: 140),
            item(v: 200, rho: 1.00, llm: 185),
        ])
        assertMass(out[0], 55.0)          // LLM straight through
        XCTAssertTrue(out[0].lowConfidence)
        XCTAssertTrue(out[0].usedLLM)
        assertMass(out[1], 140.0)
        assertMass(out[2], 196.297079)
    }

    func testGoldenBiasFloorClamp() {
        // Bias would erase these volumes entirely; the 0.2·V floor keeps a
        // geometry remnant so the blend can't divide by zero.
        let out = PhotoOnlyFusion.fuse(items: [
            item(v: 100, rho: 1.0, llm: 10),
            item(v: 110, rho: 1.0, llm: 12),
        ])
        assertMass(out[0], 11.746620)
        XCTAssertTrue(out[0].lowConfidence)
        assertMass(out[1], 13.813952)
        XCTAssertTrue(out[1].lowConfidence)
    }

    // MARK: - Volume plausibility (density-max check)

    /// Real 07/31 regression: cherries measured 23 cm³ for 40.7 g of fruit. The
    /// ratio gate passed (r = 0.66) because the density prior scaled geometry
    /// and the portion estimate together, so the item resolved 43% light.
    func testImplausiblySmallVolumeDistrustsGeometry() {
        let unchecked = PhotoOnlyFusion.fuse(items: [item(v: 23, rho: 1.0, llm: 35)])[0]
        XCTAssertFalse(unchecked.lowConfidence, "ratio gate alone waves this through")

        let checked = PhotoOnlyFusion.fuse(items: [
            PhotoOnlyFusion.ItemInput(volumeCM3: 23, densityMean: 1.0, volumeMeasured: true,
                                      llmGrams: 35, densityMax: 1.05)
        ])[0]
        // 35 g cannot fit in 23 cm³ at any food density (1.52 g/cm³), so
        // geometry loses the tight prior and the blend leans on the portion
        // estimate (sigma-bad, NOT an outright takeover — the takeover variant
        // measured worse on the full 07/31 replay). Golden vector from the
        // Python harness.
        assertMass(checked, 31.748289)
        XCTAssertTrue(checked.lowConfidence)
        XCTAssertGreaterThan(checked.massGrams, unchecked.massGrams)
        XCTAssertLessThan(abs(checked.massGrams - 35), abs(unchecked.massGrams - 35))
    }

    func testPlausibleVolumeIsUnaffectedByDensityMax() {
        // Same food, an honest volume: adding the bound must change nothing.
        let without = PhotoOnlyFusion.fuse(items: [item(v: 40, rho: 1.0, llm: 38)])[0]
        let with = PhotoOnlyFusion.fuse(items: [
            PhotoOnlyFusion.ItemInput(volumeCM3: 40, densityMean: 1.0, volumeMeasured: true,
                                      llmGrams: 38, densityMax: 1.05)
        ])[0]
        XCTAssertEqual(with.massGrams, without.massGrams, accuracy: 1e-12)
        XCTAssertEqual(with.lowConfidence, without.lowConfidence)
    }

    func testNilDensityMaxKeepsLegacyBehaviourExactly() {
        // Every golden vector above omits densityMax; the check must be inert.
        let a = PhotoOnlyFusion.fuse(items: [item(v: 216, rho: 0.62, llm: 30),
                                             item(v: 148, rho: 0.93, llm: 40)])
        assertMass(a[0], 36.381222)
        assertMass(a[1], 40.0)
    }

    // MARK: - Gate boundaries

    func testGateBoundariesInclusive() {
        // Single items (no bias): r = g_geom / llm exactly at each edge passes.
        let atLow = PhotoOnlyFusion.fuse(items: [item(v: 60, rho: 1.0, llm: 100)])[0]   // r = 0.6
        XCTAssertFalse(atLow.lowConfidence)
        let atHigh = PhotoOnlyFusion.fuse(items: [item(v: 160, rho: 1.0, llm: 100)])[0] // r = 1.6
        XCTAssertFalse(atHigh.lowConfidence)
        let below = PhotoOnlyFusion.fuse(items: [item(v: 59, rho: 1.0, llm: 100)])[0]   // r = 0.59
        XCTAssertTrue(below.lowConfidence)
        let above = PhotoOnlyFusion.fuse(items: [item(v: 161, rho: 1.0, llm: 100)])[0]  // r = 1.61
        XCTAssertTrue(above.lowConfidence)
    }

    func testGatePassWeightsGeometryOverLLM() {
        // Inside the gate σ_geom (0.10) ≪ σ_llm (0.33): the blend must sit much
        // closer to the geometric mass than to the LLM's.
        let out = PhotoOnlyFusion.fuse(items: [item(v: 100, rho: 1.0, llm: 120)])[0]
        XCTAssertEqual(out.massGrams, 101.7, accuracy: 1.0)
    }

    func testBiasNeedsTwoDualSignalItems() {
        // A single dual-signal item with a NONZERO delta (V − llm/ρ = +50):
        // the ≥2-item guard must forbid inferring a bias from it, so g_geom
        // stays 200 (r = 1.33, in-gate) and the blend is 195.219013. If the
        // guard were weakened to ≥1, bias 50 would shrink g_geom to 150
        // (r = 1.0) and the mass would collapse to exactly 150 — detectably
        // different.
        let single = PhotoOnlyFusion.fuse(items: [item(v: 200, rho: 1.0, llm: 150)])[0]
        assertMass(single, 195.219013)
        XCTAssertFalse(single.lowConfidence)
    }

    // MARK: - H2 allocation (fusion split × scale total)

    func testAllocateGoldenBrokenBaseToNinetyGrams() {
        // Golden vector from the Python harness: brokenBaseTwoItems fused
        // masses (36.381222, 40.0) rescaled to a 90 g scale reading.
        let out = PhotoOnlyFusion.allocate(items: [
            item(v: 216, rho: 0.62, llm: 30),
            item(v: 148, rho: 0.93, llm: 40),
        ], totalWeightGrams: 90)!
        assertMass(out[0], 42.867997)
        assertMass(out[1], 47.132003)
        XCTAssertEqual(out[0].massGrams + out[1].massGrams, 90, accuracy: 1e-9,
                       "the scale total must be honored exactly")
        XCTAssertTrue(out[0].lowConfidence)   // fusion flags survive the rescale
        XCTAssertFalse(out[1].lowConfidence)
    }

    func testAllocatePreservesFusedRatios() {
        let inputs = [item(v: 100, rho: 1.0, llm: 80), item(v: 200, rho: 1.0, llm: 210)]
        let fused = PhotoOnlyFusion.fuse(items: inputs)
        let alloc = PhotoOnlyFusion.allocate(items: inputs, totalWeightGrams: 500)!
        XCTAssertEqual(alloc[0].massGrams / alloc[1].massGrams,
                       fused[0].massGrams / fused[1].massGrams, accuracy: 1e-9)
    }

    func testAllocateNilWithoutAnyLLMSignal() {
        // Pure-geometry ratios are the Bayesian optimizer's job (density
        // bands); allocate must refuse rather than offer a worse split.
        XCTAssertNil(PhotoOnlyFusion.allocate(items: [
            item(v: 100, rho: 1.0, llm: nil),
            item(v: 50, rho: 0.8, llm: nil),
        ], totalWeightGrams: 120))
    }

    func testAllocateNilOnDegenerateWeight() {
        XCTAssertNil(PhotoOnlyFusion.allocate(items: [item(v: 100, rho: 1.0, llm: 90)],
                                              totalWeightGrams: 0))
        XCTAssertNil(PhotoOnlyFusion.allocate(items: [], totalWeightGrams: 100))
    }

    func testAllNilLLMMatchesLegacyPath() {
        let out = PhotoOnlyFusion.fuse(items: [
            item(v: 300, rho: 0.8, llm: nil),
            item(v: 50, rho: 1.1, measured: false, llm: nil),
        ])
        XCTAssertEqual(out[0].massGrams, 240, accuracy: 1e-12)
        XCTAssertFalse(out[0].lowConfidence)
        XCTAssertEqual(out[1].massGrams, 55, accuracy: 1e-12)
        XCTAssertTrue(out[1].lowConfidence)   // unmeasured volume stays flagged
        XCTAssertFalse(out.contains { $0.usedLLM })
    }
}
