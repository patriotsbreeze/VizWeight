import SwiftUI
import SwiftData

struct HomeView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var allMeals: [MealEntry]
    @StateObject private var historyVM = HistoryViewModel()
    @StateObject private var resultsVM = ResultsViewModel()
    @State private var showWeightInput = false
    @State private var showResults = false
    @State private var showFoodConfirm = false
    @State private var capturedFrame: CapturedFrame? = nil
    /// Quality for the single-meal scanner and the consumed flow respectively.
    /// The scanner/consumed sheets are ITEM-driven off the optionals below —
    /// an `isPresented` sheet could build with a stale quality on its first
    /// presentation, showing the wrong capture flow (no 45° step).
    @State private var mealQuality: ScanQuality = .quick
    @State private var activeScanQuality: ScanQuality? = nil
    @State private var activeConsumedQuality: ScanQuality? = nil
    /// Expand/collapse state for the two mode dropdowns.
    @State private var scanSectionExpanded = true
    @State private var consumedSectionExpanded = false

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
            .navigationTitle("VizNutrition")
            .navigationBarTitleDisplayMode(.large)
            .toolbarColorScheme(.light, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: { mealQuality = .quick; activeScanQuality = .quick }) {
                        Image(systemName: "camera.viewfinder")
                            .foregroundColor(.vizGreen)
                    }
                }
            }
            .sheet(item: $activeScanQuality) { quality in
                ScanView(quality: quality, onFrameCaptured: { frame in
                    capturedFrame = frame
                    activeScanQuality = nil
                    resultsVM.reset()
                    // Both flows: identify → confirm → volumes → weight. The
                    // confirm step is never skipped — a misidentified food is
                    // the largest single error source, and quick mode used to
                    // send Gemini's guess straight to results.
                    resultsVM.usesTopSide = quality.usesTopSide
                    resultsVM.identify(frame: frame)
                })
                .preferredColorScheme(.dark)
            }
            .onChange(of: resultsVM.state) { _, state in
                switch state {
                case .confirmingFoods:
                    // Surface the confirm sheet once foods are identified.
                    showFoodConfirm = true
                case .awaitingWeight:
                    // Photo-only flow: volumes are in; compute mass from the
                    // density priors instead of surfacing the weight sheet.
                    if !mealQuality.requiresWeight {
                        resultsVM.calculateWithoutWeight()
                    }
                case .complete:
                    showWeightInput = false   // no-op in the photo-only path
                    showResults = true
                default:
                    break
                }
            }
            .sheet(isPresented: $showFoodConfirm) {
                FoodConfirmView(foods: resultsVM.foods, onConfirm: { corrected in
                    showFoodConfirm = false
                    resultsVM.confirmFoods(corrected)
                    showWeightInput = mealQuality.requiresWeight
                })
                .preferredColorScheme(.dark)
            }
            .sheet(isPresented: $showWeightInput) {
                WeightInputView(resultsVM: resultsVM)
                    .preferredColorScheme(.light)
            }
            .sheet(isPresented: $showResults) {
                ResultsView(viewModel: resultsVM, capturedFrame: capturedFrame)
                    .preferredColorScheme(.light)
            }
            .sheet(item: $activeConsumedQuality) { quality in
                ConsumedFlowView(quality: quality)
                    .preferredColorScheme(.light)
            }
        }
    }

    private var modeButtons: some View {
        VStack(spacing: 12) {
            modeSection(
                title: "Scan a Meal",
                caption: "One plate, as served",
                icon: "camera.viewfinder",
                isExpanded: $scanSectionExpanded,
                subtitle: { $0.mealSubtitle },
                select: { mealQuality = $0; activeScanQuality = $0 }
            )
            modeSection(
                title: "Track Consumed (Before/After)",
                caption: "Scan before and after eating",
                icon: "flame.fill",
                isExpanded: $consumedSectionExpanded,
                subtitle: { $0.consumedSubtitle },
                select: { activeConsumedQuality = $0 }
            )
        }
    }

    /// Expandable dropdown card holding one mode row per `ScanQuality`.
    private func modeSection(
        title: String,
        caption: String,
        icon: String,
        isExpanded: Binding<Bool>,
        subtitle: @escaping (ScanQuality) -> String,
        select: @escaping (ScanQuality) -> Void
    ) -> some View {
        VStack(spacing: 0) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.wrappedValue.toggle() }
            }) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(.vizGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(.vizText)
                        Text(caption)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.secondary)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 180 : 0))
                }
                .padding(16)
                .contentShape(Rectangle())
            }
            if isExpanded.wrappedValue {
                VStack(spacing: 10) {
                    ForEach(ScanQuality.allCases, id: \.self) { quality in
                        modeButton(
                            icon: quality.modeIcon,
                            title: quality.displayName,
                            subtitle: subtitle(quality),
                            action: { select(quality) }
                        )
                    }
                }
                .padding([.horizontal, .bottom], 12)
            }
        }
        .background(Color.vizCard)
        .cornerRadius(20)
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizGreen.opacity(0.35), lineWidth: 1))
    }

    private func modeButton(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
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
            .background(Color.vizBackground)
            .cornerRadius(16)
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.vizGreen.opacity(0.35), lineWidth: 1))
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
            Button(action: { mealQuality = .quick; activeScanQuality = .quick }) {
                HStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder")
                    Text("Scan Meal")
                        .font(.system(size: 15, weight: .semibold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color.vizGreen)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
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
            Text("Tap \"Scan Meal\" to analyze your first meal")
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
                Text("\(Int(meal.totalCalories))")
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
