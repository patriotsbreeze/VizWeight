import Foundation
import SwiftData

@Model
final class FoodComponent {
    var id: UUID
    var name: String
    var resolvedMassGrams: Double
    var volumeCM3: Double
    var densityGPerCM3: Double
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    var fiber: Double
    var algorithmUsed: String
    /// Compact volume-estimator diagnostic (method, base, top, tris, pts).
    /// Surfaced in the meal detail view for on-device inspection. Defaulted so
    /// existing stored meals migrate without loss.
    var volumeDebug: String = ""
    /// `NutritionSource.rawValue` of the per-100 g profile behind the macros
    /// ("usda", "brandDB", "nutritionLabel", "webSearch", "cofid", "estimate").
    /// Empty for meals saved before provenance was recorded — the detail view
    /// hides the Source caption rather than inventing one. Defaulted so the
    /// SwiftData migration stays lightweight, like `volumeDebug`.
    var nutritionSource: String = ""
    /// The database row / product / page the profile was matched to.
    var matchedDescription: String = ""
    /// Brand owner (Brand Database, Nutrition Label) or web domain (Web Search).
    var sourceDetail: String = ""
    /// True when the user moved the results-screen portion slider off the
    /// app's estimate, so `resolvedMassGrams` is their number, not the scan's.
    var portionAdjusted: Bool = false

    init(
        name: String,
        resolvedMassGrams: Double = 0,
        volumeCM3: Double = 0,
        densityGPerCM3: Double = 1.0,
        calories: Double = 0,
        protein: Double = 0,
        carbs: Double = 0,
        fat: Double = 0,
        fiber: Double = 0,
        algorithmUsed: String = "voxel",
        volumeDebug: String = "",
        nutritionSource: String = "",
        matchedDescription: String = "",
        sourceDetail: String = "",
        portionAdjusted: Bool = false
    ) {
        self.id = UUID()
        self.name = name
        self.resolvedMassGrams = resolvedMassGrams
        self.volumeCM3 = volumeCM3
        self.densityGPerCM3 = densityGPerCM3
        self.calories = calories
        self.protein = protein
        self.carbs = carbs
        self.fat = fat
        self.fiber = fiber
        self.algorithmUsed = algorithmUsed
        self.volumeDebug = volumeDebug
        self.nutritionSource = nutritionSource
        self.matchedDescription = matchedDescription
        self.sourceDetail = sourceDetail
        self.portionAdjusted = portionAdjusted
    }
}
