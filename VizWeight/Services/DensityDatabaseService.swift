import Foundation

private struct USDASearchResult: Decodable {
    let foods: [USDASearchItem]
    struct USDASearchItem: Decodable {
        let fdcId: Int
        let dataType: String?
        let description: String?
    }
}

private struct USDAFoodDetail: Decodable {
    let foodPortions: [USDAFoodPortion]?
}

private struct USDAFoodPortion: Decodable {
    let gramWeight: Double
    let amount: Double
    let modifier: String?
    let measureUnit: MeasureUnit?
    struct MeasureUnit: Decodable {
        let name: String?
        let abbreviation: String?
    }
}

private struct AquaCalcSearchResult: Decodable {
    let items: [AquaCalcItem]
}

private struct AquaCalcItem: Decodable {
    let slug: String
    let name: String
}

private struct AquaCalcDensityResult: Decodable {
    let density: AquaCalcDensity
    struct AquaCalcDensity: Decodable {
        let value: Double
        let unit: String?
    }
}

/// One row of the bundled FAO/INFOODS density extraction (name + g/mL).
private struct FAODensityRow: Decodable {
    let name: String
    let density: Double
}

final class DensityDatabaseService {
    static let shared = DensityDatabaseService()

    private var entries: [DensityEntry] = []
    /// FAO/INFOODS Density Database v2.0 (622 measured densities), bundled as
    /// JSON — the offline tier between the curated list and the network APIs.
    private var faoEntries: [DensityEntry] = []
    // Inner optional caches misses too, so a food that has no remote density
    // isn't re-queried over the network on every scan.
    private var usdaCache: [String: DensityEntry?] = [:]
    private var aquaCalcCache: [String: DensityEntry?] = [:]
    private let session = URLSession.shared

    private static let cupML = 236.588
    private static let tablespoonML = 14.787
    private static let teaspoonML = 4.929

    private init() {
        loadDatabase()
    }

    /// Test-only: build a service over fixed entry lists (no bundle, no network).
    init(testEntries: [DensityEntry], testFAOEntries: [DensityEntry] = []) {
        entries = testEntries
        faoEntries = testFAOEntries
    }

    private func loadDatabase() {
        if let url = Bundle.main.url(forResource: "FoodDensityDatabase", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([DensityEntry].self, from: data) {
            entries = decoded
        }
        if let url = Bundle.main.url(forResource: "FAODensityDatabase", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let rows = try? JSONDecoder().decode([FAODensityRow].self, from: data) {
            faoEntries = rows
                .filter { Self.isPlausibleFoodDensity($0.density) }
                .map { Self.makeEntry(name: $0.name, density: $0.density) }
            print("[Density] loaded \(faoEntries.count) FAO/INFOODS entries")
        }
    }

    /// Preparation/state words that describe *how* a food is cooked rather than
    /// *what* it is. Kept as match tokens (cooked vs raw differ in density) but
    /// excluded when picking the head noun.
    private static let stateWords: Set<String> = [
        "raw", "fresh", "cooked", "steamed", "grilled", "fried", "roasted",
        "boiled", "baked", "sliced", "diced", "chopped", "whole", "peeled"
    ]

    private func tokenize(_ s: String) -> [String] {
        s.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Matches an identified food name to a density entry by **token overlap**,
    /// not substring containment. Substring matching is order-dependent and
    /// collides badly — "grape tomato" contains "grape", so the old code returned
    /// the *grapes* density. Token matching treats "grape" and "tomato" as
    /// separate words, and an English compound's head noun is its last
    /// non-state word ("grape TOMATO", "white RICE cooked"), so a head-noun hit
    /// is weighted above incidental modifier matches.
    func lookup(foodName: String) -> DensityEntry? {
        match(foodName, in: entries)
    }

    /// Second local tier: FAO/INFOODS measured densities. A head-noun hit is
    /// REQUIRED here (unlike the curated list, whose aliases are hand-vetted):
    /// 622 machine-extracted names contain plenty of modifier-word collisions.
    func lookupFAO(foodName: String) -> DensityEntry? {
        guard let hit = match(foodName, in: faoEntries, requireHeadNoun: true) else { return nil }
        print("[Density] FAO/INFOODS \(String(format: "%.3f", hit.density_mean)) g/cm³ for '\(foodName)' via '\(hit.name)'")
        return hit
    }

    private func match(_ foodName: String, in list: [DensityEntry], requireHeadNoun: Bool = false) -> DensityEntry? {
        let lower = foodName.lowercased()
        if let direct = list.first(where: { $0.name.lowercased() == lower }) {
            return direct
        }

        let queryTokens = tokenize(lower)
        guard !queryTokens.isEmpty else { return nil }
        let head = queryTokens.last(where: { !Self.stateWords.contains($0) }) ?? queryTokens.last

        var bestEntry: DensityEntry?
        var bestScore = 0
        var bestLength = 0
        for entry in list {
            let terms: [String] = [entry.name] + (entry.aliases ?? [])
            for term in terms {
                let termTokens = Set(tokenize(term))
                var overlap = 0
                for t in queryTokens where termTokens.contains(t) { overlap += 1 }
                if overlap == 0 { continue }
                // Head-noun match dominates; ties break on more shared tokens,
                // then on the more specific (longer) term.
                let headHit = (head != nil && termTokens.contains(head!))
                if requireHeadNoun && !headHit { continue }
                let score = (headHit ? 100 : 0) + overlap
                let length = term.count
                let better = score > bestScore || (score == bestScore && length > bestLength)
                if bestEntry == nil || better {
                    bestEntry = entry
                    bestScore = score
                    bestLength = length
                }
            }
        }
        return bestEntry
    }

    /// Real foods sit in a narrow density band (water ≈ 1.0). Anything outside
    /// this is a bad API parse (wrong unit, wrong food, UPC junk) and must be
    /// rejected rather than fed into mass = volume × density.
    static func isPlausibleFoodDensity(_ d: Double) -> Bool {
        d >= 0.1 && d <= 1.4
    }

    /// Builds a density prior around a single measured/derived density (g/cm³).
    /// σ = 8% of the mean, consistent with the ±15% (≈ ±2σ) min/max band.
    static func makeEntry(name: String, density: Double) -> DensityEntry {
        DensityEntry(
            name: name,
            density_mean: density,
            density_min: density * 0.85,
            density_max: density * 1.15,
            variance: density * 0.08,
            algorithm: density < 0.6 ? "chbs" : "voxel"
        )
    }

    // MARK: - Aqua-Calc (measured densities, g/cm³)

    func lookupFromAquaCalc(foodName: String) async -> DensityEntry? {
        let key = foodName.lowercased()
        if let cached = aquaCalcCache[key] { return cached }

        guard let slug = await searchAquaCalc(foodName: foodName) else {
            print("[Density] Aqua-Calc search miss for '\(foodName)'")
            aquaCalcCache[key] = DensityEntry?.none
            return nil
        }
        guard let density = await fetchAquaCalcDensity(slug: slug) else {
            print("[Density] Aqua-Calc no density for slug '\(slug)'")
            aquaCalcCache[key] = DensityEntry?.none
            return nil
        }
        guard Self.isPlausibleFoodDensity(density) else {
            print("[Density] Aqua-Calc implausible \(String(format: "%.3f", density)) g/cm³ for '\(foodName)' — rejected")
            aquaCalcCache[key] = DensityEntry?.none
            return nil
        }

        let entry = Self.makeEntry(name: foodName, density: density)
        aquaCalcCache[key] = entry
        print("[Density] Aqua-Calc \(String(format: "%.3f", density)) g/cm³ for '\(foodName)' via '\(slug)'")
        return entry
    }

    /// Picks the most relevant slug: Aqua-Calc search is alphabetical substring,
    /// so re-rank by query-token overlap, preferring generic (non-UPC) entries.
    private func searchAquaCalc(foodName: String) async -> String? {
        var comps = URLComponents(string: "\(APIConfig.aquaCalcBaseURL)/foods")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: foodName),
            URLQueryItem(name: "pageSize", value: "50")
        ]
        guard let url = comps.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue(APIConfig.aquaCalcHost, forHTTPHeaderField: "x-rapidapi-host")
        request.setValue(APIConfig.aquaCalcKey, forHTTPHeaderField: "x-rapidapi-key")

        guard let (data, _) = try? await session.data(for: request),
              let result = try? JSONDecoder().decode(AquaCalcSearchResult.self, from: data),
              !result.items.isEmpty else { return nil }

        // Head-noun gate: the candidate must mention the food's head noun, not
        // just share a modifier. "Yellow mango" matched a yellow-MUSTARD UPC on
        // the strength of "yellow" alone and got mustard's density (real scan).
        let heads = NutritionService.headNouns(of: foodName)
        let candidates = result.items.filter { item in
            let n = item.name.lowercased()
            return heads.contains(where: { n.contains($0) })
        }
        guard !candidates.isEmpty else { return nil }

        let tokens = foodName.lowercased().split(separator: " ").map(String.init)
        let best = candidates.max { a, b in
            score(a, tokens: tokens) < score(b, tokens: tokens)
        }
        guard let best, score(best, tokens: tokens).0 > 0 else { return nil }
        return best.slug
    }

    /// Ranking key: (token matches, is generic, name brevity). Higher is better.
    private func score(_ item: AquaCalcItem, tokens: [String]) -> (Int, Int, Int) {
        let name = item.name.lowercased()
        let matches = tokens.filter { name.contains($0) }.count
        let isGeneric = name.contains("upc") ? 0 : 1
        let brevity = -name.count
        return (matches, isGeneric, brevity)
    }

    private func fetchAquaCalcDensity(slug: String) async -> Double? {
        guard let url = URL(string: "\(APIConfig.aquaCalcBaseURL)/foods/\(slug)/density") else { return nil }
        var request = URLRequest(url: url)
        request.setValue(APIConfig.aquaCalcHost, forHTTPHeaderField: "x-rapidapi-host")
        request.setValue(APIConfig.aquaCalcKey, forHTTPHeaderField: "x-rapidapi-key")

        guard let (data, _) = try? await session.data(for: request),
              let result = try? JSONDecoder().decode(AquaCalcDensityResult.self, from: data),
              result.density.value > 0 else { return nil }
        return result.density.value
    }

    // MARK: - USDA (density derived from cup/spoon portions)

    func lookupFromUSDA(foodName: String) async -> DensityEntry? {
        let key = foodName.lowercased()
        if let cached = usdaCache[key] { return cached }

        guard let fdcId = await searchUSDA(foodName: foodName) else {
            print("[Density] USDA search miss for '\(foodName)'")
            usdaCache[key] = DensityEntry?.none
            return nil
        }

        guard let density = await fetchDensity(fdcId: fdcId, foodName: foodName) else {
            print("[Density] No volumetric portion for fdcId \(fdcId) '\(foodName)'")
            usdaCache[key] = DensityEntry?.none
            return nil
        }
        guard Self.isPlausibleFoodDensity(density) else {
            print("[Density] USDA implausible \(String(format: "%.3f", density)) g/cm³ for '\(foodName)' — rejected")
            usdaCache[key] = DensityEntry?.none
            return nil
        }

        let entry = Self.makeEntry(name: foodName, density: density)
        usdaCache[key] = entry
        print("[Density] USDA derived \(String(format: "%.3f", density)) g/cm³ for '\(foodName)'")
        return entry
    }

    private func searchUSDA(foodName: String) async -> Int? {
        var comps = URLComponents(string: "\(APIConfig.usdaBaseURL)/foods/search")!
        comps.queryItems = [
            URLQueryItem(name: "query", value: foodName),
            URLQueryItem(name: "api_key", value: APIConfig.usdaAPIKey),
            URLQueryItem(name: "pageSize", value: "5"),
            URLQueryItem(name: "dataType", value: "SR Legacy,Foundation,Survey (FNDDS)")
        ]
        guard let url = comps.url,
              let (data, _) = try? await session.data(from: url),
              let result = try? JSONDecoder().decode(USDASearchResult.self, from: data),
              !result.foods.isEmpty else { return nil }
        // Head-noun gate (same as Aqua-Calc): never derive a density from a
        // food that only shares a modifier word with the query.
        let heads = NutritionService.headNouns(of: foodName)
        let first = result.foods.first { item in
            let d = (item.description ?? "").lowercased()
            return heads.contains(where: { d.contains($0) })
        }
        return first?.fdcId
    }

    private func fetchDensity(fdcId: Int, foodName: String) async -> Double? {
        guard let url = URL(string: "\(APIConfig.usdaBaseURL)/food/\(fdcId)?api_key=\(APIConfig.usdaAPIKey)"),
              let (data, _) = try? await session.data(from: url),
              let detail = try? JSONDecoder().decode(USDAFoodDetail.self, from: data),
              let portions = detail.foodPortions, !portions.isEmpty else { return nil }

        for portion in portions {
            let modLower = (portion.modifier ?? "").lowercased()
            let unitName = (portion.measureUnit?.name ?? "").lowercased()
            let unitAbbr = (portion.measureUnit?.abbreviation ?? "").lowercased()

            let unitML: Double?
            if modLower.contains("cup") || unitName.contains("cup") || unitAbbr.contains("cup") {
                unitML = Self.cupML * portion.amount
            } else if modLower.contains("tablespoon") || unitName.contains("tablespoon") || unitAbbr == "tbsp" {
                unitML = Self.tablespoonML * portion.amount
            } else if modLower.contains("teaspoon") || unitName.contains("teaspoon") || unitAbbr == "tsp" {
                unitML = Self.teaspoonML * portion.amount
            } else {
                unitML = nil
            }

            if let ml = unitML, ml > 0 {
                return portion.gramWeight / ml
            }
        }
        return nil
    }

    /// Category-keyword prior used when the local DB and both remote sources
    /// miss. Wide bounds and a large σ tell the optimizer this item's density
    /// is mostly unknown, so it absorbs weight discrepancy first.
    func fallbackEntry(for name: String) -> DensityEntry {
        let lower = name.lowercased()
        if lower.contains("salad") || lower.contains("green") || lower.contains("leaf") {
            return DensityEntry(name: name, density_mean: 0.25, density_min: 0.10, density_max: 0.65, variance: 0.18, algorithm: "chbs")
        }
        if lower.contains("soup") || lower.contains("broth") || lower.contains("liquid") {
            return DensityEntry(name: name, density_mean: 1.02, density_min: 0.98, density_max: 1.10, variance: 0.04, algorithm: "voxel")
        }
        if lower.contains("meat") || lower.contains("fish") || lower.contains("protein") {
            return DensityEntry(name: name, density_mean: 1.02, density_min: 0.92, density_max: 1.12, variance: 0.05, algorithm: "voxel")
        }
        if lower.contains("rice") || lower.contains("grain") || lower.contains("cereal") {
            return DensityEntry(name: name, density_mean: 0.75, density_min: 0.60, density_max: 0.90, variance: 0.07, algorithm: "chbs")
        }
        return DensityEntry(name: name, density_mean: 0.90, density_min: 0.50, density_max: 1.20, variance: 0.15, algorithm: "chbs")
    }
}
