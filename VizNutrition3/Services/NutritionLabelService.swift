import Foundation
import UIKit

/// Exactly what the model read off the panel, before any conversion.
struct LabelReading: Equatable {
    struct Block: Equatable {
        var calories: Double
        var protein: Double
        var carbs: Double
        var fat: Double
        var fiber: Double
    }
    var found: Bool
    var productName: String?
    var brand: String?
    var servingSizeText: String?
    var servingSizeGrams: Double?
    var servingSizeML: Double?
    var perServing: Block?
    var per100: Block?
    /// "g" or "ml" — the basis of `per100` when the panel prints a per-100 column.
    var per100Basis: String?
    var notes: String?
    /// The model's own read-quality verdict: "clear", "partial" or "unclear"
    /// (lowercased). Nil when the reply omitted it — treated as clear, because
    /// the values were still parsed and the Atwater check guards the numbers.
    var legibility: String? = nil
}

/// The result of one label scan, ready to become a food's nutrition override.
struct LabelScanOutcome: Equatable {
    /// Which capture produced the outcome. A label photo whose panel was
    /// rescued by a barcode row still reports `.barcode`, since that is where
    /// the numbers came from.
    enum SourceKind: Equatable {
        case label
        case barcode
    }

    /// How readable the capture was. Ordered so a merge can only ever raise
    /// it (`max`) — an implausible read never becomes "clear" again.
    enum Clarity: Int, Comparable {
        case clear = 0
        case partial
        case unclear

        static func < (lhs: Clarity, rhs: Clarity) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// `.nutritionLabel` normally; `.brandDB` when the barcode's database row
    /// rescued an unreadable label, or when the scan was a barcode lookup.
    var nutrition: NutritionPer100g
    var warnings: [String]
    var productName: String?
    var barcodeProduct: BrandedFood?
    /// The serving line — printed on the panel when the label was read, else
    /// the barcode row's — so the portion slider can talk in label servings.
    var servingSize: ServingSize? = nil
    var sourceKind: SourceKind = .label
    /// `.unclear` puts a "retake?" banner on the review sheet; the numbers are
    /// still shown so the user can accept them anyway.
    var clarity: Clarity = .clear
}

/// Reads a photographed Nutrition Facts panel with Gemini and turns it into a
/// per-100 g profile. The printed label is the most direct source for the
/// exact product in hand, so it is primary; a barcode seen in the same camera
/// session supplies the brand/product name, rescues an unreadable panel, and
/// flags a disagreement — never a required extra step.
final class NutritionLabelService {
    private let client = GeminiClient()

    static let prompt = """
    You are reading a photo of a food product's Nutrition Facts (or "Nutrition Information") panel. \
    Extract ONLY what is printed. Never infer or estimate values that are not on the panel; use null for anything missing.

    Return ONLY JSON, no markdown, in exactly this shape:
    {"found": true, "product_name": string|null, "brand": string|null, "serving_size_text": string|null, \
    "serving_size_grams": number|null, "serving_size_ml": number|null, \
    "per_serving": {"calories": number, "protein_g": number, "carbs_g": number, "fat_g": number, "fiber_g": number}|null, \
    "per_100": {"basis": "g"|"ml", "calories": number, "protein_g": number, "carbs_g": number, "fat_g": number, "fiber_g": number}|null, \
    "notes": string, "legibility": "clear"|"partial"|"unclear"}

    Rules:
    - "found": false when no nutrition panel is legible in the photo (then every other field may be null).
    - "legibility": "clear" when every value you report is sharply readable; "partial" when some values were blurred, \
    cut off, hidden by glare, or had to be inferred; "unclear" when the panel is mostly unreadable.
    - "serving_size_text" is the serving line as printed (e.g. "1 cup (245g)"); "serving_size_grams" is the metric mass in it (245); \
    "serving_size_ml" is the metric volume when the serving is given in ml instead. Null when the panel prints no metric amount.
    - "per_serving" holds the PER SERVING column — not "per container" / "per package" unless that is the only column.
    - "per_100" ONLY when the panel prints a per-100 g or per-100 ml column (common outside the US); set "basis" accordingly.
    - Energy in kcal ("Calories"). If only kJ is printed, divide by 4.184.
    - "carbs_g" is Total Carbohydrate; "fat_g" is Total Fat; "fiber_g" is Dietary Fiber (0 when the panel prints 0, null when absent).
    - Read numbers exactly as printed; use 0.5 for "<1g" and 0 for "0g".
    - "product_name" and "brand" only if visible in the photo.
    - "notes": anything unusual (two columns, damaged label, values partly hidden). Empty string otherwise.
    """

    // MARK: - Pure parsing / normalisation (unit-tested)

    /// Gemini body → what was read. Throws on an unparseable envelope.
    static func parseLabelResponse(_ body: Data) throws -> LabelReading {
        guard let text = GeminiClient.responseText(in: body),
              let obj = GeminiClient.jsonObject(in: text) else {
            throw FoodIDError.parseError
        }
        let found = (obj["found"] as? Bool) ?? true

        func block(_ any: Any?) -> LabelReading.Block? {
            guard let d = any as? [String: Any],
                  let kcal = GeminiClient.number(d["calories"]) else { return nil }
            return LabelReading.Block(
                calories: kcal,
                protein: GeminiClient.number(d["protein_g"]) ?? 0,
                carbs: GeminiClient.number(d["carbs_g"]) ?? 0,
                fat: GeminiClient.number(d["fat_g"]) ?? 0,
                fiber: GeminiClient.number(d["fiber_g"]) ?? 0)
        }

        let per100Dict = obj["per_100"] as? [String: Any]
        return LabelReading(
            found: found,
            productName: string(obj["product_name"]),
            brand: string(obj["brand"]),
            servingSizeText: string(obj["serving_size_text"]),
            servingSizeGrams: GeminiClient.number(obj["serving_size_grams"]),
            servingSizeML: GeminiClient.number(obj["serving_size_ml"]),
            perServing: block(obj["per_serving"]),
            per100: block(per100Dict),
            per100Basis: string(per100Dict?["basis"])?.lowercased(),
            notes: string(obj["notes"]),
            legibility: string(obj["legibility"])?.lowercased())
    }

    /// The model's legibility verdict as a `Clarity`. Only the explicit field
    /// counts — `notes` is free text for the warnings list, not a signal, so
    /// "two columns" never triggers a retake prompt.
    static func readingClarity(_ r: LabelReading) -> LabelScanOutcome.Clarity {
        guard r.found else { return .unclear }
        switch r.legibility {
        case "unclear": return .unclear
        case "partial": return .partial
        default: return .clear
        }
    }

    private static func string(_ any: Any?) -> String? {
        guard let s = any as? String else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty || t.lowercased() == "null") ? nil : t
    }

    /// Reading → per-100 g profile + warnings. Preference: a printed per-100 g
    /// column; per-100 ml (warned — assumes 1 g/ml); per serving × 100 /
    /// serving grams; per serving × 100 / serving ml (warned); nil when the
    /// serving has no metric size, so the caller can fall back to a barcode row.
    static func normalize(_ r: LabelReading, foodName: String) -> (nutrition: NutritionPer100g?, warnings: [String]) {
        guard r.found else {
            return (nil, ["No nutrition panel was legible in the photo."])
        }
        var warnings: [String] = []
        if let notes = r.notes, !notes.isEmpty { warnings.append(notes) }

        func profile(_ b: LabelReading.Block, scale: Double) -> NutritionPer100g {
            NutritionPer100g(
                foodName: foodName,
                calories: max(0, b.calories * scale),
                protein: max(0, b.protein * scale),
                carbohydrates: max(0, b.carbs * scale),
                fat: max(0, b.fat * scale),
                fiber: max(0, b.fiber * scale),
                matchedDescription: r.productName,
                source: .nutritionLabel,
                sourceDetail: r.brand)
        }

        if let p = r.per100 {
            if r.per100Basis == "ml" {
                warnings.append("Label lists values per 100 ml — treated as per 100 g (1 g/ml).")
            }
            return (profile(p, scale: 1), warnings)
        }
        guard let ps = r.perServing else {
            return (nil, warnings + ["Could not read the per-serving values."])
        }
        if let g = r.servingSizeGrams, g > 0 {
            return (profile(ps, scale: 100 / g), warnings)
        }
        if let ml = r.servingSizeML, ml > 0 {
            warnings.append("Serving size is in ml — treated as grams (1 g/ml).")
            return (profile(ps, scale: 100 / ml), warnings)
        }
        warnings.append("The label gives no metric serving size (grams), so per-100 g values cannot be computed.")
        return (nil, warnings)
    }

    /// Merge policy for one scan.
    /// - Label plausible → primary (`.nutritionLabel`); a barcode row fills in
    ///   brand/product when the label didn't name them and adds a warning when
    ///   the two disagree by more than 15% on energy.
    /// - Label missing or implausible + barcode row → the row (`.brandDB`)
    ///   with a rescue warning.
    /// - Label implausible, no barcode → still the label, warned: the review
    ///   sheet shows the numbers so the user can retake.
    /// - Nothing → nil.
    ///
    /// `clarity` is the model's own read verdict (`readingClarity`); the merge
    /// only ever raises it — every rescue by the barcode row and an implausible
    /// read both mean the capture was not clear, whatever the model said.
    static func merge(label: NutritionPer100g?, labelWarnings: [String], barcode: BrandedFood?, foodName: String,
                      serving: ServingSize? = nil,
                      clarity: LabelScanOutcome.Clarity = .clear) -> LabelScanOutcome? {
        var warnings = labelWarnings
        var effClarity = clarity
        if var n = label {
            let plausible = n.atwaterPlausible()
            if !plausible, let b = barcode {
                var bn = b.nutrition
                bn.foodName = foodName
                warnings.append("Label read looked inconsistent (calories vs macros) — using the scanned product's database values instead.")
                return LabelScanOutcome(nutrition: bn, warnings: warnings,
                                        productName: b.description.capitalized, barcodeProduct: b,
                                        servingSize: serving ?? b.serving,
                                        sourceKind: .barcode, clarity: .unclear)
            }
            if !plausible {
                warnings.append("Calories don't match the macros on this label read — check the values or retake.")
                effClarity = max(effClarity, .unclear)
            }
            if let b = barcode {
                if n.sourceDetail == nil { n.sourceDetail = b.displayBrand }
                if n.matchedDescription == nil { n.matchedDescription = b.description.capitalized }
                let ref = b.nutrition.calories
                if ref > 0 {
                    let diff = abs(n.calories - ref) / ref
                    if diff > 0.15 {
                        warnings.append(String(
                            format: "Label read differs from the database entry for this barcode by %.0f%% (%.0f vs %.0f kcal/100 g).",
                            diff * 100, n.calories, ref))
                    }
                }
            }
            return LabelScanOutcome(nutrition: n, warnings: warnings,
                                    productName: n.matchedDescription, barcodeProduct: barcode,
                                    servingSize: serving ?? barcode?.serving,
                                    sourceKind: .label, clarity: effClarity)
        }
        if let b = barcode {
            var bn = b.nutrition
            bn.foodName = foodName
            warnings.append("Label could not be read reliably — using the database values for the scanned barcode.")
            return LabelScanOutcome(nutrition: bn, warnings: warnings,
                                    productName: b.description.capitalized, barcodeProduct: b,
                                    servingSize: serving ?? b.serving,
                                    sourceKind: .barcode, clarity: .unclear)
        }
        return nil
    }

    /// Outcome of a barcode-only scan: the Branded row as found, no label
    /// involved. Clear by construction — the digits either matched a row or
    /// the coordinator reported not-found; there is nothing to retake.
    static func barcodeOutcome(_ row: BrandedFood, foodName: String) -> LabelScanOutcome {
        var n = row.nutrition
        n.foodName = foodName
        return LabelScanOutcome(nutrition: n, warnings: [],
                                productName: row.description.capitalized, barcodeProduct: row,
                                servingSize: row.serving,
                                sourceKind: .barcode, clarity: .clear)
    }

    // MARK: - Live call

    /// Reads one label photo. Returns the normalised profile (nil when the
    /// panel gave nothing usable), warnings, and the raw reading.
    func extract(image: UIImage, foodName: String) async throws -> (nutrition: NutritionPer100g?, warnings: [String], reading: LabelReading) {
        guard let jpeg = Self.jpegForUpload(image) else { throw FoodIDError.imageConversionFailed }
        var options = GeminiClient.Options()
        options.temperature = 0.0
        options.maxOutputTokens = 2048
        let body = try await client.generate(prompt: Self.prompt, imageJPEG: jpeg, options: options)
        let reading = try Self.parseLabelResponse(body)
        let (nutrition, warnings) = Self.normalize(reading, foodName: foodName)
        return (nutrition, warnings, reading)
    }

    /// Downscale to ≤ `maxEdge` px on the long side, JPEG 0.8 — plenty for a
    /// panel, and keeps the upload small.
    static func jpegForUpload(_ image: UIImage, maxEdge: CGFloat = 1600) -> Data? {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxEdge, longest > 0 else { return image.jpegData(compressionQuality: 0.8) }
        let scale = maxEdge / longest
        let target = CGSize(width: size.width * scale, height: size.height * scale)
        // 1 pt = 1 px: the default renderer format uses the screen scale (2x/3x),
        // which would turn this "downscale" into a 3200–4800 px upload.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let scaled = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return scaled.jpegData(compressionQuality: 0.8)
    }
}
