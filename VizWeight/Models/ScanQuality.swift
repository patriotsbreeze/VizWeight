import Foundation

/// Camera-forward-Y classification bands for the two guided viewpoints.
///
/// `fwdY = -sin(pitch below horizontal)`: -1.0 is looking straight down,
/// -0.707 is a 45° oblique view, 0 is looking horizontally across the table.
struct ViewpointBands: Equatable {
    /// fwdY at or below this classifies as the primary (top) view.
    let topMax: Float
    /// secondaryMin < fwdY <= secondaryMax classifies as the secondary view
    /// (side for `.topSide`, 45° oblique for `.topOblique`).
    let secondaryMin: Float
    let secondaryMax: Float

    func isTop(_ fwdY: Float) -> Bool { fwdY <= topMax }
    func isSecondary(_ fwdY: Float) -> Bool { fwdY > secondaryMin && fwdY <= secondaryMax }
}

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
/// - `.topOblique` is the top + 45° ablation variant of `.topSide`: the second
///   viewpoint is a 45° oblique view instead of a near-horizontal side view.
///   Same estimator and carving pipeline — only the guided view geometry differs,
///   so the two modes can be compared head-to-head.
/// - `.photoOnly` is `.topOblique` without the scale: same top + 45° guided
///   capture, but the weight sheet is skipped and each item's mass comes from
///   its density-prior mean × measured volume. Fastest flow, lower accuracy —
///   nothing anchors the total mass.
enum ScanQuality: Equatable, CaseIterable {
    case quick
    case topSide
    case topOblique
    case photoOnly

    /// Two-phase guided capture: gates on both viewpoint latches before capture.
    var requiresTwoViews: Bool {
        self == .topSide || self == .topOblique || self == .photoOnly
    }

    /// Whether the flow pauses for a scale-weight entry after volumes.
    /// `.photoOnly` skips the scale: mass = density-prior mean × volume.
    var requiresWeight: Bool {
        self != .photoOnly
    }

    /// Minimum accumulated coverage before capture is allowed. The guided modes
    /// gate on having seen both viewpoints instead (see `ScanControlsView`), so
    /// they only need a modest floor to reject an empty cloud.
    var minimumCoverage: Float {
        switch self {
        case .quick: return 0.4
        case .topSide, .topOblique, .photoOnly: return 0.3
        }
    }

    /// Whether this mode routes through the food-ID confirm step.
    var confirmsFoods: Bool {
        requiresTwoViews
    }

    /// Whether this mode uses the top+side estimator.
    var usesTopSide: Bool {
        requiresTwoViews
    }

    /// Explicit two-tap capture for the top + 45° modes: the user taps once to
    /// take the top view, then again (after tilting) to take the 45° view and
    /// finish. The strict auto-latch bands (top ≤ −0.90) sometimes never fired
    /// with normal hand jitter, leaving the flow stuck on step one with no way
    /// forward; buttons make each step deterministic.
    var stepwiseCapture: Bool {
        self == .topOblique || self == .photoOnly
    }

    /// Bands `LiDARCaptureService` uses to save the two carve keyframes.
    /// `.quick`/`.topSide` values reproduce the previously hardcoded thresholds
    /// exactly. `.topOblique` keeps a ~9° dead zone between top and oblique so
    /// hand jitter never double-classifies a frame.
    var keyframeBands: ViewpointBands {
        switch self {
        case .quick, .topSide:
            return ViewpointBands(topMax: -0.75, secondaryMin: -0.45, secondaryMax: 0.1)
        case .topOblique, .photoOnly:
            return ViewpointBands(topMax: -0.90, secondaryMin: -0.82, secondaryMax: -0.60)
        }
    }

    /// Bands `ScanView` uses to latch guidance viewpoints. For `.topOblique`
    /// they equal `keyframeBands`, so a latched viewpoint guarantees a carve
    /// keyframe exists. (`.topSide` keeps its historically looser latch — the
    /// original comparisons were strict `<`/`>`, immaterial for a continuous
    /// float signal.)
    var latchBands: ViewpointBands {
        switch self {
        case .quick, .topSide:
            return ViewpointBands(topMax: -0.6, secondaryMin: -0.35, secondaryMax: 1.0)
        case .topOblique, .photoOnly:
            return keyframeBands
        }
    }

    /// Home-screen row title. `.topOblique` is branded "Photo + Weight" — the
    /// top + 45° capture geometry is an implementation detail; what the user
    /// chooses between is scanning with or without a scale.
    var displayName: String {
        switch self {
        case .quick:      return "Quick Scan"
        case .topSide:    return "Top + Side"
        case .topOblique: return "Photo + Weight"
        case .photoOnly:  return "Photo Only (No Scale)"
        }
    }

    /// Home-screen row icon.
    var modeIcon: String {
        switch self {
        case .quick:      return "camera.viewfinder"
        case .topSide:    return "cube.transparent"
        case .topOblique: return "scalemass.fill"
        case .photoOnly:  return "bolt.badge.camera"
        }
    }

    /// Row subtitle in the single-meal home section.
    var mealSubtitle: String {
        switch self {
        case .quick:      return "One-pass scan + weigh — fastest with a scale"
        case .topSide:    return "Top + side scan + confirm items — most accurate"
        case .topOblique: return "Top + 45° oblique sweep — accuracy experiment"
        case .photoOnly:  return "Top + 45° scan, no weighing — fastest, lower accuracy"
        }
    }

    /// Row subtitle in the before/after consumed home section.
    var consumedSubtitle: String {
        switch self {
        case .quick:      return "Weigh + photo before and after eating"
        case .topSide:    return "Before/after top + side scans + confirm — most accurate"
        case .topOblique: return "Scan + weigh before and after eating — most accurate"
        case .photoOnly:  return "No weighing — just scan before and after eating"
        }
    }

    /// Static guidance for `.quick`; guided-mode guidance is phase-dependent and
    /// built in the scan controls.
    var guidance: String {
        switch self {
        case .quick:
            return "Point at the food and hold steady, then capture."
        case .topSide:
            return "Scan the top, then tilt down to the side."
        case .topOblique, .photoOnly:
            return "Scan straight down, then tilt to 45°."
        }
    }

    var captureHint: String {
        switch self {
        case .quick: return "Capture Scan"
        case .topSide: return "Capture Top + Side"
        case .topOblique, .photoOnly: return "Capture Top + 45°"
        }
    }

    /// Button title while the first (top) viewpoint is still needed.
    var stepOnePrompt: String {
        "① Aim straight down at the food"
    }

    /// Button title while the second viewpoint is still needed.
    var stepTwoPrompt: String {
        switch self {
        case .quick, .topSide: return "② Now tilt to a side view"
        case .topOblique, .photoOnly: return "② Now tilt back to a 45° angle"
        }
    }

    /// Hint under the pills while the first viewpoint is still needed.
    var stepOneHint: String {
        "Step 1: hold the phone above the plate, looking straight down."
    }

    /// Hint under the pills while the second viewpoint is still needed.
    var stepTwoHint: String {
        switch self {
        case .quick, .topSide:
            return "Step 2: lower the phone to scan the food from the side."
        case .topOblique, .photoOnly:
            return "Step 2: tilt the phone to about 45° and keep the food in frame."
        }
    }

    /// Label and icon for the secondary-viewpoint status pill.
    var secondaryPillLabel: String {
        switch self {
        case .quick, .topSide: return "Side"
        case .topOblique, .photoOnly: return "45°"
        }
    }

    var secondaryPillIcon: String {
        switch self {
        case .quick, .topSide: return "arrow.right.to.line"
        case .topOblique, .photoOnly: return "angle"
        }
    }

    /// Pose gates for the stepwise capture buttons — deliberately looser than
    /// `keyframeBands` (top ≤ −0.90 was strict enough that hand jitter could
    /// keep it from ever firing): the user is explicitly declaring the pose,
    /// the gate only stops obviously-wrong taps (e.g. "top view" while looking
    /// sideways). Also drives the live tilt-guidance HUD so the readout agrees
    /// exactly with when the capture button unlocks.
    var stepwisePoseBands: ViewpointBands {
        ViewpointBands(topMax: -0.75, secondaryMin: -0.88, secondaryMax: -0.45)
    }

    /// Live tilt readout for the scan HUD: the camera pitch in whole degrees
    /// below horizontal (0° = level, 45° = oblique, 90° = straight down) plus
    /// the tilt correction that moves the phone toward the current phase's
    /// target band. Bands match the ones gating capture (`stepwisePoseBands`
    /// for stepwise modes, `latchBands` otherwise) so "angle good" never
    /// disagrees with the capture button.
    func tiltGuidance(forwardY: Float, sawTop: Bool, sawSide: Bool) -> TiltGuidance {
        // fwdY = -sin(pitch below horizontal); clamp the upward-facing case to 0°.
        let degrees = Int((asin(max(0, min(1, -forwardY))) * 180 / Float.pi).rounded())
        let direction: TiltGuidance.Direction
        if !requiresTwoViews {
            direction = .none
        } else {
            let bands = stepwiseCapture ? stepwisePoseBands : latchBands
            if !sawTop {
                direction = bands.isTop(forwardY) ? .hold : .tiltDown
            } else if !sawSide {
                if bands.isSecondary(forwardY) {
                    direction = .hold
                } else if forwardY <= bands.secondaryMin {
                    direction = .tiltUp
                } else {
                    direction = .tiltDown
                }
            } else {
                direction = .none
            }
        }
        return TiltGuidance(degrees: degrees, direction: direction)
    }
}

/// Output of `ScanQuality.tiltGuidance` — what the scan HUD's angle indicator
/// renders.
struct TiltGuidance: Equatable {
    enum Direction: Equatable {
        /// Pitch the camera further toward the plate.
        case tiltDown
        /// Raise the camera back toward horizontal.
        case tiltUp
        /// Pose is inside the current phase's target band.
        case hold
        /// No pitch target right now (`.quick`, or both views already latched).
        case none
    }

    /// Whole-degree camera pitch below horizontal (0…90).
    let degrees: Int
    let direction: Direction
}

/// Lets a selected quality drive `.sheet(item:)` presentation directly — an
/// `isPresented` sheet can build its content with a STALE quality on the first
/// presentation (the mode row sets the quality and the flag in the same tick),
/// which showed the plain one-tap capture instead of the top + 45° steps.
extension ScanQuality: Identifiable {
    var id: Self { self }
}
