import SwiftUI

/// Default endpoints for a portion slider. Pure so the tests can pin them.
enum PortionRange {
    /// 0 … a round number at least twice the estimate and never under 100 g,
    /// so a 40 g garnish and a 600 g bowl both land mid-track with room to
    /// move either way.
    static func defaultRange(forEstimate grams: Double) -> ClosedRange<Double> {
        0...defaultUpperBound(forEstimate: grams)
    }

    static func defaultUpperBound(forEstimate grams: Double) -> Double {
        let estimate = grams.isFinite ? max(grams, 0) : 0
        return niceCeiling(max(estimate * 2, 100))
    }

    /// Rounds up to the next 50 g under 500 g, 100 g under 2 kg, 500 g above.
    static func niceCeiling(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 100 }
        let step: Double = value <= 500 ? 50 : (value <= 2000 ? 100 : 500)
        return (value / step).rounded(.up) * step
    }
}

/// Per-food portion control on the consumed results screen: a slider that
/// starts on the app's mass estimate, an editable grams value, and editable
/// endpoints. Typing a value past an endpoint widens the track; narrowing the
/// track past the value pulls the value in. Every change flows straight back
/// through `grams`, so macros and plate totals follow the thumb live.
struct PortionSlider: View {
    /// What the pipeline estimated — named under the track and restored by Reset.
    let estimateGrams: Double
    @Binding var grams: Double
    /// Metric serving size when the nutrition source knows one (a Brand
    /// Database row): shows "≈ 1.4 servings" and a one-tap "1 serving".
    var servingGrams: Double? = nil
    var servingText: String? = nil

    @State private var lower: Double
    @State private var upper: Double
    @State private var gramsText = ""
    @State private var lowerText = ""
    @State private var upperText = ""
    @FocusState private var focused: Field?

    private enum Field: Hashable { case grams, lower, upper }

    init(estimateGrams: Double, grams: Binding<Double>, servingGrams: Double? = nil, servingText: String? = nil) {
        self.estimateGrams = estimateGrams
        self._grams = grams
        self.servingGrams = servingGrams
        self.servingText = servingText
        // @State initial values only apply the first time this row exists;
        // later re-renders keep whatever endpoints the user has set.
        let range = PortionRange.defaultRange(forEstimate: max(estimateGrams, grams.wrappedValue))
        _lower = State(initialValue: range.lowerBound)
        _upper = State(initialValue: range.upperBound)
    }

    private var isAdjusted: Bool { abs(grams - estimateGrams) >= 0.5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Label("Portion eaten", systemImage: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.vizText)
                Spacer()
                if focused != nil {
                    Button("Done") { focused = nil }
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.vizGreen)
                }
                HStack(spacing: 3) {
                    TextField("g", text: $gramsText)
                        .keyboardType(.decimalPad)
                        .focused($focused, equals: .grams)
                        .multilineTextAlignment(.trailing)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundColor(.vizText)
                        .frame(width: 64)
                        .onSubmit(commitGrams)
                    Text("g")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.vizCard)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(isAdjusted ? Color.vizGreen.opacity(0.7) : Color.vizBorder, lineWidth: 1))
            }

            Slider(value: sliderValue, in: lower...upper, step: 1)
                .tint(.vizGreen)

            HStack(alignment: .center) {
                endpointField($lowerText, placeholder: "min", field: .lower, commit: commitLower)
                Spacer(minLength: 4)
                estimateCaption
                Spacer(minLength: 4)
                endpointField($upperText, placeholder: "max", field: .upper, commit: commitUpper)
            }

            if let servingGrams, servingGrams > 0 {
                servingRow(servingGrams)
            }
        }
        .onAppear(perform: syncTexts)
        .onChange(of: grams) { _, newValue in
            // Reset, "1 serving", or a value typed past the track: keep the
            // track around the value instead of letting the thumb pin.
            if newValue > upper {
                upper = PortionRange.niceCeiling(newValue)
                upperText = Self.text(upper)
            }
            if newValue < lower {
                lower = max(newValue.rounded(.down), 0)
                lowerText = Self.text(lower)
            }
            if focused != .grams { gramsText = Self.text(newValue) }
        }
        .onChange(of: focused) { old, _ in
            // The decimal pad has no Return key, so losing focus is the commit.
            switch old {
            case .grams?: commitGrams()
            case .lower?: commitLower()
            case .upper?: commitUpper()
            case nil: break
            }
        }
    }

    /// The thumb never leaves the track even if the value briefly does.
    private var sliderValue: Binding<Double> {
        Binding(
            get: { min(max(grams, lower), upper) },
            set: { grams = $0.rounded() })
    }

    private var estimateCaption: some View {
        HStack(spacing: 6) {
            Text(isAdjusted ? "App estimate \(Self.text(estimateGrams)) g" : "App estimate · drag to adjust")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            if isAdjusted {
                Button("Reset") { grams = estimateGrams }
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.vizGreen)
            }
        }
    }

    private func servingRow(_ serving: Double) -> some View {
        HStack(spacing: 8) {
            Text("≈ \(Self.servingsLabel(grams / serving))" + (servingText.map { " · \($0)" } ?? ""))
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("1 serving") { grams = serving }
                .font(.caption2.weight(.semibold))
                .foregroundColor(.vizGreen)
        }
    }

    private func endpointField(_ text: Binding<String>, placeholder: String, field: Field,
                               commit: @escaping () -> Void) -> some View {
        HStack(spacing: 2) {
            TextField(placeholder, text: text)
                .keyboardType(.decimalPad)
                .focused($focused, equals: field)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(.secondary)
                .multilineTextAlignment(field == .lower ? .leading : .trailing)
                .frame(width: 44)
                .onSubmit(commit)
            Text("g")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
    }

    // MARK: Commits

    private func syncTexts() {
        gramsText = Self.text(grams)
        lowerText = Self.text(lower)
        upperText = Self.text(upper)
    }

    private func commitGrams() {
        guard let value = Self.parse(gramsText) else { gramsText = Self.text(grams); return }
        let clamped = max(value, 0)
        if clamped > upper {
            upper = PortionRange.niceCeiling(clamped)
            upperText = Self.text(upper)
        }
        if clamped < lower {
            lower = clamped.rounded(.down)
            lowerText = Self.text(lower)
        }
        grams = clamped
        gramsText = Self.text(clamped)
    }

    private func commitLower() {
        guard let value = Self.parse(lowerText) else { lowerText = Self.text(lower); return }
        lower = max(value, 0)
        if upper <= lower {
            upper = lower + 10
            upperText = Self.text(upper)
        }
        if grams < lower { grams = lower }
        lowerText = Self.text(lower)
    }

    private func commitUpper() {
        guard let value = Self.parse(upperText) else { upperText = Self.text(upper); return }
        upper = max(value, 1)
        if lower >= upper {
            lower = max(upper - 10, 0)
            lowerText = Self.text(lower)
        }
        if grams > upper { grams = upper }
        upperText = Self.text(upper)
    }

    // MARK: Formatting (static so the tests can pin them)

    /// Accepts "187", "187.5" and the European "187,5"; nil for anything else.
    static func parse(_ s: String) -> Double? {
        let cleaned = s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let v = Double(cleaned), v.isFinite else { return nil }
        return v
    }

    static func text(_ v: Double) -> String { String(format: "%.0f", v) }

    /// "1.0 serving", "1.4 servings", "12 servings".
    static func servingsLabel(_ n: Double) -> String {
        let s = n < 10 ? String(format: "%.1f", n) : String(format: "%.0f", n)
        return s == "1.0" || s == "1" ? "\(s) serving" : "\(s) servings"
    }
}
