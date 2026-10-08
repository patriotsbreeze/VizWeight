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
        XCTAssertNil(out[0].resolution.overrideSource)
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
        XCTAssertEqual(out.resolution.overrideSource, .brandRow)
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
        XCTAssertEqual(out.resolution.overrideSource, .suggestion)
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
        XCTAssertEqual(out.resolution.overrideSource, .suggestion)
    }

    func testLabelScanWinsOverBrandRow() throws {
        let a = food("plain greek yogurt", isPackaged: true)
        let label = NutritionPer100g(foodName: "x", calories: 61, protein: 10.2, carbohydrates: 3.7, fat: 0, fiber: 0,
                                     matchedDescription: "Plain Nonfat Greek Yogurt", source: .nutritionLabel, sourceDetail: "Chobani")
        let scan = LabelScanOutcome(nutrition: label, warnings: ["w"], productName: "Plain Nonfat Greek Yogurt", barcodeProduct: nil)
        var s = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: a.name)
        s.labelScan = scan
        s.lastOverride = .scan
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.override?.source, .nutritionLabel)
        XCTAssertEqual(out.resolution.override?.calories ?? 0, 61, accuracy: 1e-9)
        XCTAssertEqual(out.resolution.overrideWarnings, ["w"])
        XCTAssertEqual(out.resolution.labelScan, scan)
        XCTAssertEqual(out.resolution.overrideSource, .scan)
        XCTAssertEqual(out.resolution.brandRow, chobani, "the losing brand row is still carried")
        XCTAssertEqual(out.resolution.displayName, "Chobani Greek Yogurt, Plain, Nonfat", "brand pick keeps its display name")
    }

    // MARK: - Last-write-wins across brand row, suggestion and scan

    private let cookieLabel = NutritionPer100g(foodName: "x", calories: 480, protein: 5, carbohydrates: 70, fat: 20, fiber: 2,
                                               matchedDescription: "Chocolate Sandwich Cookies", source: .nutritionLabel,
                                               sourceDetail: "Oreo")

    private var cookieScan: LabelScanOutcome {
        LabelScanOutcome(nutrition: cookieLabel, warnings: ["label warning"], productName: "Chocolate Sandwich Cookies",
                         barcodeProduct: nil, servingSize: ServingSize(grams: 34, householdText: "3 cookies"))
    }

    private var genericYogurt: FoodConfirmView.SearchSuggestion {
        let usda = NutritionPer100g(foodName: "yogurt", calories: 59, protein: 10, carbohydrates: 3.6, fat: 0.7, fiber: 0,
                                    fdcId: 170903, matchedDescription: "Yogurt, Greek, plain, nonfat")
        return FoodConfirmView.SearchSuggestion(id: "g:170903", kind: .generic, title: "Yogurt, Greek, plain, nonfat",
                                                subtitle: "USDA", nutrition: usda, brandRow: nil)
    }

    func testBrandPickAfterLabelScanWins() throws {
        let a = food("plain greek yogurt", isPackaged: true)
        var s = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: a.name)
        s.labelScan = cookieScan
        s.lastOverride = .brandRow
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.overrideSource, .brandRow)
        XCTAssertEqual(out.resolution.override?.source, .brandDB)
        XCTAssertEqual(out.resolution.override?.calories ?? 0, 59, accuracy: 1e-9)
        XCTAssertEqual(out.resolution.overrideWarnings, [], "the losing scan's warnings do not apply")
        XCTAssertEqual(out.resolution.labelScan, cookieScan, "the losing scan is still carried")
        XCTAssertEqual(out.resolution.displayName, "Chobani Greek Yogurt, Plain, Nonfat")
    }

    func testSuggestionAfterLabelScanWins() throws {
        let a = food("yogurt")
        var s = FoodConfirmView.ItemState(choice: .custom, genericName: a.name)
        s.customText = genericYogurt.title
        s.pickedSuggestion = genericYogurt
        s.labelScan = cookieScan
        s.lastOverride = .suggestion
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.overrideSource, .suggestion)
        XCTAssertEqual(out.resolution.override?.source, .usda)
        XCTAssertEqual(out.resolution.override?.fdcId, 170903)
        XCTAssertEqual(out.resolution.labelScan, cookieScan)
        XCTAssertNil(out.resolution.displayName, "a losing scan does not name the product")
        XCTAssertEqual(out.resolution.hint, BrandHint.none, "a losing scan does not set the brand hint")
    }

    func testGenericSuggestionMatchingAnOptionStillWinsOverCarriedScan() throws {
        // Before card: a generic suggestion won over a scan. After card: the
        // identifier offers that title as an option, so `defaultState` seeds
        // `.option(title)` + the rebuilt suggestion + the carried scan, stamped
        // `.suggestion` — built here by hand. The scan must not win by default.
        let a = food("greek yogurt", alternatives: [genericYogurt.title])
        var s = FoodConfirmView.ItemState(choice: .option(genericYogurt.title), genericName: genericYogurt.title)
        s.pickedSuggestion = genericYogurt
        s.labelScan = cookieScan
        s.lastOverride = .suggestion
        XCTAssertEqual(FoodConfirmView.effectiveOverride(s), .suggestion)

        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.overrideSource, .suggestion)
        XCTAssertEqual(out.resolution.override?.source, .usda)
        XCTAssertEqual(out.resolution.override?.fdcId, 170903)
        XCTAssertEqual(out.food.name, genericYogurt.title, "the name follows the option, not the payload")
        XCTAssertEqual(out.resolution.chosenName, genericYogurt.title)
        XCTAssertEqual(out.resolution.override?.foodName, genericYogurt.title, "renamed to the food it now describes")
        XCTAssertEqual(out.resolution.labelScan, cookieScan, "the losing scan is still carried…")
        XCTAssertEqual(out.resolution.overrideWarnings, [], "…without its warnings")
        XCTAssertNil(out.resolution.displayName, "a losing scan does not name the product")
        XCTAssertEqual(out.resolution.hint, BrandHint.none)
        XCTAssertNil(out.resolution.anchorServing, "a generic suggestion never anchors, whatever the scan carries")

        // Without the stamp the scan would win — that was the defect.
        s.lastOverride = nil
        XCTAssertEqual(FoodConfirmView.effectiveOverride(s), .scan)
        // With no scan at all, the seed resolves to the suggestion outright.
        s.labelScan = nil
        let alone = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(alone.resolution.overrideSource, .suggestion)
        XCTAssertEqual(alone.resolution.override?.fdcId, 170903)
    }

    func testBarcodeOutcomeReplacesLabelInTheSameSlot() throws {
        let a = food("plain greek yogurt")
        var s = FoodConfirmView.ItemState(choice: .option(a.name), genericName: a.name)
        s.labelScan = cookieScan
        s.lastOverride = .scan
        // A later barcode scan lands in the same slot.
        s.labelScan = NutritionLabelService.barcodeOutcome(chobani, foodName: a.name)
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.overrideSource, .scan)
        XCTAssertEqual(out.resolution.labelScan?.sourceKind, .barcode)
        XCTAssertEqual(out.resolution.override?.source, .brandDB)
        XCTAssertEqual(out.resolution.override?.calories ?? 0, 59, accuracy: 1e-9)
        XCTAssertEqual(out.resolution.displayName, "Greek Yogurt, Plain, Nonfat")
        XCTAssertEqual(out.resolution.hint, .brand("Chobani"))
        XCTAssertEqual(out.resolution.anchorServing, chobani.serving, "the barcode row's serving anchors")
    }

    func testClearedScanFallsBackToBrandRow() throws {
        let a = food("plain greek yogurt", isPackaged: true)
        var s = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: a.name)
        s.labelScan = cookieScan
        s.lastOverride = .scan
        // Clear: the payload goes and the stamp is dropped.
        s.labelScan = nil
        s.lastOverride = nil
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.resolution.overrideSource, .brandRow)
        XCTAssertEqual(out.resolution.override?.source, .brandDB)
        XCTAssertNil(out.resolution.labelScan)

        // Even a stale `.scan` stamp with no scan present falls through.
        s.lastOverride = .scan
        XCTAssertEqual(FoodConfirmView.effectiveOverride(s), .brandRow)
    }

    func testDeselectedBrandFallsBackToScan() throws {
        let a = food("plain greek yogurt", alternatives: ["sour cream"])
        var s = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: a.name)
        s.labelScan = cookieScan
        s.lastOverride = .brandRow
        // Tapping a generic option deselects the row; its stamp is now stale.
        s.choice = .option("sour cream")
        s.genericName = "sour cream"
        let out = try XCTUnwrap(resolve([a], [a.id: s]).first)
        XCTAssertEqual(out.food.name, "sour cream")
        XCTAssertEqual(out.resolution.overrideSource, .scan)
        XCTAssertEqual(out.resolution.override?.source, .nutritionLabel)
        XCTAssertEqual(out.resolution.overrideWarnings, ["label warning"])
        XCTAssertNil(out.resolution.brandRow)
        XCTAssertEqual(out.resolution.displayName, "Chocolate Sandwich Cookies", "the scan names the product once nothing else does")
        XCTAssertEqual(out.resolution.hint, .brand("Oreo"))
    }

    func testEffectiveOverrideTable() {
        typealias S = FoodConfirmView.ItemState
        let brandedSuggestion = FoodConfirmView.SearchSuggestion(
            id: "b:77", kind: .branded, title: "Greek Yogurt, Plain, Nonfat", subtitle: "Chobani",
            nutrition: chobani.nutrition, brandRow: chobani)

        func state(_ choice: S.Choice, suggestion: FoodConfirmView.SearchSuggestion? = nil,
                   scan: Bool = false, last: NutritionOverrideSource? = nil) -> S {
            var s = S(choice: choice, genericName: "yogurt")
            s.pickedSuggestion = suggestion
            s.labelScan = scan ? cookieScan : nil
            s.lastOverride = last
            return s
        }

        // Nothing present → nil, whatever the stamp says.
        XCTAssertNil(FoodConfirmView.effectiveOverride(state(.option("yogurt"))))
        XCTAssertNil(FoodConfirmView.effectiveOverride(state(.option("yogurt"), last: .scan)))
        XCTAssertNil(FoodConfirmView.effectiveOverride(state(.custom)))
        // A picked suggestion counts under any choice: the after card re-seeds
        // a carried generic one under the matching option (an option tap clears it).
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.custom, suggestion: genericYogurt)), .suggestion)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.option("yogurt"), suggestion: genericYogurt)), .suggestion)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.custom, suggestion: brandedSuggestion)), .suggestion)
        // Single payloads.
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.brand(chobani))), .brandRow)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.option("yogurt"), scan: true)), .scan)
        // Two payloads: the stamp decides.
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.brand(chobani), scan: true, last: .scan)), .scan)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.brand(chobani), scan: true, last: .brandRow)), .brandRow)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.custom, suggestion: genericYogurt, scan: true, last: .suggestion)), .suggestion)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.custom, suggestion: genericYogurt, scan: true, last: .scan)), .scan)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.option("yogurt"), suggestion: genericYogurt, scan: true, last: .suggestion)), .suggestion)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.option("yogurt"), suggestion: genericYogurt, scan: true, last: .scan)), .scan)
        // Two payloads, no or stale stamp: scan, then suggestion, then row.
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.brand(chobani), scan: true)), .scan)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.brand(chobani), scan: true, last: .suggestion)), .scan)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.custom, suggestion: genericYogurt, scan: true)), .scan)
        XCTAssertEqual(FoodConfirmView.effectiveOverride(state(.custom, suggestion: genericYogurt, last: .brandRow)), .suggestion)
    }

    func testServingIsPermissiveButAnchorServingIsWinnerOnly() throws {
        // Generic suggestion won; a losing scan with a serving is carried.
        let a = food("yogurt")
        var s = FoodConfirmView.ItemState(choice: .custom, genericName: a.name)
        s.customText = genericYogurt.title
        s.pickedSuggestion = genericYogurt
        s.labelScan = cookieScan
        s.lastOverride = .suggestion
        let generic = try XCTUnwrap(resolve([a], [a.id: s]).first).resolution
        XCTAssertEqual(generic.overrideSource, .suggestion)
        XCTAssertNil(generic.anchorServing, "a generic USDA suggestion never anchors, and a losing scan must not flip the gate")
        XCTAssertEqual(generic.serving?.grams, 34, "…but the slider may still show the scan's serving")

        // Brand row won over a carried scan: display and anchor both say the row's serving.
        let yogurt = food("plain greek yogurt", isPackaged: true)
        var b = FoodConfirmView.ItemState(choice: .brand(chobani), genericName: yogurt.name)
        b.labelScan = cookieScan
        b.lastOverride = .brandRow
        let brand = try XCTUnwrap(resolve([yogurt], [yogurt.id: b]).first).resolution
        XCTAssertEqual(brand.anchorServing, chobani.serving)
        XCTAssertEqual(brand.serving, chobani.serving)

        // The accessors depend only on the winner and the carried payloads.
        var direct = FoodResolution(chosenName: "plain greek yogurt", brandRow: chobani, labelScan: cookieScan, overrideSource: .brandRow)
        XCTAssertEqual(direct.anchorServing, chobani.serving)
        XCTAssertEqual(direct.serving, chobani.serving)

        // Scan won over a carried brand row: the scan's own serving anchors.
        direct.overrideSource = .scan
        XCTAssertEqual(direct.anchorServing?.grams, 34)
        XCTAssertEqual(direct.serving?.grams, 34)

        // Branded suggestion: its row anchors.
        direct.overrideSource = .suggestion
        XCTAssertEqual(direct.anchorServing, chobani.serving)

        // No winner: nothing anchors, but display still finds a serving.
        direct.overrideSource = nil
        XCTAssertNil(direct.anchorServing)
        XCTAssertEqual(direct.serving, chobani.serving, "brand row first, then the scan")
        direct.brandRow = nil
        XCTAssertEqual(direct.serving?.grams, 34)
        direct.labelScan = nil
        XCTAssertNil(direct.serving)
    }

    func testMergeResolutionAllNilIsPassthrough() {
        let new = FoodResolution(chosenName: "steamed white rice")
        XCTAssertEqual(ConsumedViewModel.mergeResolution(existing: nil, new: new), new)
        let existing = FoodResolution(chosenName: "steamed white rice", hint: .packaged)
        XCTAssertEqual(ConsumedViewModel.mergeResolution(existing: existing, new: new), new,
                       "an existing decision with no override adds nothing")
        // The after card is authoritative: a cleared scan and a deselected row stick.
        var scanned = FoodResolution(chosenName: "steamed white rice", override: cookieLabel,
                                     labelScan: cookieScan, overrideSource: .scan)
        XCTAssertEqual(ConsumedViewModel.mergeResolution(existing: scanned, new: new), new)
        scanned = FoodResolution(chosenName: "steamed white rice", override: chobani.nutrition,
                                 brandRow: chobani, overrideSource: .brandRow)
        XCTAssertEqual(ConsumedViewModel.mergeResolution(existing: scanned, new: new), new)
    }

    func testMergeResolutionCarriesGenericSuggestionOnly() throws {
        let usda = genericYogurt.nutrition
        let existing = FoodResolution(chosenName: "Yogurt, Greek, plain, nonfat", override: usda, overrideSource: .suggestion)
        let new = FoodResolution(chosenName: "yogurt, greek, PLAIN, nonfat")
        let merged = ConsumedViewModel.mergeResolution(existing: existing, new: new)
        XCTAssertEqual(merged.override, usda)
        XCTAssertEqual(merged.overrideSource, .suggestion)
        XCTAssertEqual(merged.chosenName, new.chosenName, "the after card's name is kept")

        // Renamed → no carry.
        let renamed = FoodResolution(chosenName: "vanilla yogurt")
        XCTAssertNil(ConsumedViewModel.mergeResolution(existing: existing, new: renamed).override)

        // The after card made its own decision → no carry.
        let scanned = FoodResolution(chosenName: existing.chosenName, override: cookieLabel,
                                     labelScan: cookieScan, overrideSource: .scan)
        XCTAssertEqual(ConsumedViewModel.mergeResolution(existing: existing, new: scanned), scanned)

        // A branded suggestion re-seeds as its row, so it is never carried here.
        let branded = FoodResolution(chosenName: existing.chosenName, override: chobani.nutrition,
                                     brandRow: chobani, overrideSource: .suggestion)
        XCTAssertNil(ConsumedViewModel.mergeResolution(existing: branded, new: new).override)

        // Only a USDA generic profile qualifies.
        var label = existing
        label.override = cookieLabel
        XCTAssertNil(ConsumedViewModel.mergeResolution(existing: label, new: new).override)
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

    func testWithConsumedMassRecomputesConsumedOnlyAndKeepsIdentity() {
        let usda = NutritionPer100g(foodName: "whole avocado", calories: 160, protein: 2, carbohydrates: 8.5, fat: 14.7, fiber: 6.7)
        let original = component(nutrition: usda)
        XCTAssertFalse(original.portionAdjusted)
        XCTAssertEqual(original.estimatedConsumedMassGrams, 200, "defaults to the initial consumed mass")

        let more = original.withConsumedMass(300)
        XCTAssertEqual(more.id, original.id)
        XCTAssertEqual(more.consumedMassGrams, 300)
        XCTAssertEqual(more.estimatedConsumedMassGrams, 200, "the app's estimate is remembered for Reset")
        XCTAssertTrue(more.portionAdjusted)
        XCTAssertEqual(more.consumedMacros.calories, 480, accuracy: 1e-9, "unfinished → no refuse on consumed")
        XCTAssertEqual(more.servedMassGrams, 250, "served stays the scan's estimate")
        XCTAssertEqual(more.servedMacros.calories, original.servedMacros.calories, accuracy: 1e-9)

        let back = more.withConsumedMass(200)
        XCTAssertFalse(back.portionAdjusted)
        XCTAssertEqual(back.consumedMacros.calories, original.consumedMacros.calories, accuracy: 1e-9)
    }

    func testWithConsumedMassKeepsRefuseForFinishedItemsAndClampsAtZero() {
        let usda = NutritionPer100g(foodName: "whole avocado", calories: 160, protein: 2, carbohydrates: 8.5, fat: 14.7, fiber: 6.7)
        let finished = component(nutrition: usda, finished: true).withConsumedMass(300)
        XCTAssertEqual(finished.consumedMacros.calories, (300 * 0.74 * 1.6).roundedToTenth, accuracy: 1e-9)

        let negative = component(nutrition: usda).withConsumedMass(-40)
        XCTAssertEqual(negative.consumedMassGrams, 0)
        XCTAssertEqual(negative.consumedMacros.calories, 0, accuracy: 1e-9)
        XCTAssertEqual(component(nutrition: usda).withConsumedMass(.nan).consumedMassGrams, 0)
    }

    func testLabelRescanAfterPortionChangeKeepsTheAdjustedGrams() {
        let usda = NutritionPer100g(foodName: "whole avocado", calories: 160, protein: 2, carbohydrates: 8.5, fat: 14.7, fiber: 6.7)
        let label = NutritionPer100g(foodName: "x", calories: 100, protein: 5, carbohydrates: 10, fat: 4, fiber: 1, source: .nutritionLabel)
        let rescanned = component(nutrition: usda).withConsumedMass(300).recomputed(with: label, warnings: [])
        XCTAssertEqual(rescanned.consumedMassGrams, 300)
        XCTAssertTrue(rescanned.portionAdjusted)
        XCTAssertEqual(rescanned.consumedMacros.calories, 300, accuracy: 1e-9, "300 g × 100 kcal/100 g, edible-basis")
    }

    func testDiagnosticsSurviveRecomputedAndWithConsumedMass() {
        let usda = NutritionPer100g(foodName: "whole avocado", calories: 160, protein: 2, carbohydrates: 8.5, fat: 14.7, fiber: 6.7)
        let label = NutritionPer100g(foodName: "x", calories: 100, protein: 5, carbohydrates: 10, fat: 4, fiber: 1, source: .nutritionLabel)
        var d = MassDiagnostics()
        d.method = "mesh"
        d.volumeDebug = "mesh · mask · base 0.412"
        d.volumeCM3PhotoOnly = 240
        d.densityPrior = 0.96
        d.densitySource = "fao:avocado"
        d.llmGrams = 220
        d.fusedGrams = 231.5
        d.usedLLM = true
        d.lowConfidence = true
        d.anchor = "llm"
        d.splitBranch = .fusedProportional
        let original = ConsumedComponent(name: "whole avocado", foodName: "whole avocado", canonicalKey: "avocado",
                                         consumedMassGrams: 200, servedMassGrams: 250, volumeBeforeCM3: 260, volumeAfterCM3: 50,
                                         itemFinished: false, nutrition: usda,
                                         edibleFraction: RefuseAdjustment.edibleFraction(for: usda, name: "whole avocado"),
                                         diagnostics: d)
        XCTAssertEqual(original.diagnostics, d)
        // Every results-screen edit copies the component; the provenance of
        // the ORIGINAL estimate must ride along unchanged, or History would
        // describe the slider's number with the pipeline's diagnostics gone.
        XCTAssertEqual(original.recomputed(with: label, warnings: ["w"]).diagnostics, d)
        XCTAssertEqual(original.withConsumedMass(300).diagnostics, d)
        XCTAssertEqual(original.withServingAnchor(.density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: false)).diagnostics, d)
        XCTAssertEqual(original.withConsumedMass(300).recomputed(with: label, warnings: []).withServingAnchor(nil).diagnostics, d)
        XCTAssertEqual(ConsumedComponent(name: "a", foodName: "a", canonicalKey: "a", consumedMassGrams: 1, servedMassGrams: 1,
                                         volumeBeforeCM3: 1, volumeAfterCM3: 0, itemFinished: false, nutrition: usda,
                                         edibleFraction: 1).diagnostics,
                       MassDiagnostics(), "omitted → defaults")
    }

    // MARK: - Portion slider scale

    func testPortionScaleCentresTheEstimateAndStepsInQuartersThenWholes() {
        XCTAssertEqual(Array(PortionScale.stops.prefix(9)), [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2])
        XCTAssertEqual(PortionScale.stops[PortionScale.estimateIndex], 1)
        XCTAssertEqual(PortionScale.defaultMaxIndex, 8, "default window 0…2×")
        XCTAssertEqual(PortionScale.estimateIndex * 2, PortionScale.defaultMaxIndex, "1× sits dead centre")
        XCTAssertTrue(PortionScale.stops.dropFirst(9).allSatisfy { $0 == $0.rounded() }, "whole numbers past 2×")
        XCTAssertEqual(PortionScale.stops, PortionScale.stops.sorted())
        XCTAssertTrue(PortionScale.minMaxIndex > PortionScale.estimateIndex, "1× can never be retracted off the track")
    }

    func testPortionScaleNearestAndCoveringIndex() {
        XCTAssertEqual(PortionScale.nearestIndex(toMultiplier: 1.0), 4)
        XCTAssertEqual(PortionScale.nearestIndex(toMultiplier: 0.6), 2, "½")
        XCTAssertEqual(PortionScale.nearestIndex(toMultiplier: 2.4), 8, "2 is closer than 3")
        XCTAssertEqual(PortionScale.nearestIndex(toMultiplier: 2.6), 9, "3")
        XCTAssertEqual(PortionScale.nearestIndex(toMultiplier: 99), PortionScale.stops.count - 1)
        XCTAssertEqual(PortionScale.nearestIndex(toMultiplier: .nan), PortionScale.estimateIndex)
        XCTAssertEqual(PortionScale.indexCovering(multiplier: 2.0), 8)
        XCTAssertEqual(PortionScale.indexCovering(multiplier: 2.1), 9)
        XCTAssertEqual(PortionScale.indexCovering(multiplier: 50), PortionScale.stops.count - 1)
    }

    func testPortionScaleLabels() {
        XCTAssertEqual(PortionScale.label(for: 0), "0")
        XCTAssertEqual(PortionScale.label(for: 0.25), "¼")
        XCTAssertEqual(PortionScale.label(for: 0.75), "¾")
        XCTAssertEqual(PortionScale.label(for: 1), "1×")
        XCTAssertEqual(PortionScale.label(for: 1.5), "1½")
        XCTAssertEqual(PortionScale.label(for: 2), "2")
        XCTAssertEqual(PortionScale.label(for: 3), "3")
    }

    func testPortionTextParsing() {
        XCTAssertEqual(PortionSlider.parse("187"), 187)
        XCTAssertEqual(PortionSlider.parse(" 187.5 "), 187.5)
        XCTAssertEqual(PortionSlider.parse("187,5"), 187.5, "European decimal comma")
        XCTAssertNil(PortionSlider.parse("abc"))
        XCTAssertNil(PortionSlider.parse(""))
        XCTAssertEqual(PortionSlider.text(187.4), "187")
    }

    // MARK: - ServingSize

    func testHouseholdParsing() {
        XCTAssertEqual(ServingSize.parseHousehold("3 COOKIES")?.count, 3)
        XCTAssertEqual(ServingSize.parseHousehold("3 COOKIES")?.unit, "cookies")
        XCTAssertEqual(ServingSize.parseHousehold("1 cup (240ml)")?.unit, "cup")
        XCTAssertEqual(ServingSize.parseHousehold("ABOUT 15 CHIPS")?.count, 15)
        XCTAssertEqual(ServingSize.parseHousehold("1/2 cup")?.count, 0.5)
        XCTAssertEqual(ServingSize.parseHousehold("1 1/2 cups")?.count, 1.5)
        XCTAssertEqual(ServingSize.parseHousehold("1½ cups")?.count, 1.5)
        XCTAssertEqual(ServingSize.parseHousehold("2 TBSP")?.unit, "tbsp")
        XCTAssertNil(ServingSize.parseHousehold("container"), "no leading quantity")
        XCTAssertNil(ServingSize.parseHousehold("1 serving"), "a serving is not a household unit")
        XCTAssertNil(ServingSize.parseHousehold(nil))
        XCTAssertNil(ServingSize.parseHousehold(""))
    }

    func testServingEquivalenceInCookies() {
        let s = ServingSize(grams: 51, householdText: "3 cookies")
        XCTAssertEqual(s.oneServingText, "1 serving = 3 cookies (51 g)")
        XCTAssertEqual(s.portionText(forGrams: 34), "≈ 0.7 servings · 2 cookies (34 g)")
        XCTAssertEqual(s.portionText(forGrams: 17), "≈ 0.3 servings · 1 cookie (17 g)")
        XCTAssertEqual(s.portionText(forGrams: 42), "≈ 0.8 servings · 2½ cookies (42 g)")
        XCTAssertEqual(s.portionText(forGrams: 2), "≈ 0.0 servings · <½ cookie (2 g)")
    }

    func testServingEquivalenceInMeasuresAndContainers() {
        let cup = ServingSize(grams: 245, householdText: "1 cup (245g)")
        XCTAssertEqual(cup.portionText(forGrams: 163), "≈ 0.7 servings · ⅔ cup (163 g)")
        XCTAssertEqual(cup.portionText(forGrams: 368), "≈ 1.5 servings · 1½ cups (368 g)")
        XCTAssertEqual(cup.portionText(forGrams: 343), "≈ 1.4 servings · 1.4 cups (343 g)")
        let tub = ServingSize(grams: 170, householdText: "1 CONTAINER")
        XCTAssertEqual(tub.portionText(forGrams: 340), "≈ 2.0 servings · 2 containers (340 g)")
        XCTAssertEqual(tub.oneServingText, "1 serving = 1 container (170 g)")
        let tbsp = ServingSize(grams: 32, householdText: "2 tbsp")
        XCTAssertEqual(tbsp.portionText(forGrams: 48), "≈ 1.5 servings · 3 tbsp (48 g)")
        let plain = ServingSize(grams: 170, householdText: nil)
        XCTAssertEqual(plain.portionText(forGrams: 120), "≈ 0.7 servings (120 g)")
        XCTAssertEqual(plain.oneServingText, "1 serving = 170 g")
    }

    func testServingFromBrandRowAndLabelReading() {
        XCTAssertEqual(chobani.serving?.grams, 170)
        XCTAssertEqual(chobani.serving?.count, 1)
        XCTAssertEqual(chobani.serving?.unit, "container")
        let ounces = BrandedFood(fdcId: 1, description: "X", brandOwner: nil, brandName: nil, gtinUpc: nil,
                                 servingSize: 1, servingSizeUnit: "oz", householdServingFullText: "1 bar",
                                 nutrition: NutritionPer100g(foodName: "x", calories: 1, protein: 0, carbohydrates: 0, fat: 0, fiber: 0))
        XCTAssertNil(ounces.serving, "a non-metric FDC serving unit is not converted")
        var reading = LabelReading(found: true, productName: nil, brand: nil, servingSizeText: "1 cup (245g)",
                                   servingSizeGrams: 245, servingSizeML: nil, perServing: nil, per100: nil,
                                   per100Basis: nil, notes: nil)
        XCTAssertEqual(reading.serving?.unit, "cup")
        XCTAssertEqual(reading.serving?.grams, 245)
        reading.servingSizeGrams = nil
        XCTAssertNil(reading.serving)
    }

    // MARK: - Serving-anchored mass (countable pieces, serving-derived density)

    func testCountableServingDetection() {
        XCTAssertTrue(ServingSize(grams: 34, householdText: "3 COOKIES (34g)").isCountable)
        XCTAssertTrue(ServingSize(grams: 57, householdText: "2 slices (57 g)").isCountable)
        XCTAssertTrue(ServingSize(grams: 48, householdText: "2 mini muffins (48g)").isCountable)
        XCTAssertTrue(ServingSize(grams: 170, householdText: "1 container").isCountable)
        XCTAssertTrue(ServingSize(grams: 28, householdText: "ABOUT 15 CHIPS (1 oz)").isCountable, "a metric paren is not a piece count")
        XCTAssertFalse(ServingSize(grams: 245, householdText: "1 cup (245g)").isCountable, "a measure is the density path")
        XCTAssertFalse(ServingSize(grams: 240, householdText: "1 cup (240ml)").isCountable)
        XCTAssertFalse(ServingSize(grams: 80, householdText: "1 PACKAGE (2 BARS)").isCountable, "the package is not the piece the label prices")
        XCTAssertFalse(ServingSize(grams: 40, householdText: "1/4 cup dry").isCountable, "fractional AND a measure")
        XCTAssertFalse(ServingSize(grams: 20, householdText: "1/2 cookie").isCountable, "half a piece is not a whole count")
        XCTAssertFalse(ServingSize(grams: 28, householdText: "1 oz").isCountable)
        XCTAssertFalse(ServingSize(grams: 60, householdText: "2 fl oz").isCountable)
        XCTAssertFalse(ServingSize(grams: 170, householdText: nil).isCountable)
    }

    func testPerPieceGramsFromCountableServing() {
        XCTAssertEqual(ServingSize(grams: 34, householdText: "3 COOKIES (34g)").perPieceGrams ?? 0, 34.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(ServingSize(grams: 48, householdText: "2 mini muffins (48g)").perPieceGrams, 24)
        XCTAssertEqual(ServingSize(grams: 95, householdText: "1 bagel").perPieceGrams, 95)
        XCTAssertNil(ServingSize(grams: 245, householdText: "1 cup (245g)").perPieceGrams)
        XCTAssertNil(ServingSize(grams: 80, householdText: "1 PACKAGE (2 BARS)").perPieceGrams)
        XCTAssertNil(ServingSize(grams: 170, householdText: nil).perPieceGrams)
    }

    func testVolumeServingDerivesDensity() throws {
        let cup = try XCTUnwrap(ServingSize(grams: 245, householdText: "1 cup (245g)").derivedDensity)
        XCTAssertEqual(cup, 245 / 236.588, accuracy: 1e-9)
        XCTAssertEqual(cup, 1.0356, accuracy: 5e-5)
        let tbsp = try XCTUnwrap(ServingSize(grams: 32, householdText: "2 tbsp").derivedDensity)
        XCTAssertEqual(tbsp, 32 / (2 * 14.787), accuracy: 1e-9)
        XCTAssertEqual(tbsp, 1.082, accuracy: 5e-4)
        let flOz = try XCTUnwrap(ServingSize(grams: 240, householdText: "8 fl oz").derivedDensity)
        XCTAssertEqual(flOz, 240 / (8 * 29.5735), accuracy: 1e-9)

        // Exactly one measure token, singularised; the only two-token form is fl oz.
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "cups"), 236.588)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "Tablespoons"), 14.787)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "tsp"), 4.929)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "ml"), 1)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "litre"), 1000)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "pints"), 473.176)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "quart"), 946.353)
        XCTAssertEqual(ServingSize.volumeMillilitres(unit: "fluid ounces"), 29.5735)
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "cup dry"), "a dry-measure cup says nothing about as-eaten volume")
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "cup prepared"))
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "oz"))
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "g"))
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "gram"))
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "mg"))
        XCTAssertNil(ServingSize.volumeMillilitres(unit: "cookies"))
        XCTAssertNil(ServingSize(grams: 40, householdText: "1/4 cup dry").derivedDensity)
        XCTAssertNil(ServingSize(grams: 34, householdText: "3 cookies").derivedDensity, "pieces derive no density")
        XCTAssertNil(ServingSize(grams: 170, householdText: nil).derivedDensity)
    }

    func testWeightOrMlDeclaredServingDerivesNoDensity() {
        // A serving printed in ml is stored as grams at 1 g/ml: deriving a
        // density from it would be circular.
        XCTAssertNil(ServingSize(grams: 240, householdText: "1 cup (240ml)", isVolumeDeclared: true).derivedDensity)
        let milk = BrandedFood(fdcId: 2, description: "MILK", brandOwner: nil, brandName: nil, gtinUpc: nil,
                               servingSize: 240, servingSizeUnit: "ml", householdServingFullText: "1 cup",
                               nutrition: NutritionPer100g(foodName: "x", calories: 1, protein: 0, carbohydrates: 0, fat: 0, fiber: 0))
        XCTAssertEqual(milk.serving?.isVolumeDeclared, true)
        XCTAssertEqual(milk.serving?.grams, 240, "still usable by the slider")
        XCTAssertNil(milk.serving?.derivedDensity)
        XCTAssertEqual(chobani.serving?.isVolumeDeclared, false)

        var reading = LabelReading(found: true, productName: nil, brand: nil, servingSizeText: "1 cup (240ml)",
                                   servingSizeGrams: nil, servingSizeML: 240, perServing: nil, per100: nil,
                                   per100Basis: nil, notes: nil)
        XCTAssertEqual(reading.serving?.isVolumeDeclared, true)
        XCTAssertNil(reading.serving?.derivedDensity)
        reading.servingSizeGrams = 245
        XCTAssertEqual(reading.serving?.isVolumeDeclared, false, "a printed mass wins over the ml figure")
        XCTAssertNotNil(reading.serving?.derivedDensity)

        // Weight-only household units derive nothing either.
        XCTAssertNil(ServingSize(grams: 28, householdText: "1 oz").derivedDensity)
        XCTAssertNil(ServingSize(grams: 100, householdText: "100 g").derivedDensity)
    }

    func testImplausibleServingDensityIsRejected() {
        XCTAssertNil(ServingSize(grams: 400, householdText: "1 cup").derivedDensity, "1.69 g/cm³ is outside the food band")
        XCTAssertNil(ServingSize(grams: 20, householdText: "1 cup").derivedDensity, "0.085 g/cm³ is below it")
        XCTAssertNotNil(ServingSize(grams: 30, householdText: "1 cup").derivedDensity, "0.127 g/cm³ (puffed cereal) passes")
        XCTAssertNotNil(ServingSize(grams: 331, householdText: "1 cup").derivedDensity, "1.399 g/cm³ passes")
        // The same band the density chain applies to Aqua-Calc / USDA values.
        XCTAssertTrue(DensityDatabaseService.isPlausibleFoodDensity(0.1))
        XCTAssertTrue(DensityDatabaseService.isPlausibleFoodDensity(1.4))
        XCTAssertFalse(DensityDatabaseService.isPlausibleFoodDensity(0.099))
        XCTAssertFalse(DensityDatabaseService.isPlausibleFoodDensity(1.401))
    }

    func testServingDensityEntryMatchesMakeEntry() throws {
        let serving = ServingSize(grams: 245, householdText: "1 cup (245g)")
        let entry = try XCTUnwrap(ServingAnchoredMass.densityEntry(for: serving, foodName: "greek yogurt"))
        let expected = DensityDatabaseService.makeEntry(name: "greek yogurt (label serving)",
                                                        density: try XCTUnwrap(serving.derivedDensity))
        XCTAssertEqual(entry.name, expected.name)
        XCTAssertEqual(entry.density_mean, expected.density_mean)
        XCTAssertEqual(entry.density_min, expected.density_min)
        XCTAssertEqual(entry.density_max, expected.density_max)
        XCTAssertEqual(entry.variance, expected.variance)
        XCTAssertEqual(entry.algorithm, expected.algorithm)
        XCTAssertEqual(entry.algorithm, "voxel")
        XCTAssertEqual(ServingAnchoredMass.densityEntry(for: ServingSize(grams: 110, householdText: "1 cup"), foodName: "granola")?.algorithm,
                       "chbs", "same < 0.6 routing rule as every other derived entry")
        XCTAssertNil(ServingAnchoredMass.densityEntry(for: nil, foodName: "x"))
        XCTAssertNil(ServingAnchoredMass.densityEntry(for: ServingSize(grams: 34, householdText: "3 cookies"), foodName: "x"))

        // The swap touches only anchored, non-duplicate keys, and marks volumeDebug.
        let yogurt = FoodComponentResult(food: food("greek yogurt"), volumeCM3: 100, densityEntry: nil, volumeDebug: "vox b=1")
        let apple = FoodComponentResult(food: food("apple"), volumeCM3: 100, densityEntry: nil, volumeDebug: "vox")
        let scan = LabelScanOutcome(nutrition: cookieLabel, warnings: [], productName: nil, barcodeProduct: nil, servingSize: serving)
        let resolution = FoodResolution(chosenName: "greek yogurt", override: cookieLabel, labelScan: scan, overrideSource: .scan)
        let resolutionFor = { (c: FoodComponentResult) in c.food.name == "greek yogurt" ? resolution : nil }
        let swapped = ServingAnchoredMass.applyDensityOverrides([yogurt, apple], resolutionFor: resolutionFor,
                                                                skipKeys: [], keyOf: { $0.food.name })
        XCTAssertEqual(swapped[0].densityEntry?.name, "greek yogurt (label serving)")
        XCTAssertEqual(swapped[0].densityEntry?.density_mean ?? 0, 245 / 236.588, accuracy: 1e-9)
        XCTAssertEqual(swapped[0].volumeDebug, "vox b=1 · ρ 1.036 (serving)")
        XCTAssertNil(swapped[1].densityEntry, "unanchored item untouched")
        XCTAssertEqual(swapped[1].volumeDebug, "vox")
        let skipped = ServingAnchoredMass.applyDensityOverrides([yogurt, apple], resolutionFor: resolutionFor,
                                                                skipKeys: ["greek yogurt"], keyOf: { $0.food.name })
        XCTAssertNil(skipped[0].densityEntry, "a duplicated key never anchors")
        XCTAssertEqual(skipped[0].volumeDebug, "vox b=1")
    }

    func testPieceAnchorRequiresCountableServingAndPositiveCount() throws {
        var r = FoodResolution(chosenName: "cookies", override: cookieLabel, labelScan: cookieScan, overrideSource: .scan)
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: r), "no count yet")
        r.pieceCount = 0
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: r), "nothing counted on the plate")
        r.pieceCount = 4
        r.pieceCountAfter = 1
        let anchor = try XCTUnwrap(ServingAnchoredMass.pieceAnchor(for: r))
        XCTAssertEqual(anchor.perPiece, 34.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(anchor.unit, "cookies")
        XCTAssertEqual(anchor.before, 4)
        XCTAssertEqual(anchor.after, 1)
        r.pieceCountAfter = nil
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: r)?.after)
        // A zero-gram serving never anchors, however many pieces were counted.
        var zero = r
        zero.labelScan?.servingSize = ServingSize(grams: 0, householdText: "3 cookies")
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: zero), "perPieceGrams must be > 0")

        // A measure serving is not countable, whatever was counted.
        var cup = r
        cup.labelScan?.servingSize = ServingSize(grams: 245, householdText: "1 cup (245g)")
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: cup))
        // A losing scan under a generic suggestion has no anchor serving.
        r.overrideSource = .suggestion
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: r))
        XCTAssertNil(ServingAnchoredMass.pieceAnchor(for: nil))
    }

    func testAnchorServingIsWinnerOnly() {
        XCTAssertNil(ServingAnchoredMass.serving(for: nil))
        let generic = FoodResolution(chosenName: "yogurt", override: genericYogurt.nutrition,
                                     labelScan: cookieScan, overrideSource: .suggestion)
        XCTAssertNil(ServingAnchoredMass.serving(for: generic), "a carried losing scan never anchors")
        XCTAssertEqual(generic.serving?.grams, 34, "…even though the display serving finds it")
        XCTAssertFalse(ServingAnchoredMass.gate([generic, nil]))
        XCTAssertFalse(ServingAnchoredMass.gate([]))

        let brand = FoodResolution(chosenName: "plain greek yogurt", override: chobani.nutrition,
                                   brandRow: chobani, labelScan: cookieScan, overrideSource: .brandRow)
        XCTAssertEqual(ServingAnchoredMass.serving(for: brand), chobani.serving)
        XCTAssertTrue(ServingAnchoredMass.gate([generic, brand]), "one anchored item opens the gate")
        var scan = brand
        scan.overrideSource = .scan
        XCTAssertEqual(ServingAnchoredMass.serving(for: scan)?.grams, 34, "the scan's own serving once it wins")
        var none = brand
        none.overrideSource = nil
        XCTAssertNil(ServingAnchoredMass.serving(for: none))
        XCTAssertEqual(none.serving, chobani.serving, "display still finds a serving")
    }

    func testPiecesEatenRules() {
        XCTAssertEqual(ServingAnchoredMass.piecesEaten(before: 4, after: nil, presentAfter: false), 4, "absent from the after scan → finished")
        XCTAssertEqual(ServingAnchoredMass.piecesEaten(before: 4, after: 1, presentAfter: false), 4, "absence wins over a stale count")
        XCTAssertEqual(ServingAnchoredMass.piecesEaten(before: 4, after: 1, presentAfter: true), 3)
        XCTAssertEqual(ServingAnchoredMass.piecesEaten(before: 4, after: 4, presentAfter: true), 0)
        XCTAssertEqual(ServingAnchoredMass.piecesEaten(before: 4, after: 6, presentAfter: true), 0, "never negative")
        XCTAssertNil(ServingAnchoredMass.piecesEaten(before: 4, after: nil, presentAfter: true), "present but uncounted → caller falls back")

        // Plausibility flags only when the anchor disagrees with EVERY reference by > 2.5×.
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 100, geometryGrams: 300, llmGrams: 90))
        XCTAssertFalse(ServingAnchoredMass.anchorPlausible(anchoredGrams: 100, geometryGrams: 300, llmGrams: 20))
        XCTAssertFalse(ServingAnchoredMass.anchorPlausible(anchoredGrams: 10, geometryGrams: 300, llmGrams: 90))
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 132, geometryGrams: 1088, llmGrams: 120),
                      "the 1088 g muffin: the LLM agrees, so an over-read geometry alone must not flag it")
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 132, geometryGrams: 1088, llmGrams: nil),
                      "portion call failed: geometry alone is the very signal the anchor overrules, so one reference never flags")
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 10, geometryGrams: 300, llmGrams: nil))
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 10, geometryGrams: 0, llmGrams: 300),
                      "unmeasured volume: the LLM alone never flags either")
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 250, geometryGrams: 100, llmGrams: 100), "2.5× exactly is not > 2.5×")
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 40, geometryGrams: 100, llmGrams: 100), "1/2.5 exactly is not < 1/2.5")
        XCTAssertFalse(ServingAnchoredMass.anchorPlausible(anchoredGrams: 251, geometryGrams: 100, llmGrams: 100))
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 132, geometryGrams: 0, llmGrams: nil), "nothing to compare against")
        XCTAssertTrue(ServingAnchoredMass.anchorPlausible(anchoredGrams: 0, geometryGrams: 100, llmGrams: 90), "no anchored grams, nothing to flag")
    }
}

/// A scan made from the results list is the newest write: it becomes the
/// winner on the food's resolution regardless of what the confirm card chose.
@MainActor
final class ConsumedOverrideSourceTests: XCTestCase {

    func testApplyNutritionOverrideRecordsScanAsWinner() throws {
        let vm = ConsumedViewModel()
        let chobani = BrandedFood(
            fdcId: 77, description: "GREEK YOGURT, PLAIN, NONFAT", brandOwner: "Chobani, LLC", brandName: "CHOBANI",
            gtinUpc: nil, servingSize: 170, servingSizeUnit: "g", householdServingFullText: "1 container",
            nutrition: NutritionPer100g(foodName: "q", calories: 59, protein: 10, carbohydrates: 3.5, fat: 0.4, fiber: 0,
                                        fdcId: 77, matchedDescription: "GREEK YOGURT, PLAIN, NONFAT",
                                        source: .brandDB, sourceDetail: "Chobani"))
        let food = FoodIdentification(name: "zz-test-yogurt",
                                      normalizedBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
                                      isGranular: false)
        // The confirm card picked the brand row.
        vm.confirmBeforeFoods([ConfirmedFood(
            food: food,
            resolution: FoodResolution(chosenName: food.name, hint: .brand("Chobani"), override: chobani.nutrition,
                                       brandRow: chobani, overrideSource: .brandRow))])
        let key = vm.canonicalKey(food.name)
        XCTAssertEqual(vm.resolutions[key]?.overrideSource, .brandRow)

        vm.components = [ConsumedComponent(name: "Chobani Greek Yogurt", foodName: food.name, canonicalKey: key,
                                           consumedMassGrams: 120, servedMassGrams: 170, volumeBeforeCM3: 160,
                                           volumeAfterCM3: 40, itemFinished: false, nutrition: chobani.nutrition,
                                           edibleFraction: 1)]

        let label = NutritionPer100g(foodName: "x", calories: 61, protein: 10.2, carbohydrates: 3.7, fat: 0, fiber: 0,
                                     matchedDescription: "Plain Nonfat Greek Yogurt", source: .nutritionLabel, sourceDetail: "Chobani")
        let outcome = LabelScanOutcome(nutrition: label, warnings: ["w"], productName: "Plain Nonfat Greek Yogurt",
                                       barcodeProduct: nil, servingSize: ServingSize(grams: 150, householdText: "1 cup (150g)"))
        vm.applyNutritionOverride(outcome, to: vm.components[0].id)

        let res = try XCTUnwrap(vm.resolutions[key])
        XCTAssertEqual(res.overrideSource, .scan)
        XCTAssertEqual(res.labelScan, outcome)
        XCTAssertEqual(res.override?.source, .nutritionLabel)
        XCTAssertEqual(res.override?.foodName, food.name, "renamed to the food it now describes")
        XCTAssertEqual(res.overrideWarnings, ["w"])
        XCTAssertEqual(res.brandRow, chobani, "the superseded row is still carried")
        XCTAssertEqual(res.anchorServing?.grams, 150, "the scan's serving anchors, not the row's")
        XCTAssertEqual(vm.components[0].nutrition.source, .nutritionLabel)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 120, "masses never change")
    }

    // MARK: - Serving anchors after a results-screen scan

    private let cookieLabel = NutritionPer100g(foodName: "x", calories: 480, protein: 5, carbohydrates: 70, fat: 20, fiber: 2,
                                               matchedDescription: "Chocolate Sandwich Cookies", source: .nutritionLabel, sourceDetail: "Oreo")
    private let perCookie = 34.0 / 3
    private let appliedPieces = ServingAnchor.pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 4, left: 1, appliedAtCompute: true)

    private func scan(_ household: String?, grams: Double, isVolumeDeclared: Bool = false) -> LabelScanOutcome {
        LabelScanOutcome(nutrition: cookieLabel, warnings: [], productName: "Chocolate Sandwich Cookies", barcodeProduct: nil,
                         servingSize: ServingSize(grams: grams, householdText: household, isVolumeDeclared: isVolumeDeclared))
    }

    private func component(anchor: ServingAnchor?, grams: Double = 34, name: String = "zz-test-cookies") -> ConsumedComponent {
        ConsumedComponent(name: name, foodName: name, canonicalKey: name, consumedMassGrams: grams,
                          servedMassGrams: 45.33, volumeBeforeCM3: 60, volumeAfterCM3: 15, itemFinished: false,
                          nutrition: cookieLabel, edibleFraction: 1, servingAnchor: anchor)
    }

    func testGramsOnlyRescanKeepsTheAppliedPiecesAnchor() {
        let vm = ConsumedViewModel()
        vm.components = [component(anchor: appliedPieces)]
        // The panel printed grams but no household line: nothing to anchor with.
        vm.applyNutritionOverride(scan(nil, grams: 40), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor, appliedPieces, "the anchor the pipeline applied is not erased")
        XCTAssertEqual(vm.resolutions["zz-test-cookies"]?.overrideSource, .scan, "the nutrition still moved to the scan")
        XCTAssertEqual(vm.components[0].nutrition.source, .nutritionLabel)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 34)
    }

    func testRescanOfTheSameServingKeepsTheAppliedAnchorAndItsCounts() {
        let vm = ConsumedViewModel()
        vm.components = [component(anchor: appliedPieces)]
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor, appliedPieces,
                       "same grams per piece: the counted caption and the provenance badge stay true")
    }

    func testRescanWithADifferentServingInstallsAPostComputeAnchor() throws {
        let vm = ConsumedViewModel()
        vm.components = [component(anchor: appliedPieces, grams: 45.33)]
        vm.applyNutritionOverride(scan("2 cookies (30g)", grams: 30), to: vm.components[0].id)
        guard case .pieces(let perPiece, let unit, let served, let left, let applied)? = vm.components[0].servingAnchor else {
            return XCTFail("expected a pieces anchor, got \(String(describing: vm.components[0].servingAnchor))")
        }
        XCTAssertEqual(perPiece, 15)
        XCTAssertEqual(unit, "cookies")
        XCTAssertEqual(served, 3, "the current grams in the NEW serving's pieces, snapped to a half")
        XCTAssertNil(left)
        XCTAssertFalse(applied, "these grams never used the new serving")
        XCTAssertEqual(vm.components[0].consumedMassGrams, 45.33, "masses never change")
    }

    func testScanOnAnUnanchoredRowInstallsAPostComputeAnchorThatTracksTheLatestScan() {
        let vm = ConsumedViewModel()
        vm.components = [component(anchor: nil, grams: 120)]
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor,
                       .pieces(perPieceGrams: perCookie, unit: "cookies", served: 10.5, left: nil, appliedAtCompute: false))
        XCTAssertEqual(vm.components[0].consumedMassGrams, 120)
        // A later grams-only scan: a post-compute anchor simply follows the scan.
        vm.applyNutritionOverride(scan(nil, grams: 40), to: vm.components[0].id)
        XCTAssertNil(vm.components[0].servingAnchor)
        // And a volume-type serving offers the density a rescan would use.
        vm.applyNutritionOverride(scan("1 cup (245g)", grams: 245), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor,
                       .density(gPerCM3: 245 / 236.588, servingText: "1 cup = 245 g", appliedAtCompute: false))
    }

    func testDensityAnchorSurvivesOnlyARestatingRescan() {
        let vm = ConsumedViewModel()
        let applied = ServingAnchor.density(gPerCM3: 245 / 236.588, servingText: "1 cup = 245 g", appliedAtCompute: true)
        vm.components = [component(anchor: applied)]
        vm.applyNutritionOverride(scan("1 cup (245g)", grams: 245), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor, applied)
        vm.applyNutritionOverride(scan(nil, grams: 245), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor, applied, "a grams-only panel has nothing to replace it with")
        vm.applyNutritionOverride(scan("1 cup (200g)", grams: 200), to: vm.components[0].id)
        XCTAssertEqual(vm.components[0].servingAnchor,
                       .density(gPerCM3: 200 / 236.588, servingText: "1 cup = 200 g", appliedAtCompute: false),
                       "a different density is a different serving: offered for a rescan, never claimed")
    }

    func testAnchorAfterRescanTable() {
        let post = ServingAnchor.pieces(perPieceGrams: perCookie, unit: "cookies", served: 3, left: nil, appliedAtCompute: false)
        let other = ServingAnchor.pieces(perPieceGrams: 15, unit: "cookies", served: 2, left: nil, appliedAtCompute: false)
        let otherUnit = ServingAnchor.pieces(perPieceGrams: perCookie, unit: "bars", served: 3, left: nil, appliedAtCompute: false)
        let density = ServingAnchor.density(gPerCM3: 1.0, servingText: "1 cup = 237 g", appliedAtCompute: false)
        XCTAssertNil(ConsumedViewModel.anchorAfterRescan(existing: nil, candidate: nil))
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: nil, candidate: post), post)
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: appliedPieces, candidate: nil), appliedPieces)
        XCTAssertNil(ConsumedViewModel.anchorAfterRescan(existing: post, candidate: nil), "a post-compute anchor tracks the latest scan")
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: appliedPieces, candidate: post), appliedPieces,
                       "same serving: keep the applied anchor and its counts")
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: appliedPieces, candidate: other), other)
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: appliedPieces, candidate: otherUnit), otherUnit)
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: appliedPieces, candidate: density), density)
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: post, candidate: other), other)
        XCTAssertEqual(ConsumedViewModel.anchorAfterRescan(existing: post, candidate: post), post)
        // The helpers behind it.
        XCTAssertTrue(appliedPieces.appliedAtCompute)
        XCTAssertFalse(post.appliedAtCompute)
        XCTAssertTrue(appliedPieces.describesSameServing(as: post))
        XCTAssertTrue(post.describesSameServing(as: appliedPieces))
        XCTAssertFalse(appliedPieces.describesSameServing(as: other))
        XCTAssertFalse(appliedPieces.describesSameServing(as: density))
        XCTAssertTrue(density.describesSameServing(as: .density(gPerCM3: 1.0, servingText: "2 cups = 473 g", appliedAtCompute: true)))
    }

    func testPostComputeAnchorTable() {
        XCTAssertNil(ConsumedViewModel.postComputeAnchor(serving: nil, consumedGrams: 50))
        XCTAssertEqual(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 34, householdText: "3 COOKIES (34g)"), consumedGrams: 45.33),
                       .pieces(perPieceGrams: perCookie, unit: "cookies", served: 4, left: nil, appliedAtCompute: false))
        XCTAssertEqual(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 34, householdText: "3 COOKIES (34g)"), consumedGrams: 40),
                       .pieces(perPieceGrams: perCookie, unit: "cookies", served: 3.5, left: nil, appliedAtCompute: false), "snapped to a half")
        XCTAssertEqual(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 245, householdText: "1 cup (245g)"), consumedGrams: 40),
                       .density(gPerCM3: 245 / 236.588, servingText: "1 cup = 245 g", appliedAtCompute: false))
        XCTAssertNil(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 40, householdText: nil), consumedGrams: 40), "grams only")
        XCTAssertNil(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 80, householdText: "1 PACKAGE (2 BARS)"), consumedGrams: 40))
        XCTAssertNil(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 240, householdText: "1 cup (240ml)", isVolumeDeclared: true), consumedGrams: 40),
                     "a volume-declared serving derives no density")
        XCTAssertNil(ConsumedViewModel.postComputeAnchor(serving: ServingSize(grams: 0, householdText: "2 cookies"), consumedGrams: 40), "0 g per piece anchors nothing")
    }

    func testSetPiecesEatenSnapsToHalvesAndRoutesThroughTheSlider() {
        let vm = ConsumedViewModel()
        let counted = ServingAnchor.pieces(perPieceGrams: 10, unit: "cookies", served: 4, left: 1, appliedAtCompute: true)
        vm.components = [component(anchor: counted, grams: 30), component(anchor: nil, grams: 50, name: "zz-test-apple")]
        let cookies = vm.components[0].id
        let apple = vm.components[1].id

        vm.setPiecesEaten(2.3, for: cookies)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 25, "2.3 → 2.5 pieces × 10 g")
        XCTAssertEqual(vm.consumedMassGrams, 75, "the headline total is the sum of the rows, as after a slider move")
        XCTAssertEqual(vm.consumedMacros.calories, cookieLabel.scaled(toGrams: 25).calories + cookieLabel.scaled(toGrams: 50).calories,
                       accuracy: 1e-9)
        XCTAssertTrue(vm.components[0].portionAdjusted)

        vm.setPiecesEaten(-1, for: cookies)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 0, "never below zero")
        vm.setPiecesEaten(.nan, for: cookies)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 0, "a non-finite count is ignored")

        vm.setPiecesEaten(3, for: apple)
        XCTAssertEqual(vm.components[1].consumedMassGrams, 50, "no pieces anchor: nothing to step")
        vm.setPiecesEaten(3, for: UUID())
        XCTAssertEqual(vm.consumedMassGrams, 50)

        // A post-compute pieces anchor steps too — the stepper is the point of it.
        vm.components[1] = vm.components[1].withServingAnchor(
            .pieces(perPieceGrams: 15, unit: "slices", served: 3, left: nil, appliedAtCompute: false))
        vm.setPiecesEaten(3, for: apple)
        XCTAssertEqual(vm.components[1].consumedMassGrams, 45)
        XCTAssertEqual(vm.consumedMassGrams, 45)
    }
}

/// The live re-split of a weighted plate on the results screen: a label
/// scanned on a row, the pieces stepper and the portion slider all re-run
/// `weightedSplit` on the inputs `compute()` froze, so the headline stays the
/// scale total and a count entered after compute gives exactly the grams the
/// confirm card would have. The fixture is ALGORITHM.md's worked plate with
/// the granola on its label density: C = 158 g.
@MainActor
final class WeightedResplitTests: XCTestCase {

    private let rho = 55.0 / (0.5 * 236.588)
    private let perCookie = 34.0 / 3
    private let profile = NutritionPer100g(foodName: "x", calories: 480, protein: 5, carbohydrates: 70, fat: 20,
                                           fiber: 2, matchedDescription: "Chocolate Sandwich Cookies",
                                           source: .nutritionLabel, sourceDetail: "Oreo")

    private func comp(_ name: String, _ volume: Double, _ density: Double) -> FoodComponentResult {
        FoodComponentResult(
            food: FoodIdentification(name: name, normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                                     isGranular: false),
            volumeCM3: volume,
            densityEntry: DensityEntry(name: name, density_mean: density, density_min: density * 0.8,
                                       density_max: density * 1.2, variance: 0.01, algorithm: "voxel", aliases: nil))
    }

    /// Apple, Oreo (3 photo-counted, absent after — when `pinned`) and
    /// granola; rows rebuilt through the re-split exactly as compute's are.
    private func plate(pinned: Bool = true, state: WeightedAfterState = .scanned) -> ConsumedViewModel {
        let vm = ConsumedViewModel()
        let before = [comp("apple", 206.1, 0.82), comp("oreo cookies", 45, 0.90), comp("granola", 165, rho)]
        let after = state == .scanned ? [vm.canonicalKey("apple"): 98.0, vm.canonicalKey("granola"): 40.0] : [:]
        let inputs = WeightedSplitInputs(total: 158, before: before, afterVolByKey: after, fusedWeights: nil,
                                         afterState: state)
        let pin = LabelPin(perPieceGrams: perCookie, unit: "cookies", piecesEaten: 3, source: .absentAfter)
        let rows = before.indices.map { i -> ConsumedComponent in
            let key = vm.canonicalKey(before[i].food.name)
            let isOreo = i == 1
            return ConsumedComponent(
                name: before[i].food.name, foodName: before[i].food.name, canonicalKey: key,
                consumedMassGrams: 0, servedMassGrams: 0, volumeBeforeCM3: before[i].volumeCM3,
                volumeAfterCM3: after[key] ?? 0, itemFinished: isOreo, nutrition: profile, edibleFraction: 1,
                servingAnchor: isOreo ? .pieces(perPieceGrams: perCookie, unit: "cookies", served: 3, left: nil,
                                                appliedAtCompute: pinned) : nil,
                weighted: WeightedRow(computePin: isOreo && pinned ? pin : nil,
                                      labelServedGrams: isOreo && pinned ? 34 : nil, outcome: .leftoversHybrid))
        }
        vm.components = rows
        vm.weightedPlate = WeightedPlateContext(inputs: inputs, rowIDs: rows.map(\.id), skipKeys: [],
                                                afterItems: [], llmGrams: [nil, nil, nil])
        vm.resplitWeightedPlate(log: false)
        return vm
    }

    private func grams(_ vm: ConsumedViewModel) -> [Double] { vm.components.map(\.consumedMassGrams) }

    private func assertGrams(_ vm: ConsumedViewModel, _ expected: [Double], accuracy: Double = 1e-4,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(vm.components.count, expected.count, file: file, line: line)
        for (g, e) in zip(grams(vm), expected) { XCTAssertEqual(g, e, accuracy: accuracy, file: file, line: line) }
        XCTAssertEqual(vm.consumedMassGrams, 158, accuracy: 1e-9, "the headline is the scale total", file: file, line: line)
        XCTAssertEqual(grams(vm).reduce(0, +), 158, accuracy: 1e-9, file: file, line: line)
    }

    private func scan(_ household: String?, grams: Double) -> LabelScanOutcome {
        LabelScanOutcome(nutrition: profile, warnings: [], productName: "Chocolate Sandwich Cookies", barcodeProduct: nil,
                         servingSize: ServingSize(grams: grams, householdText: household))
    }

    private func ids(_ vm: ConsumedViewModel) -> (apple: UUID, oreo: UUID, granola: UUID) {
        (vm.components[0].id, vm.components[1].id, vm.components[2].id)
    }

    private let pinnedStart = [74.8952, 34, 49.1048]
    private let unpinnedStart = [74.7914, 34.1718, 49.0368]

    func testFixtureStartsAtTheComputeSplit() {
        assertGrams(plate(), pinnedStart)
        assertGrams(plate(pinned: false), unpinnedStart)
        XCTAssertEqual(plate().components[1].weighted?.outcome, .labelFixed)
        XCTAssertEqual(plate().components[1].servingAnchor?.appliedAtCompute, true)
    }

    func testHooksAreInertWithoutAWeightedPlate() {
        let vm = plate()
        vm.weightedPlate = nil
        let id = ids(vm)
        XCTAssertNil(vm.portionLockReason(for: id.apple))
        vm.setConsumedMass(100, for: id.apple)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 100)
        XCTAssertEqual(vm.components[2].consumedMassGrams, 49.1048, accuracy: 1e-4, "no re-split without a plate")
        XCTAssertEqual(vm.consumedMassGrams, 100 + 34 + vm.components[2].consumedMassGrams, accuracy: 1e-9,
                       "the legacy path: the total is the sum of the rows")
    }

    func testStepperPinsTheLabelRowAndResplitsTheRest() {
        let vm = plate()
        let id = ids(vm)
        vm.setPiecesEaten(4, for: id.oreo)
        assertGrams(vm, [68.0499, 45.3333, 44.6168])
        XCTAssertEqual(vm.components.map(\.id), [id.apple, id.oreo, id.granola], "rows stay put")
        XCTAssertTrue(vm.components[1].portionAdjusted)
        XCTAssertFalse(vm.components[0].portionAdjusted, "a re-split is the app's estimate, not the user's edit")
        XCTAssertFalse(vm.components[2].portionAdjusted)
        XCTAssertEqual(vm.components[1].weighted?.outcome, .labelFixed)

        vm.setPiecesEaten(3, for: id.oreo)
        XCTAssertEqual(grams(vm), grams(plate()), "back to the photo count: exactly the compute split")
        XCTAssertNil(vm.components[1].weighted?.userPin)
        XCTAssertFalse(vm.components[1].portionAdjusted)
    }

    func testStepperPastTheScaleTotalShrinksAndWarns() {
        let vm = plate()
        let id = ids(vm)
        vm.setPiecesEaten(15, for: id.oreo)            // 170 g > 158 g
        assertGrams(vm, [0, 158, 0], accuracy: 1e-9)
        XCTAssertEqual(vm.components[1].weighted?.outcome, .labelScaled)
        XCTAssertNotNil(vm.components[1].weighted?.splitWarning)
        XCTAssertEqual(vm.components[1].servingAnchor?.appliedAtCompute, false, "158 g are not 15 pieces")
        XCTAssertEqual(vm.components[0].weighted?.outcome, .noRemainder)
        vm.setPiecesEaten(3, for: id.oreo)
        XCTAssertNil(vm.components[1].weighted?.splitWarning)
        assertGrams(vm, pinnedStart)
    }

    func testResultsScanOfACountableServingCountsThenResplits() throws {
        let vm = plate(pinned: false)
        let id = ids(vm)
        assertGrams(vm, unpinnedStart)
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: id.oreo)
        let token = try XCTUnwrap(vm.components[1].weighted?.pendingCount)
        XCTAssertTrue(vm.labelCountPending, "Save waits for the count")
        XCTAssertNil(vm.resolutions[vm.components[1].canonicalKey]?.pieceCount)
        assertGrams(vm, unpinnedStart)

        vm.finishLabelCount(rowID: id.oreo, token: token, beforeCount: 3, afterCount: nil)
        XCTAssertFalse(vm.labelCountPending)
        XCTAssertEqual(grams(vm), grams(plate()), "the same count gives the confirm-card path's grams, bit for bit")
        XCTAssertEqual(vm.components[1].weighted?.computePin?.source, .absentAfter)
        let saved = ConsumedResultsView.makeFoodComponent(vm.components[1])
        XCTAssertEqual(saved.servingAnchor, "pieces")
        XCTAssertEqual(saved.piecesEaten, 3, accuracy: 1e-9)
    }

    func testAFailedCountLeavesTheRowFreeWithItsStepper() throws {
        let vm = plate(pinned: false)
        let id = ids(vm)
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: id.oreo)
        let token = try XCTUnwrap(vm.components[1].weighted?.pendingCount)
        vm.finishLabelCount(rowID: id.oreo, token: token, beforeCount: nil, afterCount: nil)
        XCTAssertFalse(vm.labelCountPending)
        assertGrams(vm, unpinnedStart)
        guard case .pieces? = vm.components[1].servingAnchor else { return XCTFail("the stepper stays offered") }
    }

    func testLateCountIsIgnoredAfterTheStepperMoves() throws {
        let vm = plate(pinned: false)
        let id = ids(vm)
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: id.oreo)
        let token = try XCTUnwrap(vm.components[1].weighted?.pendingCount)
        vm.setPiecesEaten(2, for: id.oreo)
        XCTAssertFalse(vm.labelCountPending)
        vm.finishLabelCount(rowID: id.oreo, token: token, beforeCount: 3, afterCount: nil)
        assertGrams(vm, [81.7404, 22.6667, 53.5929])
    }

    func testRescanWithADifferentServingDropsTheStaleCountAndUnit() {
        let vm = plate()
        let id = ids(vm)
        vm.setPiecesEaten(4, for: id.oreo)
        vm.applyNutritionOverride(scan("2 slices (60g)", grams: 60), to: id.oreo)
        XCTAssertNil(vm.components[1].weighted?.computePin)
        XCTAssertNil(vm.components[1].weighted?.userPin, "4 cookies are not 4 slices")
        XCTAssertNotNil(vm.components[1].weighted?.pendingCount)
        assertGrams(vm, unpinnedStart)
    }

    func testRestatingOrGramsOnlyRescanKeepsThePin() {
        let vm = plate()
        let id = ids(vm)
        vm.setPiecesEaten(4, for: id.oreo)
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: id.oreo)
        XCTAssertNil(vm.components[1].weighted?.pendingCount)
        assertGrams(vm, [68.0499, 45.3333, 44.6168])
        vm.applyNutritionOverride(scan(nil, grams: 40), to: id.oreo)
        assertGrams(vm, [68.0499, 45.3333, 44.6168])
        XCTAssertEqual(vm.components[1].nutrition.source, .nutritionLabel, "the profile still moved to the scan")
    }

    func testNonCountableScanReturnsTheRowToTheFreePool() {
        let vm = plate()
        let id = ids(vm)
        vm.applyNutritionOverride(scan("1 cup (245g)", grams: 245), to: id.oreo)
        XCTAssertNil(vm.components[1].weighted?.labelPin)
        guard case .density(_, _, false)? = vm.components[1].servingAnchor else {
            return XCTFail("a volume serving offers its density, not applied")
        }
        assertGrams(vm, unpinnedStart)
    }

    func testDeclaredFinishedPlateServesWhatWasEaten() {
        let vm = plate(state: .declaredFinished)
        vm.setPiecesEaten(2, for: ids(vm).oreo)
        XCTAssertEqual(vm.components.map(\.servedMassGrams), grams(vm), "no phantom leftovers on a finished plate")
        XCTAssertEqual(vm.leftoverMacros.calories, 0, accuracy: 1e-9)
    }

    func testResplitParityAndMismatch() {
        let vm = plate()
        let before = grams(vm)
        vm.resplitWeightedPlate()
        XCTAssertEqual(grams(vm), before, "re-splitting unchanged rows changes nothing")
        let plateContext = vm.weightedPlate!
        vm.weightedPlate = WeightedPlateContext(inputs: plateContext.inputs, rowIDs: [UUID(), UUID(), UUID()],
                                                skipKeys: [], afterItems: [], llmGrams: [])
        vm.setPiecesEaten(5, for: ids(vm).oreo)
        XCTAssertEqual(grams(vm), before, "rows that no longer match the plate are left alone")
    }

    func testSliderPinsTheRowAndKeepsTheScaleTotal() {
        let vm = plate()
        let id = ids(vm)
        vm.setConsumedMass(100, for: id.apple)
        assertGrams(vm, [100, 34, 24], accuracy: 1e-9)
        XCTAssertTrue(vm.components[0].portionAdjusted)
        vm.setConsumedMass(500, for: id.apple)
        assertGrams(vm, [124, 34, 0], accuracy: 1e-9)
        XCTAssertNil(vm.components[1].weighted?.splitWarning, "clamped, so the label still fits")
    }

    func testSliderResetUnpinsAndResplits() {
        let vm = plate()
        let id = ids(vm)
        vm.setConsumedMass(100, for: id.apple)
        vm.setConsumedMass(vm.components[0].estimatedConsumedMassGrams, for: id.apple)
        XCTAssertEqual(grams(vm), grams(plate()))
        XCTAssertNil(vm.components[0].weighted?.userPin)
    }

    func testSliderOnTheLabelRowHoldsItsGrams() {
        let vm = plate()
        let id = ids(vm)
        vm.setConsumedMass(40, for: id.oreo)
        assertGrams(vm, [71.2712, 40, 46.7288])
        XCTAssertEqual(vm.components[1].weighted?.outcome, .userSet)
        XCTAssertEqual(vm.components[1].servingAnchor?.appliedAtCompute, false)
        vm.setConsumedMass(vm.components[1].estimatedConsumedMassGrams, for: id.oreo)
        assertGrams(vm, pinnedStart)
    }

    func testSliderLocksWhenNoOtherFoodCanAbsorbTheChange() {
        let vm = plate()
        let id = ids(vm)
        XCTAssertNil(vm.portionLockReason(for: id.apple))
        vm.setConsumedMass(100, for: id.apple)
        XCTAssertNotNil(vm.portionLockReason(for: id.granola), "the last free food is set by the scale")
        XCTAssertNil(vm.portionLockReason(for: id.oreo), "granola can absorb an Oreo change")
        XCTAssertNil(vm.portionLockReason(for: id.apple), "a row the user set can always be reset")
        let locked = grams(vm)
        vm.setConsumedMass(10, for: id.granola)
        XCTAssertEqual(grams(vm), locked, "a locked row does not move")

        let single = ConsumedViewModel()
        let only = ConsumedComponent(name: "apple", foodName: "apple", canonicalKey: "apple", consumedMassGrams: 158,
                                     servedMassGrams: 169, volumeBeforeCM3: 206.1, volumeAfterCM3: 0, itemFinished: true,
                                     nutrition: profile, edibleFraction: 1,
                                     weighted: WeightedRow(computePin: nil, labelServedGrams: nil, outcome: .volumeProportional))
        single.components = [only]
        single.weightedPlate = WeightedPlateContext(
            inputs: WeightedSplitInputs(total: 158, before: [comp("apple", 206.1, 0.82)], afterVolByKey: [:],
                                        fusedWeights: nil, afterState: .declaredFinished),
            rowIDs: [only.id], skipKeys: [], afterItems: [], llmGrams: [nil])
        XCTAssertNotNil(single.portionLockReason(for: only.id))
    }

    func testACountLandingUnderASliderPinKeepsTheUsersGrams() throws {
        let vm = plate(pinned: false)
        let id = ids(vm)
        vm.applyNutritionOverride(scan("3 COOKIES (34g)", grams: 34), to: id.oreo)
        let token = try XCTUnwrap(vm.components[1].weighted?.pendingCount)
        vm.setConsumedMass(40, for: id.oreo)
        vm.finishLabelCount(rowID: id.oreo, token: token, beforeCount: 3, afterCount: nil)
        XCTAssertEqual(vm.components[1].consumedMassGrams, 40, accuracy: 1e-9)
        vm.setConsumedMass(vm.components[1].estimatedConsumedMassGrams, for: id.oreo)
        XCTAssertEqual(vm.components[1].consumedMassGrams, 34, accuracy: 1e-9, "Reset reveals the count")
    }

    func testResetClearsTheWeightedPlate() {
        let vm = plate()
        vm.reset()
        XCTAssertNil(vm.weightedPlate)
        XCTAssertFalse(vm.labelCountPending)
    }

    // MARK: - Review regressions

    /// A two-row plate: the Oreo held by its photo count, and chips whose
    /// countable serving ("15 chips (28g)") the photo count missed, so they
    /// are free and show only the stepper. C = 100, no after leftovers.
    private func oreoAndChips() -> ConsumedViewModel {
        let vm = ConsumedViewModel()
        let before = [comp("oreo cookies", 45, 0.90), comp("zz-test-chips", 100, 0.5)]
        let inputs = WeightedSplitInputs(total: 100, before: before, afterVolByKey: [:], fusedWeights: nil,
                                         afterState: .scanned)
        let pin = LabelPin(perPieceGrams: perCookie, unit: "cookies", piecesEaten: 3, source: .absentAfter)
        let rows = [
            ConsumedComponent(name: "oreo cookies", foodName: "oreo cookies", canonicalKey: vm.canonicalKey("oreo cookies"),
                              consumedMassGrams: 0, servedMassGrams: 0, volumeBeforeCM3: 45, volumeAfterCM3: 0,
                              itemFinished: true, nutrition: profile, edibleFraction: 1,
                              servingAnchor: .pieces(perPieceGrams: perCookie, unit: "cookies", served: 3, left: nil,
                                                     appliedAtCompute: true),
                              weighted: WeightedRow(computePin: pin, labelServedGrams: 34, outcome: .labelFixed)),
            ConsumedComponent(name: "chips", foodName: "zz-test-chips", canonicalKey: vm.canonicalKey("zz-test-chips"),
                              consumedMassGrams: 0, servedMassGrams: 0, volumeBeforeCM3: 100, volumeAfterCM3: 0,
                              itemFinished: true, nutrition: profile, edibleFraction: 1,
                              servingAnchor: .pieces(perPieceGrams: 28.0 / 15, unit: "chips", served: 35.5, left: nil,
                                                     appliedAtCompute: false),
                              weighted: WeightedRow(computePin: nil, labelServedGrams: nil, outcome: .volumeProportional)),
        ]
        vm.components = rows
        vm.weightedPlate = WeightedPlateContext(inputs: inputs, rowIDs: rows.map(\.id), skipKeys: [], afterItems: [],
                                                llmGrams: [nil, nil])
        vm.resplitWeightedPlate(log: false)
        return vm
    }

    func testAClampedSliderNeverTipsAFittingPlateOverTheTotal() {
        // 2 cookies = 22.666666666666668 g; the apple's cap is 158 − that,
        // and 158 − cap is a few ulps below the label grams.
        let vm = plate()
        let id = ids(vm)
        vm.setPiecesEaten(2, for: id.oreo)
        vm.setConsumedMass(500, for: id.apple)
        XCTAssertEqual(vm.components[1].weighted?.outcome, .labelFixed)
        XCTAssertNil(vm.components[1].weighted?.splitWarning)
        XCTAssertNotEqual(vm.components[2].weighted?.outcome, .noRemainder)
        XCTAssertEqual(vm.components[1].servingAnchor?.appliedAtCompute, true)
        XCTAssertEqual(grams(vm).reduce(0, +), 158, accuracy: 1e-9)
        XCTAssertTrue(grams(vm).allSatisfy { $0 >= 0 })

        // Hand-set grams that fill the total exactly (up to rounding) are
        // not "more than the scale measured".
        let total = 722.2 - 277.2
        let three = [comp("zz-test-a", 100, 0.9), comp("zz-test-b", 100, 0.9), comp("zz-test-c", 100, 0.9)]
        let r = vm.weightedSplit(
            WeightedSplitInputs(total: total, before: three, afterVolByKey: [:], fusedWeights: nil, afterState: .scanned),
            rows: [WeightedRowInput(pin: .user(grams: 103.1)), WeightedRowInput(pin: .user(grams: total - 103.1)),
                   WeightedRowInput()])
        XCTAssertEqual(r.warnings, [nil, nil, nil])
        XCTAssertNotEqual(r.rowBranch[2], .noRemainder)
        XCTAssertGreaterThanOrEqual(r.consumed[2], 0)
    }

    func testResetLandsOnTheEstimateShownAfterAnotherRowMoves() {
        let vm = plate()
        let id = ids(vm)
        vm.setConsumedMass(100, for: id.apple)
        vm.setPiecesEaten(4, for: id.oreo)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 100)
        XCTAssertEqual(vm.components[0].estimatedConsumedMassGrams, 68.0499, accuracy: 1e-4,
                       "the apple's Reset target is its share with the Oreo at 4")
        vm.setConsumedMass(75, for: id.apple)
        XCTAssertEqual(vm.components[0].consumedMassGrams, 75, accuracy: 1e-9, "a typed 75 g is kept")
        vm.setConsumedMass(vm.components[0].estimatedConsumedMassGrams, for: id.apple)
        assertGrams(vm, [68.0499, 45.3333, 44.6168])
        XCTAssertNil(vm.components[0].weighted?.userPin)
    }

    func testARescanUnderASliderPinKeepsTheCount() {
        for household in [nil, "3 COOKIES (34g)"] as [String?] {
            let vm = plate()
            let id = ids(vm)
            vm.setConsumedMass(40, for: id.oreo)
            vm.applyNutritionOverride(scan(household, grams: household == nil ? 40 : 34), to: id.oreo)
            XCTAssertNil(vm.components[1].weighted?.pendingCount, "\(String(describing: household)): no new count")
            XCTAssertNotNil(vm.components[1].weighted?.computePin)
            XCTAssertEqual(vm.components[1].servedMassGrams, 34, accuracy: 1e-9)
            guard case .pieces? = vm.components[1].servingAnchor else { return XCTFail("the stepper stays") }
            vm.setConsumedMass(vm.components[1].estimatedConsumedMassGrams, for: id.oreo)
            assertGrams(vm, pinnedStart)
        }
    }

    func testAStepperPinCanAlwaysBeSteppedBack() {
        // Count failed: stepping +½ then back hands the row back to its share.
        let free = plate(pinned: false)
        let oreo = ids(free).oreo
        free.setPiecesEaten(3.5, for: oreo)
        XCTAssertNotNil(free.components[1].weighted?.userPin)
        free.setPiecesEaten(3, for: oreo)
        XCTAssertNil(free.components[1].weighted?.userPin)
        assertGrams(free, unpinnedStart)

        // No other free food: the chips' slider starts locked, the stepper
        // pins them (both rows are then label rows, scaled to C), and both
        // the stepper and the now-unlocked slider can undo it.
        let vm = oreoAndChips()
        let chips = vm.components[1].id
        XCTAssertEqual(grams(vm), [34, 66])
        XCTAssertNotNil(vm.portionLockReason(for: chips))
        vm.setPiecesEaten(36, for: chips)
        XCTAssertEqual(vm.components[1].weighted?.outcome, .labelScaled)
        XCTAssertNil(vm.portionLockReason(for: chips), "a row the user set can always be reset")
        vm.setPiecesEaten(35.5, for: chips)
        XCTAssertNil(vm.components[1].weighted?.userPin)
        XCTAssertEqual(grams(vm), [34, 66])
        vm.setPiecesEaten(36, for: chips)
        vm.setConsumedMass(vm.components[1].estimatedConsumedMassGrams, for: chips)
        XCTAssertEqual(grams(vm), [34, 66])

        // A volume-fraction count (1.667 cookies, shown as 1½): stepping to 2
        // and back to the 1½ it showed returns to the photo count.
        let fraction = plate()
        let id = ids(fraction)
        var row = fraction.components[1].weighted!
        row.computePin = LabelPin(perPieceGrams: perCookie, unit: "cookies", piecesEaten: 5.0 / 3, source: .volumeFraction)
        fraction.components[1] = fraction.components[1].withWeighted(row)
        fraction.resplitWeightedPlate(log: false)
        let start = grams(fraction)
        fraction.setPiecesEaten(2, for: id.oreo)
        fraction.setPiecesEaten(1.5, for: id.oreo)
        XCTAssertNil(fraction.components[1].weighted?.userPin)
        XCTAssertEqual(grams(fraction), start)
    }

    func testASliderClampedOntoTheEstimateLeavesNoHiddenPin() {
        let vm = plate()
        let id = ids(vm)
        vm.setPiecesEaten(15, for: id.oreo)            // over the total: apple and granola at 0
        vm.setConsumedMass(13, for: id.apple)          // clamps to 0 — the estimate
        XCTAssertNil(vm.components[0].weighted?.userPin)
        XCTAssertNil(vm.portionLockReason(for: id.granola))
        vm.setPiecesEaten(3, for: id.oreo)
        assertGrams(vm, pinnedStart)
    }

    func testCaptionsAndLockTextSayOnlyWhatIsTrue() {
        let counted = WeightedRow(computePin: nil, labelServedGrams: 34, outcome: .leftoversHybrid)
        XCTAssertEqual(ConsumedFoodRow.weightedPiecesCaption(row: counted, unit: "cookies", served: 3, left: nil,
                                                             itemFinished: false, perPiece: perCookie),
                       "Counted 3 cookies on the plate from the photo; what was left couldn't be measured — set how many you ate")
        let stepped = LabelPin(perPieceGrams: perCookie, unit: "cookies", piecesEaten: 5, source: .stepper)
        let scaled = WeightedRow(computePin: nil, userPin: .pieces(stepped), labelServedGrams: nil, outcome: .labelScaled)
        XCTAssertEqual(ConsumedFoodRow.weightedPiecesCaption(row: scaled, unit: "cookies", served: 3, left: nil,
                                                             itemFinished: true, perPiece: perCookie),
                       "Pieces set by you — scaled to match the scale total")

        let single = ConsumedViewModel()
        let only = ConsumedComponent(name: "apple", foodName: "apple", canonicalKey: "apple", consumedMassGrams: 158,
                                     servedMassGrams: 169, volumeBeforeCM3: 206.1, volumeAfterCM3: 0, itemFinished: true,
                                     nutrition: profile, edibleFraction: 1,
                                     weighted: WeightedRow(computePin: nil, labelServedGrams: nil, outcome: .volumeProportional))
        single.components = [only]
        single.weightedPlate = WeightedPlateContext(
            inputs: WeightedSplitInputs(total: 158, before: [comp("apple", 206.1, 0.82)], afterVolByKey: [:],
                                        fusedWeights: nil, afterState: .declaredFinished),
            rowIDs: [only.id], skipKeys: [], afterItems: [], llmGrams: [nil])
        XCTAssertEqual(single.portionLockReason(for: only.id), "Set by the scale total")
        let vm = plate()
        vm.setConsumedMass(100, for: ids(vm).apple)
        XCTAssertEqual(vm.portionLockReason(for: ids(vm).granola),
                       "Set by the scale total — change another food or the pieces stepper")
    }

    func testWeightedRescanTable() {
        let cookies = ServingAnchor.pieces(perPieceGrams: perCookie, unit: "cookies", served: 3, left: nil,
                                           appliedAtCompute: true)
        let restated = ServingAnchor.pieces(perPieceGrams: perCookie, unit: "COOKIES", served: 3, left: nil,
                                            appliedAtCompute: false)
        let slices = ServingAnchor.pieces(perPieceGrams: 30, unit: "slices", served: 2, left: nil, appliedAtCompute: false)
        let density = ServingAnchor.density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: false)
        typealias R = ConsumedViewModel
        XCTAssertEqual(R.weightedRescan(existing: cookies, candidate: restated, hasLabelPin: true, isSkipKey: false), .keep)
        XCTAssertEqual(R.weightedRescan(existing: cookies, candidate: nil, hasLabelPin: true, isSkipKey: false), .keep)
        XCTAssertEqual(R.weightedRescan(existing: cookies, candidate: slices, hasLabelPin: true, isSkipKey: false),
                       .count(slices))
        XCTAssertEqual(R.weightedRescan(existing: cookies, candidate: density, hasLabelPin: true, isSkipKey: false),
                       .free(density))
        XCTAssertEqual(R.weightedRescan(existing: restated, candidate: restated, hasLabelPin: false, isSkipKey: false),
                       .count(restated), "a row the count missed is counted again")
        XCTAssertEqual(R.weightedRescan(existing: nil, candidate: slices, hasLabelPin: false, isSkipKey: true),
                       .free(slices), "a duplicated key is never counted")
        XCTAssertEqual(R.weightedRescan(existing: nil, candidate: nil, hasLabelPin: false, isSkipKey: false), .free(nil))
        let applied = ServingAnchor.density(gPerCM3: 0.46, servingText: "1/2 cup = 55 g", appliedAtCompute: true)
        XCTAssertEqual(R.weightedRescan(existing: applied, candidate: nil, hasLabelPin: false, isSkipKey: false),
                       .free(applied), "an applied density survives a scan with nothing anchorable")
    }
}

/// The results row's pure stepper helpers and the History mapping — both
/// nonisolated statics on main-actor View types, so no actor hop is needed.
final class ConsumedResultsHelperTests: XCTestCase {

    private let label = NutritionPer100g(foodName: "x", calories: 480, protein: 5, carbohydrates: 70, fat: 20, fiber: 2,
                                         matchedDescription: "Chocolate Sandwich Cookies", source: .nutritionLabel, sourceDetail: "Oreo")

    func testWeightedPiecesCaptionBranches() {
        let pin = LabelPin(perPieceGrams: 34.0 / 3, unit: "cookies", piecesEaten: 3, source: .absentAfter)
        func caption(_ row: WeightedRow, left: Double? = nil, finished: Bool = true) -> String {
            ConsumedFoodRow.weightedPiecesCaption(row: row, unit: "cookies", served: 3, left: left,
                                                  itemFinished: finished, perPiece: 34.0 / 3)
        }
        XCTAssertEqual(caption(WeightedRow(computePin: pin, labelServedGrams: 34, outcome: .labelFixed)),
                       "Counted 3 cookies on the plate from the photo, none left")
        XCTAssertEqual(caption(WeightedRow(computePin: pin, labelServedGrams: 34, outcome: .labelScaled)),
                       "Counted 3 cookies on the plate from the photo, none left — scaled to match the scale total")
        let fraction = LabelPin(perPieceGrams: 34.0 / 3, unit: "cookies", piecesEaten: 1.8, source: .volumeFraction)
        XCTAssertEqual(caption(WeightedRow(computePin: fraction, labelServedGrams: 34, outcome: .labelFixed),
                               finished: false),
                       "Counted 3 cookies on the plate from the photo; leftovers estimated from the scan volume")
        XCTAssertEqual(caption(WeightedRow(computePin: nil, labelServedGrams: nil, outcome: .leftoversHybrid)),
                       "Pieces not counted — set how many you ate")
        let stepped = LabelPin(perPieceGrams: 34.0 / 3, unit: "cookies", piecesEaten: 2, source: .stepper)
        XCTAssertEqual(caption(WeightedRow(computePin: pin, userPin: .pieces(stepped), labelServedGrams: 34,
                                           outcome: .labelFixed)),
                       "Pieces set by you — the other foods share the rest of the scale total")
        XCTAssertEqual(caption(WeightedRow(computePin: pin, userPin: .grams(40), labelServedGrams: 34,
                                           outcome: .userSet)),
                       "Grams set by you — the other foods share the rest of the scale total")
        XCTAssertEqual(caption(WeightedRow(computePin: nil, labelServedGrams: nil, outcome: .leftoversHybrid,
                                           pendingCount: UUID())),
                       "Counting pieces in your photos…")
    }

    func testWeightedBadgesAndWarningsFollowTheSplitOutcome() {
        XCTAssertEqual(ConsumedFoodRow.weightedBadgeText(outcome: .labelScaled, equation: "3 cookies = 34 g",
                                                         consumedGrams: 37.78),
                       "Label count scaled to the scale total: 3 cookies = 34 g → 37.8 g")
        XCTAssertEqual(ConsumedFoodRow.weightedBadgeText(outcome: .noRemainder, equation: "", consumedGrams: 0),
                       "The counted label foods used the whole scale total")
        for outcome in [SplitBranch.labelFixed, .leftoversHybrid, .fusedProportional, .volumeProportional,
                        .equalSplit, .userSet] {
            XCTAssertNil(ConsumedFoodRow.weightedBadgeText(outcome: outcome, equation: "x", consumedGrams: 1))
        }
        var row = WeightedRow(computePin: nil, labelServedGrams: nil, outcome: .labelScaled,
                              labelWarning: "looks off", splitWarning: "over")
        XCTAssertEqual(ConsumedFoodRow.weightedWarnings(row), ["looks off", "over"])
        row.userPin = .grams(10)
        XCTAssertEqual(ConsumedFoodRow.weightedWarnings(row), ["over"], "a hand-set row no longer needs the count warning")
        XCTAssertEqual(ConsumedFoodRow.weightedWarnings(nil), [])
    }

    func testWeightedRowsPersistPiecesOnlyWhenTheGramsAreTheLabelPieces() {
        func comp(applied: Bool, outcome: SplitBranch, grams: Double) -> ConsumedComponent {
            ConsumedComponent(name: "Oreo", foodName: "oreo cookies", canonicalKey: "oreo cookies",
                              consumedMassGrams: grams, servedMassGrams: 34, volumeBeforeCM3: 45, volumeAfterCM3: 0,
                              itemFinished: true, nutrition: label, edibleFraction: 1,
                              servingAnchor: .pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 3, left: nil,
                                                     appliedAtCompute: applied),
                              weighted: WeightedRow(computePin: nil, labelServedGrams: 34, outcome: outcome))
        }
        let fixed = ConsumedResultsView.makeFoodComponent(comp(applied: true, outcome: .labelFixed, grams: 34))
        XCTAssertEqual(fixed.servingAnchor, "pieces")
        XCTAssertEqual(fixed.piecesEaten, 3, accuracy: 1e-9)
        let scaled = ConsumedResultsView.makeFoodComponent(comp(applied: false, outcome: .labelScaled, grams: 37.78))
        XCTAssertEqual(scaled.servingAnchor, "", "rescaled grams are not the label's pieces")
        XCTAssertEqual(scaled.densityGPerCM3, 34.0 / 45, accuracy: 1e-9, "served ÷ volume, not the prior")
    }

    func testSnappedPiecesRoundsToHalvesAndGuards() {
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: 34, perPiece: 34.0 / 3), 3)
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: 40, perPiece: 34.0 / 3), 3.5)
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: 2, perPiece: 10), 0)
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: 3, perPiece: 10), 0.5)
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: 34, perPiece: 0), 0)
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: .nan, perPiece: 10), 0)
        XCTAssertEqual(ConsumedFoodRow.snappedPieces(grams: -5, perPiece: 10), 0)
    }

    func testStepperUpperBoundIsTheLargestOfThreeCeilingsRoundedUpToAHalf() {
        let top = PortionScale.stops.last!
        XCTAssertEqual(ConsumedFoodRow.stepperUpperBound(served: 40, current: 3, estimateGrams: 45, perPiece: 10), 80, "twice served")
        XCTAssertEqual(ConsumedFoodRow.stepperUpperBound(served: 1, current: 60, estimateGrams: 45, perPiece: 10), 62, "two past the current value")
        XCTAssertEqual(ConsumedFoodRow.stepperUpperBound(served: 1, current: 1, estimateGrams: 120, perPiece: 10), top * 120 / 10,
                       "the slider's own ceiling, so the stepper can reach whatever the slider can")
        XCTAssertEqual(ConsumedFoodRow.stepperUpperBound(served: 1, current: 1, estimateGrams: 0, perPiece: 10), top * 50 / 10,
                       "the slider bases itself on 50 g when the estimate is 0")
        XCTAssertEqual(ConsumedFoodRow.stepperUpperBound(served: 1, current: 1, estimateGrams: 0, perPiece: 34.0 / 3), 44.5,
                       "500 g ÷ 11.33 g = 44.1 pieces, rounded up to a half")
        XCTAssertEqual(ConsumedFoodRow.stepperUpperBound(served: 4, current: 3, estimateGrams: 45, perPiece: 0), 3)
    }

    func testPiecesCaptionBranches() {
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "cookies", served: 6, left: 2, applied: true, itemFinished: false, perPiece: 11.3),
                       "Counted 6 cookies on the plate from the photo, 2 left")
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "cookies", served: 6, left: 0, applied: true, itemFinished: false, perPiece: 11.3),
                       "Counted 6 cookies on the plate from the photo, none left")
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "cookies", served: 6, left: nil, applied: true, itemFinished: true, perPiece: 11.3),
                       "Counted 6 cookies on the plate from the photo, none left")
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "cookies", served: 6, left: nil, applied: true, itemFinished: false, perPiece: 11.3),
                       "Counted 6 cookies on the plate from the photo, leftovers not counted")
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "bagel", served: 1, left: 0, applied: true, itemFinished: false, perPiece: 95),
                       "Counted 1 bagel on the plate from the photo, none left")
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "cookies", served: 2.5, left: 0.5, applied: true, itemFinished: false, perPiece: 11.3),
                       "Counted 2½ cookies on the plate from the photo, ½ left")
        XCTAssertEqual(ConsumedFoodRow.piecesCaption(unit: "cookies", served: 6, left: 2, applied: false, itemFinished: false, perPiece: 11.3),
                       "Label serving scanned after the plate was measured — each step moves the grams by 11.3 g",
                       "a serving learned after compute claims no count")
    }

    func testMakeFoodComponentMapsTheMassDiagnosticsAndKeepsAlgorithmUsed() {
        var d = MassDiagnostics()
        d.method = "topside"
        d.volumeDebug = "topside · mask · base 0.123 · pbase 0.132(+9mm plate) slab 95 pvol 138"
        d.volumeCM3PhotoOnly = 138
        d.densityPrior = 0.465
        d.densitySource = "serving"
        let make = { (served: Double, anchor: ServingAnchor?) -> FoodComponent in
            ConsumedResultsView.makeFoodComponent(ConsumedComponent(
                name: "Granola", foodName: "granola", canonicalKey: "granola", consumedMassGrams: 20,
                servedMassGrams: served, volumeBeforeCM3: 60, volumeAfterCM3: 15, itemFinished: false,
                nutrition: self.label, edibleFraction: 1, servingAnchor: anchor, diagnostics: d))
        }

        // Served = volume × prior, formed from the same operands compute() uses.
        let fromVolume = make(60 * 0.465, nil)
        XCTAssertEqual(fromVolume.volumeMethod, "topside")
        XCTAssertEqual(fromVolume.volumeDebug, d.volumeDebug, "the estimator line is persisted, not dropped")
        XCTAssertEqual(fromVolume.volumeCM3PhotoOnly, 138)
        XCTAssertEqual(fromVolume.densityPriorGPerCM3, 0.465)
        XCTAssertEqual(fromVolume.densitySource, "serving")
        XCTAssertTrue(fromVolume.servedFromVolume)
        XCTAssertEqual(fromVolume.densityGPerCM3, 0.465, accuracy: 1e-12, "served ÷ volume IS the prior here")
        XCTAssertEqual(fromVolume.algorithmUsed, "voxel", "the single-meal density routing tag is never overloaded")
        XCTAssertEqual(fromVolume.piecesEaten, 0)

        // A fused or scale-pinned served mass makes served ÷ volume a ratio.
        let fused = make(35.49, nil)
        XCTAssertFalse(fused.servedFromVolume)
        XCTAssertEqual(fused.densityPriorGPerCM3, 0.465, "the prior is still recorded beside the ratio")
        XCTAssertEqual(fused.densityGPerCM3, 35.49 / 60, accuracy: 1e-12)

        // Counted pieces set served from the label, not the volume.
        let pieces = make(45.33, .pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 4, left: 1, appliedAtCompute: true))
        XCTAssertFalse(pieces.servedFromVolume)
        XCTAssertEqual(pieces.volumeMethod, "topside")

        // A component without diagnostics persists zeros, which History hides.
        let plain = ConsumedResultsView.makeFoodComponent(ConsumedComponent(
            name: "a", foodName: "a", canonicalKey: "a", consumedMassGrams: 1, servedMassGrams: 1,
            volumeBeforeCM3: 1, volumeAfterCM3: 0, itemFinished: false, nutrition: label, edibleFraction: 1))
        XCTAssertEqual(plain.densityPriorGPerCM3, 0)
        XCTAssertEqual(plain.volumeMethod, "")
        XCTAssertEqual(plain.densitySource, "")
        XCTAssertEqual(plain.volumeCM3PhotoOnly, 0)
        XCTAssertFalse(plain.servedFromVolume, "1 g ≠ 1 cm³ × 0 prior")

        // The meal-level ΔV denominator: before − after per component, never negative.
        let grew = ConsumedComponent(name: "b", foodName: "b", canonicalKey: "b", consumedMassGrams: 1, servedMassGrams: 1,
                                     volumeBeforeCM3: 10, volumeAfterCM3: 30, itemFinished: false, nutrition: label, edibleFraction: 1)
        let ate = ConsumedComponent(name: "c", foodName: "c", canonicalKey: "c", consumedMassGrams: 1, servedMassGrams: 1,
                                    volumeBeforeCM3: 60, volumeAfterCM3: 15, itemFinished: false, nutrition: label, edibleFraction: 1)
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: [grew, ate]), 45, accuracy: 1e-12)
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: []), 0)

        // Two before-items of one food (two fried eggs) each carry the key's
        // WHOLE after-scan sum, so ΔV is netted once per key, never per copy.
        func egg(before: Double, after: Double) -> ConsumedComponent {
            ConsumedComponent(name: "fried egg", foodName: "fried egg", canonicalKey: "egg", consumedMassGrams: 1,
                              servedMassGrams: 1, volumeBeforeCM3: before, volumeAfterCM3: after, itemFinished: false,
                              nutrition: label, edibleFraction: 1)
        }
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: [egg(before: 100, after: 80), egg(before: 100, after: 80)]), 120,
                       accuracy: 1e-12, "200 cm³ served, 80 left: 120 eaten — not 2 × (100 − 80) = 40")
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: [egg(before: 100, after: 80), egg(before: 100, after: 80), ate]), 165,
                       accuracy: 1e-12, "other keys still add their own ΔV")
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: [egg(before: 100, after: 150), egg(before: 100, after: 150)]), 50,
                       accuracy: 1e-12, "more left than one copy served: the key nets to 50, never clamps per copy to 0")
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: [egg(before: 100, after: 250), egg(before: 100, after: 250)]), 0,
                       "a key that grew contributes nothing")
        XCTAssertEqual(ConsumedViewModel.volumeEatenCM3(of: [egg(before: 100, after: 80), egg(before: 100, after: 60)]), 120,
                       accuracy: 1e-12, "a hand-built mismatch keeps the larger leftover, so ΔV can only shrink")
    }

    func testMakeFoodComponentPersistsOnlyAnchorsAppliedAtCompute() {
        var diagnostics = MassDiagnostics()
        diagnostics.densityPrior = 0.55
        let pieces = ServingAnchor.pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 4, left: 1, appliedAtCompute: true)
        let applied = ConsumedComponent(name: "Oreo", foodName: "cookies", canonicalKey: "cookies", consumedMassGrams: 34,
                                        servedMassGrams: 45.33, volumeBeforeCM3: 60, volumeAfterCM3: 15, itemFinished: false,
                                        nutrition: label, edibleFraction: 1, servingAnchor: pieces, diagnostics: diagnostics)

        let row = ConsumedResultsView.makeFoodComponent(applied)
        XCTAssertEqual(row.name, "Oreo")
        XCTAssertEqual(row.resolvedMassGrams, 34)
        XCTAssertEqual(row.volumeCM3, 60)
        XCTAssertEqual(row.servingAnchor, "pieces")
        XCTAssertEqual(row.pieceUnit, "cookies")
        XCTAssertEqual(row.perPieceGrams, 34.0 / 3)
        XCTAssertEqual(row.piecesEaten, 3, accuracy: 1e-9)
        XCTAssertEqual(row.densityGPerCM3, 0.55, "label-set grams ÷ volume is no density: the prior is stored")
        XCTAssertEqual(row.nutritionSource, "nutritionLabel")
        XCTAssertEqual(row.sourceDetail, "Oreo")
        XCTAssertEqual(row.algorithmUsed, "voxel")
        XCTAssertFalse(row.portionAdjusted)

        // The same serving learned only after compute never set these grams.
        let post = ConsumedResultsView.makeFoodComponent(applied.withServingAnchor(
            .pieces(perPieceGrams: 34.0 / 3, unit: "cookies", served: 3, left: nil, appliedAtCompute: false)))
        XCTAssertEqual(post.servingAnchor, "")
        XCTAssertEqual(post.pieceUnit, "")
        XCTAssertEqual(post.perPieceGrams, 0)
        XCTAssertEqual(post.piecesEaten, 0)
        XCTAssertEqual(post.densityGPerCM3, 45.33 / 60, accuracy: 1e-9, "the real served ÷ volume ratio")

        let density = ConsumedResultsView.makeFoodComponent(applied.withServingAnchor(
            .density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: true)))
        XCTAssertEqual(density.servingAnchor, "density")
        XCTAssertEqual(density.perPieceGrams, 0)
        XCTAssertEqual(density.densityGPerCM3, 45.33 / 60, accuracy: 1e-9, "served used that density, so the ratio is it")
        XCTAssertEqual(ConsumedResultsView.makeFoodComponent(applied.withServingAnchor(
            .density(gPerCM3: 1.04, servingText: "1 cup = 245 g", appliedAtCompute: false))).servingAnchor, "")

        let none = ConsumedResultsView.makeFoodComponent(applied.withServingAnchor(nil))
        XCTAssertEqual(none.servingAnchor, "")
        XCTAssertEqual(none.densityGPerCM3, 45.33 / 60, accuracy: 1e-9)

        // A countable serving parsed with 0 g: History's pieces line requires
        // grams per piece > 0, so the row is classified exactly as History
        // reads it — no anchor, the served ÷ volume ratio — instead of the
        // prior filed under a label History would print as a ratio.
        let weightless = ConsumedResultsView.makeFoodComponent(applied.withServingAnchor(
            .pieces(perPieceGrams: 0, unit: "cookies", served: 4, left: 1, appliedAtCompute: true)))
        XCTAssertEqual(weightless.servingAnchor, "")
        XCTAssertEqual(weightless.pieceUnit, "")
        XCTAssertEqual(weightless.perPieceGrams, 0)
        XCTAssertEqual(weightless.piecesEaten, 0)
        XCTAssertEqual(weightless.densityGPerCM3, 45.33 / 60, accuracy: 1e-9, "the real ratio, not the 0.55 prior")
        XCTAssertFalse(weightless.servedFromVolume)
        let noVolume = ConsumedComponent(name: "x", foodName: "x", canonicalKey: "x", consumedMassGrams: 10, servedMassGrams: 10,
                                         volumeBeforeCM3: 0, volumeAfterCM3: 0, itemFinished: true, nutrition: label, edibleFraction: 1)
        XCTAssertEqual(ConsumedResultsView.makeFoodComponent(noVolume).densityGPerCM3, 1.0, "no volume → the legacy 1.0 placeholder")
    }
}
