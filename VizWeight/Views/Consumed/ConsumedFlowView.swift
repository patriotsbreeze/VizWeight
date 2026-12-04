import SwiftUI

/// Coordinator for the before/after "calories consumed" flow:
/// scan before → weigh before → scan after → weigh after → results.
struct ConsumedFlowView: View {
    var quality: ScanQuality = .quick
    #if DEBUG
    /// A screenshot fixture opens the flow already paused on its screen.
    @StateObject private var vm = ScreenshotFixture.active.flatMap(ConsumedViewModel.init(screenshot:))
        ?? ConsumedViewModel()
    #else
    @StateObject private var vm = ConsumedViewModel()
    #endif
    @Environment(\.dismiss) private var dismiss
    /// Agreement to send photos and food names to Google's Gemini API. Every
    /// Gemini call (food ID, portions, piece counts, label reads, match
    /// checks, web search) is reachable only inside this flow, so gating
    /// here covers them all. Same `@AppStorage` pattern as `LabelScanView`.
    @AppStorage(AIConsentView.storageKey) private var aiConsent = false

    /// `aiConsent`, except that a screenshot fixture run (Debug only, network
    /// blocked) counts as agreed without storing anything.
    private var hasConsent: Bool {
        #if DEBUG
        if ScreenshotFixture.active != nil { return true }
        #endif
        return aiConsent
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                if !hasConsent {
                    // Shown instead of the scan steps, so the camera never
                    // starts and nothing is sent until the user agrees.
                    AIConsentView(onAgree: { aiConsent = true },
                                  onDecline: { dismiss() })
                } else {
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
                            subtitle: "Weigh your plate before you eat. Use the same plate both times.",
                            caption: "Put the whole plate, food and all, on the scale. Type the grams.",
                            buttonLabel: "Next",
                            onSubmit: { vm.setBeforeWeight($0) }
                        )
                        #if DEBUG
                        .prefilled(ScreenshotFixture.active?.weighText)
                        #endif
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
                            subtitle: "Now weigh the same plate after you eat. If you ate it all, weigh the empty plate.",
                            caption: "Put the same plate back on the scale with what's left. Type the grams.",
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
            }
            .navigationTitle(hasConsent ? stepTitle : "")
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
        // A cancelled swipe-down calls viewWillDisappear then viewWillAppear on
        // ARScanViewController, which stops and restarts the AR session and
        // clears its point cloud, while ScanView keeps its old table and
        // coverage state. The capture button could then fire on an empty
        // cloud. The scan steps leave only through Cancel.
        .interactiveDismissDisabled(isScanning)
    }

    /// The camera is live: consent given and on a scan step.
    private var isScanning: Bool {
        hasConsent && (vm.step == .scanBefore || vm.step == .scanAfter)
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

/// Asks once before anything goes to Google's Gemini API (App Review guideline
/// 5.1.2(i)). Says what is sent, to whom, and links the privacy policy.
struct AIConsentView: View {
    /// Bump the version suffix if what is shared changes, so people are asked again.
    static let storageKey = "consent.thirdPartyAI.v1"

    let onAgree: () -> Void
    let onDecline: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "hand.raised")
                    .font(.system(size: 36))
                    .foregroundColor(.vizGreen)

                Text("Before your first scan")
                    .font(.title2.bold())
                    .foregroundColor(.vizText)

                Text("To name your foods, guess how much is on the plate, and read labels, VizWeight sends these to Google's Gemini AI:")
                    .foregroundColor(.vizText)

                VStack(alignment: .leading, spacing: 12) {
                    bullet(icon: "camera", text: "The photos from each scan")
                    bullet(icon: "doc.text.viewfinder", text: "Photos of nutrition labels you scan or pick")
                    bullet(icon: "text.alignleft", text: "The names of your foods")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.vizCard)
                .cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))

                Text("Food names, searches you type, and barcode numbers go to USDA FoodData Central to look up nutrition. Food names also go to Aqua-Calc to look up how heavy a food is for its size.")
                    .foregroundColor(.vizText)

                Text("Google keeps this for a limited time to check for abuse and does not use it to train its AI. Nothing is sold or used for ads. There's no account, and your meals stay on this device.")
                    .foregroundColor(.vizText)

                Text("You can turn this off later. Tap the i button on the Today screen.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                Link("Read the privacy policy", destination: AppLinks.privacy)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.vizGreen)
            }
            .padding(20)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button(action: onAgree) {
                    Text("Agree and continue")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.vizGreen)
                        .foregroundColor(.white)
                        .cornerRadius(16)
                }
                Button(action: onDecline) {
                    Text("Not now")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 50)
                        .background(Color.vizCard)
                        .foregroundColor(.vizText)
                        .cornerRadius(16)
                        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(Color.vizBackground)
        }
    }

    private func bullet(icon: String, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.vizGreen)
                .frame(width: 22)
            Text(text)
                .foregroundColor(.vizText)
        }
    }
}

/// One weight-entry step. Reuses `WeightEntryCard` from the single-meal flow,
/// titled and worded for a whole-plate weigh-in: the same plate is weighed
/// before and after, so its own weight cancels out.
struct ConsumedWeightStep: View {
    let subtitle: String
    let caption: String
    let buttonLabel: String
    let onSubmit: (Double) -> Void
    #if DEBUG
    /// Screenshot fixture only: grams shown as already typed in.
    fileprivate var prefilledText: String? = nil
    #endif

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

                WeightEntryCard(weightText: $weightText, fieldFocused: $fieldFocused,
                                title: "Plate weight", caption: caption)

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
        #if DEBUG
        .onAppear {
            if let prefilledText, weightText.isEmpty { weightText = prefilledText }
        }
        #endif
    }

    #if DEBUG
    /// Screenshot fixture only: shows `text` as typed in. Nil changes nothing.
    func prefilled(_ text: String?) -> ConsumedWeightStep {
        var step = self
        step.prefilledText = text
        return step
    }
    #endif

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
