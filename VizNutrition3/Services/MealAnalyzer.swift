import Foundation
import CoreGraphics

/// Shared identify → segment → per-item volume pipeline.
/// Used by both the single-meal `ResultsViewModel` and the before/after `ConsumedViewModel`.
struct MealAnalyzer {
    private let foodIDService = FoodIdentificationService()
    private let densityDB = DensityDatabaseService.shared
    private let heightMap = HeightMapVolume()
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

        // Remove the table/plate surface before segmenting so it can't inflate
        // any item's footprint. Columns are later integrated down to this plane.
        let tableY = processor.detectTablePlaneY(frame.pointCloud)
        let foodCloud = tableY.map { frame.pointCloud.keepingAbove(planeY: $0) }
            ?? frame.pointCloud

        let segments = processor.buildSegments(
            from: foodCloud,
            foods: identified,
            camera: frame.camera,
            imageSize: imageSize
        )

        var volumeMap: [String: Double] = [:]
        var densityMap: [String: DensityEntry?] = [:]

        for segment in segments {
            let name = segment.food.name
            // Density priors: curated local DB → Aqua-Calc measured → USDA derived.
            let entry: DensityEntry?
            if let local = densityDB.lookup(foodName: name) {
                entry = local
            } else if let aqua = await densityDB.lookupFromAquaCalc(foodName: name) {
                entry = aqua
            } else {
                entry = await densityDB.lookupFromUSDA(foodName: name)
            }
            densityMap[name] = entry

            // Drop plate rim / neighbouring-food points that fall inside the
            // rectangular bbox but aren't part of this item.
            let cleanCloud = segment.pointCloud.largestCluster()

            let useChbs = entry?.algorithm == "chbs" || segment.food.isGranular
            let volume = useChbs
                ? chbs.computeVolume(from: cleanCloud)
                : heightMap.computeVolume(from: cleanCloud, baseY: tableY)
            volumeMap[name] = max(volume, 0.1)
        }

        return identified.map { food in
            let volume = volumeMap[food.name] ?? 1.0
            let entry = densityMap[food.name] ?? densityDB.lookup(foodName: food.name)
            return FoodComponentResult(food: food, volumeCM3: volume, densityEntry: entry)
        }
    }
}
