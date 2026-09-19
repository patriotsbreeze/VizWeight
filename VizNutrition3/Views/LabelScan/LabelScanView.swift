import SwiftUI
import PhotosUI

/// Which of the two per-food scan buttons opened the sheet. Barcode mode reads
/// only the code and resolves it to a USDA Branded row — no photo of the panel
/// is taken. Label mode photographs the Nutrition Facts panel for Gemini and
/// still picks up a barcode passively.
enum ScanMode {
    case barcode
    case label
}

/// Sheet for one food. Label mode: photograph (or pick) the product's
/// Nutrition Facts panel, read it with Gemini, passively look up any barcode
/// seen in the viewfinder. Barcode mode: read the barcode alone and review its
/// Branded row. Either way hands back a `LabelScanOutcome`. Camera denied or
/// no camera (simulator) → the photo picker still works.
struct LabelScanView: View {
    let foodName: String
    let onResult: (LabelScanOutcome) -> Void

    // The mode is fixed when the sheet opens (only "Scan label instead" flips
    // the coordinator afterwards), so it goes into the initial StateObject;
    // the food name travels with each call instead of into the initialiser.
    @StateObject private var coordinator: LabelScanCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var cameraRef: LabelCameraController?
    @State private var pickedItem: PhotosPickerItem?

    init(foodName: String, mode: ScanMode = .label, onResult: @escaping (LabelScanOutcome) -> Void) {
        self.foodName = foodName
        self.onResult = onResult
        _coordinator = StateObject(wrappedValue: LabelScanCoordinator(mode: mode))
    }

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
                case .barcodeNotFound(let gtin):
                    notFoundView(gtin)
                }
            }
            .navigationTitle(coordinator.mode == .barcode ? "Scan Barcode" : "Scan Nutrition Label")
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
                    onBarcode: { code in Task { await coordinator.handleBarcode(code, foodName: foodName) } },
                    onPermissionDenied: { coordinator.cameraAvailable = false },
                    controllerRef: $cameraRef
                )
                .ignoresSafeArea()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "camera.slash")
                        .font(.system(size: 40))
                        .foregroundColor(.white.opacity(0.7))
                    Text(coordinator.mode == .barcode
                         ? "Camera unavailable. Choose a photo of the barcode instead."
                         : "Camera unavailable. Choose a photo of the label instead.")
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
            }

            VStack(spacing: 10) {
                Text(overlayHint)
                    .font(.caption)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(Color.black.opacity(0.55))
                    .cornerRadius(8)
                    .padding(.top, 12)
                    .padding(.horizontal, 24)

                // The passive-barcode chip belongs to label mode only: in
                // barcode mode the lookup IS the scan and shows as "busy".
                if coordinator.mode == .label {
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
                }

                Spacer()

                if coordinator.isBusy {
                    HStack(spacing: 10) {
                        ProgressView().tint(.white)
                        Text(coordinator.mode == .barcode ? "Looking up barcode…" : "Reading label…")
                            .foregroundColor(.white)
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

    private var overlayHint: String {
        switch coordinator.mode {
        case .barcode:
            return "Point the camera at the product's barcode — it is read automatically."
        case .label:
            return "Frame the Nutrition Facts panel. A barcode in view is picked up automatically."
        }
    }

    /// Photo picker on the left in both modes; the shutter only in label mode
    /// (a barcode is read off the live frames, there is nothing to capture).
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

            if coordinator.mode == .label {
                Button(action: { cameraRef?.capturePhoto() }) {
                    ZStack {
                        Circle().stroke(Color.white, lineWidth: 4).frame(width: 72, height: 72)
                        Circle().fill(Color.white).frame(width: 60, height: 60)
                    }
                }
                .disabled(!coordinator.cameraAvailable || coordinator.isBusy)
                .opacity(coordinator.cameraAvailable && !coordinator.isBusy ? 1 : 0.4)
            }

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
                    secondaryButton(coordinator.mode == .barcode ? "Scan again" : "Retake") { coordinator.retake() }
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

    // MARK: Failed / not found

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
            if coordinator.mode == .barcode {
                Button("Scan label instead") { coordinator.switchToLabel() }
                    .foregroundColor(.white.opacity(0.9))
            }
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Text("Choose a photo instead").foregroundColor(.white.opacity(0.9))
            }
        }
        .padding(24)
    }

    /// Barcode mode only: the code was read fine, FDC just has no row for it.
    private func notFoundView(_ gtin: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "barcode")
                .font(.system(size: 40))
                .foregroundColor(.white.opacity(0.7))
            Text("Barcode \(gtin) isn't in the USDA Branded Foods database.")
                .font(.subheadline)
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("Scan again") { coordinator.retake() }
                .buttonStyle(.borderedProminent)
                .tint(.vizGreen)
            Button("Scan label instead") { coordinator.switchToLabel() }
                .foregroundColor(.white.opacity(0.9))
            PhotosPicker(selection: $pickedItem, matching: .images) {
                Text("Choose a photo of the barcode").foregroundColor(.white.opacity(0.9))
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
        /// Barcode mode: the digits were read but FDC has no Branded row.
        case barcodeNotFound(String)
    }

    @Published var phase: Phase = .scanning
    @Published var cameraAvailable = true
    @Published var barcodeProduct: BrandedFood?
    @Published var mode: ScanMode
    /// Lookups in flight. A counter, not a Bool: two distinct codes can drift
    /// through the viewfinder and both be resolving when the shutter fires.
    @Published private(set) var pendingLookups = 0
    var barcodeLookupPending: Bool { pendingLookups > 0 }

    private let labelService = NutritionLabelService()
    /// GTIN digits → Branded row. Defaults to `BrandedFoodService.lookup(gtin:)`;
    /// injectable so the state machine is unit-tested without the network.
    private let lookup: (String) async throws -> BrandedFood?
    /// Label mode's passive dedupe: one lookup per distinct code seen in the
    /// viewfinder. Barcode mode never consults it — there the phase guard
    /// serialises lookups, and the same code must stay free to retry after
    /// a miss or a failed request.
    private var lookedUp = Set<String>()

    init(mode: ScanMode = .label,
         nutritionService: NutritionService = NutritionService(),
         lookup: ((String) async throws -> BrandedFood?)? = nil) {
        self.mode = mode
        // The default closure captures a local, not `self`: stored properties
        // are not all initialised yet at this point.
        let service = BrandedFoodService(nutritionService: nutritionService)
        self.lookup = lookup ?? { try await service.lookup(gtin: $0) }
    }

    var isBusy: Bool {
        if case .processing = phase { return true }
        return false
    }

    var isReviewing: Bool {
        if case .review = phase { return true }
        return false
    }

    /// Back to the viewfinder. Barcode mode forgets the row it just resolved
    /// so the next read starts clean; label mode keeps the passive barcode so
    /// a code seen before the shutter still rescues the next try.
    func retake() {
        phase = .scanning
        if mode == .barcode { barcodeProduct = nil }
    }

    /// From a barcode miss or failure to label mode. Clears the passive
    /// barcode unconditionally: the code that just missed must not leak into
    /// the label merge as a rescue row.
    func switchToLabel() {
        barcodeProduct = nil
        lookedUp.removeAll()
        mode = .label
        phase = .scanning
    }

    /// Label mode — passive: one lookup per distinct code; the first verified
    /// hit sticks. Barcode mode — the lookup IS the scan: its row becomes the
    /// outcome under review, a miss reports not-found. Accepted from the
    /// not-found and failed phases too, so the photo picker on those views
    /// can feed a code in — the same one again included (mirrors `read()`'s
    /// guard).
    func handleBarcode(_ code: String, foodName: String) async {
        let digits = BrandedFoodService.normalizeGTIN(code)
        switch mode {
        case .label:
            guard digits.count >= 8, !lookedUp.contains(digits), barcodeProduct == nil else { return }
            lookedUp.insert(digits)
            pendingLookups += 1
            defer { pendingLookups -= 1 }
            if let product = try? await lookup(digits), barcodeProduct == nil {
                barcodeProduct = product
            }

        case .barcode:
            // Only the phase gates re-entry; the code is not remembered, so
            // a photo of the SAME barcode picked from the not-found or failed
            // view asks FDC again (a transient miss must be retryable).
            switch phase {
            case .scanning, .failed, .barcodeNotFound: break
            default: return
            }
            guard digits.count >= 8 else { return }
            phase = .processing
            pendingLookups += 1
            defer { pendingLookups -= 1 }
            do {
                if let product = try await lookup(digits) {
                    barcodeProduct = product
                    phase = .review(NutritionLabelService.barcodeOutcome(product, foodName: foodName))
                } else {
                    phase = .barcodeNotFound(digits)
                }
            } catch {
                phase = .failed("Barcode lookup failed: \(error.localizedDescription)")
            }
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
        switch mode {
        case .barcode:
            if let code = await detectBarcode(in: image) {
                await handleBarcode(code, foodName: foodName)
            } else {
                phase = .failed("No barcode was found in that photo. Try a closer, sharper shot of the barcode.")
            }
        case .label:
            if barcodeProduct == nil, let code = await detectBarcode(in: image) {
                await handleBarcode(code, foodName: foodName)
            }
            await read(image, foodName: foodName)
        }
    }

    /// Vision on a full-size library photo takes a few hundred ms; keep it
    /// off the main actor so the sheet stays responsive.
    private func detectBarcode(in image: UIImage) async -> String? {
        await Task.detached(priority: .userInitiated) {
            LabelCameraController.detectBarcode(in: image)
        }.value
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
