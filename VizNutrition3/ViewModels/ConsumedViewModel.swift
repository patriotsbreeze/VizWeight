import SwiftUI
import Combine

/// One identified food's consumed/served breakdown for the "calories consumed" mode.
struct ConsumedComponent: Identifiable {
    let id = UUID()
    let name: String
    let consumedMassGrams: Double
    let consumedMacros: MealMacros
    let servedMassGrams: Double
    let servedMacros: MealMacros
    let volumeBeforeCM3: Double
    let volumeAfterCM3: Double
}

@MainActor
final class ConsumedViewModel: ObservableObject {

    enum Step: Equatable {
        case scanBefore
        case identifyingBefore
        case confirmBefore
        case weighBefore
        case scanAfter
        case identifyingAfter
        case confirmAfter
        case weighAfter
        case computing
        case results
        case error(String)
    }

    @Published var step: Step = .scanBefore

    /// Multi-view mode gates whether each scan routes through a food-ID confirm
    /// step; quick mode skips it. Set by `ConsumedFlowView` before scanning.
    var quality: ScanQuality = .quick

    /// Foods awaiting user confirmation in the current confirm step.
    @Published var pendingFoods: [FoodIdentification] = []
    /// User-confirmed foods; when set, volumes are computed against these instead
    /// of re-identifying at compute time.
    private(set) var beforeFoods: [FoodIdentification]?
    private(set) var afterFoods: [FoodIdentification]?

    // Results
    @Published var consumedMassGrams: Double = 0
    @Published var consumedMacros: MealMacros = .zero
    @Published var servedMacros: MealMacros = .zero
    @Published var leftoverMacros: MealMacros = .zero
    @Published var components: [ConsumedComponent] = []
    /// True when per-food (before/after volume change) attribution was used; false = proportional fallback.
    @Published var usedHybrid: Bool = false

    // Captured inputs
    private(set) var beforeFrame: CapturedFrame?
    private(set) var afterFrame: CapturedFrame?
    private(set) var weightBeforeGrams: Double = 0
    private(set) var weightAfterGrams: Double = 0

    private let analyzer = MealAnalyzer()
    private let nutritionService = NutritionService()

    // MARK: - Flow advancement

    func setBeforeFrame(_ frame: CapturedFrame) {
        beforeFrame = frame
        // Every flow confirms foods — a misidentified item is the largest
        // single error source, so quick mode no longer skips the check.
        identify(frame: frame, into: .before)
    }

    func confirmBeforeFoods(_ foods: [FoodIdentification]) {
        beforeFoods = foods
        step = .weighBefore
    }

    func setBeforeWeight(_ grams: Double) {
        weightBeforeGrams = grams
        step = .scanAfter
    }

    func setAfterFrame(_ frame: CapturedFrame) {
        afterFrame = frame
        identify(frame: frame, into: .after)
    }

    func confirmAfterFoods(_ foods: [FoodIdentification]) {
        afterFoods = foods
        step = .weighAfter
    }

    private enum Phase { case before, after }

    /// Runs identification for a scan and pauses on the matching confirm step.
    private func identify(frame: CapturedFrame, into phase: Phase) {
        step = phase == .before ? .identifyingBefore : .identifyingAfter
        Task {
            do {
                let foods = try await analyzer.identify(frame: frame)
                self.pendingFoods = foods
                self.step = phase == .before ? .confirmBefore : .confirmAfter
            } catch {
                self.step = .error(error.localizedDescription)
            }
        }
    }

    func setAfterWeight(_ grams: Double) {
        weightAfterGrams = grams
        compute()
    }

    func reset() {
        step = .scanBefore
        beforeFrame = nil
        afterFrame = nil
        beforeFoods = nil
        afterFoods = nil
        pendingFoods = []
        weightBeforeGrams = 0
        weightAfterGrams = 0
        consumedMassGrams = 0
        consumedMacros = .zero
        servedMacros = .zero
        leftoverMacros = .zero
        components = []
        usedHybrid = false
    }

    // MARK: - Core computation

    func compute() {
        // Same plate both weigh-ins → plate cancels: consumed mass is the exact difference.
        let consumed = weightBeforeGrams - weightAfterGrams
        guard consumed > 0 else {
            step = .error("The 'after' weight must be less than the 'before' weight. Re-weigh with the same plate.")
            return
        }
        guard let beforeFrame else {
            step = .error("Missing the before-meal scan.")
            return
        }
        consumedMassGrams = consumed
        step = .computing

        let beforeFoods = self.beforeFoods
        let afterFoods = self.afterFoods

        Task {
            do {
                // Use the user-confirmed foods when captured; otherwise identify
                // from scratch. The estimator choice follows the scan quality —
                // the top+side estimator is only valid on a two-view cloud, so a
                // quick single-view scan must not route through it.
                let useTopSide = self.quality.usesTopSide
                let before: [FoodComponentResult]
                if let beforeFoods {
                    before = try await analyzer.computeVolumes(frame: beforeFrame, foods: beforeFoods, useTopSide: useTopSide)
                } else {
                    before = try await analyzer.analyze(frame: beforeFrame)
                }
                guard !before.isEmpty else {
                    self.step = .error("No foods were identified in the before-meal scan.")
                    return
                }

                // Best-effort after-scan: sum after-volumes per canonical food key.
                var afterVolByKey: [String: Double] = [:]
                let afterResult: [FoodComponentResult]?
                if let afterFrame {
                    if let afterFoods {
                        afterResult = try? await analyzer.computeVolumes(frame: afterFrame, foods: afterFoods, useTopSide: useTopSide)
                    } else {
                        afterResult = try? await analyzer.analyze(frame: afterFrame)
                    }
                } else {
                    afterResult = nil
                }
                if let after = afterResult {
                    for a in after {
                        let key = self.canonicalKey(a.food.name)
                        afterVolByKey[key, default: 0] += a.volumeCM3
                    }
                }

                // Decide hybrid vs proportional.
                let beforeKeys = Set(before.map { self.canonicalKey($0.food.name) })
                let matchedKeys = beforeKeys.intersection(afterVolByKey.keys)
                let matchFraction = beforeKeys.isEmpty ? 0 : Double(matchedKeys.count) / Double(beforeKeys.count)
                var hybrid = matchFraction >= 0.5 && !afterVolByKey.isEmpty

                let result = self.attribute(before: before, afterVolByKey: afterVolByKey,
                                            consumedMass: consumed, hybrid: hybrid)
                hybrid = result.hybrid

                // Per-food masses → nutrition → macros.
                var consumedTotal = MealMacros.zero
                var servedTotal = MealMacros.zero
                var comps: [ConsumedComponent] = []

                for (i, c) in before.enumerated() {
                    let consumedMass = result.consumedMasses[i]
                    let rho = c.densityEntry?.density_mean ?? 0.9
                    let servedMass = c.volumeCM3 * rho

                    let nutrition = await self.nutrition(for: c.food.name)
                    let cMacros = nutrition.scaled(toGrams: consumedMass)
                    let sMacros = nutrition.scaled(toGrams: servedMass)
                    consumedTotal = consumedTotal + cMacros
                    servedTotal = servedTotal + sMacros

                    comps.append(ConsumedComponent(
                        name: c.food.name,
                        consumedMassGrams: consumedMass,
                        consumedMacros: cMacros,
                        servedMassGrams: servedMass,
                        servedMacros: sMacros,
                        volumeBeforeCM3: c.volumeCM3,
                        volumeAfterCM3: afterVolByKey[self.canonicalKey(c.food.name)] ?? 0
                    ))
                }

                self.usedHybrid = hybrid
                self.consumedMacros = consumedTotal
                self.servedMacros = servedTotal
                self.leftoverMacros = MealMacros(
                    calories: max(servedTotal.calories - consumedTotal.calories, 0),
                    protein: max(servedTotal.protein - consumedTotal.protein, 0),
                    carbohydrates: max(servedTotal.carbohydrates - consumedTotal.carbohydrates, 0),
                    fat: max(servedTotal.fat - consumedTotal.fat, 0),
                    fiber: max(servedTotal.fiber - consumedTotal.fiber, 0)
                )
                self.components = comps
                self.step = .results
            } catch {
                self.step = .error(error.localizedDescription)
            }
        }
    }

    /// Splits `consumedMass` across the before-foods. Pure function (testable).
    /// Hybrid weights by volume eaten × density; proportional weights by full volume × density.
    /// Falls back to proportional if hybrid weights are all ~zero.
    nonisolated func attribute(
        before: [FoodComponentResult],
        afterVolByKey: [String: Double],
        consumedMass: Double,
        hybrid: Bool
    ) -> (consumedMasses: [Double], hybrid: Bool) {
        func proportionalWeights() -> [Double] {
            before.map { $0.volumeCM3 * ($0.densityEntry?.density_mean ?? 0.9) }
        }

        var useHybrid = hybrid
        var weights: [Double]
        if useHybrid {
            weights = before.map { c in
                let rho = c.densityEntry?.density_mean ?? 0.9
                let vAfter = min(afterVolByKey[canonicalKey(c.food.name)] ?? 0, c.volumeCM3 * 1.2)
                return max(0, c.volumeCM3 - vAfter) * rho
            }
            if weights.reduce(0, +) <= 0 {
                useHybrid = false
                weights = proportionalWeights()
            }
        } else {
            weights = proportionalWeights()
        }

        let sum = weights.reduce(0, +)
        let masses = sum > 0
            ? weights.map { consumedMass * $0 / sum }
            : Array(repeating: consumedMass / Double(max(before.count, 1)), count: before.count)
        return (masses, useHybrid)
    }

    /// Canonical food key for matching before/after items (uses density-DB name/aliases).
    nonisolated func canonicalKey(_ name: String) -> String {
        DensityDatabaseService.shared.lookup(foodName: name)?.name.lowercased() ?? name.lowercased()
    }

    private func nutrition(for name: String) async -> NutritionPer100g {
        if let n = try? await nutritionService.fetchNutrition(for: name) { return n }
        // Flagged as an estimate so downstream UI never shows it as real data.
        return NutritionPer100g(foodName: name, calories: 150, protein: 8, carbohydrates: 18, fat: 5, fiber: 2, isEstimate: true)
    }
}
