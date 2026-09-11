import SwiftUI
import SwiftData

struct ConsumedResultsView: View {
    @ObservedObject var vm: ConsumedViewModel
    @Environment(\.modelContext) private var modelContext
    var onDone: () -> Void

    /// Food whose Nutrition Facts panel is being scanned from the results list.
    @State private var labelScanFor: ConsumedComponent?

    private let fatColor = Color(red: 0.3, green: 0.7, blue: 1.0)

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                consumedCard
                perFoodCard
                additionalInfo
                saveButton
            }
            .padding(20)
        }
        .sheet(item: $labelScanFor) { comp in
            LabelScanView(foodName: comp.name) { outcome in
                vm.applyNutritionOverride(outcome, to: comp.id)
            }
        }
    }

    // MARK: Headline consumed

    private var consumedCard: some View {
        VStack(spacing: 20) {
            VStack(spacing: 4) {
                Text(vm.consumedMacros.calories.tenthText)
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

            HStack(spacing: 8) {
                Image(systemName: noScaleIcon)
                    .foregroundColor(noScaleWarning ? .vizAmber : .secondary)
                Text(noScaleCaption)
                    .font(.caption)
                    .foregroundColor(noScaleWarning ? .vizAmber : .secondary)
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
                    onScanLabel: { labelScanFor = comp })
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    /// Serving size the nutrition source knows for this food — the Brand
    /// Database row picked on the confirm screen, or the barcode hit behind a
    /// label scan. Lets the slider talk in label servings as well as grams.
    private func servingInfo(for comp: ConsumedComponent) -> (grams: Double, text: String?)? {
        guard let res = vm.resolutions[comp.canonicalKey],
              let row = res.brandRow ?? res.labelScan?.barcodeProduct,
              let size = row.servingSize, size > 0 else { return nil }
        // ml counts as grams (1 g/ml), the same assumption the label reader makes.
        let unit = (row.servingSizeUnit ?? "g").lowercased()
        guard ["g", "gm", "grm", "gram", "grams", "ml", "mlt"].contains(unit) else { return nil }
        return (size, row.servingText)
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
            Text("\(macros.calories.tenthText) kcal")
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
        .padding(.bottom, 20)
    }

    private func save() {
        let beforePhoto = vm.beforeFrame?.rgbImage.jpegData(compressionQuality: 0.7)
        let afterPhoto = vm.afterFrame?.rgbImage.jpegData(compressionQuality: 0.7)

        let components = vm.components.map { c -> FoodComponent in
            FoodComponent(
                name: c.name,
                resolvedMassGrams: c.consumedMassGrams,
                volumeCM3: c.volumeBeforeCM3,
                densityGPerCM3: c.volumeBeforeCM3 > 0 ? c.servedMassGrams / c.volumeBeforeCM3 : 1.0,
                calories: c.consumedMacros.calories,
                protein: c.consumedMacros.protein,
                carbs: c.consumedMacros.carbohydrates,
                fat: c.consumedMacros.fat,
                fiber: c.consumedMacros.fiber,
                nutritionSource: c.nutrition.source.rawValue,
                matchedDescription: c.nutrition.matchedDescription ?? "",
                sourceDetail: c.nutrition.sourceDetail ?? "",
                portionAdjusted: c.portionAdjusted
            )
        }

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
            components: components
        )

        modelContext.insert(meal)
        try? modelContext.save()
        onDone()
    }
}

/// One food in the consumed results: name, grams, the Source caption that says
/// which tier the numbers came from, a portion slider to correct the grams,
/// any caveats, and a "Scan label" button to replace the profile with the
/// product's printed Nutrition Facts.
struct ConsumedFoodRow: View {
    let component: ConsumedComponent
    /// Consumed grams; writes go to `ConsumedViewModel.setConsumedMass`.
    @Binding var grams: Double
    /// Label serving size (g) and its printed text, when the source knows one.
    var serving: (grams: Double, text: String?)? = nil
    let onScanLabel: () -> Void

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
                VStack(alignment: .trailing, spacing: 6) {
                    Text("\(component.consumedMacros.calories.tenthText) kcal")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundColor(.vizAmber)
                    Button(action: onScanLabel) {
                        Label(component.nutrition.source == .nutritionLabel ? "Rescan label" : "Scan label",
                              systemImage: "barcode.viewfinder")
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

            PortionSlider(estimateGrams: component.estimatedConsumedMassGrams,
                          grams: $grams,
                          servingGrams: serving?.grams,
                          servingText: serving?.text)
                .padding(.top, 2)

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
            ForEach(Array(component.warnings.enumerated()), id: \.offset) { _, warning in
                ConfidenceBadge(icon: "exclamationmark.triangle.fill", text: warning, color: .vizAmber)
            }
        }
        .padding(12)
        .background(Color.vizBackground)
        .cornerRadius(10)
    }
}
