import SwiftUI
import Charts

struct MacroRingView: View {
    let macros: MealMacros
    var diameter: CGFloat = 180

    private var totalCalMacros: Double {
        let proteinCals = macros.protein * 4
        let carbCals = macros.carbohydrates * 4
        let fatCals = macros.fat * 9
        return max(proteinCals + carbCals + fatCals, 1)
    }

    private var segments: [(label: String, value: Double, color: Color)] {
        [
            ("Protein", macros.protein * 4 / totalCalMacros, .vizGreen),
            ("Carbs", macros.carbohydrates * 4 / totalCalMacros, .vizAmber),
            ("Fat", macros.fat * 9 / totalCalMacros, Color(red: 0.3, green: 0.7, blue: 1.0))
        ]
    }

    var body: some View {
        ZStack {
            ForEach(Array(segments.enumerated()), id: \.offset) { i, seg in
                let startAngle = startAngle(for: i)
                let endAngle = startAngle + Angle(degrees: seg.value * 340)
                ArcShape(startAngle: startAngle, endAngle: endAngle, lineWidth: 16)
                    .stroke(seg.color, lineWidth: 16)
                    .frame(width: diameter - 20, height: diameter - 20)
            }

            VStack(spacing: 4) {
                Text(macros.calories.wholeKcalText)
                    .font(.system(size: 34, weight: .bold, design: .monospaced))
                    .foregroundColor(.vizText)
                Text("kcal")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
        .frame(width: diameter, height: diameter)
    }

    private func startAngle(for index: Int) -> Angle {
        var angle = Angle(degrees: -100)
        for i in 0..<index {
            angle += Angle(degrees: segments[i].value * 340)
        }
        return angle
    }
}

struct ArcShape: Shape {
    var startAngle: Angle
    var endAngle: Angle
    var lineWidth: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2 - lineWidth / 2
        path.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
        return path
    }
}

struct MacroLegendRow: View {
    let color: Color
    let label: String
    let grams: Double
    let calories: Double
    /// Always stack grams over kcal. Home sets this so its three rows match
    /// even when a short label like "Fat" would fit on one line.
    var stacked = false

    /// One line when the row is wide enough (meal detail); next to the ring
    /// on Home the column is narrow, so grams and kcal stack instead of
    /// breaking "Protein" or "kcal" across lines.
    var body: some View {
        if stacked {
            stackedRow
        } else {
            ViewThatFits(in: .horizontal) {
                HStack {
                    swatch
                    labelText
                    Spacer()
                    gramsText
                    Text("·")
                        .foregroundColor(.secondary)
                    kcalText
                }
                stackedRow
            }
        }
    }

    private var stackedRow: some View {
        HStack(spacing: 6) {
            swatch
            labelText
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                gramsText
                kcalText
            }
        }
    }

    private var swatch: some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(color)
            .frame(width: 12, height: 12)
    }

    private var labelText: some View {
        Text(label)
            .font(.system(size: 14))
            .foregroundColor(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var gramsText: some View {
        Text("\(grams.tenthText)g")
            .font(.system(size: 14, weight: .semibold, design: .monospaced))
            .foregroundColor(.vizText)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }

    private var kcalText: some View {
        Text("\(calories.wholeKcalText) kcal")
            .font(.system(size: 12, design: .monospaced))
            .foregroundColor(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

struct MacroBarView: View {
    let macros: MealMacros

    private var total: Double {
        max(macros.protein + macros.carbohydrates + macros.fat, 1)
    }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.vizGreen)
                    .frame(width: CGFloat(macros.protein / total) * geo.size.width)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.vizAmber)
                    .frame(width: CGFloat(macros.carbohydrates / total) * geo.size.width)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(red: 0.3, green: 0.7, blue: 1.0))
                    .frame(width: CGFloat(macros.fat / total) * geo.size.width)
            }
        }
        .frame(height: 8)
        .cornerRadius(4)
    }
}
