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
    /// "Servings per container: about 8" → 8. The other half of the package
    /// arithmetic that rescues a panel printing no metric serving size.
    var servingsPerContainer: Double?
    /// "NET WT 16 OZ (453g)" → 453. Printed on the principal display panel
    /// rather than the Facts panel, so it is only present when the shot
    /// caught it; the model converts oz/lb before reporting.
    var netWeightGrams: Double?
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

/// Which column the scan review sheet prints. A US Nutrition Facts panel has
/// no per-100 g column at all, so per serving is what the shopper can check
/// against the box — and the default. Display only: everything downstream
/// (`onResult`, the override, storage) is always the per-100 g profile.
enum NutritionBasis: String, CaseIterable {
    /// One serving exactly as printed on the panel — the US label column.
    case perServing
    /// The app's storage basis, and the only honest view for a scan that has
    /// no serving weight.
    case per100g

    /// `@AppStorage` key. Screen-scoped, so a future app-wide units preference
    /// cannot collide with it.
    static let storageKey = "scanReviewBasis"
}

extension LabelScanOutcome {
    /// Widest serving weight that can be real. Both `serving` bridges only
    /// guard `g > 0`, so a "245" misread as "2450" would otherwise scale every
    /// per-serving value tenfold with nothing to catch it — the Atwater check
    /// is per 100 g and cannot see a bad serving size.
    static let maxServingGrams = 1000.0

    /// One serving's declared metric amount, when the scan honestly has one.
    /// Nil for a household-only serving ("2 cookies") and for a non-metric FDC
    /// unit ("MG", "IU") — `BrandedFood.serving` already returns nil there —
    /// and for an out-of-band weight. A serving weight is never guessed, so
    /// nil means the per-serving column cannot be offered at all.
    var servingAmount: Double? {
        guard let g = servingSize?.grams, g.isFinite, g > 0, g <= Self.maxServingGrams else { return nil }
        return g
    }

    /// True when that amount is millilitres taken at 1 g/ml — the per-100
    /// profile is then really per 100 ml, and saying "per 100 g" would be the
    /// one part of the conversion the label never authorised.
    var servingIsVolume: Bool { servingSize?.isVolumeDeclared ?? false }

    /// Why the per-serving chip is unavailable — the line under the chips.
    /// Nil when it is available.
    var perServingUnavailableReason: String? {
        if servingAmount != nil { return nil }
        if let g = servingSize?.grams, g.isFinite, g > Self.maxServingGrams {
            return "The serving weight reads \(ServingSize.gramsText(g)), which can't be right — per 100 g only."
        }
        if let unit = barcodeProduct?.servingSizeUnit,
           !ServingSize.metricUnits.contains(unit.lowercased()) {
            return "The database lists this serving in \"\(unit)\", not grams — per 100 g only."
        }
        return "This label gives no serving weight, so only per-100 g values can be shown."
    }

    /// The basis actually shown: the user's preference, downgraded to per 100 g
    /// when this scan has no serving. The stored preference is never rewritten
    /// — one odd product must not flip it for every later scan.
    func resolvedBasis(preferred: NutritionBasis) -> NutritionBasis {
        preferred == .perServing && servingAmount == nil ? .per100g : preferred
    }

    /// Values in the given basis, off the raw profile — never off a displayed
    /// tenth, which would cost ±0.05 × g/100 per field and lose the one thing
    /// per-serving mode is for. `scaled(toGrams:)` is the same maths the
    /// pipeline applies to a portion, on the same tenths grid, and
    /// `scaled(toGrams: 100)` is the identity, so both bases share one path.
    func macros(in basis: NutritionBasis) -> MealMacros {
        nutrition.scaled(toGrams: basis == .perServing ? (servingAmount ?? 100) : 100)
    }

    /// "g", or "ml" when the profile is really per 100 ml.
    private var per100Unit: String { servingIsVolume ? "ml" : "g" }

    /// Caption under the value card: "per serving · 245 g" or "per 100 g".
    func basisCaption(_ basis: NutritionBasis) -> String {
        guard basis == .perServing, servingAmount != nil, let s = servingSize else {
            return "per 100 \(per100Unit)"
        }
        return "per serving · \(s.metricText)"
    }

    /// Chip label: "Per serving", and "Per 100 g" or "Per 100 ml".
    func chipTitle(_ basis: NutritionBasis) -> String {
        basis == .perServing ? "Per serving" : "Per 100 \(per100Unit)"
    }

    /// Badges for a serving weight that is present but suspicious. Only the
    /// per-serving view is scaled by it, so the sheet shows these in that
    /// basis alone.
    var perServingWarnings: [String] {
        guard let g = servingAmount, let s = servingSize else { return [] }
        var out: [String] = []
        if g < 5 {
            out.append("One serving is just \(s.metricText) — per-serving values round to 0.0. Check the serving line.")
        }
        if g >= 400 {
            let measure = s.unit.map { " (\"\(ServingSize.inflect($0, plural: false))\")" } ?? ""
            out.append("One serving is \(s.metricText)\(measure) — check whether the panel prints per serving or per container.")
        }
        // A volume household measure whose grams imply an impossible density
        // ("1 cup = 1 g") means the two halves of the serving line disagree.
        // `derivedDensity` already rejects anything outside the 0.1–1.4 g/cm³
        // food band, so a nil here on a volume unit is the contradiction.
        if !s.isVolumeDeclared, let unit = s.unit,
           ServingSize.volumeMillilitres(unit: unit) != nil, s.derivedDensity == nil {
            out.append("The serving line reads \"\(s.equationText)\" — that weight doesn't fit the measure. Check it.")
        }
        // `merge` prefers the label's serving line even in the branches where
        // the label's own numbers were discarded as unreliable, so a rescued
        // outcome can scale the database's values by an OCR'd weight. Say so
        // rather than let the number pass as the row's own.
        if sourceKind == .barcode, let rowServing = barcodeProduct?.serving, rowServing != s {
            out.append("The values are the database's; the serving weight came from the label photo.")
        }
        return out
    }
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
    "servings_per_container": number|null, "net_weight_grams": number|null, \
    "per_serving": {"calories": number, "protein_g": number, "carbs_g": number, "fat_g": number, "fiber_g": number}|null, \
    "per_100": {"basis": "g"|"ml", "calories": number, "protein_g": number, "carbs_g": number, "fat_g": number, "fiber_g": number}|null, \
    "notes": string, "legibility": "clear"|"partial"|"unclear"}

    Rules:
    - "found": false when no nutrition panel is legible in the photo (then every other field may be null).
    - "legibility": "clear" when every value you report is sharply readable; "partial" when some values were blurred, \
    cut off, hidden by glare, or had to be inferred; "unclear" when the panel is mostly unreadable.
    - "serving_size_text" is the serving line as printed (e.g. "1 cup (245g)"); "serving_size_grams" is the metric mass in it (245); \
    "serving_size_ml" is the metric volume when the serving is given in ml instead. US labels are required to print the metric \
    amount in parentheses after the household measure, so look for it carefully — check the whole serving line, including text \
    that wraps or sits to the right. Use null ONLY when it is genuinely absent or unreadable, never as a shortcut.
    - "servings_per_container" is the "Servings per container" / "Servings per package" count. Read "about 8" as 8 and \
    "about 2.5" as 2.5. Null when no such line is printed.
    - "net_weight_grams" is the package's NET WT / NET WEIGHT / Net Qty, in grams, from anywhere in the photo including the \
    front of the package — not the serving size. Convert if printed in other units: 1 oz = 28.3495 g, 1 lb = 453.592 g. \
    When both are printed ("NET WT 16 OZ (453g)") report the grams as printed. Null when no net weight is visible.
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
            servingsPerContainer: GeminiClient.number(obj["servings_per_container"]),
            netWeightGrams: GeminiClient.number(obj["net_weight_grams"]),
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

    /// Where one serving's weight came from. Shown to the user whenever it was
    /// not printed on the panel, so a borrowed or typed figure never passes as
    /// the label's own.
    enum ServingWeightSource: Equatable {
        /// The metric mass printed on the serving line.
        case printed
        /// The serving line's millilitres, taken as grams at 1 g/ml.
        case printedVolume
        /// Net weight ÷ servings per container — exact arithmetic on two
        /// printed numbers, whether both were read off the photo or the net
        /// weight was typed in.
        case package
        /// The FDC Branded row for a barcode seen in the same capture.
        case barcode
        /// An FDC Branded row the user picked by hand.
        case usdaRow
        /// The user typed the serving weight.
        case manual
    }

    struct ServingWeight: Equatable {
        var grams: Double
        var source: ServingWeightSource
    }

    /// Serving weights outside this band are a misread, not a serving — the
    /// same guard `LabelScanOutcome.servingAmount` applies to a finished scan,
    /// enforced here so a bad one never reaches a profile in the first place.
    private static func plausibleServingGrams(_ g: Double?) -> Double? {
        guard let g, g.isFinite, g > 0, g <= LabelScanOutcome.maxServingGrams else { return nil }
        return g
    }

    /// The serving weight the panel itself supports, most direct first: the
    /// printed metric mass, then its millilitres, then net weight ÷ servings
    /// per container. Nil when the panel gives none — the caller then resolves
    /// one (a barcode row, an FDC row, or the user) and passes it back in as
    /// `servingGramsOverride`. A weight is never guessed.
    static func servingWeight(for r: LabelReading) -> ServingWeight? {
        if let g = plausibleServingGrams(r.servingSizeGrams) {
            return ServingWeight(grams: g, source: .printed)
        }
        if let ml = plausibleServingGrams(r.servingSizeML) {
            return ServingWeight(grams: ml, source: .printedVolume)
        }
        // "about 8" servings of a 453 g package is 56.6 g. Fractional counts
        // are real ("about 2.5"), but a count below 1 would multiply rather
        // than divide the serving, so it is a misread of the line.
        guard let net = r.netWeightGrams, net.isFinite, net > 0,
              let servings = r.servingsPerContainer, servings.isFinite, servings >= 1,
              let g = plausibleServingGrams(net / servings) else { return nil }
        return ServingWeight(grams: g, source: .package)
    }

    /// True when the panel gave readable per-serving values but no weight to
    /// scale them by — the one case worth asking the user about, because
    /// everything else needed for a profile is already in hand.
    static func needsServingWeight(_ r: LabelReading) -> Bool {
        r.found && r.per100 == nil && r.perServing != nil && servingWeight(for: r) == nil
    }

    /// The line shown under a resolved profile when the weight was not printed.
    /// Nil for `.printed`, which needs no explanation.
    static func servingWeightNote(_ w: ServingWeight, reading r: LabelReading, rowName: String? = nil) -> String? {
        let g = w.grams.tenthText
        switch w.source {
        case .printed:
            return nil
        case .printedVolume:
            return "Serving size is in ml — treated as grams (1 g/ml)."
        case .package:
            guard let net = r.netWeightGrams, let servings = r.servingsPerContainer else {
                return "Serving weight (\(g) g) came from the package size divided by the servings per container."
            }
            let n = servings == servings.rounded() ? String(Int(servings)) : servings.tenthText
            return "Serving weight (\(g) g) came from the package: \(ServingSize.gramsText(net)) ÷ \(n) servings."
        case .barcode:
            return "Serving weight (\(g) g) came from the barcode's database row."
        case .usdaRow:
            let who = rowName.map { ": \($0)" } ?? ""
            return "Serving weight (\(g) g) came from the USDA row you picked\(who)."
        case .manual:
            return "Serving weight (\(g) g) is the one you entered."
        }
    }

    /// Reading → per-100 g profile + warnings. Preference: a printed per-100 g
    /// column; per-100 ml (warned — assumes 1 g/ml); else the per-serving
    /// column scaled by a serving weight from `servingWeight(for:)`, or by
    /// `servingGramsOverride` when the caller resolved one itself (a barcode
    /// row, an FDC row the user picked, or a figure they typed). Nil only when
    /// no weight exists anywhere, so the caller can fall back to a barcode row.
    static func normalize(_ r: LabelReading, foodName: String,
                          servingGramsOverride: ServingWeight? = nil) -> (nutrition: NutritionPer100g?, warnings: [String]) {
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
        // A resolved weight is typed or borrowed, so it gets the same band as
        // a printed one: 100/0 would otherwise make every macro infinite.
        let resolved = servingGramsOverride.flatMap { w in
            plausibleServingGrams(w.grams).map { ServingWeight(grams: $0, source: w.source) }
        }
        guard let weight = resolved ?? servingWeight(for: r) else {
            warnings.append("The label gives no metric serving size (grams), so per-100 g values cannot be computed.")
            return (nil, warnings)
        }
        if let note = servingWeightNote(weight, reading: r) { warnings.append(note) }
        return (profile(ps, scale: 100 / weight.grams), warnings)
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
