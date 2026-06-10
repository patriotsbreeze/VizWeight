import Foundation

final class DensityDatabaseService {
    static let shared = DensityDatabaseService()

    private var entries: [DensityEntry] = []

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
        return fallbackEntry(for: foodName)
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
