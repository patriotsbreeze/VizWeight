import Foundation

/// Converts whole-object grams into edible grams before per-100g nutrition is
/// applied. The scan pipeline measures the WHOLE object (volume × density):
/// a 176 g avocado includes ~26% skin+seed, an egg in its shell ~12% shell, a
/// bone-in rack ~26% bone — but every nutrition profile (USDA, CoFID
/// flesh-only rows) is per 100 g of edible portion. Multiplying the two counts
/// flesh calories for inedible grams; validation showed this as the dominant
/// systematic kcal error. Refuse fractions are USDA SR-28 refuse-column values.
///
/// Mass stays whole-object everywhere (display, optimizer, fusion) — only the
/// grams fed into `NutritionPer100g.scaled(toGrams:)` shrink.
enum RefuseAdjustment {

    /// Name substrings that assert the food is already edible-basis, no matter
    /// what the identifier flagged. Protects renames ("whole avocado" →
    /// "avocado toast") and Gemini false positives on prepared servings.
    private static let edibleOnlyKeywords = [
        "flesh", "peeled", "pitted", "boneless", "skinless", "shelled",
        "fillet", "toast", "sliced", "diced", "chopped", "scrambled",
    ]

    /// SR-28 refuse fraction of the whole scanned object. Ordered specific →
    /// generic; first row whose keywords ALL appear (substring, lowercased)
    /// wins. "eggplant" sentinel must stay above "egg".
    static let refuseTable: [(keywords: [String], refuse: Double)] = [
        (["eggplant"], 0.0),            // sentinel: contains "egg"
        (["asian pear"], 0.09),
        (["corn", "cob"], 0.45),
        (["lamb"], 0.26),               // rack / chops, bone-in
        (["rib"], 0.27),                // ribs, rib chop, bone-in ribeye
        (["wing"], 0.33),
        (["drumstick"], 0.27),
        (["thigh"], 0.21),
        (["shrimp"], 0.13),
        (["prawn"], 0.13),
        (["pistachio"], 0.47),
        (["walnut"], 0.55),
        (["peanut"], 0.32),
        (["almond"], 0.60),             // in shell
        (["avocado"], 0.26),
        (["banana"], 0.36),
        (["mango"], 0.31),
        (["lychee"], 0.40),
        (["litchi"], 0.40),
        (["cherr"], 0.08),              // cherry / cherries, pits+stems
        (["peach"], 0.04),
        (["orange"], 0.27),
        (["lime"], 0.16),
        (["kiwi"], 0.14),
        (["watermelon"], 0.48),
        (["pineapple"], 0.49),
        (["pomegranate"], 0.44),
        (["egg"], 0.12),                // in shell
    ]

    /// Fraction (0, 1] of the whole-object grams that is edible. Returns 1.0
    /// (no adjustment — today's behavior) unless the identifier flagged
    /// inedible parts AND the food is in the table AND the matched nutrition
    /// profile is not itself whole-object basis.
    static func edibleFraction(
        name: String,
        hasInedibleParts: Bool,
        matchedDescription: String?
    ) -> Double {
        let lower = name.lowercased()
        // Name asserts edible-basis → never discount, even when flagged.
        if edibleOnlyKeywords.contains(where: lower.contains) { return 1.0 }
        guard hasInedibleParts else { return 1.0 }
        // CoFID "…, weighed with skin and stone" rows are ALREADY per-100g of
        // the whole weighed object — discounting on top double-counts refuse.
        if matchedDescription?.lowercased().contains("weighed with") == true {
            return 1.0
        }
        for entry in refuseTable where entry.keywords.allSatisfy(lower.contains) {
            return 1.0 - entry.refuse
        }
        return 1.0
    }
}
