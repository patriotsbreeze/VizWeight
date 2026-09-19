import SwiftUI
import Combine

/// One identified food's consumed/served breakdown for the "calories consumed"
/// mode. Carries the per-100 g profile and edible fraction it was scaled with,
/// so the results screen can re-derive the macros without re-running geometry:
/// a label scan swaps the profile (`recomputed(with:)`), the portion slider
/// swaps the consumed mass (`withConsumedMass`).
struct ConsumedComponent: Identifiable {
    let id: UUID
    /// Display name — the brand product when one was picked, else the food name.
    let name: String
    /// Generic food name that drove geometry, density and refuse.
    let foodName: String
    let canonicalKey: String
    /// Grams eaten. Starts as the pipeline's estimate; the results-screen
    /// portion slider can override it (`withConsumedMass`).
    private(set) var consumedMassGrams: Double
    /// What the pipeline estimated was eaten — the slider's default and its
    /// Reset target. Fixed after `compute()`.
    let estimatedConsumedMassGrams: Double
    let servedMassGrams: Double
    let volumeBeforeCM3: Double
    let volumeAfterCM3: Double
    /// Whether the refuse discount applies to the consumed mass — see the
    /// comment in `ConsumedViewModel.compute()`.
    let itemFinished: Bool
    var nutrition: NutritionPer100g
    var edibleFraction: Double
    /// Caveats from a label scan or brand lookup, shown under the row.
    var warnings: [String]
    var consumedMacros: MealMacros
    var servedMacros: MealMacros

    init(id: UUID = UUID(),
         name: String,
         foodName: String,
         canonicalKey: String,
         consumedMassGrams: Double,
         estimatedConsumedMassGrams: Double? = nil,
         servedMassGrams: Double,
         volumeBeforeCM3: Double,
         volumeAfterCM3: Double,
         itemFinished: Bool,
         nutrition: NutritionPer100g,
         edibleFraction: Double,
         warnings: [String] = []) {
        self.id = id
        self.name = name
        self.foodName = foodName
        self.canonicalKey = canonicalKey
        self.consumedMassGrams = consumedMassGrams
        self.estimatedConsumedMassGrams = estimatedConsumedMassGrams ?? consumedMassGrams
        self.servedMassGrams = servedMassGrams
        self.volumeBeforeCM3 = volumeBeforeCM3
        self.volumeAfterCM3 = volumeAfterCM3
        self.itemFinished = itemFinished
        self.nutrition = nutrition
        self.edibleFraction = edibleFraction
        self.warnings = warnings
        let m = Self.macros(nutrition: nutrition, edibleFraction: edibleFraction,
                            consumedMassGrams: consumedMassGrams, servedMassGrams: servedMassGrams,
                            itemFinished: itemFinished)
        self.consumedMacros = m.consumed
        self.servedMacros = m.served
    }

    /// Served is always geometric whole-object mass → always discounted.
    /// Consumed is discounted only when the item was finished (its refuse left
    /// the plate with it); otherwise before − after is already flesh-only.
    static func macros(nutrition: NutritionPer100g, edibleFraction: Double,
                       consumedMassGrams: Double, servedMassGrams: Double,
                       itemFinished: Bool) -> (consumed: MealMacros, served: MealMacros) {
        (nutrition.scaled(toGrams: consumedMassGrams * (itemFinished ? edibleFraction : 1.0)),
         nutrition.scaled(toGrams: servedMassGrams * edibleFraction))
    }

    /// Same masses, new profile. Keeps `id` so the results row stays put.
    func recomputed(with nutrition: NutritionPer100g, warnings: [String]) -> ConsumedComponent {
        var c = self
        c.nutrition = nutrition
        c.edibleFraction = RefuseAdjustment.edibleFraction(for: nutrition, name: foodName)
        c.warnings = warnings
        let m = Self.macros(nutrition: nutrition, edibleFraction: c.edibleFraction,
                            consumedMassGrams: consumedMassGrams, servedMassGrams: servedMassGrams,
                            itemFinished: itemFinished)
        c.consumedMacros = m.consumed
        c.servedMacros = m.served
        return c
    }

    /// True once the user has moved the portion off the pipeline's estimate.
    var portionAdjusted: Bool {
        abs(consumedMassGrams - estimatedConsumedMassGrams) >= 0.5
    }

    /// Same profile, new consumed mass (the portion slider). Served stays the
    /// scan's estimate — the user is saying how much they ate, not how much
    /// was on the plate — so leftover simply clamps at zero if they exceed
    /// it. Keeps `id` so the results row stays put.
    func withConsumedMass(_ grams: Double) -> ConsumedComponent {
        var c = self
        c.consumedMassGrams = grams.isFinite ? max(grams, 0) : 0
        let m = Self.macros(nutrition: nutrition, edibleFraction: edibleFraction,
                            consumedMassGrams: c.consumedMassGrams, servedMassGrams: servedMassGrams,
                            itemFinished: itemFinished)
        c.consumedMacros = m.consumed
        c.servedMacros = m.served
        return c
    }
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

    /// Scan quality for both captures. Set by `ConsumedFlowView` before scanning.
    /// Picks the volume estimator (`usesTopSide`) and gates the weigh-in steps:
    /// a no-scale quality (`!requiresWeight`) skips both weigh screens and
    /// derives consumed mass from the before/after volume change instead.
    var quality: ScanQuality = .quick

    /// Foods awaiting user confirmation in the current confirm step.
    @Published var pendingFoods: [FoodIdentification] = []
    /// User-confirmed foods; when set, volumes are computed against these instead
    /// of re-identifying at compute time.
    private(set) var beforeFoods: [FoodIdentification]?
    private(set) var afterFoods: [FoodIdentification]?
    /// What the confirm screens decided beyond names — brand picks, label
    /// scans, typed brands — keyed by `canonicalKey` so the "before" decision
    /// carries to the "after" confirm and into `compute()`.
    @Published private(set) var resolutions: [String: FoodResolution] = [:]

    // Results
    @Published var consumedMassGrams: Double = 0
    @Published var consumedMacros: MealMacros = .zero
    @Published var servedMacros: MealMacros = .zero
    @Published var leftoverMacros: MealMacros = .zero
    @Published var components: [ConsumedComponent] = []
    /// True when per-food (before/after volume change) attribution was used; false = proportional fallback.
    @Published var usedHybrid: Bool = false
    /// How the no-scale masses were derived (geometry vs geometry+AI portion
    /// fusion, and whether the two disagreed). Stays `.none` for weighted flows.
    @Published var photoOnlyFusionState: PhotoOnlyFusionState = .none

    // Captured inputs
    private(set) var beforeFrame: CapturedFrame?
    private(set) var afterFrame: CapturedFrame?
    private(set) var weightBeforeGrams: Double = 0
    private(set) var weightAfterGrams: Double = 0
    /// User declared the plate finished (skipped the after scan): everything
    /// served was eaten, so served pins to consumed and leftovers read 0.
    private(set) var declaredFinished = false

    private let analyzer = MealAnalyzer()
    private let nutritionService = NutritionService()
    private let portionService = PortionEstimationService()

    // MARK: - Flow advancement

    func setBeforeFrame(_ frame: CapturedFrame) {
        beforeFrame = frame
        // Every flow confirms foods — a misidentified item is the largest
        // single error source, so quick mode no longer skips the check.
        identify(frame: frame, into: .before)
    }

    func confirmBeforeFoods(_ foods: [ConfirmedFood]) {
        beforeFoods = foods.map(\.food)
        for f in foods { resolutions[canonicalKey(f.food.name)] = f.resolution }
        // Photo-only skips the scale entirely.
        step = quality.requiresWeight ? .weighBefore : .scanAfter
    }

    func setBeforeWeight(_ grams: Double) {
        weightBeforeGrams = grams
        step = .scanAfter
    }

    func setAfterFrame(_ frame: CapturedFrame) {
        afterFrame = frame
        identify(frame: frame, into: .after)
    }

    func confirmAfterFoods(_ foods: [ConfirmedFood]) {
        afterFoods = foods.map(\.food)
        for f in foods { mergeResolution(f.resolution, forKey: canonicalKey(f.food.name)) }
        if quality.requiresWeight {
            step = .weighAfter
        } else {
            compute()
        }
    }

    private func mergeResolution(_ new: FoodResolution, forKey key: String) {
        resolutions[key] = Self.mergeResolution(existing: resolutions[key], new: new)
    }

    /// The after-confirm card is pre-seeded with the before-scan decision
    /// (`FoodConfirmView.defaultState`), so what comes back is authoritative —
    /// a deselected brand row or a cleared scan must stick (no scan
    /// carry-forward here; the card re-seeds it from the prior itself). The
    /// card also rebuilds a tapped GENERIC suggestion (`carriedGenericSuggestion`)
    /// even when its title matches an option, so the carry below matters only
    /// when the user re-taps an option (every option tap clears `pickedSuggestion`)
    /// with no scan on the card: same name, nothing replaced it. Pure and static.
    nonisolated static func mergeResolution(existing: FoodResolution?, new: FoodResolution) -> FoodResolution {
        guard let existing else { return new }
        var merged = new
        if merged.overrideSource == nil,
           existing.overrideSource == .suggestion, existing.brandRow == nil,
           let prior = existing.override, prior.source == .usda,
           merged.chosenName.caseInsensitiveCompare(existing.chosenName) == .orderedSame {
            merged.override = prior
            merged.overrideSource = .suggestion
        }
        return merged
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

    /// The plate was finished — nothing left to scan. Skips the after SCAN in
    /// every mode. No-scale: computes from the before scan alone (same per-item
    /// logic as the single-meal photo-only flow, everything consumed). Weighted:
    /// still proceeds to the after WEIGH-IN — the scale difference needs the
    /// empty plate's weight — but the declared-finished flag pins served to the
    /// consumed masses so no phantom leftovers appear.
    func skipAfterScan() {
        afterFrame = nil
        afterFoods = nil
        declaredFinished = true
        if quality.requiresWeight {
            step = .weighAfter
        } else {
            compute()
        }
    }

    func reset() {
        step = .scanBefore
        beforeFrame = nil
        afterFrame = nil
        beforeFoods = nil
        afterFoods = nil
        pendingFoods = []
        resolutions = [:]
        weightBeforeGrams = 0
        weightAfterGrams = 0
        consumedMassGrams = 0
        consumedMacros = .zero
        servedMacros = .zero
        leftoverMacros = .zero
        components = []
        usedHybrid = false
        photoOnlyFusionState = .none
        declaredFinished = false
    }

    // MARK: - Core computation

    /// Volume selector: no-scale flows read the per-item support-base volume
    /// (nothing else absorbs a too-low global base plane); weighted flows keep
    /// the legacy volume so their numbers are byte-identical. Named and static
    /// so a test can pin BOTH branches against a component whose volumes differ.
    nonisolated static func volumeSelector(usesScale: Bool) -> (FoodComponentResult) -> Double {
        usesScale
            ? { $0.volumeCM3 }
            : { $0.volumeCM3PhotoOnly > 0 ? $0.volumeCM3PhotoOnly : $0.volumeCM3 }
    }

    func compute() {
        let usesScale = quality.requiresWeight
        let volumeOf = Self.volumeSelector(usesScale: usesScale)
        // Same plate both weigh-ins → plate cancels: consumed mass is the exact difference.
        let scaleConsumed = weightBeforeGrams - weightAfterGrams
        if usesScale {
            guard scaleConsumed > 0 else {
                step = .error("The 'after' weight must be less than the 'before' weight. Re-weigh with the same plate.")
                return
            }
            consumedMassGrams = scaleConsumed   // no-weight total is set once volumes are in
        }
        guard let beforeFrame else {
            step = .error("Missing the before-meal scan.")
            return
        }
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
                        afterVolByKey[key, default: 0] += volumeOf(a)
                    }
                }

                // Attribute per-food consumed masses. `servedMasses` is what was
                // on the plate initially: the weighted branch keeps the legacy
                // volume × density; the no-scale branch uses the fused mass.
                let consumedMasses: [Double]
                let servedMasses: [Double]
                let hybrid: Bool
                if usesScale {
                    // H2 hybrid split: fuse each before-item's photo-support
                    // volume × density with an LLM portion estimate, and let
                    // those masses set the proportional split of the scale
                    // total (see PhotoOnlyFusion.allocate rationale; validated
                    // on the 07/31 + 08/07 replays). A failed portion call
                    // yields nil and the legacy volume×density split runs.
                    var fusedWeights: [Double]? = nil
                    let photoVolumeOf = Self.volumeSelector(usesScale: false)
                    let beforeEstimates = await self.portionEstimates(frame: beforeFrame, items: before.map(\.food))
                    if beforeEstimates.contains(where: { $0 != nil }) {
                        let fused = PhotoOnlyFusion.fuse(
                            items: self.fusionInputs(for: before, volumeOf: photoVolumeOf, estimates: beforeEstimates))
                        if fused.contains(where: { $0.usedLLM }),
                           fused.reduce(0, { $0 + $1.massGrams }) > 0 {
                            fusedWeights = fused.map(\.massGrams)
                        }
                    }

                    // Decide hybrid vs proportional, then split the scale total.
                    let beforeKeys = Set(before.map { self.canonicalKey($0.food.name) })
                    let matchedKeys = beforeKeys.intersection(afterVolByKey.keys)
                    let matchFraction = beforeKeys.isEmpty ? 0 : Double(matchedKeys.count) / Double(beforeKeys.count)
                    let wantHybrid = matchFraction >= 0.5 && !afterVolByKey.isEmpty
                    let result = self.attribute(before: before, afterVolByKey: afterVolByKey,
                                                consumedMass: scaleConsumed, hybrid: wantHybrid,
                                                fusedWeights: fusedWeights)
                    consumedMasses = result.consumedMasses
                    // Served is normally the scan's geometric estimate — but when
                    // the after scan ran and found NOTHING, the plate was
                    // finished: served must equal the scale-anchored consumed,
                    // else an over-read before-volume fabricates leftovers the
                    // empty plate disproves (a real session showed 27 phantom
                    // leftover kcal exactly this way).
                    let plateFinished = self.declaredFinished || (afterResult != nil && afterVolByKey.isEmpty)
                    servedMasses = plateFinished
                        ? consumedMasses
                        : before.map { volumeOf($0) * ($0.densityEntry?.density_mean ?? 0.9) }
                    hybrid = result.hybrid
                } else {
                    // No scale: fuse each scan's geometry (support-base volume ×
                    // density prior) with a Gemini portion estimate — the same
                    // per-item math as the single-meal photo-only flow — then
                    // difference per food in MASS space. A failed portion call
                    // degrades to pure geometry, i.e. the pre-fusion behavior.
                    let beforeEstimates = await self.portionEstimates(frame: beforeFrame, items: before.map(\.food))
                    let beforeFused = PhotoOnlyFusion.fuse(
                        items: self.fusionInputs(for: before, volumeOf: volumeOf, estimates: beforeEstimates))

                    var afterMassByKey: [String: Double] = [:]
                    var afterFused: [PhotoOnlyFusion.ItemOutput] = []
                    if let after = afterResult, !after.isEmpty {
                        let afterEstimates = await self.portionEstimates(frame: self.afterFrame, items: after.map(\.food))
                        afterFused = PhotoOnlyFusion.fuse(
                            items: self.fusionInputs(for: after, volumeOf: volumeOf, estimates: afterEstimates))
                        for (a, out) in zip(after, afterFused) {
                            afterMassByKey[self.canonicalKey(a.food.name), default: 0] += out.massGrams
                        }
                    }

                    servedMasses = beforeFused.map(\.massGrams)
                    consumedMasses = self.fusedConsumedMasses(
                        beforeMasses: servedMasses,
                        beforeKeys: before.map { self.canonicalKey($0.food.name) },
                        afterMassByKey: afterMassByKey)
                    let total = consumedMasses.reduce(0, +)
                    guard total > 0 else {
                        self.step = .error("The after scan shows as much food as the before scan — nothing appears to have been eaten. Rescan the leftovers, or use a mode with a scale.")
                        return
                    }
                    self.consumedMassGrams = total
                    hybrid = true   // per-food by construction

                    let outputs = beforeFused + afterFused
                    let anyLLM = outputs.contains { $0.usedLLM }
                    let anyDisagree = outputs.contains { $0.usedLLM && $0.lowConfidence }
                    self.photoOnlyFusionState = anyLLM
                        ? (anyDisagree ? .fusedLowConfidence : .fused)
                        : .geometryOnly
                }

                // Per-food masses → nutrition → macros.
                var comps: [ConsumedComponent] = []

                for (i, c) in before.enumerated() {
                    let consumedMass = consumedMasses[i]
                    let servedMass = servedMasses[i]
                    let key = self.canonicalKey(c.food.name)
                    let resolution = self.resolutions[key]

                    let nutrition = await self.nutrition(for: c.food.name,
                                                         resolution: resolution,
                                                         isPackaged: c.food.isPackaged)
                    // Refuse: served is always geometric whole-object mass, so
                    // its macros always take the edible discount. Consumed is
                    // subtler — when the remnants (pit, skin, bones) are still
                    // on the plate at the after scan/weigh-in, the before−after
                    // difference is ALREADY flesh-only and discounting it again
                    // double-counts. Only a FINISHED item (declared, or after
                    // scan ran and saw none of it) still carries its refuse in
                    // the consumed mass. Accepted residual: a weighed plate
                    // declared finished with bones actually left on it
                    // undercounts by the refuse fraction — unknowable without
                    // another sensor.
                    // Brand-Database and Nutrition-Label profiles are already
                    // edible-basis (the product as sold) and skip the discount.
                    let edible = RefuseAdjustment.edibleFraction(for: nutrition, name: c.food.name)
                    let itemFinished = self.declaredFinished
                        || (afterResult != nil && (afterVolByKey[key] ?? 0) <= 0)

                    comps.append(ConsumedComponent(
                        name: resolution?.displayName ?? c.food.name,
                        foodName: c.food.name,
                        canonicalKey: key,
                        consumedMassGrams: consumedMass,
                        servedMassGrams: servedMass,
                        volumeBeforeCM3: volumeOf(c),
                        volumeAfterCM3: afterVolByKey[key] ?? 0,
                        itemFinished: itemFinished,
                        nutrition: nutrition,
                        edibleFraction: edible,
                        warnings: resolution?.overrideWarnings ?? []
                    ))
                }

                self.usedHybrid = hybrid
                self.components = comps
                self.recomputeTotals()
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
        hybrid: Bool,
        fusedWeights: [Double]? = nil
    ) -> (consumedMasses: [Double], hybrid: Bool) {
        // H2 hybrid split: when the fusion produced per-item masses (geometry ×
        // LLM portion estimate), those ratios replace the raw volume×density
        // split — the scale total is still honored exactly. Only the
        // PROPORTIONAL path is upgraded; the leftovers path splits by the
        // before−after volume difference, which the LLM (who saw only the
        // before plate) has no standing to adjust.
        func proportionalWeights() -> [Double] {
            if let fused = fusedWeights, fused.count == before.count,
               fused.reduce(0, +) > 0 {
                return fused
            }
            return before.map { $0.volumeCM3 * ($0.densityEntry?.density_mean ?? 0.9) }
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

    /// Per-food consumed masses when no scale anchors the total (photo-only):
    /// consumed_i = max(0, volumeBefore_i − volumeAfter_i) × density-prior mean.
    /// A food missing from the after scan reads as 0 cm³ left — it was finished,
    /// which matches the empty-plate reality. Pure function (testable).
    nonisolated func volumeConsumedMasses(
        before: [FoodComponentResult],
        afterVolByKey: [String: Double],
        volumeOf: (FoodComponentResult) -> Double = { $0.volumeCM3 }
    ) -> [Double] {
        before.map { c in
            let rho = c.densityEntry?.density_mean ?? 0.9
            let vAfter = afterVolByKey[canonicalKey(c.food.name)] ?? 0
            return max(0, volumeOf(c) - vAfter) * rho
        }
    }

    /// Per-food consumed masses from FUSED per-scan masses (no-scale flow):
    /// consumed_i = max(0, m_before_i − m_after[key_i]). Mass-space differencing
    /// so the LLM anchor corrects each scan before the subtraction — base-plane
    /// errors do NOT cancel between two independent captures. A food missing
    /// from the after scan reads as 0 g left (finished). Pure function (testable).
    nonisolated func fusedConsumedMasses(
        beforeMasses: [Double],
        beforeKeys: [String],
        afterMassByKey: [String: Double]
    ) -> [Double] {
        beforeMasses.enumerated().map { i, m in
            let after = i < beforeKeys.count ? (afterMassByKey[beforeKeys[i]] ?? 0) : 0
            return max(0, m - after)
        }
    }

    /// Fusion inputs for one scan's components under the given volume selector.
    private func fusionInputs(
        for comps: [FoodComponentResult],
        volumeOf: (FoodComponentResult) -> Double,
        estimates: [PortionEstimate?]
    ) -> [PhotoOnlyFusion.ItemInput] {
        comps.enumerated().map { i, c in
            PhotoOnlyFusion.ItemInput(
                volumeCM3: volumeOf(c),
                densityMean: c.densityEntry?.density_mean ?? 0.9,
                volumeMeasured: c.volumeMeasured,
                llmGrams: i < estimates.count ? estimates[i]?.grams : nil,
                densityMax: c.densityEntry?.density_max
            )
        }
    }

    /// Best-effort Gemini portion estimates for one scan; any failure (no frame,
    /// network, parse, count mismatch) → all-nil, degrading fusion to geometry.
    private func portionEstimates(frame: CapturedFrame?, items: [FoodIdentification]) async -> [PortionEstimate?] {
        guard let frame, !items.isEmpty else {
            return [PortionEstimate?](repeating: nil, count: items.count)
        }
        if let fetched = try? await portionService.estimatePortions(image: frame.rgbImage, items: items),
           fetched.count == items.count {
            return fetched
        }
        return [PortionEstimate?](repeating: nil, count: items.count)
    }

    /// Canonical food key for matching before/after items (uses density-DB name/aliases).
    nonisolated func canonicalKey(_ name: String) -> String {
        DensityDatabaseService.shared.lookup(foodName: name)?.name.lowercased() ?? name.lowercased()
    }

    /// Per-100 g profile for one confirmed food: the confirm screen's override
    /// (brand row, label scan, tapped suggestion) when present, else the
    /// brand-aware resolver with whatever hint the screen recorded.
    private func nutrition(for name: String, resolution: FoodResolution?, isPackaged: Bool) async -> NutritionPer100g {
        if var override = resolution?.override {
            override.foodName = name
            return override
        }
        let hint = resolution?.hint ?? (isPackaged ? .packaged : .none)
        if let n = try? await nutritionService.fetchNutrition(for: name, hint: hint) { return n }
        // Flagged as an estimate so downstream UI never shows it as real data.
        return NutritionPer100g(foodName: name, calories: 150, protein: 8, carbohydrates: 18, fat: 5, fiber: 2, isEstimate: true)
    }

    // MARK: - Results-screen overrides

    /// A label scanned from the results list replaces that food's profile and
    /// re-derives its macros and the plate totals from the stored masses — no
    /// geometry rerun. Recorded in `resolutions` too, so Save persists it.
    func applyNutritionOverride(_ outcome: LabelScanOutcome, to componentID: UUID) {
        guard let i = components.firstIndex(where: { $0.id == componentID }) else { return }
        var nutrition = outcome.nutrition
        nutrition.foodName = components[i].foodName
        components[i] = components[i].recomputed(with: nutrition, warnings: outcome.warnings)

        let key = components[i].canonicalKey
        var resolution = resolutions[key] ?? FoodResolution(chosenName: components[i].foodName)
        resolution.override = nutrition
        resolution.overrideWarnings = outcome.warnings
        resolution.labelScan = outcome
        resolution.overrideSource = .scan
        resolutions[key] = resolution
        recomputeTotals()
    }

    /// Portion slider: the user says how much of one food they actually ate.
    /// The headline consumed grams becomes the sum of the rows — every
    /// attribution path already makes the rows sum to it, so this moves the
    /// total by exactly the user's delta.
    func setConsumedMass(_ grams: Double, for componentID: UUID) {
        guard let i = components.firstIndex(where: { $0.id == componentID }) else { return }
        let updated = components[i].withConsumedMass(grams)
        guard updated.consumedMassGrams != components[i].consumedMassGrams else { return }
        components[i] = updated
        consumedMassGrams = components.reduce(0) { $0 + $1.consumedMassGrams }
        recomputeTotals()
    }

    /// Plate totals from the components. Leftover is clamped at zero per
    /// macro: consumed can exceed served when the scale total outruns the
    /// geometric served estimate.
    private func recomputeTotals() {
        var consumedTotal = MealMacros.zero
        var servedTotal = MealMacros.zero
        for c in components {
            consumedTotal = consumedTotal + c.consumedMacros
            servedTotal = servedTotal + c.servedMacros
        }
        consumedMacros = consumedTotal
        servedMacros = servedTotal
        leftoverMacros = MealMacros(
            calories: max(servedTotal.calories - consumedTotal.calories, 0),
            protein: max(servedTotal.protein - consumedTotal.protein, 0),
            carbohydrates: max(servedTotal.carbohydrates - consumedTotal.carbohydrates, 0),
            fat: max(servedTotal.fat - consumedTotal.fat, 0),
            fiber: max(servedTotal.fiber - consumedTotal.fiber, 0)
        )
    }
}
