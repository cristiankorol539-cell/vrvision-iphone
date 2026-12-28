import CoreMedia
import CoreVideo
import Metal
import QuartzCore
import VideoToolbox

/// Shows the friend what you see: one picture, not the two for your eyes, and packed only once, by the phone's own
/// chip. His browser unpacks exactly this, so nothing is lost on the way a second time.
final class Caster {
    static let width = 1440, height = 1080 // the camera's own shape

    // On the main thread.
    var onConfig: ((String) -> Void)?
    var onPicture: ((_ data: Data, _ whole: Bool, _ time: Double) -> Void)?

    private let queue = DispatchQueue(label: "caster", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let cache: CVMetalTextureCache
    private var pool: CVPixelBufferPool?
    private var lastAt = 0.0
    private let lock = NSLock()
    private var busy = 0, whole = true, bits = 4_000_000

    // Only on the queue.
    private var session: VTCompressionSession?
    private var bitsNow = 0
    private var described = ""

    init?(_ device: MTLDevice) {
        var made: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &made)
        guard let made else { return nil }
        cache = made
    }

    func needWhole() { lock.lock(); whole = true; lock.unlock() }
    func rate(_ next: Int) { lock.lock(); bits = next; lock.unlock() }

    /// Something to draw into, 30 times a second, unless the chip is still busy with the pictures before.
    func canvas(_ now: Double, hot: Bool) -> (pixels: CVPixelBuffer, texture: MTLTexture, keep: CVMetalTexture)? {
        guard now - lastAt > (hot ? 1.0 / 16 : 1.0 / 32) else { return nil }
        lock.lock()
        let free = busy < 3
        lock.unlock()
        guard free else { return nil }
        if pool == nil {
            let what: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey: Self.width, kCVPixelBufferHeightKey: Self.height,
                kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
            ]
            CVPixelBufferPoolCreate(nil, nil, what as CFDictionary, &pool)
        }
        var pixels: CVPixelBuffer?, held: CVMetalTexture?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixels) == kCVReturnSuccess, let pixels,
              CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, .bgra8Unorm, Self.width, Self.height, 0, &held) == kCVReturnSuccess,
              let held, let texture = CVMetalTextureGetTexture(held) else { return nil }
        lastAt = now
        lock.lock()
        busy += 1
        lock.unlock()
        return (pixels, texture, held)
    }

    /// Nothing was drawn after all.
    func drop() { done() }

    /// The drawing is finished: pack it and send it off.
    func pack(_ pixels: CVPixelBuffer, _ time: Double) {
        queue.async { [self] in
            lock.lock()
            let key = whole, wanted = bits
            whole = false
            lock.unlock()
            guard let session = ready(wanted) else { done(); return }
            let how = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
            let status = VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: CMTime(seconds: time, preferredTimescale: 90_000), duration: .invalid,
                                                         frameProperties: how, infoFlagsOut: nil) { [weak self] status, _, sample in
                guard let self else { return }
                self.done()
                if status == noErr, let sample { self.deliver(sample, time); return }
                if key || status != noErr { self.needWhole() } // a picture merely left out breaks nothing
                if status != noErr { self.queue.async { if self.session === session { self.close() } } }
            }
            if status != noErr { // it breaks when the app was in the background: a new one next time
                close()
                needWhole()
            }
        }
    }

    func stop() {
        queue.async { [self] in close() }
        needWhole()
    }

    /// On the queue. Pictures still inside may never be reported: they must not count as busy for ever.
    private func close() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        described = ""
        lock.lock()
        busy = 0
        lock.unlock()
    }

    private func done() { lock.lock(); busy = max(0, busy - 1); lock.unlock() }

    private func ready(_ wanted: Int) -> VTCompressionSession? {
        if session == nil {
            var made: VTCompressionSession?
            VTCompressionSessionCreate(allocator: nil, width: Int32(Self.width), height: Int32(Self.height), codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
                                       imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
            guard let made else { return nil }
            let wishes: [(CFString, CFTypeRef)] = [
                (kVTCompressionPropertyKey_RealTime, true as CFBoolean), (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_H264_High_AutoLevel),
                (kVTCompressionPropertyKey_AllowFrameReordering, false as CFBoolean), // no waiting for later pictures
                (kVTCompressionPropertyKey_ExpectedFrameRate, 30 as CFNumber), (kVTCompressionPropertyKey_MaxKeyFrameInterval, 300 as CFNumber),
                (kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2), (kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
                (kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
            ]
            for (name, value) in wishes { VTSessionSetProperty(made, key: name, value: value) }
            session = made
            bitsNow = 0
            described = ""
        }
        if let session, bitsNow != wanted {
            bitsNow = wanted
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: wanted as CFNumber)
        }
        return session
    }

    private func deliver(_ sample: CMSampleBuffer, _ time: Double) {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let size = CMBlockBufferGetDataLength(block)
        var data = Data(count: size)
        guard size > 0, data.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!) }) == noErr else { return }
        let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let key = !(notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var config: String?
        if key, let what = CMSampleBufferGetFormatDescription(sample),
           let atoms = CMFormatDescriptionGetExtension(what, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
           let head = atoms["avcC"] as? Data, head.count > 4 {
            let bytes = [UInt8](head.prefix(4)) // the first says which edition this is, then: profile, compatibility, level
            config = String(format: "{\"codec\":\"avc1.%02x%02x%02x\",\"description\":\"%@\",\"w\":%d,\"h\":%d}", bytes[1], bytes[2], bytes[3], head.base64EncodedString(), Self.width, Self.height)
        }
        DispatchQueue.main.async {
            if let config { self.onConfig?(config) } // before every whole picture: the friend may have come later
            self.onPicture?(data, key, time)
        }
    }
}
