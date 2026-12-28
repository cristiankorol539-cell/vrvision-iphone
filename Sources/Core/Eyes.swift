import Foundation
import simd

/// The LiDAR's distances as the eyes want them. Never for the finger: here is guessed, and a guess would be a false press.
extension DepthMap {
    /// eye: the picture camera, in the depth camera's directions. The LiDAR sits beside it, so a close hand had two outlines:
    /// each distance goes to its place in the camera's own picture, and what the LiDAR left out is closed.
    func whole(from eye: Vec3, lens: Lens) -> DepthMap {
        guard metres.count == width * height, width > 8, height > 8 else { return self }
        var out = length_squared(eye) > 1e-8 ? moved(to: eye, lens: lens) : self
        for i in 0..<out.metres.count where !(out.metres[i] > 0.05) { out.metres[i] = 0 }
        out.sharpen()
        if out.metres.contains(0) { out.close() }
        return out
    }

    /// The nearest point wins its place.
    private func moved(to eye: Vec3, lens: Lens) -> DepthMap {
        let wide = width, high = height, n = lens.numbers, w = Float(wide), h = Float(high)
        var out = [Float](repeating: 0, count: metres.count)
        for y in 0..<high {
            let v = ((Float(y) + 0.5) / h - n.w) / n.y
            for x in 0..<wide {
                let m = metres[y * wide + x]
                guard m > 0.05, m < 50 else { continue }
                let away = m + eye.z
                guard away > 0.05 else { continue }
                let u = ((Float(x) + 0.5) / w - n.z) / n.x
                let toX = ((u * m - eye.x) / away * n.x + n.z) * w, toY = ((v * m + eye.y) / away * n.y + n.w) * h
                guard toX >= 0, toY >= 0, toX < w, toY < h else { continue }
                let i = Int(toY) * wide + Int(toX)
                if out[i] == 0 || away < out[i] { out[i] = away }
            }
        }
        return DepthMap(width: wide, height: high, metres: out)
    }

    /// Between a thing and what lies behind it ARKit draws a slope that is not there: around a hand it would be a rainbow.
    private mutating func sharpen() {
        let wide = width, high = height, from = metres
        from.withUnsafeBufferPointer { o in
            for y in 3..<(high - 3) {
                for x in 3..<(wide - 3) {
                    let i = y * wide + x, own = o[i]
                    if own == 0 { continue }
                    var low = own, far = own
                    for step in 1...3 {
                        let a = o[i - step], b = o[i + step], c = o[i - step * wide], d = o[i + step * wide]
                        if a > 0 { low = min(low, a); far = max(far, a) }
                        if b > 0 { low = min(low, b); far = max(far, b) }
                        if c > 0 { low = min(low, c); far = max(far, c) }
                        if d > 0 { low = min(low, d); far = max(far, d) }
                    }
                    if far > low * 1.15, own > low * 1.04, own < far * 0.96 { metres[i] = own - low < far - own ? low : far }
                }
            }
        }
    }

    /// Close to a thing a gap belongs to it, further away to what lies behind. What is too far from everything known stays open.
    private mutating func close(own: Int32 = 7, most: Int32 = 40) {
        let wide = width, high = height, count = wide * high
        // Moving the points tore cracks of one point into close things.
        let torn = metres
        for y in 1..<(high - 1) {
            for x in 1..<(wide - 1) {
                let i = y * wide + x
                if torn[i] > 0 { continue }
                let near = SIMD4<Float>(torn[i - 1], torn[i + 1], torn[i - wide], torn[i + wide])
                var low = Float.infinity
                for k in 0..<4 where near[k] > 0 { low = min(low, near[k]) }
                var sum: Float = 0, known: Float = 0
                for k in 0..<4 where near[k] > 0 && near[k] < low * 1.08 { sum += near[k]; known += 1 }
                if known >= 2 { metres[i] = sum / known }
            }
        }
        // How far the nearest known point is, 3 a step and 4 across a corner, and what it is.
        var away = [Int32](repeating: 0, count: count), beside = metres
        for i in 0..<count where metres[i] == 0 { away[i] = 1 << 20 }
        away.withUnsafeMutableBufferPointer { f in
            beside.withUnsafeMutableBufferPointer { o in
                func look(_ i: Int, _ j: Int, _ step: Int32) {
                    let d = f[j] + step
                    if d < f[i] || (d == f[i] && o[j] > o[i]) { f[i] = d; o[i] = o[j] }
                }
                for y in 0..<high {
                    for x in 0..<wide {
                        let i = y * wide + x
                        if f[i] == 0 { continue }
                        if x > 0 { look(i, i - 1, 3) }
                        if y > 0 {
                            look(i, i - wide, 3)
                            if x > 0 { look(i, i - wide - 1, 4) }
                            if x < wide - 1 { look(i, i - wide + 1, 4) }
                        }
                    }
                }
                for y in stride(from: high - 1, through: 0, by: -1) {
                    for x in stride(from: wide - 1, through: 0, by: -1) {
                        let i = y * wide + x
                        if f[i] == 0 { continue }
                        if x < wide - 1 { look(i, i + 1, 3) }
                        if y < high - 1 {
                            look(i, i + wide, 3)
                            if x > 0 { look(i, i + wide - 1, 4) }
                            if x < wide - 1 { look(i, i + wide + 1, 4) }
                        }
                    }
                }
            }
        }
        let behind = background()
        for i in 0..<count where away[i] > 0 { metres[i] = away[i] <= own * 3 ? beside[i] : away[i] <= most * 3 ? behind[i] : 0 }
        // Copied points make stripes: smooth them, but not across the edge of a thing.
        metres.withUnsafeMutableBufferPointer { o in
            for _ in 0..<4 {
                for y in 1..<(high - 1) {
                    for x in 1..<(wide - 1) {
                        let i = y * wide + x, own = o[i]
                        if away[i] == 0 || own == 0 { continue }
                        var sum = own, known: Float = 1
                        for row in -1...1 {
                            for column in -1...1 where row != 0 || column != 0 {
                                let other = o[i + row * wide + column]
                                if abs(other - own) < own * 0.08 { sum += other; known += 1 }
                            }
                        }
                        o[i] = sum / known
                    }
                }
            }
        }
    }

    /// The mean of the far ones: what is much nearer stands in front and does not count.
    private static func far(_ four: SIMD4<Float>, _ weight: SIMD4<Float>) -> Float {
        let edge = four.max() * 0.85
        var sum: Float = 0, all: Float = 0
        for k in 0..<4 where four[k] > edge && four[k] > 0 { sum += four[k] * weight[k]; all += weight[k] }
        return all > 0 ? sum / all : 0
    }

    /// Every gap closed with what lies around and behind it: made smaller and smaller, and then back into the gaps.
    private func background() -> [Float] {
        var steps: [(wide: Int, high: Int, metres: [Float])] = [(width, height, metres)]
        while steps.count < 7 {
            let from = steps[steps.count - 1], wide = (from.wide + 1) / 2, high = (from.high + 1) / 2
            var out = [Float](repeating: 0, count: wide * high)
            for y in 0..<high {
                for x in 0..<wide {
                    let x0 = 2 * x, y0 = 2 * y * from.wide, right = x0 + 1 < from.wide, below = 2 * y + 1 < from.high
                    out[y * wide + x] = Self.far(SIMD4(from.metres[y0 + x0], right ? from.metres[y0 + x0 + 1] : 0,
                                                       below ? from.metres[y0 + from.wide + x0] : 0, right && below ? from.metres[y0 + from.wide + x0 + 1] : 0), SIMD4(1, 1, 1, 1))
                }
            }
            steps.append((wide, high, out))
        }
        var last = steps[steps.count - 1]
        for step in stride(from: steps.count - 2, through: 0, by: -1) {
            var out = steps[step]
            for y in 0..<out.high {
                let row = min(last.high - 1, y / 2) * last.wide, other = max(0, min(last.high - 1, y / 2 + (y % 2 == 1 ? 1 : -1))) * last.wide
                for x in 0..<out.wide where out.metres[y * out.wide + x] == 0 {
                    let column = min(last.wide - 1, x / 2), next = max(0, min(last.wide - 1, x / 2 + (x % 2 == 1 ? 1 : -1)))
                    out.metres[y * out.wide + x] = Self.far(SIMD4(last.metres[row + column], last.metres[row + next], last.metres[other + column], last.metres[other + next]), SIMD4(9, 3, 3, 1))
                }
            }
            last = out
        }
        return last.metres
    }
}
