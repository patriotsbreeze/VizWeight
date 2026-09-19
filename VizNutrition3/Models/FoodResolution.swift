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

/// Which of a food's override slots set its nutrition. Overrides are
/// last-write-wins: the most recent brand pick, tapped suggestion or scan is
/// the one `compute()` uses, and the others stay on the resolution as
/// carried (losing) payloads so the after-confirm card can re-show them.
enum NutritionOverrideSource: String, Equatable {
    /// A USDA Branded row picked from the product picker.
    case brandRow
    /// A row tapped in the free-text search (generic USDA or Branded).
    case suggestion
    /// A label or barcode scan — `LabelScanOutcome.sourceKind` says which.
    case scan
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
    /// The most recent scan of either kind (label photo or barcode lookup —
    /// see `LabelScanOutcome.sourceKind`). Always carried, even when a later
    /// brand pick or suggestion superseded it (`overrideSource != .scan`).
    var labelScan: LabelScanOutcome? = nil
    /// What the results row should call this food when a specific product was
    /// chosen ("Chobani Greek Yogurt, Plain, Nonfat"). Nil → `chosenName`.
    var displayName: String? = nil
    /// Which slot `override` came from. Nil when nothing overrides the resolver.
    var overrideSource: NutritionOverrideSource? = nil
    /// Pieces of the winner's countable serving unit ("3 COOKIES" → cookies)
    /// counted on the before plate by `PieceCountService`; nil when the
    /// serving is not countable, the count failed, or `compute()` has not
    /// run. Set by `ConsumedViewModel.compute()` only on anchored plates.
    var pieceCount: Double? = nil
    /// Same count on the after plate; nil when the item was absent from the
    /// after scan, there was no after scan, or its pieces went uncounted.
    var pieceCountAfter: Double? = nil

    /// The label serving to DISPLAY (slider text): the winner's serving first,
    /// then any serving another carried payload knows. Permissive on purpose —
    /// a serving line is useful context even when that payload lost.
    var serving: ServingSize? {
        anchorServing
            ?? brandRow?.serving
            ?? labelScan?.servingSize
            ?? labelScan?.barcodeProduct?.serving
    }

    /// The serving that may ANCHOR mass (serving-count × grams, or a
    /// serving-derived density): strictly the winner's own. A carried losing
    /// scan or brand row never anchors, and a generic USDA suggestion has no
    /// serving to anchor with.
    var anchorServing: ServingSize? {
        switch overrideSource {
        case .scan?:
            return labelScan?.servingSize ?? labelScan?.barcodeProduct?.serving
        case .brandRow?:
            return brandRow?.serving
        case .suggestion?:
            guard let row = brandRow else { return nil }
            return row.serving
        case nil:
            return nil
        }
    }
}

/// One confirmed item: the (possibly renamed) identification that drives the
/// geometry pipeline, plus the nutrition decision that drives the lookup.
struct ConfirmedFood {
    var food: FoodIdentification
    var resolution: FoodResolution
}
