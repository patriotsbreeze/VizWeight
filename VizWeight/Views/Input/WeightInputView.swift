import SwiftUI

struct WeightInputView: View {
    @ObservedObject var resultsVM: ResultsViewModel
    @State private var weightText = ""
    @FocusState private var fieldFocused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 28) {
                        if !resultsVM.foods.isEmpty {
                            FoodPreviewGrid(foods: resultsVM.foods)
                        }

                        WeightEntryCard(
                            weightText: $weightText,
                            fieldFocused: $fieldFocused
                        )

                        if case .awaitingWeight = resultsVM.state {
                            calculateButton
                        } else if case .optimizing = resultsVM.state {
                            processingView("Optimizing mass distribution…")
                        } else if case .fetchingNutrition = resultsVM.state {
                            processingView("Fetching nutrition data…")
                        }

                        if case .error(let msg) = resultsVM.state {
                            ErrorBanner(message: msg)
                        }
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Enter Weight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.vizGreen)
                }
            }
        }
    }

    private var calculateButton: some View {
        Button(action: {
            fieldFocused = false
            let cleaned = weightText
                .replacingOccurrences(of: "g", with: "")
                .replacingOccurrences(of: "grams", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let weight = Double(cleaned), weight > 0 {
                resultsVM.calculateWithWeight(weight)
            }
        }) {
            HStack(spacing: 10) {
                Image(systemName: "function")
                    .font(.system(size: 18, weight: .semibold))
                Text("Calculate Macros")
                    .font(.system(size: 17, weight: .semibold))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(Color.vizGreen)
            .foregroundColor(.white)
            .cornerRadius(16)
        }
        .disabled(weightText.isEmpty)
    }

    private func processingView(_ label: String) -> some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(.vizGreen)
            Text(label)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 56)
        .background(Color.vizCard)
        .cornerRadius(16)
    }
}

struct FoodPreviewGrid: View {
    let foods: [FoodIdentification]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Identified Foods", systemImage: "sparkles")
                .font(.headline)
                .foregroundColor(.vizGreen)

            FlowLayout(spacing: 8) {
                ForEach(foods) { food in
                    FoodChip(name: food.name, isGranular: food.isGranular)
                }
            }
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
    }
}

struct FoodChip: View {
    let name: String
    let isGranular: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: isGranular ? "circle.grid.3x3.fill" : "cube.fill")
                .font(.system(size: 10))
            Text(name.capitalized)
                .font(.system(size: 12, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.vizGreen.opacity(0.12))
        .foregroundColor(.vizGreen)
        .cornerRadius(20)
        .overlay(Capsule().stroke(Color.vizGreen.opacity(0.3), lineWidth: 1))
    }
}

struct WeightEntryCard: View {
    @Binding var weightText: String
    var fieldFocused: FocusState<Bool>.Binding
    /// The defaults are the single-meal flow's food-only weigh-in. The
    /// before/after flow weighs the whole plate both times instead (the plate
    /// cancels in the difference) and passes its own words.
    var title: String = "Total Food Weight"
    var caption: String = "Place all food on scale. Tare the plate first, then weigh your food and type the weight in grams."

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: "scalemass.fill")
                .font(.headline)
                .foregroundColor(.vizText)

            Text(caption)
                .font(.caption)
                .foregroundColor(.secondary)

            HStack {
                TextField("e.g. 350", text: $weightText)
                    .keyboardType(.decimalPad)
                    .focused(fieldFocused)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .foregroundColor(.vizText)
                    .multilineTextAlignment(.center)

                Text("g")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(Color.vizBackground)
            .cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizGreen.opacity(0.4), lineWidth: 1.5))
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var height: CGFloat = 0
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width && x > 0 {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        height = y + rowHeight
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
