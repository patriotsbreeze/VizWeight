import XCTest
@testable import VizNutrition3

/// USDA Branded Foods ("Brand Database") parsing, GTIN handling, and the pure
/// brand-awareness helpers the resolver builds on. The load-bearing case: a
/// generic food name must never see a Branded row.
final class BrandedFoodTests: XCTestCase {

    private let service = NutritionService()

    private func decodeFood(_ json: String) throws -> USDAFood {
        try JSONDecoder().decode(USDAFood.self, from: Data(json.utf8))
    }

    private func generic(_ id: Int, _ description: String, _ dataType: String = "SR Legacy") throws -> USDAFood {
        try decodeFood("""
        {"fdcId": \(id), "description": "\(description)", "dataType": "\(dataType)", "foodNutrients": []}
        """)
    }

    private func branded(_ id: Int, _ description: String, owner: String?, name: String?, gtin: String? = nil) throws -> USDAFood {
        let ownerJSON = owner.map { "\"\($0)\"" } ?? "null"
        let nameJSON = name.map { "\"\($0)\"" } ?? "null"
        let gtinJSON = gtin.map { "\"\($0)\"" } ?? "null"
        return try decodeFood("""
        {"fdcId": \(id), "description": "\(description)", "dataType": "Branded",
         "brandOwner": \(ownerJSON), "brandName": \(nameJSON), "gtinUpc": \(gtinJSON), "foodNutrients": []}
        """)
    }

    private let chobaniJSON = """
    {
        "fdcId": 2345678, "description": "GREEK YOGURT, PLAIN, NONFAT", "dataType": "Branded",
        "brandOwner": "Chobani, LLC", "brandName": "CHOBANI", "gtinUpc": "00818290010162",
        "servingSize": 170, "servingSizeUnit": "g", "householdServingFullText": "1 container",
        "foodNutrients": [
            {"nutrientNumber": "208", "nutrientName": "Energy", "unitName": "KCAL", "value": 59},
            {"nutrientNumber": "203", "nutrientName": "Protein", "unitName": "G", "value": 10},
            {"nutrientNumber": "205", "nutrientName": "Carbohydrate, by difference", "unitName": "G", "value": 3.5},
            {"nutrientNumber": "204", "nutrientName": "Total lipid (fat)", "unitName": "G", "value": 0.4},
            {"nutrientNumber": "291", "nutrientName": "Fiber, total dietary", "unitName": "G", "value": 0}
        ]
    }
    """

    // MARK: - Decoding

    func testBrandedRowDecodesBrandFields() throws {
        let food = try decodeFood(chobaniJSON)
        XCTAssertEqual(food.dataType, "Branded")
        XCTAssertEqual(food.brandOwner, "Chobani, LLC")
        XCTAssertEqual(food.brandName, "CHOBANI")
        XCTAssertEqual(food.gtinUpc, "00818290010162")
        XCTAssertEqual(food.servingSize, 170)
        XCTAssertEqual(food.servingSizeUnit, "g")
        XCTAssertEqual(food.householdServingFullText, "1 container")
    }

    func testGenericRowWithoutBrandFieldsStillDecodes() throws {
        let food = try generic(1, "Chicken, breast, roasted")
        XCTAssertNil(food.brandOwner)
        XCTAssertNil(food.gtinUpc)
        XCTAssertNil(food.servingSize)
    }

    // MARK: - Brand Database profile

    func testBrandedProfileIsPer100gAndTaggedBrandDB() throws {
        let row = try decodeFood(chobaniJSON)
        let base = service.extractNutrition(from: row, name: "plain greek yogurt")
        let product = BrandedFoodService.makeBrandedFood(row: row, nutrition: base)
        XCTAssertEqual(product.nutrition.calories, 59, accuracy: 1e-9)
        XCTAssertEqual(product.nutrition.protein, 10, accuracy: 1e-9)
        XCTAssertEqual(product.nutrition.source, .brandDB)
        XCTAssertEqual(product.nutrition.sourceDetail, "Chobani")
        XCTAssertEqual(product.nutrition.matchedDescription, "GREEK YOGURT, PLAIN, NONFAT")
        XCTAssertEqual(product.nutrition.foodName, "plain greek yogurt", "keeps the user's name, like every tier")
        XCTAssertTrue(product.nutrition.isEdibleBasis)
        XCTAssertFalse(product.nutrition.isEstimate)
        XCTAssertEqual(product.displayBrand, "Chobani")
        XCTAssertEqual(product.servingText, "1 container (170 g)")
    }

    func testDisplayBrandFallsBackToOwnerAndTitleCasesOnlyAllCaps() throws {
        let ownerOnly = try branded(1, "OATMEAL", owner: "GENERAL MILLS SALES INC.", name: nil)
        XCTAssertEqual(BrandedFood.displayBrand(brandName: ownerOnly.brandName, brandOwner: ownerOnly.brandOwner),
                       "General Mills Sales Inc.")
        XCTAssertEqual(BrandedFood.titleCased("Chobani, LLC"), "Chobani, LLC", "mixed case is the manufacturer's choice")
        XCTAssertNil(BrandedFood.displayBrand(brandName: nil, brandOwner: "  "))
    }

    func testRefuseSkippedForBrandDatabaseAndLabelProfiles() {
        // "peanut butter" takes the peanut row's 32% in the keyword tier — a
        // packaged jar of peanut butter has no shells in it.
        var n = NutritionPer100g(foodName: "peanut butter", calories: 588, protein: 25, carbohydrates: 20, fat: 50, fiber: 6)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(for: n, name: "peanut butter"), 0.68, accuracy: 1e-9)
        n.source = .brandDB
        XCTAssertEqual(RefuseAdjustment.edibleFraction(for: n, name: "peanut butter"), 1.0)
        n.source = .nutritionLabel
        XCTAssertEqual(RefuseAdjustment.edibleFraction(for: n, name: "peanut butter"), 1.0)
        n.source = .webSearch
        XCTAssertEqual(RefuseAdjustment.edibleFraction(for: n, name: "peanut butter"), 0.68, accuracy: 1e-9)
        n.source = .cofid
        XCTAssertEqual(RefuseAdjustment.edibleFraction(for: n, name: "peanut butter"), 0.68, accuracy: 1e-9)
    }

    // MARK: - Source defaults

    func testSourceDefaultsFollowIsEstimate() {
        XCTAssertEqual(NutritionPer100g(foodName: "x", calories: 1, protein: 0, carbohydrates: 0, fat: 0, fiber: 0).source, .usda)
        XCTAssertEqual(NutritionPer100g(foodName: "x", calories: 1, protein: 0, carbohydrates: 0, fat: 0, fiber: 0, isEstimate: true).source, .estimate)
        XCTAssertEqual(service.fallbackNutrition(for: "mystery").source, .estimate)
        XCTAssertEqual(NutritionSource.brandDB.displayName, "Brand Database")
    }

    func testCoFIDIsTaggedAndDisplayDescriptionDropsPrefix() throws {
        let cofid = NutritionService(testCoFIDEntries: [
            CoFIDEntry(name: "Mango, flesh only, raw", kcal: 62, protein: 0.7, carbs: 14.1, fat: 0.2, fiber: 1.7)
        ])
        let n = try XCTUnwrap(cofid.lookupCoFID(foodName: "raw mango"))
        XCTAssertEqual(n.source, .cofid)
        XCTAssertEqual(n.matchedDescription, "CoFID: Mango, flesh only, raw", "storage keeps the prefix")
        XCTAssertEqual(n.displayDescription, "Mango, flesh only, raw")
    }

    // MARK: - GTIN helpers

    func testNormalizeGTINKeepsDigitsOnly() {
        XCTAssertEqual(BrandedFoodService.normalizeGTIN("0 12345 67890 5"), "012345678905")
        XCTAssertEqual(BrandedFoodService.normalizeGTIN("upc 041196910184"), "041196910184")
    }

    func testGtinMatchesIgnoresLeadingZeros() {
        XCTAssertTrue(BrandedFoodService.gtinMatches("00818290010162", "818290010162"))
        XCTAssertTrue(BrandedFoodService.gtinMatches("818290010162", "0818290010162"), "Vision reports UPC-A as a 13-digit EAN")
        XCTAssertFalse(BrandedFoodService.gtinMatches("818290010163", "818290010162"))
        XCTAssertFalse(BrandedFoodService.gtinMatches(nil, "818290010162"))
        XCTAssertFalse(BrandedFoodService.gtinMatches("0000", "0000"), "all-zero codes are never a match")
    }

    func testGtinQueryVariantsCoverScanned12And14DigitForms() {
        let variants = BrandedFoodService.gtinQueryVariants("0041196910184")
        XCTAssertEqual(variants.first, "0041196910184", "as scanned first")
        XCTAssertTrue(variants.contains("041196910184"), "12-digit UPC-A")
        XCTAssertTrue(variants.contains("00041196910184"), "14-digit GTIN-14")
        XCTAssertLessThanOrEqual(variants.count, 3)
        XCTAssertEqual(Set(variants).count, variants.count, "no duplicate queries")
    }

    // MARK: - Brand tokens and signal

    func testBrandTokensDropCorporateBoilerplate() throws {
        let chobani = try decodeFood(chobaniJSON)
        XCTAssertEqual(BrandedFoodService.brandTokens(chobani), ["chobani"])
        let cheerios = try branded(2, "CHEERIOS", owner: "General Mills Sales Inc.", name: "CHEERIOS")
        XCTAssertEqual(BrandedFoodService.brandTokens(cheerios), ["general", "mills", "cheerios"])
    }

    func testGenericFoodNameNeverTriggersBrandSignal() throws {
        // Real Branded hits for "grilled chicken breast" are frozen dinners and
        // a tuna brand whose NAME contains the food word.
        let brandedRows = [
            try branded(10, "GRILLED CHICKEN BREAST STRIPS", owner: "Tyson Foods, Inc.", name: "TYSON"),
            try branded(11, "CHUNK LIGHT TUNA IN WATER", owner: "Chicken of the Sea International", name: "CHICKEN OF THE SEA")
        ]
        let genericRows = [try generic(1, "Chicken, broilers or fryers, breast, meat only, cooked, roasted")]
        XCTAssertFalse(NutritionService.brandSignal(query: "grilled chicken breast", hint: .none,
                                                    branded: brandedRows, generic: genericRows))
        // Without a signal the adjudicator sees the generic list only — the
        // pre-brand behaviour, byte for byte.
        let merged = NutritionService.mergeCandidates(generic: genericRows, branded: brandedRows,
                                                      brandFirst: false, query: "grilled chicken breast")
        XCTAssertEqual(merged.map(\.food.fdcId), [1])
        XCTAssertFalse(merged.contains { $0.isBranded })
    }

    func testBrandWordInQueryTriggersSignal() throws {
        let brandedRows = [try branded(20, "OREO CHOCOLATE SANDWICH COOKIES", owner: "Mondelez International", name: "OREO")]
        let genericRows = [try generic(2, "Cookies, chocolate sandwich, with creme filling")]
        XCTAssertTrue(NutritionService.brandSignal(query: "oreo cookies", hint: .none, branded: brandedRows, generic: genericRows))
        XCTAssertTrue(NutritionService.brandSignal(query: "oreos", hint: .none, branded: brandedRows, generic: genericRows),
                      "plural-tolerant")
        XCTAssertFalse(NutritionService.brandSignal(query: "chocolate sandwich cookies", hint: .none,
                                                    branded: brandedRows, generic: genericRows))
    }

    func testExplicitHintsForceSignal() {
        XCTAssertTrue(NutritionService.brandSignal(query: "yogurt", hint: .packaged, branded: [], generic: []))
        XCTAssertTrue(NutritionService.brandSignal(query: "yogurt", hint: .brand("Chobani"), branded: [], generic: []))
        XCTAssertFalse(NutritionService.brandSignal(query: "yogurt", hint: .none, branded: [], generic: []))
    }

    func testMergedCandidatesPutBestBrandedFirstThenGeneric() throws {
        let brandedRows = [
            try branded(30, "GREEK YOGURT, VANILLA", owner: "Fage USA", name: "FAGE"),
            try branded(31, "PLAIN NONFAT GREEK YOGURT", owner: "Chobani, LLC", name: "CHOBANI"),
            try branded(32, "GREEK YOGURT, STRAWBERRY", owner: "Chobani, LLC", name: "CHOBANI"),
        ]
        let genericRows = try (1...7).map { try generic($0, "Yogurt, Greek, plain, nonfat \($0)") }
        let merged = NutritionService.mergeCandidates(generic: genericRows, branded: brandedRows,
                                                      brandFirst: true, query: "chobani plain greek yogurt")
        XCTAssertEqual(merged.first?.food.fdcId, 31, "most query overlap wins")
        XCTAssertEqual(merged.prefix(3).filter(\.isBranded).count, 3)
        XCTAssertEqual(merged.count, 3 + 5, "top five generic rows follow")
        XCTAssertEqual(merged.last?.isBranded, false)
    }

    func testSelectBestBrandedNeedsOverlap() throws {
        let brandedRows = [
            try branded(40, "GREEK YOGURT, VANILLA", owner: "Fage USA", name: "FAGE"),
            try branded(41, "PLAIN NONFAT GREEK YOGURT", owner: "Chobani, LLC", name: "CHOBANI")
        ]
        XCTAssertEqual(service.selectBestBranded(from: brandedRows, for: "plain greek yogurt", brand: "Chobani")?.fdcId, 41)
        XCTAssertNil(service.selectBestBranded(from: brandedRows, for: "salsa", brand: "Tostitos"),
                     "no overlap → let the generic ranker decide")
    }

    func testProfileTagsSource() throws {
        let row = try decodeFood(chobaniJSON)
        let brandedProfile = service.profile(from: NutritionService.MergedCandidate(food: row, isBranded: true), name: "greek yogurt")
        XCTAssertEqual(brandedProfile.source, .brandDB)
        XCTAssertEqual(brandedProfile.sourceDetail, "Chobani")
        XCTAssertEqual(brandedProfile.matchedDescription, "GREEK YOGURT, PLAIN, NONFAT")
        let genericRow = try generic(1, "Yogurt, Greek, plain")
        let genericProfile = service.profile(from: NutritionService.MergedCandidate(food: genericRow, isBranded: false), name: "greek yogurt")
        XCTAssertEqual(genericProfile.source, .usda)
        XCTAssertNil(genericProfile.sourceDetail)
        XCTAssertEqual(genericProfile.matchedDescription, "Yogurt, Greek, plain")
    }

    func testCacheKeySeparatesHints() {
        XCTAssertNotEqual(NutritionService.cacheKey("yogurt", hint: .none),
                          NutritionService.cacheKey("yogurt", hint: .brand("Chobani")))
        XCTAssertNotEqual(NutritionService.cacheKey("yogurt", hint: .none),
                          NutritionService.cacheKey("yogurt", hint: .packaged))
        XCTAssertEqual(NutritionService.cacheKey("Yogurt", hint: .brand("CHOBANI")),
                       NutritionService.cacheKey("yogurt", hint: .brand("chobani")))
    }

    func testAdjudicatorPromptShowsBrandAndContext() {
        let prompt = FoodMatchService.buildPrompt(
            foodName: "chobani greek yogurt",
            candidates: [
                FoodMatchService.Candidate(description: "PLAIN NONFAT GREEK YOGURT", dataType: "Branded", kcalPer100g: 59, brand: "Chobani"),
                FoodMatchService.Candidate(description: "Yogurt, Greek, plain, nonfat", dataType: "SR Legacy", kcalPer100g: 59)
            ],
            brandContext: NutritionService.brandContext(for: .brand("Chobani")))
        XCTAssertTrue(prompt.contains("0: PLAIN NONFAT GREEK YOGURT [Branded, Chobani, 59 kcal/100g]"))
        XCTAssertTrue(prompt.contains("1: Yogurt, Greek, plain, nonfat [SR Legacy, 59 kcal/100g]"))
        XCTAssertTrue(prompt.contains("branded product \"Chobani\""))
        XCTAssertTrue(prompt.contains("Rows marked [Branded"))
        XCTAssertNil(NutritionService.brandContext(for: .none))
        XCTAssertNotNil(NutritionService.brandContext(for: .packaged))
    }
}
