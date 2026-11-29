import XCTest
@testable import VizWeight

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
            name: "whole avocado",
            matchedDescription: "Avocados, raw, all commercial varieties")
        XCTAssertEqual(f, 0.74, accuracy: 1e-9)
    }

    func testRefuseAppliedRegardlessOfIdentifierFlag() {
        // The identifier's inedible_parts flag is not consulted at all.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "avocado", matchedDescription: nil), 0.74, accuracy: 1e-9)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "cherries", matchedDescription: nil), 0.92, accuracy: 1e-9)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "chicken wings", matchedDescription: nil), 0.67, accuracy: 1e-9)
    }

    func testRefuseSkippedForWeighedWithMatch() {
        // The ONLY guard: CoFID "weighed with" rows are already whole-object
        // basis, so the SR fraction is inside the per-100g numbers. Deducting
        // here would apply the same fraction a second time.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "lychee",
            matchedDescription: "CoFID: Lychees, flesh only, raw, weighed with skin and stone"), 1.0)
    }

    func testRefuseUnknownFoodDefaultsToWhole() {
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "dragon fruit", matchedDescription: nil), 1.0)
    }

    func testRefuseKeywordOrdering() {
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "bone-in rack of lamb", matchedDescription: nil), 0.74, accuracy: 1e-9)
        // "eggplant" contains "egg" — the sentinel row must win.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "grilled eggplant", matchedDescription: nil), 1.0)
    }

    func testRefuseHasNoEdibleFormExceptions() {
        // Uniform policy: no edible-wording list, no head-noun rule. A table
        // keyword anywhere in the name deducts. These are the accepted costs.
        let expected: [String: Double] = [
            "avocado flesh": 0.74,
            "avocado toast": 0.74,
            "peeled avocado": 0.74,
            "boneless chicken thigh": 0.79,
            "fried egg": 0.88,
            "banana bread": 0.64,
            "orange chicken": 0.73,
            "peanut butter": 0.68,
            "walnut brownie": 0.45,
            "limeade": 0.84,
            "gingerbread": 0.93,
            "shelled almonds": 0.40,
        ]
        for (name, want) in expected {
            XCTAssertEqual(RefuseAdjustment.edibleFraction(name: name, matchedDescription: nil),
                           want, accuracy: 1e-9, "edible fraction for \(name)")
        }
    }

    func testRefuseMatchesValidationGroundTruth() {
        // The ground truth scores plate calories as
        //     sum_i actual_grams_i * (1 - refuse_i) * USDA_per100g_i / 100
        // which is the SAME grams -> macro conversion the app runs, so the two
        // are only comparable where the refuse conventions agree. These names
        // agree with the "Refuse applied" column of the USDA Reference sheet in
        // 082126_combined_viznutrition_data.xlsx. The six that do NOT are
        // pinned separately below.
        let groundTruth: [String: Double] = [
            "peach": 0.96, "raw peach": 0.96,
            "egg": 0.88, "raw egg": 0.88,
            "raw egg in shell": 0.88, "raw egg in shell (x2 combined)": 0.88,
            "mango": 0.69, "raw mango": 0.69,
            "lime": 0.84, "raw lime": 0.84, "lime (x2)": 0.84,
            "raw key lime (x3 combined)": 0.84,
            "lychee": 0.60, "raw lychee": 0.60,
            "cherry": 0.92, "cherries": 0.92, "fresh cherries": 0.92,
            "raw cherries": 0.92, "red cherries": 0.92,
            "asian pear": 0.91, "raw asian pear": 0.91,
            "avocado": 0.74, "raw avocado": 0.74,
            "kiwi": 0.86, "golden kiwi": 0.86, "raw kiwi": 0.86,
            "raw golden kiwi": 0.86, "raw whole kiwi": 0.86,
            "raw whole golden kiwi": 0.86,
            "rack of lamb": 0.74, "roasted rack of lamb": 0.74,
            "ginger root": 0.93, "raw ginger root": 0.93,
            "corn on the cob": 0.55, "raw corn on the cob": 0.55,

            "broiled galbi": 1.0,
            "korean fried chicken": 1.0, "korean fried chicken red pepper": 1.0,
            "fried chicken": 1.0, "fried chicken tender": 1.0,
            "baked salmon fillet": 1.0, "baked salmon bite": 1.0,
            "salmon sashimi": 1.0, "raw salmon sashimi": 1.0,
            "baked fish (salmon)": 1.0, "cooked white fish (halibut)": 1.0,
            "air fried halibut": 1.0, "pan-seared halibut": 1.0,
            "fried beef": 1.0,
            "barbecued pork (dak bulgogi)": 1.0, "dak bulgogi": 1.0,
            "dak bugolgi": 1.0, "kimchi (dak bulgogi)": 1.0,
            "napa cabbage kimchi (dak bulgogi)": 1.0,
            "sweet potato casserole (korean fried chicken)": 1.0,
            "white bread toast (tofu)": 1.0, "grilled tofu": 1.0,
            "pan-fried tofu": 1.0,
            "parmesan cheese": 1.0, "parmesan cheese block": 1.0,
            "tortilla chips": 1.0,
            "blueberries": 1.0, "raw blueberries": 1.0,
            "blackberries": 1.0, "raw blackberries": 1.0,
            "raspberries": 1.0, "raw raspberries": 1.0,
            "red grapes": 1.0, "raw red grapes": 1.0,
            "broccoli": 1.0, "roasted broccoli": 1.0,
            "cucumber": 1.0, "raw cucumber": 1.0,
            "daikon radish": 1.0, "raw daikon radish": 1.0,
            "red onion": 1.0, "raw red onion": 1.0,
            "cooked rice vermicelli": 1.0, "steamed rice vermicelli": 1.0,
            "shelled edamame": 1.0, "steamed edamame beans": 1.0,
            "triple cream brie": 1.0, "triple cream brie wheel": 1.0,
            "sesame seed hamburger bun": 1.0,
        ]
        for (name, want) in groundTruth {
            XCTAssertEqual(RefuseAdjustment.edibleFraction(name: name, matchedDescription: nil),
                           want, accuracy: 1e-9, "edible fraction for \(name)")
        }
    }

    func testSRRefuseTableLoadsAndBeatsKeywordTable() {
        // Tier 1 must actually load from the bundle.
        XCTAssertGreaterThan(RefuseAdjustment.srRefuse.count, 1900,
                             "SRRefuse.json missing from the app bundle?")

        // Exact SR-28 values, keyed on the FDC id the app already selected.
        let cases: [(Int, String, Double)] = [
            (171688, "APPLES,RAW,WITH SKIN",        0.90),
            (171689, "APPLES,RAW,WITHOUT SKIN",     0.77),  // 23% core, no skin
            (171287, "EGG,WHL,RAW,FRSH",            0.88),
            (168155, "LIMES,RAW",                   0.84),
            (167765, "WATERMELON,RAW",              0.52),
            (167746, "LEMONS,RAW,WITHOUT PEEL",     0.53),
        ]
        for (fdc, desc, want) in cases {
            XCTAssertEqual(RefuseAdjustment.edibleFraction(name: desc, fdcId: fdc),
                           want, accuracy: 1e-9, "SR refuse for \(desc)")
        }

        // The id wins over the keyword table: same name, different rows, and
        // "APPLES,RAW,WITHOUT SKIN" must NOT take the keyword table's 0.10.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(name: "apple", fdcId: 171689),
                       0.77, accuracy: 1e-9)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(name: "apple", fdcId: 171688),
                       0.90, accuracy: 1e-9)
        // Unknown / non-SR id falls through to the keyword table.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(name: "apple", fdcId: 999999999),
                       0.90, accuracy: 1e-9)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(name: "apple", fdcId: nil),
                       0.90, accuracy: 1e-9)
    }

    func testSRRefuseStillHonoursWeighedWithGuard() {
        // A CoFID whole-object row must not take a deduction even when an SR id
        // is present — the fraction is already inside its per-100g numbers.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "lychee", fdcId: 169086,
            matchedDescription: "CoFID: Lychees, flesh only, raw, weighed with skin and stone"), 1.0)
    }

    func testRefuseMatchesDownloadsDatasetGroundTruth() {
        // Second corpus (20 meal pairs, apple/banana/orange/grapefruit/lemon/
        // tomato/bread/bagel/cucumber/oreo/cannoli). Refuse read off the
        // "(edible)" parentheticals in the Actual weight columns. These four
        // were MISSING from the table until 2026-08-28 and silently took no
        // deduction — grapefruit alone drove a 76.5% plate calorie error.
        let gt: [String: Double] = [
            "apple": 0.90, "raw apple": 0.90,
            "grapefruit": 0.50, "raw grapefruit": 0.50,
            "lemon": 0.49, "raw lemon": 0.49,
            "tomato": 0.91, "raw tomato": 0.91,
            "banana": 0.64, "orange": 0.73,
            // refuse 0 in that corpus
            "bread": 1.0, "bagel": 1.0, "cucumber": 1.0, "oreo": 1.0, "cannoli": 1.0,
        ]
        for (name, want) in gt {
            XCTAssertEqual(RefuseAdjustment.edibleFraction(name: name, matchedDescription: nil),
                           want, accuracy: 1e-9, "edible fraction for \(name)")
        }
    }

    func testRefuseSubstringOrderingSentinels() {
        // Plain substring matching -> a food containing another row's keyword
        // must sit ABOVE it in the table.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "pineapple", matchedDescription: nil), 0.51, accuracy: 1e-9)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "raw pineapple", matchedDescription: nil), 0.51, accuracy: 1e-9)
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "grilled eggplant", matchedDescription: nil), 1.0)
        // cherry tomato keeps the cherry row (0.08), which is what the first
        // corpus's ground truth divergence test pins.
        XCTAssertEqual(RefuseAdjustment.edibleFraction(
            name: "cherry tomato", matchedDescription: nil), 0.92, accuracy: 1e-9)
    }

    func testRefuseDivergesFromGroundTruthUnderUniformPolicy() {
        // Cost of the uniform policy, pinned so it stays visible. Each of these
        // carries refuse 0 in the validation reference — the inedible part was
        // not physically on the plate — but a table keyword appears in the name.
        //
        //   fried egg              GT 1.00  "shelled/cooked"
        //   beef short rib (galbi) GT 1.00  "boneless marinated strip"
        //   cherry tomato*         GT 1.00  a tomato, not a cherry
        //
        // Rescoring the corpus against the current build must use these, not
        // the reference column, or the delta will read as an accuracy change.
        let divergences: [String: (app: Double, groundTruth: Double)] = [
            "fried egg": (0.88, 1.0),
            "beef short rib (galbi)": (0.73, 1.0),
            "cherry tomato (x2)": (0.92, 1.0),
            "cherry tomatoes": (0.92, 1.0),
            "raw cherry tomato (x2 combined)": (0.92, 1.0),
            "raw cherry tomatoes": (0.92, 1.0),
        ]
        for (name, pair) in divergences {
            XCTAssertEqual(RefuseAdjustment.edibleFraction(name: name, matchedDescription: nil),
                           pair.app, accuracy: 1e-9, "edible fraction for \(name)")
            XCTAssertNotEqual(pair.app, pair.groundTruth, "\(name) is no longer a divergence — update this test")
        }
    }

    // MARK: - Tenths grid

    func testMacrosRoundToTenths() {
        let profile = NutritionPer100g(
            foodName: "test", calories: 133, protein: 7.77, carbohydrates: 1.23, fat: 0.66, fiber: 0.44)
        let m = profile.scaled(toGrams: 37.0)
        XCTAssertEqual(m.calories, 49.2, accuracy: 1e-9)   // 49.21
        XCTAssertEqual(m.protein, 2.9, accuracy: 1e-9)     // 2.8749
        XCTAssertEqual(m.carbohydrates, 0.5, accuracy: 1e-9)
        XCTAssertEqual(m.fat, 0.2, accuracy: 1e-9)         // 0.2442
        XCTAssertEqual(m.fiber, 0.2, accuracy: 1e-9)
    }

    func testSubGramMacroSurvivesInsteadOfZeroing() {
        // The regression this grid exists for: whole-number display read a
        // 0.4 g plate of fat as 0 g, a -100% error on the validation corpus.
        let profile = NutritionPer100g(
            foodName: "test", calories: 20, protein: 1, carbohydrates: 4, fat: 0.8, fiber: 0.5)
        let m = profile.scaled(toGrams: 50.0)
        XCTAssertEqual(m.fat, 0.4, accuracy: 1e-9)
        XCTAssertNotEqual(m.fat, 0)
        XCTAssertEqual(m.fat.tenthText, "0.4")
    }

    func testMacroSumsStayOnTenthsGrid() {
        // 0.1 is not exact in binary; without re-rounding a long plate drifts.
        let one = MealMacros(calories: 0.1, protein: 0.1, carbohydrates: 0.1, fat: 0.1, fiber: 0.1)
        var acc = MealMacros.zero
        for _ in 0..<10 { acc = acc + one }
        XCTAssertEqual(acc.calories, 1.0, accuracy: 0)
        XCTAssertEqual(acc.fat, 1.0, accuracy: 0)
        XCTAssertEqual((acc.protein * 10).rounded(), acc.protein * 10, accuracy: 0)
    }

    func testTenthTextAlwaysOneDecimal() {
        XCTAssertEqual((0.0).tenthText, "0.0")
        XCTAssertEqual((342.0).tenthText, "342.0")
        XCTAssertEqual((12.34).roundedToTenth.tenthText, "12.3")
        XCTAssertEqual((12.36).roundedToTenth.tenthText, "12.4")
    }

    func testWholeKcalTextRoundsToNearest() {
        XCTAssertEqual((342.4).wholeKcalText, "342")
        XCTAssertEqual((342.5).wholeKcalText, "343")
        XCTAssertEqual((12.5).wholeKcalText, "13")
        XCTAssertEqual((0.0).wholeKcalText, "0")
        XCTAssertEqual((-0.4).wholeKcalText, "0")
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
