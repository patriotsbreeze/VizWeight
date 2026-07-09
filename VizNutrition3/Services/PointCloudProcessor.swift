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
}
