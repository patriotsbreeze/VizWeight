import XCTest
import simd
@testable import VizNutrition3

/// Pins `PointCloudProcessor.detectLocalSupportY` — the per-item support-base
/// search behind the photo-only volume correction. The failure it must fix: a
/// global table plane locked 2–3 cm below the true support (dark reflective
/// counter under a raised plate) adds footprint × offset phantom volume to
/// every item. The invariants it must keep: raise-only, dead-zone no-op on
/// correct-base scans, and never above the item's own floor.
final class LocalSupportBaseTests: XCTestCase {

    private let processor = PointCloudProcessor()

    /// Horizontal grid of points at height `y` covering [x0,x1]×[z0,z1],
    /// skipping any point inside `hole` radius of the origin (a plate occludes
    /// the table beneath it).
    private func plane(y: Float, x0: Float, x1: Float, z0: Float, z1: Float,
                       holeRadius: Float = 0, step: Float = 0.005) -> [ColoredPoint] {
        var pts: [ColoredPoint] = []
        var x = x0
        while x <= x1 {
            var z = z0
            while z <= z1 {
                if holeRadius <= 0 || (x * x + z * z).squareRoot() > holeRadius {
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return pts
    }

    /// Disk of points at height `y` with radius `r` (a plate surface).
    private func disk(y: Float, r: Float, step: Float = 0.005) -> [ColoredPoint] {
        var pts: [ColoredPoint] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                if (x * x + z * z).squareRoot() <= r {
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return pts
    }

    /// Hollow box shell (walls + top) with square footprint `half`×2 centred at
    /// the origin, from `yBottom` to `yTop` — a food item whose lowest visible
    /// points sit at its contact height.
    private func boxShell(half: Float, yBottom: Float, yTop: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        // Top face.
        var x = -half
        while x <= half {
            var z = -half
            while z <= half {
                pts.append(ColoredPoint(position: SIMD3<Float>(x, yTop, z), color: .zero))
                z += step
            }
            x += step
        }
        // Walls.
        var y = yBottom
        while y <= yTop {
            var t = -half
            while t <= half {
                pts.append(ColoredPoint(position: SIMD3<Float>(t, y, -half), color: .zero))
                pts.append(ColoredPoint(position: SIMD3<Float>(t, y, half), color: .zero))
                pts.append(ColoredPoint(position: SIMD3<Float>(-half, y, t), color: .zero))
                pts.append(ColoredPoint(position: SIMD3<Float>(half, y, t), color: .zero))
                t += step
            }
            y += step
        }
        return PointCloud(points: pts)
    }

    // MARK: - Cases

    func testPlateRingRaisesBaseToPlateSurface() {
        // Food on a 3 cm plate; global base locked to the table at y = 0.
        let food = boxShell(half: 0.03, yBottom: 0.03, yTop: 0.08)
        var scenePts = food.points
        scenePts += disk(y: 0.03, r: 0.10)                                  // plate
        scenePts += plane(y: 0, x0: -0.2, x1: 0.2, z0: -0.2, z1: 0.2,
                          holeRadius: 0.10)                                 // table around it
        let scene = PointCloud(points: scenePts)

        let support = processor.detectLocalSupportY(item: food, scene: scene, globalBaseY: 0)
        XCTAssertEqual(support.source, .ring)
        XCTAssertEqual(support.baseY, 0.03, accuracy: 0.005)
        XCTAssertEqual(support.raisedM, support.baseY, accuracy: 1e-6)
    }

    func testCorrectBaseIsDeadZoneNoOp() {
        // Food directly on the table; its floor sits a few mm above the global
        // cut, as the ±5 mm plane removal leaves it. Must return .global with
        // zero raise — the regression-freedom case for good scans.
        let food = boxShell(half: 0.03, yBottom: 0.006, yTop: 0.06)
        var scenePts = food.points
        scenePts += plane(y: 0, x0: -0.2, x1: 0.2, z0: -0.2, z1: 0.2, holeRadius: 0.035)
        let scene = PointCloud(points: scenePts)

        let support = processor.detectLocalSupportY(item: food, scene: scene, globalBaseY: 0)
        XCTAssertEqual(support.source, .global)
        XCTAssertEqual(support.raisedM, 0)
    }

    func testDarkTableFallsBackToItemFloor() {
        // Nothing beside the item returned depth (reflective counter): only the
        // item's own floor bounds the base. Expect itemFloor − 8 mm.
        let food = boxShell(half: 0.03, yBottom: 0.03, yTop: 0.08)
        let support = processor.detectLocalSupportY(item: food, scene: food, globalBaseY: 0)
        XCTAssertEqual(support.source, .itemFloor)
        XCTAssertEqual(support.baseY, 0.022, accuracy: 0.004)
    }

    func testBowlRimExcludedByBandCap() {
        // Dark counter (no table returns) + a rim sheet at +6 cm in the
        // annulus, item floor at +3 cm. Without the band cap the rim would be
        // the ONLY ring candidate and would win the histogram; with it the rim
        // is excluded and the item-floor fallback must fire instead. This is
        // the scene where the cap is actually observable — with a table plane
        // present the table mode wins regardless.
        let food = boxShell(half: 0.03, yBottom: 0.03, yTop: 0.08)
        var scenePts = food.points
        scenePts += disk(y: 0.06, r: 0.08)                                  // rim sheet overhead
        let scene = PointCloud(points: scenePts)

        let support = processor.detectLocalSupportY(item: food, scene: scene, globalBaseY: 0)
        XCTAssertEqual(support.source, .itemFloor)
        XCTAssertEqual(support.baseY, 0.022, accuracy: 0.004)
        XCTAssertNotEqual(support.baseY, 0.06, accuracy: 0.02)
    }

    func testDiffuseRingNoiseFailsDominanceGuard() {
        // ≥40 ring points spread uniformly across the whole band: no 2-bin
        // window can hold 20%, so the ring must be rejected and the item-floor
        // fallback used — diffuse multipath noise on a reflective counter must
        // not fake a support surface at the noise floor.
        let food = boxShell(half: 0.03, yBottom: 0.03, yTop: 0.08)
        var scenePts = food.points
        // 120 noise points in the annulus (x ≈ 6–7 cm), evenly spread 0–3.5 cm.
        for i in 0..<120 {
            let y = Float(i) / 120 * 0.035
            let angle = Float(i) * 0.7
            let radius: Float = 0.065
            scenePts.append(ColoredPoint(
                position: SIMD3<Float>(radius * cos(angle), y, radius * sin(angle)),
                color: .zero))
        }
        let scene = PointCloud(points: scenePts)

        let support = processor.detectLocalSupportY(item: food, scene: scene, globalBaseY: 0)
        XCTAssertEqual(support.source, .itemFloor)
        XCTAssertEqual(support.baseY, 0.022, accuracy: 0.004)
    }

    func testFalseHighItemFloorRaiseIsCapped() {
        // Sensor missed the item's lower geometry (dark liquid in a glass):
        // visible floor at +8 cm, no ring. An uncapped floor fallback would
        // integrate only the top slice of the item; the maxRaise bound (4 cm)
        // must cap the raise.
        let food = boxShell(half: 0.03, yBottom: 0.08, yTop: 0.12)
        let support = processor.detectLocalSupportY(item: food, scene: food, globalBaseY: 0)
        XCTAssertEqual(support.source, .itemFloor)
        XCTAssertLessThanOrEqual(support.raisedM, 0.04 + 1e-6)
    }

    func testNeighbourBulkInAnnulusStillVotesPlate() {
        // A neighbouring food's bulk occupies part of the annulus above the
        // plate; the Y band keeps only its contact-adjacent points, so the
        // plate surface still wins the histogram.
        let food = boxShell(half: 0.03, yBottom: 0.032, yTop: 0.09)
        var scenePts = food.points
        scenePts += disk(y: 0.03, r: 0.10)                                  // shared plate
        // Neighbour bulk: dense shell 5–9 cm high, 5 cm to the side.
        let neighbour = boxShell(half: 0.02, yBottom: 0.05, yTop: 0.09)
        scenePts += neighbour.points.map {
            ColoredPoint(position: $0.position + SIMD3<Float>(0.05, 0, 0), color: .zero)
        }
        let scene = PointCloud(points: scenePts)

        let support = processor.detectLocalSupportY(item: food, scene: scene, globalBaseY: 0)
        XCTAssertEqual(support.source, .ring)
        XCTAssertEqual(support.baseY, 0.03, accuracy: 0.005)
    }

    func testTinyItemCloudReturnsGlobal() {
        let food = PointCloud(points: (0..<10).map {
            ColoredPoint(position: SIMD3<Float>(Float($0) * 0.01, 0.05, 0), color: .zero)
        })
        let support = processor.detectLocalSupportY(item: food, scene: food, globalBaseY: 0)
        XCTAssertEqual(support.source, .global)
        XCTAssertEqual(support.raisedM, 0)
    }
}
