import Foundation
import CoreGraphics

struct FoodIdentification: Codable, Identifiable {
    let id: UUID
    let name: String
    let normalizedBoundingBox: CGRect
    let isGranular: Bool
    let confidence: Double
    /// Other plausible names for this item, best-first, from the identifier.
    /// Surfaced in the multi-view confirm step so the user can correct a
    /// misidentification before it drives density/nutrition lookups.
    let alternatives: [String]
    /// True when the item as scanned includes parts that will not be eaten
    /// (peel, pit/stone, shell, bone). Gates the refuse discount in
    /// `RefuseAdjustment` — the scan measures whole-object mass, but nutrition
    /// profiles are per 100 g edible.
    let hasInedibleParts: Bool

    init(
        name: String,
        normalizedBoundingBox: CGRect,
        isGranular: Bool,
        confidence: Double = 1.0,
        alternatives: [String] = [],
        hasInedibleParts: Bool = false
    ) {
        self.id = UUID()
        self.name = name
        self.normalizedBoundingBox = normalizedBoundingBox
        self.isGranular = isGranular
        self.confidence = confidence
        self.alternatives = alternatives
        self.hasInedibleParts = hasInedibleParts
    }

    /// Returns a copy with a corrected name (same geometry / granularity), used
    /// when the user picks a different label in the confirm step. The physical
    /// state (`hasInedibleParts`) carries through — a rename relabels the same
    /// object; RefuseAdjustment's edible-only keywords handle renames that
    /// assert an edible-basis food.
    func renamed(to newName: String) -> FoodIdentification {
        FoodIdentification(
            name: newName,
            normalizedBoundingBox: normalizedBoundingBox,
            isGranular: isGranular,
            confidence: confidence,
            alternatives: alternatives,
            hasInedibleParts: hasInedibleParts
        )
    }

    private enum CodingKeys: String, CodingKey {
        case name, normalizedBoundingBox, isGranular, confidence, alternatives, hasInedibleParts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        name = try container.decode(String.self, forKey: .name)
        isGranular = try container.decodeIfPresent(Bool.self, forKey: .isGranular) ?? false
        hasInedibleParts = try container.decodeIfPresent(Bool.self, forKey: .hasInedibleParts) ?? false
        confidence = try container.decodeIfPresent(Double.self, forKey: .confidence) ?? 1.0
        alternatives = try container.decodeIfPresent([String].self, forKey: .alternatives) ?? []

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
