import Foundation
import simd

/// The room as the LiDAR has seen it so far: little pieces of surface, each at its place.
/// In the light it grows by itself, in the dark it tells where you are. One thread at a time.
final class Scan {
    static let cell: Float = 0.04
    static let far: Float = 4.5

    struct Piece {
        var x: Float, y: Float, z: Float
        var sideX: Float, sideY: Float, sideZ: Float // where it faces
        var seen: Float // how often; 0: it is gone
        var place: Vec3 { Vec3(x, y, z) }
        var side: Vec3 { Vec3(sideX, sideY, sideZ) }
    }
    let most: Int
    private let pieces: UnsafeMutablePointer<Piece>
    private(set) var count = 0
    private let keys: UnsafeMutablePointer<UInt64>, slots: UnsafeMutablePointer<Int32>, mask: Int
    private var swept = 0

    init(most: Int = 500_000) {
        self.most = most
        pieces = .allocate(capacity: most)
        var room = 1024
        while room < most * 3 { room *= 2 }
        mask = room - 1
        keys = .allocate(capacity: room)
        slots = .allocate(capacity: room)
        keys.initialize(repeating: 0, count: room)
        slots.initialize(repeating: 0, count: room)
    }

    deinit {
        pieces.deallocate()
        keys.deallocate()
        slots.deallocate()
    }

    /// About how much surface is known, in square metres: grain puts some of it into two layers of cells.
    var squareMetres: Int { Int(Float(count) * Self.cell * Self.cell / 1.6) }

    /// Everything that is surely there.
    var all: [Piece] { UnsafeBufferPointer(start: pieces, count: count).filter { $0.seen > 1 } }

    func forget() {
        clear()
        now = nil
        usual = nil
    }

    private func clear() {
        count = 0
        swept = 0
        keys.update(repeating: 0, count: mask + 1)
    }

    // MARK: Finding a cell

    private static func key(_ x: Int, _ y: Int, _ z: Int) -> UInt64 {
        guard abs(x) < 4096, abs(y) < 4096, abs(z) < 4096 else { return 0 }
        return UInt64(x + 4096) << 32 | UInt64(y + 4096) << 16 | UInt64(z + 4096) | 1 << 60
    }

    private func start(_ key: UInt64) -> Int { Int((key &* 0x9E37_79B9_7F4A_7C15) >> 40) & mask }

    private func find(_ key: UInt64) -> Int? {
        var i = start(key)
        while keys[i] != 0 {
            if keys[i] == key { return Int(slots[i]) }
            i = (i + 1) & mask
        }
        return nil
    }

    private func add(_ piece: Piece, _ key: UInt64) {
        guard key != 0, count < most else { return }
        var i = start(key)
        while keys[i] != 0 {
            if keys[i] == key { return }
            i = (i + 1) & mask
        }
        pieces[count] = piece
        slots[i] = Int32(count)
        keys[i] = key
        count += 1
    }

    private static func key(_ p: Vec3) -> UInt64 {
        guard abs(p.x) < 150, abs(p.y) < 150, abs(p.z) < 150 else { return 0 } // also not a number
        return key(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)), Int((p.z / cell).rounded(.down)))
    }

    /// The room's places have got other numbers.
    func move(_ m: simd_float4x4) {
        let turn = simd_quatf(m), old = Array(UnsafeBufferPointer(start: pieces, count: count))
        clear()
        for one in old where one.seen > 0 {
            let p: SIMD4<Float> = m * SIMD4<Float>(one.place, 1), n = turn.act(one.side)
            add(Piece(x: p.x, y: p.y, z: p.z, sideX: n.x, sideY: n.y, sideZ: n.z, seen: one.seen), Self.key(Vec3(p.x, p.y, p.z)))
        }
    }

    // MARK: On the disk: millimetres and small numbers, 12 bytes for each piece

    var data: Data {
        var out: [Int16] = []
        out.reserveCapacity(count * 6)
        for i in 0..<count {
            let one = pieces[i]
            guard one.seen > 1, abs(one.x) < 32, abs(one.y) < 32, abs(one.z) < 32 else { continue }
            for v in [one.x, one.y, one.z] { out.append(Int16(v * 1000)) }
            let n = simd_clamp(one.side, Vec3(repeating: -1), Vec3(repeating: 1)) * 1000
            for v in [n.x, n.y, n.z] { out.append(Int16(v)) }
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    func restore(_ data: Data) {
        forget()
        guard data.count % 12 == 0 else { return }
        var all = [Int16](repeating: 0, count: data.count / 2)
        _ = all.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        for i in stride(from: 0, to: all.count, by: 6) {
            let p = Vec3(Float(all[i]), Float(all[i + 1]), Float(all[i + 2])) / 1000, n = Vec3(Float(all[i + 3]), Float(all[i + 4]), Float(all[i + 5])) / 1000
            add(Piece(x: p.x, y: p.y, z: p.z, sideX: n.x, sideY: n.y, sideZ: n.z, seen: 4), Self.key(p))
        }
    }

    // MARK: Learning, in the light
    /// A point of the depth map and where its surface faces, in the view of the camera.
    static func surface(_ map: DepthMap, _ lens: Lens, _ x: Int, _ y: Int, reach s: Int = 3) -> (point: Vec3, side: Vec3)? {
        guard x >= s, y >= s, x < map.width - s, y < map.height - s else { return nil }
        let i = y * map.width + x
        let c = map.metres[i], l = map.metres[i - s], r = map.metres[i + s], u = map.metres[i - s * map.width], d = map.metres[i + s * map.width]
        let low = min(min(l, r), min(u, d)), high = max(max(l, r), max(u, d))
        guard c > 0.2, low > 0.2, high < low * 1.15 else { return nil }
        func at(_ column: Int, _ row: Int, _ metres: Float) -> Vec3 {
            lens.ray(Vec2((Float(column) + 0.5) / Float(map.width), (Float(row) + 0.5) / Float(map.height))) * metres
        }
        let side = cross(at(x + s, y, r) - at(x - s, y, l), at(x, y - s, u) - at(x, y + s, d))
        let size = length(side)
        guard size > 1e-9 else { return nil }
        return (at(x, y, c), side / size)
    }

    /// How many new pieces it brought.
    @discardableResult
    func learn(_ map: DepthMap, _ lens: Lens, _ pose: Pose) -> Int {
        let before = count
        for y in stride(from: 4, to: map.height - 4, by: 2) {
            for x in stride(from: 4, to: map.width - 4, by: 2) {
                guard let found = Self.surface(map, lens, x, y), found.point.z > -Self.far, found.point.z < -0.7 else { continue } // closer: your own hands
                let place = pose.act(found.point), side = pose.turn.act(found.side), key = Self.key(place)
                guard key != 0 else { continue }
                guard let slot = find(key) else {
                    add(Piece(x: place.x, y: place.y, z: place.z, sideX: side.x, sideY: side.y, sideZ: side.z, seen: 1), key)
                    continue
                }
                var old = pieces[slot]
                let part = 1 / min(old.seen + 1, 30)
                let next = old.place + (place - old.place) * part, turned = old.side + (side - old.side) * part
                (old.x, old.y, old.z) = (next.x, next.y, next.z)
                (old.sideX, old.sideY, old.sideZ) = (turned.x, turned.y, turned.z)
                old.seen = min(old.seen + 1, 30)
                pieces[slot] = old
            }
        }
        sweep(map, lens, pose)
        return count - before
    }
    /// A chair has been moved: where the LiDAR now looks through a piece, the piece goes. A part of them each time.
    private func sweep(_ map: DepthMap, _ lens: Lens, _ pose: Pose) {
        guard count > 0 else { return }
        let back = pose.turn.inverse
        for _ in 0..<min(count, 24_000) {
            swept = swept + 1 < count ? swept + 1 : 0
            let seen = pieces[swept].seen
            guard seen > 0 else { continue }
            let p = back.act(pieces[swept].place - pose.place)
            guard p.z < -0.4, p.z > -Self.far, let at = lens.project(p), at.x > 0.03, at.y > 0.03, at.x < 0.97, at.y < 0.97 else { continue }
            let metres = map.metres[Int(at.y * Float(map.height)) * map.width + Int(at.x * Float(map.width))]
            if metres > 0.2, metres > -p.z + 0.15 { pieces[swept].seen = max(0, seen - 6) }
        }
    }

    // MARK: What it looks like from somewhere: also there where the LiDAR does not see now

    static let wide = 160, high = 120
    static let wideLens = Lens(fieldOfView: 112, aspect: 4.0 / 3)

    func view(from pose: Pose) -> DepthMap {
        let wide = Self.wide, high = Self.high, lens = Self.wideLens
        let back = simd_float3x3(pose.turn.inverse), width = Float(wide), height = Float(high)
        var metres = [Float](repeating: .infinity, count: wide * high)
        metres.withUnsafeMutableBufferPointer { out in
            for i in 0..<count {
                let one = pieces[i], off = one.place - pose.place
                guard one.seen > 1, dot(off, one.side) < 0 else { continue } // the back of a wall belongs to the next room
                let p = back * off, z = -p.z
                guard z > 0.4, z < 9 else { continue }
                let x = (lens.centre.x + lens.focal.x * p.x / z) * width, y = (lens.centre.y - lens.focal.y * p.y / z) * height
                let r = min(5, 0.032 * lens.focal.x * width / z + 0.35)
                let left = max(0, Int(max(0, x - r))), right = min(wide - 1, Int(max(-1, min(width, x + r))))
                let top = max(0, Int(max(0, y - r))), bottom = min(high - 1, Int(max(-1, min(height, y + r))))
                guard x + r >= 0, y + r >= 0, left <= right, top <= bottom else { continue }
                for row in top...bottom { for column in left...right where z < out[row * wide + column] { out[row * wide + column] = z } }
            }
            for i in 0..<out.count where !out[i].isFinite { out[i] = 0 }
        }
        return DepthMap(width: wide, height: high, metres: metres)
    }

    // MARK: Where are you, in the dark

    private struct Now {
        var time: Double, place: Vec3
        var fix: simd_quatf // the room's count of turns = fix * the sensor's
        var speed = Vec3(repeating: 0)
        var blind: Float = 0 // seconds without seeing all three directions
        var lost: Float = 0
    }
    private var now: Now?
    private var usual: Float? // how high the eyes are
    private var random = SystemRandomNumberGenerator()
    /// How fast you walk, by its own count.
    var speed: Vec3 { now?.speed ?? Vec3(repeating: 0) }

    /// Something surer knows the place: go on from there when it gets dark.
    func hold(_ pose: Pose, sensor: simd_quatf, time: Double) {
        var speed = Vec3(repeating: 0)
        if let now, time > now.time, time - now.time < 0.5 {
            speed = now.speed * 0.5 + (pose.place - now.place) / Float(time - now.time) * 0.5
            if length(speed) > 2 { speed = Vec3(repeating: 0) }
        }
        now = Now(time: time, place: pose.place, fix: (pose.turn * sensor.inverse).normalized, speed: speed)
        usual = usual.map { $0 + (pose.place.y - $0) * 0.05 } ?? pose.place.y
    }

    /// Lays what the LiDAR sees now over what it knows. nil: not sure where you are.
    func follow(_ map: DepthMap, _ lens: Lens, sensor: simd_quatf, time: Double) -> Pose? {
        guard var now, count > 3000 else { return nil }
        let step = Float(min(0.3, max(0.001, time - now.time)))
        let turn = (now.fix * sensor).normalized
        let some = looks(map, lens, every: 7)
        guard some.count > 80 else { now.time = time; now.speed *= 0.7; self.now = now; return nil }
        let guess = now.place + now.speed * step * max(0, min(1, 2 - now.blind / 1.7))
        var best = settle(some, Pose(turn: turn, place: guess), rounds: 8)
        if best.share < 0.6 {
            // Look around, further every moment, and believe only a place where everything fits.
            now.lost += step
            let few = looks(map, lens, every: 14), reach = min(3, 0.3 + 0.9 * now.lost)
            var found: Found?
            for _ in 0..<10 {
                let r = reach * Float.random(in: 0...1, using: &random).squareRoot(), a = Float.random(in: 0...(2 * .pi), using: &random)
                let one = settle(few, Pose(turn: turn, place: Vec3(guess.x + r * cos(a), usual ?? guess.y, guess.z + r * sin(a))), rounds: 4)
                if one.sure > 0.03, one.share > 0.72, one.share > found?.share ?? 0 { found = one }
            }
            if let found {
                best = settle(some, found.pose, rounds: 8)
                if best.share > 0.72 { now.place = best.pose.place; now.speed = Vec3(repeating: 0) }
            }
        } else { now.lost = 0 }
        now.blind = best.sure > 0.02 ? 0 : now.blind + step
        if best.share > (now.lost > 0 ? 0.72 : 0.5) {
            now.lost = 0
            let moved = (best.pose.place - now.place) / step
            now.speed = now.speed * 0.5 + (length(moved) < 3 ? moved : Vec3(repeating: 0)) * 0.5
            now.place = best.pose.place
            now.fix = (best.pose.turn * sensor.inverse).normalized
            if best.sure > 0.04, best.share > 0.7 { usual = usual.map { $0 + (best.pose.place.y - $0) * 0.05 } ?? best.pose.place.y }
        } else if now.lost < 0.4 { now.place = guess } else { now.speed = Vec3(repeating: 0) }
        now.time = time
        self.now = now
        return now.lost == 0 && best.share > 0.6 ? Pose(turn: (now.fix * sensor).normalized, place: now.place) : nil
    }

    /// How well a place fits: 0...1 of what the LiDAR sees lies on what is known.
    func share(_ map: DepthMap, _ lens: Lens, at pose: Pose) -> Float { settle(looks(map, lens, every: 14), pose, rounds: 1).share }

    private struct Found {
        var pose: Pose
        var share: Float = 0
        var sure: Float = 0 // how well the worst known direction is seen: a bare wall says nothing about left and right
    }

    private func looks(_ map: DepthMap, _ lens: Lens, every: Int) -> [(point: Vec3, side: Vec3)] {
        var out: [(point: Vec3, side: Vec3)] = []
        out.reserveCapacity(map.width * map.height / every / every)
        for y in stride(from: 6, to: map.height - 6, by: every) {
            for x in stride(from: 6, to: map.width - 6, by: every) {
                if let one = Self.surface(map, lens, x, y), one.point.z > -Self.far, one.point.z < -0.7 { out.append(one) }
            }
        }
        return out
    }

    private func nearest(_ p: Vec3, _ side: Vec3) -> Piece? {
        guard abs(p.x) < 150, abs(p.y) < 150, abs(p.z) < 150 else { return nil }
        let x = Int((p.x / Self.cell).rounded(.down)), y = Int((p.y / Self.cell).rounded(.down)), z = Int((p.z / Self.cell).rounded(.down))
        var best: Piece?, off: Float = 0.012
        for ring in 0...2 {
            for i in -ring...ring {
                for j in -ring...ring {
                    let inner = max(abs(i), abs(j)) < ring
                    for k in stride(from: -ring, through: ring, by: inner ? max(1, 2 * ring) : 1) {
                        guard let slot = find(Self.key(x + i, y + j, z + k)) else { continue }
                        let one = pieces[slot]
                        guard one.seen > 1, dot(one.side, side) > 0.75 else { continue }
                        let d = length_squared(one.place - p)
                        if d < off { off = d; best = one }
                    }
                }
            }
            if best != nil { return best }
        }
        return best
    }

    /// Moves and turns a little until the points lie on the known surfaces.
    private func settle(_ points: [(point: Vec3, side: Vec3)], _ from: Pose, rounds: Int) -> Found {
        var out = Found(pose: from)
        guard points.count > 40 else { return out }
        for _ in 0..<rounds {
            // Six unknowns: a turn and a shift. m holds their sums, the seventh column is what is off.
            var m = [Double](repeating: 0, count: 42), hits = 0, close = 0
            for one in points {
                let arm = out.pose.turn.act(one.point), p = arm + out.pose.place
                guard let piece = nearest(p, out.pose.turn.act(one.side)) else { continue }
                hits += 1
                let n = normalize(piece.side), d = dot(n, piece.place - p), weight = 1 / (1 + (d / 0.03) * (d / 0.03))
                if abs(d) < 0.025 { close += 1 }
                let turn = cross(arm, n)
                let j: [Float] = [turn.x, turn.y, turn.z, n.x, n.y, n.z]
                for a in 0..<6 {
                    let w = Double(j[a] * weight)
                    for b in a..<6 { m[a * 7 + b] += w * Double(j[b]) }
                    m[a * 7 + 6] += w * Double(d)
                }
            }
            out.share = Float(close) / Float(points.count)
            guard hits > 25 else { return out }
            for a in 0..<6 { for b in 0..<a { m[a * 7 + b] = m[b * 7 + a] } }
            out.sure = Self.least(m, hits)
            let all = Double(hits)
            for a in 0..<3 { m[a * 8] += all * 0.05 } // the sensor knows the turn well
            for a in 3..<6 { m[a * 8] += all * 0.002 }
            if let usual { m[4 * 8] += all * 0.02; m[4 * 7 + 6] += all * 0.02 * Double(usual - out.pose.place.y) }
            guard let x = Self.solve(m) else { return out }
            let turn = Vec3(Float(x[0]), Float(x[1]), Float(x[2])), shift = Vec3(Float(x[3]), Float(x[4]), Float(x[5])), angle = length(turn)
            if angle > 1e-7 { out.pose.turn = (simd_quatf(angle: angle, axis: turn / angle) * out.pose.turn).normalized }
            out.pose.place += shift
            if angle + length(shift) < 0.0008 { break }
        }
        return out
    }

    /// The smallest of the three strengths with which the shift is known.
    private static func least(_ m: [Double], _ hits: Int) -> Float {
        let a = m[3 * 8], b = m[4 * 8], c = m[5 * 8], e = m[3 * 7 + 4], f = m[3 * 7 + 5], g = m[4 * 7 + 5]
        let mean = (a + b + c) / 3
        let spread = (((a - mean) * (a - mean) + (b - mean) * (b - mean) + (c - mean) * (c - mean) + 2 * (e * e + f * f + g * g)) / 6).squareRoot()
        guard spread > 1e-12 else { return Float(mean / Double(hits)) }
        let u = (a - mean) / spread, v = (b - mean) / spread, w = (c - mean) / spread, r = e / spread, s = f / spread, t = g / spread
        let first = u * (v * w - t * t), second = r * (r * w - t * s), third = s * (r * t - v * s)
        let half = (first - second + third) / 2
        let angle = acos(max(-1, min(1, half))) / 3
        return Float((mean + 2 * spread * cos(angle + 2 * Double.pi / 3)) / Double(hits))
    }

    private static func solve(_ from: [Double]) -> [Double]? {
        var m = from
        for i in 0..<6 {
            guard abs(m[i * 8]) > 1e-12 else { return nil }
            for j in (i + 1)..<6 where j < 6 {
                let part = m[j * 7 + i] / m[i * 8]
                for k in i..<7 { m[j * 7 + k] -= part * m[i * 7 + k] }
            }
        }
        var x = [Double](repeating: 0, count: 6)
        for i in stride(from: 5, through: 0, by: -1) {
            var sum = m[i * 7 + 6]
            for k in (i + 1)..<7 where k < 6 { sum -= m[i * 7 + k] * x[k] }
            x[i] = sum / m[i * 8]
        }
        return x
    }
}
