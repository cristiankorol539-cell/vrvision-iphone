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

/// A window goes along with the hand: as far around you and as far up. The shortest way would tilt it when you turn around.
func carried(_ aim: Vec3, from: Vec3, to: Vec3) -> Vec3 {
    func yaw(_ d: Vec3) -> Float { atan2(-d.x, -d.z) }
    func pitch(_ d: Vec3) -> Float { asin(max(-1, min(1, d.y))) }
    let a = yaw(aim) + yaw(to) - yaw(from), b = max(-1.5, min(1.5, pitch(aim) + pitch(to) - pitch(from)))
    let level = Vec3(-sin(a) * cos(b), sin(b), -cos(a) * cos(b))
    // Straight above or below you there is no "around": there the shortest way is right.
    let steep = min(1, max(0, (max(abs(to.y), abs(from.y)) - 0.85) / 0.1))
    guard steep > 0 else { return level }
    return normalize(level + (simd_quatf(from: from, to: to).act(aim) - level) * steep)
}

/// A closed hand: its direction from the head, in the room, and how far it is, if known.
/// firm: the fingers touch. Otherwise they are only close to each other: enough at a dot beside a window.
struct Grip: Equatable { var direction: Vec3; var distance: Float?; var firm = true; var tight = true }

extension Quad {
    /// Four dots beside a window, two on each side: there a hand takes it. Outside, because a web page covers everything on it.
    var handles: [Vec3] {
        let places: [(Float, Float)] = [(-0.05, 0.25), (-0.05, 0.75), (1.05, 0.25), (1.05, 0.75)]
        return places.map { corner + right * $0.0 + down * $0.1 }
    }
}

/// A window held like a tablet: it goes where the hand goes, also closer and further away.
/// Two hands make it bigger or smaller.
struct Grab {
    private let from: Vec3
    private let aim: Vec3
    private let away: Float
    private let width: Float
    private var reach: Float?
    private var apart: Float?
    private var measured: Bool
    private var ratio: Float = 1
    private var size: Float = 1
    private var steady = SteadyDirection()
    private var seen: (away: Float, t: Double)? // the last distance that was believed
    private var wild = 0

    /// window: as seen from the head.
    init(_ hands: [Grip], window: Quad) {
        from = Self.middle(hands)
        aim = normalize(window.centre)
        away = length(window.centre)
        width = length(window.right)
        reach = Self.reach(hands)
        apart = Self.apart(hands)
        measured = Self.reach(hands) != nil
        seen = Self.reach(hands).map { (away: $0, t: Double.infinity) } // the next one is compared with it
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
        // No hand is so quick: for a moment the LiDAR saw the wall behind it. Wait, and if it stays so, go on from here.
        var trusted = true
        if let now = Self.reach(hands) {
            if let seen, t - seen.t < 0.3, abs(now - seen.away) > 0.25 {
                wild += 1
                trusted = false
                if wild > 3 {
                    reach = now / pow(ratio, 1 / 1.6)
                    apart = Self.apart(hands).map { $0 / size }
                }
            }
            if trusted || wild > 3 { self.seen = (now, t); wild = 0 } else if let seen { self.seen = (seen.away, t) }
        }
        if trusted, let now = Self.reach(hands) {
            if let reach { ratio += (min(6, max(0.2, pow(now / reach, 1.6))) - ratio) * 0.35 } else { reach = now }
        }
        if trusted, let now = Self.apart(hands) {
            let known = Self.reach(hands) != nil
            // Suddenly without the depth, or with it again, the hands seem to jump: go on from here.
            if known != measured { measured = known; apart = now / size }
            else if let apart { size += (min(5, max(0.2, now / apart)) - size) * 0.35 }
        }
        let direction = steady.add(carried(aim, from: from, to: Self.middle(hands)), t)
        let distance = min(6, max(0.3, away * ratio))
        // Pulled closer it looks bigger, pushed away smaller, but only half as much as a real thing: a far window stays readable.
        return (direction, distance, min(5, max(0.15, width * pow(distance / away, 0.55) * size)))
    }
}