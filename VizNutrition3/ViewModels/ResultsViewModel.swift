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

    /// Frame held between the identify and volume steps so volumes can be
    /// computed against the user-corrected foods.
    private var pendingFrame: CapturedFrame?

    /// Whether volume estimation should use the top+side estimator. Set by the
    /// caller from the scan quality before `identify`.
    var usesTopSide: Bool = false

    /// Step 1 (both quick and multi-view flows): identify foods and pause on
    /// `.confirmingFoods` so the user can correct labels before volumes and
    /// nutrition are computed. A misidentified food is the single largest
    /// error source, so no flow skips this step.
    func identify(frame: CapturedFrame) {
        state = .identifyingFoods
        pendingFrame = frame

        Task {
            do {
                let identified = try await analyzer.identify(frame: frame)
                self.foods = identified
                self.state = .confirmingFoods
            } catch {
                self.state = .error(error.localizedDescription)
            }
        }
    }

    /// Step 2: compute volumes for the user-confirmed foods.
    func confirmFoods(_ corrected: [FoodIdentification]) {
        // Valid from the confirm step, or from awaiting-weight when the user
        // re-opens the list to correct a label (volumes then recompute against
        // the corrected foods). Blocked while a compute is already in flight —
        // a double-tap / re-presented sheet was running the pipeline twice.
        switch state {
        case .confirmingFoods, .awaitingWeight:
            break
        default:
            print("[Results] confirmFoods ignored in state \(state)")
            return
        }
        guard let frame = pendingFrame else {
            state = .error("The scan was lost before analysis.")
            return
        }
        foods = corrected
        state = .computingVolumes

        Task {
            do {
                let components = try await analyzer.computeVolumes(frame: frame, foods: corrected, useTopSide: usesTopSide)
                self.components = components
                self.state = .awaitingWeight
            } catch {
                self.state = .error(error.localizedDescription)
            }
        }
    }

    /// Nutrition profile used for mass the optimizer attributes to hidden added
    /// fats (absorbed oil, dressing, butter). A midpoint between vinaigrette
    /// (~450 kcal/100g) and pure oil (884 kcal/100g), since the split is unknown.
    static let addedFatProfile = NutritionPer100g(
        foodName: "added fats/oils",
        calories: 600,
        protein: 0,
        carbohydrates: 2,
        fat: 65,
        fiber: 0,
        isEstimate: true
    )

    func calculateWithWeight(_ weightGrams: Double) {
        guard !components.isEmpty else { return }
        scaleWeightGrams = weightGrams
        state = .optimizing

        Task {
            let inputs: [OptimizationInput] = components.map { comp in
                let entry = comp.densityEntry
                // An unmeasured volume is a stand-in (mean of the measured
                // items) — triple its σ so the optimizer prefers flexing this
                // item rather than distorting well-measured ones.
                let baseSigma = entry?.variance ?? 0.15
                return OptimizationInput(
                    foodName: comp.food.name,
                    volumeCM3: comp.volumeCM3,
                    densityPrior: entry?.density_mean ?? 0.9,
                    densityMin: entry?.density_min ?? 0.3,
                    densityMax: entry?.density_max ?? 1.4,
                    densitySigma: comp.volumeMeasured ? baseSigma : baseSigma * 3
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
                let nutrition = await fetchNutritionOrEstimate(for: food.name)

                var comp = components[i]
                comp.resolvedMassGrams = result.resolvedMassGrams
                comp.adjustedDensity = result.adjustedDensity
                comp.nutrition = nutrition
                comp.volumeConfidenceLow = result.densityClamped || !comp.volumeMeasured

                // Hidden-fat attribution. When the scale forces this item's
                // density meaningfully above its prior, the physical reading is
                // "same volume, more mass" — absorbed oil / dressing / butter,
                // not a denser variant of the food. Model the item as
                // food (V·ρ_prior) + added fat (V·Δρ), and count the added-fat
                // grams at a fat-calorie profile instead of the food's own
                // kcal/g (45 g of vinaigrette is ~270 kcal, not 9 kcal of
                // "salad"). A ½σ deadband absorbs normal density variation, and
                // attribution needs a real measured volume — with a stand-in
                // volume the density delta is meaningless.
                let sigma = inputs[i].densitySigma
                let deltaRho = result.adjustedDensity - inputs[i].densityPrior
                var hiddenFatGrams = 0.0
                // Attribution requires a TRUSTWORTHY volume: measured, and the
                // resolved density inside the food's plausible band. When the
                // optimizer had to clamp/rescale (scan under-read the volume so
                // the scale weight implied an impossible density), the density
                // delta measures scan error, not oil — attributing it poured
                // hundreds of phantom "added fat" kcal onto plain fruit.
                if comp.volumeMeasured && !result.densityClamped {
                    let hiddenRho = max(0, deltaRho - 0.5 * sigma)
                    // Cap at half the item's mass: beyond that the "hidden
                    // ingredient" story is less likely than a bad volume.
                    hiddenFatGrams = min(hiddenRho * comp.volumeCM3, result.resolvedMassGrams * 0.5)
                }
                comp.hiddenFatGrams = hiddenFatGrams

                let foodGrams = result.resolvedMassGrams - hiddenFatGrams
                var macros = nutrition.scaled(toGrams: foodGrams)
                if hiddenFatGrams > 0 {
                    macros = macros + Self.addedFatProfile.scaled(toGrams: hiddenFatGrams)
                }
                comp.macros = macros
                totalMacros = totalMacros + macros
                resolvedComponents.append(comp)
            }

            self.components = resolvedComponents
            self.totalMacros = totalMacros
            self.state = .complete
        }
    }

    /// Photo-only flow (no scale): skip the Bayesian optimizer entirely — its
    /// hard sum constraint needs a weight — and take each item at its density
    /// prior: mass = ρ_mean × V. No hidden-fat attribution (that signal is the
    /// scale forcing density above the prior; here Δρ ≡ 0 by construction).
    /// `scaleWeightGrams` stays 0 so the UI knows no scale anchored the result.
    func calculateWithoutWeight() {
        guard case .awaitingWeight = state, !components.isEmpty else { return }
        state = .fetchingNutrition

        Task {
            var resolvedComponents: [FoodComponentResult] = []
            var totalMacros = MealMacros.zero

            for var comp in components {
                let rho = comp.densityEntry?.density_mean ?? 0.9
                comp.resolvedMassGrams = comp.volumeCM3 * rho
                comp.adjustedDensity = rho
                // No optimizer → no density-clamp signal; confidence is purely
                // whether the volume was actually measured.
                comp.volumeConfidenceLow = !comp.volumeMeasured
                comp.hiddenFatGrams = 0

                let nutrition = await fetchNutritionOrEstimate(for: comp.food.name)
                comp.nutrition = nutrition
                let macros = nutrition.scaled(toGrams: comp.resolvedMassGrams)
                comp.macros = macros
                totalMacros = totalMacros + macros
                resolvedComponents.append(comp)
            }

            self.components = resolvedComponents
            self.totalMacros = totalMacros
            self.state = .complete
        }
    }

    /// USDA fetch with the generic flagged-estimate fallback on network/API
    /// failure, so the UI never presents the guess as real data.
    private func fetchNutritionOrEstimate(for name: String) async -> NutritionPer100g {
        do {
            return try await nutritionService.fetchNutrition(for: name)
        } catch {
            return NutritionPer100g(
                foodName: name,
                calories: 150,
                protein: 10,
                carbohydrates: 15,
                fat: 5,
                fiber: 2,
                isEstimate: true
            )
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
    /// False when the scan produced too few points (or every estimator read ~0)
    /// and `volumeCM3` is a stand-in, not a measurement.
    var volumeMeasured: Bool = true
    var resolvedMassGrams: Double = 0
    var adjustedDensity: Double = 0
    var nutrition: NutritionPer100g? = nil
    var macros: MealMacros? = nil
    /// Set when the scanned volume implied an out-of-range density and was
    /// clamped, or the volume was never measured — this item's geometry is
    /// low-confidence.
    var volumeConfidenceLow: Bool = false
    /// Grams of this item's resolved mass attributed to hidden added fats
    /// (absorbed oil, dressing, butter) and counted at a fat-calorie profile.
    var hiddenFatGrams: Double = 0
}

enum ResultsState: Equatable {
    case idle
    case identifyingFoods
    case confirmingFoods
    case computingVolumes
    case awaitingWeight
    case optimizing
    case fetchingNutrition
    case complete
    case error(String)
}
