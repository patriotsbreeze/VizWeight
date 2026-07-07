import Foundation

struct NutritionPer100g {
    var foodName: String
    var calories: Double
    var protein: Double
    var carbohydrates: Double
    var fat: Double
    var fiber: Double
    var fdcId: Int?
    /// True when this profile is a hardcoded category guess (USDA lookup failed
    /// or returned nothing usable) rather than real database data. Surfaced in
    /// the UI so a guessed profile is never mistaken for a measured one.
    var isEstimate: Bool
    /// The USDA food description this profile was matched to (e.g. "Chicken,
    /// broilers or fryers, breast, meat only, cooked, roasted"). Shown in the UI
    /// so the user can catch a wrong match.
    var matchedDescription: String?

    init(
        foodName: String,
        calories: Double,
        protein: Double,
        carbohydrates: Double,
        fat: Double,
        fiber: Double,
        fdcId: Int? = nil,
        isEstimate: Bool = false,
        matchedDescription: String? = nil
    ) {
        self.foodName = foodName
        self.calories = calories
        self.protein = protein
        self.carbohydrates = carbohydrates
        self.fat = fat
        self.fiber = fiber
        self.fdcId = fdcId
        self.isEstimate = isEstimate
        self.matchedDescription = matchedDescription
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
    /// Standard deviation σ of the density prior in g/cm³ — despite the name,
    /// this is NOT σ². (JSON field name kept for compatibility with
    /// FoodDensityDatabase.json.) The DB values read as σ: chicken breast
    /// mean 1.02 ± 0.02 with a [0.96, 1.08] band ≈ ±3σ; salad 0.25 ± 0.18 with
    /// a [0.10, 0.65] band. Consumers needing variance must square it.
    let variance: Double
    let algorithm: String
    var aliases: [String]?
}
