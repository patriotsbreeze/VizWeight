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

/// Plain words for a failed network call, shared by every screen that calls
/// Gemini or USDA. A raw error can carry a status code and a JSON body
/// ("Gemini API 429: {…}"), and a URLError's text holds the request URL,
/// whose query string carries the API key. So screens show `friendly` and
/// the console gets `log`.
enum ErrorText {
    /// `service` names what was called ("The label reader"), for the busy and
    /// slow messages. `fallback` says what didn't work, for anything else.
    static func friendly(_ error: Error, service: String, fallback: String) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                 .dataNotAllowed, .internationalRoamingOff:
                return "No internet connection. Check it and try again."
            case .timedOut:
                // No connection fails at once with the codes above. Food ID
                // and portion calls retry a timeout once, so this usually
                // means the service is slow, not the connection.
                return "\(service) is slow right now. Try again in a minute."
            default:
                break
            }
        }
        if let status = statusCode(error), status == 429 || (500...599).contains(status) {
            return "\(service) is busy. Try again in a minute."
        }
        return fallback
    }

    /// For `print`: a URLError logs only its code, never its URL.
    static func log(_ error: Error) -> String {
        if let urlError = error as? URLError { return "URLError \(urlError.code.rawValue)" }
        return String(describing: error)
    }

    private static func statusCode(_ error: Error) -> Int? {
        if let e = error as? FoodIDError, case .apiError(let code, _) = e { return code }
        if let e = error as? GeminiClientError, case .apiError(let code, _) = e { return code }
        if let e = error as? NutritionError, case .apiError(let code) = e { return code }
        return nil
    }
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
