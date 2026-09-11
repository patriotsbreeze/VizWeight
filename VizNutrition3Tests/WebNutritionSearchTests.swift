import XCTest
@testable import VizNutrition3

/// Gemini Google-Search-grounded fallback: response parsing, citation → source
/// detail, and the Atwater gate that keeps a hallucinated figure out.
final class WebNutritionSearchTests: XCTestCase {

    private func envelope(_ text: String,
                          groundingTitle: String? = nil,
                          uri: String = "https://vertexaisearch.cloud.google.com/grounding-api-redirect/abc") -> Data {
        let escaped = text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        let grounding = groundingTitle.map {
            ",\"groundingMetadata\":{\"webSearchQueries\":[\"q\"],\"groundingChunks\":[{\"web\":{\"uri\":\"\(uri)\",\"title\":\"\($0)\"}}]}"
        } ?? ""
        return Data("""
        {"candidates":[{"content":{"parts":[{"text":"\(escaped)"}]}\(grounding)}]}
        """.utf8)
    }

    func testParsesGroundedAnswerWithCitedDomain() throws {
        let body = envelope("""
        ```json
        {"found": true, "matched_name": "Clif Bar Chocolate Chip", "calories": 368, "protein_g": 13, "carbs_g": 62, "fat_g": 7, "fiber_g": 6, "source_domain": "clifbar.com"}
        ```
        """, groundingTitle: "clifbar.com")
        let result = try XCTUnwrap(WebNutritionSearchService.parseResponse(body, foodName: "clif bar"))
        XCTAssertEqual(result.nutrition.source, .webSearch)
        XCTAssertEqual(result.nutrition.sourceDetail, "clifbar.com")
        XCTAssertEqual(result.nutrition.matchedDescription, "Clif Bar Chocolate Chip")
        XCTAssertEqual(result.nutrition.calories, 368, accuracy: 1e-9)
        XCTAssertEqual(result.nutrition.fiber, 6, accuracy: 1e-9)
        XCTAssertEqual(result.nutrition.foodName, "clif bar")
        XCTAssertFalse(result.nutrition.isEstimate)
        XCTAssertFalse(result.nutrition.isEdibleBasis, "web figures keep the refuse policy")
    }

    func testCitationDomainWinsOverModelClaim() throws {
        let body = envelope("{\"found\": true, \"matched_name\": \"x\", \"calories\": 100, \"protein_g\": 5, \"carbs_g\": 10, \"fat_g\": 4, \"fiber_g\": 1, \"source_domain\": \"example.org\"}",
                            groundingTitle: "nutritionix.com")
        let result = try XCTUnwrap(WebNutritionSearchService.parseResponse(body, foodName: "x"))
        XCTAssertEqual(result.nutrition.sourceDetail, "nutritionix.com")
        XCTAssertEqual(result.sourceURI, "https://vertexaisearch.cloud.google.com/grounding-api-redirect/abc")
    }

    func testModelDomainUsedWhenNoCitation() {
        let body = envelope("{\"found\": true, \"matched_name\": \"x\", \"calories\": 100, \"protein_g\": 5, \"carbs_g\": 10, \"fat_g\": 4, \"fiber_g\": 1, \"source_domain\": \"example.org\"}")
        XCTAssertEqual(WebNutritionSearchService.parseResponse(body, foodName: "x")?.nutrition.sourceDetail, "example.org")
    }

    func testNotFoundAndGarbageAreNil() {
        XCTAssertNil(WebNutritionSearchService.parseResponse(envelope("{\"found\": false}"), foodName: "x"))
        XCTAssertNil(WebNutritionSearchService.parseResponse(Data("garbage".utf8), foodName: "x"))
        XCTAssertNil(WebNutritionSearchService.parseResponse(envelope("I could not find it, sorry."), foodName: "x"))
    }

    func testImplausibleOrNegativeNumbersAreRejected() {
        // 900 kcal with no macros is a hallucination, not a food.
        let body = envelope("{\"found\": true, \"calories\": 900, \"protein_g\": 0, \"carbs_g\": 0, \"fat_g\": 0, \"fiber_g\": 0}")
        XCTAssertNil(WebNutritionSearchService.parseResponse(body, foodName: "x"))
        let negative = envelope("{\"found\": true, \"calories\": 100, \"protein_g\": -5, \"carbs_g\": 10, \"fat_g\": 4, \"fiber_g\": 1}")
        XCTAssertNil(WebNutritionSearchService.parseResponse(negative, foodName: "x"))
    }

    func testNumbersAsStringsAreTolerated() throws {
        let body = envelope("{\"found\": true, \"calories\": \"368\", \"protein_g\": \"13\", \"carbs_g\": \"62\", \"fat_g\": \"7\", \"fiber_g\": \"6\"}")
        let result = try XCTUnwrap(WebNutritionSearchService.parseResponse(body, foodName: "x"))
        XCTAssertEqual(result.nutrition.calories, 368, accuracy: 1e-9)
        XCTAssertNil(result.nutrition.matchedDescription)
    }

    func testPromptNamesFoodAndBrand() {
        let prompt = WebNutritionSearchService.buildPrompt(foodName: "vanilla greek yogurt", brandHint: "Chobani")
        XCTAssertTrue(prompt.contains("\"vanilla greek yogurt\""))
        XCTAssertTrue(prompt.contains("\"Chobani\""))
        XCTAssertTrue(prompt.contains("PER 100 GRAMS"))
        XCTAssertFalse(WebNutritionSearchService.buildPrompt(foodName: "apple", brandHint: nil).contains("brand or product is"))
    }

    // MARK: - Gemini envelope helpers

    func testResponseTextConcatenatesPartsAndFindsJSON() {
        let body = Data("""
        {"candidates":[{"content":{"parts":[{"text":"Here you go: "},{"text":"{\\"a\\": 1}"}]}}]}
        """.utf8)
        XCTAssertEqual(GeminiClient.responseText(in: body), "Here you go: {\"a\": 1}")
        XCTAssertEqual(GeminiClient.jsonObject(in: "prose before ```json\n{\"a\": 1}\n``` and after")?["a"] as? Int, 1)
        XCTAssertNil(GeminiClient.jsonObject(in: "no braces here"))
    }

    // MARK: - Atwater gate

    func testAtwaterGate() {
        func profile(_ kcal: Double, _ p: Double, _ c: Double, _ f: Double) -> NutritionPer100g {
            NutritionPer100g(foodName: "t", calories: kcal, protein: p, carbohydrates: c, fat: f, fiber: 0)
        }
        XCTAssertTrue(profile(471, 4.6, 72, 20).atwaterPlausible(), "Oreo")
        XCTAssertTrue(profile(0, 0, 0, 0).atwaterPlausible(), "water")
        XCTAssertTrue(profile(15, 1, 3, 0.2).atwaterPlausible(), "lettuce: low kcal, absolute slack")
        XCTAssertFalse(profile(900, 0, 0, 0).atwaterPlausible())
        XCTAssertFalse(profile(2, 10, 20, 5).atwaterPlausible(), "zero energy with real macros")
        XCTAssertFalse(profile(100, 50, 50, 20).atwaterPlausible(), "580 computed vs 100")
        XCTAssertFalse(profile(-10, 0, 0, 0).atwaterPlausible())
    }
}
