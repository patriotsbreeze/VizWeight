import Foundation
import simd
import ARKit

struct PointCloud {
    var points: [ColoredPoint]
    var captureTime: Date

    init(points: [ColoredPoint] = [], captureTime: Date = .now) {
        self.points = points
        self.captureTime = captureTime
    }

    var count: Int { points.count }

    var boundingBox: (min: SIMD3<Float>, max: SIMD3<Float>) {
        guard !points.isEmpty else { return (.zero, .zero) }
        var minP = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var maxP = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)
        for p in points {
            minP = simd_min(minP, p.position)
            maxP = simd_max(maxP, p.position)
        }
        return (minP, maxP)
    }

    func subset(within normalizedRect: CGRect, imageSize: CGSize, camera: ARCamera?) -> PointCloud {
        guard let camera else {
            return self
        }
        let filteredPoints = points.filter { p in
            let projected = camera.projectPoint(p.position, orientation: .portrait, viewportSize: imageSize)
            let nx = projected.x / imageSize.width
            let ny = projected.y / imageSize.height
            return normalizedRect.contains(CGPoint(x: CGFloat(nx), y: CGFloat(ny)))
        }
        return PointCloud(points: filteredPoints, captureTime: captureTime)
    }

    func removingPlane(at planeY: Float, tolerance: Float = 0.005) -> PointCloud {
        let filtered = points.filter { abs($0.position.y - planeY) > tolerance }
        return PointCloud(points: filtered, captureTime: captureTime)
    }
}

struct ColoredPoint {
    var position: SIMD3<Float>
    var color: SIMD3<Float>

    init(position: SIMD3<Float>, color: SIMD3<Float> = .one) {
        self.position = position
        self.color = color
    }
}

struct CapturedFrame {
    let pointCloud: PointCloud
    let rgbImage: UIImage
    let camera: ARCamera?
    let timestamp: Date

    init(pointCloud: PointCloud, rgbImage: UIImage, camera: ARCamera? = nil) {
        self.pointCloud = pointCloud
        self.rgbImage = rgbImage
        self.camera = camera
        self.timestamp = Date()
    }
}
