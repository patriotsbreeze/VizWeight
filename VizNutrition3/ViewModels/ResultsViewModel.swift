import SwiftUI
import Combine

@MainActor
final class ResultsViewModel: ObservableObject {
    @Published var state: ResultsState = .idle
    @Published var foods: [FoodIdentification] = []
    @Published var components: [FoodComponentResult] = []
    @Published var totalMacros: MealMacros = .zero
    @Published var scaleWeightGrams: Double = 0

    private let nutritionService = NutritionService()
    private let bayesianOptimizer = BayesianOptimizer()
    private let analyzer = MealAnalyzer()

    func analyze(frame: CapturedFrame) {
        state = .identifyingFoods

        Task {
            do {
                self.state = .computingVolumes
                let components = try await analyzer.analyze(frame: frame)
                self.foods = components.map { $0.food }
                self.components = components
                self.state = .awaitingWeight
            } catch {
                self.state = .error(error.localizedDescription)
            }
        }
    }

    func calculateWithWeight(_ weightGrams: Double) {
        guard !components.isEmpty else { return }
        scaleWeightGrams = weightGrams
        state = .optimizing

        Task {
            let inputs: [OptimizationInput] = components.map { comp in
                let entry = comp.densityEntry
                return OptimizationInput(
                    foodName: comp.food.name,
                    volumeCM3: comp.volumeCM3,
                    densityPrior: entry?.density_mean ?? 0.9,
                    densityMin: entry?.density_min ?? 0.3,
                    densityMax: entry?.density_max ?? 1.5,
                    variance: entry?.variance ?? 0.15
                )
            }

            let results = bayesianOptimizer.optimize(
                inputs: inputs,
                targetWeightGrams: weightGrams
            )

            self.state = .fetchingNutrition

            var resolvedComponents: [FoodComponentResult] = []
            var totalMacros = MealMacros.zero

            for (i, result) in results.enumerated() {
                guard i < components.count else { continue }
                let food = components[i].food
                let nutrition: NutritionPer100g
                do {
                    nutrition = try await nutritionService.fetchNutrition(for: food.name)
                } catch {
                    nutrition = NutritionPer100g(
                        foodName: food.name,
                        calories: 150,
                        protein: 10,
                        carbohydrates: 15,
                        fat: 5,
                        fiber: 2
                    )
                }

                let macros = nutrition.scaled(toGrams: result.resolvedMassGrams)
                totalMacros = totalMacros + macros

                var comp = components[i]
                comp.resolvedMassGrams = result.resolvedMassGrams
                comp.adjustedDensity = result.adjustedDensity
                comp.nutrition = nutrition
                comp.macros = macros
                comp.volumeConfidenceLow = result.densityClamped
                resolvedComponents.append(comp)
            }

            self.components = resolvedComponents
            self.totalMacros = totalMacros
            self.state = .complete
        }
    }

    func reset() {
        state = .idle
        foods = []
        components = []
        totalMacros = .zero
        scaleWeightGrams = 0
    }
}

struct FoodComponentResult: Identifiable {
    let id = UUID()
    var food: FoodIdentification
    var volumeCM3: Double
    var densityEntry: DensityEntry?
    /// Compact volume-estimator diagnostic for on-device inspection.
    var volumeDebug: String = ""
    var resolvedMassGrams: Double = 0
    var adjustedDensity: Double = 0
    var nutrition: NutritionPer100g? = nil
    var macros: MealMacros? = nil
    /// Set when the scanned volume implied an out-of-range density and was
    /// clamped — the geometric volume for this item is low-confidence.
    var volumeConfidenceLow: Bool = false
}

enum ResultsState: Equatable {
    case idle
    case identifyingFoods
    case computingVolumes
    case awaitingWeight
    case optimizing
    case fetchingNutrition
    case complete
    case error(String)
}
