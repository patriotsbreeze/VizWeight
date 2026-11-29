import Foundation
import UIKit

struct GeminiFoodResponse: Decodable {
    let items: [GeminiFoodItem]
}

struct GeminiFoodItem: Decodable {
    let name: String
    let bbox: [Double]
    let isGranular: Bool?
    let alternatives: [String]?
    let inedibleParts: Bool?
    let isPackaged: Bool?
    let brandCandidates: [String]?

    private enum CodingKeys: String, CodingKey {
        case name, bbox, isGranular = "is_granular", alternatives,
             inedibleParts = "inedible_parts", isPackaged = "is_packaged",
             brandCandidates = "brand_candidates"
    }
}

final class FoodIdentificationService {
    private let session = URLSession.shared

    private let systemPrompt = """
    You are a precise food identification system. Analyze the food image and identify all distinct food items on the plate or in the bowl.

    For EACH food item you identify, return a JSON object with:
    - "name": string, your single best guess for the specific food name. ALWAYS include the cooking/preparation state when discernible (e.g., "grilled chicken breast", "steamed white rice", "raw spinach", "fried egg"). Cooked and raw versions of the same food differ ~3x in calories, so state it.
    - "bbox": array of 4 integers [y1, x1, y2, x2] representing the bounding box in coordinates from 0 to 1000
    - "is_granular": boolean, true for loose/granular/porous foods (rice, pasta, salad, beans, nuts), false for solid items (meat, cheese, bread)
    - "alternatives": array of 2-3 strings, the next most likely food names for this same item (also with prep state), best guess first, EXCLUDING the one already in "name". These let the user correct a misidentification. If you are certain, still give the closest visually-plausible alternatives.
    - "inedible_parts": boolean, true ONLY when the item as shown includes parts that will not be eaten: fruit still in its peel (whole banana, whole orange, unpeeled lychee), fruit with its pit/stone present (whole avocado, cherries with pits, whole mango), egg in its shell, bone-in meat (ribs, wings, chops, rack of lamb, whole fish), shell-on nuts or shellfish, corn on the cob. False for flesh-only servings: sliced or peeled fruit, boneless meat, shelled nuts, fried or scrambled eggs. If unsure, use false.
    - "is_packaged": boolean, true when the item is a commercial packaged or branded product: shown in or beside its packaging (wrapper, cup, tub, box, bottle, can, visible label), or a distinctive branded product recognisable by shape or markings (an Oreo, a Clif Bar, a Pop-Tart). False for home-cooked dishes and unbranded whole foods (a banana, grilled chicken, a bowl of rice). If unsure, use false.
    - "brand_candidates": array of 0-3 strings, ONLY when is_packaged is true or brand text is legible: the most likely brand + product names, most specific first, reading visible packaging text verbatim when you can (e.g. "Chobani Plain Nonfat Greek Yogurt", "Fage Total 0% Greek Yogurt"). Empty array otherwise. Never guess a brand for an unbranded whole food.

    Return ONLY a valid JSON object with a top-level "items" array containing each food item. No markdown, no explanation.

    Example: {"items": [{"name": "grilled chicken breast", "bbox": [100, 200, 600, 700], "is_granular": false, "alternatives": ["grilled turkey breast", "roasted pork loin"], "inedible_parts": false, "is_packaged": false, "brand_candidates": []}, {"name": "plain greek yogurt", "bbox": [100, 700, 600, 950], "is_granular": false, "alternatives": ["vanilla greek yogurt", "sour cream"], "inedible_parts": false, "is_packaged": true, "brand_candidates": ["Chobani Plain Nonfat Greek Yogurt", "Fage Total 0% Greek Yogurt"]}]}
    """

    func identify(image: UIImage) async throws -> [FoodIdentification] {
        guard let jpegData = image.jpegData(compressionQuality: 0.8) else {
            throw FoodIDError.imageConversionFailed
        }
        let base64 = jpegData.base64EncodedString()

        let requestBody: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": systemPrompt],
                        ["inline_data": ["mime_type": "image/jpeg", "data": base64]]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.1,
                // Gemini 3.x flash "thinks" by default, and the hidden reasoning
                // is billed against maxOutputTokens. On a real plate photo the
                // thinking alone exhausted the old 1024 budget, leaving no tokens
                // for the answer (finishReason MAX_TOKENS) → empty body → parse
                // failure. Food ID needs no chain-of-thought, so hold thinking to
                // the floor and give the answer plenty of room. thinkingBudget 0
                // is REJECTED by gemini-3.x ("400 INVALID_ARGUMENT") — the 3.x
                // models cannot switch thinking off; thinkingLevel "low" is the
                // supported minimum.
                "maxOutputTokens": 4096,
                "thinkingConfig": ["thinkingLevel": "low"]
            ]
        ]

        if APIConfig.geminiAPIKey == "YOUR_GEMINI_KEY_HERE" {
            return mockFoodIdentifications()
        }

        let url = URL(string: "\(APIConfig.geminiBaseURL)?key=\(APIConfig.geminiAPIKey)")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Lets the Google Cloud key be restricted to this iOS app.
        request.setValue(Bundle.main.bundleIdentifier ?? "", forHTTPHeaderField: "X-Ios-Bundle-Identifier")
        request.httpBody = try JSONSerialization.data(withJSONObject: requestBody)
        // 30 s, not the 60 s default: with the one retry below a stalled
        // connection would otherwise hold the screen for about two minutes.
        request.timeoutInterval = 30

        // One retry on transient failures (5xx "high demand", request timeout) —
        // a real scan died mid-flow on a momentary Gemini 503.
        let maxAttempts = 2
        for attempt in 1...maxAttempts {
            do {
                let (data, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0

                if code == 200 {
                    return try parseGeminiResponse(data)
                }
                let body = String(data: data, encoding: .utf8) ?? "(no body)"
                print("[FoodID] Gemini \(code): \(body)")
                if code >= 500, attempt < maxAttempts {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    print("[FoodID] retrying after \(code)…")
                    continue
                }
                throw FoodIDError.apiError(statusCode: code, body: body)
            } catch let error as URLError where error.code == .timedOut && attempt < maxAttempts {
                print("[FoodID] request timed out — retrying…")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        throw FoodIDError.apiError(statusCode: 0, body: "retries exhausted")
    }

    private func parseGeminiResponse(_ data: Data) throws -> [FoodIdentification] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              // A thinking model can return a reasoning part before the answer;
              // take the first part that actually carries text.
              let text = parts.compactMap({ $0["text"] as? String }).first else {
            print("[FoodID] Unparseable response: \(String(data: data, encoding: .utf8)?.prefix(400) ?? "")")
            throw FoodIDError.parseError
        }

        let cleanedText = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let jsonData = cleanedText.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GeminiFoodResponse.self, from: jsonData) else {
            // Surface the bad payload instead of silently returning canned
            // chicken+rice, which masks API/prompt failures as a real result.
            print("[FoodID] JSON decode failed for: \(cleanedText.prefix(400))")
            throw FoodIDError.parseError
        }

        return parsed.items.map { item in
            let bbox: CGRect
            if item.bbox.count == 4 {
                let y1 = item.bbox[0] / 1000.0
                let x1 = item.bbox[1] / 1000.0
                let y2 = item.bbox[2] / 1000.0
                let x2 = item.bbox[3] / 1000.0
                bbox = CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1)
            } else {
                bbox = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
            }
            let alternatives = (item.alternatives ?? []).filter {
                $0.caseInsensitiveCompare(item.name) != .orderedSame
            }
            // Brand candidates: trimmed, de-duplicated (case-insensitive), and
            // never a repeat of the generic name/alternatives.
            var seen = Set(([item.name] + alternatives).map { $0.lowercased() })
            let brandCandidates = (item.brandCandidates ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            return FoodIdentification(
                name: item.name,
                normalizedBoundingBox: bbox,
                isGranular: item.isGranular ?? false,
                alternatives: alternatives,
                hasInedibleParts: item.inedibleParts ?? false,
                // Legible brand text implies packaging even if the flag was missed.
                isPackaged: (item.isPackaged ?? false) || !brandCandidates.isEmpty,
                brandCandidates: brandCandidates
            )
        }
    }

    private func mockFoodIdentifications() -> [FoodIdentification] {
        [
            FoodIdentification(
                name: "grilled chicken breast",
                normalizedBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.4, height: 0.8),
                isGranular: false,
                confidence: 0.9,
                alternatives: ["grilled turkey breast", "roasted pork loin"]
            ),
            FoodIdentification(
                name: "white rice cooked",
                normalizedBoundingBox: CGRect(x: 0.5, y: 0.1, width: 0.4, height: 0.8),
                isGranular: true,
                confidence: 0.9,
                alternatives: ["cooked couscous", "steamed quinoa"]
            ),
            // Exercises the refuse discount end-to-end on the no-API-key path.
            FoodIdentification(
                name: "whole avocado",
                normalizedBoundingBox: CGRect(x: 0.3, y: 0.55, width: 0.3, height: 0.35),
                isGranular: false,
                confidence: 0.9,
                alternatives: ["green mango", "papaya"],
                hasInedibleParts: true
            ),
            // Exercises the "Branded product?" block and brand-aware lookup
            // on the no-API-key path.
            FoodIdentification(
                name: "plain greek yogurt",
                normalizedBoundingBox: CGRect(x: 0.6, y: 0.55, width: 0.3, height: 0.35),
                isGranular: false,
                confidence: 0.9,
                alternatives: ["vanilla greek yogurt", "sour cream"],
                isPackaged: true,
                brandCandidates: ["Chobani Plain Nonfat Greek Yogurt", "Fage Total 0% Greek Yogurt"]
            )
        ]
    }
}

enum FoodIDError: Error, LocalizedError {
    case imageConversionFailed
    case apiError(statusCode: Int, body: String = "")
    case parseError

    var errorDescription: String? {
        switch self {
        case .imageConversionFailed: return "Failed to convert image for upload"
        case .apiError(let code, let body):
            let snippet = body.prefix(200)
            return "Food ID API \(code)\(snippet.isEmpty ? "" : ": \(snippet)")"
        case .parseError: return "Failed to parse food identification response"
        }
    }
}
