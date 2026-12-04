import ARKit
import AVFoundation
import UIKit
import simd

protocol LiDARCaptureDelegate: AnyObject {
    func didUpdatePointCloud(_ cloud: PointCloud)
    func didCaptureFrame(_ frame: CapturedFrame)
    func didDetectTablePlane(at y: Float)
    func didFailWithError(_ error: Error)
    /// Vertical component of the camera's forward (view) direction, in world space.
    /// ≈ -1 looking straight down, ≈ 0 looking horizontally. Drives the two-phase
    /// top/side capture guidance.
    func didUpdateCameraForwardY(_ forwardY: Float)
    /// Flashlight state for the scan screen. Called on main, on change only.
    func didUpdateTorchState(_ state: TorchState)
}

extension LiDARCaptureDelegate {
    func didUpdateCameraForwardY(_ forwardY: Float) {}
    func didUpdateTorchState(_ state: TorchState) {}
}

/// Flashlight setting for a scan. Persisted by raw value (`@AppStorage`).
enum TorchMode: String {
    /// Torch stays dark.
    case off
    /// Torch lit for the whole scan.
    case on
    /// The first ~1.3 s of each scan measures the light. If it averages below
    /// `LiDARCaptureService.autoTorchThreshold` the torch lights; either way
    /// the decision then holds for the rest of that scan.
    case auto
}

/// What the scan screen shows for the flashlight.
struct TorchState: Equatable {
    /// The torch is wanted lit right now: manual On, or Auto judged the scene
    /// dark.
    var lit = false
    /// Auto mode has made its decision for this scan and, if it lit the torch,
    /// given the light and auto-exposure time to settle. In Auto the capture
    /// button waits for this, so no keyframe is taken before the scan's
    /// lighting is fixed.
    var autoReady = false
}

/// Whether this device can run a scan. Apple has no device-capability key for
/// LiDAR, so phones without it can install the app; Home and the scan screen
/// check this and show an explanation instead of the capture flow.
enum DeviceSupport {
    /// Scene-reconstruction mesh support is the LiDAR Scanner check.
    static var hasLiDAR: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    /// A Debug simulator build feeds a mock frame instead of a scan
    /// (`SimulatorPlaceholderView`). Release builds never have it.
    static var hasMockCapture: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// Launch argument for testing the unsupported-device screens in the
    /// simulator (or on a LiDAR phone).
    static var simulatesNoLiDAR: Bool {
        ProcessInfo.processInfo.arguments.contains("-simulateNoLiDAR")
    }

    /// A Debug simulator build counts as supported so development keeps its
    /// mock capture.
    static var canScan: Bool {
        (hasLiDAR || hasMockCapture) && !simulatesNoLiDAR
    }
}

final class LiDARCaptureService: NSObject {
    weak var delegate: LiDARCaptureDelegate?

    private var session: ARSession?
    private var isCapturing = false
    private var detectedPlaneY: Float? = nil

    /// All frame/anchor processing and every mutation of `accumulator`,
    /// `meshAnchors`, and `detectedPlaneY` happens on this serial queue — NOT on
    /// ARKit's delegate queue. Unprojecting a depth map and copying a growing
    /// (up to 300k-point) accumulator each frame blocked the delegate thread,
    /// which made ARKit queue frames internally ("delegate is retaining N
    /// ARFrames") and throttle the camera as the scan grew.
    private let processingQueue = DispatchQueue(label: "com.vizweight.lidar-processing", qos: .userInitiated)
    /// Admits one in-flight frame; when processing lags, new frames are DROPPED
    /// (not queued) so the delegate thread never blocks and stale frames never
    /// pile up holding camera buffers.
    private let processingGate = DispatchSemaphore(value: 1)

    /// Multi-view accumulation. A single depth frame only sees the top and the
    /// camera-facing side of an object, so its cloud is a thin one-sided shell
    /// that collapses every volume estimate. ARKit reports each frame's points in
    /// a stable world frame, so we merge successive frames (deduplicated into a
    /// voxel grid) as the user pans around the food — building a dense, multi-view
    /// cloud that captures both sides and the full footprint.
    private var accumulator: [VoxelKey: ColoredPoint] = [:]
    private let accumulationVoxelSize: Float = 0.004  // 4 mm
    private let maxAccumulatedPoints = 300_000
    private var frameCounter = 0

    /// Scene-reconstruction mesh anchors collected across the scan. ARKit refines
    /// these as the user pans; keeping the latest per anchor (rather than reading
    /// only the capture-instant frame) yields the densest, most complete mesh.
    private var meshAnchors: [UUID: ARMeshAnchor] = [:]

    /// Secondary viewpoints for visual-hull carving: the latest top-down and
    /// secondary (side or 45° oblique) snapshots, refreshed sparingly (image
    /// conversion isn't free). Later snapshots replace earlier ones — tracking
    /// is better by then.
    private var topKeyframe: ViewKeyframe?
    private var sideKeyframe: ViewKeyframe?

    /// Viewpoint classification bands for the two keyframes. Set from the main
    /// thread before `startSession`, read on the processing queue afterward —
    /// same pattern as `delegate`.
    var viewpointBands = ScanQuality.quick.keyframeBands
    private var lastTopKeyframeAt = -1000
    private var lastSideKeyframeAt = -1000
    private let keyframeRefreshInterval = 20  // processed frames (~7 s at ~3 Hz)

    /// Flashlight mode. The torch is one LED shared by the back cameras, so it
    /// is driven through the capture device ARKit itself runs. All torch state
    /// lives on `torchQueue`; the torch is lit only while a scan session is
    /// running, so it can never outlive the scan screen.
    private let torchQueue = DispatchQueue(label: "com.vizweight.torch", qos: .userInitiated)
    private var torchMode: TorchMode = .off
    private var torchSessionLive = false
    /// Auto mode's decision for this scan: nil while still measuring, true =
    /// too dark, torch on. Made once and held until the next scan (or a switch
    /// back into Auto): once lit, the torch's own light reads as a bright
    /// scene, so re-judging would flicker — and a scan whose lighting changes
    /// halfway gives keyframes that disagree in colour.
    private var autoDark: Bool?
    /// The decision is made and, if it lit the torch, the light has settled.
    private var autoReady = false
    /// Auto-mode brightness samples this judgement: all of them (warm-up
    /// included), and the sum/count of the valid post-warm-up readings.
    private var ambientSamples = 0
    private var ambientSum: Float = 0
    private var ambientCount = 0
    /// Bumped on every reset so a pending settle timer from an older
    /// judgement cannot mark a newer one ready.
    private var autoGeneration = 0
    /// Last value sent through `didUpdateTorchState`.
    private var reportedState = TorchState()
    /// Delegate-queue frame counter that paces torch re-checks and auto-mode
    /// brightness samples.
    private var torchFrameCounter = 0
    /// Delegate queue: set by `startSession`, consumed by the first frame of
    /// the scan, which is the first moment ARKit's capture is running.
    private var torchKickPending = false

    /// ARKit light-estimate ambient intensity (lumens; ~1000 is neutral indoor
    /// light) below which auto mode lights the torch. Starting value — tune it
    /// on device: each auto decision logs "[Torch] auto: ambient …".
    static let autoTorchThreshold: Float = 300
    /// Brightness samples run at ~10 Hz (every 6th ARKit frame at ~60 fps).
    /// The first few are skipped while auto-exposure settles; the decision is
    /// the mean of the next ~0.8 s, so a passing shadow (a hand over the lens)
    /// cannot decide it alone. Whole judgement ≈ 1.3 s.
    private static let autoSampleEveryFrames = 6
    private static let autoWarmupSamples = 5
    private static let autoMeasureSamples = 8
    /// After Auto lights the torch, how long the LED ramp and auto-exposure
    /// get before the scan counts as ready to capture.
    private static let autoLightSettle: TimeInterval = 0.5

    var isLiDARSupported: Bool {
        DeviceSupport.hasLiDAR
    }

    /// Pass an existing session (e.g. from ARSCNView) so the same session drives
    /// both the camera display and LiDAR depth processing. If nil, creates a new session.
    func startSession(using externalSession: ARSession? = nil) {
        guard isLiDARSupported else { return }

        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]
        config.planeDetection = [.horizontal]
        // Already the default; explicit because flashlight auto mode reads
        // `frame.lightEstimate` and silently never fires without it.
        config.isLightEstimationEnabled = true

        let targetSession = externalSession ?? ARSession()
        targetSession.delegate = self
        targetSession.run(config, options: [.resetTracking, .removeExistingAnchors])
        self.session = targetSession
        isCapturing = true
        // The torch is NOT lit here: run() returns before ARKit's capture
        // session is up, and starting that session turns off a torch lit
        // beforehand — the LED would blink on, off, then on again. The first
        // delivered frame lights it instead (`torchKickPending`). Each scan
        // judges its own lighting in auto mode.
        torchQueue.async {
            self.torchSessionLive = true
            self.resetAutoTorch()
        }
        torchKickPending = true
        torchFrameCounter = 0
        print("[Mesh] startSession: external=\(externalSession != nil), config.sceneReconstruction=\(config.sceneReconstruction == .mesh ? "mesh" : "none"), supportsMesh=\(ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh))")

        // Fresh scan: discard any cloud accumulated from a previous session.
        // On the processing queue so it serializes with in-flight frames.
        processingQueue.async {
            self.accumulator.removeAll(keepingCapacity: true)
            self.meshAnchors.removeAll(keepingCapacity: true)
            self.detectedPlaneY = nil
            self.processedFrameCount = 0
            self.topKeyframe = nil
            self.sideKeyframe = nil
            self.lastTopKeyframeAt = -1000
            self.lastSideKeyframeAt = -1000
        }
        frameCounter = 0
    }

    func stopSession() {
        // Synchronous so the torch is dark before the scan screen goes away.
        // torchQueue never waits on the main thread, so this cannot deadlock.
        // The Auto reset drops this scan's decision (and any pending settle
        // timer), so a restarted scan — e.g. a cancelled sheet swipe — never
        // shows the old scan's "ready".
        torchQueue.sync {
            self.torchSessionLive = false
            self.resetAutoTorch()
            self.syncTorch()
        }
        session?.pause()
        isCapturing = false
    }

    // MARK: - Flashlight

    /// The capture device ARKit runs for its primary (wide) camera, which owns
    /// the torch. Falls back to the default back wide camera — the same LED —
    /// if ARKit does not expose its device.
    private static var torchDevice: AVCaptureDevice? {
        ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera
            ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
    }

    /// Whether this device has a torch at all. Fixed hardware, so read once.
    static let isTorchSupported: Bool = torchDevice?.hasTorch ?? false

    /// Sets the flashlight mode. Takes effect immediately while a scan is
    /// running, otherwise when the next one starts.
    func setTorchMode(_ mode: TorchMode) {
        torchQueue.async {
            guard mode != self.torchMode else { return }
            let wasLitMidScan = self.torchSessionLive && self.torchMode == .on
            self.torchMode = mode
            if mode == .auto {
                self.resetAutoTorch()
                // On → Auto mid-scan keeps the light: the user already judged
                // this scan dark, a lit torch makes the room unmeasurable, and
                // going dark halfway is the mixed lighting Auto avoids. Off →
                // Auto (or Auto before a scan) starts a fresh judgement.
                if wasLitMidScan {
                    self.autoDark = true
                    self.autoReady = true
                }
            }
            self.syncTorch()
        }
    }

    private func resetAutoTorch() {
        dispatchPrecondition(condition: .onQueue(torchQueue))
        autoDark = nil
        autoReady = false
        ambientSamples = 0
        ambientSum = 0
        ambientCount = 0
        autoGeneration += 1
    }

    /// Auto mode: one brightness sample (ARKit ambient intensity, lumens; nil
    /// when the frame carried no light estimate).
    private func feedAmbient(_ lumens: Float?) {
        dispatchPrecondition(condition: .onQueue(torchQueue))
        guard torchMode == .auto, torchSessionLive, autoDark == nil else { return }
        ambientSamples += 1
        guard ambientSamples > Self.autoWarmupSamples else { return }
        if let lumens {
            ambientSum += lumens
            ambientCount += 1
        }
        guard ambientSamples >= Self.autoWarmupSamples + Self.autoMeasureSamples else { return }

        // No readings at all (light estimation unavailable): decide "not
        // dark" rather than hold the capture button forever.
        let mean = ambientCount > 0 ? ambientSum / Float(ambientCount) : .infinity
        let dark = mean < Self.autoTorchThreshold
        autoDark = dark
        print("[Torch] auto: ambient \(ambientCount > 0 ? "\(Int(mean)) lm" : "unavailable") (lights below \(Int(Self.autoTorchThreshold))) — torch \(dark ? "on" : "off") for this scan")
        guard dark else {
            autoReady = true
            syncTorch()
            return
        }
        syncTorch()
        let generation = autoGeneration
        torchQueue.asyncAfter(deadline: .now() + Self.autoLightSettle) {
            guard generation == self.autoGeneration else { return }
            self.autoReady = true
            self.syncTorch()
        }
    }

    /// Brings the torch in line with the mode, the auto decision and whether
    /// a scan is running, and reports the result to the scan screen. Called on
    /// every change and re-called ~2×/s while scanning, because the torch can
    /// drop out mid-scan without our asking: ARKit reconfiguring its device, a
    /// session interruption (call, Control Center, backgrounding), or a
    /// thermal shutoff. While the system holds it off `isTorchAvailable` is
    /// false and we wait; it relights once the device allows it again.
    private func syncTorch() {
        dispatchPrecondition(condition: .onQueue(torchQueue))
        let wantOn = torchSessionLive && (torchMode == .on || (torchMode == .auto && autoDark == true))
        let state = TorchState(lit: wantOn, autoReady: torchSessionLive && torchMode == .auto && autoReady)
        if state != reportedState {
            reportedState = state
            DispatchQueue.main.async { self.delegate?.didUpdateTorchState(state) }
        }
        guard let device = Self.torchDevice, device.hasTorch else { return }
        if wantOn {
            guard device.isTorchAvailable,
                  device.torchMode != .on || !device.isTorchActive else { return }
        } else {
            guard device.torchMode != .off else { return }
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if wantOn {
                try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
            } else {
                device.torchMode = .off
            }
            print("[Torch] \(wantOn ? "on" : "off")")
        } catch {
            print("[Torch] turning \(wantOn ? "on" : "off") failed: \(error.localizedDescription)")
        }
    }

    /// Manually stores the CURRENT frame as the top or secondary carve keyframe.
    /// The stepwise capture flow calls this on each step button, guaranteeing a
    /// keyframe at the user's chosen pose even when the auto band-latch never
    /// fires (hand jitter at a band edge). Image conversion happens here, before
    /// the queue hop, so the queued closure never retains an ARFrame.
    func captureKeyframeNow(top: Bool) {
        guard let frame = session?.currentFrame else { return }
        let image = pixelBufferToUIImage(frame.capturedImage)
        let keyframe = ViewKeyframe(image: image, camera: frame.camera, imageSize: image.size)
        processingQueue.async {
            if top {
                self.topKeyframe = keyframe
                self.lastTopKeyframeAt = self.processedFrameCount
            } else {
                self.sideKeyframe = keyframe
                self.lastSideKeyframeAt = self.processedFrameCount
            }
        }
    }

    func captureCurrentFrame() {
        guard let frame = session?.currentFrame else { return }
        let meshNow = frame.anchors.filter { $0 is ARMeshAnchor }.count
        let planesNow = frame.anchors.filter { $0 is ARPlaneAnchor }.count
        print("[Mesh] capture: supportsMesh=\(ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)), currentFrame anchors total=\(frame.anchors.count) mesh=\(meshNow) plane=\(planesNow)")
        // Captures are never dropped — they queue behind any in-flight frame.
        processingQueue.async {
            self.processFrame(frame, forCapture: true)
        }
    }

    private var processedFrameCount = 0

    private func processFrame(_ frame: ARFrame, forCapture: Bool) {
        guard let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth else { return }

        let frameCloud = buildPointCloud(from: frame, depthData: depthData)
        accumulate(frameCloud.points)
        processedFrameCount += 1

        // Keyframes for visual-hull carving. Camera forward's Y component
        // classifies the viewpoint; the bands come from the scan mode (top +
        // shallow side, or top + 45° oblique). Refresh sparingly — converting
        // the pixel buffer to UIImage costs ~10–20 ms.
        let fwdY = -frame.camera.transform.columns.2.y
        if viewpointBands.isTop(fwdY), processedFrameCount - lastTopKeyframeAt >= keyframeRefreshInterval {
            let image = pixelBufferToUIImage(frame.capturedImage)
            topKeyframe = ViewKeyframe(image: image, camera: frame.camera, imageSize: image.size)
            lastTopKeyframeAt = processedFrameCount
        } else if viewpointBands.isSecondary(fwdY), processedFrameCount - lastSideKeyframeAt >= keyframeRefreshInterval {
            let image = pixelBufferToUIImage(frame.capturedImage)
            sideKeyframe = ViewKeyframe(image: image, camera: frame.camera, imageSize: image.size)
            lastSideKeyframeAt = processedFrameCount
        }
        // Building the preview cloud copies the whole accumulator (up to 300k
        // points) and ships it to the main thread for the Metal view. At ~7 Hz
        // that pressure stalls the main thread during UI transitions; ~2 Hz is
        // indistinguishable to the eye. Captures always get a fresh cloud.
        let wantPreview = forCapture || processedFrameCount % 3 == 0
        guard wantPreview else {
            let forwardY = -frame.camera.transform.columns.2.y
            DispatchQueue.main.async { self.delegate?.didUpdateCameraForwardY(forwardY) }
            return
        }
        let cloud = PointCloud(points: Array(accumulator.values))

        // Camera forward is -Z of its world transform; its Y component tells us
        // whether the user is looking down (top view) or across (side view).
        let forwardY = -frame.camera.transform.columns.2.y

        // Everything needed from the ARFrame is extracted HERE, before the main
        // dispatch. The closure below must not reference `frame`: a closure
        // captures a variable if it appears anywhere in the body (even a branch
        // that doesn't run), and queued closures each retaining an ARFrame is
        // exactly the "delegate is retaining N ARFrames" starvation that made
        // ARKit throttle the camera and degrade tracking mid-scan.
        var captured: CapturedFrame? = nil
        if forCapture {
            let image = pixelBufferToUIImage(frame.capturedImage)
            // Union the capture-instant anchors with everything collected over
            // the scan, so a late or dropped frame.anchors can't lose the mesh.
            var anchorsByID: [UUID: ARMeshAnchor] = meshAnchors
            for case let m as ARMeshAnchor in frame.anchors { anchorsByID[m.identifier] = m }
            let meshAnchorList = Array(anchorsByID.values)
            let mesh = Self.extractMeshTriangles(from: meshAnchorList)
            let keyframes = [topKeyframe, sideKeyframe].compactMap { $0 }
            print("[Carve] capture with \(keyframes.count) keyframe(s) (top \(topKeyframe != nil ? "✓" : "–"), 2nd \(sideKeyframe != nil ? "✓" : "–"))")
            captured = CapturedFrame(pointCloud: cloud, rgbImage: image, camera: frame.camera, meshTriangles: mesh, meshAnchorCount: meshAnchorList.count, keyframes: keyframes)
        }

        DispatchQueue.main.async {
            self.delegate?.didUpdateCameraForwardY(forwardY)
            self.delegate?.didUpdatePointCloud(cloud)
            if let captured {
                self.delegate?.didCaptureFrame(captured)
            }
        }
    }

    /// Merges a frame's world-space points into the voxel accumulator. Last write
    /// wins per voxel, so colour/position track the most recent observation while
    /// the grid keeps the cloud bounded regardless of scan duration.
    private func accumulate(_ points: [ColoredPoint]) {
        let size = accumulationVoxelSize
        for p in points {
            let key = VoxelKey(p.position, size: size)
            if accumulator[key] == nil && accumulator.count >= maxAccumulatedPoints { continue }
            accumulator[key] = p
        }
    }

    private func buildPointCloud(from frame: ARFrame, depthData: ARDepthData) -> PointCloud {
        let depthMap = depthData.depthMap
        let width = CVPixelBufferGetWidth(depthMap)
        let height = CVPixelBufferGetHeight(depthMap)

        CVPixelBufferLockBaseAddress(depthMap, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(depthMap, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(depthMap) else { return PointCloud() }
        let pixelFormat = CVPixelBufferGetPixelFormatType(depthMap)
        let isFloat16 = (pixelFormat == kCVPixelFormatType_DepthFloat16 || pixelFormat == kCVPixelFormatType_DisparityFloat16)
        let depths16 = isFloat16 ? base.bindMemory(to: Float16.self, capacity: width * height) : nil
        let depths32 = isFloat16 ? nil : base.bindMemory(to: Float32.self, capacity: width * height)

        func depthAt(_ i: Int) -> Float {
            if isFloat16, let d16 = depths16 { return Float(d16[i]) }
            if let d32 = depths32 { return d32[i] }
            return 0
        }

        let intrinsics = frame.camera.intrinsics
        let fx = intrinsics[0][0]
        let fy = intrinsics[1][1]
        let cx = intrinsics[2][0]
        let cy = intrinsics[2][1]

        // Camera→world transform. Without it, points stay in camera space and the
        // gravity (+Y up) assumption of HeightMapVolume / table detection breaks,
        // so integrated volumes collapse toward zero.
        let camToWorld = frame.camera.transform

        let imageBuffer = frame.capturedImage
        CVPixelBufferLockBaseAddress(imageBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(imageBuffer, .readOnly) }

        let imageWidth = CVPixelBufferGetWidth(imageBuffer)
        let imageHeight = CVPixelBufferGetHeight(imageBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(imageBuffer)
        let imageBase = CVPixelBufferGetBaseAddress(imageBuffer)

        var points: [ColoredPoint] = []
        points.reserveCapacity(width * height / 4)

        let step = 2
        for row in Swift.stride(from: 0, to: height, by: step) {
            for col in Swift.stride(from: 0, to: width, by: step) {
                let d = depthAt(row * width + col)
                // Close-range working volume only: food is scanned at arm's
                // length (≤ ~0.5 m). The old 1.2 m clip admitted the floor and
                // half the room; on a real scan that background filled the
                // 300k-voxel accumulator before the food was even framed, so
                // food points were dropped and one item segmented to 0 points.
                guard d > 0.05 && d < 0.8 else { continue }

                let scaleX = Float(imageWidth) / Float(width)
                let scaleY = Float(imageHeight) / Float(height)

                let x3d = (Float(col) - cx / scaleX) / (fx / scaleX) * d
                let y3d = (Float(row) - cy / scaleY) / (fy / scaleY) * d
                // ARKit camera local space: +X right, +Y up, -Z forward. Image rows
                // grow downward, so negate y. Then lift into world space (gravity +Y).
                let local = SIMD4<Float>(x3d, -y3d, -d, 1)
                let world = camToWorld * local
                let position = SIMD3<Float>(world.x, world.y, world.z)

                let imgCol = min(Int(Float(col) * scaleX), imageWidth - 1)
                let imgRow = min(Int(Float(row) * scaleY), imageHeight - 1)

                var color = SIMD3<Float>(0.5, 0.8, 0.5)
                if let imgBase = imageBase {
                    let pixel = imgBase.advanced(by: imgRow * bytesPerRow + imgCol * 4)
                    let bytes = pixel.bindMemory(to: UInt8.self, capacity: 4)
                    color = SIMD3<Float>(
                        Float(bytes[0]) / 255.0,
                        Float(bytes[1]) / 255.0,
                        Float(bytes[2]) / 255.0
                    )
                }

                points.append(ColoredPoint(position: position, color: color))
            }
        }

        if detectedPlaneY == nil {
            detectedPlaneY = estimatePlaneY(from: points)
            if let py = detectedPlaneY {
                DispatchQueue.main.async {
                    self.delegate?.didDetectTablePlane(at: py)
                }
            }
        }

        let filteredPoints: [ColoredPoint]
        if let planeY = detectedPlaneY {
            filteredPoints = points.filter { abs($0.position.y - planeY) > 0.005 }
        } else {
            filteredPoints = points
        }

        return PointCloud(points: filteredPoints)
    }

    private func estimatePlaneY(from points: [ColoredPoint]) -> Float? {
        guard points.count > 100 else { return nil }
        // World +Y is up, so the table/plate sits at the low end of Y. Use a low
        // percentile (not 75th) to land on the surface food rests on.
        let ys = points.map { $0.position.y }.sorted()
        return ys[ys.count * 15 / 100]
    }

    /// Flattens ARKit scene-reconstruction anchors into world-space triangles.
    ///
    /// Each `ARMeshAnchor` holds a chunk of mesh in its own local frame; vertices
    /// are lifted to world space by the anchor transform so all chunks share the
    /// gravity-aligned coordinate system the volume estimator integrates in.
    /// Done once at capture (not per frame) since reading the Metal buffers and
    /// transforming every vertex is costly.
    static func extractMeshTriangles(from anchors: [ARMeshAnchor]) -> [MeshTriangle] {
        var triangles: [MeshTriangle] = []
        for anchor in anchors {
            let geometry = anchor.geometry
            let vertices = geometry.vertices
            let faces = geometry.faces
            let transform = anchor.transform

            let vertexBuffer = vertices.buffer.contents()
            let faceBuffer = faces.buffer.contents()
            let bytesPerIndex = faces.bytesPerIndex

            func worldVertex(_ index: Int) -> SIMD3<Float> {
                let ptr = vertexBuffer.advanced(by: vertices.offset + vertices.stride * index)
                let local = ptr.assumingMemoryBound(to: (Float, Float, Float).self).pointee
                let world = transform * SIMD4<Float>(local.0, local.1, local.2, 1)
                return SIMD3<Float>(world.x, world.y, world.z)
            }

            func faceIndex(_ i: Int) -> Int {
                let ptr = faceBuffer.advanced(by: i * bytesPerIndex)
                if bytesPerIndex == 2 {
                    return Int(ptr.assumingMemoryBound(to: UInt16.self).pointee)
                }
                return Int(ptr.assumingMemoryBound(to: UInt32.self).pointee)
            }

            // Scene reconstruction always triangulates (3 indices per primitive).
            triangles.reserveCapacity(triangles.count + faces.count)
            for f in 0..<faces.count {
                let base = f * 3
                triangles.append(MeshTriangle(
                    a: worldVertex(faceIndex(base)),
                    b: worldVertex(faceIndex(base + 1)),
                    c: worldVertex(faceIndex(base + 2))
                ))
            }
        }
        return triangles
    }

    private func pixelBufferToUIImage(_ buffer: CVPixelBuffer) -> UIImage {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            return UIImage()
        }
        return UIImage(cgImage: cgImage)
    }
}

/// Quantises a world-space position to a fixed grid so repeated observations of
/// the same surface from different frames collapse to one accumulated point.
private struct VoxelKey: Hashable {
    let x: Int
    let y: Int
    let z: Int

    init(_ p: SIMD3<Float>, size: Float) {
        x = Int((p.x / size).rounded())
        y = Int((p.y / size).rounded())
        z = Int((p.z / size).rounded())
    }
}

extension LiDARCaptureService: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard isCapturing else { return }
        // Flashlight upkeep, before the tracking gate so the torch lights
        // during initialization too — when low-light tracking needs it most.
        // ARKit delivers ~60 fps: auto-mode brightness samples at ~10 Hz,
        // torch re-assert at ~2 Hz. Only a Float crosses the queue hop, never
        // the ARFrame.
        torchFrameCounter += 1
        if torchFrameCounter % Self.autoSampleEveryFrames == 0 {
            let lumens = frame.lightEstimate.map { Float($0.ambientIntensity) }
            torchQueue.async { self.feedAmbient(lumens) }
        }
        if torchKickPending || torchFrameCounter % 30 == 0 {
            torchKickPending = false
            torchQueue.async { self.syncTorch() }
        }
        // Only accumulate while world tracking is nominal. Before VIO
        // initializes (and during relocalization) ARKit's world frame drifts, so
        // points from those frames land in wrong world coordinates — merging
        // them smears the cloud along the camera path, elongating the footprint
        // and corrupting every volume estimate. The scan-coverage gate keeps the
        // capture button locked until enough good frames accumulate, so this
        // just makes the user wait out the first second of initialization.
        guard case .normal = frame.camera.trackingState else { return }
        // Accumulate every 3rd frame (~7 Hz): dense enough to build coverage as the
        // user pans, light enough to keep the scanning UI responsive.
        frameCounter += 1
        guard frameCounter % 3 == 0 else { return }
        // Hand off to the processing queue; drop the frame when the previous
        // one is still being processed so the delegate thread never blocks.
        guard processingGate.wait(timeout: .now()) == .success else { return }
        processingQueue.async {
            self.processFrame(frame, forCapture: false)
            self.processingGate.signal()
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        processingQueue.async {
            self.collectMeshAnchors(anchors)
            for anchor in anchors {
                guard let planeAnchor = anchor as? ARPlaneAnchor,
                      planeAnchor.alignment == .horizontal else { continue }
                let planeY = planeAnchor.transform.columns.3.y
                if self.detectedPlaneY == nil {
                    self.detectedPlaneY = planeY
                    DispatchQueue.main.async {
                        self.delegate?.didDetectTablePlane(at: planeY)
                    }
                }
            }
        }
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        processingQueue.async {
            self.collectMeshAnchors(anchors)
        }
    }

    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        processingQueue.async {
            for case let m as ARMeshAnchor in anchors { self.meshAnchors[m.identifier] = nil }
        }
    }

    private func collectMeshAnchors(_ anchors: [ARAnchor]) {
        let before = meshAnchors.count
        for case let m as ARMeshAnchor in anchors { meshAnchors[m.identifier] = m }
        if meshAnchors.count != before {
            print("[Mesh] delegate: now \(meshAnchors.count) mesh anchors (+\(meshAnchors.count - before))")
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.delegate?.didFailWithError(error)
        }
    }
}
