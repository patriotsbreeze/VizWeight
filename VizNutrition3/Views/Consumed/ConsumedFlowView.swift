import SwiftUI

/// Coordinator for the before/after "calories consumed" flow:
/// scan before → weigh before → scan after → weigh after → results.
struct ConsumedFlowView: View {
    var quality: ScanQuality = .quick
    @StateObject private var vm = ConsumedViewModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                switch vm.step {
                case .scanBefore:
                    ScanView(quality: quality, onFrameCaptured: { vm.setBeforeFrame($0) })
                case .identifyingBefore:
                    LoadingView(message: "Identifying foods…", icon: "sparkle.magnifyingglass")
                case .confirmBefore:
                    FoodConfirmView(foods: vm.pendingFoods,
                                    canonicalKey: vm.canonicalKey,
                                    onConfirm: { vm.confirmBeforeFoods($0) })
                case .weighBefore:
                    ConsumedWeightStep(
                        subtitle: "Weigh the plate with your full meal on the scale, then type the grams.",
                        buttonLabel: "Next",
                        onSubmit: { vm.setBeforeWeight($0) }
                    )
                case .scanAfter:
                    ScanView(quality: quality, onFrameCaptured: { vm.setAfterFrame($0) })
                        .safeAreaInset(edge: .bottom) {
                            // Finished plate → nothing left to scan. Weighted
                            // modes still proceed to the after weigh-in (the
                            // scale difference needs the empty plate's weight);
                            // no-scale modes compute from the before scan alone.
                            Button(action: { vm.skipAfterScan() }) {
                                Text(quality.requiresWeight
                                    ? "I ate everything — skip to weigh-in"
                                    : "I ate everything — skip this scan")
                                    .font(.system(size: 15, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(Color.vizCard)
                                    .foregroundColor(.vizText)
                                    .cornerRadius(12)
                                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))
                            }
                            .padding(.horizontal, 20)
                            .padding(.bottom, 8)
                        }
                case .identifyingAfter:
                    LoadingView(message: "Identifying foods…", icon: "sparkle.magnifyingglass")
                case .confirmAfter:
                    // Brand picks and label scans from the "before" confirm are
                    // pre-selected for the same foods here.
                    FoodConfirmView(foods: vm.pendingFoods,
                                    initialResolutions: vm.resolutions,
                                    canonicalKey: vm.canonicalKey,
                                    onConfirm: { vm.confirmAfterFoods($0) })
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
            .onAppear { vm.quality = quality }
        }
    }

    private var stepTitle: String {
        switch vm.step {
        case .scanBefore, .identifyingBefore, .confirmBefore, .weighBefore: return "Before Eating"
        case .scanAfter, .identifyingAfter, .confirmAfter, .weighAfter: return "After Eating"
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
