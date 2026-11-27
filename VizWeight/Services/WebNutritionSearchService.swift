import Foundation

struct WebNutritionResult: Equatable {
    var nutrition: NutritionPer100g
    var sourceTitle: String?
    var sourceURI: String?
}

/// Last-resort lookup: Gemini with the Google Search grounding tool. Fires only
/// when neither the Brand Database nor the USDA generic rows line up with the
/// food the user named, and its answer must pass the Atwater sanity gate before
/// it is trusted. Grounded requests are billed on top of normal generation,
/// which is another reason this is the fallback and not a first stop.
final class WebNutritionSearchService {
    private let client = GeminiClient()

    static func buildPrompt(foodName: String, brandHint: String?) -> String {
        let brandLine = brandHint.map { " The user says the brand or product is \"\($0)\"." } ?? ""
        return """
        Use Google Search to find the nutrition facts for the food "\(foodName)".\(brandLine)

        Prefer, in order: the manufacturer's official product page or label; a national \
        food-composition database (USDA FoodData Central, CoFID, Canadian Nutrient File, \
        AUSNUT); then a major nutrition database (Open Food Facts, Nutritionix). Ignore \
        user-generated calorie-counter entries when a better source exists.

        Report values PER 100 GRAMS of the food as eaten. If the source gives per-serving \
        values, convert them using the stated serving mass in grams. Energy in kcal (if only \
        kJ is given, divide by 4.184). "carbs_g" is total carbohydrate; "fat_g" is total fat.

        Return ONLY JSON, no markdown:
        {"found": true, "matched_name": "<the product or food the numbers describe>", \
        "calories": <kcal per 100 g>, "protein_g": <g>, "carbs_g": <g>, "fat_g": <g>, \
        "fiber_g": <g>, "source_domain": "<domain of the page you used>"}

        Set "found": false if you cannot find reliable per-100 g figures for this specific food.
        """
    }

    /// Pure: text JSON + grounding citations → a `.webSearch` profile, or nil
    /// when the model said not found, the numbers are missing/negative, or the
    /// Atwater check fails. `sourceDetail` is the cited domain (Gemini puts the
    /// domain in `web.title`), falling back to the model's own `source_domain`.
    static func parseResponse(_ body: Data, foodName: String) -> WebNutritionResult? {
        guard let text = GeminiClient.responseText(in: body),
              let obj = GeminiClient.jsonObject(in: text) else { return nil }
        if let found = obj["found"] as? Bool, !found { return nil }
        guard let kcal = GeminiClient.number(obj["calories"]) else { return nil }
        let protein = GeminiClient.number(obj["protein_g"]) ?? 0
        let carbs = GeminiClient.number(obj["carbs_g"]) ?? 0
        let fat = GeminiClient.number(obj["fat_g"]) ?? 0
        let fiber = GeminiClient.number(obj["fiber_g"]) ?? 0
        guard kcal >= 0, kcal <= 950, protein >= 0, carbs >= 0, fat >= 0, fiber >= 0 else { return nil }

        let sources = groundingSources(in: body)
        let cited = sources.first
        let domainFromModel = (obj["source_domain"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let domain = [cited?.title, domainFromModel].compactMap { $0 }.first { !$0.isEmpty }
        let matched = (obj["matched_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        let nutrition = NutritionPer100g(
            foodName: foodName,
            calories: kcal,
            protein: protein,
            carbohydrates: carbs,
            fat: fat,
            fiber: fiber,
            matchedDescription: (matched?.isEmpty == false) ? matched : nil,
            source: .webSearch,
            sourceDetail: domain
        )
        guard nutrition.atwaterPlausible() else { return nil }
        return WebNutritionResult(nutrition: nutrition, sourceTitle: cited?.title, sourceURI: cited?.uri)
    }

    /// Grounding citations with empty entries dropped.
    static func groundingSources(in body: Data) -> [(uri: String, title: String)] {
        GeminiClient.groundingSources(in: body).filter { !$0.title.isEmpty || !$0.uri.isEmpty }
    }

    /// Nil on any failure, when the key is the mock sentinel, or when the
    /// answer is not plausible — the caller falls through to CoFID/estimate.
    func search(foodName: String, hint: BrandHint) async -> WebNutritionResult? {
        guard GeminiClient.isConfigured else { return nil }
        var options = GeminiClient.Options()
        options.temperature = 0.0
        options.timeout = 30
        options.attempts = 1
        options.tools = [["google_search": [String: Any]()]]
        do {
            let body = try await client.generate(
                prompt: Self.buildPrompt(foodName: foodName, brandHint: hint.brandName),
                options: options)
            guard let result = Self.parseResponse(body, foodName: foodName) else {
                print("[WebSearch] no usable per-100 g answer for '\(foodName)'")
                return nil
            }
            print("[WebSearch] '\(result.nutrition.matchedDescription ?? foodName)' from \(result.nutrition.sourceDetail ?? "?") for '\(foodName)'")
            return result
        } catch {
            print("[WebSearch] failed for '\(foodName)': \(error.localizedDescription)")
            return nil
        }
    }
}
