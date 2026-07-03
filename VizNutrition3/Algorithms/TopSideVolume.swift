import Foundation
import simd

/// Volume from two registered views: a top-down scan and a side scan, fused into
/// one world-space cloud by the capture accumulator.
///
/// Each view measures the axis the other measures badly:
/// - The **top** view samples the footprint outline (horizontal width) reliably —
///   it only needs the rim, which even a sparse scan captures.
/// - The **side** view samples the height directly, instead of inferring the apex
///   from grazing top-down returns (the failure that collapses a pure height map
///   on rounded food).
///
/// The food is sliced along its principal horizontal axis. For each slice the top
/// view gives the cross-slice width `w` and the side view gives the height `h`
/// above the table. The food rests flat on the table, so the perpendicular
/// cross-section is modelled as the upper half of an ellipse (semi-axes w/2 and
/// h), whose area is `π·w·h/4`. Integrating that over the axis yields the solid:
///
///     V = Σ  (π/4 · wᵢ · hᵢ) · Δu
///
/// This carries a mild shape prior (elliptical cross-section) but exploits exactly
/// the two measurements that are trustworthy, so it beats generic mesh integration
/// for the blobby single foods that dominate a plate.
final class TopSideVolume {
    private let sliceCount: Int

    init(sliceCount: Int = 60) {
        self.sliceCount = sliceCount
    }

    func computeVolume(from cloud: PointCloud, baseY: Float) -> Double {
        let pts = cloud.points
        guard pts.count >= 8 else { return 0 }

        // Principal horizontal axis (PCA of the XZ footprint) so slices run along
        // the food's long dimension regardless of how it's oriented on the plate.
        let mx = pts.reduce(Float(0)) { $0 + $1.position.x } / Float(pts.count)
        let mz = pts.reduce(Float(0)) { $0 + $1.position.z } / Float(pts.count)
        var sxx: Float = 0, szz: Float = 0, sxz: Float = 0
        for p in pts {
            let dx = p.position.x - mx, dz = p.position.z - mz
            sxx += dx * dx; szz += dz * dz; sxz += dx * dz
        }
        let theta = 0.5 * atan2(2 * sxz, sxx - szz)
        let cosT = cos(theta), sinT = sin(theta)

        // Project to (u = along major axis, v = perpendicular horizontal, h = height).
        struct P { let u: Float; let v: Float; let h: Float }
        let proj: [P] = pts.map { p in
            let dx = p.position.x - mx, dz = p.position.z - mz
            return P(
                u: dx * cosT + dz * sinT,
                v: -dx * sinT + dz * cosT,
                h: max(p.position.y - baseY, 0)
            )
        }

        let us = proj.map { $0.u }
        guard let uMin = us.min(), let uMax = us.max(), uMax > uMin else { return 0 }
        let du = (uMax - uMin) / Float(sliceCount)
        guard du > 0 else { return 0 }

        // Bucket points into slices along u.
        var buckets = [[P]](repeating: [], count: sliceCount)
        for p in proj {
            var idx = Int((p.u - uMin) / du)
            if idx >= sliceCount { idx = sliceCount - 1 }
            if idx < 0 { idx = 0 }
            buckets[idx].append(p)
        }

        var volumeM3 = 0.0
        var filled = 0
        for slice in buckets where slice.count >= 2 {
            let vs = slice.map { $0.v }
            let width = Double((vs.max() ?? 0) - (vs.min() ?? 0))       // top view → horizontal extent
            let hs = slice.map { $0.h }.sorted()
            // Robust top of the food in this slice (side view). 90th pct rejects a
            // stray high speckle while still tracking the true measured apex.
            let height = Double(hs[min(hs.count - 1, Int(Double(hs.count - 1) * 0.9))])
            guard width > 0, height > 0 else { continue }

            // Upper-half-ellipse cross-section: area = π/4 · width · height.
            let area = Double.pi / 4.0 * width * height
            volumeM3 += area * Double(du)
            filled += 1
        }

        let volumeCM3 = volumeM3 * 1_000_000  // m³ → cm³
        print("[Volume] topside: \(pts.count) pts, \(filled)/\(sliceCount) slices → \(String(format: "%.1f", volumeCM3)) cm³ (baseY \(String(format: "%.3f", baseY)))")
        return volumeCM3
    }
}
