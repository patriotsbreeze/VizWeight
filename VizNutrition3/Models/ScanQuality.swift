import Foundation

/// Selects how a LiDAR capture is guided and which volume estimator it feeds.
///
/// - `.quick` is the original one-pass capture: point at the food, accumulate a
///   modest amount of depth, capture. Volume comes from the generic mesh / hull /
///   height-map chain.
/// - `.topSide` runs a two-phase guided capture — the user first scans the food
///   straight down (top view → reliable footprint width) then tilts to a side
///   view (→ reliable height). Both views fuse into one world-registered cloud,
///   and volume comes from `TopSideVolume`, which integrates elliptical slices
///   using width from the top and height from the side. Paired with the food-ID
///   confirm step for the most accurate result.
enum ScanQuality: Equatable {
    case quick
    case topSide

    /// Minimum accumulated coverage before capture is allowed. `.topSide` gates on
    /// having seen both viewpoints instead (see `ScanControlsView`), so it only
    /// needs a modest floor to reject an empty cloud.
    var minimumCoverage: Float {
        switch self {
        case .quick: return 0.4
        case .topSide: return 0.3
        }
    }

    /// Whether this mode routes through the food-ID confirm step.
    var confirmsFoods: Bool {
        self == .topSide
    }

    /// Whether this mode uses the top+side estimator.
    var usesTopSide: Bool {
        self == .topSide
    }

    /// Static guidance for `.quick`; `.topSide` guidance is phase-dependent and
    /// built in the scan controls.
    var guidance: String {
        switch self {
        case .quick:
            return "Point at the food and hold steady, then capture."
        case .topSide:
            return "Scan the top, then tilt down to the side."
        }
    }

    var captureHint: String {
        switch self {
        case .quick: return "Capture Scan"
        case .topSide: return "Capture Top + Side"
        }
    }
}
