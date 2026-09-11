import XCTest
@testable import VizNutrition3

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
    }

    func testUnreadableLabelFallsBackToBarcodeRow() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: nil, labelWarnings: ["No nutrition panel was legible in the photo."],
            barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .brandDB)
        XCTAssertEqual(outcome.nutrition.foodName, "greek yogurt", "renamed to the food being resolved")
        XCTAssertEqual(outcome.warnings.count, 2)
        XCTAssertTrue(outcome.warnings.last!.contains("scanned barcode"))
    }

    func testImplausibleLabelWithBarcodeUsesBarcode() throws {
        // A misread digit: 590 kcal with yogurt macros fails the Atwater check.
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 590), labelWarnings: [], barcode: brandedRow(kcal: 59), foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .brandDB)
        XCTAssertEqual(outcome.nutrition.calories, 59, accuracy: 1e-9)
        XCTAssertTrue(outcome.warnings[0].contains("inconsistent"))
    }

    func testImplausibleLabelWithoutBarcodeIsKeptButWarned() throws {
        let outcome = try XCTUnwrap(NutritionLabelService.merge(
            label: labelProfile(kcal: 590), labelWarnings: [], barcode: nil, foodName: "greek yogurt"))
        XCTAssertEqual(outcome.nutrition.source, .nutritionLabel)
        XCTAssertEqual(outcome.nutrition.calories, 590, accuracy: 1e-9)
        XCTAssertTrue(outcome.warnings[0].contains("don't match"))
    }

    func testNothingUsableIsNil() {
        XCTAssertNil(NutritionLabelService.merge(label: nil, labelWarnings: ["x"], barcode: nil, foodName: "x"))
    }
}
