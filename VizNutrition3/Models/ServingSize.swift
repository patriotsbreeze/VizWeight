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

    init(grams: Double, householdText: String?) {
        self.grams = grams
        self.householdText = householdText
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

    /// "1 serving = 3 cookies (51 g)" or "1 serving = 170 g".
    var oneServingText: String {
        if let count, let unit {
            let q = Self.formatQuantity(count, unit: unit)
            return "1 serving = \(q.text) \(Self.inflect(unit, plural: q.value > 1)) (\(Self.gramsText(grams)))"
        }
        return "1 serving = \(Self.gramsText(grams))"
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
    /// The row's label serving, when FDC has a usable metric size.
    var serving: ServingSize? {
        guard let size = servingSize, size > 0,
              ServingSize.metricUnits.contains((servingSizeUnit ?? "g").lowercased()) else { return nil }
        return ServingSize(grams: size, householdText: householdServingFullText)
    }
}

extension LabelReading {
    /// The serving line as printed on the panel ("1 cup (245g)" → 245 g, "1 cup").
    var serving: ServingSize? {
        guard let g = servingSizeGrams ?? servingSizeML, g > 0 else { return nil }
        return ServingSize(grams: g, householdText: servingSizeText)
    }
}
