import Foundation
import simd

/// A small grey copy of a camera picture: 0...255.
struct GreyPicture {
    static let width = 240, height = 180
    static let bands = [15..<75, 105..<165] // around a quarter and three quarters of the height
    var dots = [Float](repeating: 0, count: GreyPicture.width * GreyPicture.height)

    /// Only the two bands that are looked at. step: bytes from one point to the next.
    static func from(_ base: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int, step: Int) -> GreyPicture? {
        let across = width / Self.width, down = height / Self.height
        guard across >= 2, down >= 2 else { return nil }
        var made = GreyPicture()
        let x1 = across / 4, x2 = across - 1 - across / 4, y1 = down / 4, y2 = down - 1 - down / 4
        made.dots.withUnsafeMutableBufferPointer { out in
            for band in Self.bands {
                for y in band {
                    let one = base + (y * down + y1) * rowBytes, two = base + (y * down + y2) * rowBytes
                    for x in 0..<Self.width {
                        let a = (x * across + x1) * step, b = (x * across + x2) * step
                        out[y * Self.width + x] = Float(Int(one[a]) + Int(one[b]) + Int(two[a]) + Int(two[b])) * 0.25
                    }
                }
            }
        }
        return made
    }
}

/// When does the camera really take its picture? The stamp tells one moment, but the light was gathered a little later, and the lower
/// rows later than the upper ones. A few turns of the head tell it: the picture must move exactly as the motion sensor does.
/// Without it the windows swim over the room when the head turns, and straight walls lean.
struct CameraClock {
    struct Timing: Equatable {
        var late = 0.0 // seconds from the stamp to the middle row
        var rows = 0.0 // seconds from the first row to the last one
        var isSane: Bool { late > -0.012 && late < 0.03 && abs(rows) < 0.03 }
    }

    /// The least squares of: turn that is missing = late x change of the speed + share x turn. The share is what near things add.
    private struct Sums {
        var aa = 0.0, ab = 0.0, bb = 0.0, ay = 0.0, by = 0.0, yy = 0.0, n = 0.0

        mutating func add(_ a: Double, _ b: Double, _ y: Double) {
            let keeps = 0.998
            aa = aa * keeps + a * a; ab = ab * keeps + a * b; bb = bb * keeps + b * b
            ay = ay * keeps + a * y; by = by * keeps + b * y; yy = yy * keeps + y * y
            n = n * keeps + 1
        }

        /// late, share, how far off late may be, how far off one look is.
        var answer: (late: Double, share: Double, error: Double, spread: Double)? {
            let whole = aa * bb - ab * ab
            guard n > 40, bb > 0, whole > 1e-6 * aa * bb else { return nil }
            let late = (ay * bb - by * ab) / whole, share = (by * aa - ay * ab) / whole
            let spread = max(1e-10, (yy - late * ay - share * by) / n)
            return (late, share, (spread * bb / whole).squareRoot(), spread.squareRoot())
        }
    }

    private(set) var timing: Timing
    private(set) var looks = 0 // how many pictures have told something
    private(set) var sure = false
    private var last: (t: Double, picture: GreyPicture)?
    private var sums = [Sums(), Sums()]

    init(_ known: Timing = Timing()) { timing = known.isSane ? known : Timing() }

    /// Is this moment worth a look? Only a turning head tells something.
    static func turns(at t: Double, _ head: (Double) -> simd_quatf) -> Bool {
        length(HeadTrack.spin(from: head(t - 0.02), to: head(t))) > 0.02 * 0.15
    }

    /// head: the rotation by the motion sensor, view -> world.
    mutating func look(_ picture: GreyPicture, _ lens: Lens, at t: Double, _ head: (Double) -> simd_quatf) {
        let before = last
        last = (t, picture)
        guard let old = before, t - old.t > 0.008, t - old.t < 0.05 else { return }
        /// Turns what is seen now into what was seen then, if both pictures were taken that much later.
        func way(_ late: Double) -> simd_quatf { (head(old.t + late).inverse * head(t + late)).normalized }
        func spin(_ q: simd_quatf) -> Vec3 { HeadTrack.spin(from: simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), to: q) }
        let step = 0.004, middle = way(0), change: Vec3 = (spin(way(step)) - spin(way(-step))) / Float(2 * step)
        let turn = spin(middle)
        guard abs(change.y) > 0.03 || abs(turn.y) > 0.004, abs(change.x) + abs(change.z) < 0.3 + 1.5 * abs(change.y), length(turn) < 0.12 else { return }
        var told = 0
        for (index, band) in GreyPicture.bands.enumerated() {
            guard let missing = Self.missing(old.picture, picture, lens, middle, band) else { continue }
            let y = Double(missing), a = Double(change.y), b = Double(turn.y)
            if let known = sums[index].answer, sums[index].n > 80, abs(y - known.late * a - known.share * b) > 4 * known.spread + 0.0002 { continue } // somebody walks by
            sums[index].add(a, b, y)
            told += 1
        }
        guard told == 2 else { return }
        looks += 1
        guard let upper = sums[0].answer, let lower = sums[1].answer, upper.error < 0.0012, lower.error < 0.0012 else { return }
        let found = Timing(late: (upper.late + lower.late) / 2, rows: (lower.late - upper.late) * 2) // the bands are half a picture apart
        guard found.isSane else { return }
        sure = true
        timing.late += (found.late - timing.late) * 0.03
        timing.rows += (found.rows - timing.rows) * 0.03
    }

    /// How much further (radians, around the view's y axis) the picture has turned than the sensor says.
    private static func missing(_ old: GreyPicture, _ new: GreyPicture, _ lens: Lens, _ way: simd_quatf, _ band: Range<Int>) -> Float? {
        let wide = GreyPicture.width, high = GreyPicture.height
        let fx = lens.focal.x * Float(wide), fy = lens.focal.y * Float(high), cx = lens.centre.x * Float(wide), cy = lens.centre.y * Float(high)
        guard fx > 1, fy > 1 else { return nil }
        var more: Float = 0
        return old.dots.withUnsafeBufferPointer { a -> Float? in
            new.dots.withUnsafeBufferPointer { b -> Float? in
                for _ in 0..<3 {
                    let m = simd_float3x3(simd_quatf(angle: more, axis: Vec3(0, 1, 0)) * way)
                    var s11: Float = 0, s12: Float = 0, s22: Float = 0, b1: Float = 0, b2: Float = 0
                    for y in stride(from: band.lowerBound + 2, to: band.upperBound - 2, by: 2) {
                        let up = (cy - Float(y) - 0.5) / fy
                        for x in stride(from: 6, to: wide - 6, by: 1) {
                            let at = y * wide + x, slope = (b[at + 1] - b[at - 1]) * 0.5
                            if abs(slope) < 1 || abs(slope) > 40 { continue } // an even wall tells nothing
                            let ray = Vec3((Float(x) + 0.5 - cx) / fx, up, -1)
                            let r: Vec3 = m * ray
                            guard r.z < -0.2 else { continue }
                            let px = r.x / -r.z, py = r.y / -r.z
                            let u = cx + px * fx - 0.5, v = cy - py * fy - 0.5
                            guard u >= 1, v >= Float(band.lowerBound), u < Float(wide - 2), v < Float(band.upperBound - 1) else { continue }
                            let iu = Int(u), iv = Int(v), du = u - Float(iu), dv = v - Float(iv), i = iv * wide + iu
                            let first = a[i] + (a[i + 1] - a[i]) * du, second = a[i + wide] + (a[i + wide + 1] - a[i + wide]) * du
                            let e = b[at] - (first + (second - first) * dv)
                            if abs(e) > 40 { continue } // something else is there now
                            let g = -slope * (1 + px * px) * fx
                            s11 += g * g; s12 += g; s22 += 1; b1 += g * e; b2 += e
                        }
                    }
                    let whole = s11 * s22 - s12 * s12
                    guard s22 > 300, s11 > 3e7, whole > 0.05 * s11 * s22 else { return nil }
                    more += (b1 * s22 - b2 * s12) / whole
                    guard abs(more) < 0.03 else { return nil }
                }
                return more
            }
        }
    }
}

/// How long the camera may gather light for one picture. Short: nothing is smeared when the head turns. But a lamp flickers a hundred
/// times a second, so by lamplight it is a hundredth or nothing, and in the dark the camera needs all its time.
enum Shutter {
    static let steps: [(seconds: Double, most: Double)] = [(1.0 / 200, 280), (1.0 / 100, 2300), (1.0 / 60, 3200)] // up to which sensitivity

    /// seconds, sensitivity: how the camera takes its pictures now. limit: what it was told last. nil: as long as it likes.
    static func limit(seconds: Double, sensitivity: Float, limit now: Double?, most: Float) -> Double? {
        guard seconds > 0, sensitivity > 0 else { return now }
        let need = seconds * Double(sensitivity)
        for step in steps {
            let stays = now.map { $0 <= step.seconds + 1e-6 } ?? false // a gap, or it would go to and fro
            if need / step.seconds < min(step.most, Double(most) * 0.9) * (stays ? 1 : 0.75) { return step.seconds }
        }
        return nil
    }
}
