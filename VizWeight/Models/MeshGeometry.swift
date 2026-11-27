import simd

/// One world-space triangle from ARKit's scene reconstruction mesh.
///
/// ARKit's LiDAR meshing returns a true triangulated surface of everything it
/// sees — the actual geometry of the food, not a shape we assume. Carrying these
/// triangles lets the volume estimator measure any shape (a wedge, a sphere, a
/// loose pile) with one method instead of per-food shape fits.
struct MeshTriangle {
    var a: SIMD3<Float>
    var b: SIMD3<Float>
    var c: SIMD3<Float>

    var centroid: SIMD3<Float> { (a + b + c) / 3 }
}
