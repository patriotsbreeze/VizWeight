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

        // Fresh scan: discard any cloud accumulated from a previous session.
        accumulator.removeAll(keepingCapacity: true)
        detectedPlaneY = nil
        frameCounter = 0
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

        let frameCloud = buildPointCloud(from: frame, depthData: depthData)
        accumulate(frameCloud.points)
        let cloud = PointCloud(points: Array(accumulator.values))

        DispatchQueue.main.async {
            self.delegate?.didUpdatePointCloud(cloud)

            if forCapture {
                let image = self.pixelBufferToUIImage(frame.capturedImage)
                let mesh = Self.extractMeshTriangles(from: frame.anchors)
                let captured = CapturedFrame(pointCloud: cloud, rgbImage: image, camera: frame.camera, meshTriangles: mesh)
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
                // Close-range working volume only: food is scanned at arm's length,
                // so clip distant returns (walls/floor metres away) that would
                // otherwise flood the accumulated cloud and pollute segmentation.
                guard d > 0.05 && d < 1.2 else { continue }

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
    static func extractMeshTriangles(from anchors: [ARAnchor]) -> [MeshTriangle] {
        var triangles: [MeshTriangle] = []
        for case let anchor as ARMeshAnchor in anchors {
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
        // Accumulate every 3rd frame (~7 Hz): dense enough to build coverage as the
        // user pans, light enough to keep the scanning UI responsive.
        frameCounter += 1
        if frameCounter % 3 == 0 {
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
