import Foundation
import simd

/// Where a direction ends up on the screen: the shader's formula the other way round.
/// It puts ordinary views (the web page) exactly where the shader draws their window.
struct EyeMap {
    var layout: ViewLayout
    var size: Vec2      // of the screen, in points
    var parallax: Float // of the thing that is shown

    /// For the left eye, or for the only one.
    func place(_ d: Vec3) -> Vec2? {
        guard d.z < -0.05 else { return nil }
        let r = Vec2(d.x / -d.z + (layout.stereo ? parallax : 0), d.y / -d.z) / layout.scale
        let far = length(r)
        guard far < 30 else { return nil } // one far corner must not hide the whole page
        var p = far
        for _ in 0..<12 { p -= (p * (1 + layout.lens * p * p) - far) / (1 + 3 * layout.lens * p * p) }
        let q = far < 1e-6 ? r : r * (p / far)
        let y = (1 - q.y) / 2 * size.y
        if !layout.stereo { return Vec2((q.x / layout.eyeAspect + 1) / 2 * size.x, y) }
        return Vec2((q.x / layout.eyeAspect + layout.shift + 1) / 4 * size.x, y)
    }

    /// How far to the right the other eye sees the same thing.
    var otherEye: Float { size.x / 2 * (1 - layout.shift - parallax / (layout.scale * layout.eyeAspect)) }
}

/// Stretches a flat rectangle onto four corners (top left, then clockwise), in perspective.
func stretch(width: Float, height: Float, to c: [Vec2]) -> simd_float3x3? {
    guard c.count == 4 else { return nil }
    let one = c[1] - c[2], two = c[3] - c[2], sum = c[0] - c[1] + c[2] - c[3]
    let area = one.x * two.y - two.x * one.y
    guard abs(area) > 1 else { return nil }
    let g = (sum.x * two.y - two.x * sum.y) / area, h = (one.x * sum.y - sum.x * one.y) / area
    let across = c[1] - c[0] + g * c[1], along = c[3] - c[0] + h * c[3]
    return simd_float3x3(Vec3(across.x, across.y, g) / width, Vec3(along.x, along.y, h) / height, Vec3(c[0].x, c[0].y, 1))
}