import SwiftUI
import SwiftData

struct MealDetailView: View {
    let meal: MealEntry
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 20) {
                        if isConsumed {
                            beforeAfterPhotos
                        } else if let data = meal.photoData, let image = UIImage(data: data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .cornerRadius(20)
                                .frame(maxHeight: 260)
                        }

                        calorieSummaryCard
                        macroBreakdownCard
                        ingredientsCard

                        deleteButton
                    }
                    .padding(20)
                }
            }
            .navigationTitle(meal.timestamp.formatted(.dateTime.hour().minute().month().day()))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundColor(.vizGreen)
                }
            }
        }
    }

    private var isConsumed: Bool { meal.mealType == "consumed" }

    private var beforeAfterPhotos: some View {
        HStack(spacing: 12) {
            photoTile(data: meal.photoData, caption: "Before")
            photoTile(data: meal.photoDataAfter, caption: "After")
        }
    }

    private func photoTile(data: Data?, caption: String) -> some View {
        VStack(spacing: 6) {
            if let data, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(height: 140)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    .cornerRadius(16)
            } else {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.vizCard)
                    .frame(height: 140)
            }
            Text(caption)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var calorieSummaryCard: some View {
        HStack {
            MacroRingView(macros: mealMacros, diameter: 120)
            VStack(alignment: .leading, spacing: 8) {
                MetricRow(label: isConsumed ? "Consumed" : "Calories", value: "\(meal.totalCalories.wholeKcalText) kcal", color: .vizAmber)
                if isConsumed {
                    MetricRow(label: "Eaten", value: "\(String(format: "%.0f", meal.consumedWeightGrams))g", color: .vizText)
                    MetricRow(label: "Before → After", value: "\(String(format: "%.0f", meal.grossWeightBefore)) → \(String(format: "%.0f", meal.grossWeightAfter))g", color: .secondary)
                    // Plate-level implied density: grams eaten over the volume
                    // that left the plate — only when a scale set those grams.
                    // On a no-scale meal they came from these same volumes ×
                    // the density priors, so the ratio would be the prior
                    // echoed back and read as a measurement. Meals saved
                    // before the volume was recorded carry 0 and show nothing.
                    // Research diagnostic: debug builds only.
                    #if DEBUG
                    if meal.grossWeightBefore > 0, meal.volumeEatenCM3 > 0 {
                        MetricRow(label: "Implied ρ (eaten ÷ ΔV)",
                                  value: String(format: "%.2f g/cm³", meal.consumedWeightGrams / meal.volumeEatenCM3),
                                  color: .secondary)
                    }
                    #endif
                } else {
                    MetricRow(label: "Total Weight", value: "\(String(format: "%.0f", meal.scaledWeightGrams))g", color: .vizText)
                }
                MetricRow(label: "Ingredients", value: "\(meal.components.count) items", color: .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var macroBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Macronutrients", systemImage: "chart.pie.fill")
                .font(.headline)
                .foregroundColor(.vizText)

            MacroBarView(macros: mealMacros)

            VStack(spacing: 8) {
                MacroLegendRow(color: .vizGreen, label: "Protein",
                               grams: meal.totalProtein, calories: meal.totalProtein * 4)
                Divider()
                MacroLegendRow(color: .vizAmber, label: "Carbohydrates",
                               grams: meal.totalCarbs, calories: meal.totalCarbs * 4)
                Divider()
                MacroLegendRow(color: Color(red: 0.3, green: 0.7, blue: 1.0), label: "Fat",
                               grams: meal.totalFat, calories: meal.totalFat * 9)
                Divider()
                MacroLegendRow(color: .secondary, label: "Fiber",
                               grams: meal.totalFiber, calories: 0)
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var ingredientsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Ingredients", systemImage: "list.bullet.clipboard")
                .font(.headline)
                .foregroundColor(.vizText)

            ForEach(meal.components) { comp in
                DetailIngredientRow(component: comp)
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var deleteButton: some View {
        Button(role: .destructive, action: {
            modelContext.delete(meal)
            try? modelContext.save()
            dismiss()
        }) {
            Label("Delete Meal", systemImage: "trash")
                .frame(maxWidth: .infinity)
                .frame(height: 50)
        }
        .buttonStyle(.bordered)
        .tint(.red)
        .cornerRadius(12)
    }

    private var mealMacros: MealMacros {
        MealMacros(
            calories: meal.totalCalories,
            protein: meal.totalProtein,
            carbohydrates: meal.totalCarbs,
            fat: meal.totalFat,
            fiber: meal.totalFiber
        )
    }
}

struct MetricRow: View {
    let label: String
    let value: String
    let color: Color

    var body: some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
            Text(value)
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                .foregroundColor(color)
        }
    }
}

struct DetailIngredientRow: View {
    let component: FoodComponent

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(component.name.capitalized)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.vizText)
                Text(massLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
                // Meals saved before the mass diagnostics existed carry a 0
                // prior and show no provenance line. Research diagnostic:
                // debug builds only.
                #if DEBUG
                if component.densityPriorGPerCM3 > 0 {
                    Text(priorLine)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                #endif
                if component.portionAdjusted {
                    Label("Portion adjusted by you", systemImage: "slider.horizontal.3")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
                // Meals saved before provenance existed carry "" and show no
                // caption — better than inventing a source after the fact.
                if let source = NutritionSource(rawValue: component.nutritionSource) {
                    SourceCaption(
                        source: source,
                        detail: component.sourceDetail.isEmpty ? nil : component.sourceDetail,
                        description: NutritionPer100g.displayDescription(from: component.matchedDescription))
                }
                #if DEBUG
                if !component.volumeDebug.isEmpty {
                    Text(component.volumeDebug)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary.opacity(0.7))
                }
                #endif
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text("\(component.calories.wholeKcalText) kcal")
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(.vizAmber)
                Text("\(component.protein.tenthText)P \(component.carbs.tenthText)C \(component.fat.tenthText)F")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(Color.vizBackground)
        .cornerRadius(10)
    }

    /// "4 cookies eaten · 11.3 g each (label serving)" when a countable label
    /// serving set the grams — the density term would misdescribe them —
    /// else the volume × density line (debug builds; release shows grams only).
    private var massLine: String {
        let grams = String(format: "%.0f", component.resolvedMassGrams)
        if component.servingAnchor == "pieces", component.perPieceGrams > 0 {
            let q = ServingSize.formatQuantity(component.piecesEaten, unit: component.pieceUnit)
            let unit = ServingSize.inflect(component.pieceUnit, plural: q.value != 1)
            return "\(grams)g · \(q.text) \(unit) eaten · \(String(format: "%.1f", component.perPieceGrams)) g each (label serving)"
        }
        // `densityGPerCM3` is served ÷ volume. That is the prior itself when
        // served came from volume × prior, and otherwise a ratio the scale,
        // the LLM fusion or a label serving produced — named as such so the
        // line never passes one off as the other.
        #if DEBUG
        let term = component.servedFromVolume ? "density" : "ratio"
        return "\(grams)g · \(String(format: "%.0f", component.volumeCM3)) cm³ · \(term) \(String(format: "%.2f", component.densityGPerCM3)) g/cm³"
        #else
        return "\(grams)g"
        #endif
    }

    /// "prior 0.82 g/cm³ · curated:apple · photo-vol 206 cm³ · topside": the
    /// prior the masses used and where it came from, the per-item
    /// support-base volume the no-scale paths read, and the estimator.
    #if DEBUG
    private var priorLine: String {
        let source = component.densitySource.isEmpty ? "-" : component.densitySource
        let method = component.volumeMethod.isEmpty ? "-" : component.volumeMethod
        return "prior \(String(format: "%.2f", component.densityPriorGPerCM3)) g/cm³ · \(source) · photo-vol \(String(format: "%.0f", component.volumeCM3PhotoOnly)) cm³ · \(method)"
    }
    #endif
}
