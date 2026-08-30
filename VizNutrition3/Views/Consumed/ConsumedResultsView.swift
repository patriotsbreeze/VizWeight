import SwiftUI
import SwiftData

struct ConsumedResultsView: View {
    @ObservedObject var vm: ConsumedViewModel
    @Environment(\.modelContext) private var modelContext
    var onDone: () -> Void

    private let fatColor = Color(red: 0.3, green: 0.7, blue: 1.0)

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                consumedCard
                additionalInfo
                saveButton
            }
            .padding(20)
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

    // MARK: Additional information (served / leftover / per-food)

    private var additionalInfo: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 16) {
                Text("Served and leftover figures are plate-free estimates from the 3D scan and may be rougher than the consumed total.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                servedLeftoverRow(title: "Served (full meal)", macros: vm.servedMacros)
                servedLeftoverRow(title: "Leftover", macros: vm.leftoverMacros)

                Divider()

                Text("Per-food consumed")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.vizText)

                ForEach(vm.components) { comp in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(comp.name.capitalized)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(.vizText)
                            Text("\(String(format: "%.0f", comp.consumedMassGrams))g of \(String(format: "%.0f", comp.servedMassGrams))g served · \(String(format: "%.0f", comp.volumeBeforeCM3)) cm³")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        Text("\(comp.consumedMacros.calories.tenthText) kcal")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundColor(.vizAmber)
                    }
                    .padding(12)
                    .background(Color.vizBackground)
                    .cornerRadius(10)
                }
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
                fiber: c.consumedMacros.fiber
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
