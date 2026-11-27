import Foundation
import SwiftData

@Model
final class MealEntry {
    var id: UUID
    var timestamp: Date
    var photoData: Data?
    var totalCalories: Double
    var totalProtein: Double
    var totalCarbs: Double
    var totalFat: Double
    var totalFiber: Double
    var scaledWeightGrams: Double
    var notes: String

    // "scanned" (single served meal) or "consumed" (before/after eaten amount).
    var mealType: String = "scanned"
    // Consumed-mode extras (gross plate+food weights; plate cancels in the difference).
    var photoDataAfter: Data? = nil
    var grossWeightBefore: Double = 0
    var grossWeightAfter: Double = 0
    var consumedWeightGrams: Double = 0
    /// Σ over food keys of max(0, before − after volume), cm³
    /// (`ConsumedViewModel.volumeEatenCM3`) — the denominator of the plate's
    /// implied density (consumed ÷ this) that History shows for weighed
    /// meals. 0 for single-meal entries and meals saved before it was
    /// recorded, which hides the line. Defaulted so the migration stays
    /// lightweight.
    var volumeEatenCM3: Double = 0

    @Relationship(deleteRule: .cascade)
    var components: [FoodComponent]

    init(
        timestamp: Date = .now,
        photoData: Data? = nil,
        totalCalories: Double = 0,
        totalProtein: Double = 0,
        totalCarbs: Double = 0,
        totalFat: Double = 0,
        totalFiber: Double = 0,
        scaledWeightGrams: Double = 0,
        notes: String = "",
        mealType: String = "scanned",
        photoDataAfter: Data? = nil,
        grossWeightBefore: Double = 0,
        grossWeightAfter: Double = 0,
        consumedWeightGrams: Double = 0,
        volumeEatenCM3: Double = 0,
        components: [FoodComponent] = []
    ) {
        self.id = UUID()
        self.timestamp = timestamp
        self.photoData = photoData
        self.totalCalories = totalCalories
        self.totalProtein = totalProtein
        self.totalCarbs = totalCarbs
        self.totalFat = totalFat
        self.totalFiber = totalFiber
        self.scaledWeightGrams = scaledWeightGrams
        self.notes = notes
        self.mealType = mealType
        self.photoDataAfter = photoDataAfter
        self.grossWeightBefore = grossWeightBefore
        self.grossWeightAfter = grossWeightAfter
        self.consumedWeightGrams = consumedWeightGrams
        self.volumeEatenCM3 = volumeEatenCM3
        self.components = components
    }
}
