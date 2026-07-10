import XCTest
@testable import VizNutrition3

/// USDA nutrient extraction and prep-state ranking. The high-stakes cases:
/// a kJ Energy row must never be read as kcal (4.184× error), and a raw entry
/// must never be picked for a cooked food (~3× error).
final class NutritionParsingTests: XCTestCase {

    private let service = NutritionService()

    private func decodeFood(_ json: String) throws -> USDAFood {
        try JSONDecoder().decode(USDAFood.self, from: Data(json.utf8))
    }

    // MARK: - Energy unit selection

    func testKJRowBeforeKcalRowIsSkipped() throws {
        // FNDDS flat format: both rows are named "Energy"; the kJ row comes first.
        let food = try decodeFood("""
        {
            "fdcId": 1, "description": "White rice, cooked", "dataType": "Survey (FNDDS)",
            "foodNutrients": [
                {"nutrientNumber": "268", "nutrientName": "Energy", "unitName": "kJ", "value": 544},
                {"nutrientNumber": "208", "nutrientName": "Energy", "unitName": "kcal", "value": 130}
            ]
        }
        """)
        let n = service.extractNutrition(from: food, name: "white rice cooked")
        XCTAssertEqual(n.calories, 130, accuracy: 1e-9, "must pick the kcal row, not the 4.184× kJ row")
    }

    func testFoundationNestedFormat() throws {
        let food = try decodeFood("""
        {
            "fdcId": 2, "description": "Broccoli, raw", "dataType": "Foundation",
            "foodNutrients": [
                {"nutrient": {"number": "208", "name": "Energy", "unitName": "kcal"}, "amount": 34},
                {"nutrient": {"number": "203", "name": "Protein", "unitName": "g"}, "amount": 2.8}
            ]
        }
        """)
        let n = service.extractNutrition(from: food, name: "broccoli")
        XCTAssertEqual(n.calories, 34, accuracy: 1e-9)
        XCTAssertEqual(n.protein, 2.8, accuracy: 1e-9)
    }

    func testAtwaterEnergyAccepted() throws {
        let food = try decodeFood("""
        {
            "fdcId": 3, "description": "Egg, cooked", "dataType": "Foundation",
            "foodNutrients": [
                {"nutrient": {"number": "957", "name": "Energy (Atwater General Factors)", "unitName": "kcal"}, "amount": 155}
            ]
        }
        """)
        let n = service.extractNutrition(from: food, name: "egg cooked")
        XCTAssertEqual(n.calories, 155, accuracy: 1e-9)
    }

    func testMissingEnergyComputedFromMacros() throws {
        let food = try decodeFood("""
        {
            "fdcId": 4, "description": "Test food", "dataType": "Foundation",
            "foodNutrients": [
                {"nutrient": {"number": "203", "name": "Protein", "unitName": "g"}, "amount": 10},
                {"nutrient": {"number": "205", "name": "Carbohydrate, by difference", "unitName": "g"}, "amount": 20},
                {"nutrient": {"number": "204", "name": "Total lipid (fat)", "unitName": "g"}, "amount": 5}
            ]
        }
        """)
        let n = service.extractNutrition(from: food, name: "test")
        // 10·4 + 20·4 + 5·9 = 165
        XCTAssertEqual(n.calories, 165, accuracy: 1e-9)
    }

    // MARK: - Prep-state ranking

    func testPreparationIntent() {
        XCTAssertEqual(service.preparationIntent(of: "grilled chicken breast"), .cooked)
        XCTAssertEqual(service.preparationIntent(of: "raw spinach"), .raw)
        XCTAssertEqual(service.preparationIntent(of: "apple"), .neutral)
    }

    func testPrepMismatchPenaltyOrdersCandidatesCorrectly() {
        // Wanting cooked: a cooked description must beat unspecified, which must
        // beat raw — the raw↔cooked confusion is a ~3× calorie error.
        let match = service.prepMismatchPenalty(want: .cooked, description: "Chicken, breast, roasted")
        let unspecified = service.prepMismatchPenalty(want: .cooked, description: "Chicken, breast")
        let mismatch = service.prepMismatchPenalty(want: .cooked, description: "Chicken, breast, raw")
        XCTAssertLessThan(match, unspecified)
        XCTAssertLessThan(unspecified, mismatch)
    }

    // MARK: - Candidate selection (head-noun requirement)

    private func stubFood(_ id: Int, _ description: String, _ dataType: String) throws -> USDAFood {
        try decodeFood("""
        {"fdcId": \(id), "description": "\(description)", "dataType": "\(dataType)", "foodNutrients": []}
        """)
    }

    func testMangoNeverMatchesOnions() throws {
        // Real-scan regression: USDA search for "raw yellow mango" returned
        // "Onions, yellow, raw" (Foundation) above "Mangos, raw" (SR Legacy);
        // prep-state + dataType ranking picked the onions. Head noun must win.
        let foods = [
            try stubFood(1, "Onions, yellow, raw", "Foundation"),
            try stubFood(2, "Mangos, raw", "SR Legacy")
        ]
        let best = service.selectBestFood(from: foods, for: "raw yellow mango")
        XCTAssertEqual(best?.fdcId, 2)
    }

    func testNoHeadNounMatchReturnsNilForFallback() throws {
        // If USDA returns only unrelated foods, selection must return nil so
        // the caller uses the flagged fallback instead of a confidently wrong food.
        let foods = [
            try stubFood(1, "Onions, yellow, raw", "Foundation"),
            try stubFood(2, "Peppers, sweet, yellow, raw", "Foundation")
        ]
        XCTAssertNil(service.selectBestFood(from: foods, for: "raw yellow mango"))
    }

    func testHeadNounExtraction() {
        XCTAssertEqual(NutritionService.headNouns(of: "raw yellow mango"), ["mango"])
        XCTAssertEqual(NutritionService.headNouns(of: "grilled chicken breast"), ["breast", "chicken"])
        // A pure-modifier name keeps its literal token (orange the fruit).
        XCTAssertEqual(NutritionService.headNouns(of: "orange"), ["orange"])
    }

    func testPrepStateStillRanksAmongHeadNounMatches() throws {
        let foods = [
            try stubFood(1, "Chicken, breast, raw", "Foundation"),
            try stubFood(2, "Chicken, breast, roasted", "SR Legacy")
        ]
        let best = service.selectBestFood(from: foods, for: "grilled chicken breast")
        XCTAssertEqual(best?.fdcId, 2, "cooked intent must beat raw even across dataType priority")
    }

    // MARK: - CoFID local fallback tier

    private var cofidService: NutritionService {
        NutritionService(testCoFIDEntries: [
            CoFIDEntry(name: "Mango, flesh only, raw", kcal: 62, protein: 0.7, carbs: 14.1, fat: 0.2, fiber: 1.7),
            CoFIDEntry(name: "Onions, raw", kcal: 38, protein: 1.2, carbs: 7.9, fat: 0.2, fiber: 1.7),
            CoFIDEntry(name: "Chicken, breast, grilled", kcal: 148, protein: 32, carbs: 0, fat: 2.2, fiber: 0),
            CoFIDEntry(name: "Chicken, breast, raw", kcal: 106, protein: 24, carbs: 0, fat: 1.1, fiber: 0)
        ])
    }

    func testCoFIDMatchesHeadNoun() throws {
        let n = try XCTUnwrap(cofidService.lookupCoFID(foodName: "raw yellow mango"))
        XCTAssertEqual(n.calories, 62, accuracy: 1e-9)
        XCTAssertFalse(n.isEstimate, "CoFID is real lab data, not a guess")
        XCTAssertEqual(n.matchedDescription, "CoFID: Mango, flesh only, raw")
    }

    func testCoFIDPrefersMatchingPrepState() throws {
        let n = try XCTUnwrap(cofidService.lookupCoFID(foodName: "grilled chicken breast"))
        XCTAssertEqual(n.calories, 148, accuracy: 1e-9, "must pick grilled, not raw")
    }

    func testCoFIDReturnsNilWithoutHeadNounMatch() {
        XCTAssertNil(cofidService.lookupCoFID(foodName: "chocolate cake"))
    }

    // MARK: - Fallback flagging

    func testFallbackNutritionIsAlwaysFlaggedAsEstimate() {
        for name in ["grilled chicken", "salmon", "white rice", "caesar salad", "mystery dish"] {
            XCTAssertTrue(service.fallbackNutrition(for: name).isEstimate,
                          "\(name) fallback must be flagged as an estimate")
        }
    }

    func testRealParseIsNotFlaggedAsEstimate() throws {
        let food = try decodeFood("""
        {
            "fdcId": 5, "description": "Salmon, cooked", "dataType": "Foundation",
            "foodNutrients": [
                {"nutrient": {"number": "208", "name": "Energy", "unitName": "kcal"}, "amount": 208}
            ]
        }
        """)
        XCTAssertFalse(service.extractNutrition(from: food, name: "salmon").isEstimate)
    }
}
