import Foundation
import CoreGraphics

struct FoodIdentification: Codable, Identifiable {
    let id: UUID
    let name: String
    let normalizedBoundingBox: CGRect
    let isGranular: Bool
    let confidence: Double

    init(
        name: String,
        normalizedBoundingBox: CGRect,
        isGranular: Bool,
        confidence: Double = 1.0
    ) {
        self.id = UUID()
        self.name = name
        self.normalizedBoundingBox = normalizedBoundingBox
        self.isGranular = isGranular
        self.confidence = confidence
    }

    private enum CodingKeys: String, CodingKey {
        case name, normalizedBoundingBox, isGranular, confidence
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        name = try container.decode(String.self, forKey: .name)
        isGranular = try container.decodeIfPresent(Bool.self, forKey: .isGranular) ?? false
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0

        if let rect = try? container.decode(CGRect.self, forKey: .normalizedBoundingBox) {
            normalizedBoundingBox = rect
        } else {
            normalizedBoundingBox = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        }
    }
}

struct FoodSegment: Identifiable {
    let id: UUID
    let food: FoodIdentification
    let pointCloud: PointCloud
    var volumeCM3: Double = 0

    init(food: FoodIdentification, pointCloud: PointCloud) {
        self.id = UUID()
        self.food = food
        self.pointCloud = pointCloud
    }
}
