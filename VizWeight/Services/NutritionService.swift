import Foundation

struct USDASearchResponse: Decodable {
    let foods: [USDAFood]
}

/// FDC `dataType` filter values, spelled exactly as the API expects them.
enum USDADataType: String, CaseIterable {
    case foundation = "Foundation"
    case srLegacy = "SR Legacy"
    case fndds = "Survey (FNDDS)"
    /// Manufacturer-submitted packaged products — the app's "Brand Database".
    case branded = "Branded"

    /// The generic (non-branded) tiers the original pipeline ranks over.
    static let generic: [USDADataType] = [.foundation, .srLegacy, .fndds]
}

struct USDAFood: Decodable {
    let fdcId: Int
    let description: String
    let dataType: String?
    let foodNutrients: [USDANutrient]
    // Branded Foods fields. Absent on generic rows and on legacy fixtures —
    // synthesized Decodable leaves them nil rather than failing.
    let brandOwner: String?
    let brandName: String?
    let gtinUpc: String?
    let servingSize: Double?
    let servingSizeUnit: String?
    let householdServingFullText: String?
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
    /// Adjudicates the USDA candidate list; see FoodMatchService. Never the sole
    /// source of a match — it only reorders candidates USDA already returned.
    private let matchService = FoodMatchService()
    /// Web-search fallback (Gemini Google Search grounding). Consulted only
    /// when neither the Brand Database nor the USDA generic rows line up with
    /// the name — see `fetchNutrition`.
    private let webSearch = WebNutritionSearchService()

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
            matchedDescription: "CoFID: \(match.name)",
            source: .cofid
        )
    }

    /// One FDC `/foods/search` call. `dataTypes` nil means no filter (FDC's
    /// default — all four types). Throws on transport failure and non-200 so
    /// each caller picks its own fallback; an empty array is a legitimate
    /// "nothing matched" answer, and an undecodable body reads as empty too.
    func searchUSDA(query: String, dataTypes: [USDADataType]?, pageSize: Int = 10) async throws -> [USDAFood] {
        var components = URLComponents(string: "\(APIConfig.usdaBaseURL)/foods/search")!
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "api_key", value: APIConfig.usdaAPIKey),
            URLQueryItem(name: "pageSize", value: String(pageSize))
        ]
        if let dataTypes, !dataTypes.isEmpty {
            items.append(URLQueryItem(name: "dataType", value: dataTypes.map(\.rawValue).joined(separator: ",")))
        }
        components.queryItems = items
        guard let url = components.url else { throw NutritionError.invalidURL }

        let (data, response) = try await session.data(from: url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw NutritionError.apiError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        guard let decoded = try? JSONDecoder().decode(USDASearchResponse.self, from: data) else {
            return []
        }
        return decoded.foods
    }

    // MARK: - Brand-aware resolution

    /// One USDA row in the merged candidate list, tagged with its tier so the
    /// chosen profile gets the right `NutritionSource`.
    struct MergedCandidate {
        let food: USDAFood
        let isBranded: Bool
    }

    static func cacheKey(_ foodName: String, hint: BrandHint) -> String {
        "\(foodName.lowercased())|\(hint.cacheKey)"
    }

    /// Resolves a food name to a per-100 g profile.
    ///
    /// Order: Brand Database (USDA Branded) when the query is brand-aware →
    /// USDA generic rows → web search when neither database lines up with the
    /// name → CoFID → flagged estimate. "Brand first" is gated by
    /// `brandSignal`, so a generic food ("grilled chicken breast") never sees a
    /// Branded row and resolves exactly as it did before brands existed.
    ///
    /// - Parameter hint: what the confirm screen knows about the item — the
    ///   user tapped a brand, the identifier saw packaging, or nothing.
    func fetchNutrition(for foodName: String, hint: BrandHint = .none) async throws -> NutritionPer100g {
        let key = Self.cacheKey(foodName, hint: hint)
        if let cached = cache[key] {
            return cached
        }

        // Two legs in parallel: the generic tiers the ranker was built for, and
        // the Branded tier a brand-aware query may prefer. The generic leg's
        // transport/HTTP failure keeps the original fallback (CoFID, else
        // throw — the caller substitutes its flagged estimate); a Branded-leg
        // failure only costs brand candidates.
        // A user-named brand goes into the Branded query itself — FDC ranks
        // "plain greek yogurt" by the generic words and may return no Chobani
        // row at all unless the brand is part of the search text.
        let brandedQuery = hint.brandName.map { "\($0) \(foodName)" } ?? foodName
        async let brandedLeg: [USDAFood] = (try? await self.searchUSDA(query: brandedQuery, dataTypes: [.branded])) ?? []
        let generic: [USDAFood]
        do {
            generic = try await searchUSDA(query: foodName, dataTypes: USDADataType.generic)
        } catch {
            // Offline / API failure → bundled CoFID before giving up: real lab
            // data beats both an error and a hardcoded guess.
            if let cofid = lookupCoFID(foodName: foodName) {
                cache[key] = cofid
                return cofid
            }
            throw error
        }
        let branded = await brandedLeg

        // Neither database knows the name at all → web search before CoFID.
        if generic.isEmpty && branded.isEmpty {
            print("[Nutrition] USDA returned no foods for '\(foodName)' — trying web search, then CoFID")
            let fallback = await webSearchOrLocalFallback(for: foodName, hint: hint)
            cache[key] = fallback
            return fallback
        }

        let brandFirst = Self.brandSignal(query: foodName, hint: hint, branded: branded, generic: generic)
        let merged = Self.mergeCandidates(generic: generic, branded: branded, brandFirst: brandFirst, query: foodName)

        // Token ranking first: offline, deterministic, and the answer whenever
        // the LLM is unavailable or unsure. With an explicit brand the Branded
        // rows are ranked by brand+name overlap. When the query itself names a
        // brand ("oreo cookies") the best Branded row wins if it covers at
        // least two query words (the brand and the food) — otherwise the
        // generic ranker would hand "oreo cookies" to a generic cookie row
        // whenever the adjudicator is unavailable. Else the generic ranker runs
        // unchanged, with a Branded row only as the stand-in when it finds
        // nothing and the query is brand-aware.
        let queryWant = Set(Self.tokens(of: foodName)).subtracting(Self.connectiveWords)
        let deterministic: MergedCandidate?
        if case .brand(let brand) = hint,
           let row = selectBestBranded(from: branded, for: foodName, brand: brand) {
            deterministic = MergedCandidate(food: row, isBranded: true)
        } else if brandFirst, hint.brandName == nil,
                  let top = merged.first(where: { $0.isBranded }),
                  Self.brandOverlap(top.food, queryWant) >= 2 {
            deterministic = top
        } else if let row = selectBestFood(from: generic, for: foodName) {
            deterministic = MergedCandidate(food: row, isBranded: false)
        } else if brandFirst, let row = merged.first(where: { $0.isBranded }) {
            deterministic = row
        } else {
            deterministic = nil
        }

        // Then let the model adjudicate the same (merged) candidate list. Token
        // matching cannot know that "Korean fried chicken" is chicken and not
        // "Peppers, sweet, red", or that galbi is a beef short rib; those
        // regional/compound names are where the calorie error is largest. The
        // model only ever picks FROM these candidates; any failure keeps the
        // deterministic choice, while an explicit "none of these" discards it.
        let decision = await matchService.decide(
            foodName: foodName,
            candidates: merged.map { c in
                FoodMatchService.Candidate(
                    description: c.food.description,
                    dataType: c.food.dataType ?? "?",
                    kcalPer100g: extractNutrition(from: c.food, name: foodName).calories,
                    brand: c.isBranded
                        ? BrandedFood.displayBrand(brandName: c.food.brandName, brandOwner: c.food.brandOwner)
                        : nil)
            },
            brandContext: Self.brandContext(for: hint))

        let chosen: MergedCandidate?
        switch decision {
        case .pick(let i):    chosen = i < merged.count ? merged[i] : deterministic
        // "None of these" also condemns the token pick: on real scans the ranker
        // confidently returned "Peppers, sweet, red" for Korean fried chicken and
        // soy vermicelli for rice vermicelli, and the model rejected both. A
        // flagged estimate beats a confident wrong food.
        case .noMatch:        chosen = nil
        case .unavailable:    chosen = deterministic
        }

        guard let best = chosen else {
            // No candidate even mentions the food's head noun, and the model
            // rejected them too — a real scan matched "raw yellow mango" to
            // "Onions, yellow, raw" because the modifier tokens ("yellow",
            // "raw") plus dataType priority outvoted relevance. The databases
            // do not line up with the name: web search (cited, Atwater-checked)
            // beats CoFID's crude matcher, CoFID (real data) beats a flagged
            // category guess, and all three beat a confidently wrong food.
            print("[Nutrition] No USDA candidate matches '\(foodName)' — trying web search, then CoFID")
            let fallback = await webSearchOrLocalFallback(for: foodName, hint: hint)
            cache[key] = fallback
            return fallback
        }

        print("[Nutrition] Using '\(best.food.description)' (\(best.food.dataType ?? "?")) for '\(foodName)'")
        let nutrition = profile(from: best, name: foodName)

        // A parsed row at 0 kcal is a broken row — except a Branded product
        // that really has no energy (water, diet soda, black coffee). That
        // exemption needs evidence: the row must actually carry an Energy
        // nutrient, or a nutrient-less row would pass as a 0 kcal food.
        let reportedEnergy = best.food.foodNutrients.contains {
            $0.resolvedNumber == "208" || $0.resolvedName?.lowercased().contains("energy") == true
        }
        let zeroEnergyProduct = best.isBranded && reportedEnergy
            && nutrition.protein + nutrition.carbohydrates + nutrition.fat < 1
        if nutrition.calories == 0 && !zeroEnergyProduct {
            print("[Nutrition] 0 kcal after parsing '\(best.food.description)' — using fallback")
            let fallback = fallbackNutrition(for: foodName)
            cache[key] = fallback
            return fallback
        }

        cache[key] = nutrition
        return nutrition
    }

    /// The tail of the chain once the databases have failed to line up.
    private func webSearchOrLocalFallback(for foodName: String, hint: BrandHint) async -> NutritionPer100g {
        if let web = await webSearch.search(foodName: foodName, hint: hint) {
            return web.nutrition
        }
        return lookupCoFID(foodName: foodName) ?? fallbackNutrition(for: foodName)
    }

    /// Per-100 g profile for a chosen candidate, tagged with its tier.
    func profile(from candidate: MergedCandidate, name: String) -> NutritionPer100g {
        var n = extractNutrition(from: candidate.food, name: name)
        n.matchedDescription = candidate.food.description
        if candidate.isBranded {
            n.source = .brandDB
            n.sourceDetail = BrandedFood.displayBrand(brandName: candidate.food.brandName,
                                                     brandOwner: candidate.food.brandOwner)
        } else {
            n.source = .usda
        }
        return n
    }

    /// Whether Branded rows should be offered, and ranked first, for this query.
    ///
    /// An explicit hint decides outright. Otherwise the query must contain a
    /// *brand* word: a token from the Branded results' brand owner/name that
    /// does not also appear in any generic description ("CHICKEN OF THE SEA"
    /// must not fire on "grilled chicken breast"; "oreo", "chobani" survive)
    /// and is not a preparation, colour, cut or category word.
    static func brandSignal(query: String, hint: BrandHint, branded: [USDAFood], generic: [USDAFood]) -> Bool {
        switch hint {
        case .brand, .packaged: return true
        case .none: break
        }
        guard !branded.isEmpty else { return false }
        var brandWords = branded.reduce(into: Set<String>()) { $0.formUnion(BrandedFoodService.brandTokens($1)) }
        for row in generic { brandWords.subtract(tokens(of: row.description)) }
        brandWords.subtract(modifierWords)
        brandWords.subtract(prepFormWords)
        brandWords.subtract(connectiveWords)
        brandWords.subtract(categoryWords)
        brandWords.subtract(cutWords)
        return tokens(of: query).contains { q in
            q.count >= 3 && brandWords.contains(where: { stemEqual($0, q) })
        }
    }

    /// Singular/plural-tolerant equality ("oreo" ~ "oreos").
    static func stemEqual(_ a: String, _ b: String) -> Bool {
        a == b || a + "s" == b || b + "s" == a
    }

    /// The candidate list the adjudicator sees. Without a brand signal it is
    /// the generic list exactly as before (Branded rows excluded, so generic
    /// foods resolve byte-identically). With one, the five Branded rows that
    /// best overlap the query come first, then the top five generic rows.
    static func mergeCandidates(generic: [USDAFood], branded: [USDAFood], brandFirst: Bool, query: String) -> [MergedCandidate] {
        guard brandFirst else {
            return generic.map { MergedCandidate(food: $0, isBranded: false) }
        }
        let want = Set(tokens(of: query)).subtracting(connectiveWords)
        let ranked = branded.enumerated().sorted { a, b in
            let oa = brandOverlap(a.element, want)
            let ob = brandOverlap(b.element, want)
            return oa != ob ? oa > ob : a.offset < b.offset
        }.map(\.element)
        return ranked.prefix(5).map { MergedCandidate(food: $0, isBranded: true) }
            + generic.prefix(5).map { MergedCandidate(food: $0, isBranded: false) }
    }

    /// How many query tokens a Branded row's brand + description covers.
    static func brandOverlap(_ row: USDAFood, _ want: Set<String>) -> Int {
        let have = BrandedFoodService.brandTokens(row).union(tokens(of: row.description))
        return want.filter { w in have.contains(where: { stemEqual($0, w) }) }.count
    }

    /// Deterministic Branded pick when the user named a brand: the row whose
    /// brand + description covers the most of "brand + food name". Nil when
    /// nothing overlaps, so the generic ranker gets its turn.
    func selectBestBranded(from branded: [USDAFood], for foodName: String, brand: String) -> USDAFood? {
        let want = Set(Self.tokens(of: brand + " " + foodName)).subtracting(Self.connectiveWords)
        let brandWant = Set(Self.tokens(of: brand)).subtracting(BrandedFoodService.corporateStopwords)
        var best: (row: USDAFood, overlap: Int)? = nil
        for row in branded {
            // The row must actually be this brand — food-word overlap alone
            // would hand a Chobani request to a Fage row.
            let rowBrand = BrandedFoodService.brandTokens(row)
            guard brandWant.isEmpty || rowBrand.contains(where: { t in brandWant.contains { Self.stemEqual($0, t) } }) else {
                continue
            }
            let overlap = Self.brandOverlap(row, want)
            if overlap > 0, best == nil || overlap > best!.overlap {
                best = (row, overlap)
            }
        }
        return best?.row
    }

    /// Note for the adjudicator prompt describing the brand hint.
    static func brandContext(for hint: BrandHint) -> String? {
        switch hint {
        case .none:
            return nil
        case .packaged:
            return "Note: the scanner saw this item in commercial packaging, so a Branded row may be the right one."
        case .brand(let b):
            return "Note: the user identified this as the branded product \"\(b)\"."
        }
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

    /// More preparation/form words. Kept out of head-noun selection: a real scan
    /// matched "broiled galbi" to "Clams, baked or BROILED" because "broiled"
    /// became the head noun.
    private static let prepFormWords: Set<String> = [
        "broiled", "seared", "sauteed", "sautéed", "braised", "poached", "stewed",
        "pan", "air", "deep", "stir", "oven", "home", "freshly", "toasted",
        "smoked", "sashimi", "nigiri", "sushi"
    ]

    /// Cut/portion words. These are never the food itself — "baked salmon
    /// FILLET" is salmon, and treating "fillet" as the head noun matched it to
    /// "Chicken fillet, grilled".
    private static let cutWords: Set<String> = [
        "fillet", "fillets", "filet", "breast", "tender", "tenders", "rack",
        "chop", "chops", "loin", "cutlet", "steak", "strip", "strips", "bite",
        "bites", "piece", "pieces", "slice", "slices", "half", "halves",
        "stick", "sticks"
    ]

    /// Grammar glue. "whole kiwi WITH SKIN" otherwise yields head nouns
    /// ["skin", "with"] and matches anything mentioning skin.
    private static let connectiveWords: Set<String> = [
        "with", "and", "of", "in", "on", "the", "a", "an", "x2", "x3",
        "combined", "style"
    ]

    /// The candidate describes a *part* of the named food (egg WHITE) — a large
    /// silent error, since the part's macros differ wildly from the whole.
    private static let subPartWords = [
        "yolk", "juice", "peel", "rind", "flour", "powder", "concentrate", "paste"
    ]

    /// The candidate is a different product built around the food ("Rice and
    /// vermicelli MIX", "Broccoli RAAB").
    private static let unwantedWords = [
        "raab", "meatless", "vegetarian", "imitation", "substitute", "mix",
        "salad", "sandwich", "soup", "baby food", "infant", "canned",
        "dehydrated", "sun dried", "unprepared", "flavor", "flavored", "pilaf",
        "seeds", "sprouted", "sprouts"
    ]

    /// USDA descriptions read "Category, detail, detail". A leading noun outside
    /// this set that the query never mentioned means a different food entirely
    /// ("RICE, fried, with chicken" for a chicken query).
    private static let categoryWords: Set<String> = [
        "fish", "beef", "pork", "lamb", "veal", "chicken", "turkey", "game",
        "snacks", "cereals", "soup", "sauce", "nuts", "seeds", "spices", "fast",
        "restaurant", "babyfood", "beverages", "candies", "sweets", "milk",
        "cheese", "yogurt", "bread", "egg", "eggs", "fruit", "vegetables",
        "crustaceans", "mollusks"
    ]

    /// Words meaning "not prepared" that USDA uses instead of "raw".
    private static let dryWords = ["unprepared", "dry", "dehydrated", "uncooked"]

    static func tokens(of s: String) -> [String] {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Head nouns of an English food compound: the last word that is not a
    /// modifier, preparation, cut or connective ("raw yellow MANGO", "baked
    /// SALMON fillet"), plus the one before it so two-noun compounds still
    /// accept descriptions mentioning either.
    static func headNouns(of name: String) -> [String] {
        let all = tokens(of: name)
        let content = all.filter {
            !modifierWords.contains($0) && !prepFormWords.contains($0)
                && !cutWords.contains($0) && !connectiveWords.contains($0)
        }
        // A name that is ONLY such words ("orange" the fruit, or a bare cut like
        // "rack") keeps its literal tokens rather than filtering itself to nothing.
        let tokens = content.isEmpty ? all : content
        return Array(tokens.suffix(2)).reversed()
    }

    /// Plural-tolerant containment: USDA's "Radishes" must match a query saying
    /// "radish", or the lead-noun check below fires on a correct candidate.
    private static func stemHit(_ word: String, in query: String) -> Bool {
        if query.contains(word) { return true }
        return tokens(of: query).contains {
            $0.count >= 4 && (word.hasPrefix($0) || $0.hasPrefix(word))
        }
    }

    /// How much this candidate drifts from the food that was asked for: it names
    /// a sub-part, is a different product, or leads with a different food.
    /// Internal so tests can pin the individual rules.
    static func noisePenalty(query: String, description: String) -> Int {
        let q = query.lowercased(), d = description.lowercased()
        var penalty = 0
        for w in subPartWords + unwantedWords where d.contains(w) && !q.contains(w) {
            penalty += 1
        }
        // "Egg, white, raw" — white is a sub-part only when comma-delimited,
        // so "white rice" and "white bread" are unaffected.
        if d.contains(", white") && !q.contains("white") { penalty += 1 }
        if let lead = tokens(of: d).first,
           !categoryWords.contains(lead), !stemHit(lead, in: q) {
            penalty += 1
        }
        return penalty
    }

    /// Picks the best USDA candidate for a query, or nil when no candidate's
    /// description contains the query's head noun — meaning USDA returned only
    /// unrelated foods and any pick would be confidently wrong.
    /// Ranking: head-noun presence ≫ prep-state match ≫ dataType ≫ USDA relevance.
    func selectBestFood(from foods: [USDAFood], for foodName: String) -> USDAFood? {
        guard !foods.isEmpty else { return nil }
        // Prefer Foundation > SR Legacy > Survey (FNDDS) > Branded — most accurate
        // first. FDC's dataType value for branded rows is "Branded" (the former
        // "Branded Food" string never matched, so those rows fell to 99 by luck).
        let priority = ["Foundation", "SR Legacy", "Survey (FNDDS)", "Branded"]
        let wantState = preparationIntent(of: foodName)
        let heads = Self.headNouns(of: foodName)

        // 0 = description contains the primary head noun, 1 = contains the
        // secondary, 2 = neither. Substring containment so "Mangos" matches "mango".
        func headPenalty(_ description: String) -> Int {
            let lower = description.lowercased()
            for (i, head) in heads.enumerated() where lower.contains(head) { return i }
            return 2
        }

        // Query tokens that carry meaning, used to reward the most specific
        // candidate: "raw ASIAN pear" must beat plain "Pears, raw, bartlett".
        let queryTokens = Set(Self.tokens(of: foodName)).subtracting(Self.modifierWords)
            .subtracting(Self.prepFormWords).subtracting(Self.connectiveWords)

        // Sort key, lowest wins. Noise folds INTO the head level (capped at 1)
        // so a noisy-but-correct food still outranks a clean WRONG food, while
        // a clean sibling of the same food wins ("Egg, whole" over "Egg, white").
        func rank(_ food: USDAFood, _ index: Int) -> (Int, Int, Int, Int, Int) {
            let d = food.description
            let head = headPenalty(d) + min(Self.noisePenalty(query: foodName, description: d), 1)
            let prep = prepMismatchPenalty(want: wantState, description: d)
            let specificity = -queryTokens.filter { d.lowercased().contains($0) }.count
            let dataType = priority.firstIndex(of: food.dataType ?? "") ?? 99
            // USDA returns by relevance, so original index is the final tiebreak.
            return (head, prep, specificity, dataType, index)
        }

        let best = foods.enumerated().min { rank($0.element, $0.offset) < rank($1.element, $1.offset) }!.element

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
        // "unprepared"/"dry" mean the food is not ready to eat — a dry-noodle
        // entry is ~3× the cooked value, so treat it as a raw-state description
        // even when the name also says something cooked-sounding.
        let descDry = Self.dryWords.contains(where: lower.contains)
        let descCooked = !descDry && Self.cookedKeywords.contains(where: lower.contains)
        let descRaw = descDry || Self.rawKeywords.contains(where: lower.contains)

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
