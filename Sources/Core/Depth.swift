import Foundation
import simd

/// What the LiDAR sees: metres straight ahead of the depth camera, 0 = unknown.
struct DepthMap {
    var width: Int
    var height: Int
    var metres: [Float]

    /// The closest surface in a small square around this place of the picture.
    func nearest(_ place: Vec2, radius: Int) -> Float? {
        let x = Int(place.x * Float(width)), y = Int(place.y * Float(height))
        guard place.x >= 0, place.y >= 0, x < width, y < height else { return nil }
        var best = Float.infinity
        for row in max(0, y - radius)...min(height - 1, y + radius) {
            for column in max(0, x - radius)...min(width - 1, x + radius) {
                let m = metres[row * width + column]
                if m > 0, m < best { best = m }
            }
        }
        return best.isFinite ? best : nil
    }
}

enum Finger {
    static let near: Float = 0.15
    static let far: Float = 1.1
    static let steps = 96
    static let behind: Float = 0.04 // deeper than that behind a surface: something else is in the way

    /// The picture and the depth come from two cameras a little apart, so the finger is on
    /// different places of them. Walk along the line of sight until it meets a surface.
    /// ray: in the view of the picture camera. Returns the distance from that camera in metres.
    static func distance(along ray: Vec3, in map: DepthMap, lens: Lens, toDepth: Rigid) -> Float? {
        let unit = normalize(ray)
        var before: (at: Float, gap: Float)?
        for i in 0...steps {
            let part = Float(i) / Float(steps)
            let at = 1 / ((1 / near) * (1 - part) + (1 / far) * part) // smaller steps up close
            let p = toDepth.apply(unit * at)
            guard let place = lens.project(p), let surface = map.nearest(place, radius: 1) else { before = nil; continue }
            let gap = surface + p.z // more than 0: the surface is still further away
            if gap > 0 { before = (at, gap); continue }
            if gap > -behind {
                guard let b = before, b.gap < 0.1 else { return at + gap }
                return b.at + (at - b.at) * b.gap / (b.gap - gap)
            }
            before = nil
        }
        return nil
    }
}

extension Finger {
    /// When nobody knows how far the two cameras are apart: the closest thing around the finger tip.
    /// A bit off, but always in the same way, and a push only needs the change.
    static func roughly(along ray: Vec3, in map: DepthMap, lens: Lens, turn: simd_float3x3) -> Float? {
        guard let place = lens.project(turn * normalize(ray)) else { return nil }
        let radius = Int(0.05 * lens.focal.x * Float(map.width)) // about 3 degrees
        guard let found = map.nearest(place, radius: radius), found > near, found < 0.8 else { return nil }
        return found * length(ray) / max(0.1, -ray.z)
    }
}

/// The largest flat surface in front of you, in the view of the picture camera.
struct Wall: Equatable {
    var point: Vec3  // straight ahead
    var normal: Vec3 // towards you
    var share: Float // how much of the view it takes, 0...1

    static func find(in map: DepthMap, lens: Lens, toDepth: Rigid) -> Wall? {
        let back = toDepth.inverse
        var points: [Vec3] = []
        for row in 0..<18 {
            for column in 0..<24 {
                let place = Vec2(0.12 + 0.76 * (Float(column) + 0.5) / 24, 0.12 + 0.76 * (Float(row) + 0.5) / 18)
                guard let m = map.nearest(place, radius: 0), m > 0.25, m < 5 else { continue }
                points.append(back.apply(lens.ray(place) * m))
            }
        }
        guard points.count > 80 else { return nil }

        // A plane is written as dot(n, p) = 1.
        func near(_ n: Vec3) -> [Vec3] {
            let size = length(n)
            return points.filter { abs(dot(n, $0) - 1) / size < 0.01 + 0.012 * length($0) }
        }
        var seed: UInt32 = 7
        func pick() -> Vec3 {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return points[Int(seed >> 8) % points.count]
        }
        var best: [Vec3] = []
        for _ in 0..<90 {
            let rows = simd_float3x3(rows: [pick(), pick(), pick()])
            guard abs(rows.determinant) > 1e-3 else { continue }
            let close = near(rows.inverse * Vec3(repeating: 1))
            if close.count > best.count { best = close }
        }
        guard best.count > 60 else { return nil }

        for _ in 0..<2 { // least squares over everything that belongs to it
            var sum = Vec3(repeating: 0)
            var square = simd_float3x3(0)
            for p in best {
                sum += p
                square += simd_float3x3(p * p.x, p * p.y, p * p.z)
            }
            guard abs(square.determinant) > 1e-6 else { return nil }
            best = near(square.inverse * sum)
            guard best.count > 60 else { return nil }
        }
        var sum = Vec3(repeating: 0)
        var square = simd_float3x3(0)
        for p in best {
            sum += p
            square += simd_float3x3(p * p.x, p * p.y, p * p.z)
        }
        guard abs(square.determinant) > 1e-6 else { return nil }
        let n = square.inverse * sum
        guard n.z < -1e-3 else { return nil } // never meets the line of sight
        return Wall(point: Vec3(0, 0, 1 / n.z), normal: -normalize(n), share: Float(best.count) / Float(points.count))
    }
}
