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
    /// Which column the review sheet prints, remembered across scans. Lives on
    /// the view because `@AppStorage` is a `DynamicProperty` and does nothing
    /// on the coordinator. Per serving is the default: a US panel has no
    /// per-100 g column, so it is the only figure the user can check against
    /// the box.
    @AppStorage(NutritionBasis.storageKey) private var preferredBasis: NutritionBasis = .perServing
    // Recovery sheet: what the user types when the panel printed no serving
    // weight. `netWeightIsOunces` toggles the unit of the net-weight field
    // only — the servings count and the direct gram field are unitless.
    @State private var netWeightText = ""
    @State private var netWeightIsOunces = false
    @State private var servingsText = ""
    @State private var directGramsText = ""
    @State private var showingRowPicker = false
    @State private var rowPickerQuery = ""
    @State private var askingDirectly = false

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
                case .needsServingWeight(let reading):
                    servingWeightView(reading)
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
        // Resolved every render, never stored: a scan with no serving weight
        // shows per 100 g without rewriting the preference behind it.
        let basis = outcome.resolvedBasis(preferred: preferredBasis)
        let values = outcome.macros(in: basis)
        return ScrollView {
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
                    BasisChips(selected: basis,
                               perServingTitle: outcome.chipTitle(.perServing),
                               per100Title: outcome.chipTitle(.per100g),
                               disabledReason: outcome.perServingUnavailableReason) { preferredBasis = $0 }
                    Divider().overlay(Color.vizBorder)
                    valueRow("Calories", values.calories, "kcal")
                    valueRow("Protein", values.protein, "g")
                    valueRow("Carbohydrates", values.carbohydrates, "g")
                    valueRow("Fat", values.fat, "g")
                    valueRow("Fiber", values.fiber, "g")
                    Text(outcome.basisCaption(basis))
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
                // Only the per-serving column is scaled by the serving weight,
                // so a suspicious one is worth saying only while it is showing.
                if basis == .perServing {
                    ForEach(Array(outcome.perServingWarnings.enumerated()), id: \.offset) { _, warning in
                        ConfidenceBadge(icon: "exclamationmark.triangle.fill", text: warning, color: .vizAmber)
                    }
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

    // MARK: Serving weight

    /// The panel's values were read but nothing says what one serving weighs.
    /// Lead with what WAS read so the scan visibly was not wasted, then ask
    /// for the one missing number — the package's net weight, which is
    /// printed on the front and which the servings-per-container line turns
    /// into a serving weight exactly. "I don't know" borrows a weight from a
    /// USDA Branded row instead, and failing that the user can state the
    /// serving weight outright.
    private func servingWeightView(_ reading: LabelReading) -> some View {
        let servings = Double(servingsText.replacingOccurrences(of: ",", with: "."))
            ?? reading.servingsPerContainer
        let net = netWeightGrams
        let packageWeight = (net.map { n in servings.map { n / $0 } } ?? nil)
        let direct = Double(directGramsText.replacingOccurrences(of: ",", with: "."))

        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text((reading.productName ?? foodName).capitalized)
                    .font(.title3.bold())
                    .foregroundColor(.vizText)
                Text("Read from the panel — we just need to know what one serving weighs.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                VStack(spacing: 10) {
                    if let line = reading.servingSizeText {
                        HStack {
                            Text("Serving").font(.subheadline).foregroundColor(.vizText)
                            Spacer()
                            Text(line)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.vizText)
                        }
                        Divider().overlay(Color.vizBorder)
                    }
                    if let b = reading.perServing {
                        valueRow("Calories", b.calories, "kcal")
                        valueRow("Protein", b.protein, "g")
                        valueRow("Carbohydrates", b.carbs, "g")
                        valueRow("Fat", b.fat, "g")
                        valueRow("Fiber", b.fiber, "g")
                        Text("per serving")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .padding(16)
                .background(Color.vizCard)
                .cornerRadius(16)
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))

                if askingDirectly {
                    directEntryCard(reading, grams: direct)
                } else {
                    packageEntryCard(reading, servings: servings, resolved: packageWeight)
                }

                secondaryButton("Retake — include the whole serving line") { coordinator.retake() }
            }
            .padding(20)
        }
        .background(Color.vizBackground.ignoresSafeArea())
        .sheet(isPresented: $showingRowPicker) {
            BrandedProductPickerView(initialQuery: rowPickerQuery,
                                     service: BrandedFoodService(nutritionService: NutritionService()),
                                     requiresServing: true) { row in
                showingRowPicker = false
                guard let g = row.serving?.grams else { return }
                coordinator.resolveServingWeight(.init(grams: g, source: .usdaRow),
                                                 for: reading, foodName: foodName)
            }
        }
    }

    /// Net weight ÷ servings per container. Both numbers are printed, so the
    /// result is arithmetic rather than an estimate.
    private func packageEntryCard(_ reading: LabelReading, servings: Double?, resolved: Double?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How much does the whole package weigh?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.vizText)
            Text("It's the NET WT on the front of the package.")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                TextField("e.g. 453", text: $netWeightText)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(Color.vizBackground)
                    .cornerRadius(12)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))
                unitChip("g", selected: !netWeightIsOunces) { netWeightIsOunces = false }
                unitChip("oz", selected: netWeightIsOunces) { netWeightIsOunces = true }
            }

            if reading.servingsPerContainer == nil {
                Text("Servings per container")
                    .font(.caption)
                    .foregroundColor(.secondary)
                TextField("e.g. 8", text: $servingsText)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 17, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .background(Color.vizBackground)
                    .cornerRadius(12)
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))
            } else if let s = reading.servingsPerContainer {
                Text("The panel says \(s == s.rounded() ? String(Int(s)) : s.tenthText) servings per container.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if let g = resolved {
                Text("One serving = \(ServingSize.gramsText(g))")
                    .font(.caption)
                    .foregroundColor(.vizGreen)
            }

            primaryButton("Use this weight") {
                guard let g = resolved else { return }
                coordinator.resolveServingWeight(.init(grams: g, source: .package),
                                                 for: reading, foodName: foodName)
            }
            .disabled(resolved == nil)
            .opacity(resolved == nil ? 0.45 : 1)

            secondaryButton("I don't know") {
                rowPickerQuery = [reading.brand, reading.productName ?? foodName]
                    .compactMap { $0 }.joined(separator: " ")
                showingRowPicker = true
                askingDirectly = true
            }
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
    }

    /// Last resort once the package arithmetic and the USDA rows are out.
    private func directEntryCard(_ reading: LabelReading, grams: Double?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What does one serving weigh?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.vizText)
            if let line = reading.servingSizeText {
                Text("One serving is \(line).")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            TextField("grams", text: $directGramsText)
                .keyboardType(.decimalPad)
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Color.vizBackground)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))

            primaryButton("Use these values") {
                guard let g = grams else { return }
                coordinator.resolveServingWeight(.init(grams: g, source: .manual),
                                                 for: reading, foodName: foodName)
            }
            .disabled(grams == nil)
            .opacity(grams == nil ? 0.45 : 1)

            secondaryButton("Search USDA again") {
                rowPickerQuery = [reading.brand, reading.productName ?? foodName]
                    .compactMap { $0 }.joined(separator: " ")
                showingRowPicker = true
            }
            secondaryButton("Give up on this label") { coordinator.abandonServingWeight() }
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
    }

    /// The typed net weight in grams, converting when the oz chip is on.
    private var netWeightGrams: Double? {
        guard let v = Double(netWeightText.replacingOccurrences(of: ",", with: ".")),
              v.isFinite, v > 0 else { return nil }
        return netWeightIsOunces ? v * ServingSize.massOunceGrams : v
    }

    private func unitChip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .semibold))
            .frame(width: 44, height: 44)
            .background(selected ? Color.vizGreen : Color.vizBackground)
            .foregroundColor(selected ? .white : .vizText)
            .cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(selected ? Color.clear : Color.vizBorder, lineWidth: 1))
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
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
        /// The panel's values were read but nothing on it says what one
        /// serving weighs. Everything needed for a profile is in hand except
        /// that one number, so the sheet asks for it instead of failing.
        case needsServingWeight(LabelReading)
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
        switch phase {
        case .review, .needsServingWeight: return true
        default: return false
        }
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
                print("[LabelScan] barcode lookup failed: \(ErrorText.log(error))")
                phase = .failed(ErrorText.friendly(error, service: "The food database",
                                                   fallback: "Couldn't look up that barcode. Check your internet and try again."))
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
                print("[LabelScan] label read failed: \(ErrorText.log(error))")
                warnings.append(ErrorText.friendly(error, service: "The label reader",
                                                   fallback: "Couldn't read the label. Try again with the panel flat and well lit."))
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

        // The panel gave values but no weight to scale them by. A barcode
        // already latched in this capture answers it for free, so spend that
        // before asking the user anything.
        if let r = reading, NutritionLabelService.needsServingWeight(r) {
            if let g = barcodeProduct?.serving?.grams,
               let rescued = completed(r, foodName: foodName,
                                       weight: .init(grams: g, source: .barcode),
                                       readWarnings: warnings) {
                phase = .review(rescued)
                return
            }
            phase = .needsServingWeight(r)
            return
        }

        // No reading at all (no key, call failed) is unclear by definition.
        let clarity = reading.map(NutritionLabelService.readingClarity) ?? .unclear
        if let outcome = NutritionLabelService.merge(label: label, labelWarnings: warnings,
                                                     barcode: barcodeProduct, foodName: foodName,
                                                     serving: serving, clarity: clarity) {
            phase = .review(outcome)
        } else {
            phase = .failed(Self.actionableReason(warnings, notes: reading?.notes))
        }
    }

    /// Re-run the pure pipeline with a serving weight the caller resolved.
    /// Nil only if the reading somehow yields no profile even with a weight,
    /// which `needsServingWeight` has already ruled out.
    func completed(_ r: LabelReading, foodName: String,
                   weight: NutritionLabelService.ServingWeight,
                   readWarnings: [String] = []) -> LabelScanOutcome? {
        let (profile, warnings) = NutritionLabelService.normalize(r, foodName: foodName,
                                                                  servingGramsOverride: weight)
        guard profile != nil else { return nil }
        // The resolved weight is the serving now, whatever the panel printed.
        let serving = ServingSize(grams: weight.grams, householdText: r.servingSizeText,
                                  isVolumeDeclared: weight.source == .printedVolume)
        let extra = readWarnings.filter { !warnings.contains($0) }
        return NutritionLabelService.merge(label: profile, labelWarnings: warnings + extra,
                                           barcode: barcodeProduct, foodName: foodName,
                                           serving: serving,
                                           clarity: NutritionLabelService.readingClarity(r))
    }

    /// Finish a `.needsServingWeight` scan once the sheet has a weight.
    func resolveServingWeight(_ weight: NutritionLabelService.ServingWeight,
                              for r: LabelReading, foodName: String) {
        if let outcome = completed(r, foodName: foodName, weight: weight) {
            phase = .review(outcome)
        } else {
            phase = .failed("Those values could not be turned into a nutrition profile. Try retaking the panel.")
        }
    }

    /// The user declined to supply a weight. Say what is missing rather than
    /// repeating the generic capture advice.
    func abandonServingWeight() {
        phase = .failed("This label prints no serving weight, so its values can't be scaled. "
                        + "Retake with the whole serving line in frame, or scan the barcode instead.")
    }

    /// Gemini's free-text `notes` is appended first, so `warnings.first` shows
    /// the model's commentary and buries the reason the scan actually failed.
    /// Prefer any warning this app wrote; fall back to the note, then to the
    /// generic advice.
    nonisolated static func actionableReason(_ warnings: [String], notes: String?) -> String {
        if let ours = warnings.first(where: { $0 != notes }) { return ours }
        return warnings.first ?? "Could not read a nutrition panel. Try again with the panel flat and well lit."
    }
}

/// "Per serving" / "Per 100 g" switch on the scan review sheet. Same chip
/// idiom as History's `DateChip`: accent fill when selected, hairline border
/// when not. Hand-rolled rather than a segmented `Picker` because a `Picker`
/// cannot disable one segment, and a scan with no serving weight must show
/// the per-serving option greyed with its reason instead of silently dropping
/// it.
///
/// Takes the ALREADY RESOLVED basis plus a callback, not a `Binding`: the
/// stored preference can still say per-serving while a serving-less scan is
/// showing per 100 g, and a binding would leave neither chip highlighted.
struct BasisChips: View {
    let selected: NutritionBasis
    let perServingTitle: String
    let per100Title: String
    /// Nil when the per-serving chip is available.
    let disabledReason: String?
    let onSelect: (NutritionBasis) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                chip(perServingTitle, .perServing, enabled: disabledReason == nil)
                chip(per100Title, .per100g, enabled: true)
                Spacer(minLength: 0)
            }
            if let disabledReason {
                Text(disabledReason)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ title: String, _ value: NutritionBasis, enabled: Bool) -> some View {
        let isSelected = selected == value
        return Text(title)
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(isSelected ? Color.vizGreen : Color.vizBackground)
            .foregroundColor(isSelected ? .white : (enabled ? .vizText : .secondary))
            .cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.clear : Color.vizBorder, lineWidth: 1))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Rectangle())
            .onTapGesture { if enabled { onSelect(value) } }
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
