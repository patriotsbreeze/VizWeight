import SwiftUI
import SwiftData

struct ConsumedResultsView: View {
    @ObservedObject var vm: ConsumedViewModel
    @Environment(\.modelContext) private var modelContext
    var onDone: () -> Void

    /// Food being scanned from the results list, and whether its barcode or
    /// its Nutrition Facts panel was asked for.
    private struct ScanRequest: Identifiable {
        let id = UUID()
        let component: ConsumedComponent
        let mode: ScanMode
    }

    @State private var scanRequest: ScanRequest?

    private let fatColor = Color(red: 0.3, green: 0.7, blue: 1.0)

    var body: some View {
        #if DEBUG
        ScrollViewReader { proxy in
            results
                .onAppear {
                    // Screenshot fixture `perfood`: the per-food card on top.
                    guard ScreenshotFixture.active?.screen == .perfood else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(ScreenshotFixture.perFoodCardID, anchor: .top)
                    }
                }
        }
        #else
        results
        #endif
    }

    private var results: some View {
        ScrollView {
            VStack(spacing: 24) {
                consumedCard
                perFoodCard
                    #if DEBUG
                    .id(ScreenshotFixture.perFoodCardID)
                    #endif
                additionalInfo
                saveButton
            }
            .padding(20)
        }
        .sheet(item: $scanRequest) { request in
            LabelScanView(foodName: request.component.name, mode: request.mode) { outcome in
                vm.applyNutritionOverride(outcome, to: request.component.id)
            }
        }
    }

    // MARK: Headline consumed

    private var consumedCard: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text(vm.consumedMacros.calories.wholeKcalText)
                    .font(.system(size: 52, weight: .bold, design: .rounded))
                    .foregroundColor(.vizText)
                Text("calories consumed")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }

            MacroRingView(macros: vm.consumedMacros, diameter: 180)
            MacroBarView(macros: vm.consumedMacros)
                .padding(.horizontal)

            HStack(spacing: 0) {
                MacroTile(label: "Protein", value: vm.consumedMacros.protein, unit: "g", color: .vizGreen)
                Divider().frame(height: 40)
                MacroTile(label: "Carbs", value: vm.consumedMacros.carbohydrates, unit: "g", color: .vizAmber)
                Divider().frame(height: 40)
                MacroTile(label: "Fat", value: vm.consumedMacros.fat, unit: "g", color: fatColor)
                Divider().frame(height: 40)
                MacroTile(label: "Fiber", value: vm.consumedMacros.fiber, unit: "g", color: .secondary)
            }

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: noScaleIcon)
                        .foregroundColor(noScaleWarning ? .vizAmber : .secondary)
                    Text(noScaleCaption)
                        .font(.caption)
                        .foregroundColor(noScaleWarning ? .vizAmber : .secondary)
                }

                // Guideline 1.4.1: say plainly that these are estimates.
                Text("Estimate only. Numbers can be off, more so without a scale. Not medical advice.")
                    .font(.caption)
                    .foregroundColor(Color.vizText.opacity(0.6))
                    .multilineTextAlignment(.center)
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    /// Caption under the consumed total. Weighted: unchanged. No-scale: reflects
    /// whether the AI portion check ran and agreed (mirrors ResultsView).
    private var noScaleCaption: String {
        let grams = String(format: "%.0f", vm.consumedMassGrams)
        if vm.quality.requiresWeight {
            return "Ate \(grams)g  ·  \(vm.usedHybrid ? "per-food estimate" : "proportional estimate")"
        }
        switch vm.photoOnlyFusionState {
        case .fused:
            return "Ate ~\(grams)g — estimated from scans + AI portion check"
        case .fusedLowConfidence:
            return "Ate ~\(grams)g — low confidence, scan and AI portion estimates disagree"
        default:
            return "Ate ~\(grams)g — estimated from scan volumes, no scale"
        }
    }

    private var noScaleWarning: Bool {
        !vm.quality.requiresWeight && vm.photoOnlyFusionState == .fusedLowConfidence
    }

    private var noScaleIcon: String {
        if vm.quality.requiresWeight { return "scalemass" }
        return noScaleWarning ? "exclamationmark.triangle" : "camera.viewfinder"
    }

    // MARK: Per-food (with provenance and label scan)

    /// Promoted out of the disclosure group: the Source caption is the answer
    /// to "where did this number come from?" and has to be visible by default.
    private var perFoodCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Per-food consumed", systemImage: "list.bullet.rectangle")
                .font(.headline)
                .foregroundColor(.vizText)

            ForEach(vm.components) { comp in
                ConsumedFoodRow(
                    component: comp,
                    grams: Binding(
                        get: { vm.components.first { $0.id == comp.id }?.consumedMassGrams ?? comp.consumedMassGrams },
                        set: { vm.setConsumedMass($0, for: comp.id) }),
                    serving: servingInfo(for: comp),
                    scanKind: vm.resolutions[comp.canonicalKey]?.labelScan?.sourceKind,
                    onScanBarcode: { scanRequest = ScanRequest(component: comp, mode: .barcode) },
                    onScanLabel: { scanRequest = ScanRequest(component: comp, mode: .label) },
                    onPiecesEaten: { vm.setPiecesEaten($0, for: comp.id) },
                    portionLockReason: vm.portionLockReason(for: comp.id))
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    /// The label serving the nutrition source knows for this food — the
    /// winner's first, then any other carried payload's (`FoodResolution.
    /// serving`). Lets the slider talk in that serving's own unit
    /// ("2 cookies") as well as grams.
    private func servingInfo(for comp: ConsumedComponent) -> ServingSize? {
        vm.resolutions[comp.canonicalKey]?.serving
    }

    // MARK: Additional information (served / leftover)

    private var additionalInfo: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text("Served and leftover figures are plate-free estimates from the 3D scan and may be rougher than the consumed total.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                servedLeftoverRow(title: "Served (full meal)", macros: vm.servedMacros)
                servedLeftoverRow(title: "Leftover", macros: vm.leftoverMacros)
            }
            .padding(.top, 12)
        } label: {
            Label("Additional Information", systemImage: "info.circle")
                .font(.headline)
                .foregroundColor(.vizText)
        }
        .tint(.vizGreen)
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private func servedLeftoverRow(title: String, macros: MealMacros) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.vizText)
            Spacer()
            Text("\(macros.calories.wholeKcalText) kcal")
                .font(.system(size: 14, weight: .bold, design: .monospaced))
                .foregroundColor(.secondary)
        }
    }

    // MARK: Save

    private var saveButton: some View {
        Button(action: save) {
            HStack(spacing: 10) {
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 18, weight: .semibold))
                Text("Save Meal")
                    .font(.system(size: 17, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(Color.vizGreen)
            .foregroundColor(.white)
            .cornerRadius(16)
        }
        // A results-screen piece count is still running: the grams it sets
        // are not in yet.
        .disabled(vm.labelCountPending)
        .opacity(vm.labelCountPending ? 0.5 : 1)
        .padding(.bottom, 20)
    }

    private func save() {
        let beforePhoto = vm.beforeFrame?.rgbImage.jpegData(compressionQuality: 0.7)
        let afterPhoto = vm.afterFrame?.rgbImage.jpegData(compressionQuality: 0.7)

        let components = vm.components.map(Self.makeFoodComponent)

        let meal = MealEntry(
            timestamp: Date(),
            photoData: beforePhoto,
            totalCalories: vm.consumedMacros.calories,
            totalProtein: vm.consumedMacros.protein,
            totalCarbs: vm.consumedMacros.carbohydrates,
            totalFat: vm.consumedMacros.fat,
            totalFiber: vm.consumedMacros.fiber,
            scaledWeightGrams: vm.consumedMassGrams,
            mealType: "consumed",
            photoDataAfter: afterPhoto,
            grossWeightBefore: vm.weightBeforeGrams,
            grossWeightAfter: vm.weightAfterGrams,
            consumedWeightGrams: vm.consumedMassGrams,
            volumeEatenCM3: ConsumedViewModel.volumeEatenCM3(of: vm.components),
            components: components
        )

        modelContext.insert(meal)
        try? modelContext.save()
        onDone()
    }

    /// The persisted row for one component. Only an applied anchor is
    /// recorded: a serving that never set these grams — scanned on this
    /// screen after a no-scale plate was measured, or a weighted label row
    /// the split rescaled to the scale total — must not be described in
    /// History as label-serving pieces, and
    /// the density column keeps its real served ÷ volume ratio. A pieces
    /// anchor set the grams from the label, so for it served ÷ volume is not
    /// a density of anything — the prior is stored instead. That holds only
    /// for a positive grams-per-piece: History's pieces line requires one
    /// (`MealDetailView.massLine`), so a countable serving parsed with 0 g is
    /// classified here exactly as History will read it — no anchor, ratio
    /// stored — rather than filing the prior under a label History then
    /// prints as a ratio. The mass diagnostics ride along so History can show
    /// which estimator and prior produced the grams. Static and nonisolated
    /// so a test can pin the mapping without a model container.
    nonisolated static func makeFoodComponent(_ c: ConsumedComponent) -> FoodComponent {
        let anchorKind: String
        let pieceUnit: String
        let perPiece: Double
        switch c.servingAnchor {
        case .pieces(let perPieceGrams, let unit, _, _, true)? where perPieceGrams > 0:
            (anchorKind, pieceUnit, perPiece) = ("pieces", unit, perPieceGrams)
        case .density(_, _, true)?:
            (anchorKind, pieceUnit, perPiece) = ("density", "", 0)
        default:
            (anchorKind, pieceUnit, perPiece) = ("", "", 0)
        }
        return FoodComponent(
            name: c.name,
            resolvedMassGrams: c.consumedMassGrams,
            volumeCM3: c.volumeBeforeCM3,
            densityGPerCM3: anchorKind == "pieces"
                ? c.diagnostics.densityPrior
                : (c.volumeBeforeCM3 > 0 ? c.servedMassGrams / c.volumeBeforeCM3 : 1.0),
            calories: c.consumedMacros.calories,
            protein: c.consumedMacros.protein,
            carbs: c.consumedMacros.carbohydrates,
            fat: c.consumedMacros.fat,
            fiber: c.consumedMacros.fiber,
            volumeDebug: c.diagnostics.volumeDebug,
            nutritionSource: c.nutrition.source.rawValue,
            matchedDescription: c.nutrition.matchedDescription ?? "",
            sourceDetail: c.nutrition.sourceDetail ?? "",
            portionAdjusted: c.portionAdjusted,
            servingAnchor: anchorKind,
            pieceUnit: pieceUnit,
            perPieceGrams: perPiece,
            piecesEaten: perPiece > 0 ? c.consumedMassGrams / perPiece : 0,
            volumeMethod: c.diagnostics.method,
            volumeCM3PhotoOnly: c.diagnostics.volumeCM3PhotoOnly,
            densityPriorGPerCM3: c.diagnostics.densityPrior,
            densitySource: c.diagnostics.densitySource,
            servedFromVolume: servedFromVolume(c)
        )
    }

    /// Whether the served grams are volume × the density prior — the legacy
    /// weighted estimate, a geometry-only fusion, or a serving-derived
    /// density swapped in as the prior — as opposed to a number the scale
    /// (plate finished), the LLM fusion or a counted label serving produced.
    /// Decides whether History may call served ÷ volume a density. Compared
    /// exactly: `compute()` forms the product from the same two operands, so
    /// a served mass that came from it reproduces bit for bit, and one that
    /// did not has no reason to land on it.
    nonisolated static func servedFromVolume(_ c: ConsumedComponent) -> Bool {
        c.volumeBeforeCM3 > 0 && c.servedMassGrams == c.volumeBeforeCM3 * c.diagnostics.densityPrior
    }
}

/// One food in the consumed results: name, grams, the Source caption that says
/// which tier the numbers came from, a portion slider to correct the grams,
/// any caveats, and "Scan barcode" / "Scan label" buttons to replace the
/// profile with the product's Branded row or its printed Nutrition Facts.
struct ConsumedFoodRow: View {
    let component: ConsumedComponent
    /// Consumed grams; writes go to `ConsumedViewModel.setConsumedMass`.
    @Binding var grams: Double
    /// The food's label serving, when the source knows one.
    var serving: ServingSize? = nil
    /// Which kind of scan currently backs this food, if any — that pill reads
    /// "Rescan …" so the user can tell which button they already used.
    var scanKind: LabelScanOutcome.SourceKind? = nil
    let onScanBarcode: () -> Void
    let onScanLabel: () -> Void
    /// Pieces stepper writes; nil falls back to writing `grams` directly.
    var onPiecesEaten: ((Double) -> Void)? = nil
    /// Why the portion slider is locked (weighted plate), or nil.
    var portionLockReason: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.name.capitalized)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.vizText)
                    Text("\(String(format: "%.0f", component.consumedMassGrams))g of \(String(format: "%.0f", component.servedMassGrams))g served · \(String(format: "%.0f", component.volumeBeforeCM3)) cm³")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    SourceCaption(source: component.nutrition.source,
                                  detail: component.nutrition.sourceDetail,
                                  description: component.nutrition.displayDescription)
                }
                Spacer(minLength: 8)
                Text("\(component.consumedMacros.calories.wholeKcalText) kcal")
                    .font(.system(size: 14, weight: .bold, design: .monospaced))
                    .foregroundColor(.vizAmber)
            }

            PortionSlider(estimateGrams: component.estimatedConsumedMassGrams,
                          grams: $grams,
                          serving: serving,
                          lockedReason: portionLockReason)
                .padding(.top, 2)

            if case .pieces(let perPiece, let unit, let served, let left, let applied)? = component.servingAnchor,
               perPiece > 0 {
                piecesStepper(perPiece: perPiece, unit: unit, served: served, left: left, applied: applied)
            }

            HStack(spacing: 8) {
                scanPill(scanKind == .barcode ? "Rescan barcode" : "Scan barcode",
                         systemImage: "barcode", action: onScanBarcode)
                scanPill(scanKind == .label ? "Rescan label" : "Scan label",
                         systemImage: "doc.text.viewfinder", action: onScanLabel)
            }

            if component.nutrition.isEstimate {
                ConfidenceBadge(
                    icon: "questionmark.circle.fill",
                    text: "Nutrition estimated — no database match. Scan the label for exact values.",
                    color: .orange
                )
            }
            if component.edibleFraction < 1.0 {
                ConfidenceBadge(
                    icon: "scissors",
                    text: "Counting \(Int(component.edibleFraction * 100))% as edible — peel/pit/shell/bone excluded",
                    color: .vizGreen
                )
            }
            anchorBadge
            ForEach(Array((component.warnings + Self.weightedWarnings(component.weighted)).enumerated()),
                    id: \.offset) { _, warning in
                ConfidenceBadge(icon: "exclamationmark.triangle.fill", text: warning, color: .vizAmber)
            }
        }
        .padding(12)
        .background(Color.vizBackground)
        .cornerRadius(10)
    }

    // MARK: Serving anchor (pieces stepper, provenance badges)

    /// Under the slider when the food's label serving is countable: the grams
    /// stepped in whole/half pieces ("4 cookies · 11.3 g each"), with what
    /// the photo counted. Every step goes through the same write path as the
    /// slider, so the two controls never disagree.
    private func piecesStepper(perPiece: Double, unit: String, served: Double, left: Double?, applied: Bool) -> some View {
        let current = Self.snappedPieces(grams: pinnedGrams, perPiece: perPiece)
        let upper = Self.stepperUpperBound(served: served, current: current,
                                           estimateGrams: component.estimatedConsumedMassGrams, perPiece: perPiece)
        let q = ServingSize.formatQuantity(current, unit: unit)
        let piecesText = "\(q.text) \(ServingSize.inflect(unit, plural: q.value != 1))"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 8) {
                Label("Pieces eaten", systemImage: "number.square")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.vizText)
                Spacer()
                Text("\(piecesText) · \(String(format: "%.1f", perPiece)) g each")
                    .font(.caption)
                    .foregroundColor(.vizText)
                    .lineLimit(1)
                Stepper("", value: piecesBinding(perPiece: perPiece), in: 0...upper, step: 0.5)
                    .labelsHidden()
                    .tint(.vizGreen)
            }
            HStack(spacing: 6) {
                if component.weighted?.pendingCount != nil {
                    ProgressView().controlSize(.mini)
                }
                Text(component.weighted.map {
                        Self.weightedPiecesCaption(row: $0, unit: unit, served: served, left: left,
                                                   itemFinished: component.itemFinished, perPiece: perPiece)
                    } ?? Self.piecesCaption(unit: unit, served: served, left: left, applied: applied,
                                            itemFinished: component.itemFinished, perPiece: perPiece))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.top, 2)
    }

    /// The grams the stepper counts in: a weighted row's label pin (its
    /// count, even when the split scaled the row's grams), else the row's
    /// grams.
    private var pinnedGrams: Double {
        component.weighted?.labelPin?.grams ?? grams
    }

    /// Thumb value ↔ grams, snapped to halves so the stepper never sits
    /// between two pieces after a slider move.
    private func piecesBinding(perPiece: Double) -> Binding<Double> {
        Binding(
            get: { Self.snappedPieces(grams: pinnedGrams, perPiece: perPiece) },
            set: { pieces in
                if let onPiecesEaten {
                    onPiecesEaten(pieces)
                } else {
                    grams = max(0, (pieces * 2).rounded() / 2 * perPiece)
                }
            })
    }

    nonisolated static func snappedPieces(grams: Double, perPiece: Double) -> Double {
        guard perPiece > 0, grams.isFinite else { return 0 }
        return max(0, (grams / perPiece * 2).rounded() / 2)
    }

    /// Range ceiling: twice what was served, two past the current value, or
    /// the slider's own ceiling (its top stop × its base, which falls back
    /// to 50 g when the estimate is 0) in pieces — whichever is largest, so
    /// the stepper can always reach what the slider can. Rounded up to a half.
    nonisolated static func stepperUpperBound(served: Double, current: Double, estimateGrams: Double, perPiece: Double) -> Double {
        guard perPiece > 0 else { return max(current, 0) }
        let sliderCeiling = PortionScale.stops.last! * max(estimateGrams, 50) / perPiece
        let upper = max(served * 2, current + 2, sliderCeiling)
        return (upper * 2).rounded(.up) / 2
    }

    /// "Counted 6 cookies on the plate from the photo, 2 left" / "none left"
    /// / "leftovers not counted"; a serving learned after the plate was
    /// measured says so instead of claiming a count it never made.
    nonisolated static func piecesCaption(unit: String, served: Double, left: Double?, applied: Bool,
                                          itemFinished: Bool, perPiece: Double) -> String {
        guard applied else {
            return "Label serving scanned after the plate was measured — each step moves the grams by \(String(format: "%.1f", perPiece)) g"
        }
        let s = ServingSize.formatQuantity(served, unit: unit)
        let servedText = "\(s.text) \(ServingSize.inflect(unit, plural: s.value != 1))"
        let leftovers: String
        if let left, left > 0 {
            let l = ServingSize.formatQuantity(left, unit: unit)
            leftovers = "\(l.text) left"
        } else if left == 0 || itemFinished {
            leftovers = "none left"
        } else {
            leftovers = "leftovers not counted"
        }
        return "Counted \(servedText) on the plate from the photo, \(leftovers)"
    }

    /// Caption under the stepper on a weighted plate, where the split holds a
    /// counted label row at its pieces × grams per piece: who set the count,
    /// and whether the scale total forced the grams off it.
    nonisolated static func weightedPiecesCaption(row: WeightedRow, unit: String, served: Double, left: Double?,
                                                  itemFinished: Bool, perPiece: Double) -> String {
        let scaled = row.outcome == .labelScaled ? " — scaled to match the scale total" : ""
        if row.pendingCount != nil { return "Counting pieces in your photos…" }
        switch row.userPin {
        case .pieces?:
            return row.outcome == .labelScaled
                ? "Pieces set by you — scaled to match the scale total"
                : "Pieces set by you — the other foods share the rest of the scale total"
        case .grams?:
            return "Grams set by you — the other foods share the rest of the scale total"
        case nil:
            break
        }
        guard let pin = row.computePin else {
            // Counted on the before plate (that count sets the served grams)
            // but how many were eaten is unknown: the after scan failed, or
            // the leftovers went uncounted with no volume to go by.
            guard row.labelServedGrams != nil else { return "Pieces not counted — set how many you ate" }
            let s = ServingSize.formatQuantity(served, unit: unit)
            return "Counted \(s.text) \(ServingSize.inflect(unit, plural: s.value != 1)) on the plate from the photo; "
                + "what was left couldn't be measured — set how many you ate"
        }
        if pin.source == .volumeFraction {
            let s = ServingSize.formatQuantity(served, unit: unit)
            return "Counted \(s.text) \(ServingSize.inflect(unit, plural: s.value != 1)) on the plate from the photo; "
                + "leftovers estimated from the scan volume" + scaled
        }
        return piecesCaption(unit: unit, served: served, left: left, applied: true,
                             itemFinished: itemFinished, perPiece: perPiece) + scaled
    }

    /// The weighted row's count and split warnings. A count the user has
    /// overridden with the stepper or slider no longer needs the "looks off"
    /// warning; the split warning describes the current grams and always shows.
    nonisolated static func weightedWarnings(_ row: WeightedRow?) -> [String] {
        guard let row else { return [] }
        return [row.userPin == nil ? row.labelWarning : nil, row.splitWarning].compactMap { $0 }
    }

    /// Badge for a weighted row whose grams are NOT its own label pieces:
    /// a label row the split scaled to the scale total, or a food left with
    /// nothing because the label foods used the whole total. nil otherwise.
    nonisolated static func weightedBadgeText(outcome: SplitBranch, equation: String, consumedGrams: Double) -> String? {
        switch outcome {
        case .labelScaled:
            return "Label count scaled to the scale total: \(equation) → \(String(format: "%.1f", consumedGrams)) g"
        case .noRemainder:
            return "The counted label foods used the whole scale total"
        default:
            return nil
        }
    }

    /// Provenance for the grams: what the label serving set, or — for a
    /// serving that only arrived after compute — what a rescan would use.
    @ViewBuilder
    private var anchorBadge: some View {
        if let row = component.weighted,
           let text = Self.weightedBadgeText(outcome: row.outcome, equation: anchorEquation,
                                             consumedGrams: component.consumedMassGrams) {
            ConfidenceBadge(icon: "scalemass", text: text, color: .vizAmber)
        } else {
            servingAnchorBadge
        }
    }

    /// "3 cookies = 34 g" — the label serving, or one piece of it.
    private var anchorEquation: String {
        if let equation = serving?.equationText { return equation }
        if case .pieces(let perPiece, let unit, _, _, _)? = component.servingAnchor {
            return "1 \(ServingSize.inflect(unit, plural: false)) = \(String(format: "%.1f", perPiece)) g"
        }
        return ""
    }

    @ViewBuilder
    private var servingAnchorBadge: some View {
        switch component.servingAnchor {
        case .pieces(let perPiece, let unit, _, _, true)?:
            let equation = serving?.equationText ?? "1 \(ServingSize.inflect(unit, plural: false)) = \(String(format: "%.1f", perPiece)) g"
            ConfidenceBadge(icon: "tag.fill",
                            text: "Grams from the label serving: \(equation)",
                            color: .vizGreen)
        case .density(let density, let servingText, true)?:
            ConfidenceBadge(icon: "tag.fill",
                            text: "Density \(String(format: "%.2f", density)) g/cm³ from the label serving (\(servingText))",
                            color: .vizGreen)
        case .density(let density, _, false)?:
            ConfidenceBadge(icon: "arrow.clockwise",
                            text: "Label serving implies \(String(format: "%.2f", density)) g/cm³ — rescan the plate to apply",
                            color: .vizAmber)
        default:
            EmptyView()
        }
    }

    private func scanPill(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.vizCard)
                .foregroundColor(.vizText)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.vizBorder, lineWidth: 1))
        }
    }
}
