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
        algorithmUsed: String = "voxel"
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
    }
}
