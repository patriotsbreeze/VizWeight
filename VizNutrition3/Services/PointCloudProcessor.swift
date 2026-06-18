import Foundation
import ARKit
import simd

final class PointCloudProcessor {

    func buildSegments(
        from cloud: PointCloud,
        foods: [FoodIdentification],
        camera: ARCamera?,
        imageSize: CGSize
    ) -> [FoodSegment] {
        foods.map { food in
            let subset = cloud.subset(
                within: food.normalizedBoundingBox,
                imageSize: imageSize,
                camera: camera
            )
            return FoodSegment(food: food, pointCloud: subset)
        }
    }

    func filterBackground(_ cloud: PointCloud, tableY: Float?) -> PointCloud {
        guard let tableY else { return cloud }
        return cloud.removingPlane(at: tableY, tolerance: 0.004)
    }

    /// Estimates the table/plate surface height as the mode of a Y histogram.
    /// The flat surface food rests on is the broadest horizontal region in a
    /// food-on-plate scan, so it dominates a single Y bin. Returns nil for empty
    /// or degenerate clouds.
    func detectTablePlaneY(_ cloud: PointCloud, binSize: Float = 0.003) -> Float? {
        guard cloud.points.count >= 10 else { return nil }

        var bins: [Int: Int] = [:]
        for p in cloud.points {
            bins[Int(floor(p.position.y / binSize)), default: 0] += 1
        }
        guard let (bin, _) = bins.max(by: { $0.value < $1.value }) else { return nil }

        // Centre of the most-populated bin.
        return (Float(bin) + 0.5) * binSize
    }
}
