import AVFoundation
import CoreImage
import Photos

/// Photos and films of what the camera sees, without the windows. They go to the Photos app.
/// A film has no sound: the microphone would make every other sound of the app quiet.
final class Recorder {
    /// Called on the main thread when something is saved, or not.
    var onDone: ((Bool) -> Void)?

    private let queue = DispatchQueue(label: "recorder", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lock = NSLock()
    private var wantsPhoto = false
    private var films = false
    private var busy = false
    private var lastAt = 0.0
    private var light: Float = 1
    private var stacks = false, stackBusy = false

    // Only on the queue.
    private let darkroom = Darkroom()
    private var stack: NightStack?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

    static var allowed: Bool { PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized }

    /// Ask before the phone goes into the goggles: there nobody can press the answer.
    static func ask(_ then: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in DispatchQueue.main.async(execute: then) }
    }

    /// How much lighter it is shown now: photos and films look the same as the view.
    var gain: Float { get { lock.lock(); defer { lock.unlock() }; return light } set { lock.lock(); light = newValue; lock.unlock() } }

    func photo() { lock.lock(); wantsPhoto = true; lock.unlock() }
    func start() { lock.lock(); films = true; lock.unlock() }

    func stop() {
        lock.lock()
        let was = films
        films = false
        lock.unlock()
        if was { queue.async { self.finish() } }
    }

    /// Every picture of the camera, on its thread. Never waits: a picture too many is left out.
    func take(_ frame: CameraFrame) {
        lock.lock()
        let photo = wantsPhoto
        wantsPhoto = false
        let film = films && !busy && frame.time - lastAt > 1.0 / 35
        if film { busy = true; lastAt = frame.time }
        let gain = light, dark = gain > 1.5
        if photo, dark { stacks = true }
        let layer = stacks && !stackBusy
        if layer { stackBusy = true }
        lock.unlock()
        if photo, !dark { queue.async { self.develop(CIImage(cvPixelBuffer: frame.pixels), gain) } }
        if layer { queue.async { self.add(layer: frame.pixels, gain) } }
        guard film else { return }
        queue.async {
            self.lock.lock()
            let still = self.films // or this late picture would begin the next film
            self.lock.unlock()
            if still { self.add(frame.pixels, frame.time, gain) }
            self.lock.lock()
            self.busy = false
            self.lock.unlock()
        }
    }

    // MARK: On the queue

    /// At night ten pictures become one.
    private func add(layer pixels: CVPixelBuffer, _ gain: Float) {
        if let stack { stack.add(pixels) } else { stack = NightStack(pixels, darkroom, gain: gain) }
        let ready = stack!.isDone || stack!.image == nil
        if ready {
            if let image = stack!.image { develop(image, gain) } else { develop(CIImage(cvPixelBuffer: pixels), gain) }
            stack = nil
        }
        lock.lock()
        if ready { stacks = false }
        stackBusy = false
        lock.unlock()
    }

    private func develop(_ image: CIImage, _ gain: Float) {
        guard let data = darkroom.jpeg(darkroom.lifted(image, gain)) else { done(false); return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }, completionHandler: { saved, _ in self.done(saved) })
    }

    private func add(_ pixels: CVPixelBuffer, _ time: Double, _ gain: Float) {
        let at = CMTime(seconds: time, preferredTimescale: 6000)
        if writer == nil {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4")
            guard let made = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { fail(); return }
            let track = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: CVPixelBufferGetWidth(pixels),
                AVVideoHeightKey: CVPixelBufferGetHeight(pixels),
            ])
            track.expectsMediaDataInRealTime = true
            guard made.canAdd(track) else { fail(); return }
            made.add(track)
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                kCVPixelBufferWidthKey as String: CVPixelBufferGetWidth(pixels),
                kCVPixelBufferHeightKey as String: CVPixelBufferGetHeight(pixels),
            ])
            guard made.startWriting() else { fail(); return }
            made.startSession(atSourceTime: at)
            writer = made
            input = track
        }
        if writer?.status == .failed { // the disk is full: say it now, not when the film is over
            lock.lock()
            films = false
            lock.unlock()
            finish()
            return
        }
        guard input?.isReadyForMoreMediaData == true else { return }
        var picture = pixels
        if gain > 1.15, let pool = adaptor?.pixelBufferPool {
            var next: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &next)
            if let next {
                CVBufferPropagateAttachments(pixels, next)
                darkroom.draw(darkroom.lifted(CIImage(cvPixelBuffer: pixels), gain), into: next, CGColorSpace(name: CGColorSpace.itur_709))
                picture = next
            }
        }
        adaptor?.append(picture, withPresentationTime: at)
    }

    private func finish() {
        guard let writer, let input else { done(false); return }
        self.writer = nil
        self.input = nil
        adaptor = nil
        let lost = { try? FileManager.default.removeItem(at: writer.outputURL); self.done(false) }
        guard writer.status == .writing else { lost(); return } // the phone broke it off
        input.markAsFinished()
        writer.finishWriting {
            guard writer.status == .completed else { lost(); return }
            PHPhotoLibrary.shared().performChanges({
                let how = PHAssetResourceCreationOptions()
                how.shouldMoveFile = true
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: writer.outputURL, options: how)
            }, completionHandler: { saved, _ in self.done(saved) })
        }
    }

    private func fail() {
        lock.lock()
        films = false
        lock.unlock()
        adaptor = nil
        done(false)
    }

    private func done(_ saved: Bool) { DispatchQueue.main.async { self.onDone?(saved) } }
}
