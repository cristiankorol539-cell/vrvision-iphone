import Foundation
import simd

/// Where the head is and where it looks, in the room.
struct Pose: Equatable {
    var turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
    var place = Vec3(repeating: 0)
    func act(_ p: Vec3) -> Vec3 { turn.act(p) + place }
}

extension Quad {
    func moved(by d: Vec3) -> Quad { Quad(corner: corner + d, right: right, down: down) }

    func act(_ m: simd_float4x4) -> Quad {
        func turn(_ v: Vec3) -> Vec3 { let p = m * SIMD4(v, 0); return Vec3(p.x, p.y, p.z) }
        let c = m * SIMD4(corner, 1)
        return Quad(corner: Vec3(c.x, c.y, c.z), right: turn(right), down: turn(down))
    }
}

/// A flat wall: a point on it and the direction towards you.
struct Plane: Equatable {
    var point: Vec3
    var normal: Vec3

    /// How far it is from here in this direction.
    func away(from here: Vec3, along direction: Vec3) -> Float? {
        let slope = dot(direction, normal)
        guard slope < -0.2 else { return nil }
        let d = dot(point - here, normal) / slope
        return d > 0.3 && d < 7 ? d : nil
    }
}

/// A closed hand: its direction from the head, in the room, and how far it is, if known.
struct Grip: Equatable { var direction: Vec3; var distance: Float? }

/// A window held like a tablet: it goes where the hand goes, also closer and further away.
/// Two hands make it bigger or smaller.
struct Grab {
    private let from: Vec3
    private let aim: Vec3
    private let away: Float
    private let width: Float
    private var reach: Float?
    private var apart: Float?
    private var ratio: Float = 1
    private var size: Float = 1
    private var steady = SteadyDirection()

    /// window: as seen from the head.
    init(_ hands: [Grip], window: Quad) {
        from = Self.middle(hands)
        aim = normalize(window.centre)
        away = length(window.centre)
        width = length(window.right)
        reach = Self.reach(hands)
        apart = Self.apart(hands)
    }

    private static func middle(_ hands: [Grip]) -> Vec3 { normalize(hands.reduce(Vec3(repeating: 0)) { $0 + $1.direction }) }

    private static func reach(_ hands: [Grip]) -> Float? {
        let known = hands.compactMap(\.distance)
        return known.count == hands.count ? known.reduce(0, +) / Float(known.count) : nil
    }

    private static func apart(_ hands: [Grip]) -> Float? {
        guard hands.count > 1 else { return nil }
        let far = reach(hands)
        return max(0.03, length(hands[0].direction * (far == nil ? 0.45 : hands[0].distance!) - hands[1].direction * (far == nil ? 0.45 : hands[1].distance!)))
    }

    mutating func update(_ hands: [Grip], _ t: Double) -> (direction: Vec3, distance: Float, width: Float) {
        if let now = Self.reach(hands) {
            if let reach { ratio += (min(6, max(0.2, pow(now / reach, 1.6))) - ratio) * 0.35 } else { reach = now }
        }
        if let now = Self.apart(hands), let apart { size += (min(5, max(0.2, now / apart)) - size) * 0.35 }
        let direction = steady.add(normalize(simd_quatf(from: from, to: Self.middle(hands)).act(aim)), t)
        let distance = min(6, max(0.3, away * ratio))
        // Pushed away it grows, so it always looks the same size: a far window stays readable.
        return (direction, distance, min(5, max(0.15, width * distance / away * size)))
    }
}