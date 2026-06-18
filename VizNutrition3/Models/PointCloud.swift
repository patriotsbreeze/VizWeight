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

    /// Keeps only points strictly above a horizontal plane (table/plate removal).
    func keepingAbove(planeY: Float, tolerance: Float = 0.005) -> PointCloud {
        let filtered = points.filter { $0.position.y > planeY + tolerance }
        return PointCloud(points: filtered, captureTime: captureTime)
    }

    /// Returns the largest connected blob in the XZ plane, dropping disconnected
    /// stray points — plate rim, neighbouring food, or shadow noise — that fall
    /// inside a rectangular bounding box but aren't part of the target item.
    /// Connectivity is 8-neighbour over a grid of `cellSize` metres.
    func largestCluster(cellSize: Float = 0.01) -> PointCloud {
        guard points.count >= 4 else { return self }

        func key(_ p: SIMD3<Float>) -> Cell {
            Cell(x: Int(floor(p.x / cellSize)), z: Int(floor(p.z / cellSize)))
        }

        // Group point indices by occupied cell.
        var cellPoints: [Cell: [Int]] = [:]
        for (i, p) in points.enumerated() {
            cellPoints[key(p.position), default: []].append(i)
        }

        // Flood-fill connected components over occupied cells.
        var unvisited = Set(cellPoints.keys)
        var bestComponent: Set<Cell> = []

        while let start = unvisited.first {
            var component: Set<Cell> = []
            var queue = [start]
            unvisited.remove(start)

            while let cell = queue.popLast() {
                component.insert(cell)
                for dx in -1...1 {
                    for dz in -1...1 {
                        let neighbor = Cell(x: cell.x + dx, z: cell.z + dz)
                        if unvisited.contains(neighbor) {
                            unvisited.remove(neighbor)
                            queue.append(neighbor)
                        }
                    }
                }
            }

            // Largest by point count, not cell count (denser blob = real food).
            let componentPointCount = component.reduce(0) { $0 + (cellPoints[$1]?.count ?? 0) }
            let bestPointCount = bestComponent.reduce(0) { $0 + (cellPoints[$1]?.count ?? 0) }
            if componentPointCount > bestPointCount {
                bestComponent = component
            }
        }

        let keptIndices = bestComponent.flatMap { cellPoints[$0] ?? [] }
        return PointCloud(points: keptIndices.map { points[$0] }, captureTime: captureTime)
    }
}

private struct Cell: Hashable {
    let x: Int
    let z: Int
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
