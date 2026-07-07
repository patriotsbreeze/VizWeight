import XCTest
@testable import VizNutrition3

/// Pins the optimizer's core guarantees: mass conservation against the scale
/// weight, discrepancy flowing to the high-uncertainty item, box-constraint
/// pinning, and degenerate-input handling.
final class BayesianOptimizerTests: XCTestCase {

    private let optimizer = BayesianOptimizer()

    private func input(
        _ name: String,
        volume: Double,
        prior: Double,
        min: Double,
        max: Double,
        sigma: Double
    ) -> OptimizationInput {
        OptimizationInput(
            foodName: name,
            volumeCM3: volume,
            densityPrior: prior,
            densityMin: min,
            densityMax: max,
            densitySigma: sigma
        )
    }

    // MARK: - Single ingredient

    func testSingleItemGetsFullScaleWeight() {
        let results = optimizer.optimize(
            inputs: [input("rice", volume: 200, prior: 0.73, min: 0.65, max: 0.85, sigma: 0.04)],
            targetWeightGrams: 150
        )
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].resolvedMassGrams, 150, accuracy: 1e-9)
        XCTAssertEqual(results[0].adjustedDensity, 0.75, accuracy: 1e-9)  // 150/200 within bounds
        XCTAssertFalse(results[0].densityClamped)
    }

    func testSingleItemImplausibleDensityIsClampedAndFlagged() {
        // 100 cm³ claimed to weigh 200 g → implied 2.0 g/cm³, far above max.
        let results = optimizer.optimize(
            inputs: [input("chicken", volume: 100, prior: 0.9, min: 0.7, max: 1.1, sigma: 0.05)],
            targetWeightGrams: 200
        )
        XCTAssertEqual(results[0].resolvedMassGrams, 200, accuracy: 1e-9)  // scale is ground truth
        XCTAssertEqual(results[0].adjustedDensity, 1.1, accuracy: 1e-9)
        XCTAssertTrue(results[0].densityClamped)
    }

    // MARK: - Multi ingredient

    func testMassConservation() {
        let results = optimizer.optimize(
            inputs: [
                input("chicken", volume: 200, prior: 1.02, min: 0.96, max: 1.08, sigma: 0.02),
                input("salad", volume: 400, prior: 0.25, min: 0.10, max: 0.65, sigma: 0.18)
            ],
            targetWeightGrams: 349
        )
        let total = results.reduce(0.0) { $0 + $1.resolvedMassGrams }
        XCTAssertEqual(total, 349, accuracy: 1e-6)
    }

    func testExcessWeightFlowsToHighUncertaintyItem() {
        // Volumetric prediction: chicken 204 g + salad 100 g = 304 g.
        // Scale says 349 g. The 45 g excess should land almost entirely on the
        // salad (σ 0.18) not the chicken (σ 0.02) — this is the hidden-dressing case.
        let results = optimizer.optimize(
            inputs: [
                input("chicken", volume: 200, prior: 1.02, min: 0.96, max: 1.08, sigma: 0.02),
                input("salad", volume: 400, prior: 0.25, min: 0.10, max: 0.65, sigma: 0.18)
            ],
            targetWeightGrams: 349
        )
        let chickenGain = results[0].resolvedMassGrams - 204
        let saladGain = results[1].resolvedMassGrams - 100
        XCTAssertGreaterThan(saladGain, 40, "high-σ salad should absorb most of the 45 g excess")
        XCTAssertLessThan(chickenGain, 2, "low-σ chicken should barely move")
        XCTAssertFalse(results[0].densityClamped)
        XCTAssertFalse(results[1].densityClamped)
        // Densities stay in bounds.
        XCTAssertLessThanOrEqual(results[1].adjustedDensity, 0.65)
        XCTAssertGreaterThanOrEqual(results[1].adjustedDensity, 0.10)
    }

    func testBoundViolatorIsPinnedAndRestReSolved() {
        // Symmetric solution would need ρ = 1.3 each; A's max is 1.02 so it pins
        // there and B absorbs the remainder (ρ_B = 1.58, inside its wide bounds).
        let results = optimizer.optimize(
            inputs: [
                input("A", volume: 100, prior: 1.0, min: 0.98, max: 1.02, sigma: 0.05),
                input("B", volume: 100, prior: 1.0, min: 0.50, max: 2.00, sigma: 0.05)
            ],
            targetWeightGrams: 260
        )
        XCTAssertEqual(results[0].adjustedDensity, 1.02, accuracy: 1e-6)
        XCTAssertTrue(results[0].densityClamped)
        XCTAssertEqual(results[1].adjustedDensity, 1.58, accuracy: 1e-6)
        XCTAssertFalse(results[1].densityClamped)
        let total = results.reduce(0.0) { $0 + $1.resolvedMassGrams }
        XCTAssertEqual(total, 260, accuracy: 1e-6)
    }

    func testAllPinnedStillConservesMassByRescaling() {
        // Weight so extreme both items pin at max; the final rescale must still
        // return exactly the scale weight (scale beats density plausibility).
        let results = optimizer.optimize(
            inputs: [
                input("A", volume: 100, prior: 1.0, min: 0.98, max: 1.02, sigma: 0.05),
                input("B", volume: 100, prior: 1.0, min: 0.90, max: 1.10, sigma: 0.05)
            ],
            targetWeightGrams: 400
        )
        let total = results.reduce(0.0) { $0 + $1.resolvedMassGrams }
        XCTAssertEqual(total, 400, accuracy: 1e-6)
        XCTAssertTrue(results.allSatisfy { $0.densityClamped })
    }

    func testZeroVolumeItemGetsNoMass() {
        let results = optimizer.optimize(
            inputs: [
                input("steak", volume: 150, prior: 1.05, min: 0.95, max: 1.15, sigma: 0.05),
                input("ghost", volume: 0, prior: 0.9, min: 0.5, max: 1.2, sigma: 0.15)
            ],
            targetWeightGrams: 160
        )
        XCTAssertEqual(results[0].resolvedMassGrams, 160, accuracy: 1e-6)
        XCTAssertEqual(results[1].resolvedMassGrams, 0, accuracy: 1e-6)
    }

    func testAllZeroVolumesFallBackToEqualShare() {
        let results = optimizer.optimize(
            inputs: [
                input("A", volume: 0, prior: 1.0, min: 0.5, max: 1.5, sigma: 0.1),
                input("B", volume: 0, prior: 1.0, min: 0.5, max: 1.5, sigma: 0.1)
            ],
            targetWeightGrams: 300
        )
        XCTAssertEqual(results[0].resolvedMassGrams, 150, accuracy: 1e-9)
        XCTAssertEqual(results[1].resolvedMassGrams, 150, accuracy: 1e-9)
    }

    func testEmptyInputs() {
        XCTAssertTrue(optimizer.optimize(inputs: [], targetWeightGrams: 100).isEmpty)
    }
}
