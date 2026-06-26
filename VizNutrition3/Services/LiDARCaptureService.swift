import ARKit
import UIKit
import simd

protocol LiDARCaptureDelegate: AnyObject {
    func didUpdatePointCloud(_ cloud: PointCloud)
    func didCaptureFrame(_ frame: CapturedFrame)
    func didDetectTablePlane(at y: Float)
    func didFailWithError(_ error: Error)
}

final class LiDARCaptureService: NSObject {
    weak var delegate: LiDARCaptureDelegate?

    private var session: ARSession?
    private var isCapturing = false
    private var detectedPlaneY: Float? = nil

    var isLiDARSupported: Bool {
        ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)
    }

    /// Pass an existing session (e.g. from ARSCNView) so the same session drives
    /// both the camera display and LiDAR depth processing. If nil, creates a new session.
    func startSession(using externalSession: ARSession? = nil) {
        guard isLiDARSupported else { return }

        let config = ARWorldTrackingConfiguration()
        config.sceneReconstruction = .mesh
        config.frameSemantics = [.sceneDepth, .smoothedSceneDepth]
        config.planeDetection = [.horizontal]

        let targetSession = externalSession ?? ARSession()
        targetSession.delegate = self
        targetSession.run(config, options: [.resetTracking, .removeExistingAnchors])
        self.session = targetSession
        isCapturing = true
    }

    func stopSession() {
        session?.pause()
        isCapturing = false
    }

    func captureCurrentFrame() {
        guard let frame = session?.currentFrame else { return }
        processFrame(frame, forCapture: true)
    }

    private func processFrame(_ frame: ARFrame, forCapture: Bool) {
        guard let depthData = frame.smoothedSceneDepth ?? frame.sceneDepth else { return }

        let cloud = buildPointCloud(from: frame, depthData: depthData)

        DispatchQueue.main.async {
            self.delegate?.didUpdatePointCloud(cloud)

            if forCapture {
                let image = self.pixelBufferToUIImage(frame.capturedImage)
                let captured = CapturedFrame(pointCloud: cloud, rgbImage: image, camera: frame.camera)
                self.delegate?.didCaptureFrame(captured)
            }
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
                guard d > 0.05 && d < 3.0 else { continue }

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

    private func pixelBufferToUIImage(_ buffer: CVPixelBuffer) -> UIImage {
        let ciImage = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else {
            return UIImage()
        }
        return UIImage(cgImage: cgImage)
    }
}

extension LiDARCaptureService: ARSessionDelegate {
    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard isCapturing else { return }
        let now = Date()
        if Int(now.timeIntervalSince1970 * 10) % 3 == 0 {
            processFrame(frame, forCapture: false)
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for anchor in anchors {
            guard let planeAnchor = anchor as? ARPlaneAnchor,
                  planeAnchor.alignment == .horizontal else { continue }
            let planeY = planeAnchor.transform.columns.3.y
            if detectedPlaneY == nil {
                detectedPlaneY = planeY
                DispatchQueue.main.async {
                    self.delegate?.didDetectTablePlane(at: planeY)
                }
            }
        }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        DispatchQueue.main.async {
            self.delegate?.didFailWithError(error)
        }
    }
}
