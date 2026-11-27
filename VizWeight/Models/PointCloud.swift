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

    /// Points whose image projection falls inside the detector's region. With a
    /// `mask`, membership is per-pixel (subject-lifted silhouette) — table and
    /// plate pixels inside the rectangular bbox never enter the segment. Without
    /// one, falls back to the rectangle.
    func subset(within normalizedRect: CGRect, imageSize: CGSize, camera: ARCamera?, mask: SegmentMask? = nil) -> PointCloud {
        guard let camera else {
            return self
        }

        // Points whose projection lands inside the detector's 2D box. This is a
        // view frustum, so it also contains whatever sits *behind* the food along
        // the same rays (table, far wall) — culled by depth banding below.
        //
        // Orientation MUST be .landscapeRight: the image sent to the detector is
        // the raw sensor pixel buffer (landscape, no rotation applied), so its
        // bounding boxes live in sensor coordinates. Projecting with .portrait
        // into that landscape viewport rotates the coords — boxes then select a
        // wrong diagonal slice of the cloud (a real scan segmented a 6000-point
        // table strip as "peach" and only 300 of 80k points as "mango").
        var inBox: [ColoredPoint] = []
        var distances: [Float] = []
        let t = camera.transform.columns.3
        let camPos = SIMD3<Float>(t.x, t.y, t.z)
        for p in points {
            let projected = camera.projectPoint(p.position, orientation: .landscapeRight, viewportSize: imageSize)
            let nx = projected.x / imageSize.width
            let ny = projected.y / imageSize.height
            let inside: Bool
            if let mask {
                inside = mask.contains(nx: nx, ny: ny)
            } else {
                inside = normalizedRect.contains(CGPoint(x: nx, y: ny))
            }
            if inside {
                inBox.append(p)
                distances.append(simd_distance(p.position, camPos))
            }
        }

        guard inBox.count >= 8 else {
            return PointCloud(points: inBox, captureTime: captureTime)
        }

        // Depth banding: the food is the nearest surface filling the box. Keep a
        // shallow band in front and drop everything deeper (background captured
        // through the same frustum), so a wall behind the item can't balloon it.
        // 0.20 m: single food items span well under this; the old 0.30 m band
        // admitted a large table swath behind the food from oblique views,
        // which segment cleanup then had to fight point by point.
        let sorted = distances.sorted()
        let nearDistance = sorted[max(0, Int(Double(sorted.count) * 0.05))]
        let depthBand: Float = 0.20
        let filteredPoints = zip(inBox, distances)
            .filter { $0.1 <= nearDistance + depthBand }
            .map { $0.0 }
        return PointCloud(points: filteredPoints, captureTime: captureTime)
    }

    /// Visual-hull carving: keeps only points that fall inside the foreground
    /// silhouette of EVERY view that can see them. A misregistered shell point
    /// (SLAM drift between the top and side passes) projects inside the food's
    /// silhouette from the view it was captured in, but from a second angle it
    /// lands on background — so two silhouettes remove what one cannot. Points
    /// a view can't see (outside its frame, or behind the camera) are not
    /// judged by that view. If carving would gut the cloud (one bad Vision
    /// mask), the original is returned untouched.
    func carved(by views: [CarveView]) -> PointCloud {
        guard !views.isEmpty, points.count >= 30 else { return self }

        let kept = points.filter { p in
            for view in views {
                // Skip views the point is behind.
                let t = view.camera.transform.columns.3
                let camPos = SIMD3<Float>(t.x, t.y, t.z)
                let c2 = view.camera.transform.columns.2
                let forward = -SIMD3<Float>(c2.x, c2.y, c2.z)
                guard simd_dot(p.position - camPos, forward) > 0.05 else { continue }

                let projected = view.camera.projectPoint(p.position, orientation: .landscapeRight, viewportSize: view.imageSize)
                let nx = projected.x / view.imageSize.width
                let ny = projected.y / view.imageSize.height
                guard nx >= 0, nx < 1, ny >= 0, ny < 1 else { continue }  // not visible

                if !view.mask.contains(nx: nx, ny: ny) { return false }
            }
            return true
        }

        // Safety: a single bad mask must not delete the segment.
        guard kept.count >= max(30, points.count / 10) else { return self }
        return PointCloud(points: kept, captureTime: captureTime)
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

    /// Keeps only points below a horizontal plane. Combined with `keepingAbove`
    /// this bounds the scene to a height band just above the table, dropping tall
    /// background (walls, people) that the table-plane filter alone keeps.
    func keepingBelow(planeY: Float) -> PointCloud {
        let filtered = points.filter { $0.position.y < planeY }
        return PointCloud(points: filtered, captureTime: captureTime)
    }

    /// Drops stray points sitting far above the food's bulk — a hand, an arm, the
    /// edge of a taller neighbour caught in the segment — that otherwise push the
    /// measured "top" of a 3 cm tomato up to 9 cm and inflate every volume
    /// estimate. The cutoff is relative to the cluster's own height distribution
    /// (a high percentile plus a margin), so a genuinely tall food keeps all its
    /// points while isolated fliers above the body are removed.
    func trimmingTopOutliers(baseY: Float, percentile: Double = 0.9, margin: Float = 0.02) -> PointCloud {
        guard points.count >= 8 else { return self }
        let heights = points.map { $0.position.y - baseY }.sorted()
        let idx = min(max(Int(Double(heights.count - 1) * percentile), 0), heights.count - 1)
        let cutoff = baseY + heights[idx] + margin
        let filtered = points.filter { $0.position.y <= cutoff }
        return filtered.count >= 4 ? PointCloud(points: filtered, captureTime: captureTime) : self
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

/// A secondary viewpoint snapshot (image + camera pose) captured mid-scan,
/// used for visual-hull carving: a real food point must fall inside the
/// foreground silhouette from EVERY view that sees it, while a misregistered
/// shell point survives one silhouette but not two from different angles.
struct ViewKeyframe {
    let image: UIImage
    let camera: ARCamera
    let imageSize: CGSize
}

/// One view's carving constraint: dilated foreground mask + the camera that saw it.
struct CarveView {
    let mask: SegmentMask
    let camera: ARCamera
    let imageSize: CGSize
}

struct CapturedFrame {
    let pointCloud: PointCloud
    let rgbImage: UIImage
    let camera: ARCamera?
    let timestamp: Date
    /// World-space triangles from ARKit scene reconstruction at capture time.
    /// Empty when meshing is unavailable; volume then falls back to the point
    /// cloud estimators.
    let meshTriangles: [MeshTriangle]
    /// Number of ARMeshAnchors present at capture — diagnostic for whether scene
    /// reconstruction is actually producing mesh.
    let meshAnchorCount: Int
    /// Secondary viewpoints (typically one top-down, one side) for carving.
    let keyframes: [ViewKeyframe]

    init(pointCloud: PointCloud, rgbImage: UIImage, camera: ARCamera? = nil, meshTriangles: [MeshTriangle] = [], meshAnchorCount: Int = 0, keyframes: [ViewKeyframe] = []) {
        self.pointCloud = pointCloud
        self.rgbImage = rgbImage
        self.camera = camera
        self.meshTriangles = meshTriangles
        self.meshAnchorCount = meshAnchorCount
        self.keyframes = keyframes
        self.timestamp = Date()
    }
}
