import SwiftUI

struct WeightInputView: View {
    @ObservedObject var resultsVM: ResultsViewModel
    @StateObject private var voiceService = VoiceInputService()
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
                            fieldFocused: $fieldFocused,
                            voiceService: voiceService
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
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(.vizGreen)
                }
            }
        }
        .onChange(of: voiceService.parsedWeight) { _, newWeight in
            if let w = newWeight {
                weightText = String(format: "%.1f", w)
            }
        }
        .onChange(of: voiceService.transcribedText) { _, text in
            if !text.isEmpty {
                weightText = text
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
            .foregroundColor(.black)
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
    @ObservedObject var voiceService: VoiceInputService

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Total Food Weight", systemImage: "scalemass.fill")
                .font(.headline)
                .foregroundColor(.white)

            Text("Place all food on scale. Tare the plate first, then weigh your food.")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 12) {
                HStack {
                    TextField("e.g. 350", text: $weightText)
                        .keyboardType(.decimalPad)
                        .focused(fieldFocused)
                        .font(.system(size: 28, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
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

                Button(action: {
                    if voiceService.isListening {
                        voiceService.stopListening()
                    } else {
                        voiceService.startListening()
                    }
                }) {
                    ZStack {
                        Circle()
                            .fill(voiceService.isListening ? Color.red.opacity(0.2) : Color.vizCard)
                            .frame(width: 64, height: 64)
                            .overlay(
                                Circle().stroke(
                                    voiceService.isListening ? Color.red : Color.vizBorder,
                                    lineWidth: 1.5
                                )
                            )

                        Image(systemName: voiceService.isListening ? "waveform" : "mic.fill")
                            .font(.system(size: 22))
                            .foregroundColor(voiceService.isListening ? .red : .secondary)
                            .symbolEffect(.pulse, isActive: voiceService.isListening)
                    }
                }
            }

            if voiceService.isListening {
                HStack(spacing: 6) {
                    Circle().fill(.red).frame(width: 8, height: 8)
                        .opacity(0.8)
                    Text(voiceService.transcribedText.isEmpty ? "Listening… say the weight" : voiceService.transcribedText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            if let error = voiceService.error {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
            }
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
