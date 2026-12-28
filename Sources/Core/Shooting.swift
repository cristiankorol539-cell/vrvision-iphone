import Foundation
import simd

/// The recoil of a pretended pistol: the hand aims, then jerks up, or back towards you.
struct Kick {
    static let rise: Float = 0.075     // radians up...
    static let within = 0.15           // ...in so many seconds: lifting the hand to aim is slower
    static let back: Float = 0.06      // or metres towards you...
    static let backWithin = 0.2
    static let calm: Float = 0.045     // before it the pistol points at one place, give or take this...
    static let calmFor = 0.12          // ...for this long
    static let pause = 0.25            // the hand has to come down before the next one

    private struct Moment {
        let t: Double
        let direction: Vec3
        let up: Float     // radians over the horizon
        let seenUp: Float // the same, seen from the head
        let distance: Float?
    }
    private var past: [Moment] = []
    private var readyAt = -Double.infinity

    /// direction: where the finger is, in the room. Returns where it pointed just before the kick.
    mutating func update(_ t: Double, direction: Vec3, head: simd_quatf, distance: Float?) -> Vec3? {
        let seen = head.inverse.act(direction)
        let now = Moment(t: t, direction: direction, up: asin(max(-1, min(1, direction.y))), seenUp: asin(max(-1, min(1, seen.y))), distance: distance)
        if let last = past.last, t - last.t > 0.2 { past.removeAll() }
        past.removeAll { t - $0.t > 0.5 }
        past.append(now)
        guard t >= readyAt, let from = jerk(now) ?? pull(now) else { return nil }

        let start = past[from]
        let before = past[...from].filter { start.t - $0.t <= Self.calmFor }
        guard before.count >= 2, start.t - before[0].t >= 0.05,
              before.allSatisfy({ length($0.direction - start.direction) < Self.calm }) else { return nil }
        // Going up all the time is lifting the hand; a kick is much quicker than what was before it.
        let drift = (start.up - before[0].up) / Float(start.t - before[0].t), speed = (now.up - start.up) / Float(now.t - start.t)
        guard drift < 0.12 || speed > 2.5 * drift else { return nil }
        let aim = normalize(before.reduce(Vec3(repeating: 0)) { $0 + $1.direction })
        past.removeAll()
        readyAt = t + Self.pause
        return aim
    }

    /// Up, and not only because the head went up. Returns where it began.
    private func jerk(_ now: Moment) -> Int? {
        let near = past.indices.dropLast().filter { now.t - past[$0].t <= Self.within }
        guard let lowest = near.map({ past[$0].up }).min(), let from = near.last(where: { past[$0].up < lowest + 0.01 }) else { return nil }
        let start = past[from], up = now.up - start.up
        guard up > Self.rise, now.seenUp - start.seenUp > 0.6 * Self.rise else { return nil }
        let side = normalize(cross(start.direction, Vec3(0, 1, 0)))
        return abs(dot(now.direction - start.direction, side)) < 0.9 * up ? from : nil
    }

    /// Back, measured by the LiDAR: step by step, because one wrong measurement is no kick.
    private func pull(_ now: Moment) -> Int? {
        guard now.distance != nil else { return nil }
        let near = past.indices.filter { now.t - past[$0].t <= Self.backWithin && past[$0].distance != nil }
        guard near.count >= 4, let furthest = near.map({ past[$0].distance! }).max(),
              let from = near.last(where: { past[$0].distance! > furthest - 0.01 }) else { return nil }
        let way = near.filter { $0 >= from }.map { past[$0].distance! }
        let all = way[0] - way[way.count - 1]
        guard way.count >= 3, all > Self.back, all < 0.25, length(now.direction - past[from].direction) < 0.07 else { return nil }
        for (a, b) in zip(way, way.dropFirst()) where b > a + 0.01 || a - b > 0.07 { return nil }
        return from
    }
}

/// The shooting gallery: targets pop up around you, in front of the real walls.
struct Gallery {
    struct Target {
        let place: Vec3
        let sway: Vec3 // later in the round some of them swing
        let radius: Float
        let bornAt: Double
        let goneAt: Double
        let gold: Bool
        var hitAt: Double? = nil

        func centre(_ t: Double) -> Vec3 { place + sway * Float(sin(((hitAt ?? t) - bornAt) * 2.2)) }

        /// Pops up, and shrinks away when its time is over.
        func size(_ t: Double) -> Float {
            let come = Float(min(1, max(0, (t - bornAt) / 0.22))), rest = 1 - come
            let leave: Float = hitAt == nil ? Float(min(1, max(0, (goneAt - t) / 0.25))) : 1
            return radius * (1 - rest * rest * rest) * leave
        }
    }

    static let seconds = 45.0
    static let most = 5 // at the same time

    private(set) var targets: [Target] = []
    private(set) var holes: [(place: Vec3, t: Double)] = []
    private(set) var score = 0, shots = 0, hits = 0, streak = 0
    private(set) var endAt: Double?
    var best = 0
    private var ahead: Float = 0
    private var nextAt = 0.0
    private var seed: UInt64 = 7

    var runs: Bool { endAt != nil }
    func left(_ t: Double) -> Double { endAt.map { max(0, $0 - t) } ?? 0 }

    /// ahead: where you look, in radians to the left.
    mutating func begin(_ t: Double, ahead: Float, seed: UInt64) {
        targets = []
        holes = []
        (score, shots, hits, streak) = (0, 0, 0, 0)
        self.ahead = ahead
        self.seed = seed | 1
        endAt = t + Self.seconds
        nextAt = t + 0.8
    }

    mutating func stop() {
        best = max(best, score)
        endAt = nil
        targets = []
        holes = []
    }

    /// room: how far you can see in this direction; nil: something else is there. True: the round is over.
    mutating func update(_ t: Double, eye: Vec3, room: (Vec3) -> Float?) -> Bool {
        guard let endAt else { return false }
        if t >= endAt { stop(); return true }
        targets.removeAll { target in target.hitAt.map { t - $0 > 0.45 } ?? (t > target.goneAt) }
        holes.removeAll { t - $0.t > 8 }
        if t >= nextAt { spring(t, level: Float(1 - (endAt - t) / Self.seconds), eye, room) }
        return false
    }

    private mutating func spring(_ t: Double, level: Float, _ eye: Vec3, _ room: (Vec3) -> Float?) {
        nextAt = t + 0.2
        guard targets.filter({ $0.hitAt == nil }).count < Self.most else { return }
        for _ in 0..<8 {
            let yaw = ahead + chance(-0.5, 0.5), pitch = chance(-0.1, 0.32)
            let direction = Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
            guard targets.allSatisfy({ dot(normalize($0.place - eye), direction) < cos(0.24) }), let limit = room(direction) else { continue }
            let away = min(chance(1.5, 2.7), limit - 0.15)
            guard away > 0.9 else { continue }
            let gold = chance(0, 1) < 0.17
            let life = Double((3.4 - 1.5 * level) * (gold ? 0.75 : 1))
            let swings = level > 0.35 && chance(0, 1) < 0.5
            let side = Vec3(cos(yaw), 0, -sin(yaw))
            targets.append(Target(place: eye + direction * away, sway: swings ? side * 0.22 : Vec3(repeating: 0),
                                  radius: (gold ? 0.06 : 0.09) * away, bornAt: t, goneAt: t + life, gold: gold))
            nextAt = t + Double(1.0 - 0.45 * level)
            return
        }
    }

    /// A shot. wall: how far the wall is there. Returns the points, 0 for a miss.
    mutating func shoot(_ t: Double, eye: Vec3, _ direction: Vec3, wall: Float?) -> Int {
        guard runs else { return 0 }
        shots += 1
        var found: (index: Int, off: Float)?
        for index in targets.indices where targets[index].hitAt == nil {
            let way = targets[index].centre(t) - eye, away = length(way)
            guard away > 0.1 else { continue }
            let size = targets[index].radius / away
            let off = acos(max(-1, min(1, dot(way / away, direction))))
            // A finger is a clumsy sight: a little beside still counts.
            if off < size * 1.2 + 0.012, off / size < found?.off ?? .infinity { found = (index, off / size) }
        }
        guard let found else {
            streak = 0
            if let wall { holes.append((eye + direction * (wall - 0.01), t)) }
            if holes.count > 5 { holes.removeFirst() }
            return 0
        }
        targets[found.index].hitAt = t
        let ring = found.off < 0.35 ? 10 : found.off < 0.75 ? 7 : 5
        let points = ring * (targets[found.index].gold ? 3 : 1) + min(10, streak)
        hits += 1
        streak += 1
        score += points
        return points
    }

    /// The same luck for the same seed: so it can be tested.
    private mutating func chance(_ low: Float, _ high: Float) -> Float {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return low + (high - low) * Float(seed >> 40) / Float(1 << 24)
    }
}
