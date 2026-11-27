import Foundation
import UIKit

/// Counts the pieces of a countable label serving ("3 COOKIES", "2 slices")
/// visible on a plate photo, so a branded/label item's mass can come from
/// the label's grams-per-piece instead of volume × density. Runs ONLY on
/// plates with an anchored item (see `ConsumedViewModel.compute()`), once per
/// frame; the user corrects the count with the pieces stepper afterwards.
///
/// Built over `GeminiClient` like the other provenance-era services: the
/// hand-rolled identify/portion clients are validation-pinned and stay
/// untouched.
final class PieceCountService {
    /// One item to count. `servingCount` is the label's own count ("3" for
    /// "3 COOKIES") — the offline mock returns it so the stepper is reachable
    /// on the sentinel key.
    struct Item {
        let name: String
        let unit: String
        let bbox: CGRect
        let servingCount: Double
    }

    private let client = GeminiClient()

    private static let promptHeader = """
    You are counting food pieces. The foods in this image have already been identified; \
    do not re-identify them. For EACH listed item, count how many whole <unit>s of that item \
    are visible on the plate, in the region given by its bounding box. Count a clearly \
    partial piece as 0.5. Answer 0 when none of that item is visible.
    """

    private static let promptFooter = """
    Return ONLY a valid JSON object: {"counts": [{"index": 0, "name": "...", "count": 6}, ...]} \
    with exactly one entry per listed item, in the listed order, where "index" is the item \
    number from the list, "name" is the name exactly as given, and "count" is a number. \
    No markdown, no explanation.
    """

    /// The prompt for one frame. Bbox lines use the same [y1, x1, y2, x2]
    /// 0–1000 convention as the portion prompt so the two calls describe the
    /// plate identically.
    static func buildPrompt(items: [Item]) -> String {
        let itemLines = items.enumerated().map { i, item -> String in
            let r = item.bbox
            let bbox = [r.minY, r.minX, r.maxY, r.maxX].map { Int(($0 * 1000).rounded()) }
            let serving = ServingSize.formatQuantity(item.servingCount, unit: item.unit)
            let units = ServingSize.inflect(item.unit, plural: true)
            let servingUnits = ServingSize.inflect(item.unit, plural: serving.value != 1)
            return "\(i): \(item.name), count in \(units) (one label serving = \(serving.text) \(servingUnits)), bbox [\(bbox.map(String.init).joined(separator: ", "))]"
        }.joined(separator: "\n")
        return """
        \(promptHeader)

        Items (bbox is [y1, x1, y2, x2] in 0-1000 image coordinates):
        \(itemLines)

        \(promptFooter)
        """
    }

    /// Per-item counts aligned to `items`, nil where the answer was missing
    /// or invalid. Alignment mirrors the portion parser: by `index` when
    /// valid and unclaimed, else by the first unclaimed case-insensitive name.
    /// Accepts finite counts in 0…500 and rounds to the nearest half; prose
    /// or an unparseable body yields all nil. Never throws — a failed count
    /// simply leaves the item un-anchored.
    static func parseResponse(_ body: Data, itemCount: Int, itemNames: [String]) -> [Double?] {
        var slots = [Double?](repeating: nil, count: itemCount)
        guard let text = GeminiClient.responseText(in: body),
              let obj = GeminiClient.jsonObject(in: text),
              let entries = obj["counts"] as? [[String: Any]] else {
            print("[PieceCount] unparseable reply: \(String(data: body, encoding: .utf8)?.prefix(300) ?? "")")
            return slots
        }
        var claimed = [Bool](repeating: false, count: itemCount)
        for entry in entries {
            guard let raw = GeminiClient.number(entry["count"]), raw.isFinite, raw >= 0, raw <= 500 else { continue }
            let count = (raw * 2).rounded() / 2

            var slot: Int? = nil
            if let idx = GeminiClient.number(entry["index"]).map({ Int($0) }), idx >= 0, idx < itemCount, !claimed[idx] {
                slot = idx
            } else if let name = entry["name"] as? String {
                slot = itemNames.enumerated().first {
                    !claimed[$0.offset] && $0.element.caseInsensitiveCompare(name) == .orderedSame
                }?.offset
            }
            guard let idx = slot else { continue }
            claimed[idx] = true
            slots[idx] = count
        }
        return slots
    }

    /// Counts every item on one frame. On the sentinel key returns each
    /// item's own serving count (deterministic mock, like the portion
    /// service's 120 g), so the anchored path is exercisable offline. Any
    /// failure → all nil. Short budget on purpose: this call sits on the
    /// results critical path beside the portion call.
    func count(image: UIImage, items: [Item]) async -> [Double?] {
        guard !items.isEmpty else { return [] }
        if !GeminiClient.isConfigured {
            return items.map { $0.servingCount }
        }
        guard let jpeg = NutritionLabelService.jpegForUpload(image) else {
            print("[PieceCount] image conversion failed")
            return [Double?](repeating: nil, count: items.count)
        }
        var options = GeminiClient.Options()
        options.temperature = 0
        options.maxOutputTokens = 1024
        options.timeout = 15
        options.attempts = 1
        do {
            let body = try await client.generate(prompt: Self.buildPrompt(items: items), imageJPEG: jpeg, options: options)
            return Self.parseResponse(body, itemCount: items.count, itemNames: items.map(\.name))
        } catch {
            print("[PieceCount] failed: \(error.localizedDescription)")
            return [Double?](repeating: nil, count: items.count)
        }
    }
}
