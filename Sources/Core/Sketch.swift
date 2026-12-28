import Foundation
import simd

/// Lines drawn in the air. Each hangs where you drew it, or falls as one stiff piece: it hits the floor with one
/// end, turns over, bounces and comes to rest, like something bent from wire. A hand can take it and throw it.
struct Sketch {
    struct Line {
        let id: Int
        var points: [Vec3] // around its middle, as it was drawn
        var colour: Int
        var half: Float    // half as thick as it is
        var place: Vec3
        var turn = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        var speed = Vec3(repeating: 0), spin = Vec3(repeating: 0)
        var falls = false
        fileprivate var calm = 0.0
        fileprivate var feelers: [Vec3] = []                       // these points feel the floor
        fileprivate var lazy = matrix_identity_float3x3            // how easily it turns, seen from the line itself

        func world(_ point: Vec3) -> Vec3 { turn.act(point) + place }

        /// The point next to `p`, and how far that is. Along your view the depth is less certain: there it counts less.
        func nearest(_ p: Vec3, from eye: Vec3) -> Float {
            let way = normalize(p - eye)
            var best = Float.infinity
            for point in points {
                let off = world(point) - p, along = dot(off, way)
                best = min(best, length(off - way * along * 0.7))
            }
            return best
        }
    }

    static let widths: [Float] = [0.0025, 0.005, 0.011]
    static let most = 14_000 // points altogether

    private(set) var lines: [Line] = []
    private(set) var live: [Vec3] = [] // the line that is being drawn, in the room
    private(set) var version = 0       // changes when there is something new to remember
    private(set) var carried: Int?     // the line in your hand
    private(set) var knock: Float = 0  // the hardest hit since it was last asked for
    var floor: Float?

    private var times: [Double] = []
    private var pen = Vec3(repeating: 0), penAt = 0.0
    private var track: [(t: Double, p: Vec3)] = []
    private var grip = Vec3(repeating: 0)
    private var next = 1
    private var gone: [Line] = [] // after "clear": it can be brought back once

    var isEmpty: Bool { lines.isEmpty && live.isEmpty }
    var canUndo: Bool { !lines.isEmpty || !gone.isEmpty }

    // MARK: Drawing

    /// The pen is here. A slow hand is smoothed more than a quick one.
    mutating func draw(_ p: Vec3, _ t: Double) {
        if live.isEmpty { live = [p]; times = [t]; pen = p; penAt = t; return }
        let dt = Float(min(0.1, max(0.004, t - penAt)))
        penAt = t
        let speed = length(p - pen) / dt
        let haste: Float = 1.8 + 9 * speed
        let part: Float = 1 - exp(-2 * Float.pi * haste * dt)
        pen += (p - pen) * part
        guard length(pen - live[live.count - 1]) > 0.003, live.count < 1500 else { return }
        live.append(pen)
        times.append(t)
    }

    /// The fingers have opened. What they did in the last moment was the opening, not the drawing.
    mutating func lift(colour: Int, half: Float, falls: Bool, opened: Bool = true) {
        if opened, let last = times.last { while live.count > 2, let t = times.last, last - t < 0.05 { live.removeLast(); times.removeLast() } }
        defer { live = []; times = [] }
        guard let first = live.first else { return }
        var points = live
        // A short touch leaves a pearl.
        if live.reduce(0, { max($0, length($1 - first)) }) < 0.012 { points = [first] }
        for _ in 0..<2 where points.count > 2 {
            let old = points
            for i in 1..<old.count - 1 {
                let beside: Vec3 = old[i - 1] + old[i + 1]
                points[i] = beside * 0.25 + old[i] * 0.5
            }
            // The ends have one neighbour only: they go a little way towards it, or a trembling hand leaves hooks there.
            for (end, beside) in [(0, 1), (old.count - 1, old.count - 2)] {
                let way: Vec3 = (old[beside] - old[end]) * 0.5, far: Float = length(way)
                points[end] = old[end] + way * min(1, 0.002 / max(far, 1e-6))
            }
        }
        add(points, colour: colour, half: points.count == 1 ? half * 2.5 : half, falls: falls)
        gone = []
        version += 1
    }

    mutating func add(_ points: [Vec3], colour: Int, half: Float, falls: Bool = false) {
        guard !points.isEmpty else { return }
        let middle = points.reduce(Vec3(repeating: 0), +) / Float(points.count)
        var line = Line(id: next, points: points.map { $0 - middle }, colour: colour, half: half, place: middle, falls: falls)
        next += 1
        let last = points.count - 1
        let step: Float = max(1, Float(last) / 23)
        for at in stride(from: Float(0), through: Float(last) + 0.01, by: step) { line.feelers.append(line.points[min(last, Int(at.rounded()))]) }
        // The tensor of inertia: every feeler weighs the same.
        let own: Float = half * half * 0.4 + 1e-5, n = Float(line.feelers.count)
        var x = Vec3(own, 0, 0), y = Vec3(0, own, 0), z = Vec3(0, 0, own)
        for r in line.feelers {
            let square: Float = dot(r, r)
            x += (Vec3(square, 0, 0) - r * r.x) / n
            y += (Vec3(0, square, 0) - r * r.y) / n
            z += (Vec3(0, 0, square) - r * r.z) / n
        }
        line.lazy = simd_float3x3(x, y, z).inverse
        lines.append(line)
        while lines.reduce(0, { $0 + $1.points.count }) > Self.most { lines.removeFirst() }
    }

    mutating func undo() {
        if !gone.isEmpty { lines = gone; gone = [] } else if !lines.isEmpty { lines.removeLast() }
        carried = nil
        version += 1
    }

    mutating func clear() {
        guard !lines.isEmpty else { return }
        gone = lines
        lines = []
        carried = nil
        version += 1
    }

    /// Wipes what is under the hand. True if there was something.
    mutating func rub(_ p: Vec3, from eye: Vec3, reach: Float = 0.035) -> Bool {
        let before = lines.count
        lines.removeAll { $0.nearest(p, from: eye) < reach + $0.half }
        if lines.count != before { version += 1; gone = [] }
        return lines.count != before
    }

    // MARK: Taking and throwing

    mutating func take(_ p: Vec3, from eye: Vec3, _ t: Double, reach: Float = 0.08) -> Bool {
        var found: Int?, closest = reach
        for index in lines.indices {
            let away: Float = lines[index].nearest(p, from: eye) - lines[index].half
            if away < closest { closest = away; found = index }
        }
        guard let index = found else { return false }
        carried = lines[index].id
        grip = lines[index].place - p
        track = [(t, p)]
        lines[index].falls = false
        lines[index].speed = Vec3(repeating: 0)
        lines[index].spin = Vec3(repeating: 0)
        return true
    }

    mutating func carry(_ p: Vec3, _ t: Double) {
        guard let index = lines.firstIndex(where: { $0.id == carried }) else { carried = nil; return }
        let last = track.last ?? (t, p)
        let dt = Float(min(0.1, max(0.004, t - last.t)))
        let k: Float = 1 - exp(-dt / 0.05)
        let next: Vec3 = last.p + (p - last.p) * k
        lines[index].place = next + grip
        track.append((t, next))
        track.removeAll { t - $0.t > 0.15 }
    }

    /// Lets it hang there, or throws it as fast as the hand was.
    mutating func release(falls: Bool) {
        defer { carried = nil; track = []; version += 1 }
        guard let index = lines.firstIndex(where: { $0.id == carried }) else { return }
        guard falls else { return }
        lines[index].falls = true
        lines[index].calm = 0
        if let a = track.first, let b = track.last, b.t - a.t > 0.03 {
            let speed = (b.p - a.p) / Float(b.t - a.t), fast = length(speed)
            lines[index].speed = fast > 7 ? speed * (7 / fast) : speed
            // The hand held it beside its middle: thrown, it turns.
            let weight: Float = max(0.02, dot(grip, grip) + 0.01)
            let turning: Vec3 = cross(grip, lines[index].speed) * (-0.4 / weight)
            lines[index].spin = length(turning) > 12 ? turning * (12 / length(turning)) : turning
        }
    }

    /// Everything falls, or stays where it is just now.
    mutating func gravity(_ on: Bool) {
        for index in lines.indices where lines[index].id != carried {
            lines[index].falls = on
            lines[index].calm = 0
            if !on { lines[index].speed = Vec3(repeating: 0); lines[index].spin = Vec3(repeating: 0) }
        }
        version += 1
    }

    // MARK: Falling

    mutating func update(_ dt: Double, wall: Plane? = nil) {
        guard lines.contains(where: \.falls) else { return }
        var left = min(0.05, max(0, dt))
        while left > 1e-6 {
            let step = min(left, 1.0 / 240)
            left -= step
            for index in lines.indices where lines[index].falls { fall(index, Float(step), wall) }
        }
        let before = lines.count
        lines.removeAll { $0.place.y < (floor ?? -1.5) - 2 || length($0.place) > 60 } // out of the world
        if lines.count != before { version += 1 }
    }

    /// How hard something has hit the floor since the last time. 0: nothing did.
    mutating func hit() -> Float { defer { knock = 0 }; return knock }

    private mutating func fall(_ index: Int, _ h: Float, _ wall: Plane?) {
        var line = lines[index]
        line.speed.y -= 9.81 * h
        let turned = simd_float3x3(line.turn), lazy = turned * line.lazy * turned.transpose
        var touches = false
        var out = Vec3(repeating: 0)
        func meet(_ point: Vec3, _ normal: Vec3) {
            var deepest: Float = 0
            for feeler in line.feelers {
                let r = line.turn.act(feeler) - normal * line.half
                let depth = dot(line.place + r - point, normal)
                guard depth < 0 else { continue }
                deepest = max(deepest, -depth)
                touches = true
                let v = line.speed + cross(line.spin, r), into = dot(v, normal)
                guard into < 0 else { continue }
                if into < -0.35 { knock = max(knock, -into) }
                let bounce: Float = into < -0.35 ? 1.4 : 1
                let yields: Vec3 = cross(lazy * cross(r, normal), r)
                let push: Float = -bounce * into / (1 + dot(yields, normal))
                line.speed += normal * push
                line.spin += lazy * cross(r, normal * push)
                // It rubs against the floor.
                let now: Vec3 = line.speed + cross(line.spin, r)
                let slide: Vec3 = now - normal * dot(now, normal)
                let fast: Float = length(slide)
                guard fast > 1e-4 else { continue }
                let way: Vec3 = slide / fast, turns: Vec3 = cross(lazy * cross(r, way), r)
                let drag: Float = min(0.45 * push, fast / (1 + dot(turns, way)))
                line.speed -= way * drag
                line.spin -= lazy * cross(r, way * drag)
            }
            if deepest > 0.001 { out += normal * min(0.02, (deepest - 0.001) * 0.4) }
        }
        meet(Vec3(0, floor ?? -1.5, 0), Vec3(0, 1, 0))
        if let wall, dot(line.place - wall.point, wall.normal) > -0.3 { meet(wall.point, wall.normal) }
        let fast = length(line.spin)
        if fast > 25 { line.spin *= 25 / fast }
        line.place += line.speed * h + out
        if fast > 1e-4 { line.turn = simd_normalize(simd_quatf(angle: min(25, fast) * h, axis: line.spin / fast) * line.turn) }
        line.speed *= 1 - 0.15 * h
        line.spin *= 1 - (touches ? 2.5 : 0.4) * h
        if touches, length(line.speed) < 0.12, fast < 0.6 { line.calm += Double(h) } else { line.calm = 0 }
        if line.calm > 0.35 { // it lies still
            line.falls = false
            line.speed = Vec3(repeating: 0)
            line.spin = Vec3(repeating: 0)
            version += 1
        }
        lines[index] = line
    }

    // MARK: Remembering

    private struct Saved: Codable { var colour: Int, half: Float, points: [Float] }

    /// Seen from a fixed place in the room, in whole tenths of a millimetre.
    func saved(from m: simd_float4x4) -> Data? {
        let back = m.inverse
        return try? JSONEncoder().encode(lines.map { line in
            Saved(colour: line.colour, half: line.half, points: line.points.flatMap { point -> [Float] in
                let p = back * SIMD4(line.world(point), 1)
                return [p.x, p.y, p.z].map { (value: Float) -> Float in (value * 10_000).rounded() / 10_000 }
            })
        })
    }

    /// The room's places have got other numbers: the drawing stays where you see it.
    mutating func recount(_ m: simd_float4x4) {
        let turn = simd_quatf(m)
        for i in lines.indices {
            let p: SIMD4<Float> = m * SIMD4<Float>(lines[i].place, 1)
            lines[i].place = Vec3(p.x, p.y, p.z)
            lines[i].turn = (turn * lines[i].turn).normalized
            lines[i].speed = turn.act(lines[i].speed)
            lines[i].spin = turn.act(lines[i].spin)
        }
        if let old = floor { floor = old + m.columns.3.y }
        live = []
        times = []
        version += 1
    }

    /// The old drawing goes under what you have drawn meanwhile.
    mutating func bringBack(_ data: Data, to m: simd_float4x4) {
        guard let old = try? JSONDecoder().decode([Saved].self, from: data) else { return }
        let new = lines
        lines = []
        for one in old {
            var points: [Vec3] = []
            for i in stride(from: 0, to: one.points.count - 2, by: 3) {
                let p: SIMD4<Float> = m * SIMD4<Float>(one.points[i], one.points[i + 1], one.points[i + 2], 1)
                points.append(Vec3(p.x, p.y, p.z))
            }
            add(points, colour: one.colour, half: one.half)
        }
        lines += new
        version += 1
    }
}