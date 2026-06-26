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

    /// Fits a triaxial ellipsoid to the cluster using the footprint's principal
    /// horizontal extents (robust to diagonal orientation via PCA) and a vertical
    /// extent inferred from the same geometry.
    ///
    /// The two horizontal axes come from the silhouette, which sparse scans
    /// capture reliably. The vertical axis is taken as the larger of the captured
    /// apex height and the minor horizontal axis: a fruit resting on a table sits
    /// on its flattest side, so its vertical thickness is at least its narrowest
    /// horizontal width — which lets us recover height even when the dome itself
    /// returned almost no points.
    ///
    /// `isRoundedSolid` gates usage: an item only qualifies when it has real
    /// vertical bulk relative to its width, so flat / sliced / spread foods (where
    /// the height map is already correct) are never inflated.
    private func ellipsoidFit(_ points: [ColoredPoint], baseY: Float) -> ShapeFit {
        let n = Double(points.count)
        guard n >= 4 else { return ShapeFit(volumeCM3: 0, majorCM: 0, minorCM: 0, thicknessCM: 0, isRoundedSolid: false) }

        // PCA over XZ to find the footprint's principal axes.
        var mx = 0.0, mz = 0.0
        for p in points { mx += Double(p.position.x); mz += Double(p.position.z) }
        mx /= n; mz /= n

        var cxx = 0.0, cxz = 0.0, czz = 0.0
        for p in points {
            let dx = Double(p.position.x) - mx
            let dz = Double(p.position.z) - mz
            cxx += dx * dx; cxz += dx * dz; czz += dz * dz
        }
        cxx /= n; cxz /= n; czz /= n

        // Principal eigenvector of the symmetric 2×2 covariance.
        let trace = cxx + czz
        let disc = max(trace * trace / 4 - (cxx * czz - cxz * cxz), 0)
        let lambda1 = trace / 2 + disc.squareRoot()
        let e1x: Double, e1z: Double
        if abs(cxz) > 1e-12 {
            let vx = cxz, vz = lambda1 - cxx
            let mag = (vx * vx + vz * vz).squareRoot()
            e1x = vx / mag; e1z = vz / mag
        } else {
            (e1x, e1z) = cxx >= czz ? (1, 0) : (0, 1)
        }
        let e2x = -e1z, e2z = e1x  // perpendicular principal axis

        // Robust spans (trimmed) along each principal axis = horizontal diameters.
        var proj1: [Double] = []; proj1.reserveCapacity(points.count)
        var proj2: [Double] = []; proj2.reserveCapacity(points.count)
        for p in points {
            let dx = Double(p.position.x) - mx
            let dz = Double(p.position.z) - mz
            proj1.append(dx * e1x + dz * e1z)
            proj2.append(dx * e2x + dz * e2z)
        }
        let span1 = robustSpan(proj1)
        let span2 = robustSpan(proj2)
        let majorM = max(span1, span2)
        let minorM = min(span1, span2)

        // Apex height above the table (trimmed so a single stray point can't set it).
        let heights = points.map { Double($0.position.y - baseY) }.sorted()
        let apexM = max(percentile(heights, 0.97), 0)

        let majorCM = majorM * 100
        let minorCM = minorM * 100
        let apexCM = apexM * 100
        // Vertical thickness: a resting solid is at least as tall as its narrowest
        // horizontal width, and usually about that (it sits on its flattest side).
        // Allow the measured apex to raise it, but cap runaway apex values (a stray
        // tall point or unculled background) at 2.5× the minor axis.
        let thicknessCM = max(minorCM, min(apexCM, 2.5 * minorCM))

        let volumeCM3 = Double.pi / 6.0 * majorCM * minorCM * thicknessCM

        // Only treat as a rounded solid when it has genuine vertical bulk: the
        // apex must rise to a meaningful fraction of the minor horizontal width.
        // Flat spreads (apex ≪ width) fall through to the height map.
        let isRoundedSolid = minorCM > 0.5 && apexCM >= 0.25 * minorCM

        return ShapeFit(volumeCM3: volumeCM3, majorCM: majorCM, minorCM: minorCM, thicknessCM: thicknessCM, isRoundedSolid: isRoundedSolid)
    }

    private func robustSpan(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return max(percentile(sorted, 0.975) - percentile(sorted, 0.025), 0)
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
