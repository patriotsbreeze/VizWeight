import SwiftUI

/// Multi-view confirm step: shows each identified food with its alternatives so
/// the user can correct a misidentification before it drives density/nutrition
/// lookups. Wrong food ID is a garbage-in error the geometry can't recover from,
/// so a one-tap correction here is the cheapest accuracy win in the pipeline.
///
/// Brand-aware: when the identifier saw packaging, a "Branded product?" block
/// offers tappable brand candidates backed by the USDA Branded database; the
/// free-text field suggests both generic and branded matches as you type; and
/// every card can scan the product's barcode (→ its Branded row) or its
/// Nutrition Facts panel (→ Source: Nutrition Label). Whichever of brand
/// pick, suggestion or scan the user did LAST sets the nutrition.
struct FoodConfirmView: View {
    let foods: [FoodIdentification]
    /// Choices made at an earlier confirm step (the "before" scan), keyed by
    /// canonical name, so the same food is pre-selected on the "after" scan.
    var initialResolutions: [String: FoodResolution] = [:]
    var canonicalKey: (String) -> String = { $0.lowercased() }
    let onConfirm: ([ConfirmedFood]) -> Void
    var nutritionService: NutritionService = NutritionService()

    /// One row of the live free-text search.
    struct SearchSuggestion: Equatable, Identifiable {
        enum Kind: Equatable { case generic, branded }
        let id: String
        let kind: Kind
        let title: String
        let subtitle: String
        let nutrition: NutritionPer100g
        let brandRow: BrandedFood?
    }

    /// Everything the card knows about one food. Replaces the old
    /// selection/customName/removed dictionaries plus the single
    /// `editingCustomFor`, whose one-at-a-time nature silently dropped the
    /// typed name of every food but the last one edited.
    struct ItemState {
        enum Choice: Equatable {
            case option(String)
            case brand(BrandedFood)
            case custom
            case removed
        }
        var choice: Choice
        /// Last generic option selected — the geometry/density name when a
        /// brand row is chosen on top of it.
        var genericName: String
        var customText: String = ""
        var suggestions: [SearchSuggestion] = []
        /// The tapped search row. Any option tap, brand pick or edit of the
        /// typed text clears it; the after card may re-seed a carried generic
        /// one under the option that matches its title (`defaultState`).
        var pickedSuggestion: SearchSuggestion? = nil
        /// The most recent scan of either kind; carried even when superseded.
        var labelScan: LabelScanOutcome? = nil
        var searching = false
        /// Which override slot the user touched last. Only consulted while
        /// that slot's payload is still present (`effectiveOverride`), so a
        /// stale stamp after a deselect or Clear is harmless.
        var lastOverride: NutritionOverrideSource? = nil
    }

    private struct ProductPickerRequest: Identifiable {
        let id = UUID()
        let foodID: UUID
        let query: String
    }

    private struct ScanRequest: Identifiable {
        let id = UUID()
        let foodID: UUID
        let mode: ScanMode
    }

    @State private var items: [UUID: ItemState] = [:]
    /// Focus only — never consulted when resolving names.
    @FocusState private var focusedField: UUID?
    @State private var productPicker: ProductPickerRequest?
    @State private var scanRequest: ScanRequest?
    @State private var searchTasks: [UUID: Task<Void, Never>] = [:]
    /// Shared with the scan sheet, so the summary row keeps the basis the user
    /// just read the values in.
    @AppStorage(NutritionBasis.storageKey) private var preferredBasis: NutritionBasis = .perServing

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Confirm each item")
                    .font(.title3.bold())
                    .foregroundColor(.vizText)
                Text("Tap to correct anything the scanner got wrong. For packaged foods, pick the brand or scan the label — accurate names mean accurate calories.")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                ForEach(foods) { food in
                    foodCard(food)
                }

                Button(action: confirm) {
                    Text(removedCount == foods.count ? "Nothing to Log" : "Looks Good")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.vizGreen)
                        .foregroundColor(.white)
                        .cornerRadius(16)
                }
                .padding(.top, 4)
            }
            .padding(20)
        }
        .background(Color.vizBackground.ignoresSafeArea())
        .onAppear(perform: seedStates)
        .sheet(item: $productPicker) { request in
            BrandedProductPickerView(
                initialQuery: request.query,
                service: BrandedFoodService(nutritionService: nutritionService)
            ) { row in
                if let food = foods.first(where: { $0.id == request.foodID }) {
                    update(food) {
                        $0.choice = .brand(row)
                        $0.pickedSuggestion = nil
                        $0.lastOverride = .brandRow
                    }
                }
                focusedField = nil
            }
        }
        .sheet(item: $scanRequest) { request in
            if let food = foods.first(where: { $0.id == request.foodID }) {
                LabelScanView(foodName: scanName(for: food), mode: request.mode) { outcome in
                    update(food) { $0.labelScan = outcome; $0.lastOverride = .scan }
                }
            }
        }
    }

    // MARK: - State helpers

    private func seedStates() {
        for food in foods where items[food.id] == nil {
            items[food.id] = defaultState(for: food)
        }
    }

    /// Fresh state, or the carried-over decision from an earlier confirm step.
    /// Re-seeds the winner too (`lastOverride`), so the after card resolves
    /// exactly as the before card did unless the user changes something.
    private func defaultState(for food: FoodIdentification) -> ItemState {
        var state = ItemState(choice: .option(food.name), genericName: food.name)
        guard let prior = initialResolutions[canonicalKey(food.name)] else { return state }
        if let row = prior.brandRow {
            state.choice = .brand(row)
            state.genericName = prior.chosenName
        } else {
            if options(for: food).contains(where: { $0.caseInsensitiveCompare(prior.chosenName) == .orderedSame }) {
                state.choice = .option(prior.chosenName)
            } else {
                state.choice = .custom
                state.customText = prior.chosenName
            }
            state.genericName = prior.chosenName
            // A tapped GENERIC suggestion has no row to re-show, so it is
            // rebuilt from the override it produced — under whichever choice
            // carries its name. Stamping it as the winner matters even when
            // an identified option matches the title: without it the card
            // would see only the carried (losing) scan and let that win.
            if let carried = Self.carriedGenericSuggestion(prior) {
                state.pickedSuggestion = carried
                state.lastOverride = .suggestion
            }
        }
        state.labelScan = prior.labelScan
        switch prior.overrideSource {
        case .brandRow?:
            state.lastOverride = .brandRow
        case .scan?:
            state.lastOverride = .scan
        case .suggestion?:
            // A branded suggestion re-seeds as its row (`.brand` choice above);
            // a generic one was stamped when it was rebuilt.
            if prior.brandRow != nil { state.lastOverride = .brandRow }
        case nil:
            break
        }
        return state
    }

    /// The generic USDA row a before-card suggestion resolved to, rebuilt as
    /// a search row so the after card can carry it. Nil for anything else —
    /// a branded suggestion is re-seeded from its `brandRow` instead.
    private static func carriedGenericSuggestion(_ prior: FoodResolution) -> SearchSuggestion? {
        guard prior.overrideSource == .suggestion, prior.brandRow == nil,
              let override = prior.override else { return nil }
        return SearchSuggestion(
            id: "g:\(override.fdcId ?? 0)", kind: .generic, title: prior.chosenName,
            subtitle: "USDA", nutrition: override, brandRow: nil)
    }

    private func state(for food: FoodIdentification) -> ItemState {
        items[food.id] ?? defaultState(for: food)
    }

    private func update(_ food: FoodIdentification, _ change: (inout ItemState) -> Void) {
        var s = state(for: food)
        change(&s)
        items[food.id] = s
    }

    private var removedCount: Int {
        foods.filter { state(for: $0).choice == .removed }.count
    }

    /// Best guess first, then alternatives, de-duplicated (case-insensitive).
    private func options(for food: FoodIdentification) -> [String] {
        var seen = Set<String>()
        return ([food.name] + food.alternatives).filter { seen.insert($0.lowercased()).inserted }
    }

    private func isOptionSelected(_ option: String, in s: ItemState) -> Bool {
        if case .option(let chosen) = s.choice {
            return chosen.caseInsensitiveCompare(option) == .orderedSame
        }
        return false
    }

    private func customLabel(_ s: ItemState) -> String {
        let typed = s.customText.trimmingCharacters(in: .whitespaces)
        if s.choice == .custom, !typed.isEmpty { return typed }
        return "Something else…"
    }

    /// Name handed to the label scanner (its per-100 g profile is keyed by it).
    private func scanName(for food: FoodIdentification) -> String {
        let s = state(for: food)
        switch s.choice {
        case .option(let name): return name
        case .brand(let row): return "\(row.displayBrand) \(row.description.capitalized)"
        case .custom:
            let typed = s.customText.trimmingCharacters(in: .whitespaces)
            return typed.isEmpty ? s.genericName : typed
        case .removed: return food.name
        }
    }

    // MARK: - Card

    @ViewBuilder
    private func foodCard(_ food: FoodIdentification) -> some View {
        let s = state(for: food)
        let removed = s.choice == .removed

        VStack(alignment: .leading, spacing: 10) {
            ForEach(options(for: food), id: \.self) { option in
                choiceRow(
                    label: option.capitalized,
                    selected: isOptionSelected(option, in: s),
                    action: {
                        update(food) {
                            $0.choice = .option(option)
                            $0.genericName = option
                            $0.pickedSuggestion = nil
                        }
                        focusedField = nil
                    }
                )
            }

            if food.isPackaged || !food.brandCandidates.isEmpty || isBrandChoice(s) {
                brandBlock(food, s)
            }

            // Free-text escape hatch, with live generic + branded suggestions.
            choiceRow(
                label: customLabel(s),
                selected: s.choice == .custom,
                action: {
                    update(food) { $0.choice = .custom }
                    focusedField = food.id
                }
            )

            if s.choice == .custom {
                TextField("Type a food or a brand product", text: Binding(
                    get: { state(for: food).customText },
                    set: { newValue in
                        update(food) { $0.customText = newValue; $0.pickedSuggestion = nil }
                        scheduleSearch(food, query: newValue)
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .focused($focusedField, equals: food.id)

                if s.searching {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Searching USDA and brands…").font(.caption).foregroundColor(.secondary)
                    }
                }
                ForEach(s.suggestions) { suggestion in
                    suggestionRow(food, suggestion, selected: s.pickedSuggestion == suggestion)
                }
            }

            labelScanRow(food, s)

            // Hallucination escape hatch: nothing is actually there.
            choiceRow(
                label: "Nothing here — not a food",
                selected: removed,
                action: {
                    update(food) { $0.choice = .removed }
                    focusedField = nil
                }
            )
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(16)
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizBorder, lineWidth: 1))
        .opacity(removed ? 0.55 : 1)
    }

    private func isBrandChoice(_ s: ItemState) -> Bool {
        if case .brand = s.choice { return true }
        return false
    }

    // MARK: Brand block

    @ViewBuilder
    private func brandBlock(_ food: FoodIdentification, _ s: ItemState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Branded product?", systemImage: "tag")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)

            if case .brand(let row) = s.choice {
                Button(action: {
                    productPicker = ProductPickerRequest(foodID: food.id, query: "\(row.displayBrand) \(row.description.capitalized)")
                }) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "largecircle.fill.circle").foregroundColor(.vizGreen)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.displayBrand)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(.vizText)
                            Text(row.description.capitalized)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.leading)
                            Text(brandDetail(row, s))
                                .font(.system(size: 10))
                                .foregroundColor(.secondary.opacity(0.8))
                        }
                        Spacer()
                        Text("Change").font(.caption).foregroundColor(.vizGreen)
                    }
                }
            }

            ForEach(food.brandCandidates, id: \.self) { candidate in
                Button(action: { productPicker = ProductPickerRequest(foodID: food.id, query: candidate) }) {
                    HStack(spacing: 10) {
                        Image(systemName: "tag.fill")
                            .font(.system(size: 13))
                            .foregroundColor(.vizAmber)
                        Text(candidate)
                            .font(.system(size: 15))
                            .foregroundColor(.vizText)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                    }
                }
            }

            Button(action: {
                productPicker = ProductPickerRequest(foodID: food.id, query: food.brandCandidates.first ?? s.genericName)
            }) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                    Text("Search brands…")
                        .font(.system(size: 15))
                        .foregroundColor(.vizText)
                    Spacer()
                }
            }
        }
        .padding(10)
        .background(Color.vizBackground.opacity(0.7))
        .cornerRadius(10)
    }

    private func brandDetail(_ row: BrandedFood, _ s: ItemState) -> String {
        var parts = ["Source: Brand Database", "\(row.nutrition.calories.tenthText) kcal/100 g"]
        if let serving = row.servingText { parts.append("serving \(serving)") }
        if Self.effectiveOverride(s) == .scan { parts.append("nutrition from the newer scan") }
        return parts.joined(separator: " · ")
    }

    // MARK: Suggestions

    private func suggestionRow(_ food: FoodIdentification, _ suggestion: SearchSuggestion, selected: Bool) -> some View {
        Button(action: {
            update(food) {
                $0.pickedSuggestion = suggestion
                $0.customText = suggestion.title
                $0.lastOverride = .suggestion
            }
            focusedField = nil
        }) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundColor(selected ? .vizGreen : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.title)
                        .font(.system(size: 14))
                        .foregroundColor(.vizText)
                        .multilineTextAlignment(.leading)
                    Text(suggestion.subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text(suggestion.kind == .branded ? "Brand" : "Generic")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background((suggestion.kind == .branded ? Color.vizAmber : Color.vizGreen).opacity(0.15))
                    .foregroundColor(suggestion.kind == .branded ? .vizAmber : .vizGreen)
                    .cornerRadius(4)
            }
        }
    }

    /// 350 ms debounce, ≥ 2 characters, one generic and one Branded USDA
    /// search in parallel. Brand rows lead when the text reads like a brand.
    private func scheduleSearch(_ food: FoodIdentification, query: String) {
        searchTasks[food.id]?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            update(food) { $0.suggestions = []; $0.searching = false }
            return
        }
        let service = nutritionService
        let brandedService = BrandedFoodService(nutritionService: service)
        searchTasks[food.id] = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            if Task.isCancelled { return }
            update(food) { $0.searching = true }

            async let genericRows: [USDAFood] = (try? await service.searchUSDA(query: trimmed, dataTypes: USDADataType.generic, pageSize: 5)) ?? []
            async let brandedRows: [USDAFood] = (try? await service.searchUSDA(query: trimmed, dataTypes: [.branded], pageSize: 5)) ?? []
            let generic = await genericRows
            let branded = await brandedRows
            if Task.isCancelled { return }

            let brandedSuggestions: [SearchSuggestion] = branded.map { row in
                let product = brandedService.brandedFood(from: row, queryName: trimmed)
                return SearchSuggestion(
                    id: "b:\(row.fdcId)",
                    kind: .branded,
                    title: row.description.capitalized,
                    subtitle: "\(product.displayBrand) · \(product.nutrition.calories.tenthText) kcal/100 g",
                    nutrition: product.nutrition,
                    brandRow: product)
            }
            let genericSuggestions: [SearchSuggestion] = generic.map { row in
                var n = service.extractNutrition(from: row, name: trimmed)
                n.matchedDescription = row.description
                return SearchSuggestion(
                    id: "g:\(row.fdcId)",
                    kind: .generic,
                    title: row.description,
                    subtitle: "USDA · \(n.calories.tenthText) kcal/100 g",
                    nutrition: n,
                    brandRow: nil)
            }
            let brandFirst = NutritionService.brandSignal(query: trimmed, hint: .none, branded: branded, generic: generic)
            let ordered = brandFirst ? brandedSuggestions + genericSuggestions : genericSuggestions + brandedSuggestions
            update(food) { $0.suggestions = ordered; $0.searching = false }
        }
    }

    // MARK: Barcode / label scan

    /// "150.0 kcal/serving" or "61.2 kcal/100 g" — whichever basis the review
    /// sheet just showed, so the figure the user approved does not change the
    /// moment the sheet closes. The brand-row and search-suggestion subtitles
    /// stay per 100 g on purpose: those are candidates to compare against each
    /// other, and a search hit has no serving at all.
    private func scanCalorieText(_ scan: LabelScanOutcome) -> String {
        let basis = scan.resolvedBasis(preferred: preferredBasis)
        let kcal = scan.macros(in: basis).calories.tenthText
        guard basis == .perServing else { return "\(kcal) kcal/100 \(scan.servingIsVolume ? "ml" : "g")" }
        return "\(kcal) kcal/serving"
    }

    @ViewBuilder
    private func labelScanRow(_ food: FoodIdentification, _ s: ItemState) -> some View {
        if let scan = s.labelScan {
            let inUse = Self.effectiveOverride(s) == .scan
            let kind = scan.sourceKind == .barcode ? "Barcode" : "Label"
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: inUse ? "checkmark.seal.fill" : "seal")
                        .foregroundColor(inUse ? .vizGreen : .secondary)
                    Text("\(kind) scanned · \(scanCalorieText(scan))")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(inUse ? .vizText : .secondary)
                    Spacer()
                    if !inUse {
                        Button("Use") { update(food) { $0.lastOverride = .scan } }
                            .font(.caption)
                            .foregroundColor(.vizGreen)
                    }
                    Button("Rescan") {
                        scanRequest = ScanRequest(foodID: food.id, mode: scan.sourceKind == .barcode ? .barcode : .label)
                    }
                    .font(.caption)
                    .foregroundColor(.vizGreen)
                    Button("Clear") {
                        update(food) {
                            $0.labelScan = nil
                            if $0.lastOverride == .scan { $0.lastOverride = nil }
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
                if !inUse {
                    Text("Not in use — your later brand pick / suggestion sets the nutrition.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                SourceCaption(source: scan.nutrition.source,
                              detail: scan.nutrition.sourceDetail,
                              description: scan.nutrition.displayDescription)
                ForEach(Array(scan.warnings.enumerated()), id: \.offset) { _, warning in
                    ConfidenceBadge(icon: "exclamationmark.triangle.fill", text: warning, color: .vizAmber)
                }
            }
        } else {
            HStack(spacing: 8) {
                scanButton("Scan barcode", systemImage: "barcode") {
                    scanRequest = ScanRequest(foodID: food.id, mode: .barcode)
                }
                scanButton("Scan label", systemImage: "doc.text.viewfinder") {
                    scanRequest = ScanRequest(foodID: food.id, mode: .label)
                }
            }
        }
    }

    private func scanButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(Color.vizBackground)
                .foregroundColor(.vizText)
                .cornerRadius(10)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.vizBorder, lineWidth: 1))
        }
    }

    // MARK: Rows

    private func choiceRow(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .foregroundColor(selected ? .vizGreen : .secondary)
                Text(label)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .foregroundColor(.vizText)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
        }
    }

    // MARK: - Resolution

    private func confirm() {
        focusedField = nil
        for task in searchTasks.values { task.cancel() }
        onConfirm(Self.resolve(foods: foods, items: items, canonicalKey: canonicalKey))
    }

    /// Which override slot resolves the nutrition: the one touched last, if
    /// its payload is still on the card; otherwise the only remaining payload
    /// (a stale stamp after a deselect or Clear falls through). A brand row
    /// is present iff the `.brand` choice is selected, a scan iff `labelScan`
    /// is set, and a suggestion iff one is picked — under any choice, since
    /// every choice change that should drop it already clears the field and
    /// the after card re-seeds a carried generic one under a matching option.
    ///
    /// `nonisolated` for the same reason as `resolve`.
    nonisolated static func effectiveOverride(_ s: ItemState) -> NutritionOverrideSource? {
        func present(_ source: NutritionOverrideSource) -> Bool {
            switch source {
            case .brandRow:
                if case .brand = s.choice { return true }
                return false
            case .suggestion:
                return s.pickedSuggestion != nil
            case .scan:
                return s.labelScan != nil
            }
        }
        if let last = s.lastOverride, present(last) { return last }
        return [.scan, .suggestion, .brandRow].first(where: present)
    }

    /// Pure: card states → confirmed foods. Reads every food's own state, so a
    /// typed name on one card can no longer be lost by editing another.
    ///
    /// Override precedence is last-write-wins across the Branded row, the
    /// tapped suggestion and the scan (`effectiveOverride`); the losers stay
    /// on the resolution as carried payloads (`brandRow`, `labelScan`) so the
    /// after-confirm card can re-show them, and `overrideSource` records the
    /// winner. The geometry name stays generic; a brand product only changes
    /// `displayName`, and a scan names the product only when nothing else did.
    ///
    /// `nonisolated`: `View` is main-actor-isolated on current SDKs, and this
    /// pure helper is called from synchronous unit tests.
    nonisolated static func resolve(foods: [FoodIdentification],
                                    items: [UUID: ItemState],
                                    canonicalKey: (String) -> String) -> [ConfirmedFood] {
        foods.compactMap { food -> ConfirmedFood? in
            let s = items[food.id] ?? ItemState(choice: .option(food.name), genericName: food.name)
            var chosenName = food.name
            var resolution = FoodResolution(chosenName: food.name,
                                            hint: food.isPackaged ? .packaged : .none)

            switch s.choice {
            case .removed:
                return nil

            case .option(let name):
                chosenName = name

            case .brand(let row):
                chosenName = s.genericName
                resolution.hint = .brand(row.displayBrand)
                resolution.brandRow = row
                resolution.displayName = "\(row.displayBrand) \(row.description.capitalized)"

            case .custom:
                let typed = s.customText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let suggestion = s.pickedSuggestion {
                    chosenName = suggestion.title
                    if suggestion.kind == .branded, let row = suggestion.brandRow {
                        resolution.hint = .brand(row.displayBrand)
                        resolution.brandRow = row
                        resolution.displayName = "\(row.displayBrand) \(row.description.capitalized)"
                    }
                } else {
                    chosenName = typed.isEmpty ? s.genericName : typed
                }
            }

            resolution.labelScan = s.labelScan
            let winner = effectiveOverride(s)
            resolution.overrideSource = winner
            switch winner {
            case .brandRow?:
                if case .brand(let row) = s.choice { resolution.override = row.nutrition }
            case .suggestion?:
                // Read from the payload, not the choice: a carried generic
                // suggestion sits under an `.option` on the after card.
                resolution.override = s.pickedSuggestion?.nutrition
            case .scan?:
                if let scan = s.labelScan {
                    resolution.override = scan.nutrition
                    resolution.overrideWarnings = scan.warnings
                    if resolution.displayName == nil, let product = scan.productName, !product.isEmpty {
                        resolution.displayName = product
                    }
                    if resolution.hint == BrandHint.none, let brand = scan.nutrition.sourceDetail {
                        resolution.hint = .brand(brand)
                    }
                }
            case nil:
                break
            }

            resolution.chosenName = chosenName
            if var override = resolution.override {
                override.foodName = chosenName
                resolution.override = override
            }
            let identified = chosenName.caseInsensitiveCompare(food.name) == .orderedSame
                ? food
                : food.renamed(to: chosenName)
            return ConfirmedFood(food: identified, resolution: resolution)
        }
    }
}
