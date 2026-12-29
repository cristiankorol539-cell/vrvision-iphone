import Foundation
import simd

/// A hand as the LiDAR feels it, when it is too dark for the camera. It often has no fingers then, it looks
/// like a mitten: what counts is its far end.
struct FeltHand: Equatable {
    var tip: Vec2       // place in the picture, 0...1, y down
    var distance: Float // metres straight ahead
    var slim: Bool      // one finger sticks out. Otherwise the whole hand is the pointer.
}

enum Feel {
    static let near: Float = 0.16
    static let far: Float = 0.85     // the arm behind the hand may be further away than the hand
    static let reach: Float = 0.68   // the tip itself: no arm is longer, and knees are further away
    static let across = 128          // so many places from left to right are enough

    /// The map must be the one for the eyes: as the camera sees it, and without gaps.
    static func hands(in map: DepthMap, lens: Lens) -> [FeltHand] {
        let step = max(1, map.width / across), wide = map.width / step, high = map.height / step
        guard wide > 16, high > 16, map.metres.count == map.width * map.height else { return [] }
        var metres = [Float](repeating: 0, count: wide * high)
        for y in 0..<high {
            for x in 0..<wide {
                let one = map.metres[(y * step + step / 2) * map.width + x * step + step / 2]
                metres[y * wide + x] = one.isFinite ? one : 0
            }
        }
        let points: [Vec3] = metres.indices.map { i in // x to the right, y down, z away from you
            let place = Vec2((Float(i % wide) + 0.5) / Float(wide), (Float(i / wide) + 0.5) / Float(high))
            let flat: Vec2 = (place - lens.centre) / lens.focal * metres[i]
            return Vec3(flat.x, flat.y, metres[i])
        }
        let cell: Float = 1 / (lens.focal.x * Float(wide)) * (1 / (lens.focal.y * Float(high))) // square metres of one place, a metre away

        var free = metres.map { $0 > near && $0 < far }, found: [FeltHand] = [], stack: [Int] = [], group: [Int] = []
        for start in 0..<free.count where free[start] {
            group.removeAll(keepingCapacity: true)
            stack.append(start)
            free[start] = false
            while let i = stack.popLast() {
                group.append(i)
                let x = i % wide, y = i / wide, own = metres[i]
                func go(_ j: Int) {
                    if free[j], abs(metres[j] - own) < 0.05 { free[j] = false; stack.append(j) }
                }
                if x > 0 { go(i - 1) }
                if x < wide - 1 { go(i + 1) }
                if y > 0 { go(i - wide) }
                if y < high - 1 { go(i + wide) }
            }
            guard group.count > 20 else { continue }
            let size = group.reduce(Float(0)) { $0 + metres[$1] * metres[$1] } * cell
            guard size > 0.0018, size < 0.11 else { continue } // a crumb, or a wall right before you
            if let one = hand(group, points, wide, high, lens) { found.append(one) }
        }
        return found
    }

    private static func hand(_ group: [Int], _ points: [Vec3], _ wide: Int, _ high: Int, _ lens: Lens) -> FeltHand? {
        // Where the arm comes in: from below or from a side, never from above.
        var from = Vec3(repeating: 0), edge = 0, above = 0, lowest = 0
        for i in group {
            let x = i % wide, y = i / wide
            lowest = max(lowest, y)
            if y == 0 { above += 1 }
            if x == 0 || x == wide - 1 || y == high - 1 { edge += 1; from += points[i] }
        }
        guard above < 4 else { return nil }
        if edge >= 3 { from /= Float(edge) } else {
            from = Vec3(repeating: 0)
            let low = group.filter { $0 / wide >= lowest - 1 }
            for i in low { from += points[i] / Float(low.count) }
        }
        func away(_ i: Int) -> Float { length((points[i] - from) * Vec3(1, 1, 0.6)) }
        var most: Float = 0
        for i in group { most = max(most, away(i)) }
        guard most > 0.05 else { return nil }
        var tip = Vec3(repeating: 0), place = Vec2(repeating: 0), some: Float = 0
        for i in group where away(i) > most - 0.012 {
            tip += points[i]
            place += Vec2(Float(i % wide) + 0.5, Float(i / wide) + 0.5)
            some += 1
        }
        guard some > 0 else { return nil }
        tip /= some
        place /= some
        guard tip.z < reach, place.x > 2, place.y > 2, place.x < Float(wide) - 2, place.y < Float(high) - 2 else { return nil } // it goes on beyond the edge

        // Around the tip there must be nothing: a hand that lies on the table points at nothing.
        let ring: Vec2 = lens.focal * Vec2(Float(wide), Float(high)) * (0.045 / tip.z)
        let own = Set(group)
        var open = 0, asked = 0
        for k in 0..<16 {
            let a = Float(k) * Float.pi / 8, x = Int((place.x + ring.x * cos(a)).rounded(.down)), y = Int((place.y + ring.y * sin(a)).rounded(.down))
            guard x >= 0, y >= 0, x < wide, y < high else { continue }
            let i = y * wide + x
            if own.contains(i) { continue }
            asked += 1
            if points[i].z < 0.05 || points[i].z > tip.z + 0.1 { open += 1 }
        }
        guard asked >= 6, open * 10 >= asked * 7 else { return nil }

        // How wide it is a little behind its end: a finger, a hand, or a knee.
        var behind = Vec2(repeating: 0), count: Float = 0
        for i in group {
            let p = points[i], d = length(Vec2(p.x - tip.x, p.y - tip.y))
            if d > 0.02, d < 0.06 { behind += Vec2(p.x, p.y); count += 1 }
        }
        guard count > 0 else { return nil }
        let way = Vec2(tip.x, tip.y) - behind / count, long = length(way)
        guard long > 0.003 else { return FeltHand(tip: place / Vec2(Float(wide), Float(high)), distance: tip.z, slim: false) }
        let along = way / long, side = Vec2(-along.y, along.x)
        var left = Float.infinity, right = -Float.infinity
        for i in group {
            let p = points[i], off = Vec2(p.x - tip.x, p.y - tip.y), back = -dot(off, along)
            if back > 0.016, back < 0.032 { left = min(left, dot(off, side)); right = max(right, dot(off, side)) }
        }
        let width = right - left
        guard width.isFinite, width < 0.14 else { return nil }
        return FeltHand(tip: place / Vec2(Float(wide), Float(high)), distance: tip.z, slim: width < 0.045)
    }
}

/// From picture to picture the same hand, and only when it is surely there.
struct FeltPointer {
    private var last: Vec2?
    private var at = 0.0, since = 0.0

    mutating func follow(_ hands: [FeltHand], _ t: Double) -> FeltHand? {
        if t - at > 0.3 { last = nil }
        guard let best = hands.min(by: { score($0) < score($1) }) else { return nil }
        if last == nil || length(best.tip - last!) > 0.25 { since = t }
        last = best.tip
        at = t
        return t - since > 0.2 ? best : nil
    }

    private func score(_ hand: FeltHand) -> Float {
        guard let last else { return hand.tip.y + (hand.slim ? 0 : 0.2) } // the one that is raised higher, rather with a finger
        return length(hand.tip - last)
    }
}
