import SwiftUI
import Combine

@MainActor
final class ResultsViewModel: ObservableObject {
    @Published var state: ResultsState = .idle
    @Published var foods: [FoodIdentification] = []
    @Published var components: [FoodComponentResult] = []
    @Published var totalMacros: MealMacros = .zero
    @Published var scaleWeightGrams: Double = 0
    /// How the photo-only masses were derived — drives the results caption.
    /// Stays `.none` for weighted flows.
    @Published var photoOnlyFusionState: PhotoOnlyFusionState = .none

    private let nutritionService = NutritionService()
    private let bayesianOptimizer = BayesianOptimizer()
    private let analyzer = MealAnalyzer()
    private let portionService = PortionEstimationService()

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
        // Every item marked "nothing here" — the scanner saw food where there
        // was none. Nothing to analyze.
        guard !corrected.isEmpty else {
            state = .error("No food items left to analyze — everything was marked as not food.")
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

            // H2 hybrid split: fuse geometry with an LLM portion estimate per
            // item (the photo-only machinery), then let the scale set the
            // total. Validated offline against both the 07/31 and 08/07
            // sessions — see PhotoOnlyFusion.allocate. Any failure along the
            // way (no frame, portion call failed, no LLM signal) falls back to
            // the Bayesian volume×density split, exactly the legacy behavior.
            var h2Outputs: [PhotoOnlyFusion.ItemOutput]? = nil
            if let frame = pendingFrame,
               let estimates = try? await portionService.estimatePortions(
                   image: frame.rgbImage, items: components.map(\.food)),
               estimates.count == components.count {
                let fusionInputs = components.enumerated().map { i, comp in
                    PhotoOnlyFusion.ItemInput(
                        volumeCM3: comp.volumeCM3PhotoOnly > 0 ? comp.volumeCM3PhotoOnly : comp.volumeCM3,
                        densityMean: comp.densityEntry?.density_mean ?? 0.9,
                        volumeMeasured: comp.volumeMeasured,
                        llmGrams: estimates[i]?.grams,
                        densityMax: comp.densityEntry?.density_max
                    )
                }
                h2Outputs = PhotoOnlyFusion.allocate(items: fusionInputs,
                                                     totalWeightGrams: weightGrams)
            }

            let results: [OptimizationResult]
            if let h2 = h2Outputs {
                // Present the H2 masses through the optimizer-result shape the
                // rest of this flow expects. adjustedDensity is the DISPLAY
                // density (mass over the weighted volume); densityClamped is
                // repurposed as the fusion's low-confidence flag so the
                // existing hidden-fat guard and UI flagging keep working.
                results = zip(components, h2).map { comp, out in
                    let prior = comp.densityEntry?.density_mean ?? 0.9
                    let displayDensity = comp.volumeCM3 > 0 ? out.massGrams / comp.volumeCM3 : prior
                    return OptimizationResult(
                        foodName: comp.food.name,
                        resolvedMassGrams: out.massGrams,
                        adjustedDensity: displayDensity,
                        deltaFromPrior: displayDensity - prior,
                        densityClamped: out.lowConfidence
                    )
                }
            } else {
                results = bayesianOptimizer.optimize(
                    inputs: inputs,
                    targetWeightGrams: weightGrams
                )
            }
            let usedH2 = h2Outputs != nil

            self.state = .fetchingNutrition

            var resolvedComponents: [FoodComponentResult] = []
            var totalMacros = MealMacros.zero

            for (i, result) in results.enumerated() {
                guard i < components.count else { continue }
                let food = components[i].food
                let nutrition = await fetchNutritionOrEstimate(for: food)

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
                // Whole objects suppress the attribution entirely: the density
                // prior describes the flesh, so Δρ on a composite object (pit,
                // shell, bone — e.g. whole avocado bulk ≈0.98 vs flesh prior
                // 0.92 σ0.04) measures the inedible parts, not added oil.
                // Under the H2 split, Δρ measures the ALLOCATION shift (LLM
                // pulled mass toward/away from this item), not absorbed oil —
                // the attribution's physical premise is gone, so suppress it.
                if !usedH2 && comp.volumeMeasured && !result.densityClamped && !food.hasInedibleParts {
                    let hiddenRho = max(0, deltaRho - 0.5 * sigma)
                    // Cap at half the item's mass: beyond that the "hidden
                    // ingredient" story is less likely than a bad volume.
                    hiddenFatGrams = min(hiddenRho * comp.volumeCM3, result.resolvedMassGrams * 0.5)
                }
                comp.hiddenFatGrams = hiddenFatGrams
                if usedH2, let h2 = h2Outputs, i < h2.count, !h2[i].debug.isEmpty {
                    comp.volumeDebug += h2[i].debug
                }

                // Refuse: the scan weighed/measured the whole object, but the
                // nutrition profile is per 100 g edible — discount the grams,
                // never the displayed mass.
                let edible = RefuseAdjustment.edibleFraction(for: nutrition, name: food.name)
                comp.edibleFraction = edible

                let foodGrams = result.resolvedMassGrams - hiddenFatGrams
                var macros = nutrition.scaled(toGrams: foodGrams * edible)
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
    /// hard sum constraint needs a weight. Mass per item is a fusion of the
    /// per-item support-base volume × density prior (geometry) and a Gemini
    /// portion-size estimate (the missing scale's soft stand-in); either signal
    /// alone degrades gracefully to the other. No hidden-fat attribution (that
    /// signal is the scale forcing density above the prior).
    /// `scaleWeightGrams` stays 0 so the UI knows no scale anchored the result.
    func calculateWithoutWeight() {
        guard case .awaitingWeight = state, !components.isEmpty else { return }
        state = .optimizing

        Task {
            // Snapshot: a new scan can reset/repopulate `components` while this
            // task awaits the network (the photo-only flow shows no blocking
            // UI). All math runs against the snapshot — indexing the live array
            // here trapped when the new scan had a different item count.
            let snapshot = components

            // LLM portion anchor — photo-only exclusive (this function's sole
            // call site is HomeView's !requiresWeight branch, so the extra
            // Gemini call structurally cannot run in a weighted mode). Any
            // failure → all-nil estimates → geometry-only masses, exactly the
            // pre-fusion behavior.
            var estimates = [PortionEstimate?](repeating: nil, count: snapshot.count)
            if let frame = pendingFrame,
               let fetched = try? await portionService.estimatePortions(
                   image: frame.rgbImage, items: snapshot.map(\.food)),
               fetched.count == snapshot.count {
                estimates = fetched
            }

            let inputs = snapshot.enumerated().map { i, comp in
                PhotoOnlyFusion.ItemInput(
                    // Prefer the per-item support-base volume: with no scale to
                    // absorb it, a too-low global base otherwise turns straight
                    // into phantom grams.
                    volumeCM3: comp.volumeCM3PhotoOnly > 0 ? comp.volumeCM3PhotoOnly : comp.volumeCM3,
                    densityMean: comp.densityEntry?.density_mean ?? 0.9,
                    volumeMeasured: comp.volumeMeasured,
                    llmGrams: estimates[i]?.grams,
                    densityMax: comp.densityEntry?.density_max
                )
            }
            let fused = PhotoOnlyFusion.fuse(items: inputs)

            let anyLLM = fused.contains { $0.usedLLM }
            let anyDisagree = fused.contains { $0.usedLLM && $0.lowConfidence }
            photoOnlyFusionState = anyLLM
                ? (anyDisagree ? .fusedLowConfidence : .fused)
                : .geometryOnly

            state = .fetchingNutrition
            var resolvedComponents: [FoodComponentResult] = []
            var totalMacros = MealMacros.zero

            for (i, out) in fused.enumerated() {
                guard i < snapshot.count else { continue }
                var comp = snapshot[i]
                let vol = inputs[i].volumeCM3
                comp.volumeCM3 = vol   // display/persistence coherence; legacy value survives in volumeDebug
                comp.resolvedMassGrams = out.massGrams
                comp.adjustedDensity = vol > 0 ? out.massGrams / vol : inputs[i].densityMean
                comp.volumeConfidenceLow = out.lowConfidence || !comp.volumeMeasured
                comp.hiddenFatGrams = 0
                if !out.debug.isEmpty { comp.volumeDebug += out.debug }

                let nutrition = await fetchNutritionOrEstimate(for: comp.food)
                comp.nutrition = nutrition
                let edible = RefuseAdjustment.edibleFraction(for: nutrition, name: comp.food.name)
                comp.edibleFraction = edible
                let macros = nutrition.scaled(toGrams: comp.resolvedMassGrams * edible)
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
    /// failure, so the UI never presents the guess as real data. The
    /// identifier's packaging flag becomes the resolver's brand hint.
    private func fetchNutritionOrEstimate(for food: FoodIdentification) async -> NutritionPer100g {
        let name = food.name
        do {
            return try await nutritionService.fetchNutrition(for: name, hint: food.isPackaged ? .packaged : .none)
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
        photoOnlyFusionState = .none
    }
}

/// How photo-only masses were derived — `.none` outside the photo-only flow.
enum PhotoOnlyFusionState: Equatable {
    case none
    /// Geometry and the LLM portion estimate agreed; masses are the blend.
    case fused
    /// They disagreed strongly for at least one item — result leans on the LLM.
    case fusedLowConfidence
    /// The portion call failed; masses are volume × density prior alone.
    case geometryOnly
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
    /// Volume integrated to the per-item local support base (plate/table height
    /// measured beside this item) instead of the global table plane. Read ONLY
    /// by the no-scale (photo-only) mass paths; weighted flows read `volumeCM3`.
    /// 0 when no correction was computed.
    var volumeCM3PhotoOnly: Double = 0
    /// Which estimator produced `volumeCM3` ("topside", "mesh", "hull",
    /// "heightmap"); "" when not recorded. Diagnostics only — nothing
    /// downstream reads it to compute a number.
    var volumeMethod: String = ""
    /// Which tier of the density chain produced `densityEntry`
    /// ("curated:<name>", "fao:<name>", "aquacalc", "usda", "fallback");
    /// "" when not recorded. Diagnostics only, like `volumeMethod`.
    var densitySource: String = ""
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
    /// Fraction of `resolvedMassGrams` counted as edible when computing macros
    /// (refuse — peel/pit/shell/bone — excluded via RefuseAdjustment). 1.0 when
    /// no discount applied. Display grams stay whole-object.
    var edibleFraction: Double = 1.0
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
