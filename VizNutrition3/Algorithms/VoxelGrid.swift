import Foundation
import simd

final class VoxelGrid {
    private let voxelSize: Float

    init(voxelSize: Float = 0.0005) {
        self.voxelSize = voxelSize
    }

    func computeVolume(from cloud: PointCloud) -> Double {
        guard !cloud.points.isEmpty else { return 0 }

        var occupiedVoxels = Set<VoxelKey>()
        for point in cloud.points {
            let key = voxelKey(for: point.position)
            occupiedVoxels.insert(key)
        }

        let voxelVolume = Double(voxelSize * voxelSize * voxelSize)
        let volumeM3 = Double(occupiedVoxels.count) * voxelVolume
        return volumeM3 * 1_000_000
    }

    private func voxelKey(for position: SIMD3<Float>) -> VoxelKey {
        VoxelKey(
            x: Int(floor(position.x / voxelSize)),
            y: Int(floor(position.y / voxelSize)),
            z: Int(floor(position.z / voxelSize))
        )
    }
}

private struct VoxelKey: Hashable {
    let x: Int
    let y: Int
    let z: Int
}
