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
}
