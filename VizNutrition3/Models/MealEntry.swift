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
        self.components = components
    }
}
