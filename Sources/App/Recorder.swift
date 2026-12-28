import AVFoundation
import CoreImage
import Photos

/// Photos and films of what the camera sees, without the windows. They go to the Photos app.
/// A film has sound while the microphone is on anyway, for Bayra: only for a film it is not switched on.
final class Recorder {
    /// Called on the main thread when something is saved, or not.
    var onDone: ((Bool) -> Void)?
    /// A photo for a friend: it goes to him and not to the Photos app.
    var onSnap: ((Data?) -> Void)?

    private let queue = DispatchQueue(label: "recorder", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lock = NSLock()
    private var wantsPhoto = false, wantsSnap = false
    private var heard: (format: AVAudioFormat, t: Double)?
    private var films = false
    private var busy = false
    private var lastAt = 0.0
    private var light: Float = 1
    private var stacks = false, stackBusy = false

    // Only on the queue.
    private let darkroom = Darkroom()
    private var stack: NightStack?
    private var film: Film?

    /// A film that broke off together with the app would lie on the disk for ever. Once in every start of the app.
    private static let swept: Void = {
        let folder = FileManager.default.temporaryDirectory
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "mp4" { try? FileManager.default.removeItem(at: file) }
    }()

    init() { queue.async { _ = Self.swept } }

    static var allowed: Bool { PHPhotoLibrary.authorizationStatus(for: .addOnly) == .authorized }

    /// Ask before the phone goes into the goggles: there nobody can press the answer.
    static func ask(_ then: @escaping () -> Void) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in DispatchQueue.main.async(execute: then) }
    }

    /// How much lighter it is shown now: photos and films look the same as the view.
    var gain: Float { get { lock.lock(); defer { lock.unlock() }; return light } set { lock.lock(); light = newValue; lock.unlock() } }

    func photo() { lock.lock(); wantsPhoto = true; lock.unlock() }
    func snap() { lock.lock(); wantsSnap = true; lock.unlock() }
    func start() { lock.lock(); films = true; lock.unlock() }

    /// Every bit of sound, on the microphone's thread.
    func hear(_ sound: AVAudioPCMBuffer, _ time: Double) {
        let format = sound.format
        lock.lock()
        heard = (format, time)
        let films = self.films
        lock.unlock()
        guard films, let sample = Film.sample(sound, time) else { return }
        queue.async { self.film?.add(sample, time, format) }
    }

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
        let photo = wantsPhoto, snap = wantsSnap
        wantsPhoto = false
        wantsSnap = false
        let film = films && !busy && frame.time - lastAt > 1.0 / 35
        if film { busy = true; lastAt = frame.time }
        let gain = light, dark = gain > 1.5
        if photo, dark { stacks = true }
        let layer = stacks && !stackBusy
        if layer { stackBusy = true }
        lock.unlock()
        if snap {
            queue.async {
                let data = self.darkroom.jpeg(self.darkroom.lifted(CIImage(cvPixelBuffer: frame.pixels), gain))
                DispatchQueue.main.async { self.onSnap?(data) }
            }
        }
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
        if film == nil {
            lock.lock()
            let sound = heard.flatMap { time - $0.t < 1 ? $0.format : nil } // the microphone is on
            lock.unlock()
            film = Film(FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mp4"), pixels, time, sound: sound)
        }
        guard let film else { stopNow(); done(false); return }
        if film.broken { stopNow(); finish(); return } // the disk is full: say it now, not when the film is over
        film.quiet(time) // before the question: a film that waits for lost sound is never ready
        guard film.isReady else { return }
        var picture = pixels
        if gain > 1.15, let pool = film.pool {
            var next: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &next)
            if let next {
                CVBufferPropagateAttachments(pixels, next)
                darkroom.draw(darkroom.lifted(CIImage(cvPixelBuffer: pixels), gain), into: next, CGColorSpace(name: CGColorSpace.itur_709))
                picture = next
            }
        }
        film.add(picture, time)
    }

    private func stopNow() {
        lock.lock()
        films = false
        lock.unlock()
    }

    private func finish() {
        guard let film else { done(false); return }
        self.film = nil
        // A call sends the app to sleep within seconds: ask for the time to finish the film.
        let over = DispatchSemaphore(value: 0)
        ProcessInfo.processInfo.performExpiringActivity(withReason: "film") { expired in
            guard !expired else { over.signal(); return }
            _ = over.wait(timeout: .now() + 25)
        }
        film.finish { file in
            guard let file else { over.signal(); self.done(false); return }
            PHPhotoLibrary.shared().performChanges({
                let how = PHAssetResourceCreationOptions()
                how.shouldMoveFile = true
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: file, options: how)
            }, completionHandler: { saved, _ in
                try? FileManager.default.removeItem(at: file) // still there when Photos did not take it
                over.signal()
                self.done(saved)
            })
        }
    }
    private func done(_ saved: Bool) { DispatchQueue.main.async { self.onDone?(saved) } }
}
