import SwiftUI
import SwiftData

struct HomeView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var allMeals: [MealEntry]
    @StateObject private var historyVM = HistoryViewModel()
    /// Quality for the consumed flow. The sheet is ITEM-driven off this
    /// optional — an `isPresented` sheet could build with a stale quality on
    /// its first presentation, showing the wrong capture flow (no 45° step).
    @State private var activeConsumedQuality: ScanQuality? = nil

    /// The only modes offered: before/after top + 45° with a scale, and the
    /// same capture without one. The other `ScanQuality` cases (and the
    /// single-meal flow) still exist in code for the validation pipeline but
    /// are no longer reachable from the UI.
    private let offeredModes: [ScanQuality] = [.topOblique, .photoOnly]

    var body: some View {
        NavigationView {
            ZStack {
                Color.vizBackground.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 24) {
                        todayHeader
                        modeButtons
                        macroSummarySection
                        recentMealsSection
                    }
                    .padding(20)
                }
            }
            .navigationTitle("VizWeight")
            .navigationBarTitleDisplayMode(.large)
            .toolbarColorScheme(.light, for: .navigationBar)
            .sheet(item: $activeConsumedQuality) { quality in
                ConsumedFlowView(quality: quality)
                    .preferredColorScheme(.light)
            }
        }
    }

    /// The two mode buttons, straight on the page — with only two options a
    /// dropdown was just an extra tap. A device without LiDAR can't scan, so
    /// it gets an explanation instead.
    @ViewBuilder
    private var modeButtons: some View {
        if DeviceSupport.canScan {
            VStack(spacing: 12) {
                ForEach(offeredModes, id: \.self) { quality in
                    modeButton(
                        icon: quality.modeIcon,
                        title: quality.displayName,
                        subtitle: quality.consumedSubtitle,
                        action: { activeConsumedQuality = quality }
                    )
                }
            }
        } else {
            noLiDARCard
        }
    }

    private var noLiDARCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: NoLiDARView.icon)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.vizGreen)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 6) {
                Text(NoLiDARView.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.vizText)
                Text(NoLiDARView.message)
                    .font(.subheadline)
                    .foregroundColor(.vizText)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private func modeButton(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16, weight: .semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .foregroundColor(.vizGreen)
            .padding(16)
            .background(Color.vizCard)
            .cornerRadius(20)
            .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizGreen.opacity(0.35), lineWidth: 1))
        }
    }

    private var todayMacros: MealMacros {
        historyVM.todayTotals(from: allMeals)
    }

    private var todayHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(dateString)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text("Today's Intake")
                    .font(.title2.bold())
                    .foregroundColor(.vizText)
            }
            Spacer()
        }
    }

    private var dateString: String {
        let formatter = DateFormatter()
        formatter.dateStyle = .full
        return formatter.string(from: Date())
    }

    private var macroSummarySection: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                MacroRingView(macros: todayMacros, diameter: 140)

                VStack(alignment: .leading, spacing: 10) {
                    MacroLegendRow(
                        color: .vizGreen,
                        label: "Protein",
                        grams: todayMacros.protein,
                        calories: todayMacros.protein * 4
                    )
                    Divider()
                    MacroLegendRow(
                        color: .vizAmber,
                        label: "Carbs",
                        grams: todayMacros.carbohydrates,
                        calories: todayMacros.carbohydrates * 4
                    )
                    Divider()
                    MacroLegendRow(
                        color: Color(red: 0.3, green: 0.7, blue: 1.0),
                        label: "Fat",
                        grams: todayMacros.fat,
                        calories: todayMacros.fat * 9
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            MacroBarView(macros: todayMacros)
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var recentMealsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Recent Meals", systemImage: "clock.fill")
                    .font(.headline)
                    .foregroundColor(.vizText)
                Spacer()
                Text("\(todayMeals.count) today")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if todayMeals.isEmpty {
                EmptyMealsPlaceholder()
            } else {
                ForEach(todayMeals.prefix(5)) { meal in
                    MealRowView(meal: meal)
                }
            }
        }
        .padding(20)
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
    }

    private var todayMeals: [MealEntry] {
        allMeals.filter { Calendar.current.isDateInToday($0.timestamp) }
    }
}

struct EmptyMealsPlaceholder: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "fork.knife.circle")
                .font(.system(size: 36))
                .foregroundColor(.secondary.opacity(0.5))
            Text("No meals logged yet today")
                .font(.subheadline)
                .foregroundColor(.secondary)
            Text("Start a Before/After scan to log your first meal")
                .font(.caption)
                .foregroundColor(.secondary.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }
}

struct MealRowView: View {
    let meal: MealEntry

    var body: some View {
        HStack(spacing: 12) {
            if let data = meal.photoData, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 50, height: 50)
                    .cornerRadius(10)
                    .clipped()
            } else {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.vizBackground)
                    .frame(width: 50, height: 50)
                    .overlay(
                        Image(systemName: "fork.knife")
                            .foregroundColor(.secondary)
                    )
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(meal.components.first?.name.capitalized ?? "Meal")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.vizText)
                    .lineLimit(1)
                if meal.components.count > 1 {
                    Text("+\(meal.components.count - 1) more items")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Text(meal.timestamp.formatted(.dateTime.hour().minute()))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(meal.totalCalories.tenthText)
                    .font(.system(size: 17, weight: .bold, design: .monospaced))
                    .foregroundColor(.vizAmber)
                Text("kcal")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(Color.vizBackground)
        .cornerRadius(12)
    }
}
