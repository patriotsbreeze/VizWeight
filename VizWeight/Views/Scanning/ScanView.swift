import SwiftUI
import ARKit
import AVFoundation

struct ScanView: View {
    @StateObject private var viewModel = ScanViewModel()
    @State private var showWeightInput = false
    @State private var arViewController: ARScanViewController?
    /// Camera access is denied or restricted. ARKit only reports this as a
    /// session error, which used to leave the screen on "Finding table…".
    @State private var cameraBlocked = ScanView.cameraIsBlocked()
    /// Two-phase guided-capture progress (`.topSide` / `.topOblique`). Latch once
    /// each viewpoint is seen so a quick sweep through both angles satisfies the
    /// gate. `sawSide` covers the mode's secondary view (side or 45° oblique).
    /// Stepwise modes (`stepwiseCapture`) set these from the explicit step
    /// buttons instead of the passive band latch.
    @State private var sawTop = false
    @State private var sawSide = false
    /// Live camera pitch signal (−1 = straight down) for the stepwise buttons'
    /// pose gates.
    @State private var currentForwardY: Float = 0
    /// Flashlight on/off. Remembered across scans, so the before and after
    /// scans of a meal use the same setting unless the user changes it.
    @AppStorage("scanFlashlightMode") private var flashlightMode: TorchMode = .off
    /// Set once the first-scan flashlight tip is answered (flashlight turned
    /// on, or "Not Now"). It never shows again after that.
    @AppStorage(FlashlightTipView.seenKey) private var flashlightTipSeen = false
    /// The first-scan flashlight tip is on screen.
    @State private var showFlashlightTip = false
    /// Window x of the nav-bar flashlight button's center. The tip's arrow
    /// points here.
    @State private var flashlightButtonMidX: CGFloat?

    var quality: ScanQuality = .quick
    var onFrameCaptured: ((CapturedFrame) -> Void)?

    /// Live tilt guidance for the top-of-screen angle indicator.
    private var tiltGuidance: TiltGuidance {
        quality.tiltGuidance(forwardY: currentForwardY, sawTop: sawTop, sawSide: sawSide)
    }

    /// Human phrasing of the tilt correction, naming the target angle so the
    /// user knows where "enough" is.
    private var tiltMessage: String {
        switch tiltGuidance.direction {
        case .tiltDown:
            return sawTop ? "Tilt down toward \(secondaryTargetLabel)" : "Tilt down — aim straight down (90°)"
        case .tiltUp:
            return "Tilt up toward \(secondaryTargetLabel)"
        case .hold:
            return "Angle good — hold steady"
        case .none:
            return ""
        }
    }

    /// What the secondary viewpoint is called for this mode.
    private var secondaryTargetLabel: String {
        quality.stepwiseCapture ? "45°" : "a side view"
    }

    /// The live AR feed and its capture controls are on screen.
    private var showsLiveScan: Bool {
        viewModel.isLiDARAvailable && !cameraBlocked
    }

    private static func cameraIsBlocked() -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        return status == .denied || status == .restricted
    }

    /// The first-scan flashlight tip has something to point at: the live feed
    /// and its flashlight button are up, and the flashlight is still off.
    /// It also waits out the first-run camera prompt, so it never sits
    /// behind the system alert; `didBecomeActive` offers it again after.
    private var flashlightTipDue: Bool {
        !flashlightTipSeen && showsLiveScan && LiDARCaptureService.isTorchSupported
            && flashlightMode == .off
            && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    /// Shows the flashlight tip once, before the first capture.
    private func offerFlashlightTipIfDue() {
        // Someone who already scans with the flashlight on knows the button.
        if !flashlightTipSeen && flashlightMode == .on {
            flashlightTipSeen = true
            return
        }
        guard flashlightTipDue, !showFlashlightTip else { return }
        // Let the sheet finish sliding up, so the arrow finds the button.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard flashlightTipDue, viewModel.scanState == .scanning else { return }
            withAnimation(.easeOut(duration: 0.25)) { showFlashlightTip = true }
        }
    }

    /// Closes the flashlight tip for good.
    private func answerFlashlightTip(turnOn: Bool) {
        if turnOn { flashlightMode = .on }
        flashlightTipSeen = true
        withAnimation(.easeOut(duration: 0.2)) { showFlashlightTip = false }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if showsLiveScan {
                ARViewContainer(
                    quality: quality,
                    torchMode: flashlightMode,
                    onCapture: { frame in
                        onFrameCaptured?(frame)
                        viewModel.scanState = .captured
                    },
                    onCloudUpdate: { cloud in
                        viewModel.currentCloud = cloud
                        // Coverage grows as multi-view points accumulate; target a
                        // dense scan so the meter ramps while panning instead of
                        // pinning at 100% off the first frame.
                        viewModel.depthQuality = min(Float(cloud.count) / 50000.0, 1.0)
                    },
                    onTableDetected: { y in
                        viewModel.tableY = y
                    },
                    onCameraForwardY: { fy in
                        currentForwardY = fy
                        // Stepwise modes advance by button, not by passive
                        // latch — the strict bands sometimes never fired with
                        // normal hand jitter, soft-locking the flow on step one.
                        guard !quality.stepwiseCapture else { return }
                        // Latch the mode's primary (top) and secondary viewpoints.
                        let bands = quality.latchBands
                        if bands.isTop(fy) { sawTop = true }
                        if bands.isSecondary(fy) { sawSide = true }
                    },
                    controllerRef: $arViewController
                )
                .ignoresSafeArea()
            } else if viewModel.isLiDARAvailable {
                CameraBlockedView()
            } else {
                #if DEBUG && targetEnvironment(simulator)
                if DeviceSupport.simulatesNoLiDAR {
                    NoLiDARView()
                } else {
                    // Development only: the simulator has no LiDAR camera.
                    SimulatorPlaceholderView(
                        onMockCapture: {
                            let mockFrame = createMockFrame()
                            onFrameCaptured?(mockFrame)
                            viewModel.scanState = .captured
                        }
                    )
                }
                #else
                NoLiDARView()
                #endif
            }

            // Without LiDAR or the camera there is nothing to capture, and the
            // card would sit on "Finding table…" forever. The flow's Cancel
            // button stays in the navigation bar either way.
            if showsLiveScan {
                VStack {
                    // Top of the screen, clear of the controls card and the plate:
                    // the food and the green scan frame stay unobstructed while the
                    // user reads the angle.
                    if viewModel.scanState == .scanning {
                        TiltIndicatorView(guidance: tiltGuidance, message: tiltMessage)
                            .padding(.top, 8)
                    }
                    Spacer()
                    ScanControlsView(
                        scanState: viewModel.scanState,
                        depthQuality: viewModel.depthQuality,
                        tableDetected: viewModel.tableY != nil,
                        quality: quality,
                        sawTop: sawTop,
                        sawSide: sawSide,
                        currentForwardY: currentForwardY,
                        onCaptureTop: {
                            // Step 1 tap: pin the top keyframe at the current pose
                            // and advance to the 45° step.
                            arViewController?.captureKeyframeNow(top: true)
                            sawTop = true
                        },
                        onCapture: {
                            if quality.stepwiseCapture {
                                // Step 2 tap doubles as the finish: pin the 45°
                                // keyframe at this exact pose, then capture.
                                arViewController?.captureKeyframeNow(top: false)
                                sawSide = true
                            }
                            viewModel.scanState = .processing
                            arViewController?.captureNow()
                        }
                    )
                    .padding(.bottom, 40)
                }
            }

            // First scan only: point at the flashlight button before the
            // first capture. Its scrim holds the capture button until the
            // user answers; the nav bar stays lit above it.
            if showFlashlightTip && showsLiveScan {
                FlashlightTipView(
                    buttonMidX: flashlightButtonMidX,
                    onTurnOn: { answerFlashlightTip(turnOn: true) },
                    onNotNow: { answerFlashlightTip(turnOn: false) }
                )
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .navigationTitle("Scan Meal")
        .navigationBarTitleDisplayMode(.inline)
        // Light screens (no LiDAR, no camera) need dark bar text.
        .toolbarColorScheme(showsLiveScan ? .dark : .light, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                // Only over the live AR feed: the no-LiDAR, camera-blocked and
                // simulator screens have no torch to drive.
                if showsLiveScan && LiDARCaptureService.isTorchSupported {
                    FlashlightButton(mode: $flashlightMode, highlighted: showFlashlightTip)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.frame(in: .global).midX
                        } action: { midX in
                            flashlightButtonMidX = midX
                        }
                }
            }
        }
        .onAppear {
            viewModel.scanState = .scanning
            cameraBlocked = Self.cameraIsBlocked()
            offerFlashlightTipIfDue()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // Re-check after the system camera prompt closes or the user
            // comes back from Settings.
            cameraBlocked = Self.cameraIsBlocked()
            offerFlashlightTipIfDue()
        }
        .onChange(of: flashlightMode) { _, mode in
            // Turning the flashlight on with the nav-bar button answers the
            // tip, even before it has faded in.
            if mode == .on && !flashlightTipSeen {
                answerFlashlightTip(turnOn: false)
            }
        }
        .onDisappear {
            viewModel.scanState = .idle
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func createMockFrame() -> CapturedFrame {
        let image = UIImage(systemName: "fork.knife.circle.fill") ?? UIImage()
        let mockCloud = PointCloud(points: (0..<500).map { _ in
            ColoredPoint(
                position: SIMD3<Float>(
                    Float.random(in: -0.1...0.1),
                    Float.random(in: -0.05...0.05),
                    Float.random(in: -0.3...(-0.1))
                ),
                color: SIMD3<Float>(0.2, 0.9, 0.4)
            )
        })
        return CapturedFrame(pointCloud: mockCloud, rgbImage: image, camera: nil)
    }
    #endif
}

struct ARViewContainer: UIViewControllerRepresentable {
    var quality: ScanQuality = .quick
    var torchMode: TorchMode = .off
    var onCapture: (CapturedFrame) -> Void
    var onCloudUpdate: (PointCloud) -> Void
    var onTableDetected: (Float) -> Void
    var onCameraForwardY: (Float) -> Void
    @Binding var controllerRef: ARScanViewController?

    func makeUIViewController(context: Context) -> ARScanViewController {
        let vc = ARScanViewController()
        vc.scanQuality = quality
        vc.torchMode = torchMode
        vc.onCapture = onCapture
        vc.onPointCloudUpdate = onCloudUpdate
        vc.onTableDetected = onTableDetected
        vc.onCameraForwardY = onCameraForwardY
        DispatchQueue.main.async { controllerRef = vc }
        return vc
    }

    func updateUIViewController(_ uiViewController: ARScanViewController, context: Context) {
        uiViewController.setTorchMode(torchMode)
    }
}

/// Nav-bar flashlight on/off button for the scan screen. Yellow means on; a
/// dark backing keeps it legible over any camera feed.
struct FlashlightButton: View {
    @Binding var mode: TorchMode
    /// The first-scan tip is pointing here: a yellow ring pulses around the
    /// button.
    var highlighted: Bool = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lit: Bool { mode == .on }

    var body: some View {
        Button {
            mode = lit ? .off : .on
        } label: {
            Image(systemName: lit ? "flashlight.on.fill" : "flashlight.off.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(lit ? .yellow : .white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.black.opacity(lit ? 0.75 : 0.5)))
                .overlay {
                    if highlighted {
                        ring
                    }
                }
        }
        .accessibilityLabel("Flashlight")
        .accessibilityValue(lit ? "On" : "Off")
        .accessibilityHint(lit ? "Turns the flashlight off" : "Keeps the flashlight on for the whole scan")
        .accessibilityAddTraits(.isToggle)
    }

    @ViewBuilder
    private var ring: some View {
        let circle = Circle().strokeBorder(Color.yellow, lineWidth: 2)
        if reduceMotion {
            circle
        } else {
            circle.phaseAnimator([0.3, 1.0]) { content, opacity in
                content.opacity(opacity)
            } animation: { _ in
                .easeInOut(duration: 0.8)
            }
        }
    }
}

/// First-scan tip that points up at the nav-bar flashlight button. Its scrim
/// dims the scan and holds the capture button until the user answers; the
/// nav bar, drawn above the scan, stays lit.
struct FlashlightTipView: View {
    /// `@AppStorage` key: true once the tip has been answered.
    static let seenKey = "scanFlashlightTipSeen"
    static let title = "Use the flashlight"
    static let message = "For much more accurate results, please hit this button to turn on the flashlight. Be careful of your neighbors at the table."

    /// Window x of the flashlight button's center. Nil until measured.
    let buttonMidX: CGFloat?
    let onTurnOn: () -> Void
    let onNotNow: () -> Void

    @AccessibilityFocusState private var titleFocused: Bool

    private let edgePadding: CGFloat = 12
    private let cornerRadius: CGFloat = 16
    private let arrowSize = CGSize(width: 20, height: 10)

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topTrailing) {
                Color.black.opacity(0.55)
                    .ignoresSafeArea()
                    // Swallows taps: the scan waits for an answer.
                    .contentShape(Rectangle())
                    .onTapGesture {}
                    .accessibilityHidden(true)

                VStack(alignment: .trailing, spacing: 0) {
                    TipArrow()
                        .fill(Color.vizBackground)
                        .frame(width: arrowSize.width, height: arrowSize.height)
                        .padding(.trailing, arrowCenterInset(in: proxy) - arrowSize.width / 2)
                        // Tucks into the card so no seam shows.
                        .padding(.bottom, -1)
                        .accessibilityHidden(true)
                    card
                        .frame(maxWidth: 360)
                        .padding(.horizontal, edgePadding)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
        }
        .accessibilityAddTraits(.isModal)
        .onAppear {
            // Move VoiceOver to the tip once it has faded in.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { titleFocused = true }
        }
    }

    /// Distance from the trailing edge to the arrow's center: under the
    /// button when measured, else where a lone trailing bar button sits.
    /// Kept clear of the card's rounded corner.
    private func arrowCenterInset(in proxy: GeometryProxy) -> CGFloat {
        let wanted = buttonMidX.map { proxy.frame(in: .global).maxX - $0 } ?? 36
        let lowest = edgePadding + cornerRadius + arrowSize.width / 2
        return min(max(wanted, lowest), 160)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "flashlight.on.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.black)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.yellow))
                    .accessibilityHidden(true)
                Text(Self.title)
                    .font(.headline)
                    .foregroundColor(.vizText)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($titleFocused)
            }

            Text(Self.message)
                .font(.subheadline)
                .foregroundColor(.vizText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button(action: onNotNow) {
                    Text("Not Now")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.vizCard)
                        .foregroundColor(.vizText)
                        .cornerRadius(12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.vizBorder, lineWidth: 1))
                }
                Button(action: onTurnOn) {
                    Label("Turn On", systemImage: "flashlight.on.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.vizGreen)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                }
                .accessibilityLabel("Turn on the flashlight")
            }
        }
        .padding(16)
        .background(Color.vizBackground)
        .cornerRadius(cornerRadius)
        .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        // Larger text would push the buttons off a phone screen, and the
        // scrim leaves no other way past the tip.
        .dynamicTypeSize(...DynamicTypeSize.accessibility3)
    }
}

/// Upward-pointing callout arrow.
private struct TipArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct ScanControlsView: View {
    let scanState: ScanState
    let depthQuality: Float
    let tableDetected: Bool
    var quality: ScanQuality = .quick
    var sawTop: Bool = false
    var sawSide: Bool = false
    /// Live camera pitch (−1 = straight down) — drives the stepwise pose gates.
    var currentForwardY: Float = 0
    /// Step-1 tap for stepwise modes: pin the top keyframe and advance.
    var onCaptureTop: (() -> Void)? = nil
    let onCapture: () -> Void

    /// Minimum accumulated coverage before a capture is allowed. A too-sparse
    /// cloud yields an under-measured footprint, so we require some depth first.
    private var minimumCoverage: Float { quality.minimumCoverage }

    /// Stepwise pose gates — see `ScanQuality.stepwisePoseBands` for why they
    /// are looser than the auto-latch bands.
    private var topPoseOK: Bool { quality.stepwisePoseBands.isTop(currentForwardY) }
    private var obliquePoseOK: Bool { quality.stepwisePoseBands.isSecondary(currentForwardY) }

    /// Guided modes also require both viewpoints to have been seen; `.quick`
    /// gates on coverage alone. Stepwise modes gate per step instead.
    private var viewpointsSatisfied: Bool {
        !quality.requiresTwoViews || (sawTop && sawSide)
    }

    private var isReady: Bool {
        guard scanState == .scanning && tableDetected else { return false }
        if quality.stepwiseCapture {
            // Step 1: only the pose matters (coverage accumulates while the
            // user finds the angle). Step 2 is the finish: needs coverage too.
            return sawTop
                ? (depthQuality >= minimumCoverage && obliquePoseOK)
                : topPoseOK
        }
        return depthQuality >= minimumCoverage && viewpointsSatisfied
    }

    private var buttonTitle: String {
        if scanState == .processing { return "Processing…" }
        if !tableDetected { return "Finding table…" }
        if quality.stepwiseCapture {
            if !sawTop {
                return topPoseOK ? "① Capture Top View" : quality.stepOnePrompt
            }
            if !obliquePoseOK { return quality.stepTwoPrompt }
            if depthQuality < minimumCoverage { return "Keep scanning…" }
            return "② Capture 45° View & Finish"
        }
        if quality.requiresTwoViews {
            if !sawTop { return quality.stepOnePrompt }
            if !sawSide { return quality.stepTwoPrompt }
            if depthQuality < minimumCoverage { return "Keep scanning…" }
            return quality.captureHint
        }
        if depthQuality < minimumCoverage { return "Keep scanning…" }
        return quality.captureHint
    }

    /// Scanning-phase hint under the status pills.
    private var scanHint: String {
        guard quality.requiresTwoViews else { return quality.guidance }
        if quality.stepwiseCapture {
            return sawTop
                ? "Step 2: tilt to about 45°, then tap to capture and finish."
                : "Step 1: hold the phone above the plate, then tap to capture the top view."
        }
        if !sawTop { return quality.stepOneHint }
        if !sawSide { return quality.stepTwoHint }
        return "Both views captured — tap to finish."
    }

    var body: some View {
        VStack(spacing: 16) {
            // Four pills share one row in the two-view modes; tight spacing and
            // one-line pill text keep words like "Searching" from breaking.
            HStack(spacing: 8) {
                StatusPill(
                    icon: "cube.transparent",
                    label: "Depth",
                    value: "\(Int(depthQuality * 100))%",
                    active: depthQuality >= minimumCoverage
                )
                StatusPill(
                    icon: "square.grid.3x3",
                    label: "Table",
                    value: tableDetected ? "Locked" : "Searching",
                    active: tableDetected
                )
                if quality.requiresTwoViews {
                    StatusPill(
                        icon: "arrow.down.to.line",
                        label: "Top",
                        value: sawTop ? "Done" : "Needed",
                        active: sawTop
                    )
                    StatusPill(
                        icon: quality.secondaryPillIcon,
                        label: quality.secondaryPillLabel,
                        value: sawSide ? "Done" : "Needed",
                        active: sawSide
                    )
                }
            }
            .padding(.horizontal, 12)

            if scanState == .scanning {
                Text(scanHint)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Button(action: {
                // Stepwise step 1 pins the top view; everything else captures.
                if quality.stepwiseCapture && !sawTop {
                    onCaptureTop?()
                } else {
                    onCapture()
                }
            }) {
                HStack(spacing: 10) {
                    Image(systemName: scanState == .processing ? "hourglass" : "camera.viewfinder")
                        .font(.system(size: 20, weight: .semibold))
                    Text(buttonTitle)
                        .font(.system(size: 17, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 56)
                .background(isReady ? Color.vizGreen : Color.vizGreen.opacity(0.4))
                .foregroundColor(.white)
                .cornerRadius(16)
            }
            .disabled(!isReady)
            .padding(.horizontal, 24)
        }
        .padding(.vertical, 16)
        .background(.ultraThinMaterial)
        .cornerRadius(20)
        .padding(.horizontal, 16)
    }
}

/// Live phone-angle readout with tilt-correction advice. Green when the pose
/// sits inside the current capture band, amber while a correction is needed,
/// neutral when the phase has no pitch target.
struct TiltIndicatorView: View {
    let guidance: TiltGuidance
    let message: String

    private var tint: Color {
        switch guidance.direction {
        case .hold: return .vizGreen
        case .tiltUp, .tiltDown: return .vizAmber
        case .none: return .secondary
        }
    }

    private var directionIcon: String? {
        switch guidance.direction {
        case .tiltDown: return "arrow.down.circle.fill"
        case .tiltUp: return "arrow.up.circle.fill"
        case .hold: return "checkmark.circle.fill"
        case .none: return nil
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "angle")
                .font(.system(size: 14, weight: .semibold))
            Text("\(guidance.degrees)°")
                .font(.system(size: 17, weight: .bold).monospacedDigit())
                .frame(minWidth: 42, alignment: .trailing)
            if let icon = directionIcon {
                Divider().frame(height: 20)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                Text(message)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .foregroundColor(tint)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(tint.opacity(0.15))
        // Opaque backing: the pill floats over the AR feed and the green
        // scan-frame border runs behind it — without this the line shows
        // through the translucent tint wash and cuts across the readout.
        .background(Color.black.opacity(0.85))
        .cornerRadius(12)
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(tint.opacity(0.4), lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.2), value: guidance.direction)
    }
}

struct StatusPill: View {
    let icon: String
    let label: String
    let value: String
    let active: Bool

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(active ? Color.vizGreen.opacity(0.15) : Color.vizCard)
        .foregroundColor(active ? .vizGreen : .secondary)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(active ? Color.vizGreen.opacity(0.4) : Color.vizBorder, lineWidth: 1)
        )
    }
}

/// Shown on the scan screen when the device has no LiDAR Scanner. Real devices
/// get this; only Debug simulator builds get the mock capture below. Home
/// shows the same words, so the copy lives here once. It says "device", not
/// "iPhone": App Review often runs iPhone apps on an iPad.
struct NoLiDARView: View {
    static let icon = "iphone.slash"
    static let title = "This device can't scan food"
    static let message = "VizWeight measures food in 3D with the LiDAR Scanner. It works on iPhone 12 Pro or any later iPhone Pro or Pro Max, and on iPad Pro from 2020 or later."

    var body: some View {
        ZStack {
            Color.vizBackground.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: Self.icon)
                        .font(.system(size: 48))
                        .foregroundColor(.vizGreen)
                        .padding(.bottom, 4)
                    Text(Self.title)
                        .font(.title3.bold())
                        .foregroundColor(.vizText)
                    Text(Self.message)
                        .font(.body)
                        .foregroundColor(.vizText)
                }
                .multilineTextAlignment(.center)
                .padding(24)
                .frame(maxWidth: .infinity)
                .background(Color.vizCard)
                .cornerRadius(20)
                .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color.vizBorder, lineWidth: 1))
                .padding(20)
                .padding(.top, 40)
            }
        }
    }
}

/// Shown when camera access is off. ARKit can't start without it, so this
/// takes the place of the live view and links to the app's Settings page.
struct CameraBlockedView: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        ZStack {
            Color.vizBackground.ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "camera")
                    .font(.system(size: 48))
                    .foregroundColor(.vizGreen)
                    .padding(.bottom, 4)
                Text("VizWeight can't use the camera")
                    .font(.title3.bold())
                    .foregroundColor(.vizText)
                Text("Turn on Camera for VizWeight in Settings to scan your plate.")
                    .font(.body)
                    .foregroundColor(.secondary)

                Button(action: {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        openURL(url)
                    }
                }) {
                    Text("Open Settings")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 56)
                        .background(Color.vizGreen)
                        .foregroundColor(.white)
                        .cornerRadius(16)
                }
                .padding(.top, 8)
            }
            .multilineTextAlignment(.center)
            .padding(32)
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
/// Development only. The simulator has no LiDAR camera, so this feeds a mock
/// frame into the flow. Only Debug simulator builds compile it.
struct SimulatorPlaceholderView: View {
    let onMockCapture: () -> Void

    var body: some View {
        ZStack {
            Color.vizBackground.ignoresSafeArea()
            VStack(spacing: 24) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 80))
                    .foregroundColor(.vizGreen.opacity(0.6))

                VStack(spacing: 8) {
                    Text("LiDAR Not Available")
                        .font(.title2.bold())
                        .foregroundColor(.vizText)
                    Text("Requires iPhone 12 Pro or later\nwith LiDAR sensor")
                        .multilineTextAlignment(.center)
                        .foregroundColor(.secondary)
                        .font(.subheadline)
                }

                Button("Use Mock Capture (Simulator)") {
                    onMockCapture()
                }
                .buttonStyle(.bordered)
                .tint(.vizGreen)
            }
            .padding(32)
        }
    }
}
#endif

