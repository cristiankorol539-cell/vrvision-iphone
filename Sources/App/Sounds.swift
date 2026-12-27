import AVFoundation
import UIKit

/// Short sounds, made here: they play with the ring switch on silent too, unlike the system's clicks.
enum Sounds {
    private static let touched = player([(1400, 0.02)], volume: 0.12)
    private static let pressed = player([(880, 0.04), (1320, 0.06)], volume: 0.55)
    private static let refused = player([(300, 0.09), (220, 0.12)], volume: 0.5)
    private static let ring = player([(880, 0.16), (0, 0.08), (880, 0.16), (0, 0.08), (1175, 0.3), (0, 0.6)], volume: 1)
    private static let knock = UIImpactFeedbackGenerator(style: .medium)

    static func touch() { play(touched) }
    static func press() { play(pressed); knock.impactOccurred() }
    static func refuse() { play(refused) }

    static func alarm(_ on: Bool) {
        ring?.numberOfLoops = -1
        if on { play(ring) } else { ring?.stop() }
    }

    private static func play(_ sound: AVAudioPlayer?) {
        sound?.currentTime = 0
        sound?.play()
    }

    /// parts: pitch in hertz (0 = silence) and seconds.
    private static func player(_ parts: [(Double, Double)], volume: Float) -> AVAudioPlayer? {
        let rate = 44_100.0
        var samples: [Int16] = []
        for (pitch, seconds) in parts {
            let count = Int(seconds * rate)
            for i in 0..<count {
                let edge = min(1, Double(min(i, count - i)) / (0.004 * rate)) // no clicks at the ends
                samples.append(Int16(sin(2 * .pi * pitch * Double(i) / rate) * edge * 22_000))
            }
        }
        var file = Data()
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        file.append(contentsOf: Array("RIFF".utf8)); add(36 + bytes); file.append(contentsOf: Array("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate) * 2); add(UInt16(2)); add(UInt16(16))
        file.append(contentsOf: Array("data".utf8)); add(bytes)
        samples.forEach { add($0) }
        let made = try? AVAudioPlayer(data: file)
        made?.volume = volume
        made?.prepareToPlay()
        return made
    }
}
