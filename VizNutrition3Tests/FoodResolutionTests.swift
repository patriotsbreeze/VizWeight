import XCTest
@testable import VizNutrition3

/// The confirm screen's pure resolution step, the carried-over identification
/// fields, and the recomputable consumed component.
final class FoodResolutionTests: XCTestCase {

    private func food(_ name: String, alternatives: [String] = [], isPackaged: Bool = false,
                      brandCandidates: [String] = []) -> FoodIdentification {
        FoodIdentification(name: name,
                           normalizedBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
                           isGranular: false, alternatives: alternatives,
                           isPackaged: isPackaged, brandCandidates: brandCandidates)
    }

    private let chobani = BrandedFood(
        fdcId: 77, description: "GREEK YOGURT, PLAIN, NONFAT", brandOwner: "Chobani, LLC", brandName: "CHOBANI",
        gtinUpc: nil, servingSize: 170, servingSizeUnit: "g", householdServingFullText: "1 container",
        nutrition: NutritionPer100g(foodName: "q", calories: 59, protein: 10, carbohydrates: 3.5, fat: 0.4, fiber: 0,
                                    fdcId: 77, matchedDescription: "GREEK YOGURT, PLAIN, NONFAT",
                                    source: .brandDB, sourceDetail: "Chobani"))

    // MARK: - FoodIdentification

    func testDecodeDefaultsNewFields() throws {
        let json = """
        {"name": "banana", "isGranular": false}
        """
        let f = try JSONDecoder().decode(FoodIdentification.self, from: Data(json.utf8))
        XCTAssertFalse(f.isPackaged)
        XCTAssertEqual(f.brandCandidates, [])
    }

    func testRenamedCarriesBrandFields() {
        let f = food("plain greek yogurt", isPackaged: true, brandCandidates: ["Chobani Plain Nonfat Greek Yogurt"])
        let r = f.renamed(to: "vanilla greek yogurt")
        XCTAssertEqual(r.name, "vanilla greek yogurt")
        XCTAssertTrue(r.isPackaged)
        XCTAssertEqual(r.brandCandidates, f.brandCandidates)
    }

    // MARK: - FoodConfirmView.resolve

    private func resolve(_ foods: [FoodIdentification], _ items: [UUID: FoodConfirmView.ItemState]) -> [ConfirmedFood] {
        FoodConfirmView.resolve(foods: foods, items: items, canonicalKey: { $0.lowercased() })
    }

    func testDefaultKeepsIdentifiedNames() {
        let a = food("grilled chicken breast"), b = food("steamed white rice")
        let out = resolve([a, b], [:])
        XCTAssertEqual(out.map(\.food.name), ["grilled chicken breast", "steamed white rice"])
        XCTAssertEqual(out[0].resolution.hint, BrandHint.none)
        XCTAssertNil(out[0].resolution.override)
        XCTAssertEqual(out[0].food.id, a.id, "unchanged name keeps the same identification")
    }

    func testTwoCustomNamesBothSurvive() {
        // Regression: the old single `editingCustomFor` dropped the typed text
        // of every food except the last one edited.
        let a = food("grilled chicken breast"), b = food("steamed white rice")
        var sa = FoodConfirmView.ItemState(choice: .custom, genericName: a.name)
        sa.customText = " roasted turkey breast "
        var sb = FoodConfirmView.ItemState(choice: .custom, genericName: b.name)
        sb.customText = "cooked quinoa"
        let out = resolve([a, b], [a.id: sa, b.id: sb])
        XCTAssertEqual(out.map(\.food.name), ["roasted turkey breast", "cooked quinoa"])
        XCTAssertEqual(out.map(\.resolution.chosenName), ["roasted turkey breast", "cooked quinoa"])
        XCTAssertNotEqual(out[0].food.id, a.id, "renamed copies carry new ids — the VM matches by canonical key")
    }

    func testEmptyCustomFallsBackToGenericName() {
        let a = food("apple", alternatives: ["pear"])
        var s = FoodConfirmView.ItemState(choice: .custom, genericName: "pear")
        s.customText = "   "
        XCTAssertEqual(resolve([a], [a.id: s]).first?.food.name, "pear")
    }

    func testRemovedFoodsAreDropped() {
        let a = food("napkin"), b = food("banana")
        let out = resolve([a, b], [a.id: FoodConfirmView.ItemState(choice: .removed, genericName: a.name)])
        XCTAssertEqual(out.map(\.food.name), ["banana"])
    }

    func testPackagedFoodGetsPackagedHint() {
        let a = food("plain greek yogurt", isPackaged: true)
        XCTAssertEqual(resolve([a], [:]).first?.resolution.hint, .packaged)
    }

    func testBrandRowBecomesOverrideAndKeepsGenericGeometryName() throws {
        let a = food("plain greek yogurt", alternatives: ["sour cream"], isPackaged: true)
        let s = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: "plain greek yogurt")
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.food.name, "plain greek yogurt", "geometry/density keep the generic name")
        XCTAssertEqual(out.resolution.hint, .brand("Chobani"))
        XCTAssertEqual(out.resolution.displayName, "Chobani Greek Yogurt, Plain, Nonfat")
        XCTAssertEqual(out.resolution.brandRow, chobani)
        let override = try XCTUnwrap(out.resolution.override)
        XCTAssertEqual(override.source, .brandDB)
        XCTAssertEqual(override.calories, 59, accuracy: 1e-9)
        XCTAssertEqual(override.foodName, "plain greek yogurt", "override is renamed to the food it now describes")
    }

    func testPickedBrandedSuggestionOverrides() throws {
        let a = food("yogurt")
        let suggestion = FoodConfirmView.SearchSuggestion(
            id: "b:77", kind: .branded, title: "Greek Yogurt, Plain, Nonfat",
            subtitle: "Chobani · 59.0 kcal/100 g", nutrition: chobani.nutrition, brandRow: chobani)
        var s = FoodConfirmView.ItemState(choice: .custom, genericName: a.name)
        s.customText = suggestion.title
        s.pickedSuggestion = suggestion
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.food.name, "Greek Yogurt, Plain, Nonfat")
        XCTAssertEqual(out.resolution.hint, .brand("Chobani"))
        XCTAssertEqual(out.resolution.override?.source, .brandDB)
    }

    func testPickedGenericSuggestionOverridesWithUSDA() throws {
        let a = food("yogurt")
        let usda = NutritionPer100g(foodName: "yogurt", calories: 59, protein: 10, carbohydrates: 3.6, fat: 0.7, fiber: 0,
                                    fdcId: 170903, matchedDescription: "Yogurt, Greek, plain, nonfat")
        let suggestion = FoodConfirmView.SearchSuggestion(
            id: "g:170903", kind: .generic, title: "Yogurt, Greek, plain, nonfat",
            subtitle: "USDA", nutrition: usda, brandRow: nil)
        var s = FoodConfirmView.ItemState(choice: .custom, genericName: a.name)
        s.customText = suggestion.title
        s.pickedSuggestion = suggestion
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.override?.source, .usda)
        XCTAssertEqual(out.resolution.override?.fdcId, 170903, "SR refuse still keys off the row")
        XCTAssertEqual(out.resolution.hint, BrandHint.none)
    }

    func testLabelScanWinsOverBrandRow() throws {
        let a = food("plain greek yogurt", isPackaged: true)
        let label = NutritionPer100g(foodName: "x", calories: 61, protein: 10.2, carbohydrates: 3.7, fat: 0, fiber: 0,
                                     matchedDescription: "Plain Nonfat Greek Yogurt", source: .nutritionLabel, sourceDetail: "Chobani")
        let scan = LabelScanOutcome(nutrition: label, warnings: ["w"], productName: "Plain Nonfat Greek Yogurt", barcodeProduct: nil)
        var s = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: a.name)
        s.labelScan = scan
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.override?.source, .nutritionLabel)
        XCTAssertEqual(out.resolution.override?.calories ?? 0, 61, accuracy: 1e-9)
        XCTAssertEqual(out.resolution.overrideWarnings, ["w"])
        XCTAssertEqual(out.resolution.labelScan, scan)
        XCTAssertEqual(out.resolution.displayName, "Chobani Greek Yogurt, Plain, Nonfat", "brand pick keeps its display name")
    }

    func testLabelScanAloneNamesTheProductAndBrand() throws {
        let a = food("granola bar")
        let label = NutritionPer100g(foodName: "x", calories: 400, protein: 8, carbohydrates: 65, fat: 12, fiber: 5,
                                     matchedDescription: "Crunchy Oats & Honey", source: .nutritionLabel, sourceDetail: "Nature Valley")
        var s = FoodConfirmView.ItemState(choice: .option(a.name), genericName: a.name)
        s.labelScan = LabelScanOutcome(nutrition: label, warnings: [], productName: "Crunchy Oats & Honey", barcodeProduct: nil)
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.displayName, "Crunchy Oats & Honey")
        XCTAssertEqual(out.resolution.hint, .brand("Nature Valley"))
        XCTAssertEqual(out.food.name, "granola bar")
    }

    // MARK: - ConsumedComponent

    private func component(nutrition: NutritionPer100g, finished: Bool = false) -> ConsumedComponent {
        ConsumedComponent(name: "whole avocado", foodName: "whole avocado", canonicalKey: "avocado",
                          consumedMassGrams: 200, servedMassGrams: 250, volumeBeforeCM3: 260, volumeAfterCM3: 50,
                          itemFinished: finished, nutrition: nutrition,
                          edibleFraction: RefuseAdjustment.edibleFraction(for: nutrition, name: "whole avocado"))
    }

    func testRefuseAppliesToServedAlwaysAndConsumedOnlyWhenFinished() {
        let usda = NutritionPer100g(foodName: "whole avocado", calories: 160, protein: 2, carbohydrates: 8.5, fat: 14.7, fiber: 6.7)
        let unfinished = component(nutrition: usda)
        XCTAssertEqual(unfinished.edibleFraction, 0.74, accuracy: 1e-9)
        XCTAssertEqual(unfinished.consumedMacros.calories, 320, accuracy: 1e-9, "before − after is already flesh-only")
        XCTAssertEqual(unfinished.servedMacros.calories, (250 * 0.74 * 1.6).roundedToTenth, accuracy: 1e-9)
        let finished = component(nutrition: usda, finished: true)
        XCTAssertEqual(finished.consumedMacros.calories, (200 * 0.74 * 1.6).roundedToTenth, accuracy: 1e-9)
    }

    func testRecomputedWithLabelProfileSkipsRefuseAndKeepsIdentity() {
        let usda = NutritionPer100g(foodName: "whole avocado", calories: 160, protein: 2, carbohydrates: 8.5, fat: 14.7, fiber: 6.7)
        let original = component(nutrition: usda)
        let label = NutritionPer100g(foodName: "x", calories: 100, protein: 5, carbohydrates: 10, fat: 4, fiber: 1, source: .nutritionLabel)
        let updated = original.recomputed(with: label, warnings: ["label warning"])
        XCTAssertEqual(updated.id, original.id)
        XCTAssertEqual(updated.edibleFraction, 1.0, "label values are edible-basis")
        XCTAssertEqual(updated.consumedMacros.calories, 200, accuracy: 1e-9)
        XCTAssertEqual(updated.servedMacros.calories, 250, accuracy: 1e-9)
        XCTAssertEqual(updated.warnings, ["label warning"])
        XCTAssertEqual(updated.consumedMassGrams, 200, "masses never change")
        XCTAssertEqual(updated.nutrition.source, .nutritionLabel)
    }
}
