import Foundation
import CoreGraphics

/// Shared identify → segment → per-item volume pipeline.
/// Used by both the single-meal `ResultsViewModel` and the before/after `ConsumedViewModel`.
struct MealAnalyzer {
    private let foodIDService = FoodIdentificationService()
    private let densityDB = DensityDatabaseService.shared
    private let voxelGrid = VoxelGrid()
    private let chbs = ConvexHullBySlices()

    /// Identifies foods in the frame and computes a geometric volume (cm³) for each.
    /// Returns one `FoodComponentResult` per identified food (mass/nutrition unresolved).
    func analyze(frame: CapturedFrame) async throws -> [FoodComponentResult] {
        let identified = try await foodIDService.identify(image: frame.rgbImage)

        let processor = PointCloudProcessor()
        let imageSize = CGSize(
            width: frame.rgbImage.size.width,
            height: frame.rgbImage.size.height
        )
        let segments = processor.buildSegments(
            from: frame.pointCloud,
            foods: identified,
            camera: frame.camera,
            imageSize: imageSize
        )

        var volumeMap: [String: Double] = [:]
        for segment in segments {
            let entry = densityDB.lookup(foodName: segment.food.name)
            let useChbs = entry?.algorithm == "chbs" || segment.food.isGranular
            let volume = useChbs
                ? chbs.computeVolume(from: segment.pointCloud)
                : voxelGrid.computeVolume(from: segment.pointCloud)
            volumeMap[segment.food.name] = max(volume, 0.1)
        }

        return identified.map { food in
            let volume = volumeMap[food.name] ?? 1.0
            let entry = densityDB.lookup(foodName: food.name)
            return FoodComponentResult(food: food, volumeCM3: volume, densityEntry: entry)
        }
    }
}
