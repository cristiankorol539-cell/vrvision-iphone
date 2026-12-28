import CoreImage
import Foundation
import Vision
import simd

/// How much lighter the picture is shown in the dark.
struct LowLight {
    enum Mode: Int, CaseIterable {
        case auto, more, lidar, paint, memory // the numbers are kept on the phone: a new mode goes to the end
        var title: String { ["Авто", "Ярче", "Зелёный", "Лидар", "Память"][rawValue] }
        /// The next one behind the button.
        func next(lidar: Bool, room: Bool = true) -> Mode {
            let all: [Mode] = !lidar ? [.auto, .more] : room ? [.auto, .more, .paint, .memory, .lidar] : [.auto, .more, .paint, .lidar]
            return all[((all.firstIndex(of: self) ?? -1) + 1) % all.count]
        }
        /// The LiDAR draws what the camera cannot see.
        var feels: Bool { self == .lidar || self == .paint || self == .memory }
    }

    private(set) var gain: Float = 1

    /// levels: the light at many places of the picture, 0...1.
    static func wanted(_ levels: [Float], _ mode: Mode) -> Float {
        guard !levels.isEmpty else { return 1 }
        // A street lamp must not decide about everything else: not the average, but what most places have.
        let usual = max(0.004, levels.sorted()[levels.count * 6 / 10])
        let goal: Float = mode == .auto ? 0.2 : 0.32, most: Float = mode == .auto ? 8 : 14
        let wanted: Float = goal * (1 - usual) / (usual * (1 - goal))
        return min(most, max(1, wanted))
    }

    /// Slowly, like the eye gets used to the dark.
    mutating func update(_ levels: [Float], _ mode: Mode, dt: Double) {
        guard !levels.isEmpty else { return }
        let part = ease(dt, over: 0.6), from = log(gain)
        gain = exp(from + (log(Self.wanted(levels, mode)) - from) * part)
    }

    /// The same curve as `lift` in the shader: the dark becomes clear, and a lamp stays a lamp.
    static func lift(_ c: Vec3, _ gain: Float) -> Vec3 {
        guard gain > 1.01 else { return c }
        let some = min(1, gain - 1)
        let light = dot(c, Vec3(0.299, 0.587, 0.114))
        let clean = max(0, light - 0.006 * some)
        let next: Float = clean * gain / (1 + clean * (gain - 1))
        let colour = c * (next / max(light, 0.002))
        let keep: Float = 1 - some * 0.45 * (1 - min(1, light * 12)) // colour in the dark is mostly grain
        let mixed: Vec3 = Vec3(repeating: next) + (colour - Vec3(repeating: next)) * keep
        return simd_clamp(mixed, Vec3(repeating: 0), Vec3(repeating: 1))
    }
}

/// Makes dark pictures clear: for photos, for films, and for the eyes that look for the hand.
final class Darkroom {
    private let context: CIContext
    private var cube: (gain: Float, filter: CIFilter)?
    private var pool: (width: Int, height: Int, pool: CVPixelBufferPool)?
    static let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    init(software: Bool = false) { context = CIContext(options: [.useSoftwareRenderer: software, .cacheIntermediates: false]) }

    func lifted(_ image: CIImage, _ gain: Float, calm: Bool = true) -> CIImage {
        guard gain > 1.15 else { return image }
        let step = (gain * 2).rounded() / 2, side = 32
        if cube?.gain != step, let filter = CIFilter(name: "CIColorCubeWithColorSpace") {
            var numbers: [Float] = []
            numbers.reserveCapacity(side * side * side * 4)
            for b in 0..<side { for g in 0..<side { for r in 0..<side {
                let c = LowLight.lift(Vec3(Float(r), Float(g), Float(b)) / Float(side - 1), step)
                numbers += [c.x, c.y, c.z, 1]
            } } }
            filter.setValue(side, forKey: "inputCubeDimension")
            filter.setValue(numbers.withUnsafeBufferPointer { Data(buffer: $0) }, forKey: "inputCubeData")
            filter.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
            cube = (step, filter)
        }
        guard let filter = cube?.filter else { return image }
        let clean = calm ? image.applyingFilter("CINoiseReduction", parameters: ["inputNoiseLevel": 0.03, "inputSharpness": 0.4]).cropped(to: image.extent) : image
        filter.setValue(clean, forKey: kCIInputImageKey)
        defer { filter.setValue(nil, forKey: kCIInputImageKey) } // the camera wants its picture back
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    func jpeg(_ image: CIImage) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return context.jpegRepresentation(of: image, colorSpace: space, options: [:])
    }

    func draw(_ image: CIImage, into pixels: CVPixelBuffer, _ space: CGColorSpace?) {
        context.render(image, to: pixels, bounds: image.extent, colorSpace: space)
    }

    /// Smaller and lighter: enough to find a hand in it.
    func small(_ pixels: CVPixelBuffer, _ gain: Float, width: Int = 960) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: pixels), part = CGFloat(width) / image.extent.width
        let height = Int((image.extent.height * part).rounded())
        if pool?.width != width || pool?.height != height {
            var made: CVPixelBufferPool?
            let what: [CFString: Any] = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: width,
                                         kCVPixelBufferHeightKey: height, kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
            CVPixelBufferPoolCreate(nil, nil, what as CFDictionary, &made)
            guard let made else { return nil }
            pool = (width, height, made)
        }
        var next: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool!.pool, &next)
        guard let next else { return nil }
        let smaller = lifted(image.transformed(by: CGAffineTransform(scaleX: part, y: part)), gain, calm: false)
        context.render(smaller, to: next, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return next
    }

    static func buffer(_ width: Int, _ height: Int, _ format: OSType) -> CVPixelBuffer? {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, format, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &made)
        return made
    }
}

/// Several dark pictures laid over each other make one with far less grain: like the night mode of the camera.
final class NightStack {
    static let count = 10
    private let room: Darkroom
    private let first: CVPixelBuffer? // small and light: in it Vision can see how the picture has moved
    private let gain: Float, small: Int, part: CGFloat
    private(set) var ways: [CGVector] = []
    private var sum: CVPixelBuffer?, spare: CVPixelBuffer?
    private(set) var taken = 0, tried = 0
    var isDone: Bool { taken >= Self.count || tried >= Self.count + 4 }

    init(_ pixels: CVPixelBuffer, _ room: Darkroom, gain: Float) {
        self.room = room
        self.gain = max(2, gain)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        small = min(960, width / 2)
        part = CGFloat(small) / CGFloat(width)
        first = room.small(pixels, self.gain, width: small)
        sum = Darkroom.buffer(width, height, kCVPixelFormatType_64RGBAHalf)
        spare = Darkroom.buffer(width, height, kCVPixelFormatType_64RGBAHalf)
        guard let sum else { return }
        room.draw(CIImage(cvPixelBuffer: pixels), into: sum, Darkroom.linear)
        taken = 1
        tried = 1
    }

    func add(_ pixels: CVPixelBuffer) {
        tried += 1
        guard let sum, let spare, let first, let next = room.small(pixels, gain, width: small), let old = image else { return }
        // The head never stands quite still: first find out how far the picture has moved.
        let request = VNTranslationalImageRegistrationRequest(targetedCVPixelBuffer: next)
        try? VNImageRequestHandler(cvPixelBuffer: first, options: [:]).perform([request])
        guard let found = (request.results?.first as? VNImageTranslationAlignmentObservation)?.alignmentTransform else { return }
        let way = CGVector(dx: found.tx / part, dy: found.ty / part), most = CGFloat(small) / part * 0.06
        ways.append(way)
        guard abs(way.dx) < most, abs(way.dy) < most else { return }
        let moved = CIImage(cvPixelBuffer: pixels).transformed(by: CGAffineTransform(translationX: way.dx, y: way.dy)).composited(over: old).cropped(to: old.extent)
        taken += 1
        let both = old.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": moved, "inputTime": 1 / Double(taken)])
        room.draw(both.cropped(to: old.extent), into: spare, Darkroom.linear)
        (self.sum, self.spare) = (spare, sum)
    }

    var image: CIImage? { sum.map { CIImage(cvPixelBuffer: $0, options: [.colorSpace: Darkroom.linear]) } }
}