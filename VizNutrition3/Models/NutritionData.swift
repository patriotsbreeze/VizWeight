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

/// Resolved macros for an item or a whole plate, always carried on a **tenths
/// grid**: every value is rounded to 0.1 at construction and after every sum,
/// and the UI prints one decimal to match.
///
/// Nothing here may be truncated to a whole number. A 0.4 g plate of fat
/// displayed through `Int()` reads 0 g, which is not "about right" — it is a
/// −100% error, and the validation corpus has enough sub-gram rows (one plate
/// carries 0.385 g of carbohydrate) that whole-number display was measuring
/// how often a method zeroes out a small plate rather than portion accuracy.
struct MealMacros {
    var calories: Double
    var protein: Double
    var carbohydrates: Double
    var fat: Double
    var fiber: Double

    static let zero = MealMacros(calories: 0, protein: 0, carbohydrates: 0, fat: 0, fiber: 0)

    init(calories: Double, protein: Double, carbohydrates: Double, fat: Double, fiber: Double) {
        self.calories = calories.roundedToTenth
        self.protein = protein.roundedToTenth
        self.carbohydrates = carbohydrates.roundedToTenth
        self.fat = fat.roundedToTenth
        self.fiber = fiber.roundedToTenth
    }

    /// Sums re-round: 0.1 has no exact binary representation, so accumulating
    /// tenths drifts (0.1 + 0.2 = 0.30000000000000004) and a long plate would
    /// leave the grid without this.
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

extension Double {
    /// Nearest 0.1. The nutrition grid — see `MealMacros`.
    var roundedToTenth: Double { (self * 10).rounded() / 10 }

    /// Display form of a macro or calorie value: one decimal, never truncated.
    var tenthText: String { String(format: "%.1f", self) }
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
