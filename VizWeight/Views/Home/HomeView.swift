import SwiftUI
import SwiftData

struct HomeView: View {
    @Query(sort: \MealEntry.timestamp, order: .reverse) private var allMeals: [MealEntry]
    @StateObject private var historyVM = HistoryViewModel()
    /// Quality for the consumed flow. The sheet is ITEM-driven off this
    /// optional — an `isPresented` sheet could build with a stale quality on
    /// its first presentation, showing the wrong capture flow (no 45° step).
    @State private var activeConsumedQuality: ScanQuality? = nil
    @State private var showAbout = false
    #if DEBUG
    /// Screenshot fixture only: the flow opens once, at launch.
    @State private var screenshotFlowOpened = false
    #endif

    /// The only modes offered: before/after top + 45° with a scale, and the
    /// same capture without one. The other `ScanQuality` cases (and the
    /// single-meal flow) still exist in code for the validation pipeline but
    /// are no longer reachable from the UI.
    private let offeredModes: [ScanQuality] = [.topOblique, .photoOnly]

    var body: some View {
        NavigationStack {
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
            .toolbar {
                // The consent screen points here ("the i button on the
                // Today screen") for turning Gemini sharing off.
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { showAbout = true }) {
                        Image(systemName: "info.circle")
                    }
                    .accessibilityLabel("About VizWeight")
                }
            }
            .sheet(item: $activeConsumedQuality) { quality in
                ConsumedFlowView(quality: quality)
                    .preferredColorScheme(.light)
            }
            .sheet(isPresented: $showAbout) {
                AboutView()
                    .preferredColorScheme(.light)
            }
            #if DEBUG
            .onAppear {
                // Screenshot fixture: open the consumed flow on its screen.
                guard !screenshotFlowOpened, let quality = ScreenshotFixture.active?.flowQuality else { return }
                screenshotFlowOpened = true
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { activeConsumedQuality = quality }
            }
            #endif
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
                        calories: todayMacros.protein * 4,
                        stacked: true
                    )
                    Divider()
                    MacroLegendRow(
                        color: .vizAmber,
                        label: "Carbs",
                        grams: todayMacros.carbohydrates,
                        calories: todayMacros.carbohydrates * 4,
                        stacked: true
                    )
                    Divider()
                    MacroLegendRow(
                        color: Color(red: 0.3, green: 0.7, blue: 1.0),
                        label: "Fat",
                        grams: todayMacros.fat,
                        calories: todayMacros.fat * 9,
                        stacked: true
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

/// Opened from the Today screen's info button. Holds the privacy policy link
/// App Review needs inside the app (guideline 5.1.1(i)) and the switch that
/// withdraws consent to send photos and food names to Gemini (5.1.1(ii)),
/// plus the device requirement, the estimates note and the data credits.
struct AboutView: View {
    /// Same key as the consent screen: turning this off makes
    /// `ConsumedFlowView` show `AIConsentView` again before the next scan.
    /// The switch only turns sharing off. Turning it on happens only on
    /// `AIConsentView`, so nobody agrees without reading what is sent.
    @AppStorage(AIConsentView.storageKey) private var aiConsent = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if aiConsent {
                        Toggle("Share photos and food names with Google Gemini", isOn: $aiConsent)
                    } else {
                        Text("Off. VizWeight will ask before your next scan.")
                            .foregroundColor(.secondary)
                    }
                } header: {
                    sectionHeader("Food photos and Google's AI")
                } footer: {
                    Text(aiConsent
                         ? "VizWeight needs this to name the foods on your plate. Turn it off and the app will ask again before your next scan."
                         : "VizWeight needs this to name the foods on your plate.")
                }

                Section {
                    Text("iPhone 12 Pro or any later iPhone Pro or Pro Max, and iPad Pro from 2020 or later. These have the LiDAR Scanner that measures food in 3D.")
                } header: {
                    sectionHeader("Works on")
                }

                Section {
                    Text("VizWeight's numbers are estimates and can be off, more so without a kitchen scale. It isn't a medical device and doesn't give medical or diet advice. Talk to a doctor or registered dietitian before you change how you eat.")
                } header: {
                    sectionHeader("Estimates only")
                }

                Section {
                    webLink("Privacy policy", AppLinks.privacy)
                    webLink("Help and contact", AppLinks.support)
                    webLink("Website", AppLinks.site)
                } header: {
                    sectionHeader("Help and privacy")
                }

                // Only what the app really uses: the live USDA and Aqua-Calc
                // (RapidAPI) lookups and the bundled CoFIDNutrition, SRRefuse
                // and FAODensityDatabase files. FoodDensityDatabase.json is
                // our own curated list.
                Section {
                    credit("U.S. Department of Agriculture, Agricultural Research Service. FoodData Central (fdc.nal.usda.gov).")
                    credit("USDA SR Legacy (SR28) refuse data, for peels, pits and bones.")
                    credit("McCance and Widdowson's Composition of Foods Integrated Dataset 2021 (UK). Contains public sector information licensed under the Open Government Licence v3.0.")
                    credit("FAO/INFOODS Density Database, version 2.0.")
                    credit("Aqua-Calc food density data (aqua-calc.com), through RapidAPI.")
                } header: {
                    sectionHeader("Food data")
                } footer: {
                    Text(versionText)
                }
            }
            .navigationTitle("About VizWeight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(.vizGreen)
    }

    /// Keeps headers in sentence case (grouped lists uppercase them).
    private func sectionHeader(_ title: String) -> some View {
        Text(title).textCase(nil)
    }

    private func credit(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundColor(.vizText)
    }

    private func webLink(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            HStack {
                Text(title)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }

    private var versionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "Version \(version) (\(build))"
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
                Text(meal.totalCalories.wholeKcalText)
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
