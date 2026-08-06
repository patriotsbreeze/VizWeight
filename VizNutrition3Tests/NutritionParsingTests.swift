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
        // Cut words are not the food: "breast" drops out so the head is the
        // animal, and specificity (not the head noun) then prefers the breast row.
        XCTAssertEqual(NutritionService.headNouns(of: "grilled chicken breast"), ["chicken"])
        // A pure-modifier name keeps its literal token (orange the fruit).
        XCTAssertEqual(NutritionService.headNouns(of: "orange"), ["orange"])
    }

    func testHeadNounIgnoresCutPrepAndConnectiveWords() {
        // "Chicken fillet, grilled" used to win for baked salmon, because
        // "fillet" was the head noun.
        XCTAssertEqual(NutritionService.headNouns(of: "baked salmon fillet"), ["salmon"])
        // "Clams, baked or broiled" used to win for galbi via "broiled".
        XCTAssertEqual(NutritionService.headNouns(of: "broiled galbi"), ["galbi"])
        // Connectives must never become head nouns.
        XCTAssertEqual(NutritionService.headNouns(of: "whole kiwi with skin"), ["skin", "kiwi"])
        XCTAssertEqual(NutritionService.headNouns(of: "roasted rack of lamb"), ["lamb"])
    }

    func testNoisePenaltyFlagsSubPartsAndOtherProducts() {
        // Sub-part of the named food.
        XCTAssertGreaterThan(
            NutritionService.noisePenalty(query: "raw egg", description: "Egg, white, raw, fresh"),
            NutritionService.noisePenalty(query: "raw egg", description: "Egg, whole, raw, fresh"))
        // A different product built around the food.
        XCTAssertGreaterThan(
            NutritionService.noisePenalty(query: "cooked rice vermicelli",
                                          description: "Rice and vermicelli mix, rice pilaf flavor, unprepared"),
            NutritionService.noisePenalty(query: "cooked rice vermicelli", description: "Rice noodles, cooked"))
        // A different lead food entirely.
        XCTAssertGreaterThan(
            NutritionService.noisePenalty(query: "fried chicken tender", description: "Rice, fried, with chicken"),
            NutritionService.noisePenalty(query: "fried chicken tender", description: "Fast foods, chicken tenders"))
        // Plural lead nouns must not be penalised against a singular query.
        XCTAssertEqual(
            NutritionService.noisePenalty(query: "raw daikon radish", description: "Radishes, red, raw"), 0)
    }

    func testWholeEggBeatsEggWhite() throws {
        // The single largest observed error: 11 validation foods matched
        // "Egg, white, raw" (52 kcal/100g) instead of whole egg (143).
        let foods = [
            try stubFood(1, "Egg, white, raw, fresh", "SR Legacy"),
            try stubFood(2, "Egg, whole, raw, fresh", "SR Legacy")
        ]
        XCTAssertEqual(service.selectBestFood(from: foods, for: "raw egg")?.fdcId, 2)
    }

    func testCookedQueryRejectsUnpreparedEntry() throws {
        // "Rice and vermicelli mix … unprepared" is dry pasta at 359 kcal/100g;
        // the cooked noodle is 108.
        let foods = [
            try stubFood(1, "Rice and vermicelli mix, rice pilaf flavor, unprepared", "SR Legacy"),
            try stubFood(2, "Rice noodles, cooked", "SR Legacy")
        ]
        XCTAssertEqual(service.selectBestFood(from: foods, for: "cooked rice vermicelli")?.fdcId, 2)
    }

    func testSalmonQueryNeverMatchesChickenFillet() throws {
        let foods = [
            try stubFood(1, "Chicken fillet, grilled", "Survey (FNDDS)"),
            try stubFood(2, "Fish, salmon, baked or broiled", "Survey (FNDDS)")
        ]
        XCTAssertEqual(service.selectBestFood(from: foods, for: "baked salmon fillet")?.fdcId, 2)
    }

    func testSpecificityBeatsDataTypePriority() throws {
        // "Pears, raw, bartlett" is Foundation and would win on dataType alone;
        // the query said asian, and asian pear is 42 kcal/100g vs 57.
        let foods = [
            try stubFood(1, "Pears, raw, bartlett", "Foundation"),
            try stubFood(2, "Pears, asian, raw", "SR Legacy")
        ]
        XCTAssertEqual(service.selectBestFood(from: foods, for: "raw asian pear")?.fdcId, 2)
    }

    // MARK: - LLM candidate adjudication

    private func geminiEnvelope(_ text: String) -> Data {
        let escaped = text.replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return Data("""
        {"candidates":[{"content":{"parts":[{"text":"\(escaped)"}]}}]}
        """.utf8)
    }

    func testMatchParsesPlainIndex() {
        XCTAssertEqual(FoodMatchService.parseDecision(geminiEnvelope("{\"index\": 3}"), candidateCount: 10), .pick(3))
    }

    func testMatchParsesFencedIndex() {
        let body = geminiEnvelope("```json\n{\"index\": 0}\n```")
        XCTAssertEqual(FoodMatchService.parseDecision(body, candidateCount: 10), .pick(0))
    }

    func testMatchNoneOfTheseIsDistinctFromUnavailable() {
        // The real model answers -1 for "Korean fried chicken" against a
        // candidate list of bell peppers. That must condemn the token pick too,
        // whereas an unreachable model must leave it alone.
        XCTAssertEqual(FoodMatchService.parseDecisionText("{\"index\": -1}", candidateCount: 10), .noMatch)
        XCTAssertEqual(FoodMatchService.parseDecision(Data("not json".utf8), candidateCount: 10), .unavailable)
    }

    func testMatchOutOfRangeAndGarbageAreUnavailable() {
        // A nonsense index is model confusion, not a considered rejection.
        XCTAssertEqual(FoodMatchService.parseDecisionText("{\"index\": 99}", candidateCount: 10), .unavailable)
        XCTAssertEqual(FoodMatchService.parseDecisionText("no idea", candidateCount: 10), .unavailable)
    }

    func testMatchToleratesProseAroundAnswer() {
        XCTAssertEqual(FoodMatchService.parseDecisionText("The best match is index: 2", candidateCount: 10), .pick(2))
    }

    func testMatchPromptListsCandidatesAndFoodName() {
        let prompt = FoodMatchService.buildPrompt(foodName: "broiled galbi", candidates: [
            FoodMatchService.Candidate(description: "Clams, baked or broiled", dataType: "Survey (FNDDS)", kcalPer100g: 148),
            FoodMatchService.Candidate(description: "Beef, short ribs, braised", dataType: "SR Legacy", kcalPer100g: 317)
        ])
        XCTAssertTrue(prompt.contains("broiled galbi"))
        XCTAssertTrue(prompt.contains("0: Clams, baked or broiled"))
        XCTAssertTrue(prompt.contains("1: Beef, short ribs, braised"))
        XCTAssertTrue(prompt.contains("317 kcal/100g"), "kcal shown so the model can sanity-check")
        XCTAssertTrue(prompt.contains("-1"), "must offer the no-match escape")
    }

    func testUnrelatedFoodStillRejectedRatherThanMatchedOnPrepWord() throws {
        // No candidate is galbi — returning nil routes to CoFID/fallback instead
        // of confidently reporting clams.
        let foods = [
            try stubFood(1, "Clams, baked or broiled", "Survey (FNDDS)"),
            try stubFood(2, "Oysters, baked or broiled", "Survey (FNDDS)")
        ]
        XCTAssertNil(service.selectBestFood(from: foods, for: "broiled galbi"))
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

    // MARK: - Refuse (inedible fraction)

    func testRefuseAppliedForWholeAvocado() {
        let f = RefuseAdjustment.edibleFraction(
            name: "whole avocado", hasInedibleParts: true,
            matchedDescription: "Avocados, raw, all commercial varieties")
        XCTAssertEqual(f, 0.74, accuracy: 1e-9)
    }

    func testRefuseSkippedWhenFlagFalse() {
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "avocado", hasInedibleParts: false, matchedDescription: nil), 1.0)
    }

    func testRefuseSkippedForWeighedWithMatch() {
        // CoFID "weighed with" rows are already whole-object basis — factor on
        // top would double-count the refuse.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "lychee", hasInedibleParts: true,
            matchedDescription: "CoFID: Lychees, flesh only, raw, weighed with skin and stone"), 1.0)
    }

    func testRefuseUnknownFoodDefaultsToWhole() {
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "dragon fruit", hasInedibleParts: true, matchedDescription: nil), 1.0)
    }

    func testRefuseKeywordOrdering() {
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "bone-in rack of lamb", hasInedibleParts: true, matchedDescription: nil),
            0.74, accuracy: 1e-9)
        // "eggplant" contains "egg" — the sentinel row must win.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "grilled eggplant", hasInedibleParts: true, matchedDescription: nil), 1.0)
    }

    func testRefuseEdibleKeywordOverridesFlag() {
        // A name asserting edible-basis beats a stale flag (rename path).
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "avocado flesh", hasInedibleParts: true, matchedDescription: nil), 1.0)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "avocado toast", hasInedibleParts: true, matchedDescription: nil), 1.0)
    }

    func testCoFIDBareNamePrefersFleshOnlyRowOverWeighedWith() throws {
        // Regression: the WW row sits at the LOWER index (as in the real file)
        // and used to win score ties, silently returning whole-basis kcal.
        let svc = NutritionService(testCoFIDEntries: [
            CoFIDEntry(name: "Lychees, flesh only, raw, weighed with skin and stone",
                       kcal: 36, protein: 0.7, carbs: 8.7, fat: 0.1, fiber: 0.5),
            CoFIDEntry(name: "Lychees, raw, flesh only",
                       kcal: 58, protein: 0.9, carbs: 14.3, fat: 0.1, fiber: 0.7)
        ])
        let n = try XCTUnwrap(svc.lookupCoFID(foodName: "lychee"))
        XCTAssertEqual(n.calories, 58, accuracy: 1e-9)
    }

    func testGeminiDecodeInediblePartsDefaultsFalseWhenAbsent() throws {
        let json = """
        {"items": [{"name": "steamed white rice", "bbox": [100, 700, 600, 950], "is_granular": true}]}
        """
        let parsed = try JSONDecoder().decode(GeminiFoodResponse.self, from: Data(json.utf8))
        XCTAssertNil(parsed.items[0].inedibleParts)
    }

    func testGeminiDecodeInediblePartsTrue() throws {
        let json = """
        {"items": [{"name": "whole avocado", "bbox": [0, 0, 500, 500], "is_granular": false, "inedible_parts": true}]}
        """
        let parsed = try JSONDecoder().decode(GeminiFoodResponse.self, from: Data(json.utf8))
        XCTAssertEqual(parsed.items[0].inedibleParts, true)
    }

    func testRenamedPreservesInedibleParts() {
        let food = FoodIdentification(
            name: "whole avocado",
            normalizedBoundingBox: CGRect(x: 0, y: 0, width: 1, height: 1),
            isGranular: false,
            hasInedibleParts: true)
        XCTAssertTrue(food.renamed(to: "hass avocado").hasInedibleParts)
    }

    func testRefuseMacroCompositionOrdering() {
        // Weighted-flow arithmetic: refuse discounts the food grams AFTER the
        // hidden-fat split, and added fat is never discounted.
        // mass 200 g, hiddenFat 20 g, edible 0.7 → food macros from 126 g.
        let profile = NutritionPer100g(
            foodName: "test", calories: 100, protein: 10, carbohydrates: 20, fat: 5, fiber: 2)
        let foodGrams = (200.0 - 20.0) * 0.7
        let macros = profile.scaled(toGrams: foodGrams)
        XCTAssertEqual(macros.calories, 126, accuracy: 1e-9)
        XCTAssertEqual(macros.protein, 12.6, accuracy: 1e-9)
        // Fraction 1.0 is byte-identical to the legacy math.
        let legacy = profile.scaled(toGrams: 180.0)
        let unadjusted = profile.scaled(toGrams: 180.0 * 1.0)
        XCTAssertEqual(legacy.calories, unadjusted.calories, accuracy: 0)
    }
}
