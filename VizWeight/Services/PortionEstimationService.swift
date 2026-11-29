import Foundation
import UIKit

/// One item's LLM portion estimate, aligned to the input items array by index
/// (index-keyed, not name-keyed — Gemini can return two items with the same name).
struct PortionEstimate {
    let index: Int
    let grams: Double
    let gramsLow: Double
    let gramsHigh: Double
}

struct GeminiPortionResponse: Decodable {
    let portions: [GeminiPortionItem]
}

struct GeminiPortionItem: Decodable {
    let index: Int?
    let name: String?
    let grams: Double?
    let gramsLow: Double?
    let gramsHigh: Double?

    private enum CodingKeys: String, CodingKey {
        case index, name, grams, gramsLow = "grams_low", gramsHigh = "grams_high"
    }
}

/// Photo-based portion-size estimation — the missing scale's stand-in for the
/// photo-only flow. A SEPARATE service from `FoodIdentificationService` on
/// purpose: the shared identify prompt must stay byte-identical so weighted-mode
/// identification behavior cannot shift. Called only from the no-scale path in
/// `ResultsViewModel.calculateWithoutWeight`.
final class PortionEstimationService {
    private let session = URLSession.shared

    private static let promptHeader = """
    You are a portion-size estimation expert. The foods in this image have already \
    been identified. Estimate the WEIGHT IN GRAMS of each listed item as served, \
    using visual cues: plate/utensil size, item dimensions relative to the plate, \
    typical serving sizes, and food type. Estimate the TOTAL mass of the item as \
    it sits on the plate, INCLUDING any inedible parts that are present: pits, \
    stones, peel, shells, and bones (e.g. a whole avocado includes its skin and \
    seed; bone-in ribs include the bone). Do not re-identify the foods; use the \
    names given.
    """

    private static let promptFooter = """
    For EACH listed item return a JSON object with:
    - "index": integer, the item number from the list above
    - "name": string, the name exactly as given
    - "grams": number, your best single estimate of the item's weight in grams
    - "grams_low" / "grams_high": numbers, a range you are ~90% confident contains the true weight

    Return ONLY a valid JSON object: {"portions": [{"index": 0, "name": "...", "grams": 150, "grams_low": 100, "grams_high": 220}, ...]} \
    with exactly one entry per listed item, in the listed order. No markdown, no explanation.
    """

    /// Returns one estimate per input item, nil where the model's answer was
    /// missing or invalid. Throws on network/API failure so the caller can fall
    /// back to geometry-only mass.
    func estimatePortions(image: UIImage, items: [FoodIdentification]) async throws -> [PortionEstimate?] {
        guard !items.isEmpty else { return [] }
        guard let jpegData = image.jpegData(compressionQuality: 0.8) else {
            throw FoodIDError.imageConversionFailed
        }

        if APIConfig.geminiAPIKey == "YOUR_GEMINI_KEY_HERE" {
            return mockEstimates(for: items)
        }

        let itemLines = items.enumerated().map { i, food -> String in
            let r = food.normalizedBoundingBox
            let bbox = [r.minY, r.minX, r.maxY, r.maxX].map { Int(($0 * 1000).rounded()) }
            return "\(i): \(food.name), bbox [\(bbox.map(String.init).joined(separator: ", "))]"
        }.joined(separator: "\n")
        let prompt = """
        \(Self.promptHeader)

        Items (bbox is [y1, x1, y2, x2] in 0-1000 image coordinates):
        \(itemLines)

        \(Self.promptFooter)
        """

        let requestBody: [String: Any] = [
            "contents": [
                [
                    "parts": [
                        ["text": prompt],
                        ["inline_data": ["mime_type": "image/jpeg", "data": jpegData.base64EncodedString()]]
                    ]
                ]
            ],
            "generationConfig": [
                "temperature": 0.1,
                // Same lesson as food ID: thinking is billed against the output
                // budget; portion numbers need no chain-of-thought. gemini-3.x
                // rejects thinkingBudget 0 outright (400 INVALID_ARGUMENT), so
                // "low" is the floor.
                "maxOutputTokens": 4096,
                "thinkingConfig": ["thinkingLevel": "low"]
            ]
        ]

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

        let maxAttempts = 2
        for attempt in 1...maxAttempts {
            do {
                let (data, response) = try await session.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 {
                    return try Self.parsePortionResponse(data, itemCount: items.count, itemNames: items.map(\.name))
                }
                let body = String(data: data, encoding: .utf8) ?? "(no body)"
                print("[Portion] Gemini \(code): \(body)")
                if code >= 500, attempt < maxAttempts {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    print("[Portion] retrying after \(code)…")
                    continue
                }
                throw FoodIDError.apiError(statusCode: code, body: body)
            } catch let error as URLError where error.code == .timedOut && attempt < maxAttempts {
                print("[Portion] request timed out — retrying…")
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        throw FoodIDError.apiError(statusCode: 0, body: "retries exhausted")
    }

    /// Parses the Gemini body into per-item slots. Static and data-in/data-out
    /// for unit testing. Alignment: by `index` when valid, else by first
    /// case-insensitive unclaimed name match; entries with absurd grams
    /// (outside 1–3000 g) or an inverted range are dropped (nil slot).
    static func parsePortionResponse(_ data: Data, itemCount: Int, itemNames: [String]) throws -> [PortionEstimate?] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]],
              let text = parts.compactMap({ $0["text"] as? String }).first else {
            print("[Portion] Unparseable response: \(String(data: data, encoding: .utf8)?.prefix(400) ?? "")")
            throw FoodIDError.parseError
        }

        let cleanedText = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let jsonData = cleanedText.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(GeminiPortionResponse.self, from: jsonData) else {
            print("[Portion] JSON decode failed for: \(cleanedText.prefix(400))")
            throw FoodIDError.parseError
        }

        var slots = [PortionEstimate?](repeating: nil, count: itemCount)
        var claimed = [Bool](repeating: false, count: itemCount)
        for item in parsed.portions {
            guard let grams = item.grams, grams >= 1, grams <= 3000 else { continue }
            let low = item.gramsLow ?? grams
            let high = item.gramsHigh ?? grams
            guard low <= high else { continue }

            var slot: Int? = nil
            if let idx = item.index, idx >= 0, idx < itemCount, !claimed[idx] {
                slot = idx
            } else if let name = item.name {
                // First UNCLAIMED matching name — duplicate-named items
                // ("two fried eggs") must each land in their own slot.
                slot = itemNames.enumerated().first {
                    !claimed[$0.offset] && $0.element.caseInsensitiveCompare(name) == .orderedSame
                }?.offset
            }
            guard let idx = slot else { continue }
            claimed[idx] = true
            slots[idx] = PortionEstimate(index: idx, grams: grams, gramsLow: low, gramsHigh: high)
        }
        return slots
    }

    private func mockEstimates(for items: [FoodIdentification]) -> [PortionEstimate?] {
        items.enumerated().map { i, _ in
            PortionEstimate(index: i, grams: 120, gramsLow: 80, gramsHigh: 180)
        }
    }
}
