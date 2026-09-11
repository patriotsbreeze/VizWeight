import SwiftUI
import SwiftData

struct ResultsView: View {
    @ObservedObject var viewModel: ResultsViewModel
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    var capturedFrame: CapturedFrame?

    var body: some View {
        NavigationView {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                switch viewModel.state {
                case .complete:
                    completeView
                case .identifyingFoods:
                    LoadingView(message: "Identifying foods with AI…", icon: "brain.head.profile")
                case .confirmingFoods:
                    LoadingView(message: "Confirming items…", icon: "checklist")
                case .computingVolumes:
                    LoadingView(message: "Computing 3D volumes…", icon: "cube.transparent")
                case .awaitingWeight, .optimizing, .fetchingNutrition:
                    EmptyView()
                case .error(let msg):
                    ErrorView(message: msg, onRetry: { viewModel.reset() })
                case .idle:
                    EmptyView()
                }
            }
            .navigationTitle("Results")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .foregroundColor(.vizGreen)
                }
            }
        }
    }

    private var completeView: some View {
        ScrollView {
            VStack(spacing: 24) {
                macroSummaryCard
                ingredientsList
                saveMealButton
            }
            .padding(20)
        }
    }

    private var macroSummaryCard: some View {
        VStack(spacing: 20) {
            MacroRingView(macros: viewModel.totalMacros, diameter: 200)

            MacroBarView(macros: viewModel.totalMacros)
                .padding(.horizontal)

            HStack(spacing: 0) {
                MacroTile(label: "Protein", value: viewModel.totalMacros.protein, unit: "g", color: .vizGreen)
                Divider().frame(height: 40)
                MacroTile(label: "Carbs", value: viewModel.totalMacros.carbohydrates, unit: "g", color: .vizAmber)
                Divider().frame(height: 40)
                MacroTile(label: "Fat", value: viewModel.totalMacros.fat, unit: "g", color: Color(red: 0.3, green: 0.7, blue: 1.0))
                Divider().frame(height: 40)
                MacroTile(label: "Fiber", value: viewModel.totalMacros.fiber, unit: "g", color: .secondary)
            }

            if viewModel.scaleWeightGrams > 0 {
                HStack {
                    Image(systemName: "scalemass")
                        .foregroundColor(.secondary)
                    Text("Scale weight: \(String(format: "%.0f", viewModel.scaleWeightGrams))g")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            } else {
                // Photo-only flow: no scale anchored the masses. The caption
                // reflects whether the AI portion check ran and agreed.
                switch viewModel.photoOnlyFusionState {
                case .fused:
                    HStack {
                        Image(systemName: "camera.viewfinder")
                            .foregroundColor(.secondary)
                        Text("Estimated from scan + AI portion check")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                case .fusedLowConfidence:
                    HStack {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundColor(.vizAmber)
                        Text("Low confidence — scan and AI portion estimates disagree")
                            .font(.caption)
                            .foregroundColor(.vizAmber)
                    }
                default:
                    HStack {
                        Image(systemName: "camera.viewfinder")
                            .foregroundColor(.secondary)
                        Text("Estimated from scan volume — no scale weight")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var ingredientsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Ingredient Breakdown", systemImage: "list.bullet.rectangle")
                .font(.headline)
                .foregroundColor(.vizText)

            ForEach(viewModel.components) { comp in
                IngredientRow(component: comp)
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var saveMealButton: some View {
        Button(action: saveMeal) {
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

    private func saveMeal() {
        let photoData = capturedFrame?.rgbImage.jpegData(compressionQuality: 0.7)

        let components = viewModel.components.map { comp -> FoodComponent in
            FoodComponent(
                name: comp.food.name,
                resolvedMassGrams: comp.resolvedMassGrams,
                volumeCM3: comp.volumeCM3,
                densityGPerCM3: comp.adjustedDensity,
                calories: comp.macros?.calories ?? 0,
                protein: comp.macros?.protein ?? 0,
                carbs: comp.macros?.carbohydrates ?? 0,
                fat: comp.macros?.fat ?? 0,
                fiber: comp.macros?.fiber ?? 0,
                algorithmUsed: comp.densityEntry?.algorithm ?? "voxel",
                volumeDebug: comp.volumeDebug,
                nutritionSource: comp.nutrition?.source.rawValue ?? "",
                matchedDescription: comp.nutrition?.matchedDescription ?? "",
                sourceDetail: comp.nutrition?.sourceDetail ?? ""
            )
        }

        let meal = MealEntry(
            timestamp: Date(),
            photoData: photoData,
            totalCalories: viewModel.totalMacros.calories,
            totalProtein: viewModel.totalMacros.protein,
            totalCarbs: viewModel.totalMacros.carbohydrates,
            totalFat: viewModel.totalMacros.fat,
            totalFiber: viewModel.totalMacros.fiber,
            scaledWeightGrams: viewModel.scaleWeightGrams,
            components: components
        )

        modelContext.insert(meal)
        try? modelContext.save()
        dismiss()
    }
}

struct MacroTile: View {
    let label: String
    let value: Double
    let unit: String
    let color: Color

    var body: some View {
        VStack(spacing: 4) {
            Text("\(String(format: "%.1f", value))\(unit)")
                .font(.system(size: 15, weight: .bold, design: .monospaced))
                .foregroundColor(color)
            Text(label)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

struct IngredientRow: View {
    let component: FoodComponentResult

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(component.food.name.capitalized)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.vizText)
                    if component.resolvedMassGrams > 0 {
                        Text("\(String(format: "%.0f", component.resolvedMassGrams))g · \(String(format: "%.1f", component.volumeCM3)) cm³")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    // Show where the numbers came from and which row they were
                    // matched to, so a wrong match (skin-on vs skinless, raw vs
                    // cooked) or a guessed profile is catchable at a glance.
                    if let n = component.nutrition {
                        SourceCaption(source: n.source,
                                      detail: n.sourceDetail,
                                      description: n.displayDescription)
                    }
                }
                Spacer()
                if let macros = component.macros {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(macros.calories.tenthText) kcal")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .foregroundColor(.vizAmber)
                        Text("\(macros.protein.tenthText)P · \(macros.carbohydrates.tenthText)C · \(macros.fat.tenthText)F")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
            }

            if component.hiddenFatGrams >= 2 {
                ConfidenceBadge(
                    icon: "drop.fill",
                    text: "Includes ~\(component.hiddenFatGrams.tenthText)g added fats/oils (weight above expected density)",
                    color: .vizAmber
                )
            }
            if component.edibleFraction < 1.0 {
                ConfidenceBadge(
                    icon: "scissors",
                    text: "Counting \(Int(component.edibleFraction * 100))% as edible — peel/pit/shell/bone excluded",
                    color: .vizGreen
                )
            }
            if component.nutrition?.isEstimate == true {
                ConfidenceBadge(
                    icon: "questionmark.circle.fill",
                    text: "Nutrition estimated — no database match",
                    color: .orange
                )
            }
            if component.volumeConfidenceLow {
                ConfidenceBadge(
                    icon: "exclamationmark.triangle.fill",
                    text: component.volumeMeasured
                        ? "Scan low confidence — volume implied implausible density"
                        : "Volume not measured — using estimate; rescan for accuracy",
                    color: .orange
                )
            }

            if let macros = component.macros {
                let total = max(macros.protein + macros.carbohydrates + macros.fat, 1)
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.vizGreen)
                            .frame(width: CGFloat(macros.protein / total) * geo.size.width)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.vizAmber)
                            .frame(width: CGFloat(macros.carbohydrates / total) * geo.size.width)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(red: 0.3, green: 0.7, blue: 1.0))
                            .frame(width: CGFloat(macros.fat / total) * geo.size.width)
                    }
                }
                .frame(height: 4)
                .cornerRadius(2)
            }
        }
        .padding(12)
        .background(Color.vizBackground)
        .cornerRadius(12)
    }
}

/// Small inline caveat row shown under an ingredient when part of its result is
/// a guess (estimated nutrition, unmeasured volume, attributed hidden fats).
struct ConfidenceBadge: View {
    let icon: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10))
            Text(text)
                .font(.system(size: 10))
                .multilineTextAlignment(.leading)
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.1))
        .cornerRadius(6)
    }
}

/// "Source: USDA · Chicken, broilers or fryers, breast, …" caption under a food
/// row. One line answers "where did this number come from?" for every tier:
/// USDA, Brand Database (with brand owner), Nutrition Label, Web Search (with
/// domain), CoFID, or Estimate — the last in orange so a guess never reads as
/// data. Used by the results, consumed-results and meal-detail rows.
struct SourceCaption: View {
    let source: NutritionSource
    var detail: String? = nil
    var description: String? = nil

    private var text: String {
        var parts = ["Source: \(source.displayName)"]
        if let detail, !detail.isEmpty { parts.append(detail) }
        if let description, !description.isEmpty { parts.append(description) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundColor(source == .estimate ? .orange : .secondary.opacity(0.8))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
    }
}

struct LoadingView: View {
    let message: String
    let icon: String

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: icon)
                .font(.system(size: 48))
                .foregroundColor(.vizGreen.opacity(0.7))
                .symbolEffect(.pulse)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
            ProgressView()
                .tint(.vizGreen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 48))
                .foregroundColor(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Button("Try Again", action: onRetry)
                .buttonStyle(.bordered)
                .tint(.vizGreen)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ErrorBanner: View {
    let message: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundColor(.red)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.vizText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color.red.opacity(0.15))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.3), lineWidth: 1))
    }
}
