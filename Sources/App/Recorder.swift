import AVFoundation
import CoreImage
import Photos

/// Photos and films of what the camera sees, without the windows. They go to the Photos app.
/// A film has no sound: the microphone would make every other sound of the app quiet.
final class Recorder {
    /// Called on the main thread when something is saved, or not.
    var onDone: ((Bool) -> Void)?

    private let queue = DispatchQueue(label: "recorder", qos: .userInitiated)
    private let lock = NSLock()
    private var wantsPhoto = false
    private var films = false
    private var busy = false
    private var lastAt = 0.0

    // Only on the queue.
    private lazy var context = CIContext()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?

    static var allowed: Bool { PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized }

    /// Ask before the phone goes into the goggles: there nobody can press the answer.
    static func ask(_ then: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in DispatchQueue.main.async(execute: then) }
    }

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
        lock.unlock()
        if photo { queue.async { self.develop(frame.pixels) } }
        guard film else { return }
        queue.async {
            self.add(frame.pixels, frame.time)
            self.lock.lock()
            self.busy = false
            self.lock.unlock()
        }
    }

    // MARK: On the queue

    private func develop(_ pixels: CVPixelBuffer) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let data = context.jpegRepresentation(of: CIImage(cvPixelBuffer: pixels), colorSpace: space, options: [:]) else { done(false); return }
        PHPhotoLibrary.shared().performChanges({
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }, completionHandler: { saved, _ in self.done(saved) })
    }

    private func add(_ pixels: CVPixelBuffer, _ time: Double) {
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
            adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: nil)
            guard made.startWriting() else { fail(); return }
            made.startSession(atSourceTime: at)
            writer = made
            input = track
        }
        if input?.isReadyForMoreMediaData == true { adaptor?.append(pixels, withPresentationTime: at) }
    }

    private func finish() {
        guard let writer, let input else { done(false); return }
        self.writer = nil
        self.input = nil
        adaptor = nil
        input.markAsFinished()
        writer.finishWriting {
            guard writer.status == .completed else { self.done(false); return }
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
