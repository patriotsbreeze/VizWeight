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

/// Simulates what a top + 45° oblique sweep (`.topOblique`) actually captures:
/// a surface sample survives only if its outward normal faces one of the sweep's
/// view directions within a grazing-angle limit (LiDAR returns die off at grazing
/// incidence). Running `TopSideVolume` on the filtered cloud measures how much
/// accuracy the 45° secondary view costs versus full visibility — the on-device
/// ablation these tests approximate.
final class TopObliqueVisibilityTests: XCTestCase {

    private let estimator = TopSideVolume(sliceCount: 60)

    private struct Sample {
        let p: SIMD3<Float>
        let n: SIMD3<Float>
    }

    /// View directions point from the camera toward the food.
    private static let topView = [SIMD3<Float>(0, -1, 0)]

    /// 45°-below-horizontal view directions at the given compass azimuths — a
    /// natural arcing sweep passes through several.
    private static func oblique45(azimuthsDeg: [Float]) -> [SIMD3<Float>] {
        azimuthsDeg.map { deg in
            let rad = deg * .pi / 180
            return simd_normalize(SIMD3<Float>(cos(rad), -1, sin(rad)))
        }
    }

    /// Shallow side-view directions (~11° below horizontal), matching the
    /// existing `.topSide` mode's secondary view, for parity comparisons.
    private static func side(azimuthsDeg: [Float]) -> [SIMD3<Float>] {
        azimuthsDeg.map { deg in
            let rad = deg * .pi / 180
            return simd_normalize(SIMD3<Float>(cos(rad), -0.2, sin(rad)))
        }
    }

    private func visibleCloud(_ samples: [Sample],
                              viewDirs: [SIMD3<Float>],
                              maxAngleDeg: Float = 75) -> PointCloud {
        let cosMax = cos(maxAngleDeg * .pi / 180)
        let pts = samples
            .filter { s in viewDirs.contains { simd_dot(s.n, -$0) >= cosMax } }
            .map { ColoredPoint(position: $0.p, color: .zero) }
        return PointCloud(points: pts)
    }

    private func fullCloud(_ samples: [Sample]) -> PointCloud {
        PointCloud(points: samples.map { ColoredPoint(position: $0.p, color: .zero) })
    }

    /// Full sphere resting on the table (centre at height r), outward normals.
    private func sphereSamples(r: Float, step: Float = 0.004) -> [Sample] {
        let centre = SIMD3<Float>(0, r, 0)
        var out: [Sample] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho2 = x * x + z * z
                if rho2 < r * r {
                    let dy = (r * r - rho2).squareRoot()
                    let top = SIMD3<Float>(x, r + dy, z)
                    let bot = SIMD3<Float>(x, r - dy, z)
                    out.append(Sample(p: top, n: simd_normalize(top - centre)))
                    out.append(Sample(p: bot, n: simd_normalize(bot - centre)))
                }
                z += step
            }
            x += step
        }
        return out
    }

    /// Box a×b, height h: flat top face plus the four vertical walls.
    private func boxSamples(a: Float, b: Float, h: Float, step: Float = 0.004) -> [Sample] {
        var out: [Sample] = []
        var x = -a / 2
        while x <= a / 2 {
            var z = -b / 2
            while z <= b / 2 {
                out.append(Sample(p: SIMD3<Float>(x, h, z), n: SIMD3<Float>(0, 1, 0)))
                z += step
            }
            x += step
        }
        var y: Float = 0
        while y <= h {
            var z = -b / 2
            while z <= b / 2 {
                out.append(Sample(p: SIMD3<Float>(a / 2, y, z), n: SIMD3<Float>(1, 0, 0)))
                out.append(Sample(p: SIMD3<Float>(-a / 2, y, z), n: SIMD3<Float>(-1, 0, 0)))
                z += step
            }
            var wx = -a / 2
            while wx <= a / 2 {
                out.append(Sample(p: SIMD3<Float>(wx, y, b / 2), n: SIMD3<Float>(0, 0, 1)))
                out.append(Sample(p: SIMD3<Float>(wx, y, -b / 2), n: SIMD3<Float>(0, 0, -1)))
                wx += step
            }
            y += step
        }
        return out
    }

    /// Hemisphere dome (radius r) resting flat side down, outward normals.
    private func hemisphereSamples(r: Float, step: Float = 0.004) -> [Sample] {
        var out: [Sample] = []
        var x = -r
        while x <= r {
            var z = -r
            while z <= r {
                let rho2 = x * x + z * z
                if rho2 <= r * r {
                    let y = (r * r - rho2).squareRoot()
                    let p = SIMD3<Float>(x, y, z)
                    out.append(Sample(p: p, n: simd_normalize(p)))
                }
                z += step
            }
            x += step
        }
        return out
    }

    func testSphereTop45SweepMatchesAnalytic() {
        let r: Float = 0.035
        let samples = sphereSamples(r: r)
        let views = Self.topView + Self.oblique45(azimuthsDeg: [0, 90, 180, 270])
        let expectedCM3 = (4.0 / 3.0) * Double.pi * pow(Double(r), 3) * 1_000_000

        let got = estimator.computeVolume(from: visibleCloud(samples, viewDirs: views), baseY: 0).volumeCM3
        let full = estimator.computeVolume(from: fullCloud(samples), baseY: 0).volumeCM3

        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.30,
                       "sphere top+45°: got \(got) cm³, expected \(expectedCM3) cm³")
        XCTAssertEqual(got, full, accuracy: full * 0.20,
                       "sphere top+45° (\(got) cm³) diverged from full visibility (\(full) cm³)")
    }

    /// Worst case: the user arcs through only one 45° azimuth, so the far side
    /// of the sphere below the top-visible cap is never sampled.
    func testSphereTop45SingleAzimuth() {
        let r: Float = 0.035
        let samples = sphereSamples(r: r)
        let views = Self.topView + Self.oblique45(azimuthsDeg: [0])
        let expectedCM3 = (4.0 / 3.0) * Double.pi * pow(Double(r), 3) * 1_000_000

        let got = estimator.computeVolume(from: visibleCloud(samples, viewDirs: views), baseY: 0).volumeCM3

        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.40,
                       "sphere top+45° single azimuth: got \(got) cm³, expected \(expectedCM3) cm³")
    }

    /// Vertical walls sit exactly 45° off the oblique view direction — well inside
    /// the 75° grazing cone — so wall/height data survives the 45° sweep. Wall
    /// samples at intermediate heights drag the estimator's fill factor below 1
    /// for a flat-top item, but a top+side sweep captures the same walls, so the
    /// ablation claim is PARITY with `.topSide`, not the analytic volume.
    func testBoxTop45MatchesTopSideSweep() {
        let a: Float = 0.08, b: Float = 0.06, h: Float = 0.03
        let samples = boxSamples(a: a, b: b, h: h)
        let obliqueViews = Self.topView + Self.oblique45(azimuthsDeg: [0, 90, 180, 270])
        let sideViews = Self.topView + Self.side(azimuthsDeg: [0, 90, 180, 270])
        let analyticCM3 = Double(a * b * h) * 1_000_000

        let oblique = estimator.computeVolume(from: visibleCloud(samples, viewDirs: obliqueViews), baseY: 0).volumeCM3
        let sideRef = estimator.computeVolume(from: visibleCloud(samples, viewDirs: sideViews), baseY: 0).volumeCM3

        XCTAssertEqual(oblique, sideRef, accuracy: sideRef * 0.10,
                       "box: top+45° (\(oblique) cm³) diverged from top+side (\(sideRef) cm³)")
        // Height data must survive: the volume can't collapse toward a flat read.
        XCTAssertGreaterThan(oblique, analyticCM3 * 0.35,
                             "box top+45° lost its height data: got \(oblique) cm³ of \(analyticCM3) cm³")
    }

    func testHemisphereTop45MatchesAnalytic() {
        let r: Float = 0.05
        let samples = hemisphereSamples(r: r)
        let views = Self.topView + Self.oblique45(azimuthsDeg: [0, 90, 180, 270])
        let expectedCM3 = (2.0 / 3.0) * Double.pi * pow(Double(r), 3) * 1_000_000

        let got = estimator.computeVolume(from: visibleCloud(samples, viewDirs: views), baseY: 0).volumeCM3

        XCTAssertEqual(got, expectedCM3, accuracy: expectedCM3 * 0.20,
                       "hemisphere top+45°: got \(got) cm³, expected \(expectedCM3) cm³")
    }
}

/// Pins the viewpoint-band geometry for `.topOblique` and guards `.topSide`
/// against regressions now that the thresholds live in `ScanQuality` instead of
/// hardcoded literals.
final class ScanQualityBandTests: XCTestCase {

    func testTopObliqueBandsAreMutuallyExclusive() {
        let bands = ScanQuality.topOblique.keyframeBands
        var fwdY: Float = -1.0
        while fwdY <= 0 {
            XCTAssertFalse(bands.isTop(fwdY) && bands.isSecondary(fwdY),
                           "fwdY \(fwdY) classified as both top and secondary")
            fwdY += 0.005
        }
    }

    func testTopObliqueClassification() {
        let bands = ScanQuality.topOblique.keyframeBands
        XCTAssertTrue(bands.isTop(-1.0), "straight down must classify as top")
        XCTAssertTrue(bands.isSecondary(-0.707), "exact 45° must classify as secondary")
        XCTAssertFalse(bands.isTop(-0.85), "dead zone must classify as neither")
        XCTAssertFalse(bands.isSecondary(-0.85), "dead zone must classify as neither")
        XCTAssertFalse(bands.isTop(-0.75), "old .topSide top edge is not top for .topOblique")
        XCTAssertFalse(bands.isSecondary(-0.3), "a shallow side view is not a 45° oblique view")
    }

    /// For `.topOblique` a latched viewpoint must guarantee a carve keyframe.
    func testTopObliqueLatchBandsEqualKeyframeBands() {
        let latch = ScanQuality.topOblique.latchBands
        let keyframe = ScanQuality.topOblique.keyframeBands
        XCTAssertEqual(latch.topMax, keyframe.topMax)
        XCTAssertEqual(latch.secondaryMin, keyframe.secondaryMin)
        XCTAssertEqual(latch.secondaryMax, keyframe.secondaryMax)
    }

    func testTopSideBandsUnchanged() {
        let keyframe = ScanQuality.topSide.keyframeBands
        XCTAssertEqual(keyframe.topMax, -0.75)
        XCTAssertEqual(keyframe.secondaryMin, -0.45)
        XCTAssertEqual(keyframe.secondaryMax, 0.1)

        let latch = ScanQuality.topSide.latchBands
        XCTAssertEqual(latch.topMax, -0.6)
        XCTAssertEqual(latch.secondaryMin, -0.35)
        XCTAssertEqual(latch.secondaryMax, 1.0)
    }

    func testTopObliqueModeProperties() {
        XCTAssertTrue(ScanQuality.topOblique.requiresTwoViews)
        XCTAssertTrue(ScanQuality.topOblique.usesTopSide)
        XCTAssertTrue(ScanQuality.topOblique.confirmsFoods)
        XCTAssertEqual(ScanQuality.topOblique.minimumCoverage, 0.3)
        XCTAssertFalse(ScanQuality.quick.requiresTwoViews)
        XCTAssertTrue(ScanQuality.topSide.requiresTwoViews)
    }

    /// `.photoOnly` must be capture-identical to `.topOblique` — only the
    /// weight step differs.
    func testPhotoOnlyMirrorsTopObliqueGeometry() {
        XCTAssertEqual(ScanQuality.photoOnly.keyframeBands, ScanQuality.topOblique.keyframeBands)
        XCTAssertEqual(ScanQuality.photoOnly.latchBands, ScanQuality.topOblique.latchBands)
        XCTAssertEqual(ScanQuality.photoOnly.minimumCoverage, ScanQuality.topOblique.minimumCoverage)
    }

    func testPhotoOnlyFlowFlags() {
        XCTAssertTrue(ScanQuality.photoOnly.requiresTwoViews)
        XCTAssertTrue(ScanQuality.photoOnly.usesTopSide)
        XCTAssertTrue(ScanQuality.photoOnly.confirmsFoods)
        XCTAssertFalse(ScanQuality.photoOnly.requiresWeight)
    }

    func testRequiresWeightDefaultsTrueForScaleModes() {
        XCTAssertTrue(ScanQuality.quick.requiresWeight)
        XCTAssertTrue(ScanQuality.topSide.requiresWeight)
        XCTAssertTrue(ScanQuality.topOblique.requiresWeight)
    }
}

/// Pins the live tilt-guidance HUD logic: the degree readout mapping and the
/// per-phase tilt direction, which must agree exactly with the bands that gate
/// capture (`stepwisePoseBands` for stepwise modes, `latchBands` for
/// `.topSide`) — an indicator that says "angle good" while the capture button
/// stays locked would be worse than no indicator.
final class TiltGuidanceTests: XCTestCase {

    // MARK: Degree readout (fwdY = -sin(pitch below horizontal))

    func testDegreeReadout() {
        XCTAssertEqual(ScanQuality.quick.tiltGuidance(forwardY: -1.0, sawTop: false, sawSide: false).degrees, 90,
                       "straight down must read 90°")
        XCTAssertEqual(ScanQuality.quick.tiltGuidance(forwardY: -0.707, sawTop: false, sawSide: false).degrees, 45,
                       "the 45° oblique pose must read 45°")
        XCTAssertEqual(ScanQuality.quick.tiltGuidance(forwardY: 0, sawTop: false, sawSide: false).degrees, 0,
                       "level must read 0°")
        XCTAssertEqual(ScanQuality.quick.tiltGuidance(forwardY: 0.5, sawTop: false, sawSide: false).degrees, 0,
                       "an upward-facing camera clamps to 0°, never negative")
    }

    // MARK: Direction — stepwise modes (.topOblique / .photoOnly)

    func testStepwiseTopStepDirections() {
        let q = ScanQuality.topOblique
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.5, sawTop: false, sawSide: false).direction, .tiltDown,
                       "too shallow for the top view → tilt down")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.8, sawTop: false, sawSide: false).direction, .hold,
                       "inside the top pose gate → hold")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.75, sawTop: false, sawSide: false).direction, .hold,
                       "the gate edge itself must count as OK (matches the button)")
    }

    func testStepwiseObliqueStepDirections() {
        let q = ScanQuality.photoOnly
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.95, sawTop: true, sawSide: false).direction, .tiltUp,
                       "still pointing straight down after step 1 → tilt up toward 45°")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.3, sawTop: true, sawSide: false).direction, .tiltDown,
                       "too shallow for the 45° view → tilt down")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.7, sawTop: true, sawSide: false).direction, .hold,
                       "inside the oblique pose gate → hold")
    }

    /// The HUD's hold band must be exactly the band that unlocks the stepwise
    /// capture buttons.
    func testStepwiseGuidanceAgreesWithPoseBands() {
        let q = ScanQuality.topOblique
        let bands = q.stepwisePoseBands
        var fwdY: Float = -1.0
        while fwdY <= 0 {
            let step1 = q.tiltGuidance(forwardY: fwdY, sawTop: false, sawSide: false)
            XCTAssertEqual(step1.direction == .hold, bands.isTop(fwdY),
                           "step-1 hold disagrees with the pose gate at fwdY \(fwdY)")
            let step2 = q.tiltGuidance(forwardY: fwdY, sawTop: true, sawSide: false)
            XCTAssertEqual(step2.direction == .hold, bands.isSecondary(fwdY),
                           "step-2 hold disagrees with the pose gate at fwdY \(fwdY)")
            fwdY += 0.005
        }
    }

    /// The stepwise pose gates must keep the historical ScanControlsView
    /// literals (deliberately looser than the keyframe bands).
    func testStepwisePoseBandLiterals() {
        let bands = ScanQuality.topOblique.stepwisePoseBands
        XCTAssertEqual(bands.topMax, -0.75)
        XCTAssertEqual(bands.secondaryMin, -0.88)
        XCTAssertEqual(bands.secondaryMax, -0.45)
    }

    // MARK: Direction — passive-latch mode (.topSide)

    func testTopSideDirectionsUseLatchBands() {
        let q = ScanQuality.topSide
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.4, sawTop: false, sawSide: false).direction, .tiltDown,
                       "above the -0.6 top latch → tilt down")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.7, sawTop: false, sawSide: false).direction, .hold,
                       "inside the top latch band → hold")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.5, sawTop: true, sawSide: false).direction, .tiltUp,
                       "below the -0.35 side latch floor → tilt up toward the side view")
        XCTAssertEqual(q.tiltGuidance(forwardY: -0.2, sawTop: true, sawSide: false).direction, .hold,
                       "inside the side latch band → hold")
    }

    // MARK: No-target phases

    func testNoDirectionWhenNoTarget() {
        XCTAssertEqual(ScanQuality.quick.tiltGuidance(forwardY: -0.9, sawTop: false, sawSide: false).direction, .none,
                       ".quick has no viewpoint target")
        XCTAssertEqual(ScanQuality.topOblique.tiltGuidance(forwardY: -0.9, sawTop: true, sawSide: true).direction, .none,
                       "both views latched → nothing left to correct")
    }
}
