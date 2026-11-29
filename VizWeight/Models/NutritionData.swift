import Foundation

/// Where a per-100 g profile's numbers came from. Surfaced under every food
/// row as "Source: …" so a guessed or web-sourced profile is never mistaken
/// for a database match, and persisted on `FoodComponent` for history.
enum NutritionSource: String, Codable, Equatable {
    /// USDA FoodData Central generic row (Foundation / SR Legacy / FNDDS).
    case usda
    /// USDA FoodData Central Branded Foods row (manufacturer label data).
    case brandDB
    /// Read off the product's printed Nutrition Facts panel by the label scanner.
    case nutritionLabel
    /// Gemini Google-Search-grounded lookup; `sourceDetail` carries the domain.
    case webSearch
    /// Bundled CoFID (McCance & Widdowson 2021) lab data.
    case cofid
    /// Hardcoded category guess — no database matched.
    case estimate

    var displayName: String {
        switch self {
        case .usda: return "USDA"
        case .brandDB: return "Brand Database"
        case .nutritionLabel: return "Nutrition Label"
        case .webSearch: return "Web Search"
        case .cofid: return "CoFID"
        case .estimate: return "Estimate"
        }
    }
}

struct NutritionPer100g: Equatable {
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
    /// Which tier produced these numbers. Defaults from `isEstimate` so the
    /// pre-provenance call sites (USDA rows, flagged guesses) need no change.
    var source: NutritionSource
    /// Brand owner (Brand Database / Nutrition Label) or web domain (Web
    /// Search). Nil for USDA generic, CoFID and estimates.
    var sourceDetail: String?

    /// Brand-DB and label profiles describe the product as sold/eaten — per
    /// 100 g of what is in the package — so the SR-28/keyword refuse discount
    /// (a property of whole raw foods as purchased) must not be applied.
    var isEdibleBasis: Bool { source == .brandDB || source == .nutritionLabel }

    /// `matchedDescription` for display. The legacy "CoFID: " prefix stays in
    /// storage (RefuseAdjustment and tests read it) but is redundant next to a
    /// Source caption, so it is stripped here.
    var displayDescription: String? { Self.displayDescription(from: matchedDescription) }

    /// Same stripping for a persisted `FoodComponent.matchedDescription`, so
    /// History rows never read "Source: CoFID · CoFID: …".
    static func displayDescription(from raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let prefix = "CoFID: "
        return raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
    }

    init(
        foodName: String,
        calories: Double,
        protein: Double,
        carbohydrates: Double,
        fat: Double,
        fiber: Double,
        fdcId: Int? = nil,
        isEstimate: Bool = false,
        matchedDescription: String? = nil,
        source: NutritionSource? = nil,
        sourceDetail: String? = nil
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
        self.source = source ?? (isEstimate ? .estimate : .usda)
        self.sourceDetail = sourceDetail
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

    /// Energy-vs-macros sanity check (Atwater 4/4/9). Catches a misread label
    /// digit or a hallucinated web figure: kcal must sit within `tolerance` of
    /// 4P + 4C + 9F, or within 15 kcal for low-energy foods. Near-zero-energy
    /// profiles (water, diet soda) pass only with near-zero macros. Fibre sits
    /// inside carbohydrate on US labels and alcohol is never listed, so the
    /// tolerance is deliberately loose; a beer-like profile still fails.
    func atwaterPlausible(tolerance: Double = 0.25) -> Bool {
        guard calories.isFinite, protein.isFinite, carbohydrates.isFinite, fat.isFinite,
              calories >= 0, protein >= 0, carbohydrates >= 0, fat >= 0 else { return false }
        let computed = protein * 4 + carbohydrates * 4 + fat * 9
        if calories < 5 { return protein + carbohydrates + fat < 2 }
        let diff = abs(calories - computed)
        return diff <= tolerance * calories || diff <= 15
    }
}

/// Resolved macros for an item or a whole plate, always carried on a **tenths
/// grid**: every value is rounded to 0.1 at construction and after every sum,
/// and the UI prints grams to one decimal to match. Calories are shown as
/// whole kcal (`wholeKcalText`); only the display rounds, not these values.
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

    /// Display form of a calorie total shown to people: the nearest whole
    /// kcal (half rounds up, never "-0"). Results are estimates, and a tenth
    /// of a kcal suggests more accuracy than a scan has (guideline 1.4.1).
    /// Grams keep `tenthText`, where a 0.4 g value must not read 0.
    var wholeKcalText: String {
        let whole = rounded()
        return String(format: "%.0f", whole == 0 ? 0 : whole)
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
