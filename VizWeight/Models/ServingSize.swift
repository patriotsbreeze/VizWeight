import Foundation

/// One label serving for a food: its metric mass and, when the label says so,
/// the household measure ("3 cookies", "1 cup", "2 tbsp"). Lets the portion
/// slider talk in the unit people actually count — "2 cookies (34 g)" — while
/// always stating what one serving is.
struct ServingSize: Equatable {
    /// Grams in one serving. ml is taken as grams (1 g/ml), like the label reader.
    let grams: Double
    /// The household line as FDC stores it or the label prints it
    /// ("3 COOKIES", "1 cup (240ml)", "ABOUT 15 CHIPS"). Nil when unknown.
    let householdText: String?
    /// Parsed from `householdText`: how many `unit`s make one serving.
    let count: Double?
    let unit: String?
    /// True when the metric size was printed in millilitres and `grams` is
    /// really ml taken at 1 g/ml. Such a serving must never derive a density —
    /// serving_g ÷ serving_ml would be a circular ≈ 1.0.
    let isVolumeDeclared: Bool

    init(grams: Double, householdText: String?, isVolumeDeclared: Bool = false) {
        self.grams = grams
        self.householdText = householdText
        self.isVolumeDeclared = isVolumeDeclared
        let parsed = Self.parseHousehold(householdText)
        self.count = parsed?.count
        self.unit = parsed?.unit
    }

    func servings(forGrams portion: Double) -> Double {
        grams > 0 ? portion / grams : 0
    }

    /// "≈ 0.7 servings · 2 cookies (34 g)", "≈ 1.5 servings · 1½ cups (368 g)",
    /// or "≈ 0.7 servings (120 g)" when the label has no household unit.
    func portionText(forGrams portion: Double) -> String {
        let n = servings(forGrams: portion)
        var s = "≈ \(Self.servingsText(n))"
        if let count, let unit {
            let q = Self.formatQuantity(n * count, unit: unit)
            s += " · \(q.text) \(Self.inflect(unit, plural: q.value > 1))"
        }
        return s + " (\(Self.gramsText(portion)))"
    }

    /// "245 g" or "240 ml" — the serving's declared metric amount, in the unit
    /// the label actually used. `gramsText` always says grams; this one does
    /// not lie about a volume-declared serving.
    var metricText: String {
        String(format: "%.0f %@", grams, isVolumeDeclared ? "ml" : "g")
    }

    /// "1 serving = 3 cookies (51 g)" or "1 serving = 170 g".
    var oneServingText: String {
        if let count, let unit {
            let q = Self.formatQuantity(count, unit: unit)
            return "1 serving = \(q.text) \(Self.inflect(unit, plural: q.value > 1)) (\(metricText))"
        }
        return "1 serving = \(metricText)"
    }

    /// "3 cookies = 34 g", "1 cup = 245 g", or just "170 g" — the serving as
    /// an equation, for the anchor badges on the results row.
    var equationText: String {
        if let count, let unit {
            let q = Self.formatQuantity(count, unit: unit)
            return "\(q.text) \(Self.inflect(unit, plural: q.value > 1)) = \(metricText)"
        }
        return metricText
    }

    // MARK: - Serving-anchored mass (countable pieces, serving-derived density)

    /// Millilitres in one `unit` when the unit is EXACTLY one recognised
    /// volume measure (singularised): "cup", "tbsp", "cups", "fl oz". Anything
    /// qualified ("cup dry", "cup prepared") or non-volumetric (oz, g, mg) is
    /// nil — a dry-measure cup says nothing about the food's as-eaten volume.
    static func volumeMillilitres(unit: String) -> Double? {
        let tokens = unit.lowercased().split(separator: " ").map { singularize(String($0)) }
        switch tokens.count {
        case 1:
            return volumeUnitsML[tokens[0]]
        case 2:
            // The one two-token measure: "fl oz" / "fluid ounce(s)".
            return (tokens[0] == "fl" || tokens[0] == "fluid") && (tokens[1] == "oz" || tokens[1] == "ounce")
                ? fluidOunceML : nil
        default:
            return nil
        }
    }

    private static let fluidOunceML = 29.5735

    /// Grams in one avoirdupois ounce of MASS — for a net weight a user reads
    /// off a package ("NET WT 16 OZ"), never for an FDC `servingSizeUnit`,
    /// where "MG"/"IU" are mis-entered grams rather than real units.
    static let massOunceGrams = 28.349523125
    private static let volumeUnitsML: [String: Double] = [
        "cup": 236.588,
        "tbsp": 14.787, "tablespoon": 14.787,
        "tsp": 4.929, "teaspoon": 4.929,
        "ml": 1,
        "l": 1000, "liter": 1000, "litre": 1000,
        "pint": 473.176,
        "quart": 946.353,
    ]

    /// A serving whose household unit is a whole number of discrete pieces
    /// ("3 COOKIES (34g)", "2 slices", "1 bagel"): the label then states the
    /// grams per piece, and counting pieces on the plate gives mass with no
    /// volume or density at all. Not countable: a fractional or missing
    /// count, a measure unit ("1 cup (245g)" — that is the density path), or
    /// a parenthetical that itself counts non-metric units ("1 PACKAGE
    /// (2 BARS)" — the package is not the piece the label prices).
    var isCountable: Bool {
        guard let count, let unit, count >= 1, count == count.rounded() else { return false }
        let unitTokens = unit.lowercased().split(separator: " ").map(String.init)
        guard !unitTokens.isEmpty, !unitTokens.contains(where: { Self.measures.contains($0) }) else { return false }
        // FDC stores the household line upper-case ("1 PACKAGE (2 BARS)"), and
        // `parseHousehold` drops the parenthetical, so inspect the ORIGINAL
        // text's paren body, lowercased.
        guard let text = householdText, let open = text.firstIndex(of: "(") else { return true }
        let afterOpen = text.index(after: open)
        let close = text[afterOpen...].firstIndex(of: ")") ?? text.endIndex
        let body = String(text[afterOpen..<close]).lowercased()
        return body.range(of: Self.nonMetricCountPattern, options: .regularExpression) == nil
    }

    /// "2 bars", "3 pieces" — a number followed by a unit that is not a metric
    /// mass/volume (g, gram(s), ml, mlt, oz, ounce).
    private static let nonMetricCountPattern = #"\d+(\.\d+)?\s*(?!g\b|gram|grams|ml\b|mlt\b|oz\b|ounce)[a-z]+"#

    /// Grams in one piece of a countable serving; nil otherwise.
    var perPieceGrams: Double? {
        guard isCountable, let count, count > 0 else { return nil }
        return grams / count
    }

    /// Density implied by a VOLUME-type serving: serving_g ÷ (count × unit_ml)
    /// — "1 cup (245g)" → 1.036 g/cm³. Nil for a volume-declared serving (the
    /// ratio would be circular), a non-volumetric unit, or an implausible
    /// result outside the food band the density chain itself enforces.
    var derivedDensity: Double? {
        guard !isVolumeDeclared, grams > 0, let count, count > 0, let unit,
              let ml = Self.volumeMillilitres(unit: unit) else { return nil }
        let density = grams / (count * ml)
        return DensityDatabaseService.isPlausibleFoodDensity(density) ? density : nil
    }

    // MARK: - Parsing

    /// FDC `servingSizeUnit` spellings that mean grams or millilitres.
    static let metricUnits: Set<String> = ["g", "gm", "grm", "gram", "grams", "ml", "mlt"]

    /// Reads "3 cookies", "1 CONTAINER", "2 tbsp", "ABOUT 15 CHIPS", "1/2 cup",
    /// "1 1/2 cups", "1½ cups", "1 cup (240ml)". Nil without a leading quantity,
    /// and for "1 serving" — a serving is not a household unit.
    static func parseHousehold(_ text: String?) -> (count: Double, unit: String)? {
        guard var s = text?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if let paren = s.firstIndex(of: "(") {
            s = String(s[..<paren]).trimmingCharacters(in: .whitespaces)
        }
        for prefix in ["about ", "approx. ", "approx ", "approximately "] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }
        var tokens = s.split(separator: " ").map(String.init)
        guard let first = tokens.first, var count = number(first) else { return nil }
        tokens.removeFirst()
        // "1 1/2 cups": a fraction right after a whole number adds to it.
        if let next = tokens.first, next.contains("/") || unicodeFractions[next] != nil, let extra = number(next) {
            count += extra
            tokens.removeFirst()
        }
        let unit = tokens.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters)
        guard count > 0, !unit.isEmpty, unit != "serving", unit != "servings" else { return nil }
        return (count, unit)
    }

    private static let unicodeFractions: [String: Double] = [
        "¼": 0.25, "½": 0.5, "¾": 0.75, "⅓": 1.0 / 3, "⅔": 2.0 / 3, "⅛": 0.125,
    ]

    /// "2", "1.5", "1,5", "1/2", "½", "1½".
    static func number(_ token: String) -> Double? {
        if let f = unicodeFractions[token] { return f }
        if let last = token.last, let f = unicodeFractions[String(last)],
           let whole = Double(String(token.dropLast())) {
            return whole + f
        }
        if token.contains("/") {
            let parts = token.split(separator: "/")
            guard parts.count == 2, let n = Double(parts[0]), let d = Double(parts[1]), d > 0 else { return nil }
            return n / d
        }
        guard let v = Double(token.replacingOccurrences(of: ",", with: ".")), v.isFinite else { return nil }
        return v
    }

    // MARK: - Formatting

    /// "0.7 servings", "1.0 serving", "12 servings".
    static func servingsText(_ n: Double) -> String {
        let s = n < 10 ? String(format: "%.1f", n) : String(format: "%.0f", n)
        return s == "1.0" || s == "1" ? "\(s) serving" : "\(s) servings"
    }

    static func gramsText(_ g: Double) -> String { String(format: "%.0f g", g) }

    /// Pieces round to the nearest half ("2", "2½", "<½"); measures (cup,
    /// tbsp, oz…) snap to a familiar fraction ("⅔", "1½") or one decimal
    /// ("1.4"). `value` is the rounded quantity, for singular/plural.
    static func formatQuantity(_ q: Double, unit: String) -> (text: String, value: Double) {
        guard q.isFinite, q > 0 else { return ("0", 0) }
        if isMeasure(unit) {
            let whole = q.rounded(.down)
            let frac = q - whole
            let glyphs: [(Double, String)] = [(0, ""), (0.25, "¼"), (1.0 / 3, "⅓"), (0.5, "½"),
                                              (2.0 / 3, "⅔"), (0.75, "¾"), (1, "")]
            if let hit = glyphs.min(by: { abs($0.0 - frac) < abs($1.0 - frac) }), abs(hit.0 - frac) <= 0.04 {
                let w = whole + (hit.0 == 1 ? 1 : 0)
                let glyph = hit.0 == 0 || hit.0 == 1 ? "" : hit.1
                let text = (w > 0 ? String(Int(w)) : "") + glyph
                return (text.isEmpty ? "0" : text, w + (glyph.isEmpty ? 0 : hit.0))
            }
            return (String(format: "%.1f", q), q)
        }
        let half = (q * 2).rounded() / 2
        if half < 0.5 { return ("<½", 0) }
        let whole = half.rounded(.down)
        let text = (whole > 0 ? String(Int(whole)) : "") + (half - whole >= 0.5 ? "½" : "")
        return (text, half)
    }

    /// Volume/weight measures read as "⅔ cup"; everything else is a piece
    /// ("2 cookies", "1 container").
    static func isMeasure(_ unit: String) -> Bool {
        guard let last = unit.split(separator: " ").last?.lowercased() else { return false }
        return measures.contains(last)
    }

    private static let measures: Set<String> = [
        "cup", "cups", "tbsp", "tablespoon", "tablespoons", "tsp", "teaspoon", "teaspoons",
        "oz", "ounce", "ounces", "onz", "ml", "g", "gram", "grams", "mg", "l", "liter", "liters",
        "litre", "litres", "pint", "pints", "quart", "quarts",
    ]

    /// Never inflected: "3 tbsp", "2 fl oz".
    private static let abbreviations: Set<String> = ["tbsp", "tsp", "oz", "ml", "g", "mg", "onz", "l", "fl", "lb", "lbs"]

    private static let irregularSingulars: [String: String] = [
        "cookies": "cookie", "brownies": "brownie", "pies": "pie", "smoothies": "smoothie",
        "fries": "fry", "patties": "patty", "berries": "berry", "strawberries": "strawberry",
        "blueberries": "blueberry", "cherries": "cherry", "candies": "candy", "pastries": "pastry",
        "potatoes": "potato", "tomatoes": "tomato", "sandwiches": "sandwich", "leaves": "leaf",
        "halves": "half", "loaves": "loaf",
    ]

    /// Inflects the last word of the unit: "cookies" → "cookie" for one,
    /// "container" → "containers" for two. Abbreviations are left alone.
    static func inflect(_ unit: String, plural: Bool) -> String {
        var words = unit.split(separator: " ").map(String.init)
        guard let last = words.last?.lowercased(), !abbreviations.contains(last) else { return unit }
        let singular = singularize(last)
        words[words.count - 1] = plural ? pluralize(singular) : singular
        return words.joined(separator: " ")
    }

    static func singularize(_ word: String) -> String {
        if let s = irregularSingulars[word] { return s }
        if word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        for suffix in ["ches", "shes", "sses", "xes", "zes"] where word.hasSuffix(suffix) {
            return String(word.dropLast(2))
        }
        if word.hasSuffix("ss") || !word.hasSuffix("s") { return word }
        return String(word.dropLast())
    }

    static func pluralize(_ word: String) -> String {
        if let p = irregularSingulars.first(where: { $0.value == word })?.key { return p }
        if word.hasSuffix("y"), let before = word.dropLast().last, !"aeiou".contains(before) {
            return String(word.dropLast()) + "ies"
        }
        for suffix in ["ch", "sh", "s", "x", "z"] where word.hasSuffix(suffix) {
            return word + "es"
        }
        return word + "s"
    }
}

extension BrandedFood {
    /// The row's label serving, when FDC has a usable metric size. An ml/mlt
    /// unit is still taken as grams for the slider, but flagged so it never
    /// derives a density.
    var serving: ServingSize? {
        guard let size = servingSize, size > 0 else { return nil }
        let unit = (servingSizeUnit ?? "g").lowercased()
        guard ServingSize.metricUnits.contains(unit) else { return nil }
        return ServingSize(grams: size, householdText: householdServingFullText,
                           isVolumeDeclared: unit == "ml" || unit == "mlt")
    }
}

extension LabelReading {
    /// The serving line as printed on the panel ("1 cup (245g)" → 245 g, "1 cup").
    /// Falls back to the ml figure (as grams) when the panel printed no mass,
    /// flagged as volume-declared.
    var serving: ServingSize? {
        if let g = servingSizeGrams, g > 0 {
            return ServingSize(grams: g, householdText: servingSizeText)
        }
        guard let ml = servingSizeML, ml > 0 else { return nil }
        return ServingSize(grams: ml, householdText: servingSizeText, isVolumeDeclared: true)
    }
}

// MARK: - Serving anchors

/// How a label serving set (or could set) one food's mass on the results row.
/// `appliedAtCompute` distinguishes an anchor the pipeline actually used from
/// one that only became known after `compute()` (a scan on the results
/// screen) — the row must never claim provenance for grams that did not use
/// it. On a weighted plate a `.pieces` anchor is applied exactly when the
/// row's grams are its pieces × grams per piece (`SplitBranch.labelFixed`):
/// a row the split rescaled to the scale total is not.
enum ServingAnchor: Equatable {
    /// Countable serving: grams = pieces × `perPieceGrams`. `served` is the
    /// count on the before plate, `left` the after-plate count (nil when the
    /// item was absent from the after scan or its pieces went uncounted).
    case pieces(perPieceGrams: Double, unit: String, served: Double, left: Double?, appliedAtCompute: Bool)
    /// Volume-type serving: the derived density replaced the generic prior.
    case density(gPerCM3: Double, servingText: String, appliedAtCompute: Bool)
}

/// Pure rules for serving-anchored mass. Every function here reads only its
/// arguments so `ConsumedViewModel.compute()` can stay byte-identical for
/// plates without a branded/label item — the gate is `serving(for:) != nil`.
enum ServingAnchoredMass {

    /// The serving that may anchor: strictly the winning override's own
    /// (`FoodResolution.anchorServing`). A carried losing scan never anchors.
    static func serving(for resolution: FoodResolution?) -> ServingSize? {
        resolution?.anchorServing
    }

    /// The ONE gate: any item on the plate whose winner has a serving.
    static func gate(_ resolutions: [FoodResolution?]) -> Bool {
        resolutions.contains { serving(for: $0) != nil }
    }

    /// A density prior built from the serving's derived density, in the same
    /// σ/band shape as the Aqua-Calc/USDA tiers — so fusion and the split
    /// treat it exactly like any other measured density.
    static func densityEntry(for serving: ServingSize?, foodName: String) -> DensityEntry? {
        serving?.derivedDensity.map {
            DensityDatabaseService.makeEntry(name: "\(foodName) (label serving)", density: $0)
        }
    }

    /// Swaps in the serving-derived density for every item whose winner has a
    /// volume-type serving. Items are untouched unless an entry exists and
    /// the key is not in `skipKeys` (duplicate keys share one resolution, so a
    /// per-item serving cannot be attributed to either copy).
    static func applyDensityOverrides(
        _ comps: [FoodComponentResult],
        resolutionFor: (FoodComponentResult) -> FoodResolution?,
        skipKeys: Set<String>,
        keyOf: (FoodComponentResult) -> String
    ) -> [FoodComponentResult] {
        comps.map { c in
            guard !skipKeys.contains(keyOf(c)),
                  let entry = densityEntry(for: serving(for: resolutionFor(c)), foodName: c.food.name) else { return c }
            var swapped = c
            swapped.densityEntry = entry
            swapped.volumeDebug += String(format: " · ρ %.3f (serving)", entry.density_mean)
            return swapped
        }
    }

    /// The piece anchor for one item: requires a countable winning serving with
    /// grams per piece > 0 (refused at the source, as the stepper does) and a
    /// positive before count. `after` is nil when the after plate was uncounted.
    static func pieceAnchor(for resolution: FoodResolution?)
        -> (perPiece: Double, unit: String, before: Double, after: Double?)? {
        guard let resolution, let serving = serving(for: resolution),
              let perPiece = serving.perPieceGrams, perPiece > 0, let unit = serving.unit,
              let before = resolution.pieceCount, before > 0 else { return nil }
        return (perPiece, unit, before, resolution.pieceCountAfter)
    }

    /// Pieces eaten from the two counts. Absent from the after scan → all of
    /// `before` (the item was finished); present and counted → the
    /// difference, never negative; present but uncounted → nil, so the caller
    /// falls back to its volume/fusion estimate for what was eaten.
    static func piecesEaten(before: Double, after: Double?, presentAfter: Bool) -> Double? {
        guard presentAfter else { return before }
        guard let after else { return nil }
        return max(0, before - after)
    }

    /// False when the anchored grams disagree with BOTH the geometry (V × ρ)
    /// and the LLM portion by more than 2.5× in either direction. Two
    /// independent references are required: with the portion call failed
    /// there is only geometry, and geometry alone is exactly the signal this
    /// anchor exists to overrule (the muffin read as 1088 cm³-implied grams
    /// at a real 132 g), so a single reference never flags. Never used to
    /// reject — only to point the row at the pieces stepper.
    static func anchorPlausible(anchoredGrams: Double, geometryGrams: Double, llmGrams: Double?) -> Bool {
        guard anchoredGrams.isFinite, anchoredGrams > 0,
              geometryGrams.isFinite, geometryGrams > 0,
              let llm = llmGrams, llm.isFinite, llm > 0 else { return true }
        func disagrees(_ reference: Double) -> Bool {
            let ratio = anchoredGrams / reference
            return ratio > 2.5 || ratio < 1 / 2.5
        }
        return !(disagrees(geometryGrams) && disagrees(llm))
    }
}

extension ServingAnchor {
    /// True when the row's grams used this anchor (see the type's doc for
    /// the weighted-plate meaning).
    var appliedAtCompute: Bool {
        switch self {
        case .pieces(_, _, _, _, let applied), .density(_, _, let applied):
            return applied
        }
    }

    /// True when both anchors state the same label serving — the same grams
    /// per piece of the same unit, or the same derived density — whatever
    /// their counts or `appliedAtCompute` say. A rescan of the product the
    /// pipeline already anchored restates the serving; a different product
    /// does not.
    func describesSameServing(as other: ServingAnchor) -> Bool {
        switch (self, other) {
        case let (.pieces(a, unitA, _, _, _), .pieces(b, unitB, _, _, _)):
            return abs(a - b) < 1e-6 && unitA.caseInsensitiveCompare(unitB) == .orderedSame
        case let (.density(a, _, _), .density(b, _, _)):
            return abs(a - b) < 1e-6
        default:
            return false
        }
    }
}
