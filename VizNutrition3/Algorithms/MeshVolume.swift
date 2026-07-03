import Foundation
import simd

/// Shape-agnostic volume estimator built on ARKit's reconstructed surface mesh.
///
/// Every earlier estimator embeds a shape assumption: the height map treats each
/// column as a vertical prism (right for flat food, wrong for a rounded dome),
/// the ellipsoid fit assumes a prolate spheroid (right for a kiwi, wrong for an
/// irregular chicken piece or a standing watermelon wedge). Tuning per food does
/// not generalise — each new food needs a new assumption.
///
/// A triangle mesh carries no shape assumption: it *is* the measured surface. We
/// take the food's slice of the scene mesh and integrate the signed volume each
/// triangle encloses with the table plane underneath it, via the divergence
/// theorem. For a triangle (a, b, c) the volume of the prism between it and the
/// plane y = baseY is its XZ-projected signed area times its mean height above
/// the plane. Summed over a closed-ish surface, upward faces add and downward
/// faces subtract, leaving exactly the solid between the surface and the table —
/// the open bottom is implicitly closed by the base plane. This works the same
/// for a wedge, a sphere, or a heap, with no per-food code.
final class MeshVolume {
    private let cellSize: Float

    init(cellSize: Float = 0.01) {
        self.cellSize = cellSize
    }

    /// - Parameters:
    ///   - triangles: world-space scene mesh (whole scene; this method crops it).
    ///   - footprint: cleaned point cloud of the target food; its occupied XZ
    ///     cells define which mesh triangles belong to this item, isolating it
    ///     from the plate and neighbouring foods.
    ///   - baseY: table surface height the columns integrate down to.
    /// - Returns: volume in cm³, or 0 when the region has too little mesh to trust
    ///   (caller should then fall back to a point-cloud estimator).
    struct Result {
        let volumeCM3: Double
        let triangleCount: Int
        let topCM: Double
    }

    func computeVolume(triangles: [MeshTriangle], footprint: PointCloud, baseY: Float) -> Result {
        guard footprint.points.count >= 4, !triangles.isEmpty else {
            return Result(volumeCM3: 0, triangleCount: 0, topCM: 0)
        }

        // Footprint cells (dilated one ring) mark where this food sits. A triangle
        // is part of the food when its centroid lands on one of these cells and
        // sits above the table.
        let cells = occupiedCells(footprint.points, dilate: 1)

        // Measured top of the food (robust max of the point cloud). Nothing can be
        // taller than the surface that was actually scanned, so this bounds the
        // integral: overlapping ARMeshAnchor chunks and stray high triangles would
        // otherwise inflate the signed sum far past the real solid (the wedge read
        // 154 cm³ vs ~50). Heights are clamped to this ceiling and triangles that
        // float above it are dropped.
        let ys = footprint.points.map { $0.position.y }.sorted()
        let topY = ys[min(ys.count - 1, Int(Double(ys.count - 1) * 0.98))]
        let maxHeight = max(topY - baseY, 0)
        let ceiling = topY + 0.01

        // Adjacent ARMeshAnchor chunks overlap, so the same surface patch is often
        // reconstructed twice. Both copies of an upward-facing triangle add their
        // full signed prism, double-counting that column (the height ceiling caps
        // magnitude but not duplication). Dedup by quantizing each triangle's
        // centroid to a fine (x, z, y) voxel and skipping repeats, so overlapping
        // chunks contribute the surface once.
        var seen = Set<VoxelKey>()
        var volumeM3 = 0.0
        var used = 0
        for tri in triangles {
            let c = tri.centroid
            // Skip mesh at or below the table (plate/table faces integrate to ~0
            // anyway) and any triangle floating above the measured food top.
            if c.y <= baseY + 0.002 || c.y > ceiling { continue }
            if !cells.contains(cellKey(c)) { continue }

            let vk = voxelKey(c)
            if !seen.insert(vk).inserted { continue }  // duplicate patch from an overlapping anchor

            volumeM3 += signedPrism(tri, baseY: baseY, maxHeight: maxHeight)
            used += 1
        }

        // Too few triangles → mesh hasn't covered this item; let caller fall back.
        guard used >= 8 else {
            print("[Volume] mesh: only \(used) tris in footprint — insufficient, falling back")
            return Result(volumeCM3: 0, triangleCount: used, topCM: Double(maxHeight * 100))
        }

        let volumeCM3 = abs(volumeM3) * 1_000_000  // m³ → cm³
        print("[Volume] mesh: \(used) tris in footprint, top \(String(format: "%.1f", maxHeight * 100))cm → \(String(format: "%.1f", volumeCM3)) cm³ (baseY \(String(format: "%.3f", baseY)))")
        return Result(volumeCM3: volumeCM3, triangleCount: used, topCM: Double(maxHeight * 100))
    }

    /// Volume of the prism between a triangle and the plane y = baseY: the signed
    /// XZ-projected area times the mean height of the three vertices above base.
    /// Each vertex height is clamped to [0, maxHeight] so noise above the measured
    /// food top can't inflate the result.
    private func signedPrism(_ tri: MeshTriangle, baseY: Float, maxHeight: Float) -> Double {
        let a = tri.a, b = tri.b, c = tri.c
        let cross: Float = (b.x - a.x) * (c.z - a.z) - (c.x - a.x) * (b.z - a.z)
        let signedAreaXZ: Float = 0.5 * cross
        let ha = min(max(a.y - baseY, 0), maxHeight)
        let hb = min(max(b.y - baseY, 0), maxHeight)
        let hc = min(max(c.y - baseY, 0), maxHeight)
        let meanHeight: Float = (ha + hb + hc) / 3.0
        return Double(signedAreaXZ * meanHeight)
    }

    private func occupiedCells(_ points: [ColoredPoint], dilate: Int) -> Set<CellKey> {
        var cells = Set<CellKey>()
        for p in points { cells.insert(cellKey(p.position)) }
        guard dilate > 0 else { return cells }
        var grown = cells
        for cell in cells {
            for dx in -dilate...dilate {
                for dz in -dilate...dilate {
                    grown.insert(CellKey(x: cell.x + dx, z: cell.z + dz))
                }
            }
        }
        return grown
    }

    private func cellKey(_ p: SIMD3<Float>) -> CellKey {
        CellKey(x: Int(floor(p.x / cellSize)), z: Int(floor(p.z / cellSize)))
    }

    private struct CellKey: Hashable {
        let x: Int
        let z: Int
    }

    /// Fine 3D voxel of a centroid, used to detect duplicate surface patches from
    /// overlapping mesh anchors. Half `cellSize` in XZ and 5 mm in Y is finer than
    /// a food's real curvature but coarse enough that two reconstructions of the
    /// same patch collapse to one key.
    private func voxelKey(_ p: SIMD3<Float>) -> VoxelKey {
        let fine = cellSize * 0.5
        return VoxelKey(
            x: Int(floor(p.x / fine)),
            y: Int(floor(p.y / 0.005)),
            z: Int(floor(p.z / fine))
        )
    }

    private struct VoxelKey: Hashable {
        let x: Int
        let y: Int
        let z: Int
    }
}
