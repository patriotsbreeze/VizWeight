import SwiftUI
import SwiftData

@main
struct VizWeightApp: App {
    let modelContainer: ModelContainer

    init() {
        #if DEBUG
        // Screenshot fixture (`-VWScreenshot`): demo meals, in memory only.
        if let fixture = ScreenshotFixture.active {
            modelContainer = fixture.start()
            return
        }
        #endif
        do {
            modelContainer = try ModelContainer(for: MealEntry.self, FoodComponent.self)
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .modelContainer(modelContainer)
                .preferredColorScheme(.light)
        }
    }
}

struct ContentView: View {
    #if DEBUG
    /// Screenshot fixture only: `-VWScreenshot history` opens on History.
    @State private var tab = ScreenshotFixture.active?.screen == .history ? 1 : 0
    #endif

    var body: some View {
        #if DEBUG
        TabView(selection: $tab) {
            todayTab.tag(0)
            historyTab.tag(1)
        }
        .tint(Color.vizGreen)
        #else
        TabView {
            todayTab
            historyTab
        }
        .tint(Color.vizGreen)
        #endif
    }

    private var todayTab: some View {
        HomeView()
            .tabItem {
                Label("Today", systemImage: "house.fill")
            }
    }

    private var historyTab: some View {
        HistoryView()
            .tabItem {
                Label("History", systemImage: "clock.fill")
            }
    }
}

#if DEBUG
// MARK: - Screenshot fixture (Debug builds only)

/// Puts the real screens on demo data for App Store and website screenshots,
/// in the simulator, with no camera, scale or network. Compiled into Debug
/// builds only; Release has none of it.
///
///     xcrun simctl launch --terminate-running-process booted \
///       com.patriotsbreeze.viznutrition3.scanner \
///       -VWScreenshot results -VWFixture /Users/me/meal.json
///
/// `-VWScreenshot` picks the screen (`Screen`). `-VWFixture` is optional. An
/// absolute path is read straight off the Mac (simulator apps can). A
/// relative path is read from the app's Documents folder, so a file can also
/// be copied in:
///
///     cp meal.json "$(xcrun simctl get_app_container booted \
///       com.patriotsbreeze.viznutrition3.scanner data)/Documents/"
///
/// Without `-VWFixture` the app shows `paperMealJSON`. Relative photo paths
/// inside a fixture resolve against the fixture file's own folder.
///
/// The file is one meal (the flow screens show it) plus optional saved
/// `history` meals. Every number on screen is derived from its grams and
/// per-100 g values through the app's own types; see
/// `ConsumedViewModel.loadScreenshotResults`.
///
/// While a fixture runs, meals live in an in-memory store (the simulator's
/// saved meals are never opened), the Gemini consent counts as given, and
/// every network request fails (`ScreenshotNetworkBlock`).
struct ScreenshotFixture {
    enum Screen: String, CaseIterable {
        /// Today tab, with the history meals dated today.
        case home
        /// History tab, on the newest history meal's day.
        case history
        /// Before-eating food check, best guess selected on every card.
        case confirm
        /// Before-eating weigh-in with `beforeGrams` typed in, no keyboard.
        case weigh
        /// Consumed results, at the top.
        case results
        /// Consumed results, scrolled to the "Per-food consumed" card.
        case perfood
    }

    enum Mode: String, Decodable {
        case photoWeight, photoOnly

        var quality: ScanQuality { self == .photoWeight ? .topOblique : .photoOnly }
    }

    /// One meal. A history meal with no `mode` takes the file's.
    struct Meal: Decodable {
        var mode: Mode?
        /// Whole plate on the scale before and after eating (photoWeight).
        var beforeGrams: Double?
        var afterGrams: Double?
        /// The before photo: the History thumbnail and what Save stores.
        var photo: String?
        var foods: [Food]
    }

    struct Food: Decodable {
        var name: String
        /// Other names offered on the food check, best first.
        var alternatives: [String]?
        var servedGrams: Double
        var leftoverGrams: Double?
        var volumeCM3: Double?
        /// A `NutritionSource` raw value or display name ("USDA", "cofid").
        /// Defaults to USDA.
        var source: String?
        var matchedDescription: String?
        /// Brand owner or web domain, for those sources.
        var sourceDetail: String?
        /// Picks the SR-28 refuse row when it has one (`RefuseAdjustment`).
        var fdcId: Int?
        var per100g: Per100g
    }

    struct Per100g: Decodable {
        var kcal: Double
        var protein: Double
        var carbs: Double
        var fat: Double
        var fiber: Double?
    }

    struct HistoryMeal: Decodable {
        var daysAgo: Int
        /// "HH:mm", 24-hour clock. Defaults to 12:00.
        var time: String?
        var meal: Meal

        private enum CodingKeys: String, CodingKey { case daysAgo, time }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            daysAgo = try container.decodeIfPresent(Int.self, forKey: .daysAgo) ?? 0
            time = try container.decodeIfPresent(String.self, forKey: .time)
            meal = try Meal(from: decoder)
        }
    }

    private struct File: Decodable {
        var meal: Meal
        var history: [HistoryMeal]

        private enum CodingKeys: String, CodingKey { case history }

        init(from decoder: Decoder) throws {
            meal = try Meal(from: decoder)
            history = try decoder.container(keyedBy: CodingKeys.self)
                .decodeIfPresent([HistoryMeal].self, forKey: .history) ?? []
        }
    }

    let screen: Screen
    let meal: Meal
    let history: [HistoryMeal]
    /// Where relative photo paths resolve.
    let folder: URL

    /// Nil unless the app was launched with `-VWScreenshot`.
    static let active: ScreenshotFixture? = load(arguments: ProcessInfo.processInfo.arguments)

    /// `ConsumedResultsView` scrolls here for `perfood`.
    static let perFoodCardID = "screenshot.perFoodCard"

    /// The mode the consumed flow opens in, or nil for the tab screens.
    var flowQuality: ScanQuality? {
        switch screen {
        case .home, .history: return nil
        case .confirm, .weigh, .results, .perfood: return (meal.mode ?? .photoWeight).quality
        }
    }

    /// The grams the before weigh-in shows as typed (`weigh` only).
    var weighText: String? {
        guard screen == .weigh, let grams = meal.beforeGrams else { return nil }
        return String(format: "%g", grams)
    }

    /// The day History opens on: the newest history meal's.
    var historyDay: Date? {
        history.map(\.daysAgo).min().map { Self.date(daysAgo: $0, time: nil) }
    }

    func image(at path: String?) -> UIImage? {
        guard let path else { return nil }
        let url = Self.resolve(path, in: folder)
        guard let image = UIImage(contentsOfFile: url.path) else {
            fatalError("[Screenshot] can't read the photo at \(url.path)")
        }
        return image
    }

    /// Blocks the network and returns an in-memory store holding the
    /// history meals, each saved the way the results screen saves one.
    @MainActor
    func start() -> ModelContainer {
        URLProtocol.registerClass(ScreenshotNetworkBlock.self)
        let container: ModelContainer
        do {
            container = try ModelContainer(for: MealEntry.self, FoodComponent.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        } catch {
            fatalError("[Screenshot] can't create the in-memory store: \(error)")
        }
        for entry in history {
            let vm = ConsumedViewModel()
            vm.loadScreenshotResults(entry.meal, defaultMode: meal.mode, photo: image(at: entry.meal.photo))
            container.mainContext.insert(vm.screenshotMealEntry(at: Self.date(daysAgo: entry.daysAgo, time: entry.time)))
        }
        try? container.mainContext.save()
        return container
    }

    private static func load(arguments: [String]) -> ScreenshotFixture? {
        guard let name = value(after: "-VWScreenshot", in: arguments) else { return nil }
        guard let screen = Screen(rawValue: name) else {
            fatalError("[Screenshot] unknown screen \"\(name)\". Use one of: \(Screen.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        let documents = URL.documentsDirectory
        let data: Data
        let folder: URL
        if let path = value(after: "-VWFixture", in: arguments) {
            let url = resolve(path, in: documents)
            do {
                data = try Data(contentsOf: url)
            } catch {
                fatalError("[Screenshot] can't read the fixture at \(url.path): \(error)")
            }
            folder = url.deletingLastPathComponent()
        } else {
            data = Data(paperMealJSON.utf8)
            folder = documents
        }
        let file: File
        do {
            file = try JSONDecoder().decode(File.self, from: data)
        } catch {
            fatalError("[Screenshot] the fixture JSON doesn't match the schema: \(error)")
        }
        let fixture = ScreenshotFixture(screen: screen, meal: file.meal, history: file.history, folder: folder)
        if fixture.flowQuality != nil, file.meal.foods.isEmpty {
            fatalError("[Screenshot] \(screen.rawValue) needs at least one food in \"foods\"")
        }
        if screen == .weigh, file.meal.mode == .photoOnly {
            fatalError("[Screenshot] weigh needs \"mode\": \"photoWeight\"; photo-only meals have no weigh-in")
        }
        return fixture
    }

    private static func value(after flag: String, in arguments: [String]) -> String? {
        guard let i = arguments.firstIndex(of: flag), i + 1 < arguments.count else { return nil }
        return arguments[i + 1]
    }

    private static func resolve(_ path: String, in folder: URL) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : folder.appendingPathComponent(path)
    }

    static func date(daysAgo: Int, time: String?) -> Date {
        let calendar = Calendar.current
        let day = calendar.date(byAdding: .day, value: -daysAgo, to: calendar.startOfDay(for: .now)) ?? .now
        let parts = (time ?? "12:00").split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else {
            fatalError("[Screenshot] time \"\(time ?? "")\" should look like 12:29")
        }
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day) ?? day
    }

    /// The default fixture: the paper's Photo + Weight test plate, a raw
    /// banana and a raw red apple, both eaten. Scale 359 g before, 149 g
    /// after; grams, volumes, matches and alternatives are what the app
    /// recorded for that meal.
    ///
    /// Per-100 g values are the matched USDA FoodData Central Foundation
    /// rows, read the way `NutritionService.extractNutrition` reads them:
    ///   - FDC 1105073 "Bananas, overripe, raw": 85 kcal (208), protein
    ///     0.73, fat 0.22, carbs 20.1, fiber 1.7 g.
    ///   - FDC 1750339 "Apples, red delicious, with skin, raw": 61.8 kcal
    ///     (957, Atwater general, the row the parser takes first), protein
    ///     0.188, fat 0.212, carbs 14.8, fiber 2.04 g.
    /// Neither row has an SR-28 refuse entry, so `RefuseAdjustment` uses its
    /// keyword table: banana 0.64 edible, apple 0.90. That gives banana 57.7
    /// and apple 57.8 kcal, and a plate of 115.5 kcal, protein 0.7, carbs
    /// 27.5, fat 0.3, fiber 3.1 g: the session's totals exactly. The session
    /// showed 57.6 and 57.9 per food because its grams were not whole.
    static let paperMealJSON = """
    {
      "mode": "photoWeight",
      "beforeGrams": 359,
      "afterGrams": 149,
      "foods": [
        {
          "name": "raw banana",
          "alternatives": ["plantain", "yellow plantain"],
          "servedGrams": 106, "leftoverGrams": 0, "volumeCM3": 383,
          "source": "USDA", "matchedDescription": "Bananas, overripe, raw", "fdcId": 1105073,
          "per100g": { "kcal": 85, "protein": 0.73, "carbs": 20.1, "fat": 0.22, "fiber": 1.7 }
        },
        {
          "name": "raw red apple",
          "alternatives": ["raw red pear", "raw red d'anjou pear", "raw gala apple"],
          "servedGrams": 104, "leftoverGrams": 0, "volumeCM3": 284,
          "source": "USDA", "matchedDescription": "Apples, red delicious, with skin, raw", "fdcId": 1750339,
          "per100g": { "kcal": 61.8, "protein": 0.188, "carbs": 14.8, "fat": 0.212, "fiber": 2.04 }
        }
      ],
      "history": [
        {
          "daysAgo": 0, "time": "12:29",
          "beforeGrams": 359, "afterGrams": 149,
          "foods": [
            {
              "name": "raw banana",
              "servedGrams": 106, "leftoverGrams": 0, "volumeCM3": 383,
              "source": "USDA", "matchedDescription": "Bananas, overripe, raw", "fdcId": 1105073,
              "per100g": { "kcal": 85, "protein": 0.73, "carbs": 20.1, "fat": 0.22, "fiber": 1.7 }
            },
            {
              "name": "raw red apple",
              "servedGrams": 104, "leftoverGrams": 0, "volumeCM3": 284,
              "source": "USDA", "matchedDescription": "Apples, red delicious, with skin, raw", "fdcId": 1750339,
              "per100g": { "kcal": 61.8, "protein": 0.188, "carbs": 14.8, "fat": 0.212, "fiber": 2.04 }
            }
          ]
        }
      ]
    }
    """
}

/// Fails every request while a screenshot fixture runs, so a run never
/// reaches Gemini, USDA or Aqua-Calc. Logs the host only: query strings
/// carry API keys.
final class ScreenshotNetworkBlock: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        print("[Screenshot] blocked a request to \(request.url?.host ?? "unknown host")")
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }

    override func stopLoading() {}
}
#endif
