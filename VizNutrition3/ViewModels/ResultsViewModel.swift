import SwiftUI
import Combine

@MainActor
final class ResultsViewModel: ObservableObject {
    @Published var state: ResultsState = .idle
    @Published var foods: [FoodIdentification] = []
    @Published var components: [FoodComponentResult] = []
    @Published var totalMacros: MealMacros = .zero
    @Published var scaleWeightGrams: Double = 0

    private let foodIDService = FoodIdentificationService()
    private let nutritionService = NutritionService()
    private let densityDB = DensityDatabaseService.shared
    private let bayesianOptimizer = BayesianOptimizer()
    private let voxelGrid = VoxelGrid()
    private let chbs = ConvexHullBySlices()

    func analyze(frame: CapturedFrame) {
        state = .identifyingFoods

        Task {
            do {
                let identified = try await foodIDService.identify(image: frame.rgbImage)
                self.foods = identified

                let processor = PointCloudProcessor()
                let imageSize = CGSize(
                    width: frame.rgbImage.size.width,
                    height: frame.rgbImage.size.height
                )
                let segments = processor.buildSegments(
                    from: frame.pointCloud,
                    foods: identified,
                    camera: frame.camera,
                    imageSize: imageSize
                )

                self.state = .computingVolumes
                var volumeMap: [String: Double] = [:]
                for segment in segments {
                    let densityEntry = densityDB.lookup(foodName: segment.food.name)
                    let useChbs = densityEntry?.algorithm == "chbs" || segment.food.isGranular
                    let volume: Double
                    if useChbs {
                        volume = chbs.computeVolume(from: segment.pointCloud)
                    } else {
                        volume = voxelGrid.computeVolume(from: segment.pointCloud)
                    }
                    volumeMap[segment.food.name] = max(volume, 0.1)
                }

                self.state = .awaitingWeight
                self.components = identified.map { food in
                    let volume = volumeMap[food.name] ?? 1.0
                    let entry = densityDB.lookup(foodName: food.name)
                    return FoodComponentResult(
                        food: food,
                        volumeCM3: volume,
                        densityEntry: entry
                    )
                }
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
    var resolvedMassGrams: Double = 0
    var adjustedDensity: Double = 0
    var nutrition: NutritionPer100g? = nil
    var macros: MealMacros? = nil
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
