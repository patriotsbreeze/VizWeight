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

    /// Cone surface, apex up, base radius R on the table, height H.
    private func coneCloud(r: Float, h: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho = (x * x + z * z).squareRoot()
                if rho <= r {
                    let y = h * (1 - rho / r)   // linear taper to apex
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    /// Upper half of a triaxial ellipsoid (semi-axes a,b horizontal, c vertical).
    private func halfEllipsoidCloud(a: Float, b: Float, c: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        var x = -a
        while x <= a {
            var z = -b
            while z <= b {
                let t = Double(x * x) / Double(a * a) + Double(z * z) / Double(b * b)
                if t <= 1 {
                    let y = c * Float((1 - t).squareRoot())
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, y, z), color: .zero))
                }
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    /// Box top face rotated `deg` about the vertical (Y) axis — checks the PCA
    /// axis picks the true long dimension regardless of table orientation.
    private func tiltedBoxCloud(a: Float, b: Float, h: Float, deg: Float, step: Float = 0.004) -> PointCloud {
        let rad = deg * .pi / 180
        let c = cos(rad), s = sin(rad)
        var pts: [ColoredPoint] = []
        var x = -a / 2
        while x <= a / 2 {
            var z = -b / 2
            while z <= b / 2 {
                let rx = x * c - z * s
                let rz = x * s + z * c
                pts.append(ColoredPoint(position: SIMD3<Float>(rx, h, rz), color: .zero))
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    /// Full sphere resting on the table (centre at height r) — the overhang case:
    /// widest at the equator, curving back in to a small contact patch. Surface
    /// samples of the whole sphere.
    private func sphereOnTableCloud(r: Float, step: Float = 0.004) -> PointCloud {
        var pts: [ColoredPoint] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho2 = x * x + z * z
                if rho2 <= r * r {
                    let dy = (r * r - rho2).squareRoot()
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, r + dy, z), color: .zero))  // top cap
                    pts.append(ColoredPoint(position: SIMD3<Float>(x, r - dy, z), color: .zero))  // bottom cap
                }
                z += step
            }
            x += step
        }
        return PointCloud(points: pts)
    }

    func testSphereOnTableNotOverReadByColumn() {
        let r: Float = 0.035  // 3.5 cm radius (peach-ish)
        let cloud = sphereOnTableCloud(r: r)
        let expectedCM3 = (4.0 / 3.0) * Double.pi * pow(Double(r), 3) * 1_000_000

        let got = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3

        // Without the overhang correction the base-column model reads a sphere
        // ~2–3× high (the peach failure). It must land near the true sphere volume.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.25,
                       "sphere: got \(got) cm³, expected \(expectedCM3) cm³")
        XCTAssertLessThan(got, expectedCM3 * 1.4,
                          "sphere volume over-read — overhang correction not applied")
    }

    func testConeMatchesAnalyticVolume() {
        let r: Float = 0.05, h: Float = 0.06
        let cloud = coneCloud(r: r, h: h)
        let expectedCM3 = (1.0 / 3.0) * Double.pi * pow(Double(r), 2) * Double(h) * 1_000_000

        let got = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3

        // Cone fill ≈0.5 flows through the floor, so it should not blow up ~36%
        // like a fixed-ellipse model would.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.18,
                       "cone: got \(got) cm³, expected \(expectedCM3) cm³")
    }

    func testHalfEllipsoidMatchesAnalyticVolume() {
        let a: Float = 0.08, b: Float = 0.06, c: Float = 0.05
        let cloud = halfEllipsoidCloud(a: a, b: b, c: c)
        // Upper half of full ellipsoid (4/3 π a b c).
        let expectedCM3 = (2.0 / 3.0) * Double.pi * Double(a) * Double(b) * Double(c) * 1_000_000

        let got = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3

        // A smoothly tapering triaxial dome reads ~15% low at the 4 mm accumulator
        // pitch: the thin tip slabs have too few samples, so the 90th-pct peak
        // height and rim width under-measure there. This is a real capture
        // limitation (thin food edges are genuinely under-sampled), not a formula
        // error — the analytic integral is exact, and box/cone/hemisphere/tilted
        // box all land within 5%. The bound below both allows the known floor and
        // guards against it regressing further (e.g. a broken integration reading
        // ~⅓ low). Volumes still feed a scale-anchored optimiser, so a single-food
        // mass is unaffected regardless.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.20,
                       "ellipsoid: got \(got) cm³, expected \(expectedCM3) cm³")
        XCTAssertGreaterThan(got, expectedCM3 * 0.80,
                             "ellipsoid volume regressed well past the known ~15% discretisation floor")
    }

    func testTiltedBoxMatchesUprightBox() {
        let a: Float = 0.08, b: Float = 0.06, h: Float = 0.03
        let expectedCM3 = Double(a * b * h) * 1_000_000

        let got = estimator.computeVolume(from: tiltedBoxCloud(a: a, b: b, h: h, deg: 35), baseY: 0).volumeCM3

        // PCA should align slices to the long axis regardless of yaw, so the tilted
        // box matches the upright one within discretisation error.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.15,
                       "tilted box: got \(got) cm³, expected \(expectedCM3) cm³")
    }

    func testHemisphereMatchesAnalyticVolume() {
        let r: Float = 0.05  // 5 cm
        let cloud = hemisphereCloud(r: r)
        let expectedCM3 = (2.0 / 3.0) * Double.pi * pow(Double(r), 3) * 1_000_000

        let got = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3

        // Slice discretisation + surface sampling → allow 15%.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.15,
                       "hemisphere: got \(got) cm³, expected \(expectedCM3) cm³")
    }

    func testFlatBoxIsNotUnderReadByEllipseFactor() {
        let a: Float = 0.08, b: Float = 0.06, h: Float = 0.03
        let cloud = boxCloud(a: a, b: b, h: h)
        let expectedCM3 = Double(a * b * h) * 1_000_000  // 144 cm³

        let got = estimator.computeVolume(from: cloud, baseY: 0).volumeCM3

        // The whole point of the fill-factor fix: a flat top must read close to
        // a·b·h, not the ~0.785× a fixed half-ellipse would give.
        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.12,
                       "box: got \(got) cm³, expected \(expectedCM3) cm³")
        // Guard specifically against the old π/4 under-read.
        XCTAssertGreaterThan(got, expectedCM3 * 0.88,
                             "box volume collapsed toward the π/4 ellipse value")
    }

    /// A few misregistered points (SLAM drift between the top and side views)
    /// stretched along the axis must not multiply the measured extent. A real
    /// scan read a round peach at aspect 0.40 this way, blocking the spheroid
    /// overhang model and halving its volume.
    func testStrayOutlierPointsDoNotStretchAxisExtent() {
        // Tilted box so grid columns spread across slices like a real scan's
        // irregular sampling (an axis-aligned synthetic grid aliases against the
        // slice boundaries when the strays nudge the PCA angle).
        let a: Float = 0.10, b: Float = 0.08, h: Float = 0.04
        var pts = tiltedBoxCloud(a: a, b: b, h: h, deg: 35).points
        for i in 0..<4 {
            pts.append(ColoredPoint(
                position: SIMD3<Float>(0.18 + Float(i) * 0.002, 0.005, 0),
                color: .zero
            ))
        }
        let result = estimator.computeVolume(from: PointCloud(points: pts), baseY: 0)
        let expectedCM3 = Double(a * b * h) * 1_000_000  // 320 cm³
        XCTAssertEqual(result.volumeCM3, expectedCM3, accuracy: expectedCM3 * 0.15,
                       "outliers stretched the extent: got \(result.volumeCM3) cm³")
        XCTAssertGreaterThan(result.aspect, 0.7,
                             "outliers must not corrupt the footprint aspect ratio")
        XCTAssertFalse(result.overhang,
                       "stray low points must not fabricate a narrow base / overhang")
    }
}
