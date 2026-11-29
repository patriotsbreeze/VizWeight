import XCTest
import UIKit
@testable import VizWeight

/// Nutrition-label reading: Gemini reply → per-100 g profile, the serving-size
/// conversions, and the label-vs-barcode merge policy.
final class NutritionLabelParsingTests: XCTestCase {

    private func envelope(_ text: String) -> Data {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return Data("""
        {"candidates":[{"content":{"parts":[{"text":"\(escaped)"}]}}]}
        """.utf8)
    }

    private func reading(_ json: String) throws -> LabelReading {
        try NutritionLabelService.parseLabelResponse(envelope(json))
    }

    private let yogurtJSON = """
    ```json
    {"found": true, "product_name": "Plain Nonfat Greek Yogurt", "brand": "Chobani",
     "serving_size_text": "1 cup (245g)", "serving_size_grams": 245, "serving_size_ml": null,
     "per_serving": {"calories": 150, "protein_g": 25, "carbs_g": 9, "fat_g": 0, "fiber_g": 0},
     "per_100": null, "notes": ""}
    ```
    """

    // MARK: - Parsing

    func testParsesFencedLabelJSON() throws {
        let r = try reading(yogurtJSON)
        XCTAssertTrue(r.found)
        XCTAssertEqual(r.productName, "Plain Nonfat Greek Yogurt")
        XCTAssertEqual(r.brand, "Chobani")
        XCTAssertEqual(r.servingSizeText, "1 cup (245g)")
        XCTAssertEqual(r.servingSizeGrams, 245)
        XCTAssertNil(r.servingSizeML)
        XCTAssertEqual(r.perServing?.calories, 150)
        XCTAssertEqual(r.perServing?.protein, 25)
        XCTAssertNil(r.per100)
        XCTAssertNil(r.notes, "empty notes read as nil")
        XCTAssertNil(r.legibility, "a reply without the field leaves it nil")
    }

    func testLegibilityFieldParsesAndLowercases() throws {
        let r = try reading("""
        {"found": true, "serving_size_grams": 30, "legibility": "Partial",
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        XCTAssertEqual(r.legibility, "partial")
        XCTAssertEqual(try reading("{\"found\": true, \"legibility\": \"UNCLEAR\"}").legibility, "unclear")
        XCTAssertNil(try reading("{\"found\": true, \"legibility\": null}").legibility)
        XCTAssertNil(try reading("{\"found\": true, \"legibility\": \"\"}").legibility)
    }

    func testReadingClarityFromLegibility() throws {
        XCTAssertEqual(NutritionLabelService.readingClarity(try reading("{\"found\": true, \"legibility\": \"clear\"}")), .clear)
        XCTAssertEqual(NutritionLabelService.readingClarity(try reading("{\"found\": true, \"legibility\": \"partial\"}")), .partial)
        XCTAssertEqual(NutritionLabelService.readingClarity(try reading("{\"found\": true, \"legibility\": \"unclear\"}")), .unclear)
        XCTAssertEqual(NutritionLabelService.readingClarity(try reading("{\"found\": true}")), .clear, "absent → clear")
        XCTAssertEqual(NutritionLabelService.readingClarity(try reading("{\"found\": true, \"legibility\": \"fuzzy\"}")), .clear,
                       "an unknown word is not a verdict")
        XCTAssertEqual(NutritionLabelService.readingClarity(try reading("{\"found\": false, \"legibility\": \"clear\"}")), .unclear,
                       "no panel found is unclear whatever the field says")
        XCTAssertTrue(LabelScanOutcome.Clarity.clear < .partial && LabelScanOutcome.Clarity.partial < .unclear)
    }

    func testReadingClarityIgnoresNotes() throws {
        let r = try reading("""
        {"found": true, "serving_size_grams": 30, "notes": "label damaged, values partly hidden, blurry glare",
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        XCTAssertEqual(NutritionLabelService.readingClarity(r), .clear, "only the explicit field is a signal")
        let (_, warnings) = NutritionLabelService.normalize(r, foodName: "cookies")
        XCTAssertEqual(warnings, ["label damaged, values partly hidden, blurry glare"], "notes still surface as a warning")
    }

    func testPromptAsksForLegibility() {
        let prompt = NutritionLabelService.prompt
        XCTAssertTrue(prompt.contains("\"legibility\": \"clear\"|\"partial\"|\"unclear\""), "part of the JSON shape")
        XCTAssertTrue(prompt.contains("- \"legibility\":"), "and a rule that defines each level")
        for word in ["\"clear\" when", "\"partial\" when", "\"unclear\" when"] {
            XCTAssertTrue(prompt.contains(word), "missing rule for \(word)")
        }
    }

    func testMissingFiberAndStringNumbersTolerated() throws {
        let r = try reading("""
        {"found": true, "per_serving": {"calories": "90", "protein_g": "3", "carbs_g": "12", "fat_g": "3.5"}, "serving_size_grams": "30"}
        """)
        XCTAssertEqual(r.perServing?.fiber, 0)
        XCTAssertEqual(r.perServing?.calories, 90)
        XCTAssertEqual(r.servingSizeGrams, 30)
    }

    func testUnparseableBodyThrows() {
        XCTAssertThrowsError(try NutritionLabelService.parseLabelResponse(Data("nope".utf8)))
        XCTAssertThrowsError(try reading("Sorry, I cannot see a label."))
    }

    // MARK: - Normalisation

    func testPerServingScalesToPer100gByServingGrams() throws {
        let (n, warnings) = NutritionLabelService.normalize(try reading(yogurtJSON), foodName: "greek yogurt")
        let profile = try XCTUnwrap(n)
        XCTAssertEqual(profile.calories, 150.0 * 100 / 245, accuracy: 1e-9)   // 61.22
        XCTAssertEqual(profile.protein, 25.0 * 100 / 245, accuracy: 1e-9)
        XCTAssertEqual(profile.source, .nutritionLabel)
        XCTAssertEqual(profile.sourceDetail, "Chobani")
        XCTAssertEqual(profile.matchedDescription, "Plain Nonfat Greek Yogurt")
        XCTAssertEqual(profile.foodName, "greek yogurt")
        XCTAssertTrue(profile.isEdibleBasis)
        XCTAssertTrue(warnings.isEmpty)
    }

    func testPrintedPer100gColumnIsPreferred() throws {
        let r = try reading("""
        {"found": true, "serving_size_grams": 30,
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1},
         "per_100": {"basis": "g", "calories": 466, "protein_g": 6.7, "carbs_g": 66.7, "fat_g": 20, "fiber_g": 3.3}}
        """)
        let (n, warnings) = NutritionLabelService.normalize(r, foodName: "cookies")
        XCTAssertEqual(try XCTUnwrap(n).calories, 466, accuracy: 1e-9)
        XCTAssertTrue(warnings.isEmpty)
    }

    func testPer100mlWarns() throws {
        let r = try reading("""
        {"found": true, "per_100": {"basis": "ml", "calories": 42, "protein_g": 0, "carbs_g": 10.6, "fat_g": 0, "fiber_g": 0}}
        """)
        let (n, warnings) = NutritionLabelService.normalize(r, foodName: "cola")
        XCTAssertEqual(try XCTUnwrap(n).calories, 42, accuracy: 1e-9)
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("per 100 ml"))
    }

    func testServingInMlScalesWithWarning() throws {
        let r = try reading("""
        {"found": true, "serving_size_ml": 240, "per_serving": {"calories": 120, "protein_g": 8, "carbs_g": 12, "fat_g": 5, "fiber_g": 0}}
        """)
        let (n, warnings) = NutritionLabelService.normalize(r, foodName: "milk")
        XCTAssertEqual(try XCTUnwrap(n).calories, 50, accuracy: 1e-9)
        XCTAssertTrue(warnings.contains { $0.contains("ml") })
    }

    func testNoMetricServingYieldsNilWithWarning() throws {
        let r = try reading("""
        {"found": true, "serving_size_text": "2 cookies", "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        let (n, warnings) = NutritionLabelService.normalize(r, foodName: "cookies")
        XCTAssertNil(n)
        XCTAssertTrue(warnings.contains { $0.contains("no metric serving size") })
        // Recoverable, not a dead end: the values are all there, only the
        // weight to scale them by is missing.
        XCTAssertNil(NutritionLabelService.servingWeight(for: r))
        XCTAssertTrue(NutritionLabelService.needsServingWeight(r))
    }

    func testNotFoundYieldsNil() throws {
        let (n, warnings) = NutritionLabelService.normalize(try reading("{\"found\": false}"), foodName: "x")
        XCTAssertNil(n)
        XCTAssertEqual(warnings.count, 1)
    }

    // MARK: - Merge policy

    private func brandedRow(kcal: Double) -> BrandedFood {
        BrandedFood(
            fdcId: 1, description: "GREEK YOGURT, PLAIN, NONFAT", brandOwner: "Chobani, LLC", brandName: "CHOBANI",
            gtinUpc: "00818290010162", servingSize: 170, servingSizeUnit: "g", householdServingFullText: "1 container",
            nutrition: NutritionPer100g(foodName: "q", calories: kcal, protein: 10, carbohydrates: 3.5, fat: 0.4, fiber: 0,
                                        fdcId: 1, matchedDescription: "GREEK YOGURT, PLAIN, NONFAT",
                                        source: .brandDB, sourceDetail: "Chobani"))
    }

    private func labelProfile(kcal: Double, protein: Double = 10, carbs: Double = 3.7, fat: Double = 0,
                              brand: String? = nil, product: String? = nil) -> NutritionPer100g {
        NutritionPer100g(foodName: "greek yogurt", calories: kcal, protein: protein, carbohydrates: carbs, fat: fat, fiber: 0,
                         matchedDescription: product, source: .nutritionLabel, sourceDetail: brand)
    }

    func testLabelIsPrimaryAndBarcodeFillsNames() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 59), labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .nutritionLabel)
        XCTAssertEqual(outcome.nutrition.calories, 59, accuracy: 1e-9)
        XCTAssertEqual(outcome.nutrition.sourceDetail, "Chobani")
        XCTAssertEqual(outcome.nutrition.matchedDescription, "Greek Yogurt, Plain, Nonfat")
        XCTAssertTrue(outcome.warnings.isEmpty)
        XCTAssertNotNil(outcome.barcodeProduct)
        XCTAssertEqual(outcome.sourceKind, .label)
        XCTAssertEqual(outcome.clarity, .clear)
    }

    func testLabelNamesWinOverBarcodeNames() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 59, brand: "Fage", product: "Total 0%"), labelWarnings: [],
            barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.sourceDetail, "Fage")
        XCTAssertEqual(outcome.nutrition.matchedDescription, "Total 0%")
    }

    func testDisagreementWithBarcodeIsWarned() throws {
        // 75 vs 59 kcal: 27% apart, both internally plausible.
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 75, protein: 12, carbs: 6.7, fat: 0), labelWarnings: [],
            barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .nutritionLabel, "label still wins")
        XCTAssertEqual(outcome.nutrition.calories, 75, accuracy: 1e-9)
        XCTAssertEqual(outcome.warnings.count, 1)
        XCTAssertTrue(outcome.warnings[0].contains("differs from the database"))
        XCTAssertEqual(outcome.clarity, .clear, "a disagreement is informational, not a read-quality verdict")
    }

    func testUnreadableLabelFallsBackToBarcodeRow() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: nil, labelWarnings: ["No nutrition panel was legible in the photo."],
            barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .brandDB)
        XCTAssertEqual(outcome.nutrition.foodName, "greek yogurt", "renamed to the food being resolved")
        XCTAssertEqual(outcome.warnings.count, 2)
        XCTAssertTrue(outcome.warnings.last!.contains("scanned barcode"))
        XCTAssertEqual(outcome.sourceKind, .barcode)
        XCTAssertEqual(outcome.clarity, .unclear)
    }

    func testImplausibleLabelWithBarcodeUsesBarcode() throws {
        // A misread digit: 590 kcal with yogurt macros fails the Atwater check.
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 590), labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .brandDB)
        XCTAssertEqual(outcome.nutrition.calories, 59, accuracy: 1e-9)
        XCTAssertTrue(outcome.warnings[0].contains("inconsistent"))
        XCTAssertEqual(outcome.sourceKind, .barcode)
        XCTAssertEqual(outcome.clarity, .unclear)
    }

    func testImplausibleLabelWithoutBarcodeIsKeptButWarned() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 590), labelWarnings: [], barcode: nil, foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .nutritionLabel)
        XCTAssertEqual(outcome.nutrition.calories, 590, accuracy: 1e-9)
        XCTAssertTrue(outcome.warnings[0].contains("don't match"))
        XCTAssertEqual(outcome.sourceKind, .label)
        XCTAssertEqual(outcome.clarity, .unclear)
    }

    func testNothingUsableIsNil() {
        XCTAssertNil(NutritionLabelService.merge(label: nil, labelWarnings: ["x"], barcode: nil, foodName: "x"))
    }

    // MARK: - Clarity through the merge

    func testMergeKeepsAssessedClarityForPlausibleLabel() throws {
        let partial = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 59), labelWarnings: [], barcode: nil, foodName: "greek yogurt", clarity: .partial))
        XCTAssertEqual(partial.clarity, .partial)
        XCTAssertEqual(partial.sourceKind, .label)
        XCTAssertTrue(partial.warnings.isEmpty, "no new warning string for a partial read")

        let withRow = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 59), labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt", clarity: .partial))
        XCTAssertEqual(withRow.clarity, .partial, "a barcode that merely fills names does not change the verdict")
        XCTAssertEqual(withRow.sourceKind, .label)
    }

    func testMergeNeverLowersClarity() throws {
        // The model said unclear but the numbers pass Atwater: still unclear.
        let plausible = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 59), labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt", clarity: .unclear))
        XCTAssertEqual(plausible.clarity, .unclear)
        // Implausible + barcode rescue is unclear whatever was assessed.
        let rescued = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 590), labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt", clarity: .clear))
        XCTAssertEqual(rescued.clarity, .unclear)
        // Label nil + barcode rescue likewise.
        let noLabel = try XCTUnwrap(NutritionLabelService.merge(
            label: nil, labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt", clarity: .clear))
        XCTAssertEqual(noLabel.clarity, .unclear)
        XCTAssertEqual(max(LabelScanOutcome.Clarity.partial, .unclear), .unclear)
        XCTAssertEqual(max(LabelScanOutcome.Clarity.clear, .partial), .partial)
    }

    func testMergeEscalatesImplausibleWithoutBarcode() throws {
        for assessed in [LabelScanOutcome.Clarity.clear, .partial, .unclear] {
            let outcome = try XCTUnwrap(NutritionLabelService.merge(
                label: labelProfile(kcal: 590), labelWarnings: [], barcode: nil, foodName: "greek yogurt", clarity: assessed))
            XCTAssertEqual(outcome.clarity, .unclear, "assessed \(assessed) must escalate")
            XCTAssertEqual(outcome.sourceKind, .label)
            XCTAssertEqual(outcome.nutrition.source, .nutritionLabel, "the numbers are still the label's, for review")
            XCTAssertEqual(outcome.warnings.count, 1, "the existing Atwater warning only — no new string")
        }
    }

    func testBarcodeOutcomeIsBrandDatabaseAndClear() throws {
        let row = brandedRow(kcal: 59)
        let outcome = NutritionLabelService.barcodeOutcome(row, foodName: "greek yogurt")
        XCTAssertEqual(outcome.nutrition.source, .brandDB)
        XCTAssertEqual(outcome.nutrition.foodName, "greek yogurt", "renamed to the food being resolved")
        XCTAssertEqual(outcome.nutrition.calories, 59, accuracy: 1e-9)
        XCTAssertEqual(outcome.nutrition.sourceDetail, "Chobani")
        XCTAssertTrue(outcome.warnings.isEmpty)
        XCTAssertEqual(outcome.productName, "Greek Yogurt, Plain, Nonfat")
        XCTAssertEqual(outcome.barcodeProduct, row)
        XCTAssertEqual(outcome.servingSize, row.serving)
        XCTAssertEqual(outcome.servingSize?.grams, 170)
        XCTAssertEqual(outcome.sourceKind, .barcode)
        XCTAssertEqual(outcome.clarity, .clear)
    }

    // MARK: - Serving weight resolution

    private func weightReading(_ json: String) throws -> LabelReading { try reading(json) }

    /// The exact-arithmetic tier: two printed numbers, no estimation.
    func testNetWeightOverServingsGivesTheServingWeight() throws {
        let r = try weightReading("""
        {"found": true, "serving_size_text": "2 cookies", "servings_per_container": 8, "net_weight_grams": 453,
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        let w = try XCTUnwrap(NutritionLabelService.servingWeight(for: r))
        XCTAssertEqual(w.grams, 453.0 / 8, accuracy: 1e-9)   // 56.625
        XCTAssertEqual(w.source, .package)
        XCTAssertFalse(NutritionLabelService.needsServingWeight(r))

        let (n, warnings) = NutritionLabelService.normalize(r, foodName: "cookies")
        let profile = try XCTUnwrap(n)
        XCTAssertEqual(profile.calories, 140 * 100 / (453.0 / 8), accuracy: 1e-9)
        XCTAssertTrue(warnings.contains { $0.contains("453 g ÷ 8 servings") },
                      "the arithmetic is shown, not hidden — got \(warnings)")
    }

    /// A printed weight is more direct than the package arithmetic, so it wins
    /// even when both are available.
    func testPrintedServingWeightBeatsThePackageArithmetic() throws {
        let r = try weightReading("""
        {"found": true, "serving_size_grams": 34, "servings_per_container": 8, "net_weight_grams": 453,
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        let w = try XCTUnwrap(NutritionLabelService.servingWeight(for: r))
        XCTAssertEqual(w.grams, 34)
        XCTAssertEqual(w.source, .printed)
        let (_, warnings) = NutritionLabelService.normalize(r, foodName: "cookies")
        XCTAssertTrue(warnings.isEmpty, "a printed weight needs no explanation — got \(warnings)")
    }

    /// A weight the caller resolved (barcode row, picked USDA row, typed)
    /// overrides every tier and says where it came from.
    func testResolvedOverrideCompletesAnOtherwiseDeadLabel() throws {
        let r = try weightReading("""
        {"found": true, "serving_size_text": "2 cookies",
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        for (source, fragment) in [(NutritionLabelService.ServingWeightSource.barcode, "barcode's database row"),
                                   (.usdaRow, "USDA row you picked"),
                                   (.manual, "is the one you entered")] {
            let (n, warnings) = NutritionLabelService.normalize(
                r, foodName: "cookies", servingGramsOverride: .init(grams: 34, source: source))
            let profile = try XCTUnwrap(n, "\(source) should complete the profile")
            XCTAssertEqual(profile.calories, 140 * 100 / 34, accuracy: 1e-9)
            XCTAssertTrue(warnings.contains { $0.contains(fragment) },
                          "\(source) provenance missing — got \(warnings)")
        }
    }

    /// Bad halves of the arithmetic must yield nothing rather than a bogus
    /// weight — the Atwater check is per 100 g and cannot see a bad serving.
    /// A typed or borrowed weight gets the same band as a printed one —
    /// otherwise 100/0 makes every macro infinite.
    func testImplausibleOverrideIsRefusedNotDividedBy() throws {
        let r = try weightReading("""
        {"found": true, "serving_size_text": "2 cookies",
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        for bad in [0.0, -34.0, 2450.0, Double.nan, Double.infinity] {
            let (n, _) = NutritionLabelService.normalize(
                r, foodName: "cookies", servingGramsOverride: .init(grams: bad, source: .manual))
            XCTAssertNil(n, "\(bad) g is not a serving weight")
        }
        let (good, _) = NutritionLabelService.normalize(
            r, foodName: "cookies", servingGramsOverride: .init(grams: 34, source: .manual))
        XCTAssertEqual(try XCTUnwrap(good).calories, 140 * 100 / 34, accuracy: 1e-9)
    }

    func testPackageArithmeticGuards() throws {
        let cases = [
            ("zero servings",      #""servings_per_container": 0, "net_weight_grams": 453"#),
            ("fractional under 1", #""servings_per_container": 0.8, "net_weight_grams": 453"#),
            ("no servings line",   #""net_weight_grams": 453"#),
            ("zero net weight",    #""servings_per_container": 8, "net_weight_grams": 0"#),
            ("negative net",       #""servings_per_container": 8, "net_weight_grams": -453"#),
            ("over the band",      #""servings_per_container": 1, "net_weight_grams": 2400"#),
        ]
        for (label, fields) in cases {
            let r = try weightReading("""
            {"found": true, "serving_size_text": "2 cookies", \(fields),
             "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
            """)
            XCTAssertNil(NutritionLabelService.servingWeight(for: r), "\(label) must not produce a weight")
            XCTAssertTrue(NutritionLabelService.needsServingWeight(r), "\(label) is recoverable")
        }
    }

    /// A misread serving line is caught by the same band the display basis
    /// uses, so "245" read as "2450" becomes a question, not a tenfold error.
    func testOutOfBandPrintedServingIsRefusedAndRecoverable() throws {
        let r = try weightReading("""
        {"found": true, "serving_size_grams": 2450,
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        XCTAssertNil(NutritionLabelService.servingWeight(for: r))
        XCTAssertTrue(NutritionLabelService.needsServingWeight(r))
    }

    /// Nothing to resolve when the panel already answers the question.
    func testNeedsServingWeightIsFalseWhenThePanelIsSufficient() throws {
        let printed = try weightReading(yogurtJSON)
        XCTAssertFalse(NutritionLabelService.needsServingWeight(printed))

        let per100Only = try weightReading("""
        {"found": true, "per_100": {"basis": "g", "calories": 466, "protein_g": 6.7, "carbs_g": 66.7, "fat_g": 20, "fiber_g": 3.3}}
        """)
        XCTAssertFalse(NutritionLabelService.needsServingWeight(per100Only),
                       "a per-100 column needs no serving weight at all")

        let nothing = try weightReading("{\"found\": false}")
        XCTAssertFalse(NutritionLabelService.needsServingWeight(nothing))
    }

    /// The ml serving keeps its existing 1 g/ml warning through the new path.
    func testVolumeServingStillWarnsThroughTheResolver() throws {
        let r = try weightReading("""
        {"found": true, "serving_size_ml": 240, "per_serving": {"calories": 120, "protein_g": 8, "carbs_g": 12, "fat_g": 5, "fiber_g": 0}}
        """)
        XCTAssertEqual(NutritionLabelService.servingWeight(for: r)?.source, .printedVolume)
        let (n, warnings) = NutritionLabelService.normalize(r, foodName: "milk")
        XCTAssertEqual(try XCTUnwrap(n).calories, 50, accuracy: 1e-9)
        XCTAssertTrue(warnings.contains { $0.contains("1 g/ml") })
    }

    func testPromptAsksForTheTwoPackageFields() {
        let prompt = NutritionLabelService.prompt
        XCTAssertTrue(prompt.contains("\"servings_per_container\""))
        XCTAssertTrue(prompt.contains("\"net_weight_grams\""))
        XCTAssertTrue(prompt.contains("NET WT"), "the model must know what to look for")
        XCTAssertTrue(prompt.contains("28.3495"), "oz → g conversion is stated")
    }

    func testParsesTheTwoPackageFields() throws {
        let r = try weightReading("""
        {"found": true, "servings_per_container": 8, "net_weight_grams": 453,
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1}}
        """)
        XCTAssertEqual(r.servingsPerContainer, 8)
        XCTAssertEqual(r.netWeightGrams, 453)
    }

    /// Gemini's free-text note used to mask the reason on the failed screen.
    func testActionableReasonPrefersOurWarningOverTheModelsNote() {
        let notes = "two columns, slight glare"
        let reason = LabelScanCoordinator.actionableReason(
            [notes, "The label gives no metric serving size (grams), so per-100 g values cannot be computed."],
            notes: notes)
        XCTAssertTrue(reason.contains("no metric serving size"))

        XCTAssertEqual(LabelScanCoordinator.actionableReason([notes], notes: notes), notes,
                       "the note is still better than nothing")
        XCTAssertTrue(LabelScanCoordinator.actionableReason([], notes: nil).contains("flat and well lit"))
    }

    // MARK: - Review basis

    /// A label scan as the review sheet sees it: the normalised profile plus
    /// the serving line the panel printed.
    private func labelOutcome(_ json: String, foodName: String = "x") throws -> LabelScanOutcome {
        let r = try reading(json)
        let (n, warnings) = NutritionLabelService.normalize(r, foodName: foodName)
        return try XCTUnwrap(NutritionLabelService.merge(label: n, labelWarnings: warnings, barcode: nil,
                                                        foodName: foodName, serving: r.serving))
    }

    /// The point of the whole feature: per-serving must reproduce the panel
    /// digit for digit, not "about" it.
    func testPerServingRoundTripsThePrintedColumn() throws {
        let outcome = try labelOutcome(yogurtJSON, foodName: "greek yogurt")
        XCTAssertEqual(outcome.servingAmount, 245)
        let v = outcome.macros(in: .perServing)
        XCTAssertEqual(v.calories, 150.0)
        XCTAssertEqual(v.protein, 25.0)
        XCTAssertEqual(v.carbohydrates, 9.0)
        XCTAssertEqual(v.fat, 0.0)
        XCTAssertEqual(v.fiber, 0.0)
        XCTAssertEqual(outcome.basisCaption(.perServing), "per serving · 245 g")
    }

    /// The exactness above survives only because the profile is scaled from
    /// its raw `Double`. Scaling the DISPLAYED tenth loses 0.1 a field — this
    /// pins the difference so nobody "simplifies" the helper into it.
    func testPerServingMustScaleTheRawProfileNotTheDisplayedTenth() throws {
        let outcome = try labelOutcome(yogurtJSON, foodName: "greek yogurt")
        XCTAssertEqual(outcome.macros(in: .perServing).calories, 150.0)
        XCTAssertEqual((outcome.nutrition.calories.roundedToTenth * 245 / 100).roundedToTenth, 149.9,
                       "scaling the displayed 61.2 instead of 61.2244… drifts")
    }

    /// A panel printing BOTH columns: the printed per-100 one wins the stored
    /// profile, so per-serving is that profile scaled back — 139.8, not the
    /// printed 140. Deliberate: the sheet shows what the pipeline will use.
    func testBothColumnsShowTheStoredProfileScaledNotThePrintedServing() throws {
        let outcome = try labelOutcome("""
        {"found": true, "serving_size_grams": 30,
         "per_serving": {"calories": 140, "protein_g": 2, "carbs_g": 20, "fat_g": 6, "fiber_g": 1},
         "per_100": {"basis": "g", "calories": 466, "protein_g": 6.7, "carbs_g": 66.7, "fat_g": 20, "fiber_g": 3.3}}
        """, foodName: "cookies")
        XCTAssertEqual(outcome.macros(in: .perServing).calories, 139.8)
    }

    /// The invariant the whole change rests on: the toggle never touches the
    /// value that is stored and fed downstream.
    func testPer100gBasisIsTheStoredProfileUnchanged() throws {
        let outcome = try labelOutcome(yogurtJSON, foodName: "greek yogurt")
        let v = outcome.macros(in: .per100g)
        XCTAssertEqual(v.calories, outcome.nutrition.calories.roundedToTenth)
        XCTAssertEqual(v.protein, outcome.nutrition.protein.roundedToTenth)
        XCTAssertEqual(v.carbohydrates, outcome.nutrition.carbohydrates.roundedToTenth)
        XCTAssertEqual(v.fat, outcome.nutrition.fat.roundedToTenth)
        XCTAssertEqual(v.fiber, outcome.nutrition.fiber.roundedToTenth)
        XCTAssertEqual(outcome.basisCaption(.per100g), "per 100 g")
        XCTAssertEqual(outcome.chipTitle(.per100g), "Per 100 g")
    }

    /// A household-only serving has no weight to scale by. The chip goes away
    /// and the values stay per 100 g — a weight is never invented.
    func testHouseholdOnlyServingDisablesPerServing() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 466), labelWarnings: [], barcode: nil, foodName: "cookies", serving: nil))
        XCTAssertNil(outcome.servingAmount)
        XCTAssertEqual(outcome.resolvedBasis(preferred: .perServing), .per100g)
        XCTAssertEqual(outcome.macros(in: .perServing).calories, outcome.nutrition.calories.roundedToTenth)
        XCTAssertEqual(outcome.perServingUnavailableReason,
                       "This label gives no serving weight, so only per-100 g values can be shown.")
    }

    /// A preference is a preference: one serving-less product must not rewrite
    /// it for every later scan.
    func testPer100gPreferenceIsNeverUpgradedAndPerServingIsNeverLost() throws {
        let withServing = try labelOutcome(yogurtJSON, foodName: "greek yogurt")
        let without = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 466), labelWarnings: [], barcode: nil, foodName: "cookies", serving: nil))
        XCTAssertEqual(withServing.resolvedBasis(preferred: .per100g), .per100g)
        XCTAssertEqual(withServing.resolvedBasis(preferred: .perServing), .perServing)
        XCTAssertEqual(without.resolvedBasis(preferred: .perServing), .per100g,
                       "downgraded for display only — the stored preference is untouched")
    }

    /// A millilitre serving is the one case where per-serving is MORE honest
    /// than per-100: the printed values are exact, and it is the per-100 view
    /// that assumes 1 g/ml. So the chip stays, and the other one says "ml".
    func testVolumeDeclaredServingKeepsPerServingAndRelabelsPer100() throws {
        let outcome = try labelOutcome("""
        {"found": true, "serving_size_text": "1 cup (240ml)", "serving_size_ml": 240,
         "per_serving": {"calories": 120, "protein_g": 8, "carbs_g": 12, "fat_g": 5, "fiber_g": 0}}
        """, foodName: "milk")
        XCTAssertTrue(outcome.servingIsVolume)
        XCTAssertEqual(outcome.servingAmount, 240)
        XCTAssertNil(outcome.perServingUnavailableReason)
        XCTAssertEqual(outcome.macros(in: .perServing).calories, 120.0)
        XCTAssertEqual(outcome.chipTitle(.per100g), "Per 100 ml")
        XCTAssertEqual(outcome.basisCaption(.per100g), "per 100 ml")
        XCTAssertEqual(outcome.basisCaption(.perServing), "per serving · 240 ml")
        XCTAssertEqual(outcome.servingSize?.oneServingText, "1 serving = 1 cup (240 ml)")
    }

    /// FDC's junk unit codes ("MG", "IU") are mis-entered grams, not units:
    /// converting 245 MG would give a 0.245 g serving, a 1000x error.
    func testNonMetricDatabaseUnitDisablesPerServingWithoutConverting() throws {
        var row = brandedRow(kcal: 59)
        row = BrandedFood(fdcId: row.fdcId, description: row.description, brandOwner: row.brandOwner,
                          brandName: row.brandName, gtinUpc: row.gtinUpc, servingSize: 245,
                          servingSizeUnit: "MG", householdServingFullText: "1 cup", nutrition: row.nutrition)
        XCTAssertNil(row.serving)
        let outcome = NutritionLabelService.barcodeOutcome(row, foodName: "yogurt")
        XCTAssertNil(outcome.servingAmount)
        XCTAssertEqual(outcome.resolvedBasis(preferred: .perServing), .per100g)
        XCTAssertEqual(outcome.perServingUnavailableReason,
                       "The database lists this serving in \"MG\", not grams — per 100 g only.")
    }

    /// The Atwater check is per 100 g and cannot see a bad serving size, so
    /// the band is the only guard against a misread "245" becoming "2450".
    func testOutOfBandServingWeightDisablesPerServing() throws {
        for grams in [2450.0, 1001.0] {
            let outcome = try XCTUnwrap(NutritionLabelService.merge(
                label: labelProfile(kcal: 61), labelWarnings: [], barcode: nil, foodName: "yogurt",
                serving: ServingSize(grams: grams, householdText: nil)))
            XCTAssertNil(outcome.servingAmount, "\(grams) g is a misread, not a serving")
            XCTAssertEqual(outcome.resolvedBasis(preferred: .perServing), .per100g)
            XCTAssertTrue(try XCTUnwrap(outcome.perServingUnavailableReason).contains("can't be right"))
        }
    }

    /// Suspicious-but-possible servings are shown, not hidden — with a badge.
    func testSuspiciousServingWeightsWarnButStayAvailable() throws {
        func outcome(_ serving: ServingSize) throws -> LabelScanOutcome {
            try XCTUnwrap(NutritionLabelService.merge(label: labelProfile(kcal: 61), labelWarnings: [],
                                                      barcode: nil, foodName: "x", serving: serving))
        }
        let tiny = try outcome(ServingSize(grams: 1, householdText: "0.95 ONZ"))
        XCTAssertEqual(tiny.servingAmount, 1)
        XCTAssertTrue(tiny.perServingWarnings.contains { $0.contains("round to 0.0") })

        let huge = try outcome(ServingSize(grams: 450, householdText: "1 container"))
        XCTAssertTrue(huge.perServingWarnings.contains { $0.contains("per serving or per container") })

        let contradictory = try outcome(ServingSize(grams: 1, householdText: "1 cup"))
        XCTAssertTrue(contradictory.perServingWarnings.contains { $0.contains("doesn't fit the measure") })

        let sane = try outcome(ServingSize(grams: 245, householdText: "1 cup"))
        XCTAssertTrue(sane.perServingWarnings.isEmpty)
    }

    /// `merge` prefers the label's serving line even when it just threw the
    /// label's numbers away. Until that is fixed the sheet must say so rather
    /// than pass the scaled figure off as the database's own.
    func testBarcodeRescueWithALabelServingIsFlagged() throws {
        let row = brandedRow(kcal: 59)
        let rescued = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 900, protein: 1, carbs: 1, fat: 1),   // Atwater-implausible
            labelWarnings: [], barcode: row, foodName: "yogurt",
            serving: ServingSize(grams: 245, householdText: "1 cup")))
        XCTAssertEqual(rescued.sourceKind, .barcode)
        XCTAssertEqual(rescued.servingAmount, 245, "the label's serving, not the row's 170 g")
        XCTAssertTrue(rescued.perServingWarnings.contains { $0.contains("came from the label photo") })

        let clean = NutritionLabelService.barcodeOutcome(row, foodName: "yogurt")
        XCTAssertTrue(clean.perServingWarnings.isEmpty)
    }

    func testBarcodeOutcomePerServingUsesTheRowServing() throws {
        let outcome = NutritionLabelService.barcodeOutcome(brandedRow(kcal: 59), foodName: "yogurt")
        XCTAssertEqual(outcome.servingAmount, 170)
        XCTAssertEqual(outcome.macros(in: .perServing).calories, 100.3)   // 59 x 1.7
        XCTAssertEqual(outcome.macros(in: .per100g).calories, 59.0)
        XCTAssertEqual(outcome.basisCaption(.perServing), "per serving · 170 g")
    }

    /// The raw values are the persisted preference; renaming one would silently
    /// reset everybody to the default.
    func testBasisRawValuesArePersistable() {
        XCTAssertEqual(NutritionBasis(rawValue: "perServing"), .perServing)
        XCTAssertEqual(NutritionBasis(rawValue: "per100g"), .per100g)
        XCTAssertNil(NutritionBasis(rawValue: "junk"))
        XCTAssertEqual(NutritionBasis.storageKey, "scanReviewBasis")
    }
}

/// The scan sheet's state machine in barcode mode, driven through the
/// injectable GTIN lookup so no network is touched.
@MainActor
final class LabelScanCoordinatorTests: XCTestCase {

    /// Records every GTIN the coordinator asked for.
    private final class LookupLog {
        var codes: [String] = []
    }

    private func row(fdcId: Int = 1, gtin: String) -> BrandedFood {
        BrandedFood(
            fdcId: fdcId, description: "GREEK YOGURT, PLAIN, NONFAT", brandOwner: "Chobani, LLC", brandName: "CHOBANI",
            gtinUpc: gtin, servingSize: 170, servingSizeUnit: "g", householdServingFullText: "1 container",
            nutrition: NutritionPer100g(foodName: "q", calories: 59, protein: 10, carbohydrates: 3.5, fat: 0.4, fiber: 0,
                                        fdcId: fdcId, matchedDescription: "GREEK YOGURT, PLAIN, NONFAT",
                                        source: .brandDB, sourceDetail: "Chobani"))
    }

    private func blankPhoto() -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        return image.jpegData(compressionQuality: 0.9)!
    }

    // MARK: - Serving-weight recovery

    /// A panel with per-serving values and no weight. `read()` needs Gemini,
    /// so the state machine is driven through the same methods it calls.
    private func weightlessReading() -> LabelReading {
        LabelReading(found: true, productName: "Cookies", brand: "ACME",
                     servingSizeText: "2 cookies", servingSizeGrams: nil, servingSizeML: nil,
                     servingsPerContainer: nil, netWeightGrams: nil,
                     perServing: .init(calories: 140, protein: 2, carbs: 20, fat: 6, fiber: 1),
                     per100: nil, per100Basis: nil, notes: nil, legibility: "clear")
    }

    /// A barcode latched during the same capture answers the question for
    /// free — the user is never asked.
    func testLatchedBarcodeSuppliesTheServingWeightSilently() throws {
        let c = LabelScanCoordinator(mode: .label)
        c.barcodeProduct = row(gtin: "00818290010162")   // 170 g serving

        let outcome = try XCTUnwrap(c.completed(weightlessReading(), foodName: "cookies",
                                                weight: .init(grams: 170, source: .barcode)))
        XCTAssertEqual(outcome.nutrition.source, .nutritionLabel,
                       "the label's own numbers survive — only the weight was borrowed")
        XCTAssertEqual(outcome.nutrition.calories, 140 * 100 / 170, accuracy: 1e-9)
        XCTAssertEqual(outcome.servingSize?.grams, 170)
        XCTAssertEqual(outcome.servingAmount, 170)
        XCTAssertEqual(outcome.macros(in: .perServing).calories, 140.0,
                       "per serving reads back exactly what the panel printed")
        XCTAssertTrue(outcome.warnings.contains { $0.contains("barcode's database row") })
    }

    /// The whole point of the change: a resolved weight lands on the review
    /// sheet instead of the dead end.
    func testResolvingAWeightMovesToReview() throws {
        let c = LabelScanCoordinator(mode: .label)
        let r = weightlessReading()
        c.phase = .needsServingWeight(r)

        c.resolveServingWeight(.init(grams: 56.625, source: .package), for: r, foodName: "cookies")

        guard case .review(let outcome) = c.phase else { return XCTFail("expected .review, got \(c.phase)") }
        XCTAssertEqual(outcome.nutrition.calories, 140 * 100 / 56.625, accuracy: 1e-9)
        XCTAssertEqual(outcome.macros(in: .perServing).calories, 140.0)
        XCTAssertEqual(outcome.servingSize?.householdText, "2 cookies")
    }

    /// Giving up still explains what was missing rather than repeating the
    /// generic "panel flat and well lit" advice.
    func testAbandoningSaysWhatWasMissing() {
        let c = LabelScanCoordinator(mode: .label)
        c.phase = .needsServingWeight(weightlessReading())
        c.abandonServingWeight()
        guard case .failed(let message) = c.phase else { return XCTFail("expected .failed, got \(c.phase)") }
        XCTAssertTrue(message.contains("no serving weight"))
        XCTAssertTrue(message.contains("barcode"), "offers the way out")
    }

    /// The recovery sheet counts as reviewing, so the sheet chrome flips to
    /// light and Cancel stays legible.
    func testRecoveryPhaseUsesTheLightChrome() {
        let c = LabelScanCoordinator(mode: .label)
        XCTAssertFalse(c.isReviewing)
        c.phase = .needsServingWeight(weightlessReading())
        XCTAssertTrue(c.isReviewing)
    }

    func testBarcodeHitReviewsBrandDatabaseRow() async throws {
        let hit = row(gtin: "00818290010162")
        let log = LookupLog()
        let c = LabelScanCoordinator(mode: .barcode, lookup: { code in log.codes.append(code); return hit })
        XCTAssertEqual(c.phase, .scanning)

        // Too few digits is not a GTIN: ignored without a lookup.
        await c.handleBarcode("1234567", foodName: "greek yogurt")
        XCTAssertTrue(log.codes.isEmpty)
        XCTAssertEqual(c.phase, .scanning)

        // Vision reports a UPC-A as 13 digits with a leading 0; spaces are stripped.
        await c.handleBarcode("0 818290010162", foodName: "greek yogurt")

        XCTAssertEqual(log.codes, ["0818290010162"])
        XCTAssertEqual(c.barcodeProduct, hit)
        XCTAssertEqual(c.pendingLookups, 0)
        guard case .review(let outcome) = c.phase else { return XCTFail("expected .review, got \(c.phase)") }
        XCTAssertEqual(outcome.nutrition.source, .brandDB)
        XCTAssertEqual(outcome.nutrition.foodName, "greek yogurt")
        XCTAssertEqual(outcome.sourceKind, .barcode)
        XCTAssertEqual(outcome.clarity, .clear)
        XCTAssertEqual(outcome.barcodeProduct, hit)
        XCTAssertEqual(outcome.servingSize?.grams, 170)

        // While reviewing, another code drifting past is ignored.
        await c.handleBarcode("0 000000000000", foodName: "greek yogurt")
        XCTAssertEqual(log.codes.count, 1)
        XCTAssertEqual(c.barcodeProduct, hit)
    }

    func testBarcodeMissReportsNotFoundAndPickerRetries() async throws {
        let hit = row(gtin: "00818290010162")
        let log = LookupLog()
        let c = LabelScanCoordinator(mode: .barcode, lookup: { code in
            log.codes.append(code)
            return code == "0818290010162" ? hit : nil
        })

        await c.handleBarcode("0012345678905", foodName: "greek yogurt")
        XCTAssertEqual(c.phase, .barcodeNotFound("0012345678905"))
        XCTAssertNil(c.barcodeProduct)
        XCTAssertEqual(c.pendingLookups, 0)

        // The photo picker on the not-found view feeds a fresh code straight
        // back in — the phase guard admits .barcodeNotFound.
        await c.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(log.codes, ["0012345678905", "0818290010162"])
        guard case .review = c.phase else { return XCTFail("expected .review, got \(c.phase)") }

        // A picked photo with no barcode in it fails with guidance, and the
        // failed phase still admits the next code.
        let again = LabelScanCoordinator(mode: .barcode, lookup: { _ in log.codes.append("x"); return nil })
        await again.handleBarcode("0012345678905", foodName: "greek yogurt")
        XCTAssertEqual(again.phase, .barcodeNotFound("0012345678905"))
        await again.handlePickedPhoto(blankPhoto(), foodName: "greek yogurt")
        guard case .failed(let message) = again.phase else { return XCTFail("expected .failed, got \(again.phase)") }
        XCTAssertTrue(message.contains("No barcode was found"), message)
        await again.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(again.phase, .barcodeNotFound("0818290010162"))
    }

    func testSameBarcodeRetriesAfterMiss() async throws {
        let hit = row(gtin: "00818290010162")
        let log = LookupLog()
        // FDC misses once (a transient gap), then has the row.
        let c = LabelScanCoordinator(mode: .barcode, lookup: { code in
            log.codes.append(code)
            return log.codes.count == 1 ? nil : hit
        })
        await c.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(c.phase, .barcodeNotFound("0818290010162"))

        // A photo of the SAME barcode picked from the not-found view asks again.
        await c.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(log.codes, ["0818290010162", "0818290010162"])
        XCTAssertEqual(c.pendingLookups, 0)
        guard case .review(let outcome) = c.phase else { return XCTFail("expected .review, got \(c.phase)") }
        XCTAssertEqual(outcome.barcodeProduct, hit)
        XCTAssertEqual(c.barcodeProduct, hit)

        // A failed request is retryable with the same code too.
        struct Offline: Error {}
        let failLog = LookupLog()
        let flaky = LabelScanCoordinator(mode: .barcode, lookup: { code in
            failLog.codes.append(code)
            if failLog.codes.count == 1 { throw Offline() }
            return hit
        })
        await flaky.handleBarcode("0818290010162", foodName: "greek yogurt")
        guard case .failed(let message) = flaky.phase else { return XCTFail("expected .failed, got \(flaky.phase)") }
        XCTAssertTrue(message.hasPrefix("Couldn't look up that barcode"), message)
        await flaky.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(failLog.codes.count, 2, "the same code is looked up again")
        guard case .review = flaky.phase else { return XCTFail("expected .review, got \(flaky.phase)") }
    }

    func testRetakeClearsBarcodeOnlyInBarcodeMode() async throws {
        let hit = row(gtin: "00818290010162")
        let log = LookupLog()

        // Barcode mode: retake forgets the code so the same product scans again.
        let barcode = LabelScanCoordinator(mode: .barcode, lookup: { code in log.codes.append(code); return hit })
        await barcode.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(barcode.barcodeProduct, hit)
        barcode.retake()
        XCTAssertEqual(barcode.phase, .scanning)
        XCTAssertNil(barcode.barcodeProduct)
        await barcode.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(log.codes.count, 2, "the same code is looked up again")
        guard case .review = barcode.phase else { return XCTFail("expected .review, got \(barcode.phase)") }

        // Label mode: the passive barcode survives a retake so a code seen
        // before the shutter still rescues the second attempt.
        log.codes.removeAll()
        let label = LabelScanCoordinator(mode: .label, lookup: { code in log.codes.append(code); return hit })
        await label.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(label.barcodeProduct, hit)
        XCTAssertEqual(label.phase, .scanning, "passive: the phase does not move")
        label.retake()
        XCTAssertEqual(label.phase, .scanning)
        XCTAssertEqual(label.barcodeProduct, hit)
        await label.handleBarcode("0818290010162", foodName: "greek yogurt")
        XCTAssertEqual(log.codes.count, 1, "one lookup per distinct code")

        // Switching a barcode sheet to label mode drops the code unconditionally.
        barcode.switchToLabel()
        XCTAssertEqual(barcode.mode, .label)
        XCTAssertEqual(barcode.phase, .scanning)
        XCTAssertNil(barcode.barcodeProduct)
    }
}
