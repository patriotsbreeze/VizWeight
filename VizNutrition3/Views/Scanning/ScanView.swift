import SwiftUI
import ARKit

struct ScanView: View {
    @StateObject private var viewModel = ScanViewModel()
    @State private var showWeightInput = false
    @State private var arViewController: ARScanViewController?
    /// Two-phase guided-capture progress (`.topSide` / `.topOblique`). Latch once
    /// each viewpoint is seen so a quick sweep through both angles satisfies the
    /// gate. `sawSide` covers the mode's secondary view (side or 45° oblique).
    @State private var sawTop = false
    @State private var sawSide = false

    var quality: ScanQuality = .quick
    var onFrameCaptured: ((CapturedFrame) -> Void)?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if viewModel.isLiDARAvailable {
                ARViewContainer(
                    quality: quality,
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
                        // Latch the mode's primary (top) and secondary viewpoints.
                        let bands = quality.latchBands
                        if bands.isTop(fy) { sawTop = true }
                        if bands.isSecondary(fy) { sawSide = true }
                    },
                    controllerRef: $arViewController
                )
                .ignoresSafeArea()
            } else {
                SimulatorPlaceholderView(
                    onMockCapture: {
                        let mockFrame = createMockFrame()
                        onFrameCaptured?(mockFrame)
                        viewModel.scanState = .captured
                    }
                )
            }

            VStack {
                Spacer()
                ScanControlsView(
                    scanState: viewModel.scanState,
                    depthQuality: viewModel.depthQuality,
                    tableDetected: viewModel.tableY != nil,
                    quality: quality,
                    sawTop: sawTop,
                    sawSide: sawSide,
                    onCapture: {
                        viewModel.scanState = .processing
                        arViewController?.captureNow()
                    }
                )
                .padding(.bottom, 40)
            }
        }
        .navigationTitle("Scan Meal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .onAppear {
            viewModel.scanState = .scanning
        }
        .onDisappear {
            viewModel.scanState = .idle
        }
    }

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
}

struct ARViewContainer: UIViewControllerRepresentable {
    var quality: ScanQuality = .quick
    var onCapture: (CapturedFrame) -> Void
    var onCloudUpdate: (PointCloud) -> Void
    var onTableDetected: (Float) -> Void
    var onCameraForwardY: (Float) -> Void
    @Binding var controllerRef: ARScanViewController?

    func makeUIViewController(context: Context) -> ARScanViewController {
        let vc = ARScanViewController()
        vc.scanQuality = quality
        vc.onCapture = onCapture
        vc.onPointCloudUpdate = onCloudUpdate
        vc.onTableDetected = onTableDetected
        vc.onCameraForwardY = onCameraForwardY
        DispatchQueue.main.async { controllerRef = vc }
        return vc
    }

    func updateUIViewController(_ uiViewController: ARScanViewController, context: Context) {}
}

struct ScanControlsView: View {
    let scanState: ScanState
    let depthQuality: Float
    let tableDetected: Bool
    var quality: ScanQuality = .quick
    var sawTop: Bool = false
    var sawSide: Bool = false
    let onCapture: () -> Void

    /// Minimum accumulated coverage before a capture is allowed. A too-sparse
    /// cloud yields an under-measured footprint, so we require some depth first.
    private var minimumCoverage: Float { quality.minimumCoverage }

    /// Guided modes also require both viewpoints to have been seen; `.quick`
    /// gates on coverage alone.
    private var viewpointsSatisfied: Bool {
        !quality.requiresTwoViews || (sawTop && sawSide)
    }

    private var isReady: Bool {
        scanState == .scanning && tableDetected
            && depthQuality >= minimumCoverage && viewpointsSatisfied
    }

    private var buttonTitle: String {
        if scanState == .processing { return "Processing…" }
        if !tableDetected { return "Finding table…" }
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
        if !sawTop { return quality.stepOneHint }
        if !sawSide { return quality.stepTwoHint }
        return "Both views captured — tap to finish."
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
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

            if scanState == .scanning {
                Text(scanHint)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            Button(action: onCapture) {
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

struct StatusPill: View {
    let icon: String
    let label: String
    let value: String
    let active: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.system(size: 12, weight: .semibold))
            }
        }
        .padding(.horizontal, 12)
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
                        .foregroundColor(.white)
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

