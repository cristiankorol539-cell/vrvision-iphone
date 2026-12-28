import Foundation
import simd

/// Pressing with one finger: stay on the button until it is full. Where the LiDAR sees the
/// finger, a push forward, like on a real button, does it at once.
struct Press {
    enum Way { case none, push, hold }
    struct Result { var progress: Float = 0; var pressed = false; var way = Way.none }

    static let depth: Float = 0.035 // metres forward
    static let back: Float = 0.02   // and back again before the next press
    static let window = 0.7         // seconds: a slow drift is not a push
    static let settle = 0.12        // first be on the button, then push
    static let jump: Float = 0.12   // between two measurements: that was not the finger
    static let grace = 0.12
    static let median = 5           // measurements: takes the trembling out of the depth
    static let deepFor = 3          // measurements in a row
    static let moved: Float = 0.09  // radians: still the same place
    static let movedOnPage: Float = 0.055 // a page has no buttons we know of: only the place counts
    static let patience = 0.2       // seconds beside the button, or unseen: nobody holds a finger perfectly still

    var holdTime = 0.7
    /// The finger has just left the button and may come back: the ring waits.
    var waits: Bool { leftAt != nil }

    private var target: Int?
    private var entered = 0.0
    private var raw: [Float] = []
    private var path: [(t: Double, d: Float)] = [] // steadied
    private var jumps = 0
    private var deep = 0
    private var peak: Float?   // pressed by pushing: the furthest place since then
    private var ringSpent = false // after a press the ring starts again only on another button
    private var holdFrom = 0.0
    private var holdAt = Vec3(0, 0, -1)
    private var pushAt = Vec3(0, 0, -1)
    private var leftAt: Double?
    private var lastAt = 0.0, step = 0.0
    private var shown: Float = 0

    /// target: the button under the finger. tip: its direction. distance: of the finger tip, if known.
    /// repeats: goes on pressing while the finger stays (plus and minus).
    /// roams: the target is a whole page, so another place on it is another button.
    mutating func update(t: Double, target: Int?, tip: Vec3, distance: Float?, repeats: Bool = false, roams: Bool = false) -> Result {
        let gap = max(0, t - lastAt)
        lastAt = t
        step = min(0.1, gap)
        if target != self.target {
            if self.target != nil, ringSpent || shown > 0.15, t - (leftAt ?? t) < Self.patience {
                if leftAt == nil { leftAt = t }
                holdFrom += gap
                return Result(progress: shown, pressed: false, way: .hold)
            }
            self.target = target
            entered = t
            forget()
            ringSpent = false
            holdFrom = t
            holdAt = tip
            pushAt = tip
            shown = 0
        } else if gap > 0.1 { holdFrom += gap - 0.05 } // not seen for a moment: that time does not count
        leftAt = nil
        guard target != nil else { return Result() }
        // Wandering over the page, the hand comes closer and goes away: that is no push.
        if roams, length(tip - pushAt) > 0.035 { forget(); entered = t; pushAt = tip }

        var pushed = Result()
        if let d = distance {
            if let last = raw.last, abs(d - last) > Self.jump {
                jumps += 1
                // It really is somewhere else now: start again, this is no press.
                if jumps >= 3 { forget(); entered = t; pushed = measure(t, d) }
            } else {
                jumps = 0
                pushed = measure(t, d)
            }
        }
        if pushed.pressed { holdAt = tip; shown = 0; return pushed }
        var held = hold(t, tip, roams)
        shown = held.pressed ? 0 : held.progress
        if held.pressed, repeats { ringSpent = false; holdFrom = t }
        // A push shows only when it is well on its way: the trembling of the depth must not flicker.
        if pushed.progress > 0.4, pushed.progress > held.progress { held.progress = pushed.progress }
        return held
    }

    private mutating func forget() {
        raw = []
        path = []
        jumps = 0
        deep = 0
        peak = nil
    }

    private mutating func measure(_ t: Double, _ d: Float) -> Result {
        deep = path.isEmpty ? 0 : deep
        raw = Array((raw + [d]).suffix(Self.median))
        path.append((t, raw.sorted()[raw.count / 2]))
        path.removeAll { $0.t < t - Self.window }
        return push(t, now: path[path.count - 1].d)
    }

    private mutating func push(_ t: Double, now: Float) -> Result {
        var result = Result(progress: 0, pressed: false, way: .push)
        if let far = peak {
            if now < far - Self.back { peak = nil; path = [(t, now)]; deep = 0 } else { peak = max(far, now) }
            return result
        }
        let start = path.map(\.d).min() ?? now
        let way = now - start
        result.progress = min(1, max(0, way / Self.depth))
        deep = way >= Self.depth ? deep + 1 : 0
        if deep >= Self.deepFor, t - entered >= Self.settle {
            peak = now
            deep = 0
            ringSpent = true
            result.pressed = true
        }
        return result
    }

    private mutating func hold(_ t: Double, _ tip: Vec3, _ roams: Bool) -> Result {
        var result = Result(progress: 0, pressed: false, way: .hold)
        if ringSpent {
            guard roams, length(tip - holdAt) > 0.04 else { return result }
            ringSpent = false
            holdFrom = t
            holdAt = tip
        }
        if length(tip - holdAt) > (roams ? Self.movedOnPage : Self.moved) { holdFrom = t; holdAt = tip }
        holdAt += (tip - holdAt) * Float(min(1, step * 0.7)) // an arm gets tired and sinks slowly
        let part = (t - holdFrom - Self.grace) / (holdTime - Self.grace)
        result.progress = Float(min(1, max(0, part)))
        if part >= 1 { result.pressed = true; ringSpent = true; holdAt = tip }
        return result
    }
}

/// The joints we need, in the picture (x already multiplied by its aspect, y down).
struct HandShape: Equatable {
    var wrist: Vec2
    var indexBase: Vec2
    var indexJoint: Vec2 // the last one before the tip
    var indexTip: Vec2
    var middleBase: Vec2
    var middleTip: Vec2
    var thumbTip: Vec2?
    var littleBase: Vec2?

    /// Between the thumb and the index finger, in sizes of the palm: 0.4 and less when they touch.
    var gap: Float? {
        guard let thumbTip else { return nil }
        let palm = max(littleBase.map { length($0 - indexBase) } ?? 0, length(wrist - middleBase) * 0.8)
        return length(thumbTip - indexTip) / max(1e-5, palm)
    }

    private func reach(_ tip: Vec2, _ base: Vec2) -> Float { length(tip - wrist) / max(1e-5, length(base - wrist)) }

    /// The index finger is stretched out, further than the middle one. already: do not let go at the first doubt.
    /// eased: with the LiDAR a finger may point straight away from the camera and look shorter.
    func points(already: Bool, eased: Bool) -> Bool {
        let index = reach(indexTip, indexBase)
        let ahead = index - reach(middleTip, middleBase)
        let (long, more): (Float, Float) = eased ? (1.08, 0.06) : (1.27, 0.32)
        return already ? index > long - 0.08 && ahead > more - 0.16 : index > long && ahead > more
    }
}

/// Steady when the finger is still, quick when it moves (one-euro idea).
struct SteadyDirection {
    private(set) var value: Vec3?
    private var time = 0.0
    private var doubted = false

    mutating func add(_ target: Vec3, _ t: Double) -> Vec3 {
        defer { time = t }
        guard let from = value, t - time < 0.35 else { value = target; doubted = false; return target }
        // One wild picture: stay, the next one tells whether the hand really went there.
        let step = length(target - from)
        if step <= 0.06 { doubted = false } else if !doubted { doubted = true; return from }
        let dt = Float(min(0.2, max(0.005, t - time)))
        let speed = step / dt
        let k = 1 - exp(-2 * .pi * (1.6 + 5 * speed) * dt)
        let next = normalize(from + (target - from) * k)
        value = next
        return next
    }
}
