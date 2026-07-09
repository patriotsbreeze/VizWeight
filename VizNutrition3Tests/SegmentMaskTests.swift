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
}
