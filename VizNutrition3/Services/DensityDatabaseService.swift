import Foundation

private struct USDASearchResult: Decodable {
    let foods: [USDASearchItem]
    struct USDASearchItem: Decodable {
        let fdcId: Int
        let dataType: String?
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

final class DensityDatabaseService {
    static let shared = DensityDatabaseService()

    private var entries: [DensityEntry] = []
    private var usdaCache: [String: DensityEntry] = [:]
    private let session = URLSession.shared

    private static let cupML = 236.588
    private static let tablespoonML = 14.787
    private static let teaspoonML = 4.929

    private init() {
        loadDatabase()
    }

    private func loadDatabase() {
        guard let url = Bundle.main.url(forResource: "FoodDensityDatabase", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([DensityEntry].self, from: data)
        else {
            return
        }
        entries = decoded
    }

    func lookup(foodName: String) -> DensityEntry? {
        let lower = foodName.lowercased()
        if let direct = entries.first(where: { $0.name.lowercased() == lower }) {
            return direct
        }
        for entry in entries {
            if entry.name.lowercased().contains(lower) || lower.contains(entry.name.lowercased()) {
                return entry
            }
            if let aliases = entry.aliases {
                for alias in aliases {
                    if alias.lowercased() == lower || lower.contains(alias.lowercased()) {
                        return entry
                    }
                }
            }
        }
        return nil
    }

    func lookupFromUSDA(foodName: String) async -> DensityEntry? {
        let key = foodName.lowercased()
        if let cached = usdaCache[key] { return cached }

        guard let fdcId = await searchUSDA(foodName: foodName) else {
            print("[Density] USDA search miss for '\(foodName)'")
            return nil
        }

        guard let density = await fetchDensity(fdcId: fdcId, foodName: foodName) else {
            print("[Density] No volumetric portion for fdcId \(fdcId) '\(foodName)'")
            return nil
        }

        let variance = density * 0.08
        let entry = DensityEntry(
            name: foodName,
            density_mean: density,
            density_min: density * 0.85,
            density_max: density * 1.15,
            variance: variance,
            algorithm: density < 0.6 ? "chbs" : "voxel"
        )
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
              let first = result.foods.first else { return nil }
        return first.fdcId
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

    private func fallbackEntry(for name: String) -> DensityEntry {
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
