import SwiftUI
import Combine

/// Where one food's grams came from, recorded beside the number so a bad
/// mass can be traced on the device and in History. Pure data, filled by
/// `compute()`'s per-item loop from what the pipeline already produced —
/// nothing here feeds back into a number. `MassLog` formats it, and
/// `ConsumedResultsView.makeFoodComponent` persists it.
struct MassDiagnostics: Equatable {
    /// Volume estimator that produced the before volume ("topside", "mesh",
    /// "hull", "heightmap"); "" when the frame did not record one.
    var method = ""
    /// The estimator's compact debug line (base, top, tris, pts …).
    var volumeDebug = ""
    var volumeCM3PhotoOnly = 0.0
    var volumeMeasured = true
    /// Density prior actually used (after any serving-derived swap), g/cm³.
    var densityPrior = 0.0
    /// Which tier the prior came from: "curated:<name>", "fao:<name>",
    /// "aquacalc", "usda", "fallback", or "serving" when a label serving's
    /// derived density replaced the chain's entry. "" when not recorded.
    var densitySource = ""
    /// The winning override and its serving line when a serving anchored
    /// this item ("brandRow: 3 COOKIES (34g)"); "" otherwise.
    var servingSource = ""
    var llmGrams: Double? = nil
    /// This item's mass out of `PhotoOnlyFusion` on the before frame — the
    /// served grams on a no-scale plate, the split weight on a weighted one.
    /// nil when no fusion ran (portion call failed on a weighted plate).
    var fusedGrams: Double? = nil
    /// The fusion blended the LLM portion estimate into `fusedGrams`.
    var usedLLM = false
    /// Either doubt flags the row: the serving anchor disagreed with every
    /// other estimate by > 2.5×, or the fusion's geometry-vs-LLM gate fired.
    var lowConfidence = false
    /// What set the grams: "scale", "llm", "serving" or "none".
    var anchor = "none"
    /// The weighted split arm that ran; nil on a no-scale plate, which has
    /// no shared total to split. Typed rather than named so that
    /// `MassLog.impliedText` switches over it exhaustively — a branch it
    /// cannot name is a compile error, never a silently wrong denominator.
    var splitBranch: SplitBranch? = nil
    /// True when a countable label serving set this item's grams.
    var anchored = false
}

/// Which arm of the weighted split produced the per-item masses. Reported by
/// `ConsumedViewModel.attributeDetailed` as the branch that ACTUALLY ran: a
/// leftovers request whose weights all came out zero falls back to a
/// proportional split and must say so, or the implied-density reading in
/// the log would name the wrong denominator.
enum SplitBranch: String, Equatable {
    /// Proportional to the H2 fused masses (geometry × LLM portion estimate).
    case fusedProportional
    /// Proportional to before-volume × density prior (no usable fusion).
    case volumeProportional
    /// Per-food leftovers: (before − after volume) × prior.
    case leftoversHybrid
    /// Every weight was zero: the total being split divided evenly.
    case equalSplit
    /// A countable label item held fixed: grams = pieces eaten × grams per
    /// piece, exactly.
    case labelFixed
    /// A countable label item rescaled to the scale total: every item on the
    /// plate is a label item, or the label grams add up to more than the
    /// scale measured.
    case labelScaled
    /// A non-label item on a plate whose label items used the whole total.
    case noRemainder
    /// Grams the user set with the portion slider; never rescaled.
    case userSet
}

// MARK: - Weighted split with label items held fixed

/// Where a weighted row's pieces-eaten count came from.
enum PieceSource: String, Equatable {
    /// Before − after photo counts.
    case counted
    /// The after scan no longer shows the food: every piece was eaten.
    case absentAfter
    /// The user skipped the after scan ("I ate everything").
    case declaredFinished
    /// Still on the plate but its leftovers went uncounted: the before count
    /// × the share of its volume that is gone.
    case volumeFraction
    /// Set with the pieces stepper on the results screen.
    case stepper
}

/// A countable label serving's pieces eaten — the grams a weighted row is
/// held at: pieces × grams per piece.
struct LabelPin: Equatable {
    let perPieceGrams: Double
    let unit: String
    let piecesEaten: Double
    let source: PieceSource
    var grams: Double { piecesEaten * perPieceGrams }
}

/// What holds one weighted row's grams before the scale total is split.
enum RowPin: Equatable {
    /// Shares what is left of the scale total by the standard split.
    case free
    /// Held at pieces × grams per piece; rescaled only when every item is a
    /// label item or the label grams exceed what the scale left for them.
    case label(LabelPin)
    /// Set with the portion slider; never rescaled.
    case user(grams: Double)
}

/// One row as `ConsumedViewModel.weightedSplit` reads it.
struct WeightedRowInput: Equatable {
    var pin: RowPin = .free
    /// Before count × grams per piece when the before plate was counted —
    /// the row's served grams in place of volume × prior.
    var labelServedGrams: Double? = nil
}

/// What the after side of a weighted plate shows.
enum WeightedAfterState: Equatable {
    /// "I ate everything": no after scan was taken.
    case declaredFinished
    /// The after scan ran and produced a result (possibly empty).
    case scanned
    /// The after scan was taken but its volumes could not be computed.
    case scanFailed
}

/// Everything the weighted split reads besides the per-row pins, frozen by
/// `compute()` so a results-screen re-split runs on exactly the same inputs.
struct WeightedSplitInputs {
    /// The scale total C = before − after weigh-in.
    let total: Double
    /// Before-plate components, after any serving-derived density swap.
    let before: [FoodComponentResult]
    let afterVolByKey: [String: Double]
    /// Whole-plate fused masses (nil when no usable fusion ran).
    let fusedWeights: [Double]?
    let afterState: WeightedAfterState

    /// Served pins to consumed: declared finished, or the after scan ran and
    /// found nothing.
    var plateFinished: Bool {
        afterState == .declaredFinished || (afterState == .scanned && afterVolByKey.isEmpty)
    }
}

/// `ConsumedViewModel.weightedSplit`'s answer: per-row grams, the arm that
/// produced each row, and the warnings the rows must show.
struct WeightedSplitResult: Equatable {
    let consumed: [Double]
    let served: [Double]
    let rowBranch: [SplitBranch]
    /// The `[Plate]` line's branch: the free rows' arm, or the label arm when
    /// no free row got any of the total.
    let plateBranch: SplitBranch
    let hybrid: Bool
    let warnings: [String?]
    let userGrams: Double
    let labelGrams: Double
    /// C − user − label grams; negative on an over-total plate.
    let remainder: Double
}

/// What the user set on one weighted results row. Reset clears it.
enum UserPin: Equatable {
    /// The pieces stepper.
    case pieces(LabelPin)
    /// The portion slider.
    case grams(Double)
}

/// Per-row state of a weighted plate, carried on `ConsumedComponent` so a
/// results-screen re-split can rebuild every row's input. Nil on no-scale rows.
struct WeightedRow: Equatable {
    /// The pipeline's count: the photo count at compute, or the count run
    /// after a results-screen scan.
    var computePin: LabelPin?
    /// What the user set with the stepper or slider.
    var userPin: UserPin? = nil
    /// Before count × grams per piece, when the before plate was counted.
    var labelServedGrams: Double?
    /// The split arm that produced this row's grams.
    var outcome: SplitBranch
    /// The count disagreed with the geometry and the LLM (`anchorPlausible`).
    var labelWarning: String? = nil
    /// Over-total / nothing-eaten warning from the split.
    var splitWarning: String? = nil
    /// Token of an in-flight results-screen piece count.
    var pendingCount: UUID? = nil

    /// The label count holding this row, if any: the stepper's, else the
    /// pipeline's. A slider value replaces both.
    var labelPin: LabelPin? {
        switch userPin {
        case .pieces(let pin)?: return pin
        case .grams?: return nil
        case nil: return computePin
        }
    }

    var input: WeightedRowInput {
        if case .grams(let grams)? = userPin {
            return WeightedRowInput(pin: .user(grams: grams), labelServedGrams: labelServedGrams)
        }
        return WeightedRowInput(pin: labelPin.map(RowPin.label) ?? .free, labelServedGrams: labelServedGrams)
    }
}

/// The on-device mass provenance lines — one `[Mass]` per component and one
/// `[Plate]` per plate, printed for EVERY plate so a bad gram count can be
/// traced without a tethered console. Pure formatting over the diagnostics
/// and the plate totals; nothing here changes a number.
enum MassLog {

    /// `[Mass] <name> · <method> · V · pvol · Vafter · ρ <prior> <source> ·
    /// llm · fused · served · final · flags · anchor · split · implied`.
    /// Missing values print as `-` rather than a misleading 0.
    static func massLine(
        name: String,
        volumeCM3: Double,
        volumeAfterCM3: Double,
        servedGrams: Double,
        finalGrams: Double,
        itemFinished: Bool,
        diagnostics d: MassDiagnostics
    ) -> String {
        var flags: [String] = []
        if d.usedLLM { flags.append("LLM") }
        if d.lowConfidence { flags.append("LOW") }
        if !d.volumeMeasured { flags.append("NOVOL") }
        if itemFinished { flags.append("FIN") }
        if d.anchored { flags.append("ANCH") }
        let fields = [
            "[Mass] \(name)",
            dash(d.method),
            "V \(one(volumeCM3))",
            "pvol \(d.volumeCM3PhotoOnly > 0 ? one(d.volumeCM3PhotoOnly) : "-")",
            "Vafter \(one(volumeAfterCM3))",
            "ρ \(String(format: "%.3f", d.densityPrior)) \(dash(d.densitySource))",
            "llm \(d.llmGrams.map(one) ?? "-")",
            "fused \(d.fusedGrams.map(one) ?? "-")",
            "served \(one(servedGrams))",
            "final \(one(finalGrams))",
            "flags \(flags.isEmpty ? "-" : flags.joined(separator: ","))",
            "anchor \(d.anchor)",
            "split \(d.splitBranch?.rawValue ?? "-")",
            "implied \(impliedText(finalGrams: finalGrams, volumeCM3: volumeCM3, diagnostics: d))"
        ]
        return fields.joined(separator: " · ")
    }

    /// The implied-density term with its denominator stated, so a reader
    /// never mistakes a prior echoed back for a measurement. `final ÷ V` is
    /// informative only when the grams came from somewhere other than
    /// V × prior: a scale-, LLM- or serving-anchored item, a proportional
    /// split by the fused masses, or an equal split (C ÷ n is independent of
    /// V), and a label row held at or rescaled from its counted pieces.
    /// Every other case prints the rule, not a number, and each rule
    /// names its own factor: a volume-proportional split returns
    /// prior × (R ÷ Σw) for every free item — ONE k shared by the free items,
    /// where R is what the label and slider rows left of the scale total
    /// (R = C on a plate without them) — and the leftovers split does the
    /// same over ΔV (mass ÷ ΔV = ρ · R ÷ Σw);
    /// a no-scale item the LLM never touched has no split at all — its grams
    /// are V × prior minus the after frame's V × prior, so final ÷ V is
    /// prior × (1 − Vafter ÷ V), a factor that differs per item and must
    /// not read as the plate-wide k. (An LLM blend on the after frame alone
    /// perturbs it, but the term is still the prior echoed back.)
    static func impliedText(finalGrams: Double, volumeCM3: Double, diagnostics d: MassDiagnostics) -> String {
        func ratio() -> String {
            volumeCM3 > 0
                ? String(format: "%.2f g/cm³ (final/V)", finalGrams / volumeCM3)
                : "- (V 0)"
        }
        if d.anchored || d.anchor == "llm" || d.anchor == "serving" { return ratio() }
        switch d.splitBranch {
        case .fusedProportional?, .equalSplit?, .labelFixed?, .labelScaled?, .noRemainder?, .userSet?:
            return ratio()
        case .volumeProportional?:
            return "=prior×k (over V)"
        case .leftoversHybrid?:
            return "=prior×k (over ΔV)"
        case nil:
            return "=prior×(1−Vafter/V)"
        }
    }

    /// `[Plate] mode · scale b→a g|scale - · ate · items · ΣV · Σpvol · ΣΔV ·
    /// Σserved · hybrid Y|N · split · fusion · implied ate/ΣΔV`.
    static func plateLine(
        mode: String,
        scale: (before: Double, after: Double)?,
        ateGrams: Double,
        items: Int,
        volumeCM3: Double,
        photoVolumeCM3: Double,
        volumeEatenCM3: Double,
        servedGrams: Double,
        hybrid: Bool,
        splitBranch: SplitBranch?,
        fusion: PhotoOnlyFusionState
    ) -> String {
        let scaleText = scale.map { String(format: "scale %.0f→%.0f g", $0.before, $0.after) } ?? "scale -"
        let implied = volumeEatenCM3 > 0
            ? String(format: "%.2f g/cm³ (ate/ΣΔV)", ateGrams / volumeEatenCM3)
            : "- (ΣΔV 0)"
        let fields = [
            "[Plate] mode \(mode)",
            scaleText,
            "ate \(one(ateGrams))",
            "items \(items)",
            "ΣV \(one(volumeCM3))",
            "Σpvol \(one(photoVolumeCM3))",
            "ΣΔV \(one(volumeEatenCM3))",
            "Σserved \(one(servedGrams))",
            "hybrid \(hybrid ? "Y" : "N")",
            "split \(splitBranch?.rawValue ?? "-")",
            "fusion \(fusionName(fusion))",
            "implied \(implied)"
        ]
        return fields.joined(separator: " · ")
    }

    /// `[Split] C · user g ×n · label g ×n · remainder g over n · hybrid Y|N ·
    /// split` — how a weighted plate's total was shared once label or slider
    /// rows held part of it. A negative remainder is an over-total plate.
    static func splitLine(_ r: WeightedSplitResult, total: Double) -> String {
        let users = r.rowBranch.filter { $0 == .userSet }.count
        let labels = r.rowBranch.filter { $0 == .labelFixed || $0 == .labelScaled }.count
        let free = r.rowBranch.count - users - labels
        let fields = [
            "[Split] C \(one(total))",
            "user \(one(r.userGrams)) ×\(users)",
            "label \(one(r.labelGrams)) ×\(labels)",
            "remainder \(one(r.remainder)) over \(free)",
            "hybrid \(r.hybrid ? "Y" : "N")",
            "split \(r.plateBranch.rawValue)"
        ]
        return fields.joined(separator: " · ")
    }

    /// `PhotoOnlyFusionState` has no raw value (its cases are matched, never
    /// serialised), so the log names them here.
    static func fusionName(_ state: PhotoOnlyFusionState) -> String {
        switch state {
        case .none: return "none"
        case .fused: return "fused"
        case .fusedLowConfidence: return "fusedLowConfidence"
        case .geometryOnly: return "geometryOnly"
        }
    }

    private static func one(_ value: Double) -> String { String(format: "%.1f", value) }
    private static func dash(_ text: String) -> String { text.isEmpty ? "-" : text }
}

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
    /// How a label serving anchored (or could anchor) this food's grams —
    /// drives the pieces stepper and the provenance badges on the row.
    var servingAnchor: ServingAnchor? = nil
    var diagnostics = MassDiagnostics()
    /// The row's pins and split outcome on a weighted plate — what a
    /// results-screen re-split rebuilds its input from. Nil on no-scale rows.
    var weighted: WeightedRow? = nil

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
         warnings: [String] = [],
         servingAnchor: ServingAnchor? = nil,
         diagnostics: MassDiagnostics = MassDiagnostics(),
         weighted: WeightedRow? = nil) {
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
        self.servingAnchor = servingAnchor
        self.diagnostics = diagnostics
        self.weighted = weighted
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

    /// Same masses and profile, new anchor (a serving learned after
    /// `compute()`). Keeps `id` so the results row stays put.
    func withServingAnchor(_ anchor: ServingAnchor?) -> ConsumedComponent {
        var c = self
        c.servingAnchor = anchor
        return c
    }

    /// Same masses, new weighted-row state (pins, pending count).
    func withWeighted(_ row: WeightedRow?) -> ConsumedComponent {
        var c = self
        c.weighted = row
        return c
    }

    /// A weighted re-split's answer for this row: new consumed and served
    /// grams, estimate, anchor and row state. Rebuilt through `init` with the
    /// same `id`, so the results row stays put and the macros follow. The
    /// estimate (the slider's 1× and Reset target) is what the split gives
    /// the row WITHOUT the user's own pin — its consumed grams for an
    /// unpinned row — so a re-split is never read as the user's edit.
    func resplit(consumed: Double, served: Double, estimate: Double,
                 servingAnchor: ServingAnchor?, weighted: WeightedRow?) -> ConsumedComponent {
        ConsumedComponent(id: id, name: name, foodName: foodName, canonicalKey: canonicalKey,
                          consumedMassGrams: consumed,
                          estimatedConsumedMassGrams: estimate,
                          servedMassGrams: served, volumeBeforeCM3: volumeBeforeCM3, volumeAfterCM3: volumeAfterCM3,
                          itemFinished: itemFinished, nutrition: nutrition, edibleFraction: edibleFraction,
                          warnings: warnings, servingAnchor: servingAnchor, diagnostics: diagnostics,
                          weighted: weighted)
    }
}

/// What a results-screen re-split of a weighted plate needs besides the
/// rows: the split inputs `compute()` used, frozen, and what a piece count
/// on the stored photos needs. Set at the end of a weighted `compute()`,
/// cleared when a new compute starts and on `reset()`.
struct WeightedPlateContext {
    let inputs: WeightedSplitInputs
    /// Row ids in `inputs.before` order; a re-split refuses rows that differ.
    let rowIDs: [UUID]
    let skipKeys: Set<String>
    /// The after plate's foods, for counting a scanned item's leftovers.
    let afterItems: [FoodIdentification]
    /// The before-frame LLM portion grams, for the count plausibility flag.
    let llmGrams: [Double?]
}

/// What a label scanned on a weighted results row does to that row.
enum WeightedRescan: Equatable {
    /// Same serving as the one holding the row (or nothing countable in the
    /// scan): keep the count and the grams.
    case keep
    /// A new countable serving: count its pieces on the stored photos, then
    /// hold the row at them.
    case count(ServingAnchor)
    /// Nothing countable: the row joins the shared pool, showing this anchor.
    case free(ServingAnchor?)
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
    /// The weighted plate's frozen split inputs — what the results screen
    /// re-splits on when a label is scanned or the stepper/slider moves.
    /// Nil on a no-scale plate and before a weighted compute finishes, which
    /// keeps every results-screen hook on its no-scale behaviour.
    var weightedPlate: WeightedPlateContext? = nil

    /// A results-screen piece count is still running; Save waits for it.
    var labelCountPending: Bool {
        components.contains { $0.weighted?.pendingCount != nil }
    }

    private let analyzer = MealAnalyzer()
    private let nutritionService = NutritionService()
    private let portionService = PortionEstimationService()
    private let pieceCountService = PieceCountService()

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
                print("[Consumed] identify failed: \(ErrorText.log(error))")
                self.step = .error(ErrorText.friendly(error, service: "The food-recognition service",
                                                      fallback: "Couldn't name the foods. Please try again."))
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
        weightedPlate = nil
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
        weightedPlate = nil

        let beforeFoods = self.beforeFoods
        let afterFoods = self.afterFoods

        Task {
            do {
                // Use the user-confirmed foods when captured; otherwise identify
                // from scratch. The estimator choice follows the scan quality —
                // the top+side estimator is only valid on a two-view cloud, so a
                // quick single-view scan must not route through it.
                let useTopSide = self.quality.usesTopSide
                var before: [FoodComponentResult]
                if let beforeFoods {
                    before = try await analyzer.computeVolumes(frame: beforeFrame, foods: beforeFoods, useTopSide: useTopSide)
                } else {
                    before = try await analyzer.analyze(frame: beforeFrame)
                }
                guard !before.isEmpty else {
                    self.step = .error("No foods were identified in the before-meal scan.")
                    return
                }

                // Serving anchoring (branded/label items only). Everything the
                // anchor path adds to this function sits behind `anchoring` or
                // is a nil-passthrough slot (a weighted row with no label pin
                // is a free row), so a plate without a branded/label item
                // computes byte-identical numbers and makes no extra network
                // call. One slot per before-item; nil = not anchored.
                var anchoredServed = [Double?](repeating: nil, count: before.count)
                var anchoredEaten = [Double?](repeating: nil, count: before.count)
                var anchors: [(perPiece: Double, unit: String, before: Double, after: Double?)?] =
                    Array(repeating: nil, count: before.count)
                var anchorWarnings = [String?](repeating: nil, count: before.count)
                // Duplicate keys share one resolution, so a per-item serving
                // cannot be attributed to either copy: those keys never anchor.
                let keyHistogram = before.reduce(into: [String: Int]()) { $0[self.canonicalKey($1.food.name), default: 0] += 1 }
                let skipKeys = Set(keyHistogram.filter { $0.value > 1 }.map(\.key))
                let anchoring = ServingAnchoredMass.gate(before.map { self.resolutions[self.canonicalKey($0.food.name)] })

                // Best-effort after-scan: sum after-volumes per canonical food key.
                var afterVolByKey: [String: Double] = [:]
                var afterResult: [FoodComponentResult]?
                if let afterFrame {
                    if let afterFoods {
                        afterResult = try? await analyzer.computeVolumes(frame: afterFrame, foods: afterFoods, useTopSide: useTopSide)
                    } else {
                        afterResult = try? await analyzer.analyze(frame: afterFrame)
                    }
                } else {
                    afterResult = nil
                }
                // The frames as the density chain produced them, kept only
                // when a serving-derived density replaced a prior: the fusion
                // reads BOTH so an unanchored item's fused mass never moves
                // (`fuseIsolatingDensitySwaps`). Nil on an unanchored plate.
                var legacyBefore: [FoodComponentResult]? = nil
                var legacyAfter: [FoodComponentResult]? = nil
                if anchoring {
                    // A volume-type label serving ("1 cup (245g)") implies the
                    // product's own density; swap it in for the generic prior
                    // on BOTH frames before anything reads `densityEntry` —
                    // the after-volume sums, the fusion inputs, the split.
                    // The density-chain selection in MealAnalyzer is untouched.
                    let resolutionFor = { (c: FoodComponentResult) in self.resolutions[self.canonicalKey(c.food.name)] }
                    let keyOf = { (c: FoodComponentResult) in self.canonicalKey(c.food.name) }
                    let swapped = ServingAnchoredMass.applyDensityOverrides(
                        before, resolutionFor: resolutionFor, skipKeys: skipKeys, keyOf: keyOf)
                    for (old, new) in zip(before, swapped) where new.densityEntry?.name != old.densityEntry?.name {
                        let servingText = ServingAnchoredMass.serving(for: resolutionFor(new))?.householdText ?? ""
                        let replaced = old.densityEntry.map { "\($0.name) \(String(format: "%.3f", $0.density_mean))" } ?? "fallback 0.900"
                        print("[Anchor] \(new.food.name): ρ \(String(format: "%.3f", new.densityEntry?.density_mean ?? 0)) from label serving \"\(servingText)\" replaces \(replaced)")
                    }
                    legacyBefore = before
                    legacyAfter = afterResult
                    before = swapped
                    afterResult = afterResult.map {
                        ServingAnchoredMass.applyDensityOverrides($0, resolutionFor: resolutionFor, skipKeys: skipKeys, keyOf: keyOf)
                    }
                }
                if let after = afterResult {
                    for a in after {
                        let key = self.canonicalKey(a.food.name)
                        afterVolByKey[key, default: 0] += volumeOf(a)
                    }
                }
                if anchoring, let after = afterResult, let afterFrame = self.afterFrame {
                    // After-plate piece counts, summed per key like the volumes.
                    // Needed by BOTH branches: the weighted fixed grams and the
                    // no-scale difference each subtract what is left.
                    let afterCounts = await self.pieceCounts(frame: afterFrame, items: after.map(\.food), skipKeys: skipKeys)
                    let afterCountByKey = Self.pieceCountsByKey(
                        keys: after.map { self.canonicalKey($0.food.name) }, counts: afterCounts)
                    for key in Set(before.map { self.canonicalKey($0.food.name) }) {
                        self.resolutions[key]?.pieceCountAfter = afterCountByKey[key]
                    }
                }

                // Before-frame LLM calls at ONE await point, after the density
                // swap: the portion estimate both branches use (its arguments
                // are exactly the pre-anchor call's — frame and foods, which
                // the swap never touches) and, on anchored plates only, the
                // piece count. Both wait on the network together; the
                // no-anchor branch of the ternary makes no call at all.
                let beforeItems = before.map(\.food)
                async let beforeEstimatesTask = self.portionEstimates(frame: beforeFrame, items: beforeItems)
                async let beforeCountsTask: [Double?] = anchoring
                    ? self.pieceCounts(frame: beforeFrame, items: beforeItems, skipKeys: skipKeys)
                    : [Double?](repeating: nil, count: beforeItems.count)
                let beforeEstimates = await beforeEstimatesTask
                let beforeCounts = await beforeCountsTask
                // Diagnostics capture — the LLM estimates as the fusion saw
                // them, recorded here (outside any branch) so every plate's
                // `[Mass]` lines carry them, whether or not the fusion ran.
                let beforeLLM = beforeEstimates

                // Whether the after scan still shows any of this key. ONE
                // predicate, shared by the pieces rule and `itemFinished`
                // below, so "absent from the after plate" cannot mean two
                // different things.
                let presentAfter = { (key: String) -> Bool in Self.afterScanShows(key, in: afterVolByKey) }

                if anchoring {
                    for (i, c) in before.enumerated() {
                        let key = self.canonicalKey(c.food.name)
                        guard !skipKeys.contains(key) else { continue }
                        self.resolutions[key]?.pieceCount = beforeCounts[i]
                        guard let anchor = ServingAnchoredMass.pieceAnchor(for: self.resolutions[key]) else { continue }
                        anchors[i] = anchor
                        let served = anchor.before * anchor.perPiece
                        anchoredServed[i] = served
                        anchoredEaten[i] = ServingAnchoredMass.piecesEaten(
                            before: anchor.before, after: anchor.after, presentAfter: presentAfter(key)
                        ).map { $0 * anchor.perPiece }
                        // Flag, never reject: a count that disagrees with both
                        // the geometry and the LLM by > 2.5× gets a warning
                        // pointing at the stepper.
                        let geometry = volumeOf(c) * (c.densityEntry?.density_mean ?? 0.9)
                        if !ServingAnchoredMass.anchorPlausible(anchoredGrams: served, geometryGrams: geometry,
                                                                llmGrams: beforeEstimates[i]?.grams) {
                            anchorWarnings[i] = "Piece count looks off — check the pieces stepper"
                        }
                    }
                }

                // Attribute per-food consumed masses. `servedMasses` is what was
                // on the plate initially: the weighted branch keeps the legacy
                // volume × density (a counted label item's count × grams per
                // piece); the no-scale branch uses the fused mass.
                let consumedMasses: [Double]
                let servedMasses: [Double]
                let hybrid: Bool
                // Diagnostics the branches fill for the per-item loop: the
                // before-frame fusion outputs (nil when no fusion ran) and the
                // split arm that actually produced the weighted masses (nil
                // on a no-scale plate, which splits nothing). Data only; no
                // number reads them.
                var beforeFusion: [PhotoOnlyFusion.ItemOutput]? = nil
                var splitBranch: SplitBranch? = nil
                // Weighted only: each row's label pin, the arm that produced
                // it, and the split's warnings — what the rows display and a
                // results-screen re-split starts from.
                var pins = [LabelPin?](repeating: nil, count: before.count)
                var rowBranches: [SplitBranch]? = nil
                var splitWarnings = [String?](repeating: nil, count: before.count)
                var weightedInputs: WeightedSplitInputs? = nil
                if usesScale {
                    // H2 hybrid split: fuse each before-item's photo-support
                    // volume × density with an LLM portion estimate, and let
                    // those masses set the proportional split of the scale
                    // total (see PhotoOnlyFusion.allocate rationale; validated
                    // on the 07/31 + 08/07 replays). A failed portion call
                    // yields nil and the legacy volume×density split runs.
                    var fusedWeights: [Double]? = nil
                    let photoVolumeOf = Self.volumeSelector(usesScale: false)
                    if beforeEstimates.contains(where: { $0 != nil }) {
                        let fused = Self.fuseIsolatingDensitySwaps(
                            items: self.fusionInputs(for: before, volumeOf: photoVolumeOf, estimates: beforeEstimates),
                            legacyItems: legacyBefore.map {
                                self.fusionInputs(for: $0, volumeOf: photoVolumeOf, estimates: beforeEstimates)
                            })
                        beforeFusion = fused
                        if fused.contains(where: { $0.usedLLM }),
                           fused.reduce(0, { $0 + $1.massGrams }) > 0 {
                            fusedWeights = fused.map(\.massGrams)
                        }
                    }

                    // Countable label items whose eaten pieces are known are
                    // held FIXED at pieces × grams per piece, and every other
                    // item shares what is left of the scale total by the
                    // standard split (`weightedSplit`). A plate with no such
                    // item takes the standard split exactly as before — the
                    // same call, the same numbers.
                    let afterState: WeightedAfterState = self.declaredFinished
                        ? .declaredFinished
                        : (afterResult != nil ? .scanned : .scanFailed)
                    let inputs = WeightedSplitInputs(total: scaleConsumed, before: before,
                                                     afterVolByKey: afterVolByKey,
                                                     fusedWeights: fusedWeights, afterState: afterState)
                    for (i, c) in before.enumerated() {
                        guard let anchor = anchors[i] else { continue }
                        let key = self.canonicalKey(c.food.name)
                        pins[i] = Self.labelPin(anchor: anchor, presentAfter: presentAfter(key),
                                                afterState: afterState, volume: volumeOf(c),
                                                volumeAfter: afterVolByKey[key] ?? 0)
                    }
                    let split = self.weightedSplit(inputs, rows: before.indices.map {
                        WeightedRowInput(pin: pins[$0].map(RowPin.label) ?? .free,
                                         labelServedGrams: anchoredServed[$0])
                    })
                    consumedMasses = split.consumed
                    // Served is normally the scan's geometric estimate (a
                    // counted label item's is its count × grams per piece) —
                    // but when the after scan ran and found NOTHING, the plate
                    // was finished: served must equal the scale-anchored
                    // consumed, else an over-read before-volume fabricates
                    // leftovers the empty plate disproves (a real session
                    // showed 27 phantom leftover kcal exactly this way).
                    servedMasses = split.served
                    hybrid = split.hybrid
                    splitBranch = split.plateBranch
                    rowBranches = split.rowBranch
                    splitWarnings = split.warnings
                    weightedInputs = inputs
                    if anchors.contains(where: { $0 != nil }) {
                        let baseline = self.weightedSplit(inputs, rows: []).consumed
                        for (i, c) in before.enumerated() {
                            if let anchor = anchors[i] {
                                print(Self.anchorLogLine(name: c.food.name, anchor: anchor,
                                                         consumed: consumedMasses[i], unanchored: baseline[i],
                                                         baselineLabel: "split"))
                            }
                        }
                        print(MassLog.splitLine(split, total: scaleConsumed))
                    }
                } else {
                    // No scale: fuse each scan's geometry (support-base volume ×
                    // density prior) with a Gemini portion estimate — the same
                    // per-item math as the single-meal photo-only flow — then
                    // difference per food in MASS space. A failed portion call
                    // degrades to pure geometry, i.e. the pre-fusion behavior.
                    let beforeFused = Self.fuseIsolatingDensitySwaps(
                        items: self.fusionInputs(for: before, volumeOf: volumeOf, estimates: beforeEstimates),
                        legacyItems: legacyBefore.map {
                            self.fusionInputs(for: $0, volumeOf: volumeOf, estimates: beforeEstimates)
                        })
                    beforeFusion = beforeFused

                    var afterMassByKey: [String: Double] = [:]
                    var afterFused: [PhotoOnlyFusion.ItemOutput] = []
                    if let after = afterResult, !after.isEmpty {
                        let afterEstimates = await self.portionEstimates(frame: self.afterFrame, items: after.map(\.food))
                        afterFused = Self.fuseIsolatingDensitySwaps(
                            items: self.fusionInputs(for: after, volumeOf: volumeOf, estimates: afterEstimates),
                            legacyItems: legacyAfter.map {
                                self.fusionInputs(for: $0, volumeOf: volumeOf, estimates: afterEstimates)
                            })
                        for (a, out) in zip(after, afterFused) {
                            afterMassByKey[self.canonicalKey(a.food.name), default: 0] += out.massGrams
                        }
                    }

                    let fusedServed = beforeFused.map(\.massGrams)
                    let fusedConsumed = self.fusedConsumedMasses(
                        beforeMasses: fusedServed,
                        beforeKeys: before.map { self.canonicalKey($0.food.name) },
                        afterMassByKey: afterMassByKey)
                    // Anchored items take the label's grams; the rest pass
                    // through untouched (an unanchored item's grams never move
                    // on a mixed no-scale plate — there is no shared total).
                    let anchored = self.anchoredConsumedMasses(
                        fusedServed: fusedServed, fusedConsumed: fusedConsumed,
                        anchoredServed: anchoredServed, anchoredEaten: anchoredEaten)
                    servedMasses = anchored.served
                    consumedMasses = anchored.consumed
                    if anchoring {
                        for (i, c) in before.enumerated() {
                            if let anchor = anchors[i] {
                                print(Self.anchorLogLine(name: c.food.name, anchor: anchor,
                                                         consumed: consumedMasses[i], unanchored: fusedConsumed[i]))
                            }
                        }
                    }
                    let total = consumedMasses.reduce(0, +)
                    guard total > 0 else {
                        self.step = .error("The after scan shows as much food as the before scan — nothing appears to have been eaten. Rescan the leftovers, or use a mode with a scale.")
                        return
                    }
                    self.consumedMassGrams = total
                    hybrid = true   // per-food by construction

                    self.photoOnlyFusionState = Self.fusionState(of: beforeFused + afterFused)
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
                        || (afterResult != nil && !presentAfter(key))

                    // Provenance for the row: which serving anchor applied (the
                    // grams above already used it) and the mass diagnostics.
                    // Data only — nothing here changes a number. On a weighted
                    // plate a counted serving is "applied" only when the row's
                    // grams ARE its pieces × grams per piece: a row the split
                    // rescaled, or left free (after scan failed), must not
                    // claim label grams.
                    let anchorServing = ServingAnchoredMass.serving(for: resolution)
                    let rowBranch = rowBranches.map { $0[i] }
                    var servingAnchor: ServingAnchor? = nil
                    if let anchor = anchors[i] {
                        servingAnchor = .pieces(perPieceGrams: anchor.perPiece, unit: anchor.unit,
                                                served: anchor.before, left: anchor.after,
                                                appliedAtCompute: !usesScale || rowBranch == .labelFixed)
                    } else if usesScale, !skipKeys.contains(key),
                              case .pieces? = Self.postComputeAnchor(serving: anchorServing, consumedGrams: consumedMass) {
                        // A countable serving the photo count missed: offer the
                        // pieces stepper, whose count then holds the row.
                        servingAnchor = Self.postComputeAnchor(serving: anchorServing, consumedGrams: consumedMass)
                    } else if !skipKeys.contains(key),
                              let entry = ServingAnchoredMass.densityEntry(for: anchorServing, foodName: c.food.name) {
                        servingAnchor = .density(gPerCM3: entry.density_mean,
                                                 servingText: anchorServing?.equationText ?? "",
                                                 appliedAtCompute: true)
                    }
                    let diagnostics = Self.massDiagnostics(
                        for: c, servingAnchor: servingAnchor, anchorServing: anchorServing,
                        overrideSource: resolution?.overrideSource, llmGrams: beforeLLM[i]?.grams,
                        fusion: beforeFusion.flatMap { i < $0.count ? $0[i] : nil },
                        anchorWarning: anchorWarnings[i] ?? splitWarnings[i],
                        splitBranch: rowBranch ?? splitBranch, usesScale: usesScale)
                    print(MassLog.massLine(name: c.food.name, volumeCM3: volumeOf(c),
                                           volumeAfterCM3: afterVolByKey[key] ?? 0,
                                           servedGrams: servedMass, finalGrams: consumedMass,
                                           itemFinished: itemFinished, diagnostics: diagnostics))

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
                        // A weighted row keeps its count and split warnings
                        // on `weighted`, where a re-split can clear them.
                        warnings: (resolution?.overrideWarnings ?? [])
                            + (usesScale ? [] : (anchorWarnings[i].map { [$0] } ?? [])),
                        servingAnchor: servingAnchor,
                        diagnostics: diagnostics,
                        weighted: rowBranch.map {
                            WeightedRow(computePin: pins[i], labelServedGrams: anchoredServed[i], outcome: $0,
                                        labelWarning: anchorWarnings[i], splitWarning: splitWarnings[i])
                        }
                    ))
                }
                print(MassLog.plateLine(
                    mode: self.quality.displayName,
                    scale: usesScale ? (before: self.weightBeforeGrams, after: self.weightAfterGrams) : nil,
                    ateGrams: self.consumedMassGrams,
                    items: comps.count,
                    volumeCM3: comps.reduce(0) { $0 + $1.volumeBeforeCM3 },
                    photoVolumeCM3: comps.reduce(0) { $0 + $1.diagnostics.volumeCM3PhotoOnly },
                    volumeEatenCM3: Self.volumeEatenCM3(of: comps),
                    servedGrams: servedMasses.reduce(0, +),
                    hybrid: hybrid,
                    splitBranch: splitBranch,
                    // `photoOnlyFusionState` is a no-scale property — reset to
                    // `.none` and never set on a weighted plate — yet the H2
                    // fusion does run there to shape the split, so the line
                    // takes the weighted verdict from those outputs. A failed
                    // portion call ran no fusion at all: that is
                    // `.geometryOnly` by that case's own definition, and the
                    // `[Mass]` lines' `fused -` say no per-item output exists.
                    fusion: usesScale
                        ? (beforeFusion.map(Self.fusionState(of:)) ?? .geometryOnly)
                        : self.photoOnlyFusionState))

                self.usedHybrid = hybrid
                self.components = comps
                self.weightedPlate = weightedInputs.map {
                    WeightedPlateContext(inputs: $0, rowIDs: comps.map(\.id), skipKeys: skipKeys,
                                         afterItems: afterResult?.map(\.food) ?? [],
                                         llmGrams: beforeLLM.map { $0?.grams })
                }
                self.recomputeTotals()
                self.step = .results
            } catch {
                // The foods are already named here, so the fallback says the
                // results step failed, not the naming.
                print("[Consumed] analysis failed: \(ErrorText.log(error))")
                self.step = .error(ErrorText.friendly(error, service: "The nutrition service",
                                                      fallback: "Couldn't work out your results. Please try again."))
            }
        }
    }

    /// Splits `consumedMass` across the before-foods. Pure function (testable).
    /// Hybrid weights by volume eaten × density; proportional weights by the
    /// H2 fused masses when usable, else full volume × density. Falls back to
    /// proportional if hybrid weights are all ~zero. Label items never enter
    /// here as weights: `weightedSplit` holds them fixed and passes this
    /// function only the free rows and what is left of the scale total.
    /// Thin wrapper over `attributeDetailed`, keeping the two-field result
    /// the existing callers and tests read.
    nonisolated func attribute(
        before: [FoodComponentResult],
        afterVolByKey: [String: Double],
        consumedMass: Double,
        hybrid: Bool,
        fusedWeights: [Double]? = nil
    ) -> (consumedMasses: [Double], hybrid: Bool) {
        let detailed = attributeDetailed(before: before, afterVolByKey: afterVolByKey,
                                         consumedMass: consumedMass, hybrid: hybrid,
                                         fusedWeights: fusedWeights)
        return (detailed.consumedMasses, detailed.hybrid)
    }

    /// `attribute` plus the split arm that ACTUALLY produced the masses. The
    /// masses and `hybrid` flag are exactly `attribute`'s — the branch is
    /// bookkeeping beside the same arithmetic, so a hybrid request that fell
    /// back to a proportional split reports the proportional branch, and a
    /// zero-sum weight vector reports `.equalSplit`. The `[Mass]` log's
    /// implied-density rule depends on naming the right denominator.
    nonisolated func attributeDetailed(
        before: [FoodComponentResult],
        afterVolByKey: [String: Double],
        consumedMass: Double,
        hybrid: Bool,
        fusedWeights: [Double]? = nil
    ) -> (consumedMasses: [Double], hybrid: Bool, branch: SplitBranch) {
        // H2 hybrid split: when the fusion produced per-item masses (geometry ×
        // LLM portion estimate), those ratios replace the raw volume×density
        // split — the scale total is still honored exactly. Only the
        // PROPORTIONAL path is upgraded; the leftovers path splits by the
        // before−after volume difference, which the LLM (who saw only the
        // before plate) has no standing to adjust.
        func proportionalWeights() -> (weights: [Double], branch: SplitBranch) {
            if let fused = fusedWeights, fused.count == before.count,
               fused.reduce(0, +) > 0 {
                return (fused, .fusedProportional)
            }
            return (before.map { $0.volumeCM3 * ($0.densityEntry?.density_mean ?? 0.9) }, .volumeProportional)
        }

        var useHybrid = hybrid
        var weights: [Double]
        var branch: SplitBranch
        if useHybrid {
            weights = before.map { c in
                let rho = c.densityEntry?.density_mean ?? 0.9
                let vAfter = min(afterVolByKey[canonicalKey(c.food.name)] ?? 0, c.volumeCM3 * 1.2)
                return max(0, c.volumeCM3 - vAfter) * rho
            }
            branch = .leftoversHybrid
            if weights.reduce(0, +) <= 0 {
                useHybrid = false
                let proportional = proportionalWeights()
                weights = proportional.weights
                branch = proportional.branch
            }
        } else {
            let proportional = proportionalWeights()
            weights = proportional.weights
            branch = proportional.branch
        }

        let sum = weights.reduce(0, +)
        let masses: [Double]
        if sum > 0 {
            masses = weights.map { consumedMass * $0 / sum }
        } else {
            masses = Array(repeating: consumedMass / Double(max(before.count, 1)), count: before.count)
            branch = .equalSplit
        }
        return (masses, useHybrid, branch)
    }

    /// The leftovers (hybrid) split is used when at least half of the given
    /// food keys reappear in the after scan and the after scan is non-empty;
    /// otherwise the proportional split. A key whose after volume is 0 still
    /// counts as matched. Pure function (testable).
    nonisolated static func wantsHybrid(beforeKeys: Set<String>, afterVolByKey: [String: Double]) -> Bool {
        let matchedKeys = beforeKeys.intersection(afterVolByKey.keys)
        let matchFraction = beforeKeys.isEmpty ? 0 : Double(matchedKeys.count) / Double(beforeKeys.count)
        return matchFraction >= 0.5 && !afterVolByKey.isEmpty
    }

    /// The pieces a counted label item was eaten, i.e. the grams a weighted
    /// plate holds it at. nil = the row is not held and shares the remainder
    /// like any other food. Declared finished or absent from the after scan
    /// → every piece; counted on both plates → the difference, never
    /// negative; still on the plate but uncounted → the before count × the
    /// share of its volume that is gone (the no-scale path's rule, in volume
    /// space). The after scan failing to compute is NOT "absent": with no
    /// after volumes at all, nothing says what was left, so the row is not
    /// held. Pure function (testable).
    nonisolated static func labelPin(
        anchor: (perPiece: Double, unit: String, before: Double, after: Double?),
        presentAfter: Bool,
        afterState: WeightedAfterState,
        volume: Double,
        volumeAfter: Double
    ) -> LabelPin? {
        guard anchor.perPiece.isFinite, anchor.perPiece > 0,
              anchor.before.isFinite, anchor.before > 0 else { return nil }
        func pin(_ pieces: Double, _ source: PieceSource) -> LabelPin {
            LabelPin(perPieceGrams: anchor.perPiece, unit: anchor.unit, piecesEaten: pieces, source: source)
        }
        switch afterState {
        case .declaredFinished:
            return pin(anchor.before, .declaredFinished)
        case .scanFailed:
            return nil
        case .scanned:
            guard presentAfter else { return pin(anchor.before, .absentAfter) }
            let after = anchor.after.flatMap { $0.isFinite ? $0 : nil }
            if let eaten = ServingAnchoredMass.piecesEaten(before: anchor.before, after: after, presentAfter: true) {
                return pin(eaten, .counted)
            }
            guard volume.isFinite, volume > 0, volumeAfter.isFinite else { return nil }
            let fraction = min(max((volume - volumeAfter) / volume, 0), 1)
            return pin(anchor.before * fraction, .volumeFraction)
        }
    }

    nonisolated static var overTotalWarningFormat: String {
        "Counted pieces add up to %.1f g, more than the %.1f g the scale leaves for them — check the pieces stepper"
    }
    nonisolated static var nothingEatenWarningFormat: String {
        "The piece counts say nothing was eaten, but the scale measured %.0f g — check the pieces stepper"
    }
    nonisolated static var userOverTotalWarning: String {
        "The grams set by hand add up to more than the scale measured — they were scaled to fit"
    }

    /// The weighted plate's split of the scale total C, with label items held
    /// fixed. Pure function (testable); `compute()` and every results-screen
    /// re-split call it on the same frozen inputs, so a label entered on the
    /// confirm card and the same label scanned on the results screen give
    /// the same grams for the same count.
    ///
    /// - No pinned row: `attributeDetailed` over every row with the whole
    ///   total — the standard split, unchanged.
    /// - Slider rows (`.user`) come off the top: T = C − Σuser, never rescaled.
    /// - Some label rows, the rest free, Σlabel ≤ T: every label row gets
    ///   exactly its pieces × grams per piece, and the free rows share
    ///   T − Σlabel by the standard split run on the free rows alone (hybrid
    ///   decided over their own keys, fused weights sliced to them).
    /// - Every row a label row, or Σlabel > T: the label rows are scaled to
    ///   T in proportion to their grams, free rows get 0, and an over-total
    ///   plate warns on every label row. If the counts say nothing was eaten
    ///   the label rows share T by their served grams, with a warning.
    ///
    /// Rows always sum to C. Served is consumed on a finished plate, else
    /// the label served grams, else volume × prior.
    nonisolated func weightedSplit(_ x: WeightedSplitInputs, rows raw: [WeightedRowInput]) -> WeightedSplitResult {
        let n = x.before.count
        let total = x.total
        // Pad / truncate to the plate and drop anything unusable: a pin that
        // is not finite (or has no grams per piece) frees its row.
        let rows: [WeightedRowInput] = (0..<n).map { i in
            var row = i < raw.count ? raw[i] : WeightedRowInput()
            switch row.pin {
            case .label(let p):
                if !(p.perPieceGrams.isFinite && p.perPieceGrams > 0 && p.piecesEaten.isFinite
                     && p.piecesEaten >= 0 && p.grams.isFinite) {
                    row.pin = .free
                }
            case .user(let grams):
                if !grams.isFinite { row.pin = .free } else if grams < 0 { row.pin = .user(grams: 0) }
            case .free:
                break
            }
            if let s = row.labelServedGrams, !(s.isFinite && s >= 0) { row.labelServedGrams = nil }
            return row
        }
        var labels: [Int] = [], users: [Int] = [], free: [Int] = []
        var pinned = [Double](repeating: 0, count: n)
        for (i, row) in rows.enumerated() {
            switch row.pin {
            case .label(let p): labels.append(i); pinned[i] = p.grams
            case .user(let grams): users.append(i); pinned[i] = grams
            case .free: free.append(i)
            }
        }
        let keyOf = { (i: Int) in self.canonicalKey(x.before[i].food.name) }

        var consumed = [Double](repeating: 0, count: n)
        var rowBranch = [SplitBranch](repeating: .equalSplit, count: n)
        var warnings = [String?](repeating: nil, count: n)
        let plateBranch: SplitBranch
        let hybrid: Bool
        let userGrams = users.reduce(0) { $0 + pinned[$1] }
        let labelGrams = labels.reduce(0) { $0 + pinned[$1] }
        // Comparisons against the total tolerate rounding: a slider clamped
        // to "what the label leaves" computes C − (C − L), which is not
        // always L in floating point, and must not read as over the total.
        let eps = 1e-9 * max(1, abs(total))

        if labels.isEmpty && users.isEmpty {
            // Standard split — main's call, verbatim.
            let r = attributeDetailed(before: x.before, afterVolByKey: x.afterVolByKey, consumedMass: total,
                                      hybrid: Self.wantsHybrid(beforeKeys: Set(x.before.indices.map(keyOf)),
                                                               afterVolByKey: x.afterVolByKey),
                                      fusedWeights: x.fusedWeights)
            consumed = r.consumedMasses
            rowBranch = Array(repeating: r.branch, count: n)
            plateBranch = r.branch
            hybrid = r.hybrid
        } else if userGrams > total + eps || (labels.isEmpty && free.isEmpty) {
            // Hand-set grams alone must carry the whole total (or exceed
            // it): they are scaled to C and nothing else gets any. The view
            // model's clamp and lock keep this out of reach.
            for i in users {
                consumed[i] = userGrams > 0 ? total * pinned[i] / userGrams : total / Double(users.count)
                rowBranch[i] = .userSet
                if abs(userGrams - total) > eps { warnings[i] = Self.userOverTotalWarning }
            }
            for i in labels { rowBranch[i] = .labelScaled }
            for i in free { rowBranch[i] = .noRemainder }
            plateBranch = .userSet
            hybrid = false
        } else {
            let t = max(0, total - userGrams)
            for i in users {
                consumed[i] = pinned[i]
                rowBranch[i] = .userSet
            }
            let overTotal = labelGrams > t + eps
            if !labels.isEmpty && (free.isEmpty || overTotal) {
                // All label rows, or more label grams than the scale left:
                // scale the label rows to T; free rows get nothing.
                let labelBranch: SplitBranch
                if abs(labelGrams - t) <= eps {
                    for i in labels { consumed[i] = pinned[i] }
                    labelBranch = .labelFixed
                } else if labelGrams > 0 {
                    for i in labels {
                        consumed[i] = t * pinned[i] / labelGrams
                        if overTotal {
                            warnings[i] = String(format: Self.overTotalWarningFormat, labelGrams, t)
                        }
                    }
                    labelBranch = .labelScaled
                } else {
                    let served = labels.map { rows[$0].labelServedGrams ?? 0 }
                    let servedSum = served.reduce(0, +)
                    for (k, i) in labels.enumerated() {
                        consumed[i] = servedSum > 0 ? t * served[k] / servedSum : t / Double(labels.count)
                        warnings[i] = String(format: Self.nothingEatenWarningFormat, t)
                    }
                    labelBranch = .labelScaled
                }
                for i in labels { rowBranch[i] = labelBranch }
                for i in free { rowBranch[i] = .noRemainder }
                plateBranch = labelBranch
                hybrid = false
            } else {
                // Label rows fixed; the free rows share what is left by the
                // standard split run on them alone.
                for i in labels {
                    consumed[i] = pinned[i]
                    rowBranch[i] = .labelFixed
                }
                let remainder = max(0, t - labelGrams)
                let sub = free.map { x.before[$0] }
                let subFused = x.fusedWeights.flatMap { fused in
                    fused.count == n ? free.map { fused[$0] } : nil
                }
                let r = attributeDetailed(before: sub, afterVolByKey: x.afterVolByKey, consumedMass: remainder,
                                          hybrid: Self.wantsHybrid(beforeKeys: Set(free.map(keyOf)),
                                                                   afterVolByKey: x.afterVolByKey),
                                          fusedWeights: subFused)
                for (k, i) in free.enumerated() {
                    consumed[i] = r.consumedMasses[k]
                    rowBranch[i] = r.branch
                }
                plateBranch = r.branch
                hybrid = r.hybrid
            }
        }

        let served: [Double] = x.plateFinished
            ? consumed
            : x.before.indices.map { i in
                rows[i].labelServedGrams
                    ?? x.before[i].volumeCM3 * (x.before[i].densityEntry?.density_mean ?? 0.9)
            }
        return WeightedSplitResult(consumed: consumed, served: served, rowBranch: rowBranch,
                                   plateBranch: plateBranch, hybrid: hybrid, warnings: warnings,
                                   userGrams: userGrams, labelGrams: labelGrams,
                                   remainder: total - userGrams - labelGrams)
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

    /// No-scale overlay of the label-serving anchors on the fused masses. A
    /// nil anchor passes the fused values through unchanged; a served anchor
    /// replaces served, and consumed becomes the counted pieces eaten when
    /// known, else served × the fused eaten fraction (present-but-uncounted
    /// leftovers). The fraction is clamped to 0…1 and guarded against a zero
    /// or non-finite fused served mass. Pure function (testable).
    nonisolated func anchoredConsumedMasses(
        fusedServed: [Double],
        fusedConsumed: [Double],
        anchoredServed: [Double?],
        anchoredEaten: [Double?]
    ) -> (served: [Double], consumed: [Double]) {
        var served = fusedServed
        var consumed = fusedConsumed
        for i in served.indices where i < consumed.count {
            guard i < anchoredServed.count, let anchorServed = anchoredServed[i] else { continue }
            served[i] = anchorServed
            if i < anchoredEaten.count, let eaten = anchoredEaten[i] {
                consumed[i] = eaten
            } else {
                let ratio = fusedServed[i] > 0 ? fusedConsumed[i] / fusedServed[i] : 1
                let fraction = ratio.isFinite ? min(max(ratio, 0), 1) : 1
                consumed[i] = anchorServed * fraction
            }
        }
        return (served, consumed)
    }

    /// `[Anchor] <name>: before n × p g <unit>, after m → consumed g (fused was g)`.
    /// A weighted plate compares against the standard split instead
    /// (`baselineLabel: "split"`).
    nonisolated static func anchorLogLine(
        name: String,
        anchor: (perPiece: Double, unit: String, before: Double, after: Double?),
        consumed: Double,
        unanchored: Double,
        baselineLabel: String = "fused"
    ) -> String {
        let after = anchor.after.map { String(format: "%.1f", $0) } ?? "-"
        return String(format: "[Anchor] %@: before %.1f × %.2f g %@, after %@ → consumed %.1f g (%@ was %.1f g)",
                      name, anchor.before, anchor.perPiece, anchor.unit, after, consumed, baselineLabel, unanchored)
    }

    /// Fusion outputs for one frame whose density priors may carry
    /// serving-derived swaps. `PhotoOnlyFusion.fuse` is not per-item: its
    /// base-plane bias is the smallest (V − llm/ρ) across the plate, so a
    /// swapped ρ on one item moves the bias and with it every other item's
    /// fused mass — a label on one product would move the grams of every
    /// unanchored food beside it. To keep the mixed-plate rule (unanchored
    /// items byte-identical to the unanchored plate) the frame is fused
    /// twice: a swapped item takes its value from the swapped plate, every
    /// other item from the untouched one. `legacyItems` nil — no anchoring —
    /// is a single `fuse` call, the pre-anchor path exactly.
    nonisolated static func fuseIsolatingDensitySwaps(
        items: [PhotoOnlyFusion.ItemInput],
        legacyItems: [PhotoOnlyFusion.ItemInput]?
    ) -> [PhotoOnlyFusion.ItemOutput] {
        let fused = PhotoOnlyFusion.fuse(items: items)
        guard let legacyItems, legacyItems.count == items.count else { return fused }
        let swapped = zip(items, legacyItems).map {
            $0.densityMean != $1.densityMean || $0.densityMax != $1.densityMax
        }
        guard swapped.contains(true) else { return fused }
        let legacy = PhotoOnlyFusion.fuse(items: legacyItems)
        return fused.indices.map { swapped[$0] ? fused[$0] : legacy[$0] }
    }

    /// After-plate piece counts summed per key, like the after volumes — but
    /// a key is reported only when EVERY segment of it was counted. The
    /// segmenter can split scattered leftovers into two segments of one
    /// food; a partial sum would under-report what is left and the anchored
    /// grams would come out high with no warning. Such a key is omitted
    /// (present but uncounted), so `piecesEaten` falls back to the
    /// volume/fusion estimate. Pure function (testable).
    nonisolated static func pieceCountsByKey(keys: [String], counts: [Double?]) -> [String: Double] {
        var sums: [String: Double] = [:]
        var uncounted = Set<String>()
        for (key, n) in zip(keys, counts) {
            if let n { sums[key, default: 0] += n } else { uncounted.insert(key) }
        }
        for key in uncounted { sums[key] = nil }
        return sums
    }

    /// Whether the after scan still shows any of `key`. Shared by the pieces
    /// rule and `itemFinished`, so "absent from the after plate" means one
    /// thing. Written as the negation of the legacy `<= 0` finished test,
    /// not as `> 0`: the two differ only for a non-finite sum, and the
    /// weighted path must keep its exact pre-anchor behaviour there (a NaN
    /// sum reads as present, not finished).
    nonisolated static func afterScanShows(_ key: String, in afterVolByKey: [String: Double]) -> Bool {
        !((afterVolByKey[key] ?? 0) <= 0)
    }

    /// Σ over food keys of max(0, before − after volume), cm³: the
    /// denominator of the plate's implied density (consumed ÷ this) in the
    /// `[Plate]` line and in History. Netted once PER KEY, not per
    /// component: a component's `volumeAfterCM3` is the after scan's sum for
    /// its whole key, so two before-items of one food (two fried eggs, or
    /// two names the density DB collapses to one key) each carry the same
    /// sum, and subtracting it from each copy would under-report ΔV by
    /// (n − 1) × that sum — or clamp it to zero and hide the line. A key
    /// that grew between scans (noise) contributes nothing rather than
    /// subtracting. Pure function (testable).
    nonisolated static func volumeEatenCM3(of components: [ConsumedComponent]) -> Double {
        var beforeByKey: [String: Double] = [:]
        var afterByKey: [String: Double] = [:]
        for c in components {
            beforeByKey[c.canonicalKey, default: 0] += c.volumeBeforeCM3
            // Equal across a key by construction; the larger one is kept so a
            // hand-built mismatch can only shrink ΔV, never inflate it.
            afterByKey[c.canonicalKey] = max(afterByKey[c.canonicalKey] ?? 0, c.volumeAfterCM3)
        }
        return beforeByKey.reduce(0) { $0 + max(0, $1.value - (afterByKey[$1.key] ?? 0)) }
    }

    /// The plate-level fusion verdict from one or both frames' per-item
    /// outputs: any item blended the LLM → fused, low-confidence when any
    /// such item's geometry and LLM disagreed; no LLM anywhere → geometry
    /// only. The no-scale branch publishes it; the `[Plate]` line reads it
    /// for a weighted plate too. Pure function (testable).
    nonisolated static func fusionState(of outputs: [PhotoOnlyFusion.ItemOutput]) -> PhotoOnlyFusionState {
        let anyLLM = outputs.contains { $0.usedLLM }
        let anyDisagree = outputs.contains { $0.usedLLM && $0.lowConfidence }
        return anyLLM ? (anyDisagree ? .fusedLowConfidence : .fused) : .geometryOnly
    }

    /// One before-item's mass diagnostics, assembled from what `compute()`
    /// already produced for it. Pure and static — nothing here changes a
    /// number — so its judgement calls are unit-tested rather than reasoned
    /// about: the prior's tag is "serving" when a serving-derived density
    /// replaced the chain's entry (the chain's tier no longer names the prior
    /// the masses used); the anchor is "serving" for a counted label serving
    /// even on a weighted plate, "llm" only on a no-scale plate (with a scale
    /// the LLM shapes the split but the scale sets the total), else the scale
    /// or nothing; and either of two independent doubts — the anchor
    /// disagreeing with every other estimate, or the fusion's geometry-vs-LLM
    /// gate — flags the row.
    nonisolated static func massDiagnostics(
        for c: FoodComponentResult,
        servingAnchor: ServingAnchor?,
        anchorServing: ServingSize?,
        overrideSource: NutritionOverrideSource?,
        llmGrams: Double?,
        fusion: PhotoOnlyFusion.ItemOutput?,
        anchorWarning: String?,
        splitBranch: SplitBranch?,
        usesScale: Bool
    ) -> MassDiagnostics {
        var d = MassDiagnostics()
        d.method = c.volumeMethod
        d.volumeDebug = c.volumeDebug
        d.volumeCM3PhotoOnly = c.volumeCM3PhotoOnly
        d.volumeMeasured = c.volumeMeasured
        d.densityPrior = c.densityEntry?.density_mean ?? 0.9
        if case .density(_, _, true)? = servingAnchor {
            d.densitySource = "serving"
        } else {
            d.densitySource = c.densitySource
        }
        d.servingSource = anchorServing.map {
            "\(overrideSource?.rawValue ?? "?"): \($0.householdText ?? ServingSize.gramsText($0.grams))"
        } ?? ""
        d.llmGrams = llmGrams
        d.fusedGrams = fusion?.massGrams
        d.usedLLM = fusion?.usedLLM ?? false
        d.lowConfidence = anchorWarning != nil || (fusion?.lowConfidence ?? false)
        d.splitBranch = splitBranch
        if case .pieces(_, _, _, _, true)? = servingAnchor { d.anchored = true }
        d.anchor = d.anchored
            ? "serving"
            : (!usesScale && d.usedLLM ? "llm" : (usesScale ? "scale" : "none"))
        return d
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

    /// Best-effort Gemini piece counts for one frame, aligned to `items`.
    /// Only items whose winning serving is countable (and whose key is not
    /// duplicated on the plate) are sent; every other slot is nil without a
    /// call, and no countable item means no call at all. Reached only on
    /// anchored plates (`compute()`'s `anchoring` gate).
    private func pieceCounts(frame: CapturedFrame, items: [FoodIdentification], skipKeys: Set<String>) async -> [Double?] {
        var slots = [Double?](repeating: nil, count: items.count)
        var sent: [Int] = []
        var requests: [PieceCountService.Item] = []
        for (i, food) in items.enumerated() {
            let key = canonicalKey(food.name)
            guard !skipKeys.contains(key),
                  let serving = ServingAnchoredMass.serving(for: resolutions[key]),
                  serving.isCountable, let count = serving.count, let unit = serving.unit else { continue }
            sent.append(i)
            requests.append(PieceCountService.Item(name: food.name, unit: unit,
                                                   bbox: food.normalizedBoundingBox, servingCount: count))
        }
        guard !requests.isEmpty else { return slots }
        let counts = await pieceCountService.count(image: frame.rgbImage, items: requests)
        for (i, n) in zip(sent, counts) { slots[i] = n }
        return slots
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
        let candidate = Self.postComputeAnchor(serving: resolution.anchorServing,
                                               consumedGrams: components[i].consumedMassGrams)
        guard let plate = weightedPlate, var row = components[i].weighted else {
            // No scale: the scan's serving arrived after the geometry ran, so
            // it cannot re-anchor the grams — but the row can still offer the
            // pieces stepper, or say what a rescan would use. Masses
            // unchanged, and an anchor the pipeline DID apply is never
            // overwritten by a scan that merely restates it or has nothing
            // anchorable.
            components[i] = components[i].withServingAnchor(
                Self.anchorAfterRescan(existing: components[i].servingAnchor, candidate: candidate))
            recomputeTotals()
            return
        }
        // Weighted: the scale total is known, so the label CAN set this
        // food's grams — count its pieces on the stored photos, hold the row
        // there and let the other foods share the rest.
        switch Self.weightedRescan(existing: components[i].servingAnchor, candidate: candidate,
                                   hasLabelPin: row.labelPin != nil || row.computePin != nil,
                                   isSkipKey: plate.skipKeys.contains(key)) {
        case .keep:
            recomputeTotals()
        case .count(let anchor):
            Self.dropLabelPin(&row)
            let token = UUID()
            row.pendingCount = token
            // A count of the old serving's unit must never be multiplied by
            // the new serving's grams per piece.
            resolutions[key]?.pieceCount = nil
            resolutions[key]?.pieceCountAfter = nil
            components[i] = components[i].withServingAnchor(anchor).withWeighted(row)
            resplitWeightedPlate()
            launchLabelCount(rowID: componentID, token: token)
        case .free(let anchor):
            Self.dropLabelPin(&row)
            row.pendingCount = nil
            resolutions[key]?.pieceCount = nil
            resolutions[key]?.pieceCountAfter = nil
            components[i] = components[i].withServingAnchor(anchor).withWeighted(row)
            resplitWeightedPlate()
        }
    }

    /// A rescan replaced the serving: the old count and anything derived
    /// from it go. A slider value stays — it is grams, not pieces.
    private static func dropLabelPin(_ row: inout WeightedRow) {
        row.computePin = nil
        row.labelServedGrams = nil
        row.labelWarning = nil
        if case .pieces? = row.userPin { row.userPin = nil }
    }

    /// What a label scanned on a weighted results row does. A row already
    /// held by a count keeps it when the scan restates its serving or has
    /// nothing countable (a grams-only panel says nothing about pieces). A
    /// new countable serving is counted — unless its key is duplicated on the
    /// plate, where one count cannot be attributed to either copy. Anything
    /// else frees the row; an unheld row keeps the no-scale anchor rule.
    nonisolated static func weightedRescan(existing: ServingAnchor?, candidate: ServingAnchor?,
                                           hasLabelPin: Bool, isSkipKey: Bool) -> WeightedRescan {
        if hasLabelPin {
            guard let candidate else { return .keep }
            if let existing, existing.describesSameServing(as: candidate) { return .keep }
        }
        if case .pieces? = candidate, !isSkipKey, let candidate { return .count(candidate) }
        return .free(hasLabelPin ? candidate : anchorAfterRescan(existing: existing, candidate: candidate))
    }

    /// Re-runs the weighted split on the frozen inputs with every row's
    /// current pins — the same `weightedSplit` `compute()` ran, so the same
    /// pins give the same grams. The headline stays the scale total. No-op
    /// without a weighted plate or when the rows no longer match it.
    func resplitWeightedPlate(log: Bool = true) {
        guard let plate = weightedPlate else { return }
        guard components.map(\.id) == plate.rowIDs, components.allSatisfy({ $0.weighted != nil }) else {
            print("[Split] rows mismatch — re-split skipped")
            return
        }
        let inputs = components.map { $0.weighted!.input }
        let r = weightedSplit(plate.inputs, rows: inputs)
        // A row the user pinned shows, as its estimate and Reset target,
        // what it would get with its own pin released under every OTHER
        // row's current pins — so Reset lands exactly on the number shown.
        var released: [Int: Double] = [:]
        for (i, c) in components.enumerated() where c.weighted?.userPin != nil {
            var row = c.weighted!
            row.userPin = nil
            var alternative = inputs
            alternative[i] = row.input
            released[i] = weightedSplit(plate.inputs, rows: alternative).consumed[i]
        }
        components = Self.applyingWeightedSplit(r, to: components, releasedEstimates: released)
        consumedMassGrams = plate.inputs.total
        usedHybrid = r.hybrid
        recomputeTotals()
        if log { print(MassLog.splitLine(r, total: plate.inputs.total)) }
    }

    /// Writes a split's answer into the rows: grams, served, outcome, split
    /// warning, and a `.pieces` anchor's `appliedAtCompute` — true exactly
    /// when the row's grams ARE its label pieces. Pure (testable).
    nonisolated static func applyingWeightedSplit(_ r: WeightedSplitResult, to components: [ConsumedComponent],
                                                  releasedEstimates: [Int: Double] = [:]) -> [ConsumedComponent] {
        components.enumerated().map { i, c in
            guard var row = c.weighted, i < r.consumed.count else { return c }
            row.outcome = r.rowBranch[i]
            row.splitWarning = r.warnings[i]
            var anchor = c.servingAnchor
            if case .pieces(let perPiece, let unit, let served, let left, _)? = anchor {
                anchor = .pieces(perPieceGrams: perPiece, unit: unit, served: served, left: left,
                                 appliedAtCompute: r.rowBranch[i] == .labelFixed)
            }
            var updated = c.resplit(consumed: r.consumed[i], served: r.served[i],
                                    estimate: releasedEstimates[i] ?? r.consumed[i],
                                    servingAnchor: anchor, weighted: row)
            updated.diagnostics.splitBranch = r.rowBranch[i]
            return updated
        }
    }

    /// Counts the scanned food's pieces on the stored before (and, when the
    /// after scan ran, after) photos — the scanned item only — then finishes
    /// the row. The prompt is `compute()`'s piece-count prompt for this food.
    private func launchLabelCount(rowID: UUID, token: UUID) {
        guard let plate = weightedPlate, let k = plate.rowIDs.firstIndex(of: rowID) else {
            finishLabelCount(rowID: rowID, token: token, beforeCount: nil, afterCount: nil)
            return
        }
        // A weighted plate always has its before frame (`compute()` needed
        // it); only a test builds one without, and drives
        // `finishLabelCount` itself with the row's token.
        guard let beforeFrame else { return }
        let food = plate.inputs.before[k].food
        let key = canonicalKey(food.name)
        let afterItems = plate.afterItems.filter { self.canonicalKey($0.name) == key }
        let afterFrame = plate.inputs.afterState == .scanned ? self.afterFrame : nil
        Task {
            async let beforeCounts = self.pieceCounts(frame: beforeFrame, items: [food], skipKeys: plate.skipKeys)
            var afterCount: Double? = nil
            if let afterFrame, !afterItems.isEmpty {
                let counts = await self.pieceCounts(frame: afterFrame, items: afterItems, skipKeys: plate.skipKeys)
                afterCount = Self.pieceCountsByKey(keys: afterItems.map { _ in key }, counts: counts)[key]
            }
            let before = await beforeCounts
            self.finishLabelCount(rowID: rowID, token: token, beforeCount: before.first ?? nil, afterCount: afterCount)
        }
    }

    /// A results-screen count landed. Ignored when a newer scan or a stepper
    /// move superseded it (`token`). Otherwise the row gets the pin
    /// `compute()` would have given the same count — same `labelPin`, same
    /// served grams, same plausibility flag — and the plate re-splits. A
    /// failed count leaves the row free with its stepper.
    func finishLabelCount(rowID: UUID, token: UUID, beforeCount: Double?, afterCount: Double?) {
        guard let plate = weightedPlate,
              let i = components.firstIndex(where: { $0.id == rowID }),
              var row = components[i].weighted, row.pendingCount == token,
              let k = plate.rowIDs.firstIndex(of: rowID) else { return }
        row.pendingCount = nil
        let key = components[i].canonicalKey
        resolutions[key]?.pieceCount = beforeCount
        resolutions[key]?.pieceCountAfter = afterCount
        var anchor = components[i].servingAnchor
        if let a = ServingAnchoredMass.pieceAnchor(for: resolutions[key]) {
            let c = plate.inputs.before[k]
            row.computePin = Self.labelPin(anchor: a, presentAfter: Self.afterScanShows(key, in: plate.inputs.afterVolByKey),
                                           afterState: plate.inputs.afterState, volume: c.volumeCM3,
                                           volumeAfter: plate.inputs.afterVolByKey[key] ?? 0)
            row.labelServedGrams = a.before * a.perPiece
            let geometry = c.volumeCM3 * (c.densityEntry?.density_mean ?? 0.9)
            row.labelWarning = ServingAnchoredMass.anchorPlausible(
                anchoredGrams: a.before * a.perPiece, geometryGrams: geometry,
                llmGrams: k < plate.llmGrams.count ? plate.llmGrams[k] : nil)
                ? nil : "Piece count looks off — check the pieces stepper"
            anchor = .pieces(perPieceGrams: a.perPiece, unit: a.unit, served: a.before, left: a.after,
                             appliedAtCompute: false)
        }
        components[i] = components[i].withServingAnchor(anchor).withWeighted(row)
        resplitWeightedPlate()
    }

    /// Which anchor a row keeps after a results-screen scan. The masses do
    /// not change here, so an anchor `compute()` applied stays true as long
    /// as the new serving restates it — the counted caption and the
    /// provenance badge remain correct — and a scan with nothing anchorable
    /// (a grams-only panel) must not erase it either. A post-compute anchor
    /// simply tracks the latest scan: replaced by a new serving, dropped
    /// when the new scan has none. A genuinely different serving always
    /// replaces, never as applied.
    nonisolated static func anchorAfterRescan(existing: ServingAnchor?, candidate: ServingAnchor?) -> ServingAnchor? {
        guard let candidate else {
            return existing?.appliedAtCompute == true ? existing : nil
        }
        if let existing, existing.appliedAtCompute, existing.describesSameServing(as: candidate) {
            return existing
        }
        return candidate
    }

    /// The anchor a serving learned AFTER `compute()` can offer: a countable
    /// serving → pieces at the current grams (so the stepper moves them by
    /// grams-per-piece from where they are); a volume-type one → the density
    /// a rescan would use. Never `appliedAtCompute`: the masses did not use it.
    nonisolated static func postComputeAnchor(serving: ServingSize?, consumedGrams: Double) -> ServingAnchor? {
        guard let serving else { return nil }
        if let perPiece = serving.perPieceGrams, let unit = serving.unit, perPiece > 0 {
            let pieces = (consumedGrams / perPiece * 2).rounded() / 2
            return .pieces(perPieceGrams: perPiece, unit: unit, served: pieces, left: nil, appliedAtCompute: false)
        }
        if let density = serving.derivedDensity {
            return .density(gPerCM3: density, servingText: serving.equationText, appliedAtCompute: false)
        }
        return nil
    }

    /// Pieces stepper: the user says how many pieces of the label serving
    /// they ate. Snaps to halves. On a weighted plate the count holds the
    /// row and the other foods share the rest of the scale total (stepping
    /// back to the photo count hands the row back to it); without a scale it
    /// routes through `setConsumedMass`, so the grams, macros and plate
    /// totals follow exactly as a slider move would.
    func setPiecesEaten(_ pieces: Double, for componentID: UUID) {
        guard let i = components.firstIndex(where: { $0.id == componentID }),
              case .pieces(let perPiece, let unit, _, _, _)? = components[i].servingAnchor,
              perPiece > 0, pieces.isFinite else { return }
        let snapped = max(0, (pieces * 2).rounded() / 2)
        guard weightedPlate != nil, var row = components[i].weighted else {
            setConsumedMass(snapped * perPiece, for: componentID)
            return
        }
        // Stepping back to the count the stepper showed before the user
        // touched it hands the row back: the photo count (as the stepper
        // displays it, to the half piece), or — when the count failed — the
        // split share the row started from.
        let baseline: Double? = {
            if let pin = row.computePin {
                return abs(pin.perPieceGrams - perPiece) < 1e-9 ? max(0, (pin.piecesEaten * 2).rounded() / 2) : nil
            }
            let start = components[i].estimatedConsumedMassGrams
            return start.isFinite ? max(0, (start / perPiece * 2).rounded() / 2) : nil
        }()
        if snapped == baseline {
            row.userPin = nil
        } else {
            row.userPin = .pieces(LabelPin(perPieceGrams: perPiece, unit: unit, piecesEaten: snapped, source: .stepper))
        }
        row.pendingCount = nil
        components[i] = components[i].withWeighted(row)
        resplitWeightedPlate()
    }

    /// Why the portion slider cannot move this row, or nil. On a weighted
    /// plate the scale fixes the total, so a row the user has not set can
    /// move only when another food is free to absorb the change; a single
    /// food, or the last free one, is "set by the scale total". A row the
    /// user already set — with the slider or the stepper — stays movable so
    /// it can always be reset.
    func portionLockReason(for componentID: UUID) -> String? {
        guard weightedPlate != nil,
              let row = components.first(where: { $0.id == componentID })?.weighted else { return nil }
        if row.userPin != nil { return nil }
        let anotherFree = components.contains { c in
            c.id != componentID && c.weighted?.input.pin == .free
        }
        guard !anotherFree else { return nil }
        let anotherRow = components.contains { $0.id != componentID && $0.weighted != nil }
        return anotherRow ? "Set by the scale total — change another food or the pieces stepper"
                          : "Set by the scale total"
    }

    /// Portion slider: the user says how much of one food they actually ate.
    /// On a weighted plate the value holds the row and the other free foods
    /// share the rest of the scale total, so the total never drifts; it is
    /// clamped to what the other held rows leave, and Reset (back to the
    /// estimate) releases the row. Without a scale the headline consumed
    /// grams becomes the sum of the rows — every attribution path already
    /// makes the rows sum to it, so this moves the total by exactly the
    /// user's delta.
    func setConsumedMass(_ grams: Double, for componentID: UUID) {
        guard let i = components.firstIndex(where: { $0.id == componentID }) else { return }
        if let plate = weightedPlate, var row = components[i].weighted {
            guard portionLockReason(for: componentID) == nil else { return }
            let g = grams.isFinite ? max(grams, 0) : 0
            let othersHeld = components.indices.filter { $0 != i }.reduce(0.0) { sum, j in
                switch components[j].weighted?.input.pin {
                case .user(let u)?: return sum + u
                case .label(let pin)?: return sum + pin.grams
                default: return sum
                }
            }
            let clamped = min(g, max(0, plate.inputs.total - othersHeld))
            let estimate = components[i].estimatedConsumedMassGrams
            // Release when either the asked-for or the clamped value is the
            // estimate: Reset works even under a tight clamp, and a clamp can
            // never leave a pin that sits invisibly on the estimate.
            if abs(g - estimate) < 0.5 || abs(clamped - estimate) < 0.5 {
                row.userPin = nil
            } else {
                row.userPin = .grams(clamped)
            }
            components[i] = components[i].withWeighted(row)
            resplitWeightedPlate(log: false)
            return
        }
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

#if DEBUG
// MARK: - Screenshot fixture (Debug builds only)

extension ConsumedViewModel {
    /// The flow paused on the fixture's screen with the fixture's meal: the
    /// food check, the before weigh-in, or the results. Nil for the tab
    /// screens, whose mode buttons start a normal flow. See
    /// `ScreenshotFixture`.
    convenience init?(screenshot fixture: ScreenshotFixture) {
        guard fixture.flowQuality != nil else { return nil }
        self.init()
        let meal = fixture.meal
        quality = (meal.mode ?? .photoWeight).quality
        let foods = meal.foods.map {
            FoodIdentification(name: $0.name,
                               normalizedBoundingBox: CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                               isGranular: false,
                               alternatives: $0.alternatives ?? [])
        }
        switch fixture.screen {
        case .confirm:
            pendingFoods = foods
            step = .confirmBefore
        case .weigh:
            beforeFoods = foods
            step = .weighBefore
        case .results, .perfood, .home, .history:
            loadScreenshotResults(meal, defaultMode: nil, photo: fixture.image(at: meal.photo))
        }
    }

    /// The results state `compute()` publishes, built from the fixture's
    /// grams and per-100 g values through the app's own types and rules, so
    /// nothing on screen goes beyond the inputs: `ConsumedComponent` scales
    /// the macros (edible fraction from `RefuseAdjustment`, discounted only
    /// for a finished food), `recomputeTotals()` sums the plate, and
    /// `wantsHybrid` picks the weighted caption. A food's after-scan volume
    /// is its leftover share of the before volume. Weighted rows carry no
    /// split state, so the portion slider behaves as on a no-scale plate.
    func loadScreenshotResults(_ meal: ScreenshotFixture.Meal, defaultMode: ScreenshotFixture.Mode?, photo: UIImage?) {
        let mode = meal.mode ?? defaultMode ?? .photoWeight
        quality = mode.quality
        beforeFrame = photo.map { CapturedFrame(pointCloud: PointCloud(), rgbImage: $0) }

        let keys = meal.foods.map { canonicalKey($0.name) }
        var afterVolByKey: [String: Double] = [:]
        var leftoverKeys = Set<String>()
        for (food, key) in zip(meal.foods, keys) {
            let served = max(food.servedGrams, 0)
            let left = min(max(food.leftoverGrams ?? 0, 0), served)
            guard left > 0 else { continue }
            leftoverKeys.insert(key)
            afterVolByKey[key, default: 0] += served > 0 ? (food.volumeCM3 ?? 0) * left / served : 0
        }

        components = zip(meal.foods, keys).map { food, key in
            let served = max(food.servedGrams, 0)
            let left = min(max(food.leftoverGrams ?? 0, 0), served)
            let source = Self.screenshotSource(food.source)
            let nutrition = NutritionPer100g(
                foodName: food.name,
                calories: food.per100g.kcal,
                protein: food.per100g.protein,
                carbohydrates: food.per100g.carbs,
                fat: food.per100g.fat,
                fiber: food.per100g.fiber ?? 0,
                fdcId: food.fdcId,
                isEstimate: source == .estimate,
                matchedDescription: food.matchedDescription,
                source: source,
                sourceDetail: food.sourceDetail)
            return ConsumedComponent(
                name: food.name,
                foodName: food.name,
                canonicalKey: key,
                consumedMassGrams: served - left,
                servedMassGrams: served,
                volumeBeforeCM3: food.volumeCM3 ?? 0,
                volumeAfterCM3: afterVolByKey[key] ?? 0,
                itemFinished: !leftoverKeys.contains(key),
                nutrition: nutrition,
                edibleFraction: RefuseAdjustment.edibleFraction(for: nutrition, name: food.name))
        }

        let rowsTotal = components.reduce(0) { $0 + $1.consumedMassGrams }
        if mode == .photoWeight {
            weightBeforeGrams = meal.beforeGrams ?? 0
            weightAfterGrams = meal.afterGrams ?? 0
            let scale = weightBeforeGrams - weightAfterGrams
            consumedMassGrams = scale > 0 ? scale : rowsTotal
            if scale > 0, abs(scale - rowsTotal) >= 0.5 {
                print("[Screenshot] the foods' eaten grams add up to \(rowsTotal) g, but the scale says \(scale) g")
            }
            usedHybrid = Self.wantsHybrid(beforeKeys: Set(keys), afterVolByKey: afterVolByKey)
            photoOnlyFusionState = .none
        } else {
            consumedMassGrams = rowsTotal
            usedHybrid = true
            photoOnlyFusionState = .fused
        }
        recomputeTotals()
        step = .results
    }

    /// The row `ConsumedResultsView.save()` inserts for this state.
    func screenshotMealEntry(at timestamp: Date) -> MealEntry {
        MealEntry(
            timestamp: timestamp,
            photoData: beforeFrame?.rgbImage.jpegData(compressionQuality: 0.7),
            totalCalories: consumedMacros.calories,
            totalProtein: consumedMacros.protein,
            totalCarbs: consumedMacros.carbohydrates,
            totalFat: consumedMacros.fat,
            totalFiber: consumedMacros.fiber,
            scaledWeightGrams: consumedMassGrams,
            mealType: "consumed",
            grossWeightBefore: weightBeforeGrams,
            grossWeightAfter: weightAfterGrams,
            consumedWeightGrams: consumedMassGrams,
            volumeEatenCM3: Self.volumeEatenCM3(of: components),
            components: components.map(ConsumedResultsView.makeFoodComponent)
        )
    }

    private static func screenshotSource(_ text: String?) -> NutritionSource {
        guard let text else { return .usda }
        let all: [NutritionSource] = [.usda, .brandDB, .nutritionLabel, .webSearch, .cofid, .estimate]
        if let match = all.first(where: {
            $0.rawValue.caseInsensitiveCompare(text) == .orderedSame
                || $0.displayName.caseInsensitiveCompare(text) == .orderedSame
        }) {
            return match
        }
        fatalError("[Screenshot] unknown source \"\(text)\". Use one of: \(all.map(\.displayName).joined(separator: ", "))")
    }
}
#endif
