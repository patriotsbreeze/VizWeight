import XCTest
@testable import VizNutrition3

/// The mask's normalized-coordinate lookup is the seam between the 2D Vision
/// mask and the 3D point projection — an off-by-one or flipped axis here would
/// silently segment the wrong pixels.
final class SegmentMaskTests: XCTestCase {

    /// 4×4 mask with only the (x=2, y=1) cell set.
    private var mask: SegmentMask {
        var data = [Bool](repeating: false, count: 16)
        data[1 * 4 + 2] = true
        return SegmentMask(width: 4, height: 4, data: data, pixelCount: 1)
    }

    func testHitInsideSetCell() {
        // Cell (2,1) spans nx ∈ [0.5, 0.75), ny ∈ [0.25, 0.5).
        XCTAssertTrue(mask.contains(nx: 0.6, ny: 0.3))
        XCTAssertTrue(mask.contains(nx: 0.5, ny: 0.25))    // cell lower bound
        XCTAssertTrue(mask.contains(nx: 0.74, ny: 0.49))   // cell upper edge
    }

    func testMissOutsideSetCell() {
        XCTAssertFalse(mask.contains(nx: 0.3, ny: 0.3))    // wrong column
        XCTAssertFalse(mask.contains(nx: 0.6, ny: 0.6))    // wrong row
        XCTAssertFalse(mask.contains(nx: 0.3, ny: 0.6))    // axis swap would hit
    }

    func testOutOfRangeCoordinatesAreSafe() {
        XCTAssertFalse(mask.contains(nx: -0.1, ny: 0.3))
        XCTAssertFalse(mask.contains(nx: 0.6, ny: 1.0))
        XCTAssertFalse(mask.contains(nx: 1.5, ny: -2))
    }

    // MARK: - Pixel ownership (shared Vision instance split across bboxes)

    func testOverlapPixelGoesToNearestBoxCentre() {
        // Two side-by-side boxes overlapping in the middle; a pixel in the
        // overlap must belong to exactly the closer box.
        let left = CGRect(x: 0.10, y: 0.30, width: 0.40, height: 0.40)   // centre x 0.30
        let right = CGRect(x: 0.40, y: 0.30, width: 0.40, height: 0.40)  // centre x 0.60
        let rects = [left, right]
        XCTAssertEqual(FoodMaskService.nearestOwner(nx: 0.42, ny: 0.5, rects: rects, eligible: [true, true]), 0)
        XCTAssertEqual(FoodMaskService.nearestOwner(nx: 0.48, ny: 0.5, rects: rects, eligible: [true, true]), 1)
    }

    func testIneligibleFoodNeverOwns() {
        let box = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        XCTAssertNil(FoodMaskService.nearestOwner(nx: 0.5, ny: 0.5, rects: [box], eligible: [false]))
    }

    func testPixelOutsideAllBoxesIsUnowned() {
        let box = CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3)
        XCTAssertNil(FoodMaskService.nearestOwner(nx: 0.9, ny: 0.9, rects: [box], eligible: [true]))
    }

    // MARK: - Dilation (carving edge tolerance)

    func testDilationGrowsByOnePixel() {
        // Single set pixel at (2,2) of 5×5 → its 8 neighbours become set.
        var data = [Bool](repeating: false, count: 25)
        data[2 * 5 + 2] = true
        let out = FoodMaskService.dilated(data, width: 5, height: 5)
        XCTAssertEqual(out.filter { $0 }.count, 9)
        XCTAssertTrue(out[1 * 5 + 1])   // diagonal neighbour
        XCTAssertTrue(out[2 * 5 + 3])   // side neighbour
        XCTAssertFalse(out[0 * 5 + 0])  // two steps away untouched
    }

    func testDilationAtImageEdgeIsSafe() {
        var data = [Bool](repeating: false, count: 9)
        data[0] = true  // corner pixel of 3×3
        let out = FoodMaskService.dilated(data, width: 3, height: 3)
        XCTAssertEqual(out.filter { $0 }.count, 4)  // corner + its 3 in-bounds neighbours
    }

    // MARK: - Label-map derived masks

    /// 30×30 grid: instance 1 fills a 10×15 block on the left, instance 2 an
    /// equal block on the right (each >100 px after dilation, the service's
    /// minimum useful mask size).
    private var labelMap: FoodMaskService.LabelMap {
        var labels = [UInt8](repeating: 0, count: 900)
        for y in 5..<20 {
            for x in 2..<12 { labels[y * 30 + x] = 1 }
            for x in 18..<28 { labels[y * 30 + x] = 2 }
        }
        return FoodMaskService.LabelMap(labels: labels, width: 30, height: 30)
    }

    func testUnionMaskCoversAllInstances() throws {
        let union = try XCTUnwrap(FoodMaskService.unionMask(from: labelMap))
        XCTAssertTrue(union.contains(nx: 0.25, ny: 0.4))   // inside instance 1
        XCTAssertTrue(union.contains(nx: 0.75, ny: 0.4))   // inside instance 2
        XCTAssertFalse(union.contains(nx: 0.5, ny: 0.03))  // background, far from both
    }

    func testInstanceMaskExcludesOtherInstance() throws {
        let one = try XCTUnwrap(FoodMaskService.instanceMask(from: labelMap, label: 1))
        XCTAssertTrue(one.contains(nx: 0.25, ny: 0.4))
        XCTAssertFalse(one.contains(nx: 0.75, ny: 0.4),
                       "instance mask must exclude the neighbouring instance")
        XCTAssertNil(FoodMaskService.instanceMask(from: labelMap, label: 0))
    }

    func testLabelLookupMatchesGrid() {
        XCTAssertEqual(labelMap.label(nx: 0.25, ny: 0.4), 1)
        XCTAssertEqual(labelMap.label(nx: 0.75, ny: 0.4), 2)
        XCTAssertEqual(labelMap.label(nx: 0.5, ny: 0.4), 0)   // gap between blocks
        XCTAssertEqual(labelMap.label(nx: 1.2, ny: 0.4), 0)   // out of range safe
    }
}
