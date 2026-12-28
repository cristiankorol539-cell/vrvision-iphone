import Foundation
import simd

// View space: x to the right, y up, the camera looks along -z. Distances are in metres.

typealias Vec2 = SIMD2<Float>
typealias Vec3 = SIMD3<Float>

/// Where a direction lands in a camera picture. Places are parts of the picture, 0...1, y down.
struct Lens: Equatable {
    var focal: Vec2 // focal length / size of the picture
    var centre: Vec2

    /// fieldOfView: horizontal, in degrees. aspect: width / height of the picture.
    init(fieldOfView: Float, aspect: Float) {
        let x = 0.5 / tan(fieldOfView * .pi / 360)
        focal = Vec2(x, x * aspect)
        centre = Vec2(0.5, 0.5)
    }

    /// matrix: the camera's intrinsic matrix, measured in a picture of this size.
    init(matrix: simd_float3x3, size: Vec2) {
        focal = Vec2(matrix.columns.0.x, matrix.columns.1.y) / size
        centre = Vec2(matrix.columns.2.x, matrix.columns.2.y) / size
    }

    func project(_ p: Vec3) -> Vec2? {
        guard p.z < -0.001 else { return nil }
        return Vec2(centre.x - focal.x * p.x / p.z, centre.y + focal.y * p.y / p.z)
    }

    /// The direction through this place, with z = -1.
    func ray(_ place: Vec2) -> Vec3 {
        Vec3((place.x - centre.x) / focal.x, (centre.y - place.y) / focal.y, -1)
    }

    var numbers: SIMD4<Float> { SIMD4(focal.x, focal.y, centre.x, centre.y) }
}

/// A turn and a shift: from one camera to the other.
struct Rigid: Equatable {
    var rotation = matrix_identity_float3x3
    var shift = Vec3(repeating: 0)

    func apply(_ p: Vec3) -> Vec3 { rotation * p + shift }

    var inverse: Rigid {
        let back = rotation.transpose
        return Rigid(rotation: back, shift: -(back * shift))
    }
}

extension Rigid {
    /// Apple's camera space has y down, z forward and millimetres.
    init(apple m: simd_float4x3) {
        let flip = Vec3(1, -1, -1)
        rotation = simd_float3x3(m.columns.0 * flip, -(m.columns.1 * flip), -(m.columns.2 * flip))
        shift = m.columns.3 * flip / 1000
    }
}

/// How the picture is laid out on the screen. The shader uses the same formula:
/// ray = point * (1 + lens * |point|²) * scale
struct ViewLayout: Equatable {
    static let millimetresPerPoint: Float = 25.4 / 153
    static let goggleFocal: Float = 42 // typical for phone headsets
    static let usualHalfTangent: Float = 0.9525 // 0.5x camera, half of the frame height

    var stereo: Bool
    var eyeAspect: Float
    var scale: Float
    var shift: Float // moves both pictures towards the nose
    var lens: Float

    /// width, height: of the screen in points. halfTangent, aspect: of the camera picture.
    static func make(stereo: Bool, width: Float, height: Float, halfTangent: Float, aspect: Float, eyes: Float, larger: Float = 1) -> ViewLayout {
        let screen = width / height
        if !stereo {
            // Fill the whole screen, cropping what does not fit.
            return ViewLayout(stereo: false, eyeAspect: screen, scale: halfTangent / max(1, screen / aspect), shift: 0, lens: 0)
        }
        // Real-life size: things look as big as without the goggles.
        let lifeSize = height * millimetresPerPoint / 2 / goggleFocal
        return ViewLayout(
            stereo: true,
            eyeAspect: screen / 2,
            scale: min(usualHalfTangent / 1.15, lifeSize) / larger,
            shift: 1 - 2 * eyes / (width * millimetresPerPoint),
            lens: 0.15
        )
    }
}

/// A flat rectangle in the world: the window with the buttons.
struct Quad: Equatable {
    var corner: Vec3 // top left
    var right: Vec3  // the whole width
    var down: Vec3   // the whole height

    var centre: Vec3 { corner + right / 2 + down / 2 }

    /// Direction in the world -> (x / z, y / z) is the place on the window, 1 / z the distance.
    var toPlace: simd_float3x3 { simd_float3x3(right, down, corner).inverse }

    func hit(_ direction: Vec3) -> Vec2? {
        let p = toPlace * direction
        guard p.z > 1e-5 else { return nil }
        let place = Vec2(p.x, p.y) / p.z
        guard place.x >= 0, place.y >= 0, place.x <= 1, place.y <= 1 else { return nil }
        return place
    }

    /// Bigger or smaller, the middle stays where it is.
    func scaled(_ by: Float) -> Quad {
        let c = centre, r = right * by, d = down * by
        return Quad(corner: c - r / 2 - d / 2, right: r, down: d)
    }

    var corners: [Vec3] { [corner, corner + right, corner + right + down, corner + down] }

    /// Hangs in the air, turned towards you.
    static func facing(_ direction: Vec3, distance: Float, width: Float, aspect: Float) -> Quad {
        let look = normalize(direction)
        // Above you its upper edge is behind you, below you it is ahead.
        let level = Vec3(look.x, 0, look.z)
        let ahead = length(level) > 0.01 ? level * (look.y > 0 ? -1 : 1) : Vec3(0, 0, -1)
        return flat(at: look * distance, normal: -look, width: width, aspect: aspect, fallbackUp: ahead)
    }

    /// Lies on a surface. ahead: which way is "up" on a table or on the floor.
    static func flat(at centre: Vec3, normal: Vec3, width: Float, aspect: Float, fallbackUp ahead: Vec3) -> Quad {
        let n = normalize(normal)
        let up = abs(n.y) < 0.85 ? Vec3(0, 1, 0) : ahead
        let right = normalize(cross(up, n))
        let down = -cross(n, right)
        let w = right * width
        let h = down * (width / aspect)
        return Quad(corner: centre - w / 2 - h / 2, right: w, down: h)
    }
}
