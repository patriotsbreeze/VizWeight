import Foundation

/// Adjudicates which USDA row a scanned food actually is.
///
/// The deterministic ranker in `NutritionService` is fast, offline and handles
/// the common cases, but it reasons only about tokens. It cannot know that
/// "Korean fried chicken" is chicken rather than *Peppers, sweet, red* (both
/// contain "pepper"), or that "galbi" is a beef short rib. Those foods are
/// exactly where the calorie error is largest, so the candidate list is handed
/// to the LLM to pick from.
///
/// The model only ever CHOOSES from candidates USDA already returned — it never
/// invents nutrition numbers — and any failure falls back to the deterministic
/// pick, so this is strictly an accuracy layer on top of existing behaviour.
struct FoodMatchService {
    private let session = URLSession.shared

    struct Candidate {
        let description: String
        let dataType: String
        let kcalPer100g: Double?
        /// Brand owner/name for Branded rows, shown so the model can tell a
        /// packaged product from a generic food. Nil for generic rows.
        var brand: String? = nil
    }

    /// Builds the adjudication prompt. Static and pure so tests can pin the
    /// wording without a network call. `brandContext` is an optional note
    /// about the item being packaged or user-identified as a brand.
    static func buildPrompt(foodName: String, candidates: [Candidate], brandContext: String? = nil) -> String {
        var lines = ""
        for (i, c) in candidates.enumerated() {
            let kcal = c.kcalPer100g.map { String(format: "%.0f kcal/100g", $0) } ?? "kcal unknown"
            let brand = c.brand.map { ", \($0)" } ?? ""
            lines += "\(i): \(c.description) [\(c.dataType)\(brand), \(kcal)]\n"
        }
        let note = brandContext.map { "\n\($0)\n" } ?? ""
        return """
        You are matching a food from a photo to the correct USDA food-database row.

        The food was identified as: "\(foodName)"
        \(note)
        Candidate rows:
        \(lines)
        Pick the row whose FOOD and PREPARATION best match "\(foodName)".

        Rules:
        - The food itself matters most. A row for a different food is always wrong, \
        even if it shares a word (e.g. "Peppers, sweet, red" is NOT Korean fried chicken; \
        "Clams, baked or broiled" is NOT galbi).
        - Non-English or regional dish names refer to their main ingredient as prepared: \
        galbi = beef short ribs, sashimi = raw fish, Korean fried chicken = battered fried chicken.
        - Cooked vs raw is a ~3x calorie difference — match the preparation state.
        - Prefer the whole food over one of its parts ("Egg, whole" not "Egg, white") \
        unless the name asked for the part.
        - Prefer plain single-food rows over mixes, salads, soups and unprepared/dry mixes, \
        unless the name asks for one.
        - Meat substitutes ("meatless", "vegetarian", "imitation") are NOT the real food.
        - Rows marked [Branded, …] are specific packaged products from one manufacturer. \
        Choose a Branded row ONLY when the food name names a brand or a specific commercial \
        product (Oreo, Clif Bar, Chobani vanilla Greek yogurt), or the note above says the \
        item is packaged. For generic foods (grilled chicken breast, steamed rice, banana) \
        prefer the non-Branded rows even when a Branded row shares the words. Row order is \
        not a recommendation.

        If NO candidate is a reasonable match for this food, answer -1 — that is better \
        than a wrong food.

        Answer with ONLY JSON: {"index": <number>}
        """
    }

    /// The three outcomes must stay distinct: a model that says "none of these"
    /// is telling us the deterministic pick is wrong too, and keeping that pick
    /// would throw away the most useful answer the model gives. A model that is
    /// merely unreachable tells us nothing.
    enum Decision: Equatable {
        /// Use this candidate.
        case pick(Int)
        /// Explicit "-1": no candidate is this food. Drop the token pick as well
        /// and fall through to CoFID / the flagged estimate.
        case noMatch
        /// Call failed, unparseable, or nonsense index — keep the token pick.
        case unavailable
    }

    /// Extracts the decision from a Gemini response body. Static and
    /// data-in/data-out for unit testing.
    static func parseDecision(_ data: Data, candidateCount: Int) -> Decision {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.compactMap({ $0["text"] as? String }).first else {
            return .unavailable
        }
        return parseDecisionText(text, candidateCount: candidateCount)
    }

    /// Decision extraction from the model's raw text, tolerant of code fences
    /// and stray prose around the JSON.
    static func parseDecisionText(_ text: String, candidateCount: Int) -> Decision {
        let cleaned = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var value: Int?
        if let data = cleaned.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let i = obj["index"] as? Int { value = i }
            else if let d = obj["index"] as? Double { value = Int(d) }
            else if let s = obj["index"] as? String { value = Int(s) }
        }
        if value == nil {
            // Fall back to the first integer in the text ("index: 3", "-1").
            if let range = cleaned.range(of: "-?\\d+", options: .regularExpression) {
                value = Int(cleaned[range])
            }
        }
        guard let idx = value else { return .unavailable }
        if idx < 0 { return .noMatch }
        guard idx < candidateCount else { return .unavailable }
        return .pick(idx)
    }

    /// Asks the model to adjudicate. `.unavailable` on any failure or when no
    /// API key is configured, so the caller keeps its deterministic choice.
    func decide(foodName: String, candidates: [Candidate], brandContext: String? = nil) async -> Decision {
        guard !candidates.isEmpty else { return .unavailable }
        guard APIConfig.geminiAPIKey != "YOUR_GEMINI_KEY_HERE" else { return .unavailable }

        let requestBody: [String: Any] = [
            "contents": [["parts": [["text": Self.buildPrompt(foodName: foodName, candidates: candidates, brandContext: brandContext)]]]],
            "generationConfig": [
                "temperature": 0.0,
                // Text-only adjudication: a small answer, and gemini-3.x rejects
                // thinkingBudget 0, so "low" is the floor (see FoodIdentificationService).
                "maxOutputTokens": 2048,
                "thinkingConfig": ["thinkingLevel": "low"]
            ]
        ]

        guard let url = URL(string: "\(APIConfig.geminiBaseURL)?key=\(APIConfig.geminiAPIKey)"),
              let body = try? JSONSerialization.data(withJSONObject: requestBody) else { return .unavailable }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Lets the Google Cloud key be restricted to this iOS app.
        request.setValue(Bundle.main.bundleIdentifier ?? "", forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.httpBody = body
        request.timeoutInterval = 12   // never stall the results screen on this

        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            print("[Match] adjudication call failed for '\(foodName)' — keeping deterministic pick")
            return .unavailable
        }
        let decision = Self.parseDecision(data, candidateCount: candidates.count)
        switch decision {
        case .pick(let i):
            print("[Match] picked [\(i)] '\(candidates[i].description)' for '\(foodName)'")
        case .noMatch:
            print("[Match] no candidate is '\(foodName)' — falling back to CoFID/estimate")
        case .unavailable:
            print("[Match] no usable answer for '\(foodName)' — keeping deterministic pick")
        }
        return decision
    }
}
