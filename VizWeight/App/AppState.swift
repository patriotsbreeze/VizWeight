import SwiftUI
import Combine

@MainActor
final class AppState: ObservableObject {
    @Published var isScanning = false
    @Published var capturedFrame: CapturedFrame?
    @Published var identifiedFoods: [FoodIdentification] = []
    @Published var pendingMealComponents: [FoodComponent] = []
    @Published var errorMessage: String?

    func reset() {
        capturedFrame = nil
        identifiedFoods = []
        pendingMealComponents = []
        errorMessage = nil
    }
}

/// The app's public web pages (GitHub Pages). App Review needs the privacy
/// policy reachable from inside the app (guideline 5.1.1(i)).
enum AppLinks {
    static let site = URL(string: "https://patriotsbreeze.github.io/VizWeight/")!
    static let privacy = URL(string: "https://patriotsbreeze.github.io/VizWeight/privacy.html")!
    static let support = URL(string: "https://patriotsbreeze.github.io/VizWeight/support.html")!
}

extension Color {
    // Blue + white theme. `vizGreen` name kept for compatibility; value is the blue accent.
    static let vizGreen = Color(red: 0.0, green: 0.48, blue: 1.0)
    static let vizAmber = Color(red: 0.95, green: 0.6, blue: 0.0)
    static let vizBackground = Color(red: 1.0, green: 1.0, blue: 1.0)
    static let vizCard = Color(red: 0.93, green: 0.96, blue: 1.0)
    static let vizBorder = Color(red: 0.78, green: 0.86, blue: 0.97)
    static let vizText = Color(red: 0.06, green: 0.12, blue: 0.24)
}
