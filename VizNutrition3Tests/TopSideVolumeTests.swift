import XCTest
import simd
@testable import VizNutrition3

/// Correctness checks for `TopSideVolume` against shapes with a known closed-form
/// volume. These pin the two behaviours the estimator has to get right:
/// - a rounded top (hemisphere) integrates to the exact analytic volume, and
/// - a flat top (box) is NOT under-read by the old fixed π/4 ellipse factor.
final class TopSideVolumeTests: XCTestCase {

    private let estimator = TopSideVolume(sliceCount: 60)

    /// Dense surface samples of a box footprint a×b, flat top at height H (top
    /// face is what a top-down scan sees; that alone fixes width + height).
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

    /// Dense surface samples of a hemisphere (radius r) resting flat side down.
    private func hemisphereCloud(r: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho2 = x * x + z * z
                if rho2 <= r * r {
                    let y = (r * r - rho2).squareRoot()
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    func testHemisphereMatchesAnalyticVolume() {
        let r: Float = 0.05  // 5 cm
        let cloud = hemisphereCloud(r: r)
        let expectedCM3 = (2.0 / 3.0) * Double.pi * pow(Double(r), 3) * 1_000_000

        let got = estimator.computeVolume(from: cloud, baseY: 0)

        // Slice discretisation + surface sampling → allow 15%.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.15,
                       "hemisphere: got \(got) cm³, expected \(expectedCM3) cm³")
    }

    func testFlatBoxIsNotUnderReadByEllipseFactor() {
        let a: Float = 0.08, b: Float = 0.06, h: Float = 0.03
        let cloud = boxCloud(a: a, b: b, h: h)
        let expectedCM3 = Double(a * b * h) * 1_000_000  // 144 cm³

        let got = estimator.computeVolume(from: cloud, baseY: 0)

        // The whole point of the fill-factor fix: a flat top must read close to
        // a·b·h, not the ~0.785× a fixed half-ellipse would give.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.12,
                       "box: got \(got) cm³, expected \(expectedCM3) cm³")
        // Guard specifically against the old π/4 under-read.
        XCTAssertGreaterThan(got, expectedCM3 * 0.88,
                             "box volume collapsed toward the π/4 ellipse value")
    }
}
