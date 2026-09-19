import SwiftUI
import PhotosUI

/// Sheet: photograph (or pick) a product's Nutrition Facts panel, read it with
/// Gemini, passively look up any barcode seen in the viewfinder, and hand back
/// a `LabelScanOutcome` for one food. Camera denied or no camera (simulator)
/// → the photo picker still works.
struct LabelScanView: View {
    let foodName: String
    let onResult: (LabelScanOutcome) -> Void

    // Default-initialised like the app's other view models (see ConsumedFlowView);
    // the food name travels with each call instead of into the initialiser.
    @StateObject private var coordinator = LabelScanCoordinator()
    @Environment(\.dismiss) private var dismiss
    @State private var cameraRef: LabelCameraController?
    @State private var pickedItem: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                switch coordinator.phase {
                case .scanning, .processing:
                    cameraLayer
                case .review(let outcome):
                    reviewView(outcome)
                case .failed(let message):
                    failedView(message)
                }
            }
            .navigationTitle("Scan Nutrition Label")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(coordinator.isReviewing ? .light : .dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundColor(coordinator.isReviewing ? .vizGreen : .white)
                }
            }
        }
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await coordinator.handlePickedPhoto(data, foodName: foodName)
                } else {
                    coordinator.phase = .failed("That photo could not be loaded.")
                }
                pickedItem = nil
            }
        }
    }

    // MARK: Camera

    private var cameraLayer: some View {
        ZStack {
            if coordinator.cameraAvailable {
                LabelCameraPreview(
                    onPhoto: { image in Task { await coordinator.handleCapturedImage(image, foodName: foodName) } },
                    onBarcode: { code in Task { await coordinator.handleBarcode(code) } },
                    onPermissionDenied: { coordinator.cameraAvailable = false },
                    controllerRef: $cameraRef
                )
                .ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera.slash")
                        .font(.system(size: 40))
                        .foregroundColor(.white.opacity(0.7))
                    Text("Camera unavailable. Choose a photo of the label instead.")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }

            VStack(spacing: 10) {
                Text("Frame the Nutrition Facts panel. A barcode in view is picked up automatically.")
                    .font(.caption)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(Color.black.opacity(0.55))
                    .cornerRadius(8)
                    .padding(.top, 12)
                    .padding(.horizontal, 24)

                if let product = coordinator.barcodeProduct {
                    Label("Barcode: \(product.displayBrand) · \(product.description.capitalized)", systemImage: "barcode")
                        .font(.caption)
                        .lineLimit(2)
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.vizGreen.opacity(0.9))
                        .cornerRadius(8)
                        .padding(.horizontal, 24)
                } else if coordinator.barcodeLookupPending {
                    Label("Looking up barcode…", systemImage: "barcode")
                        .font(.caption)
                        .foregroundColor(.white)
                        .padding(8)
                        .background(Color.black.opacity(0.55))
                        .cornerRadius(8)
                }

                Spacer()

                if coordinator.isBusy {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text("Reading label…").foregroundColor(.white)
                    }
                    .padding(12)
                    .background(Color.black.opacity(0.6))
                    .cornerRadius(10)
                    .padding(.bottom, 8)
                }

                bottomBar
            }
        }
    }

    private var bottomBar: some View {
        HStack {
            PhotosPicker(selection: $pickedItem, matching: .images) {
                VStack(spacing: 4) {
                    Image(systemName: "photo.on.rectangle").font(.system(size: 22))
                    Text("Choose photo").font(.caption2)
                }
                .foregroundColor(.white)
                .frame(width: 84)
            }
            .disabled(coordinator.isBusy)

            Spacer()

            Button(action: { cameraRef?.capturePhoto() }) {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 72, height: 72)
                    Circle().fill(Color.white).frame(width: 60, height: 60)
                }
            }
            .disabled(!coordinator.cameraAvailable || coordinator.isBusy)
            .opacity(coordinator.cameraAvailable && !coordinator.isBusy ? 1 : 0.4)

            Spacer()
            Color.clear.frame(width: 84)   // keeps the shutter centred
        }
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 24)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom))
    }

    // MARK: Review

    private func reviewView(_ outcome: LabelScanOutcome) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text((outcome.productName ?? foodName).capitalized)
                    .font(.title3.bold())
                    .foregroundColor(.vizText)
                SourceCaption(source: outcome.nutrition.source,
                              detail: outcome.nutrition.sourceDetail,
                              description: outcome.nutrition.displayDescription)
                if let serving = outcome.servingSize {
                    Text(serving.oneServingText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                VStack(spacing: 10) {
                    valueRow("Calories", outcome.nutrition.calories, "kcal")
                    valueRow("Protein", outcome.nutrition.protein, "g")
                    valueRow("Carbohydrates", outcome.nutrition.carbohydrates, "g")
                    valueRow("Fat", outcome.nutrition.fat, "g")
                    valueRow("Fiber", outcome.nutrition.fiber, "g")
                    Text("per 100 g")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(16)
                .background(Color.vizCard)
                .cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))

                // Only an unclear capture earns the retake prompt; a partial
                // read is already explained by the warnings below it.
                if outcome.clarity == .unclear {
                    ConfidenceBadge(icon: "eye.trianglebadge.exclamationmark",
                                    text: unclearText(outcome), color: .vizAmber)
                }
                ForEach(Array(outcome.warnings.enumerated()), id: \.offset) { _, warning in
                    ConfidenceBadge(icon: "exclamationmark.triangle.fill", text: warning, color: .vizAmber)
                }

                if outcome.clarity == .unclear {
                    primaryButton("Retake") { coordinator.retake() }
                    secondaryButton("Use anyway") { onResult(outcome); dismiss() }
                } else {
                    primaryButton("Use these values") { onResult(outcome); dismiss() }
                    secondaryButton("Retake") { coordinator.retake() }
                }
            }
            .padding(20)
        }
        .background(Color.vizBackground.ignoresSafeArea())
    }

    private func unclearText(_ outcome: LabelScanOutcome) -> String {
        var text = "This capture looks unclear — retake?"
        if outcome.sourceKind == .barcode { text += " Showing the barcode's database values." }
        return text
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(Color.vizGreen)
                .foregroundColor(.white)
                .cornerRadius(16)
        }
    }

    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Color.vizCard)
                .foregroundColor(.vizText)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))
        }
    }

    private func valueRow(_ label: String, _ value: Double, _ unit: String) -> some View {
        HStack {
            Text(label).font(.subheadline).foregroundColor(.vizText)
            Spacer()
            Text("\(value.tenthText) \(unit)")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundColor(.vizText)
        }
    }

    // MARK: Failed

    private func failedView(_ message: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundColor(.orange)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("Try Again") { coordinator.retake() }
                .buttonStyle(.borderedProminent)
                .tint(.vizGreen)
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Text("Choose a photo instead").foregroundColor(.white.opacity(0.9))
            }
        }
        .padding(24)
    }
}

/// State machine behind `LabelScanView`.
@MainActor
final class LabelScanCoordinator: ObservableObject {
    enum Phase: Equatable {
        case scanning
        case processing
        case review(LabelScanOutcome)
        case failed(String)
    }

    @Published var phase: Phase = .scanning
    @Published var cameraAvailable = true
    @Published var barcodeProduct: BrandedFood?
    /// Lookups in flight. A counter, not a Bool: two distinct codes can drift
    /// through the viewfinder and both be resolving when the shutter fires.
    @Published private(set) var pendingLookups = 0
    var barcodeLookupPending: Bool { pendingLookups > 0 }

    private let labelService = NutritionLabelService()
    private let brandedService: BrandedFoodService
    private var lookedUp = Set<String>()

    init(nutritionService: NutritionService = NutritionService()) {
        self.brandedService = BrandedFoodService(nutritionService: nutritionService)
    }

    var isBusy: Bool {
        if case .processing = phase { return true }
        return false
    }

    var isReviewing: Bool {
        if case .review = phase { return true }
        return false
    }

    func retake() { phase = .scanning }

    /// Passive: one lookup per distinct code; the first verified hit sticks.
    func handleBarcode(_ code: String) async {
        let digits = BrandedFoodService.normalizeGTIN(code)
        guard digits.count >= 8, !lookedUp.contains(digits), barcodeProduct == nil else { return }
        lookedUp.insert(digits)
        pendingLookups += 1
        defer { pendingLookups -= 1 }
        if let product = try? await brandedService.lookup(gtin: digits), barcodeProduct == nil {
            barcodeProduct = product
        }
    }

    func handleCapturedImage(_ image: UIImage, foodName: String) async {
        await read(image, foodName: foodName)
    }

    func handlePickedPhoto(_ data: Data, foodName: String) async {
        guard let image = UIImage(data: data) else {
            phase = .failed("That photo could not be opened.")
            return
        }
        if barcodeProduct == nil {
            // Vision on a full-size library photo takes a few hundred ms; keep it
            // off the main actor so the sheet stays responsive.
            let code = await Task.detached(priority: .userInitiated) {
                LabelCameraController.detectBarcode(in: image)
            }.value
            if let code { await handleBarcode(code) }
        }
        await read(image, foodName: foodName)
    }

    private func read(_ image: UIImage, foodName: String) async {
        switch phase {
        case .scanning, .failed: break
        default: return
        }
        phase = .processing

        var label: NutritionPer100g? = nil
        var warnings: [String] = []
        var serving: ServingSize? = nil
        var reading: LabelReading? = nil
        if GeminiClient.isConfigured {
            do {
                let result = try await labelService.extract(image: image, foodName: foodName)
                label = result.nutrition
                warnings = result.warnings
                serving = result.reading.serving
                reading = result.reading
            } catch {
                warnings.append("Label reading failed: \(error.localizedDescription)")
            }
        } else {
            warnings.append("Gemini API key not configured — the label text cannot be read; barcode lookups still work.")
        }

        // A barcode seen just before the shutter may still be resolving; give
        // it a moment so the merge can use it.
        var waited = 0
        while pendingLookups > 0 && waited < 15 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            waited += 1
        }

        // No reading at all (no key, call failed) is unclear by definition.
        let clarity = reading.map(NutritionLabelService.readingClarity) ?? .unclear
        if let outcome = NutritionLabelService.merge(label: label, labelWarnings: warnings,
                                                     barcode: barcodeProduct, foodName: foodName,
                                                     serving: serving, clarity: clarity) {
            phase = .review(outcome)
        } else {
            phase = .failed(warnings.first
                ?? "Could not read a nutrition panel. Try again with the panel flat and well lit.")
        }
    }
}
