import Foundation
import simd

/// Tells a swipe from a hand that only moves: the finger first rests on the page, then flicks
/// away, quickly and straight. Everything slower only moves the dot.
struct Swipe {
    enum Way: Equatable {
        case up, down, left, right // where the finger goes
        var opposite: Way {
            switch self {
            case .up: return .down
            case .down: return .up
            case .left: return .right
            case .right: return .left
            }
        }
    }

    static let restFor = 0.14        // seconds
    static let still: Float = 0.03   // radians: that is still resting
    static let far: Float = 0.12     // about 7 degrees: far enough to be meant
    static let within = 0.14         // seconds to get there: aiming at another place is slower
    static let backAgain = 0.45      // the hand goes back after a swipe: to swipe that way, rest longer
    static let backFor = 2.0

    private var rest = Vec2(repeating: 0), restView = Vec2(repeating: 0)
    private var since = 0.0
    private var left: Double?
    private var resting = false
    private var seen = -Double.infinity
    private var last: (way: Way, t: Double)?

    /// The finger has left its place and may be swiping.
    var moving: Bool { left != nil }
    /// It has rested long enough: a flick counts now.
    func ready(_ t: Double) -> Bool { left != nil || resting && t - since >= Self.restFor }

    /// place: the finger in the room, in radians, x right, y up. view: the same as seen from the head:
    /// when only the head turns, that is no swipe. onPage: whether it points at a page now.
    mutating func update(_ t: Double, place: Vec2, view: Vec2, onPage: Bool) -> Way? {
        if t - seen > 0.25 { left = nil; resting = false }
        seen = t
        if left == nil {
            guard resting, length(place - rest) > Self.still else {
                if !resting, onPage { settle(t, place, view) } else if !onPage { resting = false }
                return nil
            }
            guard t - since >= Self.restFor else {
                resting = false
                if onPage { settle(t, place, view) }
                return nil
            }
            left = t
        }
        guard let from = left else { return nil }
        let way = place - rest
        if t - from > Self.within { stop(t, place, view, onPage); return nil }
        let across = abs(way.x), along = abs(way.y)
        guard max(across, along) >= Self.far else {
            if length(way) < Self.still * 0.6 { left = nil } // it only trembled
            return nil
        }
        let rested = from - since, own = length(view - restView)
        stop(t, place, view, onPage)
        let to: Way
        if along >= across * 1.4 { to = way.y > 0 ? .up : .down }
        else if across >= along * 2.2 { to = way.x > 0 ? .right : .left }
        else { return nil } // crooked
        guard own >= Self.far * 0.5 else { return nil }
        if let last, last.way == to.opposite, t - last.t < Self.backFor, rested < Self.backAgain { return nil }
        last = (to, t)
        return to
    }

    private mutating func settle(_ t: Double, _ place: Vec2, _ view: Vec2) {
        rest = place
        restView = view
        since = t
        resting = true
        left = nil
    }

    private mutating func stop(_ t: Double, _ place: Vec2, _ view: Vec2, _ onPage: Bool) {
        left = nil
        resting = false
        if onPage { settle(t, place, view) }
    }
}

/// Whose hand is it? Yours begins at you: it is within your reach, and its wrist is nearer than its fingers.
enum Owner {
    static let reach: Float = 0.8       // metres from the goggles to your own palm
    static let reachBySize: Float = 0.95 // without the LiDAR we only guess
    static let palmWidth: Float = 0.07, palmLength: Float = 0.09

    /// How far a hand of this size is. focal: focal length / height of the picture.
    static func guess(_ hand: HandShape, focal: Float) -> Float {
        let long = Self.palmLength * focal / max(1e-4, length(hand.middleBase - hand.wrist))
        guard let little = hand.littleBase else { return long }
        // A palm seen from the side looks small in one direction only.
        return min(long, Self.palmWidth * focal / max(1e-4, length(little - hand.indexBase)))
    }

    /// palm, wrist: measured metres, if known.
    static func mine(_ hand: HandShape, guess: Float, palm: Float?, wrist: Float?) -> Bool {
        guard let palm else { return guess < Self.reachBySize }
        if palm > Self.reach, guess > 0.55 { return false } // the LiDAR may have missed a near hand: its size tells
        // Somebody opposite reaches towards you: the arm goes away from you, and up in the picture.
        if let wrist, wrist - palm > 0.07, wrist - palm < 0.35, hand.wrist.y < hand.middleBase.y { return false }
        return true
    }
}

/// How much of the way to take now, so that it looks the same at 60 and at 120 pictures a second.
func ease(_ dt: Double, over seconds: Double) -> Float { Float(1 - exp(-max(0, dt) / seconds)) }

extension Quad {
    /// On the way to another place. nil: it would have to turn over, better appear there.
    func toward(_ goal: Quad, _ part: Float) -> Quad? {
        guard dot(right, goal.right) > 0.2 * length(right) * length(goal.right), dot(down, goal.down) > 0.2 * length(down) * length(goal.down) else { return nil }
        return Quad(corner: corner + (goal.corner - corner) * part, right: right + (goal.right - right) * part, down: down + (goal.down - down) * part)
    }
}