import Foundation

/// Brand-awareness signal for the nutrition resolver. Decides whether USDA
/// Branded rows are offered at all and whether they rank ahead of the generic
/// tiers — "grilled chicken breast" must never resolve to a frozen-dinner row
/// just because one shares the words.
enum BrandHint: Equatable {
    /// Generic food, today's behaviour.
    case none
    /// The identifier saw commercial packaging but no legible brand.
    case packaged
    /// The user tapped a brand candidate / Branded row, or typed a brand.
    case brand(String)

    /// Folded into the nutrition cache key so a typed brand never returns a
    /// cached generic profile for the same words.
    var cacheKey: String {
        switch self {
        case .none: return "g"
        case .packaged: return "p"
        case .brand(let b): return "b:" + b.lowercased()
        }
    }

    var brandName: String? {
        if case .brand(let b) = self { return b }
        return nil
    }
}

/// What the confirm screen decided about one food beyond its name. The view
/// model keeps these keyed by `canonicalKey` so a brand pick or label scan made
/// at the "before" confirm carries over to the "after" confirm of the same food.
struct FoodResolution: Equatable {
    /// The generic food name that drives geometry, density and refuse.
    var chosenName: String
    var hint: BrandHint = .none
    /// Pre-resolved per-100 g profile (Branded row, label scan, or a tapped
    /// suggestion). When set, `compute()` uses it instead of `fetchNutrition`.
    var override: NutritionPer100g? = nil
    var overrideWarnings: [String] = []
    /// Kept so the after-confirm card can rebuild its selected state.
    var brandRow: BrandedFood? = nil
    var labelScan: LabelScanOutcome? = nil
    /// What the results row should call this food when a specific product was
    /// chosen ("Chobani Greek Yogurt, Plain, Nonfat"). Nil → `chosenName`.
    var displayName: String? = nil
}

/// One confirmed item: the (possibly renamed) identification that drives the
/// geometry pipeline, plus the nutrition decision that drives the lookup.
struct ConfirmedFood {
    var food: FoodIdentification
    var resolution: FoodResolution
}
