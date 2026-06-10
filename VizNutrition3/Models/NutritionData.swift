import Foundation

struct NutritionPer100g {
    var foodName: String
    var calories: Double
    var protein: Double
    var carbohydrates: Double
    var fat: Double
    var fiber: Double
    var fdcId: Int?

    init(
        foodName: String,
        calories: Double,
        protein: Double,
        carbohydrates: Double,
        fat: Double,
        fiber: Double,
        fdcId: Int? = nil
    ) {
        self.foodName = foodName
        self.calories = calories
        self.protein = protein
        self.carbohydrates = carbohydrates
        self.fat = fat
        self.fiber = fiber
        self.fdcId = fdcId
    }

    func scaled(toGrams grams: Double) -> MealMacros {
        let factor = grams / 100.0
        return MealMacros(
            calories: calories * factor,
            protein: protein * factor,
            carbohydrates: carbohydrates * factor,
            fat: fat * factor,
            fiber: fiber * factor
        )
    }
}

struct MealMacros {
    var calories: Double
    var protein: Double
    var carbohydrates: Double
    var fat: Double
    var fiber: Double

    static let zero = MealMacros(calories: 0, protein: 0, carbohydrates: 0, fat: 0, fiber: 0)

    static func + (lhs: MealMacros, rhs: MealMacros) -> MealMacros {
        MealMacros(
            calories: lhs.calories + rhs.calories,
            protein: lhs.protein + rhs.protein,
            carbohydrates: lhs.carbohydrates + rhs.carbohydrates,
            fat: lhs.fat + rhs.fat,
            fiber: lhs.fiber + rhs.fiber
        )
    }
}

struct DensityEntry: Codable {
    let name: String
    let density_mean: Double
    let density_min: Double
    let density_max: Double
    let variance: Double
    let algorithm: String
    var aliases: [String]?
}
