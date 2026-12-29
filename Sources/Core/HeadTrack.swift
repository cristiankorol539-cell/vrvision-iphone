import Foundation
import simd

/// Head rotation (view -> world, y up) with a short history, so we can ask
/// "where was the head when this camera frame was taken?".
struct HeadTrack {
    static let kept = 600          // six seconds: the camera may pause that long, and the windows must stay in their places
    static let maxAhead = 0.045    // seconds
    static let predictFrom = 0.04

    private var samples: [(t: Double, q: simd_quatf, rate: Vec3?)] = []

    var isEmpty: Bool { samples.isEmpty }

    /// rate: how fast the head turns at this very moment, around the axes of the world, radians a second.
    mutating func add(_ t: Double, _ q: simd_quatf, rate: Vec3? = nil) {
        if let last = samples.last, t <= last.t { return }
        samples.append((t, q, rate))
        if samples.count > Self.kept { samples.removeFirst(samples.count - Self.kept) }
    }

    func at(_ t: Double) -> simd_quatf {
        guard let first = samples.first, let last = samples.last else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        if t <= first.t || samples.count == 1 { return first.q }
        if t >= last.t {
            // Predict from the last ~40 ms, in two halves: a head that is slowing down is followed less far,
            // or the room would swing on for a moment when it stops.
            let early = samples.last { last.t - $0.t >= Self.predictFrom } ?? first
            let middle = samples.last { last.t - $0.t >= Self.predictFrom / 2 } ?? first
            let ahead = Float(min(t - last.t, Self.maxAhead)), gap = Float(last.t - middle.t)
            let late: Vec3 = Self.spin(from: middle.q, to: last.q) / gap
            // The sensor tells the speed of this moment, the way of the last 20 ms only what it was a moment ago.
            if let rate = last.rate, let before = middle.rate, length(rate - late) < 0.4 + 0.5 * length(late) {
                let push: Vec3 = (rate - before) / gap, slows = dot(push, rate) < 0
                let on: Vec3 = rate * ahead + push * (ahead * ahead * (slows ? 0.5 : 0.3))
                let angle: Float = length(on)
                if angle < 1e-6 || dot(on, rate) < 0 { return last.q }
                return (simd_quatf(angle: angle, axis: on / angle) * last.q).normalized
            }
            let speed: Float = length(late)
            if speed < 1e-4 { return last.q }
            let way: Vec3 = late / speed
            var change: Float = 0
            if middle.t > early.t {
                let before: Vec3 = Self.spin(from: early.q, to: middle.q) / Float(middle.t - early.t)
                change = min(0, (speed - dot(before, way)) / gap)
            }
            let goes: Float = max(0, speed + change * (gap + ahead) / 2)
            return (simd_quatf(angle: goes * ahead, axis: way) * last.q).normalized
        }
        var i = samples.count - 1
        while samples[i - 1].t > t { i -= 1 }
        let a = samples[i - 1], b = samples[i]
        return Self.turn(from: a.q, to: b.q, by: Float((t - a.t) / (b.t - a.t)))
    }

    /// The turn from a to b: its axis, as long as its angle.
    static func spin(from a: simd_quatf, to b: simd_quatf) -> Vec3 {
        var delta = b * a.inverse
        if delta.real < 0 { delta = simd_quatf(vector: -delta.vector) }
        let size: Float = length(delta.imag)
        if size < 1e-7 { return Vec3(repeating: 0) }
        let angle: Float = 2 * atan2(size, delta.real)
        return delta.imag * (angle / size)
    }

    /// by: 0 = a, 1 = b, more than 1 = further in the same direction.
    static func turn(from a: simd_quatf, to b: simd_quatf, by part: Float) -> simd_quatf {
        var delta = b * a.inverse
        if delta.real < 0 { delta = simd_quatf(vector: -delta.vector) }
        let size = length(delta.imag)
        if size < 1e-6 { return b }
        let angle = 2 * atan2(size, delta.real)
        return (simd_quatf(angle: angle * part, axis: delta.imag / size) * a).normalized
    }
}

/// Turns what the motion sensor says into the head rotation.
struct Attitude {
    private var inverted: Bool?

    /// The phone lies in landscape, its lower end is on the right: columns are the view's x, y, z.
    static let viewToPhone = simd_quatf(simd_float3x3(Vec3(0, -1, 0), Vec3(1, 0, 0), Vec3(0, 0, 1)))
    static let zUpToYUp = simd_quatf(angle: -.pi / 2, axis: Vec3(1, 0, 0))

    /// Which way the sensor's quaternion turns is checked with gravity: it must point down.
    mutating func head(_ q: simd_quatf, gravity: Vec3) -> simd_quatf {
        if inverted == nil {
            let as_is = -q.act(gravity).z
            let other = -q.inverse.act(gravity).z
            // The phone works gravity out from this very rotation, so the right way gives 1 almost
            // exactly, and a small difference is enough. Too alike: wait for the head to move.
            if max(as_is, other) > 0.98, abs(as_is - other) > 0.05 { inverted = other > as_is }
        }
        return Self.zUpToYUp * (inverted == true ? q.inverse : q) * Self.viewToPhone
    }
}
