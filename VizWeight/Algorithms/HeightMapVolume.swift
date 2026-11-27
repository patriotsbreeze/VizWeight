import Foundation
import simd

/// Solid-volume estimator for food resting on a flat surface.
///
/// LiDAR only captures the *visible* surface of an object — the top and the
/// camera-facing sides — never the bottom or interior. Counting occupied
/// surface voxels therefore measures a hollow shell, not the solid, and badly
/// mis-estimates volume (→ mass → calories).
///
/// The primary estimator integrates a 2.5D height map: the XZ plane (the table)
/// is divided into a grid; for each cell the highest captured point gives the
/// top of the food surface, and the column is integrated straight down to the
/// table plane. Summing `cellArea × height` over occupied cells yields the solid
/// volume beneath the visible surface — the standard food-on-plate approach.
///
/// That height map is only correct when the *top* of the object was actually
/// sampled. For a rounded item (an apple, a kiwi, an egg) scanned from a single
/// oblique angle, the dome faces the camera at a grazing angle and returns very
/// few points, so the per-column "highest point" sits on the near/lower face and
/// the integrated height collapses — volumes come out several times too small.
///
/// The horizontal silhouette, by contrast, is measured reliably: it only needs
/// the extreme outline points, which even sparse scans capture. So for items
/// that read as a compact 3D solid we additionally fit an ellipsoid from the
/// footprint's principal extents and use it as a *floor* (we take the larger of
/// the two estimates). Flat / spread foods never trip the gate and keep the pure
/// height-map result.
///
/// Assumes ARKit world coordinates with +Y up (gravity-aligned).
final class HeightMapVolume {
    private let cellSize: Float

    init(cellSize: Float = 0.006) {
        self.cellSize = cellSize
    }

    /// - Parameter baseY: the table surface height to integrate columns down to.
    ///   When nil, a robust low percentile of the cloud's Y is used as a fallback.
    func computeVolume(from cloud: PointCloud, baseY: Float? = nil) -> Double {
        guard cloud.points.count >= 4 else { return 0 }

        // Table contact level: use the detected plane when available, otherwise a
        // robust low percentile of Y that rejects stray points below the surface.
        let baseY = baseY ?? lowPercentileY(cloud.points, percentile: 0.02)

        // Highest point per XZ grid cell = top of the food surface in that column.
        var columnTopY: [CellKey: Float] = [:]
        for point in cloud.points {
            let key = cellKey(for: point.position)
            if let existing = columnTopY[key] {
                if point.position.y > existing { columnTopY[key] = point.position.y }
            } else {
                columnTopY[key] = point.position.y
            }
        }

        let filled = fillInteriorHoles(columnTopY)

        let cellArea = Double(cellSize * cellSize)
        var volumeM3 = 0.0
        for (_, topY) in filled {
            let height = Double(max(topY - baseY, 0))
            volumeM3 += cellArea * height
        }
        let heightMapCM3 = volumeM3 * 1_000_000  // m³ → cm³

        // A height map integrates each column straight down to the table, so for a
        // rounded solid it also counts the empty wedge beneath the curved sides —
        // it overestimates the true solid (≈1.25× for a sphere, more with surface
        // noise). The ellipsoid fit models the actual body, so prefer it whenever
        // the item reads as a compact 3D solid; the height map remains the right
        // tool for flat / irregular foods where no single ellipsoid applies.
        let fit = ellipsoidFit(cloud.points, baseY: baseY)
        let useFit = fit.isRoundedSolid
        let volumeCM3 = useFit ? fit.volumeCM3 : heightMapCM3

        print("[Volume] heightmap: \(cloud.points.count) pts, \(columnTopY.count) occupied cells → \(filled.count) after fill, baseY \(String(format: "%.3f", baseY)) → \(String(format: "%.1f", heightMapCM3)) cm³ | ellipsoid \(String(format: "%.1f×%.1f×%.1f", fit.majorCM, fit.minorCM, fit.thicknessCM))cm → \(String(format: "%.1f", fit.volumeCM3)) cm³\(fit.isRoundedSolid ? "" : " (flat)") | using \(useFit ? "ellipsoid" : "heightmap") \(String(format: "%.1f", volumeCM3)) cm³")
        return volumeCM3
    }

    // MARK: - Ellipsoid shape fit

    private struct ShapeFit {
        let volumeCM3: Double
        let majorCM: Double
        let minorCM: Double
        let thicknessCM: Double
        let isRoundedSolid: Bool
    }

    /// Fits a prolate spheroid (major × minor × minor) to the cluster.
    ///
    /// Horizontal extent is measured from **binary cell occupancy**, not raw-point
    /// percentiles. LiDAR over-samples the camera-facing top and under-samples the
    /// rim, so point percentiles pile up in the centre and report a silhouette
    /// that is too small. Counting occupied footprint cells (after dropping
    /// single-point skirt/speckle cells) makes the extent independent of point
    /// density, so the true rim is captured.
    ///
    /// Vertical thickness uses the **axisymmetric assumption**: produce rests on
    /// its flattest side and its cross-section across the long axis is ~circular,
    /// so vertical thickness ≈ the minor horizontal width. This avoids depending
    /// on the apex height, which the grazing-angle top samples poorly and which
    /// unculled tall background can corrupt.
    ///
    /// `isRoundedSolid` gates usage: an item only qualifies when it has real
    /// vertical bulk relative to its width, so flat / sliced / spread foods (where
    /// the height map is already correct) are never inflated.
    private func ellipsoidFit(_ points: [ColoredPoint], baseY: Float) -> ShapeFit {
        let empty = ShapeFit(volumeCM3: 0, majorCM: 0, minorCM: 0, thicknessCM: 0, isRoundedSolid: false)
        guard points.count >= 8 else { return empty }

        // Coverage-invariant footprint extent from the convex hull of the XZ
        // silhouette. Counting occupied cells shrinks the measured outline when a
        // scan is sparse — fewer cells clear the ≥2-point threshold — so identical
        // items read wildly different volumes with point count (the same tomato
        // gave 3.5–43 cm³ across scans). The convex hull is pinned by the extreme
        // rim points, which even a sparse scan captures, so the outline is stable
        // regardless of density.
        let hull = convexHullXZ(points)
        guard hull.count >= 3 else { return empty }
        let (majorM, minorM) = hullExtents(hull)

        // Apex height above the table — used only to gate (is it a 3D solid?).
        let heights = points.map { Double($0.position.y - baseY) }.sorted()
        let apexM = max(percentile(heights, 0.97), 0)

        let majorCM = majorM * 100
        let minorCM = minorM * 100
        let apexCM = apexM * 100
        // Axisymmetric: vertical thickness ≈ minor horizontal width.
        let thicknessCM = minorCM

        let volumeCM3 = Double.pi / 6.0 * majorCM * minorCM * thicknessCM

        // Only a rounded solid when it has genuine vertical bulk relative to width.
        let isRoundedSolid = minorCM > 0.5 && apexCM >= 0.25 * minorCM

        return ShapeFit(volumeCM3: volumeCM3, majorCM: majorCM, minorCM: minorCM, thicknessCM: thicknessCM, isRoundedSolid: isRoundedSolid)
    }

    private struct Pt { let x: Double; let z: Double }

    /// Convex hull of the points' XZ projection (Andrew's monotone chain). Returns
    /// the hull vertices in metres; the hull is density-independent — only the
    /// outermost points matter — so it gives a stable silhouette from sparse scans.
    private func convexHullXZ(_ points: [ColoredPoint]) -> [Pt] {
        var pts = points.map { Pt(x: Double($0.position.x), z: Double($0.position.z)) }
        pts.sort { $0.x == $1.x ? $0.z < $1.z : $0.x < $1.x }
        guard pts.count >= 3 else { return pts }

        func cross(_ o: Pt, _ a: Pt, _ b: Pt) -> Double {
            (a.x - o.x) * (b.z - o.z) - (a.z - o.z) * (b.x - o.x)
        }

        var lower: [Pt] = []
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        var upper: [Pt] = []
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        lower.removeLast(); upper.removeLast()
        return lower + upper
    }

    /// Major/minor extents (metres) of a hull: the major axis is the maximum
    /// caliper diameter (farthest vertex pair), the minor is the span perpendicular
    /// to it. Both derive from extreme points, so they don't move with point count.
    private func hullExtents(_ hull: [Pt]) -> (major: Double, minor: Double) {
        guard hull.count >= 2 else { return (0, 0) }
        var major = 0.0, ax = 1.0, az = 0.0
        for i in 0..<hull.count {
            for j in (i + 1)..<hull.count {
                let dx = hull[j].x - hull[i].x, dz = hull[j].z - hull[i].z
                let d = (dx * dx + dz * dz).squareRoot()
                if d > major { major = d; ax = dx / d; az = dz / d }
            }
        }
        guard major > 0 else { return (0, 0) }
        // Perpendicular (−az, ax): span of the hull across the major axis.
        var minP = Double.greatestFiniteMagnitude, maxP = -Double.greatestFiniteMagnitude
        for p in hull {
            let proj = -az * p.x + ax * p.z
            minP = Swift.min(minP, proj); maxP = Swift.max(maxP, proj)
        }
        return (major, maxP - minP)
    }

    private func percentile(_ sorted: [Double], _ p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(max(Int(Double(sorted.count - 1) * p), 0), sorted.count - 1)
        return sorted[idx]
    }

    // MARK: - Hole filling

    /// Fills empty cells that lie *inside* the captured footprint by averaging
    /// occupied neighbours. Each cell within the [min,max] cell-grid bounds whose
    /// neighbourhood contains enough real columns is treated as solid food the
    /// sparse scan simply missed. Iterated so coverage propagates across gaps
    /// without inflating beyond the footprint's bounding extent.
    ///
    /// Sparse scans of small items leave thin, elongated footprints where few
    /// empty cells ever reach a full 8-neighbour majority, so the threshold is
    /// kept low (3) and several passes let height propagate inward across gaps.
    private func fillInteriorHoles(_ columns: [CellKey: Float]) -> [CellKey: Float] {
        guard columns.count >= 3 else { return columns }

        let xs = columns.keys.map { $0.x }
        let zs = columns.keys.map { $0.z }
        guard let minX = xs.min(), let maxX = xs.max(),
              let minZ = zs.min(), let maxZ = zs.max() else { return columns }

        var grid = columns
        // Several passes let height propagate inward across multi-cell gaps.
        for _ in 0..<8 {
            var additions: [CellKey: Float] = [:]
            for x in minX...maxX {
                for z in minZ...maxZ {
                    let key = CellKey(x: x, z: z)
                    if grid[key] != nil { continue }
                    var sum: Float = 0
                    var n = 0
                    for dx in -1...1 {
                        for dz in -1...1 where !(dx == 0 && dz == 0) {
                            if let h = grid[CellKey(x: x + dx, z: z + dz)] {
                                sum += h; n += 1
                            }
                        }
                    }
                    // Require several neighbours so we fill true interior holes,
                    // not concave edges or stray outliers — but low enough to
                    // recover sparse, elongated footprints.
                    if n >= 3 { additions[key] = sum / Float(n) }
                }
            }
            if additions.isEmpty { break }
            grid.merge(additions) { a, _ in a }
        }
        return grid
    }

    private func cellKey(for position: SIMD3<Float>) -> CellKey {
        CellKey(
            x: Int(floor(position.x / cellSize)),
            z: Int(floor(position.z / cellSize))
        )
    }

    private func lowPercentileY(_ points: [ColoredPoint], percentile: Double) -> Float {
        let ys = points.map { $0.position.y }.sorted()
        let idx = min(max(Int(Double(ys.count) * percentile), 0), ys.count - 1)
        return ys[idx]
    }
}

private struct CellKey: Hashable {
    let x: Int
    let z: Int
}
