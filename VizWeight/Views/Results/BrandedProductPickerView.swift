import SwiftUI

/// Search the USDA Branded database and tap the exact product. Opened from a
/// brand candidate (pre-filled with the candidate text) or "Search brands…".
struct BrandedProductPickerView: View {
    let service: BrandedFoodService
    /// Drop rows with no metric serving weight. Set when the caller is here
    /// to BORROW a serving weight — a row without one cannot answer that,
    /// so offering it would only waste a tap.
    let requiresServing: Bool
    let onPick: (BrandedFood) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [BrandedFood] = []
    @State private var searching = false
    @State private var error: String?
    @FocusState private var fieldFocused: Bool

    init(initialQuery: String, service: BrandedFoodService, requiresServing: Bool = false,
         onPick: @escaping (BrandedFood) -> Void) {
        self.service = service
        self.requiresServing = requiresServing
        self.onPick = onPick
        _query = State(initialValue: initialQuery)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                    TextField("Brand or product name", text: $query)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .focused($fieldFocused)
                        .submitLabel(.search)
                    if !query.isEmpty {
                        Button(action: { query = "" }) {
                            Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                        }
                    }
                }
                .padding(12)
                .background(Color.vizCard)
                .cornerRadius(12)
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))
                .padding(.horizontal, 20)
                .padding(.top, 12)

                List {
                    if searching {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Searching USDA Branded Foods…").font(.caption).foregroundColor(.secondary)
                        }
                    }
                    if let error {
                        Text(error).font(.caption).foregroundColor(.orange)
                    }
                    if !searching && error == nil && results.isEmpty
                        && query.trimmingCharacters(in: .whitespaces).count >= 2 {
                        Text("No branded products found. Try the brand name plus the product type, or scan the label instead.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    ForEach(results) { row in
                        Button(action: { onPick(row); dismiss() }) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.displayBrand)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(.vizText)
                                Text(row.description.capitalized)
                                    .font(.system(size: 14))
                                    .foregroundColor(.vizText)
                                Text(detailLine(row))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
            .background(Color.vizBackground.ignoresSafeArea())
            .navigationTitle("Branded Products")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundColor(.vizGreen)
                }
            }
            .task(id: query) { await search() }
        }
    }

    private func detailLine(_ row: BrandedFood) -> String {
        var parts = ["\(row.nutrition.calories.tenthText) kcal/100 g"]
        if let serving = row.servingText { parts.append("serving \(serving)") }
        return parts.joined(separator: " · ")
    }

    /// Debounced by `.task(id:)`: each keystroke cancels the previous search.
    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard q.count >= 2 else { results = []; return }
        try? await Task.sleep(nanoseconds: 350_000_000)
        if Task.isCancelled { return }
        searching = true
        error = nil
        defer { searching = false }
        do {
            let rows = try await service.search(query: q, pageSize: 15)
            if Task.isCancelled { return }
            results = requiresServing ? rows.filter { $0.serving != nil } : rows
        } catch {
            if Task.isCancelled { return }
            print("[BrandedSearch] search failed: \(ErrorText.log(error))")
            self.error = ErrorText.friendly(error, service: "The food database",
                                            fallback: "Search didn't work. Please try again.")
        }
    }
}
