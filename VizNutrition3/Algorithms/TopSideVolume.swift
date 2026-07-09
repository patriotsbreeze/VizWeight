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
/// view gives the cross-slice width `w` and the side view gives the peak height
/// `h` above the table. The perpendicular cross-section area is `fill · w · h`,
/// where the fill coefficient is measured from the slice's height profile rather
/// than assumed: `fill = clamp(mean_h / peak_h, 0.5, 1)`. A flat top gives `≈ 1`
/// (rectangle), a dome `≈ π/4` (half-ellipse), a cone `≈ 0.5` (triangle) — so one
/// formula fits all three. The 0.5 floor only stops an under-sampled slice from
/// collapsing; it sits below every common food profile.
///
///     V = (mean over slices of  fillᵢ · wᵢ · hᵢ) · (axis length)
///
/// This exploits exactly the two measurements that are trustworthy — footprint
/// width (top) and height (side) — plus a data-driven cross-section fill, so it
/// beats generic mesh integration for the single foods that dominate a plate.
final class TopSideVolume {
    private let sliceCount: Int

    init(sliceCount: Int = 60) {
        self.sliceCount = sliceCount
    }

    struct Result {
        let volumeCM3: Double
        let overhang: Bool
        let fill: Double
        let aspect: Double
        let tallRatio: Double   // maxPeak / min horizontal footprint
    }

    func computeVolume(from cloud: PointCloud, baseY: Float) -> Result {
        let pts = cloud.points
        guard pts.count >= 8 else { return Result(volumeCM3: 0, overhang: false, fill: 0, aspect: 0, tallRatio: 0) }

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

        let zero = Result(volumeCM3: 0, overhang: false, fill: 0, aspect: 0, tallRatio: 0)

        // Horizontal outlier rejection (median ± 4·MAD per axis). Misregistered
        // points (SLAM drift between the top and side views) or a neighbouring
        // sliver surviving the cluster pass sit far from the food's bulk along
        // u/v and stretch the raw extent — corrupting the aspect ratio (a real
        // round peach read 0.40 and missed the spheroid model), the tall ratio,
        // and the end spans of the integral. MAD scales with the food itself:
        // for any roughly uniform footprint 4·MAD ≳ the full extent, so a clean
        // cloud (box, taper, sphere) loses nothing — unlike a fixed percentile
        // trim, which shaved real tips off tapered shapes.
        func medianMAD(_ values: [Float]) -> (median: Float, mad: Float) {
            let sorted = values.sorted()
            let m = sorted[sorted.count / 2]
            let devs = sorted.map { abs($0 - m) }.sorted()
            return (m, devs[devs.count / 2])
        }
        let (uMed, uMAD) = medianMAD(proj.map { $0.u })
        let (vMed, vMAD) = medianMAD(proj.map { $0.v })
        let uTol = max(4 * uMAD, 0.005)  // never tighter than 5 mm
        let vTol = max(4 * vMAD, 0.005)
        let inliers = proj.filter { abs($0.u - uMed) <= uTol && abs($0.v - vMed) <= vTol }
        let cleaned = inliers.count >= 8 ? inliers : proj

        let us = cleaned.map { $0.u }
        guard let uMin = us.min(), let uMax = us.max(), uMax > uMin else { return zero }
        let du = (uMax - uMin) / Float(sliceCount)
        guard du > 0 else { return zero }

        // Bucket points into slices along u.
        var buckets = [[P]](repeating: [], count: sliceCount)
        for p in cleaned {
            var idx = Int((p.u - uMin) / du)
            if idx >= sliceCount { idx = sliceCount - 1 }
            if idx < 0 { idx = 0 }
            buckets[idx].append(p)
        }

        // Per-slice geometry: width (top footprint) and peak height (side).
        struct Slab { let u: Double; let width: Double; let peak: Double; let meanH: Double; let count: Int }
        var slabs: [Slab] = []
        for (idx, slice) in buckets.enumerated() where slice.count >= 2 {
            let vs = slice.map { Double($0.v) }.sorted()
            // Footprint width from the top view. Discrete (voxelised) samples miss
            // the true rim by up to one sample pitch across the slice, chronically
            // under-reading width — badly on small curved items. Add back the
            // median inter-sample gap (≈ the pitch) to recover the edge; this is a
            // no-op for dense clouds where the gap → 0.
            var width = (vs.last ?? 0) - (vs.first ?? 0)
            if vs.count >= 3 {
                var gaps: [Double] = []
                for i in 1..<vs.count { let g = vs[i] - vs[i - 1]; if g > 1e-6 { gaps.append(g) } }
                if !gaps.isEmpty { gaps.sort(); width += gaps[gaps.count / 2] }
            }
            let hs = slice.map { $0.h }.sorted()
            // Robust top of the food in this slice (side view). 90th pct rejects a
            // stray high speckle while still tracking the true measured apex.
            let peak = Double(hs[min(hs.count - 1, Int(Double(hs.count - 1) * 0.9))])
            guard width > 0, peak > 0 else { continue }

            let meanH = Double(slice.reduce(Float(0)) { $0 + $1.h }) / Double(slice.count)
            let uCenter = Double(uMin) + (Double(idx) + 0.5) * Double(du)
            slabs.append(Slab(u: uCenter, width: width, peak: peak, meanH: meanH, count: slice.count))
        }

        guard !slabs.isEmpty else { return zero }

        let maxWidth = slabs.map { $0.width }.max() ?? 0   // widest cross-slice (≈ equator)
        let maxPeak = Double(cleaned.map { $0.h }.max() ?? 0)
        let length = Double(uMax - uMin)

        // Cross-section fill = mean_h / peak_h: the fraction of the w×h bounding box
        // the solid occupies (≈1 flat top, ≈π/4 dome, ≈0.5 cone). It is a shape
        // property that's ~constant along the axis, so estimate ONE value from the
        // well-populated slabs — a sparse tip slab has too few height samples for a
        // reliable ratio and would spuriously collapse to the floor, under-reading
        // tapered shapes (an ellipsoid dropped ~15%). Point-weight the estimate,
        // fall back to all slabs if none are dense, clamp to [0.5, 1].
        let dense = slabs.filter { $0.count >= 6 }
        let fillSource = dense.isEmpty ? slabs : dense
        let sumMean = fillSource.reduce(0.0) { $0 + $1.meanH * Double($1.count) }
        let sumPeak = fillSource.reduce(0.0) { $0 + $1.peak * Double($1.count) }
        let fill = sumPeak > 0 ? min(max(sumMean / sumPeak, 0.5), 1.0) : Double.pi / 4

        // Midpoint integration: each populated slice owns the u-span to the
        // midpoints of its neighbours, ends extending to the cloud extent. This
        // bridges empty slices (sampling gaps) without the bias of a plain
        // mean-area×length, which under-reads shapes whose cross-section varies
        // along the axis (an ellipsoid's near-zero tip slices would drag the mean
        // down). Spans sum to the full length, so a constant-area box stays exact
        // and a tapering ellipsoid/cone integrates correctly.
        var volumeM3 = 0.0
        for i in slabs.indices {
            let lo = i == 0 ? Double(uMin) : (slabs[i - 1].u + slabs[i].u) / 2
            let hi = i == slabs.count - 1 ? Double(uMax) : (slabs[i].u + slabs[i + 1].u) / 2
            let area = fill * slabs[i].width * slabs[i].peak
            volumeM3 += area * (hi - lo)
        }
        let filled = slabs.count

        // Overhang correction. The slice integral assumes every slice's width
        // extends straight down to the table. That's right for a food whose widest
        // part sits ON the table (box, wedge, cone, half-dome) but badly wrong for
        // one that bulges at mid-height and curves back UNDER — a whole peach/apple
        // resting on a small contact patch. There the base-column counts the empty
        // wedge beneath the curve and over-reads 2–3× (a scanned peach read 528 cm³
        // vs ~150 real). Detect it from the height-layered footprint: an overhang
        // means the widest layer sits well above the table AND the base layer is
        // much narrower. When so, model the item as a spheroid (π/6·L·W·H — exactly
        // (4/3)πr³ for a sphere) and take the smaller of the two, since the column
        // is the loose upper bound. A cone (widest at base) and a box (uniform
        // width) both fail the test and are untouched.
        let layerCount = 12
        var layerMinV = [Double](repeating: .greatestFiniteMagnitude, count: layerCount)
        var layerMaxV = [Double](repeating: -.greatestFiniteMagnitude, count: layerCount)
        var layerN = [Int](repeating: 0, count: layerCount)
        for p in cleaned {
            var li = Int((Double(p.h) / maxPeak) * Double(layerCount))
            li = min(max(li, 0), layerCount - 1)
            layerMinV[li] = min(layerMinV[li], Double(p.v))
            layerMaxV[li] = max(layerMaxV[li], Double(p.v))
            layerN[li] += 1
        }
        // A layer only counts if it has real point support: a handful of noise /
        // misregistered points near the table otherwise fabricates a "narrow
        // base" and flips a flat item into the spheroid overhang model.
        let minLayerSupport = max(3, pts.count / 100)
        let layerW = (0..<layerCount).map {
            layerN[$0] >= minLayerSupport && layerMaxV[$0] > layerMinV[$0]
                ? layerMaxV[$0] - layerMinV[$0] : 0
        }
        let maxLayerW = layerW.max() ?? 0
        let widestIdx = layerW.firstIndex(of: maxLayerW) ?? 0
        let widestFrac = (Double(widestIdx) + 0.5) / Double(layerCount)
        let baseLayerW = layerW.first(where: { $0 > 0 }) ?? maxLayerW
        let baseNarrowing = maxLayerW > 0 && widestFrac > 0.3 && baseLayerW < 0.75 * maxLayerW

        // A top-dominant scan never sees a round item narrow below its equator, so
        // base-narrowing alone misses it. Add a second trigger visible from the top:
        // a whole fruit is roughly as tall as it is wide (tall), has a round
        // footprint (L≈W) and a domed top (fill ≈ π/4). A cone (fill ≈ 0.5) and a
        // flat-topped box/cylinder (fill ≈ 1) fall outside the dome band; flat foods
        // fail the tall test; an elongated wedge (e.g. a watermelon slice, which is
        // also tall and would otherwise be mis-modelled) fails the round-footprint
        // test and stays on the accurate slice integration.
        let minFootprint = min(length, maxWidth)
        let tall = minFootprint > 0 && maxPeak >= 0.6 * minFootprint
        // Dome band lower bound 0.64: a real scanned peach measured fill 0.66
        // and must qualify; the synthetic cone measures ≈0.61 and must not.
        let domeTop = fill >= 0.64 && fill <= 0.90
        let aspect = length > 0 ? maxWidth / length : 0
        let roundFootprint = aspect >= 0.7 && aspect <= 1.0 / 0.7
        let roundedSolid = tall && domeTop && roundFootprint

        let overhang = baseNarrowing || roundedSolid
        if overhang {
            // Base-column is invalid here (it counts the empty wedge under the
            // curve), so replace it with the spheroid model rather than blending —
            // the slice value is unreliable for an overhang and can land on either
            // side depending on how much of the underside was sampled.
            volumeM3 = Double.pi / 6.0 * length * maxWidth * maxPeak
        }

        let volumeCM3 = volumeM3 * 1_000_000  // m³ → cm³
        let tallRatio = minFootprint > 0 ? maxPeak / minFootprint : 0
        print("[Volume] topside: \(pts.count) pts, \(filled)/\(sliceCount) slices, overhang \(overhang) (baseNarrow \(baseNarrowing) rounded \(roundedSolid) fill \(String(format: "%.2f", fill)) aspect \(String(format: "%.2f", aspect)) tall \(String(format: "%.2f", tallRatio))) → \(String(format: "%.1f", volumeCM3)) cm³ (baseY \(String(format: "%.3f", baseY)))")
        return Result(volumeCM3: volumeCM3, overhang: overhang, fill: fill, aspect: aspect, tallRatio: tallRatio)
    }
}
