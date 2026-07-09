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
}
