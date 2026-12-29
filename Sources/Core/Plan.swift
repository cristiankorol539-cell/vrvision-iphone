import Foundation
import simd

/// The flat from above, drawn from the pieces of the scan.
struct Plan: Equatable {
    enum Cell: UInt8 { case unknown, floor, thing, wall }

    static let most = 220 // places along the longer side

    private(set) var wide = 0, high = 0
    private(set) var cell: Float = 0.05       // metres
    private(set) var turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) // so that the walls stand straight
    private(set) var low = Vec2(repeating: 0) // where the first place begins, in the turned room: x and z
    private(set) var floor: Float = 0         // how high the floor lies
    private(set) var cells: [UInt8] = []
    /// How much floor there is, with everything that stands on it.
    private(set) var metres = 0

    var size: Vec2 { Vec2(Float(wide), Float(high)) * cell }
    /// The middle of the flat, on the floor, in the room.
    var middle: Vec3 {
        let half = low + size / 2
        let p = turn.inverse.act(Vec3(half.x, 0, half.y))
        return Vec3(p.x, floor, p.z)
    }

    /// Where a place of the room is on the plan, 0...1 in both directions.
    func place(_ p: Vec3) -> Vec2 {
        let q = turn.act(p)
        return (Vec2(q.x, q.z) - low) / simd_max(size, Vec2(repeating: 0.01))
    }

    /// The same for a direction: which way it goes on the plan.
    func way(_ d: Vec3) -> Vec2 {
        let q = turn.act(d), flat = Vec2(q.x, q.z), long = length(flat)
        return long > 1e-4 ? flat / long : Vec2(0, -1)
    }

    init() {}

    /// nil: too little is known yet.
    init?(_ pieces: [Scan.Piece]) {
        let known = pieces.filter { $0.seen > 1 }
        guard known.count > 800 else { return nil }

        // The floor: the lowest level with a lot of surface that faces up. A table is higher, a carpet does not matter.
        var levels = [Float](repeating: 0, count: 400)
        for one in known where one.sideY > 0.85 { levels[min(399, max(0, Int((one.y + 10) / 0.05)))] += 1 }
        let sums = levels.indices.map { levels[$0] + ($0 > 0 ? levels[$0 - 1] : 0) + ($0 < 399 ? levels[$0 + 1] : 0) }
        guard let best = sums.max(), best > 60, let index = sums.firstIndex(where: { $0 > best * 0.3 }) else { return nil }
        let near = index...min(399, index + 2)
        let sum = near.reduce(Float(0)) { $0 + levels[$1] }
        floor = sum > 0 ? near.reduce(Float(0)) { $0 + levels[$1] * (Float($1) * 0.05 - 9.975) } / sum : Float(index) * 0.05 - 9.975

        // Walls stand at right angles: four times the angle is the same for all of them.
        var across = Vec2(repeating: 0)
        for one in known where abs(one.sideY) < 0.3 {
            let a = 4 * atan2(one.sideZ, one.sideX)
            across += Vec2(cos(a), sin(a))
        }
        turn = simd_quatf(angle: length(across) > 1 ? atan2(across.y, across.x) / 4 : 0, axis: Vec3(0, 1, 0))

        let ground = floor
        let spots = known.compactMap { one -> (at: Vec2, up: Float, side: Float)? in
            guard one.y > ground - 0.15, one.y < ground + 2.6 else { return nil }
            let p = turn.act(one.place)
            return (Vec2(p.x, p.z), one.y - ground, one.sideY)
        }
        guard spots.count > 500 else { return nil }
        // A mirror or a window shows the LiDAR a few pieces far outside: they do not count.
        let xs = spots.map(\.at.x).sorted(), zs = spots.map(\.at.y).sorted(), few = spots.count / 300
        low = Vec2(xs[few], zs[few]) - 0.15
        let top = Vec2(xs[xs.count - 1 - few], zs[zs.count - 1 - few]) + 0.15, long = max(top.x - low.x, top.y - low.y)
        guard long.isFinite, long > 0.5 else { return nil }
        cell = max(0.05, long / Float(Self.most))
        wide = Int((top.x - low.x) / cell) + 1
        high = Int((top.y - low.y) / cell) + 1

        var upright = [Int](repeating: 0, count: wide * high), highest = [Float](repeating: 0, count: wide * high)
        var level = upright, raised = upright
        for one in spots {
            let at = (one.at - low) / cell
            guard at.x >= 0, at.y >= 0, at.x < Float(wide), at.y < Float(high) else { continue }
            let i = Int(at.y) * wide + Int(at.x)
            if abs(one.side) < 0.5 {
                if one.up > 0.12 { upright[i] += 1; highest[i] = max(highest[i], one.up) }
            } else if one.side > 0.5 {
                if one.up < 0.12 { level[i] += 1 } else if one.up < 1.7 { raised[i] += 1 }
            }
        }
        cells = (0..<wide * high).map { i in
            if upright[i] >= 8, highest[i] > 1.75 { return Cell.wall.rawValue }
            if raised[i] > 0 || upright[i] >= 3 { return Cell.thing.rawValue }
            return level[i] > 0 ? Cell.floor.rawValue : Cell.unknown.rawValue
        }
        // Little gaps in the floor are only gaps between two looks.
        for _ in 0..<2 {
            let before = cells
            for y in 1..<max(1, high - 1) {
                for x in 1..<max(1, wide - 1) where before[y * wide + x] == Cell.unknown.rawValue {
                    var around = 0
                    for row in -1...1 { for column in -1...1 where before[(y + row) * wide + x + column] != Cell.unknown.rawValue { around += 1 } }
                    if around >= 5 { cells[y * wide + x] = Cell.floor.rawValue }
                }
            }
        }
        let full = cells.reduce(0) { $0 + ($1 == Cell.floor.rawValue || $1 == Cell.thing.rawValue ? 1 : 0) }
        metres = Int((Float(full) * cell * cell).rounded())
    }

    /// Red, green, blue and how solid, for every place: ready to be drawn.
    var picture: [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(cells.count * 4)
        for one in cells {
            switch Cell(rawValue: one) ?? .unknown {
            case .unknown: out += [0, 0, 0, 0]
            case .floor: out += [58, 78, 112, 255]
            case .thing: out += [122, 156, 204, 255]
            case .wall: out += [244, 248, 255, 255]
            }
        }
        return out
    }
}

/// One dot of the little model of the flat. The same order as in Shader.swift.
struct Speck {
    var place: SIMD4<Float> // w: its colour, four bytes
    var side: SIMD4<Float>  // where it faces

    init(_ place: Vec3, _ side: Vec3, _ colour: SIMD3<UInt8>) {
        let bits = UInt32(colour.x) | UInt32(colour.y) << 8 | UInt32(colour.z) << 16 | 0x4000_0000 // never "not a number"
        self.place = SIMD4(place, Float(bitPattern: bits))
        self.side = SIMD4(side, 0)
    }

    /// The model has no lid: you look into the rooms from above.
    static func shows(_ one: Scan.Piece, floor: Float) -> Bool {
        guard one.seen > 1, one.y > floor - 0.2 else { return false }
        return one.sideY < -0.5 ? one.y < floor + 1.7 : one.y < floor + 2.5
    }

    /// Before a photo has shown its colour: by its height.
    static func plain(_ one: Scan.Piece, floor: Float) -> SIMD3<UInt8> {
        let part = min(1, max(0, (one.y - floor) / 2.4))
        return SIMD3(UInt8(74 + 90 * part), UInt8(92 + 90 * part), UInt8(124 + 90 * part))
    }

    /// A little figure where you stand, looking where you look.
    static func figure(_ head: Vec3, _ ahead: Vec3, floor: Float) -> [Speck] {
        let flat = Vec3(ahead.x, 0, ahead.z), look = length(flat) > 0.01 ? normalize(flat) : Vec3(0, 0, -1), side = Vec3(-look.z, 0, look.x)
        let paint = SIMD3<UInt8>(255, 122, 26)
        var out: [Speck] = []
        for ring in 0..<9 { // the body
            for k in 0..<6 {
                let a = Float(k) * Float.pi / 3, off = look * (0.16 * cos(a)) + side * (0.16 * sin(a))
                out.append(Speck(Vec3(head.x, floor + 0.15 + Float(ring) * 0.15, head.z) + off, Vec3(repeating: 0), paint))
            }
        }
        for k in 0..<8 { // the head
            let a = Float(k) * Float.pi / 4
            out.append(Speck(Vec3(head.x, floor + 1.68, head.z) + look * (0.13 * cos(a)) + side * (0.13 * sin(a)), Vec3(repeating: 0), paint))
        }
        out.append(Speck(Vec3(head.x, floor + 1.8, head.z), Vec3(repeating: 0), paint))
        for k in 0..<10 { // where it looks: an arrow above the floor
            let far = 0.35 + Float(k) * 0.09
            out.append(Speck(Vec3(head.x, floor + 0.12, head.z) + look * far, Vec3(repeating: 0), paint))
            if k > 5 {
                let half = Float(9 - k) * 0.09
                out.append(Speck(Vec3(head.x, floor + 0.12, head.z) + look * far + side * half, Vec3(repeating: 0), paint))
                out.append(Speck(Vec3(head.x, floor + 0.12, head.z) + look * far - side * half, Vec3(repeating: 0), paint))
            }
        }
        return out
    }
}
