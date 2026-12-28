import CoreVideo
import Vision
import simd

/// Finds the hand in the picture with Apple's own hand tracking. A hand is small in the 0.5x
/// picture, so we look at pieces of it, and then follow the piece with the hand.
final class HandFinder {
    struct Found {
        var tip: Vec2     // places in the picture, 0...1, y down
        var inner: Vec2   // on the finger, a bit before the tip: safer for the depth
        var pointing: Bool
        var hands: [(place: Vec2, closed: Bool, tight: Bool, loose: Bool, tips: [Vec2])] // place: between the thumb and the index finger; loose: almost closed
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
    private var last: Vec2? // where your hand was
    private var crowdedUntil = 0
    private var doubts = 0  // pictures in a row in which your hand was known only by its place
    private(set) var strangers = 0 // hands of other people that were left out

    /// eased: the LiDAR is on, see HandShape.points
    /// holding: a hand holds a window. Do not let go at the first doubt, and look for the other hand.
    /// mine: says whether this is your own hand. It also gets the aspect of the picture.
    func look(at pixels: CVPixelBuffer, eased: Bool, holding: Bool, mine: (HandShape, Float) -> Bool) -> Found? {
        turn += 1
        // Other people's hands must not take the places of yours.
        request.maximumHandCount = turn < crowdedUntil ? 4 : 2
        let aspect = Float(CVPixelBufferGetWidth(pixels)) / Float(CVPixelBufferGetHeight(pixels))
        func yours(_ all: [HandShape]) -> [HandShape] {
            var own = all.filter { mine($0, aspect) }
            // One bad measurement does not make your hand a stranger's: it is still where it was a moment ago.
            if !own.isEmpty { doubts = 0 } else if let last, doubts < 6, let same = all.min(by: { length($0.indexBase - last) < length($1.indexBase - last) }),
                                                   length(same.indexBase - last) < 0.12 { doubts += 1; own = [same] }
            if own.count < all.count { strangers += 1; crowdedUntil = turn + 90 }
            guard let last else { return own }
            return own.sorted { length($0.indexBase - last) < length($1.indexBase - last) } // the one we followed comes first
        }
        let piece = holding && turn % 3 == 0 ? Self.pieces[0] : follow ?? Self.pieces[turn % Self.pieces.count]
        var hands = yours(shapes(in: pixels, piece: piece))
        // In the whole picture a hand is small. The one that holds the window is missing: look where it was.
        if holding, let follow, let last, piece == Self.pieces[0], !hands.contains(where: { length($0.indexBase - last) < 0.2 }) {
            let again = yours(shapes(in: pixels, piece: follow))
            for one in again.reversed() where !hands.contains(where: { length($0.indexBase - one.indexBase) < 0.1 }) { hands.insert(one, at: 0) }
        }
        // Lost it: it cannot be far, so look at once at the part where hands usually are.
        if hands.isEmpty, follow != nil { hands = yours(shapes(in: pixels, piece: Self.pieces[2])) }
        let best = hands.first { $0.points(already: pointing, eased: eased) } ?? hands.first
        guard let hand = best else {
            follow = nil
            pointing = false
            last = nil
            return nil
        }
        pointing = hand.points(already: pointing, eased: eased)
        last = hand.indexBase
        follow = Self.around(hand, aspect: aspect)
        if holding, hands.count > 1 { follow = follow!.union(Self.around(hands[0] == hand ? hands[1] : hands[0], aspect: aspect)) }
        func place(_ p: Vec2) -> Vec2 { Vec2(p.x / aspect, p.y) }
        return Found(tip: place(hand.indexTip), inner: place(hand.indexTip + (hand.indexJoint - hand.indexTip) * 0.35), pointing: pointing,
                     hands: hands.map { shape in
                         let middle = shape.thumbTip.map { ($0 + shape.indexTip) / 2 } ?? shape.indexTip
                         // A finger that points straight ahead looks short, and its tip comes near the thumb too.
                         let gap: Float = shape.gap ?? 9
                         let pinch: Float = shape.thumbTip.map { length($0 - shape.indexTip) / max(0.001, length($0 - shape.indexBase)) } ?? 9
                         let tight: Bool = gap < 0.42 && pinch < 0.65
                         let closed: Bool = holding ? gap < 0.65 : tight
                         let loose: Bool = closed || gap < 0.58 && pinch < 0.8
                         let tips: [Vec2] = shape.thumbTip.map { [place($0), place(shape.indexTip)] } ?? []
                         return (place(middle), closed, tight, loose, tips)
                     })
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
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let left = Int(piece.minX * CGFloat(width)) / 16 * 16, top = Int(piece.minY * CGFloat(height)) / 2 * 2
        let w = min(width - left, Int(piece.width * CGFloat(width))) / 16 * 16
        let h = min(height - top, Int(piece.height * CGFloat(height))) / 2 * 2
        guard w >= 64, h >= 64 else { return [] }

        // The same memory, only a smaller window into it: nothing is copied.
        var made: CVPixelBuffer?
        let format = CVPixelBufferGetPixelFormatType(pixels)
        if CVPixelBufferGetPlaneCount(pixels) == 2 {
            guard let light = CVPixelBufferGetBaseAddressOfPlane(pixels, 0), let colour = CVPixelBufferGetBaseAddressOfPlane(pixels, 1) else { return [] }
            let lightRow = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), colourRow = CVPixelBufferGetBytesPerRowOfPlane(pixels, 1)
            var starts: [UnsafeMutableRawPointer?] = [light + top * lightRow + left, colour + top / 2 * colourRow + left]
            var widths = [w, w / 2], heights = [h, h / 2], rows = [lightRow, colourRow]
            CVPixelBufferCreateWithPlanarBytes(nil, w, h, format, nil, 0, 2, &starts, &widths, &heights, &rows, nil, nil, nil, &made)
        } else {
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return [] }
            let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
            CVPixelBufferCreateWithBytes(nil, w, h, format, base + top * rowBytes + left * 4, rowBytes, nil, nil, nil, &made)
        }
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
                             indexTip: indexTip, middleBase: middleBase, middleTip: middleTip,
                             thumbTip: at(.thumbTip), littleBase: at(.littleMCP))
        }
    }
}
