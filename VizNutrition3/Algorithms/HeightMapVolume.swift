import Foundation
import simd

/// Solid-volume estimator for food resting on a flat surface.
///
/// LiDAR only captures the *visible* surface of an object — the top and the
/// camera-facing sides — never the bottom or interior. Counting occupied
/// surface voxels therefore measures a hollow shell, not the solid, and badly
/// mis-estimates volume (→ mass → calories).
///
/// This integrates a 2.5D height map instead: the XZ plane (the table) is
/// divided into a grid; for each cell the highest captured point gives the top
/// of the food surface, and the column is integrated straight down to the table
/// plane. Summing `cellArea × height` over occupied cells yields the true solid
/// volume beneath the visible surface — the standard food-on-plate approach.
///
/// Assumes ARKit world coordinates with +Y up (gravity-aligned).
final class HeightMapVolume {
    private let cellSize: Float

    init(cellSize: Float = 0.005) {
        self.cellSize = cellSize
    }

    /// - Parameter baseY: the table surface height to integrate columns down to.
    ///   When nil, a robust low percentile of the cloud's Y is used as a fallback.
    func computeVolume(from cloud: PointCloud, baseY: Float? = nil) -> Double {
        guard cloud.points.count >= 4 else { return 0 }

        // Table contact level: use the detected plane when available, otherwise a
        // robust low percentile of Y that rejects stray points below the surface.
        let baseY = baseY ?? lowPercentileY(cloud.points, percentile: 0.02)

        // Highest point per XZ grid cell = top of the food surface in that column.
        var columnTopY: [CellKey: Float] = [:]
        for point in cloud.points {
            let key = cellKey(for: point.position)
            if let existing = columnTopY[key] {
                if point.position.y > existing { columnTopY[key] = point.position.y }
            } else {
                columnTopY[key] = point.position.y
            }
        }

        let cellArea = Double(cellSize * cellSize)
        var volumeM3 = 0.0
        for (_, topY) in columnTopY {
            let height = Double(max(topY - baseY, 0))
            volumeM3 += cellArea * height
        }

        return volumeM3 * 1_000_000  // m³ → cm³
    }

    private func cellKey(for position: SIMD3<Float>) -> CellKey {
        CellKey(
            x: Int(floor(position.x / cellSize)),
            z: Int(floor(position.z / cellSize))
        )
    }

    private func lowPercentileY(_ points: [ColoredPoint], percentile: Double) -> Float {
        let ys = points.map { $0.position.y }.sorted()
        let idx = min(max(Int(Double(ys.count) * percentile), 0), ys.count - 1)
        return ys[idx]
    }
}

private struct CellKey: Hashable {
    let x: Int
    let z: Int
}
