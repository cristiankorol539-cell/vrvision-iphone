import Foundation
import simd

/// Closed fingers pull a page along, like a sheet of paper. Places are parts of the page: 0...1, y down.
struct Pull {
    static let begin: Float = 0.022 // radians: less is only trembling
    static let gain: Float = 1.8    // a small movement of the hand is enough
    static let opening = 0.04       // seconds: the last thing the fingers do is to open, that is no movement of the page

    let start: Vec2
    private(set) var moves = false
    private let from: Vec3
    private var zero = Vec2(repeating: 0)
    private var path: [(t: Double, by: Vec2)] = []

    init(_ direction: Vec3, at place: Vec2) {
        from = direction
        start = place
    }

    /// How far the page is pulled by now, in parts of it. nil: the hand has not really moved yet.
    mutating func update(_ direction: Vec3, place: Vec2, _ t: Double) -> Vec2? {
        if !moves {
            guard length(direction - from) > Self.begin else { return nil }
            moves = true
            zero = place // from here, or the page would jump
        }
        let by = (place - zero) * Self.gain
        path.append((t, by))
        path.removeAll { t - $0.t > 0.3 }
        return by
    }

    /// How quick it was when the fingers opened, in parts of the page a second.
    var speed: Vec2 {
        guard let last = path.last, let end = path.last(where: { last.t - $0.t >= Self.opening }),
              let first = path.first(where: { end.t - $0.t <= 0.12 }), end.t - first.t > 0.02 else { return Vec2(repeating: 0) }
        return (end.by - first.by) / Float(end.t - first.t)
    }
}

extension Quad {
    /// Like hit, but also beside the window.
    func reach(_ direction: Vec3) -> Vec2? {
        let p = toPlace * direction
        return p.z > 1e-5 ? Vec2(p.x, p.y) / p.z : nil
    }
}

/// ARKit has begun to count the places of the room anew, and you have not moved: this leads from the old numbers
/// to the new ones. Up stays up, so it is only a turn around the vertical and a shift.
func recount(from old: Pose, to new: Pose) -> simd_float4x4 {
    let ahead = (new.turn * old.turn.inverse).act(Vec3(0, 0, -1))
    let turn = simd_quatf(angle: atan2(-ahead.x, -ahead.z), axis: Vec3(0, 1, 0))
    var m = simd_float4x4(turn)
    m.columns.3 = SIMD4(new.place - turn.act(old.place), 1)
    return m
}
