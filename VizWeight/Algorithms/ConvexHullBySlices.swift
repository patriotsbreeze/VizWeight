import Foundation
import simd

final class ConvexHullBySlices {
    private let sliceCount: Int

    init(sliceCount: Int = 100) {
        self.sliceCount = sliceCount
    }

    func computeVolume(from cloud: PointCloud) -> Double {
        guard cloud.points.count >= 4 else { return 0 }

        let ys = cloud.points.map { $0.position.y }
        guard let minY = ys.min(), let maxY = ys.max(), maxY > minY else { return 0 }

        let totalHeight = maxY - minY
        let sliceHeight = totalHeight / Float(sliceCount)
        var totalVolume = 0.0
        var filledSlices = 0

        for i in 0..<sliceCount {
            let sliceMinY = minY + Float(i) * sliceHeight
            let sliceMaxY = sliceMinY + sliceHeight
            let sliceMidY = (sliceMinY + sliceMaxY) / 2
            // Half the slice height: the window [mid−h, mid+h] exactly tiles the
            // column with no overlap between adjacent slices, so no point feeds two
            // hulls and boundary cross-sections aren't double-counted.
            let halfThickness = sliceHeight * 0.5

            let slicePoints = cloud.points.filter {
                abs($0.position.y - sliceMidY) <= halfThickness
            }

            guard slicePoints.count >= 3 else { continue }

            let xzPoints = slicePoints.map { CGPoint(x: CGFloat($0.position.x), y: CGFloat($0.position.z)) }
            let hull = grahamScan(xzPoints)
            let area = polygonArea(hull)

            let volumeSlice = area * Double(sliceHeight)
            totalVolume += volumeSlice
            filledSlices += 1
        }

        let volumeCM3 = totalVolume * 1_000_000  // m³ → cm³
        print("[Volume] chbs: \(cloud.points.count) pts, \(filledSlices)/\(sliceCount) slices, height \(String(format: "%.1f", Double(totalHeight) * 100)) cm → \(String(format: "%.1f", volumeCM3)) cm³")
        return volumeCM3
    }

    private func grahamScan(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count >= 3 else { return points }

        var pts = points
        guard let lowestIndex = pts.indices.min(by: { pts[$0].y < pts[$1].y || (pts[$0].y == pts[$1].y && pts[$0].x < pts[$1].x) }) else {
            return pts
        }
        pts.swapAt(0, lowestIndex)
        let pivot = pts[0]

        pts[1...].sort { a, b in
            let angleA = atan2(a.y - pivot.y, a.x - pivot.x)
            let angleB = atan2(b.y - pivot.y, b.x - pivot.x)
            if abs(angleA - angleB) > 1e-10 { return angleA < angleB }
            let distA = hypot(a.x - pivot.x, a.y - pivot.y)
            let distB = hypot(b.x - pivot.x, b.y - pivot.y)
            return distA < distB
        }

        var hull: [CGPoint] = []
        for point in pts {
            while hull.count >= 2 {
                let cross = crossProduct(hull[hull.count - 2], hull[hull.count - 1], point)
                if cross <= 0 {
                    hull.removeLast()
                } else {
                    break
                }
            }
            hull.append(point)
        }

        return hull
    }

    private func crossProduct(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }

    private func polygonArea(_ vertices: [CGPoint]) -> Double {
        guard vertices.count >= 3 else { return 0 }
        var area = 0.0
        let n = vertices.count
        for i in 0..<n {
            let j = (i + 1) % n
            area += Double(vertices[i].x * vertices[j].y)
            area -= Double(vertices[j].x * vertices[i].y)
        }
        return abs(area) / 2.0
    }
}
