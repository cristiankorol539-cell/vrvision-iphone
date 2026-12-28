import AVFoundation
import UIKit

/// Short sounds, made here: they play with the ring switch on silent too, unlike the system's clicks.
enum Sounds {
    private static let touched = player([(1400, 0.02)], volume: 0.12)
    private static let pressed = player([(880, 0.04), (1320, 0.06)], volume: 0.55)
    private static let refused = player([(300, 0.09), (220, 0.12)], volume: 0.5)
    private static let ring = player([(880, 0.16), (0, 0.08), (880, 0.16), (0, 0.08), (1175, 0.3), (0, 0.6)], volume: 1)
    private static let knock = UIImpactFeedbackGenerator(style: .medium)
    private static let recoil = UIImpactFeedbackGenerator(style: .heavy)
    private static let bang = player(0.4, volume: 1) { t in
        let crack: Double = noise() * exp(-26 * t), thump: Double = tone(150 - 160 * t, t) * exp(-13 * t)
        return 0.75 * crack + 0.7 * thump
    }
    private static let ding = player(0.6, volume: 0.6) { t in
        let low: Double = tone(2093, t), middle: Double = tone(3136, t), high: Double = tone(5274, t)
        let all: Double = 0.5 * low + 0.3 * middle + 0.2 * high
        return all * exp(-8 * t)
    }
    private static let shutter = player(0.16, volume: 0.7) { t in
        let first: Double = exp(-160 * t), second: Double = t > 0.07 ? 0.8 * exp(-130 * (t - 0.07)) : 0
        return 0.7 * noise() * (first + second)
    }
    private static let pop = player([(520, 0.03), (780, 0.03)], volume: 0.18)
    private static let end = player([(784, 0.12), (988, 0.12), (1175, 0.12), (1568, 0.3)], volume: 0.7)

    private static func noise() -> Double { Double.random(in: -1...1) }
    private static func tone(_ pitch: Double, _ t: Double) -> Double { sin(2 * Double.pi * pitch * t) }

    static func touch() { play(touched) }
    static func press() { play(pressed); knock.impactOccurred() }
    static func refuse() { play(refused) }
    static func shot() { play(bang); recoil.impactOccurred() }
    static func hit() { play(ding) }
    static func picture() { play(shutter); knock.impactOccurred() }
    static func target() { play(pop) }
    static func finish() { play(end) }
    /// Made before the first shot, so that it does not come late.
    static func loadPistol() { line.async { _ = (bang, ding, pop, end) }; recoil.prepare() }

    static func alarm(_ on: Bool) {
        line.async {
            ring?.numberOfLoops = -1
            if on { ring?.currentTime = 0; ring?.play() } else { ring?.stop() }
        }
    }

    /// Starting a sound can take a moment: never on the thread that draws.
    private static let line = DispatchQueue(label: "sounds", qos: .userInitiated)

    private static func play(_ sound: @autoclosure @escaping () -> AVAudioPlayer?) {
        line.async {
            let one = sound()
            one?.currentTime = 0
            one?.play()
        }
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
        return player(samples, rate: rate, volume: volume)
    }

    /// wave: what the loudspeaker does at this second, -1...1.
    private static func player(_ seconds: Double, volume: Float, wave: (Double) -> Double) -> AVAudioPlayer? {
        let rate = 44_100.0
        let samples = (0..<Int(seconds * rate)).map { i in Int16(max(-1, min(1, wave(Double(i) / rate))) * 30_000) }
        return player(samples, rate: rate, volume: volume)
    }

    private static func player(_ samples: [Int16], rate: Double, volume: Float) -> AVAudioPlayer? {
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
