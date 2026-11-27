import SwiftUI

/// The multiplier stops the portion slider snaps to, as fractions of the app's
/// estimate. Quarter steps up to 2× — where real portions actually vary —
/// then whole numbers. The default window is 0 … 2× with 1× (the estimate)
/// dead centre; the right end extends one stop at a time. Pure, for the tests.
enum PortionScale {
    static let stops: [Double] = [0, 0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3, 4, 5, 6, 8, 10]
    /// Index of 1× — the app's estimate.
    static let estimateIndex = 4
    /// Default right end: 2×, so the estimate sits in the middle of the track.
    static let defaultMaxIndex = 8
    /// The track never shrinks past 1¼×, so 1× stays on it.
    static let minMaxIndex = 5

    static func nearestIndex(toMultiplier m: Double) -> Int {
        guard m.isFinite else { return estimateIndex }
        return stops.indices.min(by: { abs(stops[$0] - m) < abs(stops[$1] - m) }) ?? estimateIndex
    }

    /// First stop at or above the multiplier; the last stop when none is.
    static func indexCovering(multiplier m: Double) -> Int {
        guard m.isFinite else { return estimateIndex }
        return stops.firstIndex(where: { $0 >= m }) ?? stops.count - 1
    }

    /// "0", "¼", "½", "¾", "1×", "1¼", "1½", "1¾", "2", "3" …
    static func label(for m: Double) -> String {
        if m == 1 { return "1×" }
        let whole = Int(m.rounded(.down))
        let frac = m - Double(whole)
        var glyph = ""
        if frac == 0.25 { glyph = "¼" } else if frac == 0.5 { glyph = "½" } else if frac == 0.75 { glyph = "¾" }
        if whole == 0 && !glyph.isEmpty { return glyph }
        return "\(whole)\(glyph)"
    }
}

/// Per-food portion control on the consumed results screen. The slider is a
/// multiplier scale centred on the app's estimate (0 … 2× by default, 1× in
/// the middle; the right end extends to 3×, 4× …), with the grams typeable
/// beside it and, when the food's label serving is known, the portion spelled
/// out in that serving's own unit ("2 cookies (34 g)") next to what one
/// serving is. Every change flows straight back through `grams`, so the row's
/// macros and the plate totals follow the thumb live.
struct PortionSlider: View {
    /// What the pipeline estimated — the 1× stop, and what Reset restores.
    let estimateGrams: Double
    @Binding var grams: Double
    var serving: ServingSize? = nil
    /// Why this row cannot be moved (a weighted plate whose scale total
    /// already fixes it); disables every control and replaces the caption.
    var lockedReason: String? = nil

    @State private var maxIndex: Int
    @State private var gramsText = ""
    @FocusState private var focused: Bool

    init(estimateGrams: Double, grams: Binding<Double>, serving: ServingSize? = nil, lockedReason: String? = nil) {
        self.estimateGrams = estimateGrams
        self._grams = grams
        self.serving = serving
        self.lockedReason = lockedReason
        // @State initial values only apply the first time this row exists;
        // later re-renders keep whatever window the user extended to.
        let start = PortionScale.indexCovering(multiplier: grams.wrappedValue / Self.base(for: estimateGrams))
        _maxIndex = State(initialValue: max(PortionScale.defaultMaxIndex, start))
    }

    /// 1× in grams. A zero estimate (nothing measured) falls back to 50 g so
    /// the scale still means something.
    private static func base(for estimate: Double) -> Double {
        estimate.isFinite && estimate > 0 ? estimate : 50
    }

    private var base: Double { Self.base(for: estimateGrams) }
    private var isAdjusted: Bool { abs(grams - estimateGrams) >= 0.5 }
    private var currentIndex: Int { min(PortionScale.nearestIndex(toMultiplier: grams / base), maxIndex) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                header
                Slider(value: sliderIndex, in: 0...Double(maxIndex), step: 1)
                    .tint(.vizGreen)
                tickLabels
            }
            .disabled(lockedReason != nil)
            HStack(alignment: .center) {
                rangeControl
                    .disabled(lockedReason != nil)
                Spacer(minLength: 8)
                if let lockedReason {
                    Label(lockedReason, systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                } else {
                    estimateCaption
                }
            }
            if let serving {
                servingBlock(serving)
                    .disabled(lockedReason != nil)
            }
        }
        .onAppear { gramsText = Self.text(grams) }
        .onChange(of: grams) { _, newValue in
            // Reset, "1 serving", or a typed value past the track: widen the
            // window so the thumb lands on a real stop instead of pinning.
            if newValue / base > PortionScale.stops[maxIndex] {
                maxIndex = PortionScale.indexCovering(multiplier: newValue / base)
            }
            if !focused { gramsText = Self.text(newValue) }
        }
        .onChange(of: focused) { _, isFocused in
            // The decimal pad has no Return key, so losing focus is the commit.
            if !isFocused { commitGrams() }
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Label("Portion eaten", systemImage: "slider.horizontal.3")
                .font(.caption.weight(.semibold))
                .foregroundColor(.vizText)
            Spacer()
            if focused {
                Button("Done") { focused = false }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.vizGreen)
            }
            HStack(spacing: 3) {
                TextField("g", text: $gramsText)
                    .keyboardType(.decimalPad)
                    .focused($focused)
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
    }

    /// Thumb position ↔ grams. Setting snaps to the stop's grams; 1× restores
    /// the exact estimate so the row reads as unadjusted again.
    private var sliderIndex: Binding<Double> {
        Binding(
            get: { Double(currentIndex) },
            set: { raw in
                let stop = PortionScale.stops[min(max(Int(raw.rounded()), 0), maxIndex)]
                grams = stop == 1 && estimateGrams > 0 ? estimateGrams : (base * stop).rounded()
            })
    }

    /// One label per stop: 0 ¼ ½ ¾ 1× 1¼ 1½ 1¾ 2 (3 4 …). Past eleven stops
    /// the quarter marks thin to dots so the row stays legible.
    private var tickLabels: some View {
        HStack(spacing: 0) {
            ForEach(0...maxIndex, id: \.self) { i in
                let stop = PortionScale.stops[i]
                let isEstimate = i == PortionScale.estimateIndex
                let isCurrent = i == currentIndex
                let showsLabel = maxIndex <= 10 || stop == stop.rounded()
                Text(showsLabel ? PortionScale.label(for: stop) : "·")
                    .font(.system(size: 9, weight: isEstimate ? .bold : (isCurrent ? .semibold : .regular)))
                    .foregroundColor(isEstimate ? .vizGreen : (isCurrent ? .vizText : .secondary))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 6)
    }

    /// "Track 0 – 2×  ⊖ ⊕": the right end steps through the stops (3×, 4× …).
    private var rangeControl: some View {
        HStack(spacing: 6) {
            Text("Track 0 – \(PortionScale.label(for: PortionScale.stops[maxIndex]).replacingOccurrences(of: "×", with: ""))×")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Button(action: retract) { Image(systemName: "minus.circle") }
                .disabled(maxIndex <= PortionScale.minMaxIndex)
            Button(action: extend) { Image(systemName: "plus.circle") }
                .disabled(maxIndex >= PortionScale.stops.count - 1)
        }
        .font(.system(size: 15))
        .foregroundColor(.vizGreen)
        .buttonStyle(.plain)
    }

    private var estimateCaption: some View {
        HStack(spacing: 6) {
            Text(isAdjusted ? "App estimate \(Self.text(estimateGrams)) g" : "1× = app estimate")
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

    /// "≈ 0.7 servings · 2 cookies (34 g)" over "1 serving = 3 cookies (51 g)".
    private func servingBlock(_ serving: ServingSize) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(serving.portionText(forGrams: grams))
                .font(.caption2.weight(.medium))
                .foregroundColor(.vizText)
                .lineLimit(2)
            HStack(spacing: 8) {
                Text(serving.oneServingText)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("1 serving") { grams = serving.grams }
                    .font(.caption2.weight(.semibold))
                    .foregroundColor(.vizGreen)
            }
        }
        .padding(.top, 2)
    }

    // MARK: Actions

    private func extend() {
        maxIndex = min(maxIndex + 1, PortionScale.stops.count - 1)
    }

    /// Narrowing the track past the value pulls the value in.
    private func retract() {
        maxIndex = max(maxIndex - 1, PortionScale.minMaxIndex)
        let ceiling = base * PortionScale.stops[maxIndex]
        if grams > ceiling { grams = ceiling.rounded() }
    }

    private func commitGrams() {
        guard let value = Self.parse(gramsText) else { gramsText = Self.text(grams); return }
        grams = max(value, 0)          // onChange(of: grams) widens the track if needed
        gramsText = Self.text(grams)
    }

    // MARK: Formatting (static so the tests can pin them)

    /// Accepts "187", "187.5" and the European "187,5"; nil for anything else.
    static func parse(_ s: String) -> Double? {
        let cleaned = s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        guard let v = Double(cleaned), v.isFinite else { return nil }
        return v
    }

    static func text(_ v: Double) -> String { String(format: "%.0f", v) }
}
