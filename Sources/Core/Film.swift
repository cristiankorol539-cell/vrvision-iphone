import AVFoundation
import CoreVideo

/// One film, with the sound of the room if there is any. Pictures and sound come from different threads: use it only from one queue.
final class Film {
    private let writer: AVAssetWriter
    private let picture: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var sound: AVAssetWriterInput?
    private let format: AVAudioFormat?
    private var pictureAt: Double, soundAt: Double

    var broken: Bool { writer.status == .failed }
    var isReady: Bool { picture.isReadyForMoreMediaData }
    var pool: CVPixelBufferPool? { adaptor.pixelBufferPool }

    /// It begins with this picture. format: how the microphone speaks, nil = a film without sound.
    init?(_ file: URL, _ first: CVPixelBuffer, _ time: Double, sound format: AVAudioFormat?) {
        guard let made = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { return nil }
        let wide = CVPixelBufferGetWidth(first), tall = CVPixelBufferGetHeight(first)
        let track = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: wide, AVVideoHeightKey: tall])
        track.expectsMediaDataInRealTime = true
        guard made.canAdd(track) else { return nil }
        made.add(track)
        var voice: AVAssetWriterInput?
        if let format, format.sampleRate > 0, format.channelCount > 0 {
            var wishes: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount == 2 ? 2 : 1]
            if format.sampleRate >= 44100 { wishes[AVEncoderBitRateKey] = 128_000 }
            if made.canApply(outputSettings: wishes, forMediaType: .audio) {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: wishes)
                input.expectsMediaDataInRealTime = true
                if made.canAdd(input) { made.add(input); voice = input }
            }
        }
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: track, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelBufferWidthKey as String: wide, kCVPixelBufferHeightKey as String: tall,
        ])
        guard made.startWriting() else { return nil }
        made.startSession(atSourceTime: Film.time(time))
        writer = made
        picture = track
        sound = voice
        self.format = format
        pictureAt = time
        soundAt = time
    }

    /// A call has taken the microphone: the film goes on without waiting for it.
    func quiet(_ time: Double) {
        guard let sound, time - soundAt > 1.5 else { return }
        sound.markAsFinished()
        self.sound = nil
    }

    func add(_ pixels: CVPixelBuffer, _ time: Double) {
        pictureAt = time
        quiet(time)
        if picture.isReadyForMoreMediaData { adaptor.append(pixels, withPresentationTime: Self.time(time)) }
    }

    /// With other headphones the microphone speaks another way: that does not fit into this film any more.
    func add(_ sample: CMSampleBuffer, _ time: Double, _ from: AVAudioFormat) {
        guard let sound, from == format, time >= soundAt, abs(time - pictureAt) < 3 else { return }
        soundAt = time
        if sound.isReadyForMoreMediaData { sound.append(sample) }
    }

    /// nil: nothing came of it.
    func finish(_ then: @escaping (URL?) -> Void) {
        let writer = self.writer, file = self.writer.outputURL
        func lost() { try? FileManager.default.removeItem(at: file); then(nil) }
        guard writer.status == .writing else { lost(); return } // the phone broke it off
        picture.markAsFinished()
        sound?.markAsFinished()
        writer.finishWriting { if writer.status == .completed { then(file) } else { lost() } }
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 6000) }

    /// A piece of sound the way the film takes it. It is copied: the microphone may use its buffer again.
    static func sample(_ sound: AVAudioPCMBuffer, _ time: Double) -> CMSampleBuffer? {
        guard sound.frameLength > 0 else { return nil }
        let rate = CMTimeScale(sound.format.sampleRate)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: rate), presentationTimeStamp: CMTime(seconds: time, preferredTimescale: rate), decodeTimeStamp: .invalid)
        var made: CMSampleBuffer?
        CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: sound.format.formatDescription,
                             sampleCount: CMItemCount(sound.frameLength), sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &made)
        guard let made, CMSampleBufferSetDataBufferFromAudioBufferList(made, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault, flags: 0,
                                                                      bufferList: sound.audioBufferList) == noErr else { return nil }
        return made
    }
}