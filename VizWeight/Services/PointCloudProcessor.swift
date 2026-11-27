import Foundation
import ARKit
import simd

final class PointCloudProcessor {

    func buildSegments(
        from cloud: PointCloud,
        foods: [FoodIdentification],
        camera: ARCamera?,
        imageSize: CGSize,
        masks: [SegmentMask?] = []
    ) -> [FoodSegment] {
        foods.enumerated().map { i, food in
            let subset = cloud.subset(
                within: food.normalizedBoundingBox,
                imageSize: imageSize,
                camera: camera,
                mask: i < masks.count ? masks[i] : nil
            )
            return FoodSegment(food: food, pointCloud: subset)
        }
    }

    func filterBackground(_ cloud: PointCloud, tableY: Float?) -> PointCloud {
        guard let tableY else { return cloud }
        return cloud.removingPlane(at: tableY, tolerance: 0.004)
    }

    /// Detects a flat horizontal sheet (plate or table surface) at the BOTTOM of
    /// a single food segment and returns the Y just above it, or nil when the
    /// segment has no such sheet.
    ///
    /// The global table plane is the mode of the whole scene, but food often
    /// sits on a plate ABOVE that plane — the plate ring inside the bbox then
    /// survives the global cut, stays 8-connected to the food, and stretches the
    /// footprint (a real scan read a round peach at aspect 0.26 / 2.5× volume).
    /// A sheet shows up as one dominant thin Y-bin near the segment's bottom; a
    /// dome/box spreads its heights across many bins. Callers must guard the
    /// cut: a flat-topped food's top face is also one dominant bin, but cutting
    /// it would delete most of the segment — so revert when too little remains.
    func detectSegmentSheetY(_ cloud: PointCloud, binSize: Float = 0.003) -> Float? {
        guard cloud.points.count >= 50 else { return nil }
        let ys = cloud.points.map { $0.position.y }
        guard let minY = ys.min(), let maxY = ys.max() else { return nil }
        // A sheet only makes sense under something taller than itself.
        guard maxY - minY > 0.03 else { return nil }

        var bins: [Int: Int] = [:]
        var maxBin = 0
        for y in ys {
            let b = Int((y - minY) / binSize)
            bins[b, default: 0] += 1
            maxBin = max(maxBin, b)
        }

        // Flatness signature: a table/plate strip concentrates in a ~6 mm layer
        // (two bins — real tables tilt a few mm across a bbox, so a single 3 mm
        // bin misses them), while a dome's base ring spreads thinner per layer
        // (a hemisphere holds ~17% of its surface in any 6 mm zone). Scan 2-bin
        // windows near the bottom for one holding ≥20% of the segment.
        // Window must start within 9 mm of the base: sheet residue left by the
        // global plane cut is thin and bottom-hugging, while a dome's own rings
        // at 15+ mm can concentrate ~20% of a grid-sampled cloud and would
        // false-trigger a wider search.
        let searchTop = Int(0.009 / binSize)
        for b in 0...min(searchTop, maxBin) {
            let windowCount = (bins[b] ?? 0) + (bins[b + 1] ?? 0)
            if windowCount * 5 >= cloud.points.count {
                return minY + Float(b + 2) * binSize
            }
        }
        return nil
    }

    /// Estimates the table/plate surface height as the mode of a Y histogram,
    /// considering ONLY surfaces near the top of the scene. The table the food
    /// sits on is within ~0.4 m of the food's top; a visible floor ~0.7–1 m
    /// below otherwise wins the global histogram (a real scan locked onto the
    /// floor at −1.14 and measured every fruit's height from it). The scene top
    /// is the 99th-percentile Y so one noise flier can't drag the window up
    /// past the table. Returns nil for empty or degenerate clouds.
    func detectTablePlaneY(_ cloud: PointCloud, binSize: Float = 0.003) -> Float? {
        guard cloud.points.count >= 10 else { return nil }

        let ys = cloud.points.map { $0.position.y }.sorted()
        let topY = ys[Int(Double(ys.count - 1) * 0.99)]
        let floorCutoff = topY - 0.40

        var bins: [Int: Int] = [:]
        for p in cloud.points where p.position.y >= floorCutoff {
            bins[Int(floor(p.position.y / binSize)), default: 0] += 1
        }
        guard let (bin, _) = bins.max(by: { $0.value < $1.value }) else { return nil }

        // Centre of the most-populated bin.
        return (Float(bin) + 0.5) * binSize
    }

    /// The support surface an item actually rests on, measured per item.
    ///
    /// The global table plane can lock 2–3 cm below the true support (dark
    /// reflective counters return noisy depth; food often sits on a plate above
    /// the table). Every base-integrating estimator then fills a phantom column
    /// of footprint × offset under the food — an additive error the scale weight
    /// absorbs in weighted modes but that passes straight into the photo-only
    /// mass. This measures the plate/table height from a ring of scene points
    /// directly around the item's footprint, falling back to the item's own
    /// visible floor when nothing beside it returned depth.
    struct LocalSupport {
        let baseY: Float           // corrected integration base
        let source: Source
        let raisedM: Float         // baseY − globalBaseY (0 when unchanged)
        enum Source: String { case ring, itemFloor, global }
    }

    /// Raise-only and bounded: never returns a base below `globalBaseY`, never
    /// above the item's own floor, and never more than `maxRaise` above the
    /// global base — so a corrected volume can only shrink, and by a bounded
    /// amount. The bound protects items whose LOWER geometry the sensor missed
    /// (dark liquid in a glass, dark-skinned fruit): their visible floor can sit
    /// far above the true support, and an uncapped floor-fallback would shave
    /// most of the item.
    func detectLocalSupportY(
        item: PointCloud,
        scene: PointCloud,
        globalBaseY: Float,
        deadZone: Float = 0.006,
        cellSize: Float = 0.01,
        ringInnerDilate: Int = 2,
        ringOuterDilate: Int = 5,
        maxRaise: Float = 0.04
    ) -> LocalSupport {
        let unchanged = LocalSupport(baseY: globalBaseY, source: .global, raisedM: 0)
        guard item.points.count >= 20 else { return unchanged }

        // Item floor: 5th-percentile Y, robust to a few low fliers.
        let itemYs = item.points.map { $0.position.y }.sorted()
        let itemFloorY = itemYs[Int(Double(itemYs.count - 1) * 0.05)]

        struct GridCell: Hashable { let x: Int; let z: Int }
        func cell(_ p: SIMD3<Float>) -> GridCell {
            GridCell(x: Int(floor(p.x / cellSize)), z: Int(floor(p.z / cellSize)))
        }
        func dilate(_ cells: Set<GridCell>, by r: Int) -> Set<GridCell> {
            var out = Set<GridCell>()
            for c in cells {
                for dx in -r...r {
                    for dz in -r...r { out.insert(GridCell(x: c.x + dx, z: c.z + dz)) }
                }
            }
            return out
        }
        var footprint = Set<GridCell>()
        for p in item.points { footprint.insert(cell(p.position)) }
        let annulus = dilate(footprint, by: ringOuterDilate)
            .subtracting(dilate(footprint, by: ringInnerDilate))

        // Support candidates beside the item. The band's upper bound (item floor
        // + 1 cm) is the robustness trick: a support surface cannot be above the
        // item's bottom, so neighbouring food bulk and bowl rims are excluded,
        // while a neighbour's own contact ring at plate height reinforces the
        // correct mode. The maxRaise term keeps a false-high item floor (bottom
        // geometry the sensor missed) from widening the band into neighbour bulk.
        let bandLow = globalBaseY - 0.005
        let bandHigh = min(itemFloorY + 0.010, globalBaseY + maxRaise + 0.010)
        var ringYs: [Float] = []
        for p in scene.points {
            let y = p.position.y
            guard y >= bandLow, y <= bandHigh else { continue }
            if annulus.contains(cell(p.position)) { ringYs.append(y) }
        }

        var candidate: Float
        var source: LocalSupport.Source
        var ringY: Float? = nil
        if ringYs.count >= 40, let minY = ringYs.min() {
            // Mode of a 3 mm histogram (detectTablePlaneY style), but the winning
            // 2-bin window must hold ≥20% of ring points — diffuse multipath
            // noise on a reflective counter can't fake a surface.
            let binSize: Float = 0.003
            var bins: [Int: Int] = [:]
            for y in ringYs { bins[Int((y - minY) / binSize), default: 0] += 1 }
            var bestBin = 0
            var bestCount = -1
            // Sorted keys: ties resolve to the LOWER window deterministically
            // (Dictionary order is hash-seeded per launch), matching the
            // raise-only conservative bias.
            for b in bins.keys.sorted() {
                let windowCount = (bins[b] ?? 0) + (bins[b + 1] ?? 0)
                if windowCount > bestCount { bestCount = windowCount; bestBin = b }
            }
            if bestCount * 5 >= ringYs.count {
                ringY = minY + (Float(bestBin) + 1.0) * binSize  // window centre
            }
        }
        if let ringY {
            candidate = ringY
            source = .ring
        } else {
            // Nothing usable beside the item (dark table swallowed the LiDAR
            // return): the item's own visible floor is the only evidence left.
            // ε = the 5 mm global-cut tolerance plus margin, so contact points
            // shaved by that cut don't make the floor read high.
            candidate = itemFloorY - 0.008
            source = .itemFloor
        }

        // Raise-only, never above the item's own floor (small margin for
        // floor-percentile noise), and never more than maxRaise above the
        // global base — an occluded item bottom must not shave the item.
        let clamped = min(candidate, itemFloorY + 0.003, globalBaseY + maxRaise)
        guard clamped - globalBaseY > deadZone else { return unchanged }
        return LocalSupport(baseY: clamped, source: source, raisedM: clamped - globalBaseY)
    }
}
