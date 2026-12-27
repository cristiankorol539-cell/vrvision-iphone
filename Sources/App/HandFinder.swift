import CoreVideo
import Vision

/// Finds the hand in the picture with Apple's own hand tracking. A hand is small in the 0.5x
/// picture, so we look at pieces of it, and then follow the piece with the hand.
final class HandFinder {
    struct Found {
        var tip: Vec2     // places in the picture, 0...1, y down
        var inner: Vec2   // on the finger, a bit before the tip: safer for the depth
        var pointing: Bool
    }

    private static let pieces = [
        CGRect(x: 0, y: 0, width: 1, height: 1),
        CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6),
        CGRect(x: 0.15, y: 0.35, width: 0.7, height: 0.65), // hands come from below
    ]
    private static let sure: VNConfidence = 0.3

    private let request: VNDetectHumanHandPoseRequest = {
        let request = VNDetectHumanHandPoseRequest()
        request.maximumHandCount = 2
        return request
    }()
    private var follow: CGRect?
    private var turn = 0
    private var pointing = false

    /// eased: the LiDAR is on, see HandShape.points
    func look(at pixels: CVPixelBuffer, eased: Bool) -> Found? {
        let piece = follow ?? Self.pieces[turn % Self.pieces.count]
        if follow == nil { turn += 1 }
        var hands = shapes(in: pixels, piece: piece)
        // Lost it: it cannot be far, so look at once at the part where hands usually are.
        if hands.isEmpty, follow != nil { hands = shapes(in: pixels, piece: Self.pieces[2]) }
        let aspect = Float(CVPixelBufferGetWidth(pixels)) / Float(CVPixelBufferGetHeight(pixels))
        let best = hands.first { $0.points(already: pointing, eased: eased) } ?? hands.first
        guard let hand = best else {
            follow = nil
            pointing = false
            return nil
        }
        pointing = hand.points(already: pointing, eased: eased)
        follow = Self.around(hand, aspect: aspect)
        func place(_ p: Vec2) -> Vec2 { Vec2(p.x / aspect, p.y) }
        return Found(tip: place(hand.indexTip), inner: place(hand.indexTip + (hand.indexJoint - hand.indexTip) * 0.35), pointing: pointing)
    }

    private static func around(_ hand: HandShape, aspect: Float) -> CGRect {
        let all = [hand.wrist, hand.indexBase, hand.indexJoint, hand.indexTip, hand.middleBase, hand.middleTip]
        let low = all.reduce(all[0]) { simd_min($0, $1) }, high = all.reduce(all[0]) { simd_max($0, $1) }
        let middle = (low + high) / 2
        let half = max(0.17, max(high.x - low.x, high.y - low.y) * 1.2) // in heights of the picture
        let box = CGRect(x: CGFloat((middle.x - half) / aspect), y: CGFloat(middle.y - half),
                         width: CGFloat(2 * half / aspect), height: CGFloat(2 * half))
        return box.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// The surest hand first.
    private func shapes(in pixels: CVPixelBuffer, piece: CGRect) -> [HandShape] {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return [] }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        let left = Int(piece.minX * CGFloat(width)) / 16 * 16, top = Int(piece.minY * CGFloat(height)) / 2 * 2
        let w = min(width - left, Int(piece.width * CGFloat(width))) / 16 * 16
        let h = min(height - top, Int(piece.height * CGFloat(height))) / 2 * 2
        guard w >= 64, h >= 64 else { return [] }

        // The same memory, only a smaller window into it: nothing is copied.
        var made: CVPixelBuffer?
        CVPixelBufferCreateWithBytes(nil, w, h, kCVPixelFormatType_32BGRA, base + top * rowBytes + left * 4, rowBytes, nil, nil, nil, &made)
        guard let cut = made else { return [] }
        let handler = VNImageRequestHandler(cvPixelBuffer: cut, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil else { return [] }

        let results = (request.results ?? []).sorted { $0.confidence > $1.confidence }
        return results.compactMap { hand in
            guard let points = try? hand.recognizedPoints(.all) else { return nil }
            func at(_ joint: VNHumanHandPoseObservation.JointName) -> Vec2? {
                guard let p = points[joint], p.confidence > Self.sure else { return nil }
                let x = Float(left) + Float(p.location.x) * Float(w)
                let y = Float(top) + (1 - Float(p.location.y)) * Float(h)
                return Vec2(x, y) / Float(height)
            }
            guard let wrist = at(.wrist) ?? at(.thumbCMC), let indexBase = at(.indexMCP), let indexTip = at(.indexTip),
                  let middleBase = at(.middleMCP), let middleTip = at(.middleTip) ?? at(.middleDIP) ?? at(.middlePIP) else { return nil }
            return HandShape(wrist: wrist, indexBase: indexBase, indexJoint: at(.indexDIP) ?? (indexTip + indexBase) / 2,
                             indexTip: indexTip, middleBase: middleBase, middleTip: middleTip)
        }
    }
}
