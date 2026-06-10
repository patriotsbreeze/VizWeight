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

extension Color {
    static let vizGreen = Color(red: 0.18, green: 0.95, blue: 0.42)
    static let vizAmber = Color(red: 1.0, green: 0.75, blue: 0.1)
    static let vizBackground = Color(red: 0.06, green: 0.06, blue: 0.08)
    static let vizCard = Color(red: 0.12, green: 0.12, blue: 0.16)
    static let vizBorder = Color(red: 0.22, green: 0.22, blue: 0.28)
}
