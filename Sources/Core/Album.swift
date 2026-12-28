import Foundation
import simd

/// The room as it looks in the light: pictures, each with the place it was taken from and how far everything in it is.
/// The LiDAR knows only distances. From these pictures the shapes it feels in the dark get their colours and patterns back.
struct RoomAlbum {
    static let width = 512, height = 384, most = 96
    static let views = 6 // so many are laid over each other at a time
    static let reach: Float = 5 // metres: the distance is kept in one byte
    static let across = 32, down = 24

    struct Shot {
        var pose: Pose
        var lens: Lens
        var far: [Float] // metres, at across x down places
        var usedAt: Double, takenAt: Double

        /// How far this place of the room was from the camera, by the picture: nil if it is not in it or something else was in front.
        func sees(_ place: Vec3) -> Float? {
            let p = pose.turn.inverse.act(place - pose.place)
            guard p.z < -0.3, let at = lens.project(p), at.x > 0.03, at.y > 0.03, at.x < 0.97, at.y < 0.97 else { return nil }
            let there = far[Int(at.y * Float(RoomAlbum.down)) * RoomAlbum.across + Int(at.x * Float(RoomAlbum.across))]
            return there > 0.05 && abs(there + p.z) < 0.1 - 0.06 * p.z ? -p.z : nil
        }

        /// For the shader: from the room into this picture, its lens, and in which layer it lies.
        func way(_ layer: Int) -> [SIMD4<Float>] {
            let back = pose.turn.inverse
            return RoomAlbum.columns(Pose(turn: back, place: back.act(-pose.place))) + [lens.numbers, SIMD4(Float(layer), 0, 0, 0)]
        }
    }

    static func columns(_ pose: Pose) -> [SIMD4<Float>] {
        let turn = simd_float3x3(pose.turn)
        return [SIMD4(turn.columns.0, 0), SIMD4(turn.columns.1, 0), SIMD4(turn.columns.2, 0), SIMD4(pose.place, 1)]
    }

    private(set) var shots: [Shot] = []
    private var last: [Int] = []

    static func coarse(_ map: DepthMap) -> [Float] {
        (0..<across * down).map { i in
            let x = (2 * (i % across) + 1) * map.width / (2 * across), y = (2 * (i / across) + 1) * map.height / (2 * down)
            return map.metres[y * map.width + x]
        }
    }

    private static func points(_ map: DepthMap, _ lens: Lens, _ pose: Pose, _ far: Float) -> [(place: Vec3, away: Float)] {
        var points: [(place: Vec3, away: Float)] = []
        for y in 0..<9 {
            for x in 0..<12 {
                let at = Vec2((Float(x) + 0.5) / 12, (Float(y) + 0.5) / 9)
                let metres = map.metres[Int(at.y * Float(map.height)) * map.width + Int(at.x * Float(map.width))]
                if metres > 0.7, metres < far { points.append((pose.act(lens.ray(at) * metres), metres)) }
            }
        }
        return points
    }

    /// How much of what you look at is in any picture, 0...1.
    func known(_ map: DepthMap, _ lens: Lens, _ pose: Pose) -> Float {
        let points = Self.points(map, lens, pose, 4.6)
        guard points.count > 12 else { return 1 } // a hand before the camera, or nothing
        let some = points.filter { one in shots.contains { shot in shot.sees(one.place).map { one.away / $0 > 0.45 } ?? false } } // from much further away it shows too little
        return Float(some.count) / Float(points.count)
    }

    /// Which pictures show best what you look at.
    mutating func choose(_ map: DepthMap, _ lens: Lens, _ pose: Pose, _ time: Double) -> [Int] {
        let points = Self.points(map, lens, pose, 9)
        guard points.count > 12 else { return last }
        var worth: [[Float]] = []
        for shot in shots {
            var row = [Float](repeating: 0, count: points.count)
            for (i, one) in points.enumerated() {
                guard let from = shot.sees(one.place) else { continue }
                row[i] = min(1.2, one.away / from) // from further away it shows less
            }
            worth.append(row)
        }
        var open = [Bool](repeating: true, count: points.count), views: [Int] = []
        while views.count < Self.views {
            var best: (index: Int, worth: Float)?
            for (index, row) in worth.enumerated() where !views.contains(index) {
                var sum: Float = 0
                for i in 0..<row.count where open[i] { sum += row[i] }
                if last.contains(index) { sum *= 1.15 } // or the picture would change to and fro
                if sum > 1.5, sum > best?.worth ?? 0 { best = (index, sum) }
            }
            guard let best else { break }
            views.append(best.index)
            shots[best.index].usedAt = time
            for i in 0..<points.count where worth[best.index][i] > 0 { open[i] = false }
        }
        last = views
        return views
    }

    /// Where a new picture goes. nil: there is one from here already, and it is not old.
    func room(for pose: Pose, _ time: Double) -> Int? {
        for (index, shot) in shots.enumerated() where length(shot.pose.place - pose.place) < 0.25 {
            let off = 2 * acos(min(1, abs(dot(shot.pose.turn, pose.turn))))
            if off < 0.26 { return time - shot.takenAt > 6 ? index : nil } // things have changed: the new one takes its place
        }
        if shots.count < Self.most { return shots.count }
        return shots.indices.min { shots[$0].usedAt < shots[$1].usedAt }
    }

    mutating func put(_ shot: Shot, at index: Int) {
        if index < shots.count { shots[index] = shot } else if shots.count < Self.most { shots.append(shot) }
    }

    mutating func move(_ m: simd_float4x4) {
        let turn = simd_quatf(m)
        for i in shots.indices {
            let p: SIMD4<Float> = m * SIMD4<Float>(shots[i].pose.place, 1)
            shots[i].pose = Pose(turn: (turn * shots[i].pose.turn).normalized, place: Vec3(p.x, p.y, p.z))
        }
    }
}
