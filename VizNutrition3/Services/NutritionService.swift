import Foundation

struct USDASearchResponse: Decodable {
    let foods: [USDAFood]
}

struct USDAFood: Decodable {
    let fdcId: Int
    let description: String
    let dataType: String?
    let foodNutrients: [USDANutrient]
}

// Handles both FNDDS flat format and Foundation nested format
struct USDANutrient: Decodable {
    let resolvedNumber: String?
    let resolvedName: String?
    let resolvedValue: Double?
    let resolvedUnit: String?

    private enum CodingKeys: String, CodingKey {
        case nutrientId, nutrientName, nutrientNumber, value, unitName
        case nutrient, amount
    }

    private struct NestedNutrient: Decodable {
        let number: String?
        let name: String?
        let unitName: String?
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Foundation format: { "nutrient": { "number": "208", "name": "Energy", "unitName": "kcal" }, "amount": 61.0 }
        if let nested = try? c.decode(NestedNutrient.self, forKey: .nutrient) {
            resolvedNumber = nested.number
            resolvedName = nested.name
            resolvedUnit = nested.unitName
            resolvedValue = try? c.decode(Double.self, forKey: .amount)
        } else {
            // FNDDS format: { "nutrientNumber": "208", "nutrientName": "Energy", "unitName": "kcal", "value": 61.0 }
            resolvedNumber = try? c.decode(String.self, forKey: .nutrientNumber)
            resolvedName = try? c.decode(String.self, forKey: .nutrientName)
            resolvedUnit = try? c.decode(String.self, forKey: .unitName)
            resolvedValue = (try? c.decode(Double.self, forKey: .value))
                ?? (try? c.decode(Double.self, forKey: .amount))
        }
    }
}

/// One row of the bundled CoFID (McCance & Widdowson 2021) extraction.
struct CoFIDEntry: Decodable {
    let name: String
    let kcal: Double
    let protein: Double
    let carbs: Double
    let fat: Double
    let fiber: Double
}

final class NutritionService {
    private let session = URLSession.shared
    private var cache: [String: NutritionPer100g] = [:]

    /// CoFID lab-analyzed nutrition (~2,850 foods), bundled — the offline
    /// fallback tier between USDA and the hardcoded category guesses. Real
    /// measured data, so matches are NOT flagged as estimates.
    private lazy var cofidEntries: [CoFIDEntry] = {
        guard let url = Bundle.main.url(forResource: "CoFIDNutrition", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([CoFIDEntry].self, from: data) else { return [] }
        print("[Nutrition] loaded \(rows.count) CoFID entries")
        return rows
    }()

    init() {}

    /// Test-only: fixed CoFID list, no bundle.
    init(testCoFIDEntries: [CoFIDEntry]) {
        cofidEntries = testCoFIDEntries
    }

    /// Local CoFID match: head noun required, then prep-state fit, then token
    /// overlap. Nil when nothing mentions the food's head noun.
    func lookupCoFID(foodName: String) -> NutritionPer100g? {
        let heads = Self.headNouns(of: foodName)
        guard !heads.isEmpty else { return nil }
        let wantState = preparationIntent(of: foodName)
        let queryTokens = Set(foodName.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })

        var best: (entry: CoFIDEntry, score: Int)? = nil
        for entry in cofidEntries {
            let lower = entry.name.lowercased()
            guard heads.contains(where: { lower.contains($0) }) else { continue }
            let overlap = queryTokens.filter { lower.contains($0) }.count
            let prep = prepMismatchPenalty(want: wantState, description: entry.name)
            // Demote refuse-inclusive "…, weighed with skin and stone" rows so
            // a bare name ("lychee") ties toward the flesh-only row instead of
            // whichever sits first in the file. −5 < one overlap step (+10), so
            // an explicit "with skin" query can still reach them; the
            // RefuseAdjustment "weighed with" guard prevents double-counting.
            let ww = lower.contains("weighed with") ? 1 : 0
            let score = overlap * 10 - prep * 15 - ww * 5
            if best == nil || score > best!.score {
                best = (entry, score)
            }
        }
        guard let match = best?.entry else { return nil }
        print("[Nutrition] CoFID matched '\(match.name)' for '\(foodName)'")
        return NutritionPer100g(
            foodName: foodName,
            calories: match.kcal,
            protein: match.protein,
            carbohydrates: match.carbs,
            fat: match.fat,
            fiber: match.fiber,
            matchedDescription: "CoFID: \(match.name)"
        )
    }

    func fetchNutrition(for foodName: String) async throws -> NutritionPer100g {
        if let cached = cache[foodName.lowercased()] {
            return cached
        }

        var components = URLComponents(string: "\(APIConfig.usdaBaseURL)/foods/search")!
        components.queryItems = [
            URLQueryItem(name: "query", value: foodName),
            URLQueryItem(name: "api_key", value: APIConfig.usdaAPIKey),
            URLQueryItem(name: "pageSize", value: "10")
        ]
        let urlString = components.url?.absoluteString ?? ""

        guard let url = URL(string: urlString) else {
            throw NutritionError.invalidURL
        }

        // Offline / API failure → bundled CoFID before giving up: real lab
        // data beats both an error and a hardcoded guess.
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(from: url)
        } catch {
            if let cofid = lookupCoFID(foodName: foodName) {
                cache[foodName.lowercased()] = cofid
                return cofid
            }
            throw error
        }

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let cofid = lookupCoFID(foodName: foodName) {
                cache[foodName.lowercased()] = cofid
                return cofid
            }
            throw NutritionError.apiError(statusCode: code)
        }

        guard let decoded = try? JSONDecoder().decode(USDASearchResponse.self, from: data),
              !decoded.foods.isEmpty else {
            print("[Nutrition] USDA returned no foods for '\(foodName)' — trying CoFID")
            let fallback = lookupCoFID(foodName: foodName) ?? fallbackNutrition(for: foodName)
            cache[foodName.lowercased()] = fallback
            return fallback
        }

        guard let best = selectBestFood(from: decoded.foods, for: foodName) else {
            // No candidate even mentions the food's head noun — a real scan
            // matched "raw yellow mango" to "Onions, yellow, raw" because the
            // modifier tokens ("yellow", "raw") plus dataType priority outvoted
            // relevance. CoFID (real data) beats a flagged category guess,
            // which beats a confidently wrong food.
            print("[Nutrition] No USDA candidate contains head noun of '\(foodName)' — trying CoFID")
            let fallback = lookupCoFID(foodName: foodName) ?? fallbackNutrition(for: foodName)
            cache[foodName.lowercased()] = fallback
            return fallback
        }

        print("[Nutrition] Using '\(best.description)' (\(best.dataType ?? "?")) for '\(foodName)'")
        var nutrition = extractNutrition(from: best, name: foodName)
        nutrition.matchedDescription = best.description

        if nutrition.calories == 0 {
            print("[Nutrition] 0 kcal after parsing '\(best.description)' — using fallback")
            let fallback = fallbackNutrition(for: foodName)
            cache[foodName.lowercased()] = fallback
            return fallback
        }

        cache[foodName.lowercased()] = nutrition
        return nutrition
    }

    enum PrepState { case cooked, raw, neutral }

    /// Preparation/state and colour words excluded when picking a food name's
    /// head noun. Colours matter: "raw yellow mango" must never accept
    /// "Onions, yellow, raw" on the strength of "yellow" alone.
    private static let modifierWords: Set<String> = [
        "raw", "fresh", "cooked", "steamed", "grilled", "fried", "roasted",
        "boiled", "baked", "sliced", "diced", "chopped", "whole", "peeled",
        "yellow", "red", "green", "white", "brown", "black", "orange", "purple"
    ]

    /// Head nouns of an English food compound: the last non-modifier word is
    /// the head ("raw yellow MANGO"), plus the one before it so two-noun
    /// compounds ("CHICKEN BREAST") accept descriptions mentioning either.
    static func headNouns(of name: String) -> [String] {
        let all = name.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let content = all.filter { !modifierWords.contains($0) }
        // A name that is ONLY modifier words ("orange" the fruit) keeps its
        // literal tokens rather than filtering itself to nothing.
        let tokens = content.isEmpty ? all : content
        return Array(tokens.suffix(2)).reversed()
    }

    /// Picks the best USDA candidate for a query, or nil when no candidate's
    /// description contains the query's head noun — meaning USDA returned only
    /// unrelated foods and any pick would be confidently wrong.
    /// Ranking: head-noun presence ≫ prep-state match ≫ dataType ≫ USDA relevance.
    func selectBestFood(from foods: [USDAFood], for foodName: String) -> USDAFood? {
        guard !foods.isEmpty else { return nil }
        // Prefer Foundation > SR Legacy > Survey (FNDDS) > Branded — most accurate first
        let priority = ["Foundation", "SR Legacy", "Survey (FNDDS)", "Branded Food"]
        let wantState = preparationIntent(of: foodName)
        let heads = Self.headNouns(of: foodName)

        // 0 = description contains the primary head noun, 1 = contains the
        // secondary, 2 = neither. Substring containment so "Mangos" matches "mango".
        func headPenalty(_ description: String) -> Int {
            let lower = description.lowercased()
            for (i, head) in heads.enumerated() where lower.contains(head) { return i }
            return 2
        }

        let best = foods.enumerated().min { a, b in
            let aHead = headPenalty(a.element.description)
            let bHead = headPenalty(b.element.description)
            if aHead != bHead { return aHead < bHead }
            // Prep-state match (raw vs cooked) next — a mismatch is a ~3× calorie error.
            let aPenalty = prepMismatchPenalty(want: wantState, description: a.element.description)
            let bPenalty = prepMismatchPenalty(want: wantState, description: b.element.description)
            if aPenalty != bPenalty { return aPenalty < bPenalty }
            let ai = priority.firstIndex(of: a.element.dataType ?? "") ?? 99
            let bi = priority.firstIndex(of: b.element.dataType ?? "") ?? 99
            if ai != bi { return ai < bi }
            // USDA returns by relevance, so original index is the final tiebreak.
            return a.offset < b.offset
        }!.element

        return headPenalty(best.description) < 2 ? best : nil
    }

    /// Cooked-state keywords Gemini emits or USDA uses in descriptions.
    private static let cookedKeywords = [
        "cooked", "grilled", "steamed", "boiled", "roasted", "baked",
        "fried", "sauteed", "sautéed", "braised", "broiled", "poached", "stewed"
    ]
    private static let rawKeywords = ["raw", "uncooked", "fresh", "dried"]

    /// Infers whether a food name refers to a cooked or raw item.
    /// Internal (not private) so tests can exercise the ranking directly.
    func preparationIntent(of name: String) -> PrepState {
        let lower = name.lowercased()
        if Self.cookedKeywords.contains(where: lower.contains) { return .cooked }
        if Self.rawKeywords.contains(where: lower.contains) { return .raw }
        return .neutral
    }

    /// Penalty (lower = better) for a candidate description's prep state vs intent.
    /// A raw↔cooked mismatch is heavily penalised; a match is rewarded.
    func prepMismatchPenalty(want: PrepState, description: String) -> Int {
        guard want != .neutral else { return 1 }
        let lower = description.lowercased()
        let descCooked = Self.cookedKeywords.contains(where: lower.contains)
        let descRaw = Self.rawKeywords.contains(where: lower.contains)

        switch want {
        case .cooked:
            if descCooked { return 0 }   // match
            if descRaw { return 2 }      // mismatch
            return 1                     // unspecified
        case .raw:
            if descRaw { return 0 }
            if descCooked { return 2 }
            return 1
        case .neutral:
            return 1
        }
    }

    /// Internal (not private) so tests can verify kcal-vs-kJ selection.
    func extractNutrition(from food: USDAFood, name: String) -> NutritionPer100g {
        var calories = 0.0
        var protein = 0.0
        var carbs = 0.0
        var fat = 0.0
        var fiber = 0.0

        for nutrient in food.foodNutrients {
            let val = nutrient.resolvedValue ?? 0.0
            guard val > 0 else { continue }
            let numStr = nutrient.resolvedNumber ?? ""
            let nameStr = nutrient.resolvedName?.lowercased() ?? ""
            let unit = nutrient.resolvedUnit?.lowercased() ?? ""

            // Energy must be kcal. USDA reports Energy in both kcal (num 208) and
            // kJ (num 268) — both named "Energy" — plus Atwater variants (957/958,
            // kcal). Matching on name alone would let the kJ row (4.184× larger)
            // win if it appears first. Accept only the kcal number, or a name/unit
            // pair that is explicitly kcal; never a kJ row.
            let isKcalEnergy = numStr == "208" || numStr == "957" || numStr == "958"
                || (nameStr.contains("energy") && numStr != "268" && unit != "kj")
            if isKcalEnergy && unit != "kj" {
                if calories == 0 { calories = val }
            } else if numStr == "203" || nameStr.contains("protein") {
                if protein == 0 { protein = val }
            } else if numStr == "205" || nameStr.contains("carbohydrate") {
                if carbs == 0 { carbs = val }
            } else if numStr == "204" || nameStr.contains("total lipid") || (nameStr.contains("fat") && !nameStr.contains("fatty")) {
                if fat == 0 { fat = val }
            } else if numStr == "291" || nameStr.contains("fiber") {
                if fiber == 0 { fiber = val }
            }
        }

        if calories == 0 {
            calories = protein * 4 + carbs * 4 + fat * 9
        }

        return NutritionPer100g(
            foodName: name,
            calories: calories,
            protein: protein,
            carbohydrates: carbs,
            fat: fat,
            fiber: fiber,
            fdcId: food.fdcId
        )
    }

    /// Hardcoded category guesses, always flagged `isEstimate` so the UI can
    /// show the user this row is a guess, never silently passed off as data.
    func fallbackNutrition(for foodName: String) -> NutritionPer100g {
        let lower = foodName.lowercased()

        if lower.contains("chicken") || lower.contains("turkey") {
            return NutritionPer100g(foodName: foodName, calories: 165, protein: 31, carbohydrates: 0, fat: 3.6, fiber: 0, isEstimate: true)
        }
        if lower.contains("salmon") || lower.contains("fish") {
            return NutritionPer100g(foodName: foodName, calories: 208, protein: 20, carbohydrates: 0, fat: 13, fiber: 0, isEstimate: true)
        }
        if lower.contains("beef") || lower.contains("steak") {
            return NutritionPer100g(foodName: foodName, calories: 250, protein: 26, carbohydrates: 0, fat: 15, fiber: 0, isEstimate: true)
        }
        if lower.contains("rice") {
            return NutritionPer100g(foodName: foodName, calories: 130, protein: 2.7, carbohydrates: 28, fat: 0.3, fiber: 0.4, isEstimate: true)
        }
        if lower.contains("pasta") || lower.contains("noodle") {
            return NutritionPer100g(foodName: foodName, calories: 158, protein: 5.8, carbohydrates: 31, fat: 0.9, fiber: 1.8, isEstimate: true)
        }
        if lower.contains("salad") || lower.contains("lettuce") || lower.contains("green") {
            return NutritionPer100g(foodName: foodName, calories: 20, protein: 1.5, carbohydrates: 3, fat: 0.3, fiber: 2, isEstimate: true)
        }
        if lower.contains("potato") {
            return NutritionPer100g(foodName: foodName, calories: 93, protein: 2, carbohydrates: 21, fat: 0.1, fiber: 2.1, isEstimate: true)
        }
        if lower.contains("bread") {
            return NutritionPer100g(foodName: foodName, calories: 265, protein: 9, carbohydrates: 49, fat: 3.2, fiber: 2.7, isEstimate: true)
        }
        if lower.contains("egg") {
            return NutritionPer100g(foodName: foodName, calories: 155, protein: 13, carbohydrates: 1.1, fat: 11, fiber: 0, isEstimate: true)
        }
        return NutritionPer100g(foodName: foodName, calories: 150, protein: 8, carbohydrates: 18, fat: 5, fiber: 2, isEstimate: true)
    }
}

enum NutritionError: Error, LocalizedError {
    case invalidURL
    case apiError(statusCode: Int)
    case noData

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid USDA API URL"
        case .apiError(let code): return "USDA API error \(code)"
        case .noData: return "No nutrition data found"
        }
    }
}
