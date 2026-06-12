import SwiftUI

/// Coordinator for the before/after "calories consumed" flow:
/// scan before → weigh before → scan after → weigh after → results.
struct ConsumedFlowView: View {
    @StateObject private var vm = ConsumedViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                switch vm.step {
                case .scanBefore:
                    ScanView(onFrameCaptured: { vm.setBeforeFrame($0) })
                case .weighBefore:
                    ConsumedWeightStep(
                        subtitle: "Weigh the plate with your full meal on the scale, then type the grams.",
                        buttonLabel: "Next",
                        onSubmit: { vm.setBeforeWeight($0) }
                    )
                case .scanAfter:
                    ScanView(onFrameCaptured: { vm.setAfterFrame($0) })
                case .weighAfter:
                    ConsumedWeightStep(
                        subtitle: "Weigh the SAME plate with whatever is left over, then type the grams.",
                        buttonLabel: "Calculate",
                        onSubmit: { vm.setAfterWeight($0) }
                    )
                case .computing:
                    LoadingView(message: "Calculating calories consumed…", icon: "flame")
                case .results:
                    ConsumedResultsView(vm: vm, onDone: { dismiss() })
                case .error(let msg):
                    ErrorView(message: msg, onRetry: { vm.reset() })
                }
            }
            .navigationTitle(stepTitle)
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

    private var stepTitle: String {
        switch vm.step {
        case .scanBefore, .weighBefore: return "Before Eating"
        case .scanAfter, .weighAfter: return "After Eating"
        case .computing: return "Calculating"
        case .results: return "Consumed"
        case .error: return "Error"
        }
    }
}

/// One weight-entry step. Reuses `WeightEntryCard` from the single-meal flow.
struct ConsumedWeightStep: View {
    let subtitle: String
    let buttonLabel: String
    let onSubmit: (Double) -> Void

    @State private var weightText = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)

                WeightEntryCard(weightText: $weightText, fieldFocused: $fieldFocused)

                Button(action: submit) {
                    Text(buttonLabel)
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.vizGreen)
                        .foregroundColor(.white)
                        .cornerRadius(16)
                }
                .disabled(weightText.isEmpty)
            }
            .padding(20)
        }
    }

    private func submit() {
        fieldFocused = false
        let cleaned = weightText
            .replacingOccurrences(of: "g", with: "")
            .replacingOccurrences(of: "grams", with: "")
            .trimmingCharacters(in: .whitespaces)
        if let weight = Double(cleaned), weight > 0 {
            onSubmit(weight)
        }
    }
}
