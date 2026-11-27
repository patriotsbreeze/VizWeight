import Foundation

/// One USDA FoodData Central **Branded Foods** row — a specific packaged
/// product with its manufacturer-submitted label data plus brand and GTIN/UPC.
/// This is the app's "Brand Database": same API and key as the generic USDA
/// tier, one `dataType=Branded` filter away.
///
/// A GS1 "Verified by GS1" lookup could sit behind a USDA miss to resolve the
/// brand owner and product name from a GTIN, but it needs a licensed GS1 API
/// account and carries no nutrition data, so it is not wired up.
struct BrandedFood: Equatable, Identifiable {
    var id: Int { fdcId }
    let fdcId: Int
    let description: String
    let brandOwner: String?
    let brandName: String?
    let gtinUpc: String?
    let servingSize: Double?
    let servingSizeUnit: String?
    let householdServingFullText: String?
    /// Per-100 g profile with `source == .brandDB`.
    let nutrition: NutritionPer100g

    /// "CHOBANI" → "Chobani"; falls back to the owner, then a placeholder.
    var displayBrand: String {
        Self.displayBrand(brandName: brandName, brandOwner: brandOwner) ?? "Unknown brand"
    }

    /// Brand label for a row's fields, nil when FDC has neither.
    static func displayBrand(brandName: String?, brandOwner: String?) -> String? {
        let name = (brandName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let owner = (brandOwner ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return titleCased(name) }
        if !owner.isEmpty { return titleCased(owner) }
        return nil
    }

    /// "1 container (170 g)" — the label's serving line, when FDC has it.
    var servingText: String? {
        var metric: String? = nil
        if let size = servingSize, size > 0 {
            let unit = (servingSizeUnit ?? "g").lowercased()
            metric = "\(Self.compact(size)) \(unit)"
        }
        let household = (householdServingFullText ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch (household.isEmpty, metric) {
        case (false, let m?): return "\(household) (\(m))"
        case (false, nil):    return household
        case (true, let m?):  return m
        case (true, nil):     return nil
        }
    }

    /// FDC brand fields are usually ALL CAPS; only those get re-cased, so a
    /// mixed-case name the manufacturer chose ("Chobani, LLC") is left alone.
    static func titleCased(_ s: String) -> String {
        s == s.uppercased() ? s.capitalized : s
    }

    private static func compact(_ value: Double) -> String {
        value.rounded() == value ? String(Int(value)) : String(format: "%.1f", value)
    }
}

final class BrandedFoodService {
    private let nutritionService: NutritionService

    init(nutritionService: NutritionService) {
        self.nutritionService = nutritionService
    }

    /// Free-text product search over the Branded data type only.
    func search(query: String, pageSize: Int = 10) async throws -> [BrandedFood] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let rows = try await nutritionService.searchUSDA(query: trimmed, dataTypes: [.branded], pageSize: pageSize)
        return rows.map { brandedFood(from: $0, queryName: trimmed) }
    }

    /// GTIN/UPC lookup. FDC's search indexes `gtinUpc` as full text, so the
    /// returned row's own GTIN is verified against the scanned digits (leading
    /// zeros ignored) rather than trusting rank. FDC stores 12-, 13- and
    /// 14-digit forms depending on the submitter, and Vision reports a UPC-A as
    /// a 13-digit EAN with a leading 0 — hence the padded query variants.
    func lookup(gtin raw: String) async throws -> BrandedFood? {
        let digits = Self.normalizeGTIN(raw)
        guard digits.count >= 8 else { return nil }
        for variant in Self.gtinQueryVariants(digits) {
            let rows = try await nutritionService.searchUSDA(query: variant, dataTypes: [.branded], pageSize: 5)
            if let hit = rows.first(where: { Self.gtinMatches($0.gtinUpc, digits) }) {
                return brandedFood(from: hit, queryName: hit.description.capitalized)
            }
        }
        return nil
    }

    /// Wraps a Branded search row. FDC's search payload already reports
    /// Branded `foodNutrients` per 100 g/ml in the flat shape, so the generic
    /// extractor applies unchanged.
    func brandedFood(from row: USDAFood, queryName: String) -> BrandedFood {
        let nutrition = nutritionService.extractNutrition(from: row, name: queryName)
        return Self.makeBrandedFood(row: row, nutrition: nutrition)
    }

    /// Pure assembly step (unit-tested): tags the profile as Brand Database and
    /// carries the brand into `sourceDetail` for the Source caption.
    static func makeBrandedFood(row: USDAFood, nutrition base: NutritionPer100g) -> BrandedFood {
        var n = base
        n.source = .brandDB
        n.matchedDescription = row.description
        n.sourceDetail = BrandedFood.displayBrand(brandName: row.brandName, brandOwner: row.brandOwner)
        return BrandedFood(
            fdcId: row.fdcId,
            description: row.description,
            brandOwner: row.brandOwner,
            brandName: row.brandName,
            gtinUpc: row.gtinUpc,
            servingSize: row.servingSize,
            servingSizeUnit: row.servingSizeUnit,
            householdServingFullText: row.householdServingFullText,
            nutrition: n
        )
    }

    // MARK: - GTIN helpers (pure)

    static func normalizeGTIN(_ raw: String) -> String {
        raw.filter(\.isNumber)
    }

    /// Up to three query spellings: as scanned, 12-digit UPC-A, 14-digit GTIN-14.
    static func gtinQueryVariants(_ digits: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) { if !s.isEmpty, !out.contains(s) { out.append(s) } }
        add(digits)
        let stripped = String(digits.drop(while: { $0 == "0" }))
        guard !stripped.isEmpty else { return out }
        if stripped.count <= 12 { add(String(repeating: "0", count: 12 - stripped.count) + stripped) }
        if stripped.count <= 14 { add(String(repeating: "0", count: 14 - stripped.count) + stripped) }
        return Array(out.prefix(3))
    }

    /// Leading-zero-insensitive equality of two GTIN strings.
    static func gtinMatches(_ stored: String?, _ scanned: String) -> Bool {
        guard let stored else { return false }
        let a = normalizeGTIN(stored).drop(while: { $0 == "0" })
        let b = normalizeGTIN(scanned).drop(while: { $0 == "0" })
        return !a.isEmpty && a == b
    }

    // MARK: - Brand tokens (pure)

    /// Words in brand owner/name that never identify a brand on their own.
    static let corporateStopwords: Set<String> = [
        "inc", "llc", "co", "company", "companies", "corp", "corporation", "ltd", "limited",
        "foods", "food", "brands", "brand", "the", "of", "and", "international", "usa",
        "group", "products", "product", "distributing", "distributors", "distribution",
        "sales", "marketing", "holdings", "enterprises", "industries", "manufacturing",
        "north", "america", "american", "national"
    ]

    /// Tokens from brandOwner + brandName worth matching a free-text query
    /// against (lowercased, ≥ 3 letters, corporate boilerplate removed).
    static func brandTokens(_ food: USDAFood) -> Set<String> {
        let raw = [food.brandOwner, food.brandName].compactMap { $0 }.joined(separator: " ")
        let tokens = raw.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }
        return Set(tokens).subtracting(corporateStopwords)
    }
}
