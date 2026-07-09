import XCTest
import simd
@testable import VizNutrition3

/// Segment-level sheet detection: a plate ring under a food must be found and
/// cut, while a food with no sheet — or whose only "flat layer" IS the food —
/// must not lose points.
final class PointCloudProcessorTests: XCTestCase {

    private let processor = PointCloudProcessor()

    /// Hemisphere surface (dome) of radius r with apex up, base centred at y=baseY.
    private func domePoints(r: Float, baseY: Float, step: Float = 0.004) -> [ColoredPoint] {
        var pts: [ColoredPoint] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho2 = x * x + z * z
                if rho2 <= r * r {
                    let y = baseY + (r * r - rho2).squareRoot()
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return pts
    }

    /// Flat horizontal annulus (plate ring) at height y, radii rInner..rOuter.
    private func sheetPoints(rInner: Float, rOuter: Float, y: Float, step: Float = 0.004) -> [ColoredPoint] {
        var pts: [ColoredPoint] = []
        var x = -rOuter
        while x <= rOuter {
            var z = -rOuter
            while z <= rOuter {
                let rho2 = x * x + z * z
                if rho2 <= rOuter * rOuter && rho2 >= rInner * rInner {
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return pts
    }

    func testPlateSheetUnderDomeIsDetected() {
        // Peach on a plate: dome + a flat ring around its base at nearly the
        // same height. The sheet must be detected just above the ring.
        let ringY: Float = 0.002
        var pts = domePoints(r: 0.035, baseY: 0.004)
        pts += sheetPoints(rInner: 0.036, rOuter: 0.08, y: ringY)
        let sheetY = processor.detectSegmentSheetY(PointCloud(points: pts))
        XCTAssertNotNil(sheetY, "flat plate ring under the food must be detected")
        if let sheetY {
            XCTAssertEqual(sheetY, ringY, accuracy: 0.007)
        }
    }

    func testTiltedTableStripIsDetected() {
        // Real tables tilt: the residual strip above the global plane cut
        // spreads across a few millimetres of height rather than one exact Y.
        // The 6 mm flatness window must still catch it.
        var pts = domePoints(r: 0.035, baseY: 0.006)
        // Strip sloping 0→5 mm across its width.
        var x: Float = -0.09
        while x <= 0.09 {
            var z: Float = -0.09
            while z <= 0.09 {
                let rho2 = x * x + z * z
                if rho2 > 0.037 * 0.037, rho2 <= 0.09 * 0.09 {
                    let y = 0.001 + (x + 0.09) / 0.18 * 0.005
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += 0.004
            }
            x += 0.004
        }
        XCTAssertNotNil(processor.detectSegmentSheetY(PointCloud(points: pts)),
                        "sloped table strip must still register as a flat sheet")
    }

    func testDomeAloneHasNoSheet() {
        // A dome spreads its heights across many bins — no single dominant
        // bottom layer, so nothing must be cut.
        let pts = domePoints(r: 0.035, baseY: 0)
        XCTAssertNil(processor.detectSegmentSheetY(PointCloud(points: pts)))
    }

    func testTinySegmentIsLeftAlone() {
        let pts = (0..<20).map {
            ColoredPoint(position: SIMD3<Float>(Float($0) * 0.002, 0.001, 0), color: .zero)
        }
        XCTAssertNil(processor.detectSegmentSheetY(PointCloud(points: pts)))
    }

    func testTableDetectionIgnoresFloor() {
        // Scene: dome on a table at y = -0.30, floor at y = -1.10 with MORE
        // points than the table. The global histogram mode would pick the
        // floor (a real scan locked onto -1.14); detection must stay on the
        // table because the floor is far below the scene top.
        var pts = domePoints(r: 0.035, baseY: -0.30)
        pts += sheetPoints(rInner: 0.04, rOuter: 0.15, y: -0.30)   // table
        pts += sheetPoints(rInner: 0, rOuter: 0.30, y: -1.10)      // floor (larger)
        let tableY = processor.detectTablePlaneY(PointCloud(points: pts))
        XCTAssertNotNil(tableY)
        if let tableY {
            XCTAssertEqual(tableY, -0.30, accuracy: 0.01,
                           "must lock onto the table, not the floor below")
        }
    }

    func testFlatTopFoodTriggersDetectionButCallerGuardHolds() {
        // A scan of a flat-topped food is one dominant thin layer — detection
        // fires (it cannot distinguish this from a plate), and the caller-side
        // guard is what protects the segment: cutting at the sheet leaves
        // (almost) nothing, so MealAnalyzer reverts. Verify that contract.
        let pts = sheetPoints(rInner: 0, rOuter: 0.05, y: 0.001)
        let cloud = PointCloud(points: pts)
        guard let sheetY = processor.detectSegmentSheetY(cloud) else {
            return  // not detecting it is also safe
        }
        let shed = cloud.keepingAbove(planeY: sheetY, tolerance: 0.002)
        XCTAssertLessThan(shed.count, max(30, cloud.count * 3 / 10),
                          "flat-top cut must fail the keep-guard so the caller reverts")
    }
}
