import AVFoundation
import CoreImage
import Foundation
import ImageIO
import Metal
import simd

// Runs on the build machine before the app is built: only maths, no phone needed.

var failed = 0
var passed = 0
func check(_ what: String, _ ok: Bool) {
    if ok { passed += 1 } else { failed += 1; print("FAILED: \(what)") }
}
func near(_ a: Float, _ b: Float, _ by: Float = 1e-3) -> Bool { abs(a - b) < by }
func near(_ a: Vec3, _ b: Vec3, _ by: Float = 1e-3) -> Bool { length(a - b) < by }

// MARK: Lens and the way between two cameras

let wide = Lens(fieldOfView: 104, aspect: 4.0 / 3)
let narrow = Lens(fieldOfView: 70, aspect: 4.0 / 3)
let place = Vec2(0.3, 0.8)
if let back = wide.project(wide.ray(place) * 2) { check("lens there and back", length(back - place) < 1e-4) } else { check("lens there and back", false) }
check("up in the room is up in the picture", (wide.project(Vec3(0, 1, -2)) ?? Vec2(9, 9)).y < 0.5)
check("right in the room is right in the picture", (wide.project(Vec3(1, 0, -2)) ?? Vec2(0, 0)).x > 0.5)
check("behind the camera is not in the picture", wide.project(Vec3(0, 0, 1)) == nil)

let apple = simd_float4x3(Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1), Vec3(10, 20, 30))
let fromApple = Rigid(apple: apple)
check("Apple's identity stays one", fromApple.rotation == matrix_identity_float3x3)
check("Apple's shift: y down, z forward, millimetres", near(fromApple.apply(Vec3(0, 0, 0)), Vec3(0.01, -0.02, -0.03)))
let some = Rigid(rotation: simd_float3x3(simd_quatf(angle: 0.3, axis: normalize(Vec3(1, 2, 3)))), shift: Vec3(0.1, 0.2, 0.3))
check("inverse", near(some.inverse.apply(some.apply(Vec3(1, 2, 3))), Vec3(1, 2, 3)))

// MARK: Head

// A phone in landscape, lower end on the right: gravity points to its -x.
func attitudeFor(_ view: simd_quatf) -> simd_quatf { Attitude.zUpToYUp.inverse * view * Attitude.viewToPhone.inverse }
for (name, view) in [("straight", simd_quatf(angle: 0, axis: Vec3(0, 1, 0))), ("turned", simd_quatf(angle: 0.8, axis: Vec3(0, 1, 0))),
                     ("looking down", simd_quatf(angle: -0.6, axis: Vec3(1, 0, 0)))] {
    let q = attitudeFor(view)
    let gravity = q.inverse.act(Vec3(0, 0, -1))
    var a = Attitude(), b = Attitude()
    check("head \(name)", near(a.head(q, gravity: gravity).act(Vec3(0.2, 0.3, -1)), view.act(Vec3(0.2, 0.3, -1))))
    check("head \(name), the other way of writing it", near(b.head(q.inverse, gravity: gravity).act(Vec3(0.2, 0.3, -1)), view.act(Vec3(0.2, 0.3, -1))))
}
check("landscape: down in the view is -x of the phone", near(Attitude.viewToPhone.act(Vec3(0, -1, 0)), Vec3(-1, 0, 0)))

var track = HeadTrack()
for i in 0...20 { track.add(Double(i) * 0.01, simd_quatf(angle: Float(i) * 0.02, axis: Vec3(0, 1, 0))) }
func yaw(_ q: simd_quatf) -> Float { let d = q.act(Vec3(0, 0, -1)); return atan2(-d.x, -d.z) }
check("head in the past", near(yaw(track.at(0.105)), 0.21))
check("head a bit ahead", near(yaw(track.at(0.22)), 0.44, 2e-3))
check("not too far ahead", near(yaw(track.at(5)), 0.4 + 0.045 * 2, 2e-3))
check("before the history", near(yaw(track.at(-1)), 0))

// The sensor's own speed: a head that starts, turns and stops, looked at 35 ms ahead.
do {
    func real(_ t: Double) -> simd_quatf {
        let yaw = 0.7 * sin(t * 4.1) * sin(t * 1.3), pitch = 0.2 * sin(t * 3.3)
        return simd_quatf(angle: Float(yaw), axis: Vec3(0, 1, 0)) * simd_quatf(angle: Float(pitch), axis: Vec3(1, 0, 0))
    }
    var plain = HeadTrack(), quick = HeadTrack(), off = (plain: Float(0), quick: Float(0)), worst = (plain: Float(0), quick: Float(0)), seed: UInt64 = 7
    func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) * 2 - 1 }
    for i in 0..<800 {
        let t = Double(i) * 0.01, spin: Vec3 = HeadTrack.spin(from: real(t - 0.0005), to: real(t + 0.0005)) / 0.001
        plain.add(t, real(t))
        quick.add(t, real(t), rate: spin + Vec3(noise(), noise(), noise()) * 0.004)
        guard i > 20 else { continue }
        let a = length(HeadTrack.spin(from: plain.at(t + 0.035), to: real(t + 0.035))), b = length(HeadTrack.spin(from: quick.at(t + 0.035), to: real(t + 0.035)))
        off = (off.plain + a, off.quick + b)
        worst = (max(worst.plain, a), max(worst.quick, b))
    }
    print("35 ms ahead: \(off.plain / 779 * 57.3) degrees off before, \(off.quick / 779 * 57.3) now; at worst \(worst.plain * 57.3) and \(worst.quick * 57.3)")
    check("the sensor's speed looks further ahead", off.quick < off.plain * 0.6 && worst.quick < worst.plain)
    var still = HeadTrack()
    for i in 0..<30 { still.add(Double(i) * 0.01, simd_quatf(angle: 0.3, axis: Vec3(0, 1, 0)), rate: Vec3(noise(), noise(), noise()) * 0.002) }
    check("a still head stays still", length(HeadTrack.spin(from: still.at(0.33), to: simd_quatf(angle: 0.3, axis: Vec3(0, 1, 0)))) < 0.0003)
    var wrong = HeadTrack()
    for i in 0..<30 { wrong.add(Double(i) * 0.01, simd_quatf(angle: Float(i) * 0.02, axis: Vec3(0, 1, 0)), rate: Vec3(0, -2, 0)) }
    check("a sensor that tells nonsense is not believed", near(yaw(wrong.at(0.31)), 0.62, 5e-3))
}

// When the camera really takes its picture: found out by itself, only from pictures and the motion sensor.
do {
    let eye = Lens(fieldOfView: 104, aspect: 4.0 / 3), late = 0.0085, rows = 0.011
    func real(_ t: Double) -> simd_quatf {
        let yaw = 0.8 * sin(t * 2.9) + 0.15 * sin(t * 7.1), pitch = 0.12 * sin(t * 2.1)
        return simd_quatf(angle: Float(yaw), axis: Vec3(0, 1, 0)) * simd_quatf(angle: Float(pitch), axis: Vec3(1, 0, 0))
    }
    var track = HeadTrack(), clock = CameraClock(), next = 0, seed: UInt64 = 3, time = 0.0
    func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) * 2 - 1 }
    func paint(_ t: Double) -> GreyPicture {
        var made = GreyPicture()
        for band in GreyPicture.bands {
            for y in band {
                let turn = simd_float3x3(real(t + late + rows * ((Double(y) + 0.5) / Double(GreyPicture.height) - 0.5))), v = (Float(y) + 0.5) / Float(GreyPicture.height)
                for x in 0..<GreyPicture.width {
                    let d: Vec3 = normalize(turn * eye.ray(Vec2((Float(x) + 0.5) / Float(GreyPicture.width), v)))
                    let a = atan2(d.x, -d.z), one = sin(a * 23 + 3 * sin(d.y * 9)), two = sin(a * 41 + d.y * 17), three = sin(a * 9 - d.y * 31)
                    made.dots[y * GreyPicture.width + x] = 128 + 40 * one + 25 * two + 20 * three + noise() * 3
                }
            }
        }
        return made
    }
    for i in 0..<540 { // nine seconds
        let t = 0.1 + Double(i) / 60
        while Double(next) * 0.01 < t + 0.03 { track.add(Double(next) * 0.01, real(Double(next) * 0.01)); next += 1 }
        guard CameraClock.turns(at: t, { track.at($0) }) else { continue }
        let picture = paint(t), from = Date()
        clock.look(picture, eye, at: t) { track.at($0) }
        time -= from.timeIntervalSinceNow
    }
    print("the camera's clock: \(clock.timing.late * 1000) ms late, rows \(clock.timing.rows * 1000) ms, \(clock.looks) looks, \(time / 540 * 1000) ms a look")
    check("the camera's clock", clock.sure && abs(clock.timing.late - late) < 0.0015 && abs(clock.timing.rows - rows) < 0.003)
    check("nonsense is not kept", CameraClock(CameraClock.Timing(late: 0.4, rows: 0)).timing == CameraClock.Timing())
    var bytes = [UInt8](repeating: 0, count: 480 * 360 * 4)
    for y in 0..<360 { for x in 0..<480 { bytes[(y * 480 + x) * 4 + 1] = UInt8(x / 2) } }
    let small = bytes.withUnsafeBufferPointer { GreyPicture.from($0.baseAddress! + 1, width: 480, height: 360, rowBytes: 480 * 4, step: 4) }
    check("the small grey picture", small.map { abs($0.dots[20 * 240 + 100] - 100) < 1.1 && abs($0.dots[120 * 240 + 200] - 200) < 1.1 } ?? false)
}

// How long one picture may take.
do {
    func ask(_ seconds: Double, _ iso: Float, _ now: Double?) -> Double? { Shutter.limit(seconds: seconds, sensitivity: iso, limit: now, most: 6000) }
    check("a lit room: a hundredth", ask(1.0 / 60, 500, nil) == 1.0 / 100 && ask(1.0 / 100, 830, 1.0 / 100) == 1.0 / 100)
    check("by the window: a two hundredth", ask(1.0 / 100, 90, nil) == 1.0 / 200 && ask(1.0 / 200, 250, 1.0 / 200) == 1.0 / 200)
    check("dim: a sixtieth, dark: as long as it likes", ask(1.0 / 30, 1000, nil) == 1.0 / 60 && ask(1.0 / 30, 3000, nil) == nil)
    check("a camera that cannot do more", Shutter.limit(seconds: 1.0 / 60, sensitivity: 900, limit: nil, most: 1000) == nil)
}

// Nothing is seen any more, and then the light comes back.
do {
    var sense = DarkSense(), t = 0.0
    func pass(_ seconds: Double, _ picture: Float, _ time: Double, _ iso: Float) { for _ in 0..<Int(seconds * 4) { t += 0.25; _ = sense.update(t, picture: picture, seconds: time, sensitivity: iso) } }
    pass(3, 0.4, 1.0 / 100, 600)
    check("a lit room is not black", !sense.black)
    pass(1, 0.01, 1.0 / 30, 3000)
    check("a hand before the camera is not the night", !sense.black)
    pass(1.5, 0.01, 1.0 / 30, 3000)
    check("the night", sense.black)
    pass(0.5, 0.4, 1.0 / 60, 800)
    check("a flash of light is not the morning", sense.black)
    pass(1, 0.4, 1.0 / 60, 800)
    check("the light is back", !sense.black)
}

// A hand that only the LiDAR feels.
do {
    let eye = Lens(fieldOfView: 67, aspect: 4.0 / 3)
    /// parts: boxes in the picture's plane at that distance: left, right, bottom, top, in metres.
    func feel(_ parts: [(Float, Float, Float, Float)], at far: Float, wall: Float = 2.5) -> DepthMap {
        var map = DepthMap(width: 256, height: 192, metres: [Float](repeating: wall, count: 256 * 192))
        for y in 0..<192 {
            for x in 0..<256 {
                let p = eye.ray(Vec2((Float(x) + 0.5) / 256, (Float(y) + 0.5) / 192)) * far
                if parts.contains(where: { p.x > $0.0 && p.x < $0.1 && p.y > $0.2 && p.y < $0.3 }) { map.metres[y * 256 + x] = far }
            }
        }
        return map
    }
    let finger = Feel.hands(in: feel([(-0.035, 0.035, -0.5, -0.05), (-0.01, 0.01, -0.06, 0.03)], at: 0.45), lens: eye)
    let tip = finger.first.map { eye.ray($0.tip) * 0.45 }
    check("a finger in the dark: \(finger.count) \(tip.map { "\($0)" } ?? "-")", finger.count == 1 && finger[0].slim && near(tip ?? Vec3(), Vec3(0, 0.024, -0.45), 0.02))
    let mitten = Feel.hands(in: feel([(-0.03, 0.03, -0.5, -0.1), (-0.045, 0.045, -0.11, 0.02)], at: 0.45), lens: eye)
    check("a hand like a mitten: \(mitten.count)", mitten.count == 1 && !mitten[0].slim)
    check("a table is no hand", Feel.hands(in: feel([(-0.6, 0.6, -0.5, -0.05)], at: 0.6), lens: eye).isEmpty)
    check("what hangs from above is no hand", Feel.hands(in: feel([(-0.03, 0.03, 0, 0.5)], at: 0.45), lens: eye).isEmpty)
    check("an empty room", Feel.hands(in: feel([], at: 0.45), lens: eye).isEmpty)
    var pointer = FeltPointer(), first: Double?
    for i in 0..<20 where pointer.follow(finger, Double(i) * 0.033) != nil { first = first ?? Double(i) * 0.033 }
    check("not every shadow: \(first ?? -1)", (first ?? 0) > 0.15 && (first ?? 1) < 0.35)
}

// MARK: Finger distance: two cameras 2 cm apart

let toDepth = Rigid(rotation: matrix_identity_float3x3, shift: Vec3(0.02, 0.005, 0))
/// A room with a wall and a finger: a thin stick across the line to the tip, seen by the depth camera.
func scene(wall: Float, finger: Vec3?, thickness: Float = 0.008) -> DepthMap {
    var map = DepthMap(width: 320, height: 240, metres: [Float](repeating: wall, count: 320 * 240))
    guard let finger else { return map }
    let f = toDepth.apply(finger)
    for y in 0..<240 {
        for x in 0..<320 {
            let p = narrow.ray(Vec2((Float(x) + 0.5) / 320, (Float(y) + 0.5) / 240)) * -f.z
            if abs(p.x - f.x) < thickness, p.y < f.y + thickness, p.y > f.y - 0.08 { map.metres[y * 320 + x] = -f.z }
        }
    }
    return map
}
// The map for the eyes: a thing in front of a wall, a black ring around it, and a hole too big to guess.
do {
    var ring = DepthMap(width: 320, height: 240, metres: [Float](repeating: 3, count: 320 * 240))
    for y in 0..<240 {
        for x in 0..<320 {
            let off = hypot(Float(x - 90), Float(y - 120))
            if off < 30 { ring.metres[y * 320 + x] = 1 } else if off < 46 { ring.metres[y * 320 + x] = x % 2 == 0 ? 0 : .nan }
            if x > 220, x < 300, y > 60, y < 180 { ring.metres[y * 320 + x] = 0 }
        }
    }
    let whole = ring.filled(), start = Date()
    check("no black ring", (0..<240).allSatisfy { y in (0..<200).allSatisfy { x in whole[y * 320 + x] > 0.9 && whole[y * 320 + x] < 3.1 } })
    check("the ring is shared", abs(whole[120 * 320 + 90 + 33] - 1) < 0.01 && abs(whole[120 * 320 + 90 + 43] - 3) < 0.01)
    check("a big hole stays open", whole[120 * 320 + 260] == 0 && abs(whole[120 * 320 + 224] - 3) < 0.01)
    check("the finger's map is not touched", ring.metres[120 * 320 + 90 + 36] == 0)
    for _ in 0..<20 { _ = ring.filled() }
    print("closing the gaps: \(-start.timeIntervalSinceNow / 20 * 1000) ms")
    let full = DepthMap(width: 4, height: 3, metres: (1...12).map { Float($0) })
    check("nothing to close", full.filled() == full.metres)
    var mode = LowLight.Mode.auto, seen: [LowLight.Mode] = []
    for _ in 0..<5 { mode = mode.next(lidar: true); seen.append(mode) }
    check("night modes in turn", seen == [.more, .paint, .memory, .lidar, .auto] && LowLight.Mode.paint.next(lidar: false) == .auto && LowLight.Mode.paint.next(lidar: true, room: false) == .lidar)
}
// As the eyes want it: one outline around a hand, on its place in the camera's picture, although the LiDAR sits 2 cm beside it.
do {
    let eye = Lens(fieldOfView: 67, aspect: 4.0 / 3), beside = Vec3(0.02, 0, 0)
    func palm(from place: Vec3, ring: Int) -> DepthMap {
        var map = DepthMap(width: 320, height: 240, metres: [Float](repeating: 2.5, count: 320 * 240))
        for y in 0..<240 {
            for x in 0..<320 {
                let p = place + eye.ray(Vec2((Float(x) + 0.5) / 320, (Float(y) + 0.5) / 240)) * 0.45
                if abs(p.x) < 0.05, p.y < 0.1 { map.metres[y * 320 + x] = 0.45 }
            }
        }
        if ring > 0 {
            let clean = map.metres
            for y in 0..<240 {
                for x in 0..<320 {
                    let left = clean[y * 320 + max(0, x - ring)], right = clean[y * 320 + min(319, x + ring)]
                    let above = clean[max(0, y - ring) * 320 + x], below = clean[min(239, y + ring) * 320 + x]
                    if max(left, right, above, below) > min(left, right, above, below) * 1.1 { map.metres[y * 320 + x] = 0 }
                }
            }
        }
        return map
    }
    let real = palm(from: Vec3(0, 0, 0), ring: 0), raw = palm(from: beside, ring: 5), start = Date(), whole = raw.whole(from: -beside, lens: eye) // the camera, as the LiDAR sees it
    print("for the eyes: \(-start.timeIntervalSinceNow * 1000) ms")
    let wrong = zip(real.metres, whole.metres).filter { abs($0 - $1) > 0.12 * $0 }.count
    check("the hand is where the camera sees it: \(wrong) points are not", wrong * 100 < 320 * 240 * 2)
    let row = (0..<320).map { whole.metres[200 * 320 + $0] < 1 }
    check("one outline, not two", zip(row, row.dropFirst()).filter { $0 != $1 }.count == 2)
    check("no gaps", whole.metres.allSatisfy { $0 > 0.05 })
    var slope = DepthMap(width: 40, height: 30, metres: [Float](repeating: 3, count: 1200))
    for y in 0..<30 { for x in 0..<21 { slope.metres[y * 40 + x] = x < 18 ? 1 : 1.4 + 0.6 * Float(x - 18) } }
    let sharp = slope.whole(from: Vec3(0, 0, 0), lens: eye)
    check("no slope around a thing", (3..<27).allSatisfy { y in (3..<37).allSatisfy { x in abs(sharp.metres[y * 40 + x] - 1) < 0.01 || abs(sharp.metres[y * 40 + x] - 3) < 0.01 } })
    var floor = DepthMap(width: 256, height: 192, metres: [Float](repeating: 5, count: 256 * 192))
    for y in 0..<192 {
        let down: Float = -eye.ray(Vec2(0.5, (Float(y) + 0.5) / 192)).y
        for x in 0..<256 { floor.metres[y * 256 + x] = min(5, 1.6 / max(0.001, down)) }
    }
    check("the floor stays a floor", floor.whole(from: Vec3(0, 0, 0), lens: eye).metres == floor.metres)
}
for (x, y, z) in [(0.0, 0.0, 0.45), (0.1, -0.08, 0.35), (-0.15, 0.05, 0.6), (0.05, -0.1, 0.25)] as [(Float, Float, Float)] {
    let tip = Vec3(x, y, -z)
    let seen = Finger.distance(along: tip, in: scene(wall: 2.5, finger: tip), lens: narrow, toDepth: toDepth)
    check("finger at \(z) m, seen \(seen ?? -1)", seen.map { near($0, length(tip), 0.012) } ?? false)
}
check("no finger: nothing within reach", Finger.distance(along: Vec3(0, 0, -1), in: scene(wall: 2.5, finger: nil), lens: narrow, toDepth: toDepth) == nil)
check("outside the depth picture: unknown", Finger.distance(along: Vec3(1.2, 0, -1), in: scene(wall: 0.5, finger: nil), lens: narrow, toDepth: toDepth) == nil)
check("holes in the depth: unknown", Finger.distance(along: Vec3(0, 0, -1), in: scene(wall: 0, finger: nil), lens: narrow, toDepth: toDepth) == nil)

// The phone did not tell how far the cameras are apart.
for (x, y, z) in [(0.0, 0.0, 0.45), (0.1, -0.08, 0.35), (-0.15, 0.05, 0.6)] as [(Float, Float, Float)] {
    let tip = Vec3(x, y, -z), map = scene(wall: 2.5, finger: tip)
    let one = matrix_identity_float3x3
    let seen = Finger.roughly(along: tip, in: map, lens: narrow, turn: one)
    check("finger at \(z) m, cameras unknown, seen \(seen ?? -1)", seen.map { near($0, length(tip), 0.03) } ?? false)
    print("without the shift the exact way sees \(Finger.distance(along: tip, in: map, lens: narrow, toDepth: Rigid()).map { "\($0)" } ?? "nothing"), the finger is at \(length(tip))")
}
check("cameras unknown, no finger: nothing", Finger.roughly(along: Vec3(0, 0, -1), in: scene(wall: 2.5, finger: nil), lens: narrow, turn: matrix_identity_float3x3) == nil)

// MARK: Wall

var random: UInt32 = 99
func noise(_ size: Float) -> Float { random = random &* 1_664_525 &+ 1_013_904_223; return (Float(random >> 8) / Float(1 << 24) - 0.5) * 2 * size }
/// A wall turned by this angle, with a shelf in front of a part of it.
func room(angle: Float, away: Float, shelf: Bool) -> DepthMap {
    let n = Vec3(sin(angle), 0, cos(angle))
    var map = DepthMap(width: 320, height: 240, metres: [Float](repeating: 0, count: 320 * 240))
    for y in 0..<240 {
        for x in 0..<320 {
            let ray = narrow.ray(Vec2((Float(x) + 0.5) / 320, (Float(y) + 0.5) / 240))
            var z = -(away * cos(angle)) / dot(n, ray)
            if shelf, x < 110 { z = away * 0.7 }
            map.metres[y * 320 + x] = z > 0 ? z * (1 + noise(0.006)) : 0
        }
    }
    return map
}
for (angle, away, shelf) in [(0, 2, false), (0.5, 1.6, false), (-0.4, 3, true)] as [(Float, Float, Bool)] {
    let found = Wall.find(in: room(angle: angle, away: away, shelf: shelf), lens: narrow, toDepth: Rigid())
    check("wall \(angle) \(away): distance \(found?.point.z ?? 0)", found.map { near($0.point.z, -away, 0.03) } ?? false)
    check("wall \(angle) \(away): direction", found.map { dot($0.normal, Vec3(sin(angle), 0, cos(angle))) > 0.9995 } ?? false)
}
check("no depth, no wall", Wall.find(in: scene(wall: 0, finger: nil), lens: narrow, toDepth: Rigid()) == nil)

// MARK: Window

let window = Quad.facing(Vec3(0, 0, -1), distance: 1, width: 0.8, aspect: 1.6)
check("the middle", length((window.hit(Vec3(0, 0, -1)) ?? Vec2(0, 0)) - Vec2(0.5, 0.5)) < 1e-4)
check("top left", length((window.hit(Vec3(-0.399, 0.249, -1)) ?? Vec2(9, 9))) < 0.01)
check("beside it", window.hit(Vec3(0.5, 0, -1)) == nil)
check("behind you", window.hit(Vec3(0, 0, 1)) == nil)
let onWall = Quad.flat(at: Vec3(0, 0, -2), normal: Vec3(0.5, 0, 1), width: 1, aspect: 2, fallbackUp: Vec3(0, 0, -1))
check("on the wall: upright", near(onWall.down.x, 0) && onWall.down.y < 0 && near(length(onWall.down), 0.5))
check("on the wall: lies flat", near(dot(onWall.right, Vec3(0.5, 0, 1)), 0))
let onTable = Quad.flat(at: Vec3(0, -1, -1), normal: Vec3(0, 1, 0), width: 1, aspect: 1, fallbackUp: Vec3(0, 0, -1))
check("on the table: its lower edge is towards you", onTable.down.z > 0.9 && onTable.right.x > 0.9)

let layout = ViewLayout.make(stereo: true, width: 874, height: 402, halfTangent: 0.96, aspect: 4.0 / 3, eyes: 63)
check("two eyes: \(layout)", layout.scale > 0.7 && layout.scale < 0.85 && layout.shift > 0.05 && layout.shift < 0.2)

// MARK: Pressing

let tipAt = Vec3(0, 0, -1)
struct Step { var t: Double; var target: Int?; var distance: Float? }
func presses(_ steps: [Step]) -> [Press.Way] {
    var press = Press()
    return steps.compactMap { let r = press.update(t: $0.t, target: $0.target, tip: tipAt, distance: $0.distance); return r.pressed ? r.way : nil }
}
/// distance over time at 30 pictures per second
func path(_ seconds: Double, target: Int? = 1, _ distance: (Double) -> Float?) -> [Step] {
    (0..<Int(seconds * 30)).map { Step(t: Double($0) / 30, target: target, distance: distance(Double($0) / 30)) }
}
func poke(_ t: Double, at: Double, by: Float = 0.06) -> Float {
    let x = (t - at) / 0.2 // forward for 0.2 s, then back
    return x <= 0 || x >= 2 ? 0 : by * Float(x < 1 ? x : 2 - x)
}
check("one push, one press", presses(path(2) { 0.42 + poke($0, at: 0.25) }) == [.push])
check("two pushes, two presses", presses(path(3) { 0.42 + poke($0, at: 0.25) + poke($0, at: 1.4) }) == [.push, .push])
check("staying on the button: one press", presses(path(4) { 0.42 + 0.008 * Float(sin($0 * 40)) }) == [.hold])
check("trembling depth alone presses nothing", presses(path(0.6) { 0.42 + 0.008 * Float(sin($0 * 40)) }).isEmpty)
check("a push with trembling depth", presses(path(2) { 0.42 + poke($0, at: 0.25) + 0.005 * Float(sin($0 * 40)) }) == [.push])
check("slowly moving away is no push", presses(path(5) { 0.35 + 0.04 * Float($0) }) == [.hold])
check("a jump to the wall behind is no press", presses(path(0.6) { $0 > 0.3 && $0 < 0.4 ? 1.8 : 0.42 }).isEmpty)
check("staying at the wall behind is no push", presses(path(0.6) { $0 > 0.3 ? 1.0 : 0.42 }).isEmpty)
check("beside the buttons nothing happens", presses(path(2, target: nil) { 0.42 + poke($0, at: 0.25) }).isEmpty)
check("pushed and kept there: one press", presses(path(3) { $0 < 0.25 ? 0.42 : 0.42 + min(0.06, Float($0 - 0.25) * 0.3) }) == [.push])
check("moving onto a button while pushing is no press", presses(path(0.1) { 0.42 + 0.5 * Float($0) }).isEmpty)
check("no LiDAR: the ring", presses(path(2) { _ in nil }) == [.hold])
check("no LiDAR: passing over is no press", presses(path(0.5) { _ in nil }).isEmpty)
check("pushed, then lost: no second press", presses(path(4) { $0 < 1.0 ? 0.42 + poke($0, at: 0.25) : nil }) == [.push])
var again = Press()
let repeated = (0..<90).filter { again.update(t: Double($0) / 30, target: 1, tip: tipAt, distance: nil, repeats: true).pressed }.count
check("plus and minus go on: \(repeated)", repeated == 4)

/// The finger at 30 pictures a second. what: the button and the place at this moment, nil when nothing is seen.
func finger(_ seconds: Double, page: Bool = false, distance: Float? = nil, _ what: (Double) -> (target: Int?, tip: Vec3)?) -> [Double] {
    var press = Press(), found: [Double] = []
    for i in 0..<Int(seconds * 30) {
        let t = Double(i) / 30
        guard let now = what(t) else { continue }
        if press.update(t: t, target: now.target, tip: now.tip, distance: distance, roams: page).pressed { found.append(t) }
    }
    return found
}
func beside(_ x: Float) -> Vec3 { normalize(Vec3(x, 0, -1)) }
let calm = finger(1.5) { _ in (1, tipAt) }
let trembling = finger(1.5) { t in (t > 0.4 && t < 0.52 ? nil : 1, tipAt) }
check("a moment beside the button: the ring waits \(calm) \(trembling)", calm.count == 1 && trembling.count == 1 && trembling[0] > calm[0] + 0.05 && trembling[0] < calm[0] + 0.25)
let next = finger(1.5) { t in (t > 0.4 && t < 0.5 ? 2 : 1, tipAt) }
check("a moment on the next button: neither is pressed too early \(next)", next.count == 1 && next[0] > calm[0] + 0.05 && next[0] < calm[0] + 0.25)
check("really to the next button: a new ring", (finger(2) { t in (t < 0.5 ? 1 : 2, tipAt) }.first ?? 0) > 1.2)
check("away for good: no press", finger(2) { t in (t < 0.5 ? 1 : nil, tipAt) }.isEmpty)
let blind = finger(1.6) { t in t > 0.3 && t < 0.6 ? nil : (1, tipAt) }
check("not seen for a moment: that time does not count \(blind)", blind.count == 1 && blind[0] > calm[0] + 0.15)
check("a tired arm sinks slowly: pressed all the same", finger(1.4) { t in (1, beside(Float(t) * 0.1)) }.count == 1)
check("wandering over a page: no press", finger(3, page: true) { t in (1, beside(Float(t) * 0.25)) }.isEmpty)
check("resting on a page, then at another place: two presses", finger(3, page: true) { t in (1, beside(t < 1.4 ? 0 : 0.2)) }.count == 2)
var pushing = Press()
let wandered = (0..<60).filter { i in pushing.update(t: Double(i) / 30, target: 1, tip: beside(Float(i) * 0.008), distance: 0.4 + Float(i) * 0.004, roams: true).pressed }
check("wandering over a page and away from you: no push \(wandered)", wandered.isEmpty)

// MARK: Pulling a page

var pull = Pull(tipAt, at: Vec2(0.5, 0.6))
check("a trembling hand does not pull", pull.update(beside(0.01), place: Vec2(0.51, 0.6), 0) == nil && !pull.moves)
check("the page does not jump when it begins", pull.update(beside(0.03), place: Vec2(0.5, 0.56), 0.03).map { length($0) < 1e-5 } ?? false)
var followed = Vec2(0, 0)
for i in 1...10 { followed = pull.update(beside(0.03), place: Vec2(0.5, 0.56 - 0.02 * Float(i)), 0.03 + Double(i) / 30) ?? followed }
check("the page follows the hand: \(followed)", near(followed.y, -0.2 * Pull.gain, 1e-3) && near(followed.x, 0))
check("and glides on as quick as it was: \(pull.speed)", near(pull.speed.y, -0.6 * Pull.gain, 0.05))
for i in 1...12 { _ = pull.update(beside(0.03), place: Vec2(0.5, 0.36), 0.37 + Double(i) / 30) }
check("held still before it opens: no throw", length(pull.speed) < 1e-4)

// MARK: New numbers for the same room

let oldPose = Pose(turn: simd_quatf(angle: 0.7, axis: Vec3(0, 1, 0)) * simd_quatf(angle: -0.3, axis: Vec3(1, 0, 0)), place: Vec3(2, 0.1, -3))
let newPose = Pose(turn: simd_quatf(angle: -1.9, axis: Vec3(0, 1, 0)) * simd_quatf(angle: -0.3, axis: Vec3(1, 0, 0)), place: Vec3(-0.5, -0.2, 0.4))
let change = recount(from: oldPose, to: newPose), hung = Quad.facing(Vec3(0.3, 0.1, -1), distance: 1.4, width: 0.8, aspect: 1.5).moved(by: oldPose.place)
func seen(_ quad: Quad, _ pose: Pose) -> [Vec3] { quad.corners.map { pose.turn.inverse.act($0 - pose.place) } }
check("a window stays where you see it", zip(seen(hung, oldPose), seen(hung.act(change), newPose)).allSatisfy { near($0, $1, 1e-3) })
check("and hangs upright", near(hung.act(change).right.y, 0, 1e-4))
var moved = Sketch()
moved.add([Vec3(0, 0, -1), Vec3(0.2, 0.1, -1), Vec3(0.3, 0, -1.2)], colour: 1, half: 0.005)
let before = moved.lines[0].points.map { oldPose.turn.inverse.act(moved.lines[0].world($0) - oldPose.place) }
moved.recount(change)
let after = moved.lines[0].points.map { newPose.turn.inverse.act(moved.lines[0].world($0) - newPose.place) }
check("a drawing, too", zip(before, after).allSatisfy { near($0, $1, 1e-3) })

// MARK: Ordinary views in their window

let map = EyeMap(layout: layout, size: Vec2(874, 402), parallax: 0.03)
/// The shader's way: from a place on the screen to the direction it shows.
func shown(_ s: Vec2, right: Bool) -> Vec2 {
    let nose: Float = right ? -1 : 1
    let p = Vec2(((s.x / 437 - (right ? 1 : 0)) * 2 - 1 - nose * layout.shift) * layout.eyeAspect, 1 - s.y / 201)
    return p * (1 + layout.lens * dot(p, p)) * layout.scale - Vec2(nose * 0.03, 0)
}
for d in [Vec2(0, 0), Vec2(0.4, 0.3), Vec2(-0.5, -0.2)] {
    if let s = map.place(Vec3(d.x, d.y, -1)) {
        check("left eye, there and back \(d)", length(shown(s, right: false) - d) < 1e-3)
        check("right eye, nearly the same \(d)", length(shown(s + Vec2(map.otherEye, 0), right: true) - d) < 0.03)
    } else { check("on the screen \(d)", false) }
}
let four = [Vec2(100, 80), Vec2(400, 60), Vec2(420, 300), Vec2(90, 280)]
if let m = stretch(width: 720, height: 405, to: four) {
    for (at, to) in zip([Vec2(0, 0), Vec2(720, 0), Vec2(720, 405), Vec2(0, 405)], four) {
        let p = m * Vec3(at.x, at.y, 1)
        check("corner \(to)", length(Vec2(p.x, p.y) / p.z - to) < 0.05)
    }
} else { check("stretch", false) }
let grown = window.scaled(1.5)
check("a bigger window stays in place", near(grown.centre, window.centre) && near(length(grown.right), 1.2))

// MARK: Hand shape

func hand(index: Float, middle: Float) -> HandShape {
    HandShape(wrist: Vec2(0, 0), indexBase: Vec2(-0.02, -0.1), indexJoint: Vec2(-0.02, -0.1 * index + 0.02), indexTip: Vec2(-0.02, -0.1 * index),
              middleBase: Vec2(0, -0.1), middleTip: Vec2(0, -0.1 * middle))
}
check("one finger points", hand(index: 1.8, middle: 0.9).points(already: false, eased: false))
check("an open hand does not", !hand(index: 1.8, middle: 1.9).points(already: false, eased: false))
check("a fist does not", !hand(index: 0.9, middle: 0.85).points(already: false, eased: true))
check("a finger pointing away: only with the LiDAR", hand(index: 1.22, middle: 0.95).points(already: false, eased: true)
    && !hand(index: 1.22, middle: 0.95).points(already: false, eased: false))

let touching = HandShape(wrist: Vec2(0, 0), indexBase: Vec2(-0.02, -0.1), indexJoint: Vec2(-0.04, -0.12), indexTip: Vec2(-0.05, -0.12),
                         middleBase: Vec2(0, -0.1), middleTip: Vec2(0, -0.15), thumbTip: Vec2(-0.06, -0.11), littleBase: Vec2(0.05, -0.08))
check("closed fingers: \(touching.gap ?? -1)", (touching.gap ?? 9) < 0.42)
var wideOpen = touching
wideOpen.thumbTip = Vec2(-0.12, -0.05)
check("open fingers: \(wideOpen.gap ?? -1)", (wideOpen.gap ?? 0) > 0.65)

// MARK: A window in the hand

func turned(_ angle: Float) -> Vec3 { Vec3(sin(angle), 0, -cos(angle)) }
/// Moves the hand there slowly and says where the window is then.
func carry(_ start: [Grip], _ end: [Grip]) -> (direction: Vec3, distance: Float, width: Float) {
    var grab = Grab(start, window: window), last = (direction: Vec3(0, 0, -1), distance: Float(1), width: Float(0.8))
    for i in 0...90 { last = grab.update(i == 0 ? start : end, Double(i) / 30) }
    return last
}
let still = carry([Grip(direction: turned(0), distance: 0.4)], [Grip(direction: turned(0), distance: 0.4)])
check("a still hand: the window stays", near(still.direction, turned(0)) && near(still.distance, 1) && near(still.width, 0.8))
let aside = carry([Grip(direction: turned(0.1), distance: 0.4)], [Grip(direction: turned(0.5), distance: 0.4)])
check("the hand goes aside, the window goes along", near(aside.direction, turned(0.4), 0.01) && near(aside.distance, 1, 0.01))
let pushed = carry([Grip(direction: turned(0), distance: 0.4)], [Grip(direction: turned(0), distance: 0.6)])
check("pushed away: \(pushed.distance) m", pushed.distance > 1.8 && pushed.distance < 2 && near(pushed.width, 0.8 * pow(pushed.distance, 0.55), 0.01))
let pulled = carry([Grip(direction: turned(0), distance: 0.5)], [Grip(direction: turned(0), distance: 0.35)])
check("pulled closer it looks bigger: \(pulled.distance) m", pulled.distance < 0.65 && pulled.width / pulled.distance > 0.8 * 1.15)
check("four dots beside the window", window.handles.count == 4 && window.handles.allSatisfy { window.hit($0) == nil && window.scaled(1.15).hit($0) != nil })
let unknown = carry([Grip(direction: turned(0), distance: nil)], [Grip(direction: turned(0.2), distance: nil)])
check("no depth: it still goes along", near(unknown.direction, turned(0.2), 0.01) && near(unknown.distance, 1))
let bigger = carry([Grip(direction: turned(-0.1), distance: 0.4), Grip(direction: turned(0.1), distance: 0.4)],
                   [Grip(direction: turned(-0.2), distance: 0.4), Grip(direction: turned(0.2), distance: 0.4)])
check("two hands apart: \(bigger.width) m wide", near(bigger.width, 1.6, 0.05) && near(bigger.direction, turned(0), 0.01))

/// A direction: degrees to the left, degrees up.
func heading(_ left: Float, _ up: Float) -> Vec3 {
    let a = left * .pi / 180, b = up * .pi / 180
    return Vec3(-sin(a) * cos(b), sin(b), -cos(a) * cos(b))
}
check("turning around with a window: it stays as high", near(carried(heading(0, 0), from: heading(0, -20), to: heading(175, -20)), heading(175, 0), 0.01))
check("half way it is there too", near(carried(heading(10, 5), from: heading(0, -20), to: heading(90, -20)), heading(100, 5), 0.01))
check("lying in bed: straight above you", carried(heading(0, 60), from: heading(0, 60), to: heading(0, 90)).y > 0.99)
check("no jump where the rules change", (0...40).allSatisfy { i in
    let up = 50 + Float(i), one = carried(heading(5, 5), from: heading(0, 0), to: heading(30, up)), next = carried(heading(5, 5), from: heading(0, 0), to: heading(30, up + 0.5))
    return length(one - next) < 0.08
})
for left: Float in [0, 90, 200] {
    let low = Quad.facing(heading(left, 50), distance: 1, width: 0.8, aspect: 1.6), high = Quad.facing(heading(left, 75), distance: 1, width: 0.8, aspect: 1.6)
    check("above you it does not turn over (\(left))", dot(low.right, high.right) > 0.6 && dot(low.down, high.down) > 0)
    let deep = Quad.facing(heading(left, -75), distance: 1, width: 0.8, aspect: 1.6), flat = Quad.facing(heading(left, -50), distance: 1, width: 0.8, aspect: 1.6)
    check("below you neither (\(left))", dot(deep.right, flat.right) > 0.6 && dot(deep.down, flat.down) > 0)
}
do { // two hands, and for a moment the depth of one of them is missing
    let two = [Grip(direction: turned(-0.1), distance: 0.35), Grip(direction: turned(0.1), distance: 0.35)]
    let lost = [Grip(direction: turned(-0.1), distance: 0.35), Grip(direction: turned(0.1), distance: nil)]
    var grab = Grab(two, window: window), widths: [Float] = []
    for i in 0..<60 { widths.append(grab.update((20..<30).contains(i) ? lost : two, Double(i) / 30).width) }
    check("one hand loses its depth: the size stays, \(widths.min()!)...\(widths.max()!)", widths.allSatisfy { near($0, 0.8, 0.02) })
}
let plane = Plane(point: Vec3(1, 0, -3), normal: Vec3(0, 0, 1))
check("the way to the wall", near(plane.away(from: Vec3(0, 0, -1), along: Vec3(0, 0, -1)) ?? 0, 2))
check("no wall along the wall", plane.away(from: Vec3(0, 0, 0), along: Vec3(1, 0, 0)) == nil && plane.away(from: Vec3(0, 0, 0), along: Vec3(0, 0, 1)) == nil)
var shift = matrix_identity_float4x4
shift.columns.3 = SIMD4(1, 2, 3, 1)
check("a place in the room", near(window.act(shift).centre, window.centre + Vec3(1, 2, 3)) && near(window.act(shift).right, window.right))
check("walked away and back", near(window.moved(by: Vec3(4, 0, 2)).moved(by: Vec3(-4, 0, -2)).centre, window.centre))

var calmed = SteadyDirection()
for i in 0..<10 { _ = calmed.add(Vec3(0, 0, -1), Double(i) / 30) }
check("one wild picture does not move the finger", near(calmed.add(normalize(Vec3(0.3, 0, -1)), 10.0 / 30), Vec3(0, 0, -1)))
_ = calmed.add(normalize(Vec3(0.3, 0, -1)), 11.0 / 30)
check("a second one does", calmed.value!.x > 0.1)

// MARK: Swipes

/// Plays a movement at 30 pictures a second: pairs of (seconds, radians to the right, radians up), straight lines in between.
func play(_ way: [(Double, Float, Float)], head: Bool = false, page: Bool = true) -> [Swipe.Way] {
    var swipe = Swipe(), found: [Swipe.Way] = [], t = 0.0
    while t <= way.last!.0 {
        let next = way.firstIndex { $0.0 >= t }!, b = way[next], a = way[max(0, next - 1)]
        let part = b.0 > a.0 ? Float((t - a.0) / (b.0 - a.0)) : 1
        let p = Vec2(a.1 + (b.1 - a.1) * part, a.2 + (b.2 - a.2) * part)
        if let one = swipe.update(t, place: p, view: head ? Vec2(repeating: 0) : p, onPage: page) { found.append(one) }
        t += 1.0 / 30
    }
    return found
}
check("a flick up", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0.02, 0.25)]) == [.up])
check("a flick to the left", play([(0, 0, 0), (0.4, 0, 0), (0.6, -0.25, 0.02)]) == [.left])
check("the hand goes back: only one swipe", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0, 0.25), (0.7, 0, 0.25), (0.95, 0, 0), (1.2, 0, 0)]) == [.up])
check("back, and the next flick", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0, 0.25), (0.7, 0, 0.25), (0.95, 0, 0), (1.3, 0, 0), (1.5, 0, 0.25)]) == [.up, .up])
check("after a rest it goes the other way too", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0, 0.25), (1.65, 0, 0.25), (1.85, 0, 0)]) == [.up, .down])
check("a moment up there, then the hand goes back: only one swipe", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0, 0.25), (1.1, 0, 0.25), (1.3, 0, 0)]) == [.up])
check("calmly to another place in half a second: no swipe", play([(0, 0, 0), (0.4, 0, 0), (0.9, 0, 0.25)]).isEmpty)
check("slowly to another place: no swipe", play([(0, 0, 0), (0.4, 0, 0), (1.2, 0, 0.3)]).isEmpty)
check("waving by without a rest: no swipe", play([(0, -0.6, 0), (0.5, 0.6, 0.1), (1.0, -0.6, 0)]).isEmpty)
check("crooked: no swipe", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0.2, 0.2)]).isEmpty)
check("only the head turned: no swipe", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0.3, 0)], head: true).isEmpty)
check("not on the page: no swipe", play([(0, 0, 0), (0.4, 0, 0), (0.6, 0, 0.25)], page: false).isEmpty)
check("a trembling finger: no swipe", play([(0, 0, 0), (0.2, 0.02, 0), (0.3, -0.01, 0.02), (0.5, 0.02, -0.02), (0.8, 0, 0.02)]).isEmpty)

// MARK: Whose hand

/// A hand with its fingers up, this far away, in a camera with this focal length.
func hand(at away: Float, focal: Float = 0.97, upside: Bool = false) -> HandShape {
    let s = focal / away, up: Float = upside ? 1 : -1
    func p(_ x: Float, _ y: Float) -> Vec2 { Vec2(0.6 + x * s, 0.6 + up * y * s) }
    return HandShape(wrist: p(0, 0), indexBase: p(-0.035, 0.09), indexJoint: p(-0.035, 0.15), indexTip: p(-0.035, 0.17),
                     middleBase: p(0, 0.09), middleTip: p(0, 0.17), littleBase: p(0.035, 0.08))
}
check("the size tells the distance", near(Owner.guess(hand(at: 0.5), focal: 0.97), 0.5, 0.03) && near(Owner.guess(hand(at: 1.4), focal: 0.97), 1.4, 0.08))
func mine(_ shape: HandShape, _ palm: Float?, _ wrist: Float?) -> Bool { Owner.mine(shape, guess: Owner.guess(shape, focal: 0.97), palm: palm, wrist: wrist) }
check("your own hand", mine(hand(at: 0.45), 0.45, 0.4) && mine(hand(at: 0.7), 0.7, 0.62) && mine(hand(at: 0.5), nil, nil))
check("the LiDAR missed your hand", mine(hand(at: 0.45), 2.3, 2.3))
check("the LiDAR missed your stretched arm", mine(hand(at: 0.7), 2.3, 2.3))
check("somebody across the room", !mine(hand(at: 1.5), 1.5, 1.4) && !mine(hand(at: 1.5), nil, nil))
check("somebody opposite reaches out to you", !mine(hand(at: 0.7, upside: true), 0.7, 0.8))
check("your hand hanging down", mine(hand(at: 0.5, upside: true), 0.5, 0.48))

// MARK: The pistol

/// A hand at 30 pictures a second: (seconds, radians to the left, radians up, metres). head: how much of it is only the head.
func kicks(_ way: [(Double, Float, Float, Float?)], head: Float = 0) -> [Float] {
    var kick = Kick(), found: [Float] = [], t = 0.0
    while t <= way.last!.0 {
        let next = way.firstIndex { $0.0 >= t }!, b = way[next], a = way[max(0, next - 1)]
        let part = b.0 > a.0 ? Float((t - a.0) / (b.0 - a.0)) : 1
        let yaw = a.1 + (b.1 - a.1) * part, pitch = a.2 + (b.2 - a.2) * part
        var away: Float?
        if let near = a.3, let far = b.3 { away = near + (far - near) * part }
        let direction = Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
        let turn = simd_quatf(angle: head * pitch, axis: Vec3(1, 0, 0))
        if let aim = kick.update(t, direction: direction, head: turn, distance: away) { found.append(asin(aim.y)) }
        t += 1.0 / 30
    }
    return found
}
let one = kicks([(0, 0, 0.1, nil), (0.5, 0, 0.1, nil), (0.6, 0, 0.3, nil), (0.85, 0, 0.1, nil), (1.4, 0, 0.1, nil)])
check("a kick up is one shot", one.count == 1)
check("it hits where the pistol pointed before", one.first.map { near($0, 0.1, 0.02) } ?? false)
check("two shots", kicks([(0, 0, 0, nil), (0.5, 0, 0, nil), (0.6, 0, 0.2, nil), (0.85, 0, 0, nil), (1.1, 0, 0, nil), (1.2, 0, 0.2, nil), (1.5, 0, 0, nil)]).count == 2)
check("a pull back is a shot too", kicks([(0, 0, 0, 0.5), (0.5, 0, 0, 0.5), (0.65, 0, 0.02, 0.4), (0.9, 0, 0, 0.5), (1.4, 0, 0, 0.5)]).count == 1)
check("lifting the hand: no shot", kicks([(0, 0, -0.5, nil), (1.2, 0, 0.1, nil), (1.8, 0, 0.1, nil)]).isEmpty)
check("aiming around: no shot", kicks([(0, 0, 0, nil), (0.4, 0.3, 0.1, nil), (0.8, -0.2, 0.2, nil), (1.3, 0.1, 0, nil), (1.8, 0.1, 0, nil)]).isEmpty)
check("the hand falls: no shot", kicks([(0, 0, 0.2, nil), (0.5, 0, 0.2, nil), (0.65, 0, -0.1, nil), (1, 0, -0.1, nil)]).isEmpty)
check("head and hand go up together: no shot", kicks([(0, 0, 0, nil), (0.5, 0, 0, nil), (0.6, 0, 0.2, nil), (1, 0, 0.2, nil)], head: 1).isEmpty)

var gallery = Gallery()
let eye = Vec3(0.3, 0.1, -0.2)
gallery.begin(10, ahead: 0.4, seed: 99)
var clock = 10.0, most = 0, nearWall = true
while clock < 14 {
    _ = gallery.update(clock, eye: eye) { _ in 2 }
    most = max(most, gallery.targets.count)
    nearWall = nearWall && gallery.targets.allSatisfy { length($0.place - eye) < 1.9 && length($0.place - eye) > 0.9 }
    clock += 1.0 / 60
}
check("targets pop up", most >= 2 && most <= Gallery.most + 1)
check("they stand in front of the wall", nearWall)
if let target = gallery.targets.first(where: { $0.hitAt == nil }) {
    let way = normalize(target.centre(clock) - eye)
    let points = gallery.shoot(clock, eye: eye, way, wall: 2)
    check("the middle counts most", points == (target.gold ? 30 : 10) && gallery.hits == 1)
    check("a miss makes a hole", gallery.shoot(clock, eye: eye, Vec3(0, -1, 0), wall: 1.2) == 0 && gallery.holes.count == 1 && gallery.streak == 0)
} else { check("a target to shoot at", false) }
check("no target where you cannot see", { var g = Gallery(); g.begin(0, ahead: 0, seed: 5); for i in 0..<200 { _ = g.update(Double(i) / 60, eye: eye) { _ in nil } }; return g.targets.isEmpty }())
check("the round ends and the record stays", gallery.update(60, eye: eye) { _ in 2 } && !gallery.runs && gallery.best == gallery.score && gallery.best > 0)

// MARK: At night

check("by day nothing changes", LowLight.wanted([Float](repeating: 0.4, count: 100), .auto) == 1 && LowLight.lift(Vec3(0.2, 0.5, 0.7), 1) == Vec3(0.2, 0.5, 0.7))
let street = [Float](repeating: 0.03, count: 90) + [Float](repeating: 1, count: 10) // dark, with a lamp
check("at night it gets lighter", LowLight.wanted(street, .auto) > 4 && LowLight.wanted(street, .more) > 9)
check("but not without end", LowLight.wanted([Float](repeating: 0, count: 100), .more) == 14)
check("a lamp stays a lamp", near(LowLight.lift(Vec3(1, 1, 1), 8), Vec3(1, 1, 1), 0.01))
check("the dark becomes clear", LowLight.lift(Vec3(0.04, 0.04, 0.04), 8).x > 0.18)
check("the order stays", { var last: Float = -1; for i in 0...50 { let x = Float(i) / 50, y = LowLight.lift(Vec3(x, x, x), 10).x; if y < last { return false }; last = y }; return true }())
var eyes = LowLight()
for _ in 0..<240 { eyes.update(street, .auto, dt: 1.0 / 60) }
check("the eyes get used to it", near(eyes.gain, LowLight.wanted(street, .auto), 0.05))

/// A dark room with grain, moved by some dots.
func darkPicture(_ dx: Int, _ dy: Int, grain: Int, _ seed: UInt64) -> CVPixelBuffer {
    let pixels = Darkroom.buffer(640, 480, kCVPixelFormatType_32BGRA)!
    var state = seed &* 0x9E3779B97F4A7C15 | 1
    CVPixelBufferLockBaseAddress(pixels, [])
    let base = CVPixelBufferGetBaseAddress(pixels)!, rowBytes = CVPixelBufferGetBytesPerRow(pixels)
    for y in 0..<480 {
        let row = (base + y * rowBytes).assumingMemoryBound(to: UInt8.self)
        for x in 0..<640 {
            let a = x + dx, b = y + dy
            var shape = b > 330 ? 1 : 2 // a floor and a wall, and a few things in front of them
            if a > 90 && a < 210 && b > 80 && b < 190 { shape = 5 }
            if a > 330 && a < 380 && b > 150 && b < 400 { shape = 0 }
            if a + b > 760 && a - b > 150 && b > 220 { shape = 4 }
            if (a - 480) * (a - 480) + (b - 130) * (b - 130) < 2500 { shape = 6 }
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            let noise = grain == 0 ? 0 : Int(state % UInt64(2 * grain + 1)) - grain
            let value = UInt8(max(0, min(255, 14 + shape * 9 + noise)))
            for c in 0..<3 { row[x * 4 + c] = value }
            row[x * 4 + 3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(pixels, [])
    return pixels
}
/// How far two pictures are from each other, in the middle.
func apart(_ a: CIImage, _ b: CIImage, _ room: Darkroom) -> Float {
    let one = Darkroom.buffer(640, 480, kCVPixelFormatType_32BGRA)!, two = Darkroom.buffer(640, 480, kCVPixelFormatType_32BGRA)!
    let space = CGColorSpace(name: CGColorSpace.sRGB)
    room.draw(a, into: one, space)
    room.draw(b, into: two, space)
    CVPixelBufferLockBaseAddress(one, .readOnly); CVPixelBufferLockBaseAddress(two, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(one, .readOnly); CVPixelBufferUnlockBaseAddress(two, .readOnly) }
    let p = CVPixelBufferGetBaseAddress(one)!, q = CVPixelBufferGetBaseAddress(two)!, rowBytes = CVPixelBufferGetBytesPerRow(one)
    var sum: Float = 0, count: Float = 0
    for y in 60..<420 { for x in 60..<580 {
        let i = y * rowBytes + x * 4
        sum += abs(Float(p.load(fromByteOffset: i, as: UInt8.self)) - Float(q.load(fromByteOffset: i, as: UInt8.self))); count += 1
    } }
    return sum / count
}
let darkroom = Darkroom(software: true)
let clean = CIImage(cvPixelBuffer: darkPicture(0, 0, grain: 0, 1)), single = darkPicture(0, 0, grain: 12, 2)
let layers = NightStack(single, darkroom, gain: 8)
var step = 1
while !layers.isDone { layers.add(darkPicture(step % 4 * 3, step % 3 * 2, grain: 12, UInt64(step + 2))); step += 1 }
let alone = apart(CIImage(cvPixelBuffer: single), clean, darkroom), together = layers.image.map { apart($0, clean, darkroom) } ?? 99
print("ways:", layers.ways.prefix(5).map { String(format: "%.1f %.1f", Double($0.dx), Double($0.dy)) })
print("night photo: \(layers.taken) of \(layers.tried) pictures laid together, grain \(alone) -> \(together)")
if layers.taken > 5 { check("ten pictures have less grain than one", together < alone * 0.6) } else { print("no Vision here: the night photo was not checked") }
let brighter = darkroom.lifted(clean, 8, calm: false)
check("a lifted picture is lighter", apart(brighter, clean, darkroom) > 40)
check("a small picture for the hand", darkroom.small(single, 6, width: 320).map { CVPixelBufferGetHeight($0) == 240 } ?? false)

// MARK: Softly

var a60: Float = 0, a120: Float = 0
for _ in 0..<6 { a60 += (1 - a60) * ease(1.0 / 60, over: 0.05) }
for _ in 0..<12 { a120 += (1 - a120) * ease(1.0 / 120, over: 0.05) }
check("the same at 60 and at 120", near(a60, a120, 1e-3) && a60 > 0.8)
let there = window.moved(by: Vec3(1, 0, 0))
check("half way", near(window.toward(there, 0.5)?.centre ?? Vec3(9, 9, 9), window.centre + Vec3(0.5, 0, 0)))
check("does not turn over", window.toward(Quad(corner: window.corner, right: -window.right, down: window.down), 0.5) == nil)

// MARK: Bayra

let sayings: [(String, [Wish]?)] = [
    ("Байра", []),
    ("Байера", []),
    ("Байер открой ютуб", [.open(.youtube)]),
    ("бай ера открой тикток", [.open(.tiktok)]),
    ("Байра, открой ютуб", [.open(.youtube)]),
    ("байра открой YouTube", [.open(.youtube)]),
    ("Байра открой ю туб и включи кино", [.open(.youtube), .cinema(true)]),
    ("Открой тик ток, Байра", [.open(.tiktok)]),
    ("ну и что он сказал байра закрой инстаграм", [.shut(.instagram)]),
    ("Байра открой телеграм", [.open(.telegram)]),
    ("Байра открой звонок", [.open(.call)]),
    ("Байра позвони Виталию", [.phone(["виталию"])]),
    ("Байра ответь на звонок", [.pickUp]),
    ("Байра положи трубку", [.hangUp]),
    ("Байра покажи другу экран", [.reveal(true)]),
    ("Байра не показывай экран", [.reveal(false)]),
    ("Байра прочитай сообщения", [.read]),
    ("Байра открой чат", [.open(.chat)]),
    ("Байра открой почту", [.open(.gmail)]),
    ("Байра найди почти идеальный фильм", [.find("почти идеальный фильм", .youtube)]),
    ("Байра сделай мне окошко", [.open(.menu)]),
    ("Байра поставь передо мной", [.gather]),
    ("Байра поставь окно передо мной", [.gather]),
    ("Байра поставь ютуб передо мной", [.open(.youtube)]),
    ("Байра иди ко мне", [.gather]),
    ("Байра закрой", [.shut(nil)]),
    ("Байра закрой окно", [.shut(nil)]),
    ("Байра убери все", [.shutAll]),
    ("Байра закрой все окна", [.shutAll]),
    ("Байра повесь на стену", [.wall]),
    ("Байра сделай больше", [.bigger]),
    ("Байра сделай ютуб побольше", [.bigger]),
    ("Байра уменьши окно", [.smaller]),
    ("Байра ближе", [.nearer]),
    ("Байра отодвинь подальше", [.further]),
    ("Байра выключи кино", [.cinema(false)]),
    ("Байра включи озеро", [.around(2)]),
    ("Байра верни комнату", [.around(0)]),
    ("Байра полумрак", [.around(1)]),
    ("Байра включи ночной режим", [.night(1)]),
    ("Байра темно ничего не вижу", [.night(1)]),
    ("Байра включи лидар", [.night(3)]),
    ("Байра включи зеленый лидар", [.night(2)]),
    ("Байра покажи квартиру", [.open(.plan)]),
    ("Байра открой план квартиры", [.open(.plan)]),
    ("Байра покажи мой дом сверху", [.open(.plan)]),
    ("Байра макет", [.open(.plan)]),
    ("Байра убери макет", [.shut(.plan)]),
    ("Байра отсканируй комнату", [.scan(true)]),
    ("Байра начни скан", [.scan(true)]),
    ("Байра запомни комнату", [.scan(true)]),
    ("Байра закончи скан", [.scan(false)]),
    ("Байра готово", [.scan(false)]),
    ("Байра включи память", [.night(4)]),
    ("Байра забудь комнату", [.forget]),
    ("Байра включи тепловизор", [.night(3)]),
    ("Байра выключи тепловизор", [.night(0)]),
    ("Байра выключи ночь", [.night(0)]),
    ("Байра пауза", [.play(false)]),
    ("Байра поставь на паузу", [.play(false)]),
    ("Байра стоп", [.play(false)]),
    ("Байра играй", [.play(true)]),
    ("Байра продолжай", [.play(true)]),
    ("Байра перемотай на тридцать секунд вперёд", [.skip(30)]),
    ("Байра перемотай назад на минуту", [.skip(-60)]),
    ("Байра листай вниз", [.scroll(down: true)]),
    ("Байра листай дальше", [.scroll(down: true)]),
    ("Байра следующее видео", [.scroll(down: true)]),
    ("Байра вверх", [.scroll(down: false)]),
    ("Байра назад", [.back]),
    ("Байра найди Рик и Морти", [.find("рик и морти", .youtube)]),
    ("Байра найди на ютубе рецепт борща", [.find("рецепт борща", .youtube)]),
    ("Байра включи на ютубе Кизару", [.find("кизару", .youtube)]),
    ("Байра включи Кизару", [.find("кизару", .youtube)]),
    ("Байра найди в тиктоке смешные коты", [.find("смешные коты", .tiktok)]),
    ("Байра включи первое видео", [.pick(1)]),
    ("Байра третье", [.pick(3)]),
    ("Байра поставь таймер на пять минут", [.timer(300)]),
    ("Байра засеки двадцать пять минут", [.timer(1500)]),
    ("Байра таймер на 10 минут", [.timer(600)]),
    ("Байра таймер на полчаса", [.timer(1800)]),
    ("Байра напомни через полтора часа", [.timer(5400)]),
    ("Байра таймер на час и десять минут", [.timer(4200)]),
    ("Байра останови таймер", [.stopTimer]),
    ("Байра выключи будильник", [.stopTimer]),
    ("Байра открой таймер", [.open(.timer)]),
    ("Байра сфотографируй", [.photo]),
    ("Байра сделай фото", [.photo]),
    ("Байра сними видео", [.film(true)]),
    ("Байра останови запись", [.film(false)]),
    ("Байра открой камеру", [.open(.camera)]),
    ("Байра бинокль", [.open(.binoculars)]),
    ("Байра начни тир", [.shoot]),
    ("Байра открой тир", [.open(.game)]),
    ("Байра сколько времени", [.time]),
    ("Байра который час", [.time]),
    ("Байра что ты умеешь", [.help]),
    ("Байра спасибо", [.thanks]),
    ("Байра не слушай", [.quiet]),
    ("Байра громче", [.volume]),
    ("Байра открой настройки", [.open(.settings)]),
    ("Байра какая погода завтра", []),
    ("бай ра открой меню", [.open(.menu)]),
    ("байра открой клавиатуру", [.open(.keyboard)]),
    ("байра сними с паузы", [.play(true)]),
    ("байра не закрывай", []),
    ("байра не снимай", []),
    ("байра выключи свет", []),
    ("байра закрой это окно", [.shut(nil)]),
    ("байра убери все окна кроме ютуба", []),
    ("байра сними ютуб со стены", [.gather]),
    ("байра отмотай назад на минуту", [.skip(-60)]),
    ("байра на минуту назад", [.skip(-60)]),
    ("байра таймер на минуту тридцать", [.timer(90)]),
    ("байра таймер на сто двадцать минут", [.timer(7200)]),
    ("байра будильник на семь утра", [.open(.timer)]),
    ("байра найди инструкцию как завязать галстук", [.find("инструкцию как завязать галстук", .youtube)]),
    ("байра включи игру престолов", [.find("игру престолов", .youtube)]),
    ("байра пожалуйста включи Кизару", [.find("кизару", .youtube)]),
    ("байра выйди из кино", [.cinema(false)]),
    ("байра вернись назад", [.back]),
    ("байра сделай погромче", [.volume]),
    ("байра убери клавиатуру", [.shut(.keyboard)]),
    ("байра напиши привет как дела", [.write("привет как дела")]),
    ("байра напиши сними кино и приходи", [.write("сними кино и приходи")]),
    ("сегодня хорошая погода", nil),
    ("открой ютуб", nil),
]
for (saying, wanted) in sayings {
    let found = Words.called(Words.split(saying)).map { Words.wishes($0.rest) }
    check("«\(saying)»: \(String(describing: found))", found == wanted)
}
check("a word like her name counts only with an order", Words.called(Words.split("вкусная байка"))?.sure == false && Words.called(Words.split("Байра"))?.sure == true && Words.called(Words.split("Байер"))?.sure == true)
check("spoken time", Words.spoken(300) == "5 минут" && Words.spoken(60) == "1 минуту" && Words.spoken(90) == "1 минуту 30 секунд" && Words.spoken(5400) == "1 час 30 минут" && Words.spoken(1320) == "22 минуты")

/// Says it word by word, and tells what she understood and when.
func listen(_ said: [(Double, String)], until end: Double, wake: Double? = nil) -> [(t: Double, event: Ear.Event)] {
    var ear = Ear(), found: [(t: Double, event: Ear.Event)] = [], next = 0, t = 0.0
    while t < end {
        if let wake, t >= wake, t < wake + 0.05 { ear.wake(t) }
        if next < said.count, t >= said[next].0 { ear.hear(said[next].1, t); next += 1 }
        if let event = ear.wait(t) { found.append((t, event)) }
        t += 0.05
    }
    return found
}
let ordered = listen([(0.2, "Байра"), (0.5, "Байра открой"), (0.8, "Байра открой ютуб")], until: 4)
check("an order in one breath: \(ordered)", ordered.map(\.event) == [.wishes([.open(.youtube)])] && ordered[0].t < 1.7)
check("only the name", listen([(0.2, "Байра")], until: 4).map(\.event) == [.called])
check("then without the name", listen([(0.2, "открой"), (0.5, "открой ютуб")], until: 4, wake: 0).map(\.event) == [.wishes([.open(.youtube)])])
check("nobody called her", listen([(0.2, "открой"), (0.5, "открой ютуб")], until: 4).isEmpty)
check("she waits for the number", listen([(0.2, "Байра поставь таймер на"), (1.3, "Байра поставь таймер на пять минут")], until: 5).map(\.event) == [.wishes([.timer(300)])])
check("a film with her name in it does not give orders", listen([(0.2, "майора"), (0.6, "майора ждет большое будущее и он пойдет назад домой")], until: 5).isEmpty)
check("«закрой…» waits for the word after it", listen([(0.2, "Байра закрой"), (1.2, "Байра закрой тикток")], until: 5).map(\.event) == [.wishes([.shut(.tiktok)])])
check("not understood", listen([(0.2, "Байра какая погода")], until: 5).map(\.event) == [.puzzled])
check("just talking about a story", listen([(0.2, "вкусная байка"), (0.6, "вкусная байка про кота")], until: 5).isEmpty)
let film = (0..<40).map { (0.2 + Double($0) * 0.3, "Байра открой ютуб" + String(repeating: " бла", count: $0)) }
check("somebody goes on talking: she does not wait for ever", listen(film, until: 12).first.map { $0.t < 7 } ?? false)
let letter = (0..<30).map { (0.2 + Double($0) * 0.3, "Байра напиши привет" + String(repeating: " бла", count: $0)) }
check("a long message is heard to its end", listen(letter, until: 14).first.map { $0.t > 9 } ?? false)

// MARK: Talking

check("whose key it is", Mind.service(for: "gsk_abc") == Mind.groq && Mind.service(for: "sk-or-v1-abc") == Mind.router && Mind.service(for: "") == nil)
let talkParts = Mind.parts("Сейчас **исправим**! 😄\n>> найди на ютубе смешные видео")
check("she says it, and does it: \(talkParts)", talkParts.says == "Сейчас исправим!" && talkParts.order == "найди на ютубе смешные видео")
check("the order is one of ours", Words.wishes(Words.split(talkParts.order)) == [.find("смешные видео", .youtube)])
check("only talk", Mind.parts("Отлично, а у тебя?").order.isEmpty)
check("she does not go on for ever", Mind.parts(String(repeating: "Это длинно. ", count: 90)).says.count <= 420)
check("the AI calls and writes to nobody", !Mind.allows(.phone(["виталий"])) && !Mind.allows(.write("привет")) && !Mind.allows(.send) && !Mind.allows(.tap("купить")) && Mind.allows(.open(.youtube)))
var talk = Mind()
let talkLetter = talk.letter("Как дела?", model: "openai/gpt-oss-120b", open: "", clock: "12:00", 0).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
check("the letter", (talkLetter?["messages"] as? [[String: String]])?.last == ["role": "user", "content": "Как дела?"])
let talkAnswer = talk.read(Data(#"{"choices":[{"message":{"content":"Лучше всех!"}}]}"#.utf8))
check("the answer is remembered", talkAnswer?.says == "Лучше всех!" && talk.turns.count == 2 && talk.read(Data("{}".utf8)) == nil)
_ = talk.letter("Привет", model: "x", open: "", clock: "", 5000)
check("after a while it is another talk", talk.turns.count == 1)

// MARK: Drawing in the air

var sketch = Sketch()
sketch.floor = 0
var drawnAt = 0.0
for i in 0...90 { // a trembling hand draws a level line
    drawnAt += 1.0 / 30
    let x: Float = Float(i) / 150, z: Float = i % 2 == 0 ? -0.796 : -0.804
    sketch.draw(Vec3(x, 1.2, z), drawnAt)
}
sketch.lift(colour: 1, half: 0.005, falls: false)
check("one line, nothing under the pen", sketch.lines.count == 1 && sketch.live.isEmpty)
let level = sketch.lines[0]
check("the trembling is gone", level.points.allSatisfy { abs(level.world($0).z + 0.8) < 0.003 && abs(level.world($0).y - 1.2) < 0.001 })
check("it is as long as it was drawn", { let x = level.points.map { level.world($0).x }; return x.min()! < 0.02 && x.max()! > 0.5 }())
sketch.update(1)
check("it hangs", abs(sketch.lines[0].place.y - 1.2) < 0.001)
sketch.draw(Vec3(0, 1, -1), 100); sketch.lift(colour: 2, half: 0.005, falls: false)
check("a short touch leaves a pearl", sketch.lines.count == 2 && sketch.lines[1].points.count == 1)
sketch.undo()
check("undo takes the last one", sketch.lines.count == 1)
sketch.clear(); sketch.undo()
check("what was cleared comes back", sketch.lines.count == 1)
let spot = simd_float4x4(rows: [SIMD4(0, 0, 1, 2), SIMD4(0, 1, 0, 0.5), SIMD4(-1, 0, 0, 1), SIMD4(0, 0, 0, 1)])
var other = Sketch()
if let data = sketch.saved(from: spot) { other.bringBack(data, to: spot) }
check("it is the same after saving", other.lines.count == 1 && other.lines[0].points.count == level.points.count && zip(other.lines[0].points, level.points).allSatisfy { length(other.lines[0].world($0) - level.world($1)) < 0.0003 })

// One end is lower: it hits first, the line turns over, bounces and lies still on the floor.
var wire = Sketch()
wire.floor = 0
var slope: [Vec3] = []
for i in 0...60 { let part = Float(i) / 60; slope.append(Vec3(part * 0.5, 1 + part * 0.3, -1)) }
wire.add(slope, colour: 0, half: 0.005, falls: true)
var firstHit = 0.0, hardest: Float = 0, lowest: Float = 1, fallen = 0.0
while fallen < 6, wire.lines.first?.falls == true {
    fallen += 1.0 / 60
    wire.update(1.0 / 60)
    let knock = wire.hit()
    if knock > 0, firstHit == 0 { firstHit = fallen }
    hardest = max(hardest, knock)
    if let line = wire.lines.first { lowest = min(lowest, line.points.map { line.world($0).y }.min()!) }
}
check("it falls as long as a stone does", near(Float(firstHit), sqrt(2 * 0.995 / 9.81), 0.03))
check("it hits as hard as a stone", near(hardest, 4.42, 0.25))
check("it never sinks into the floor", lowest > -0.03)
check("it comes to rest", fallen < 5 && wire.lines.count == 1)
let flat = wire.lines[0].points.map { wire.lines[0].world($0).y }
check("it lies on the floor", flat.max()! < 0.03 && flat.min()! > -0.003)
let oneEnd: Vec3 = wire.lines[0].world(wire.lines[0].points[0]), otherEnd: Vec3 = wire.lines[0].world(wire.lines[0].points[60])
check("it keeps its shape", near(length(oneEnd - otherEnd), length(Vec3(0.5, 0.3, 0)), 0.002))

// Taken and thrown: it flies away in that direction.
var thrown = Sketch()
thrown.floor = 0
thrown.add([Vec3(0, 1.4, -0.6), Vec3(0.05, 1.4, -0.6), Vec3(0.1, 1.4, -0.6)], colour: 0, half: 0.005)
let eyeHere = Vec3(0, 1.6, 0)
check("too far from the hand", !thrown.take(Vec3(0.5, 1.4, -0.6), from: eyeHere, 0))
check("the hand takes it, even when the depth is not exact", thrown.take(Vec3(0.05, 1.42, -0.68), from: eyeHere, 0))
for i in 1...12 {
    let part = Float(i), hand = Vec3(0.05, 1.42 + 0.01 * part, -0.68 - 0.06 * part)
    thrown.carry(hand, Double(i) / 30)
}
thrown.release(falls: true)
check("it flies as fast as the hand", thrown.lines[0].speed.z < -1.2 && thrown.lines[0].speed.z > -2.2)
for _ in 0..<300 { thrown.update(1.0 / 60) }
check("and lands further away", thrown.lines.count == 1 && thrown.lines[0].place.z < -1.8 && thrown.lines[0].place.y < 0.05)
check("the rubber takes only what it touches", !thrown.rub(Vec3(0, 1.4, -0.6), from: eyeHere) && thrown.rub(thrown.lines[0].place, from: eyeHere) && thrown.lines.isEmpty)

// MARK: Messages

var book = ChatBook()
let vitali = Friend(id: "a", name: "Виталий"), maxim = Friend(id: "tg7", name: "Максим Ш", telegram: 7)
book.add(vitali); book.add(maxim); book.add(Friend(id: "a", name: "Другой"))
check("a friend is there once, under your name", book.friends.count == 2 && book.friends[0].name == "Виталий")
check("a message", book.add(Message(id: "1", friend: "a", mine: false, text: "привет", t: 5)))
check("the same message again", !book.add(Message(id: "1", friend: "a", mine: false, text: "привет", t: 5)))
check("strangers cannot write", !book.add(Message(id: "2", friend: "zzz", mine: false, text: "spam", t: 6)))
check("one is unread", book.allUnread == 1 && book.unread("a") == 1 && book.unread("tg7") == 0)
book.add(Message(id: "3", friend: "a", mine: true, text: "как дела", t: 7, seen: true))
check("not there yet", book.waiting("a").map(\.id) == ["3"])
book.arrived("3"); book.seen("a")
check("arrived and read", book.waiting("a").isEmpty && book.allUnread == 0)
check("the last one first", book.latestFirst.first?.id == "a")
check("his name in another case", book.addressed(Words.split("Виталику привет как дела"))?.rest == ["привет", "как", "дела"] && book.addressed(Words.split("другу Максиму ты где"))?.friend.id == "tg7")
check("nobody's name", book.addressed(Words.split("привет как дела")) == nil && book.addressed(Words.split("вижу тебя")) == nil)
check("the file", (try? JSONDecoder().decode(ChatBook.self, from: JSONEncoder().encode(book))) == book)
check("the link's number is not the secret", Inbox.id("x").count == 32 && Inbox.id("x") != Inbox.token("x") && Inbox.id("x") == Inbox.id("x"))
check("the page counts it the same way", Inbox.id("test") == "708648f72f1da50d04ac6e2e0f1a135d")
let news = TelegramNews.read(Data(#"{"ok":true,"result":[{"update_id":5,"message":{"date":10,"text":"/start abc","chat":{"id":7,"first_name":"Max"}}},{"update_id":6,"message":{"date":11,"photo":[],"chat":{"id":7,"first_name":"Max"}}}]}"#.utf8))
check("Telegram's news", news?.count == 2 && news?[0].code == "abc" && news?[0].chat == 7 && news?[1].text.isEmpty == false)
let kinds = TelegramNews.read(Data(#"{"ok":true,"result":[{"update_id":1,"message":{"sticker":{"emoji":"😂"}}},{"update_id":2,"message":{"voice":{"duration":12}}},{"update_id":3,"message":{"photo":[{}],"caption":"смотри"}},{"update_id":4,"message":{"dice":{}}},{"update_id":5}]}"#.utf8))
check("a sticker, a voice, a photo", kinds?.map(\.text) == ["😂", "[голосовое, 12 с]", "[фото] смотри", "[сообщение, которое видно только в Telegram]", ""])
check("a photo from Telegram", TelegramNews.read(Data(#"{"ok":true,"result":[{"update_id":1,"message":{"photo":[{"file_id":"small"},{"file_id":"big","file_size":90000}]}}]}"#.utf8))?.first?.photo == "big"
      && TelegramNews.path(Data(#"{"ok":true,"result":{"file_path":"photos/1.jpg"}}"#.utf8)) == "photos/1.jpg")
check("messages of the last version can still be read", (try? JSONDecoder().decode(Message.self, from: Data(#"{"id":"a","friend":"b","mine":true,"text":"c","t":1,"arrived":true,"seen":true}"#.utf8)))?.photo == nil
      && (try? JSONDecoder().decode(Message.self, from: Data(#"{"id":"a","friend":"b","mine":true,"text":"c","t":1,"arrived":true,"seen":true}"#.utf8)))?.text == "c")
do { // a photo is made smaller, anything else is not taken
    let canvas = CGContext(data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    canvas.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
    canvas.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
    let data = NSMutableData()
    let place = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(place, canvas.makeImage()!, nil)
    CGImageDestinationFinalize(place)
    let picture = Album.keep(data as Data)
    check("a photo is kept, not too big", picture?.width == 1600 && abs((picture?.height ?? 0) - 1067) <= 1)
    let bytes = picture.flatMap { try? Data(contentsOf: Album.file($0)) }
    check("it is a JPEG now", bytes?.prefix(2) == Data([0xFF, 0xD8]))
    check("anything else is no photo", Album.keep(Data("<html>".utf8)) == nil)
    var book = ChatBook()
    book.add(Friend(id: "f", name: "Max"))
    book.add(Message(id: "1", friend: "f", mine: false, text: "[фото]", t: 1))
    if let picture { book.attach(picture, "1", "f") }
    check("the photo finds its message", book.with("f").first?.photo == picture && book.photos.count == 1)
    book.remove("f")
    check("and goes with it", book.photos.isEmpty)
    if let picture {
        Album.remove([picture])
        check("the file, too", !FileManager.default.fileExists(atPath: Album.file(picture).path))
    }
}

/// Films two seconds of grey with a tone and looks at what is in the file.
func film(soundUntil: Double, seconds: Double) -> (picture: Double, sound: Double)? {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).mp4")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!, start = 1000.0
    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, 640, 480, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &pixels)
    guard let pixels, let film = Film(file, pixels, start, sound: format) else { return nil }
    var heard = 0
    for frame in 0..<Int(seconds * 30) {
        let t = Double(frame) / 30
        while Double(heard) / 48000 <= t, Double(heard) / 48000 < soundUntil {
            let piece = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            piece.frameLength = 1600
            for i in 0..<1600 { piece.floatChannelData![0][i] = 0.3 * sinf(Float(heard + i) * 2 * .pi * 440 / 48000) }
            let at = start + Double(heard) / 48000
            if let sample = Film.sample(piece, at) { film.add(sample, at, format) }
            heard += 1600
        }
        for _ in 0..<400 where !film.isReady { usleep(5000) }
        film.add(pixels, start + t)
    }
    let ready = DispatchSemaphore(value: 0)
    var made: URL?
    film.finish { made = $0; ready.signal() }
    guard ready.wait(timeout: .now() + 20) == .success, let made else { return nil }
    let all = AVURLAsset(url: made)
    defer { try? FileManager.default.removeItem(at: made) }
    return (all.tracks(withMediaType: .video).first?.timeRange.duration.seconds ?? 0, all.tracks(withMediaType: .audio).first?.timeRange.duration.seconds ?? 0)
}
let talkie = film(soundUntil: 9, seconds: 2)
print("a film with sound: picture \(talkie?.picture ?? -1) s, sound \(talkie?.sound ?? -1) s")
check("a film has its picture and its sound", (talkie?.picture ?? 0) > 1.8 && (talkie?.sound ?? 0) > 1.8)
let broken = film(soundUntil: 1, seconds: 5)
print("the sound ends early: picture \(broken?.picture ?? -1) s, sound \(broken?.sound ?? -1) s")
check("a film goes on when the microphone is taken away", (broken?.picture ?? 0) > 4.7 && (broken?.sound ?? 0) > 0.7)
check("Telegram refuses", TelegramNews.read(Data(#"{"ok":false,"description":"Unauthorized"}"#.utf8)) == nil && TelegramNews.trouble(Data(#"{"ok":false,"description":"Unauthorized"}"#.utf8)) == "Unauthorized")

// The camera must not switch to and fro: helped, the same dark room gives a lighter picture.
var sense = DarkSense(), changes = 0, moment = 0.0
for _ in 0..<600 { // two minutes
    moment += 0.2
    let help: Float = sense.dark ? 4 : 1
    if sense.update(moment, picture: min(0.9, 0.16 * help), seconds: 1.0 / 60, sensitivity: 1600) { changes += 1 }
}
check("in a dark room it is switched once", sense.dark && changes == 1)
for _ in 0..<50 { moment += 0.2; _ = sense.update(moment, picture: 0.5, seconds: 1.0 / 60, sensitivity: 200) }
check("the light goes on", !sense.dark)

// MARK: Keyboard

var typing = Keyboard(latin: false)
func boxes(_ keyboard: Keyboard, _ what: String) {
    let keys = keyboard.keys, all = CGRect(origin: .zero, size: Keyboard.size)
    check("\(what): every key once", Set(keys.map(\.key)).count == keys.count)
    check("\(what): inside the window", keys.allSatisfy { all.insetBy(dx: 12, dy: 8).contains($0.box) && $0.box.minY > 110 })
    check("\(what): big enough", keys.allSatisfy { $0.box.width > 95 && $0.box.height > 90 })
    let touching = keys.indices.contains { a in keys.indices.contains { b in a < b && keys[a].box.insetBy(dx: -4, dy: -4).intersects(keys[b].box.insetBy(dx: -4, dy: -4)) } }
    check("\(what): no two keys touch", !touching)
}
boxes(typing, "Russian")
let russian = Set("абвгдежзийклмнопрстуфхцчшщъыьэюя".map { Key.text(String($0)) })
check("all Russian letters but ё", russian.isSubset(of: typing.keys.map(\.key)))
check("a letter", typing.press(.text("п")) == "п")
_ = typing.press(.shift)
check("one capital letter", typing.keys.contains { $0.key == .text("П") } && typing.press(.text("П")) == "П" && !typing.capital)
let languageAt = typing.keys.firstIndex { $0.key == .language }, eraseAt = typing.keys.firstIndex { $0.key == .erase }
_ = typing.press(.language)
boxes(typing, "Latin")
check("all Latin letters", Set("abcdefghijklmnopqrstuvwxyz".map { Key.text(String($0)) }).isSubset(of: typing.keys.map(\.key)) && typing.isLatin)
_ = typing.press(.signs)
boxes(typing, "Signs")
check("a resting finger does not switch back", typing.keys.firstIndex { $0.key == .language } == languageAt && typing.keys.firstIndex { $0.key == .erase } == eraseAt)
check("after a space the letters come back", typing.press(.space) == " " && typing.page == .latin)

check("the last word: with the spaces after it", ["привет мир".lastWord, "привет ".lastWord, "мир".lastWord, "".lastWord, "  ".lastWord, "да 👋🏽".lastWord] == [3, 7, 3, 0, 2, 1])

// MARK: The big camera

func livePacket(_ more: Int, lies: Bool = false) -> Data {
    var data = Data(repeating: 7, count: 32 + more)
    data[30] = UInt8((lies ? more + 9 : more) / 256); data[31] = UInt8((lies ? more + 9 : more) % 256)
    return data + Data([0xFF, 0xD8]) + Data(repeating: 1, count: 300) + Data([0xFF, 0xD9]) + Data([0, 0, 0])
}
check("a live picture is found", Lumix.jpeg(livePacket(148))?.count == 304)
check("also when the head tells a wrong length", Lumix.jpeg(livePacket(300, lies: true))?.count == 304)
check("not in nonsense", Lumix.jpeg(Data(repeating: 3, count: 900)) == nil && Lumix.jpeg(Data([0xFF, 0xD8])) == nil)
check("half a picture is none", Lumix.jpeg(livePacket(148).prefix(400)) == nil)
check("answers of the camera", Lumix.result("<camrply><result>ok</result></camrply>") == "ok" && Lumix.result("ok_under_research_no_msg,G85,remote") == "ok_under_research_no_msg" && Lumix.result("err_busy") == "err_busy")
check("its battery", Lumix.tag("batt", "<state><batt>2/3</batt></state>") == "2/3" && Lumix.tag("rec", "<state></state>") == nil)
check("the end of a reply", LumixLink.complete(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8)) && !LumixLink.complete(Data("HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nok".utf8)))
if let test = ProcessInfo.processInfo.environment["LUMIX"]?.split(separator: ":"), test.count == 2 { // the pretended camera of build.sh
    let link = LumixLink(host: String(test[0]), port: UInt16(test[1]) ?? 80, identity: "TEST")
    func waits(_ seconds: Double, _ what: () -> Bool) -> Bool {
        let from = Date()
        while Date().timeIntervalSince(from) < seconds { if what() { return true }; usleep(20_000) }
        return false
    }
    link.begin()
    check("the camera asks first", waits(3) { link.state.phase == .confirm })
    check("then it is connected", waits(6) { link.state.phase == .live })
    check("pictures come", waits(6) { (link.picture?.number ?? 0) > 20 })
    check("its state is read", waits(5) { link.state.battery == "2/3" && link.state.minutes == "71" } && !link.state.silent)
    link.order(.film)
    check("it films", waits(3) { link.state.filming })
    link.order(.photo)
    check("a refusal is told", waits(3) { !link.state.note.isEmpty })
    link.order(.stop)
    check("it stops filming", waits(3) { !link.state.filming && link.state.note.isEmpty })
    print("the pretended camera: \(link.rate) pictures a second")
    link.end()
    check("switched off", link.state.phase == .off && link.picture == nil)
    link.begin()
    check("and on again", waits(8) { (link.picture?.number ?? 0) > 5 })
    link.end()
    usleep(300_000)
}

// MARK: A pretended flat: learnt in the light, walked through in the dark with only the LiDAR and the turn of the head.
do {
    let boxes: [(Vec3, Vec3)] = [
        (Vec3(-2.4, 0, -3.6), Vec3(-0.6, 0.75, -2.8)), (Vec3(1.6, 0, -1.2), Vec3(2.5, 0.45, 1.2)), (Vec3(-2.5, 0, 0.6), Vec3(-2.0, 1.9, 1.6)),
        (Vec3(0.4, 0, -4), Vec3(1.4, 2.0, -3.6)), (Vec3(4.2, 0, -3.4), Vec3(5.6, 0.8, -2.6)), (Vec3(5.9, 0, -0.4), Vec3(6.5, 1.1, 0.9))]
    let rooms: [(Vec3, Vec3)] = [(Vec3(-2.5, 0, -4), Vec3(2.5, 2.5, 2)), (Vec3(2.6, 0, -4), Vec3(6.5, 2.5, 2)), (Vec3(2.4, 0, -2.4), Vec3(2.7, 2.05, -1.5))]
    var guest: [(Vec3, Vec3)] = []
    let eye = Lens(fieldOfView: 67, aspect: 4.0 / 3), wide = 256, high = 192
    var seed: UInt64 = 11
    func chance() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) }
    func cross(_ o: Vec3, _ d: Vec3, _ b: (Vec3, Vec3)) -> (Float, Float) {
        let p = (b.0 - o) / d, q = (b.1 - o) / d
        return (simd_min(p, q).max(), simd_max(p, q).min())
    }
    func trace(_ o: Vec3, _ d: Vec3) -> Float {
        var t: Float = 0, moved = true, times = 0
        while moved, times < 6 {
            moved = false
            times += 1
            let p = o + d * (t + 1e-4)
            for r in rooms where all(p .> r.0) && all(p .< r.1) { let e = cross(o, d, r).1; if e > t + 1e-3 { t = e; moved = true } }
        }
        for b in boxes + guest { let (a, z) = cross(o, d, b); if a > 0, a < z, a < t { t = a } }
        return t
    }
    func lidar(_ pose: Pose) -> DepthMap {
        var metres = [Float](repeating: 0, count: wide * high)
        for y in 0..<high {
            for x in 0..<wide {
                let ray = eye.ray(Vec2((Float(x) + 0.5) / Float(wide), (Float(y) + 0.5) / Float(high)))
                let t = trace(pose.place, pose.turn.act(ray))
                metres[y * wide + x] = t > 0.2 && t < 5 ? t * (1 + 0.008 * (chance() - 0.5)) + 0.006 * (chance() - 0.5) : 0
            }
        }
        return DepthMap(width: wide, height: high, metres: metres)
    }
    func look(_ yaw: Float, _ pitch: Float) -> simd_quatf { simd_quatf(angle: yaw, axis: Vec3(0, 1, 0)) * simd_quatf(angle: pitch, axis: Vec3(1, 0, 0)) }

    let scan = Scan(most: 300_000)
    var album = RoomAlbum(), time = 0.0, took = 0.0, looks = 0
    for (x, z) in [(0, 0), (-1.2, -1.5), (1, -2.2), (2.55, -1.95), (4, -1.5), (5, 0.6), (3.6, 1)] as [(Float, Float)] {
        for turn in 0..<12 {
            let pose = Pose(turn: look(Float(turn) * .pi / 6, turn % 2 == 0 ? -0.45 : 0), place: Vec3(x, 1.6, z)), map = lidar(pose), from = Date()
            time += 1
            scan.learn(map, eye, pose)
            took -= from.timeIntervalSinceNow
            looks += 1
            if album.known(map, eye, pose) < 0.85, let index = album.room(for: pose, time) {
                album.put(RoomAlbum.Shot(pose: pose, lens: eye, far: RoomAlbum.coarse(map), usedAt: time, takenAt: time), at: index)
            }
        }
    }
    print("the flat: \(scan.count) pieces, \(scan.squareMetres) m², \(album.shots.count) pictures, \(took / Double(looks) * 1000) ms a look")
    check("the flat is learnt", scan.count > 60_000 && scan.squareMetres > 60 && scan.squareMetres < 260)
    check("pictures of all of it", album.shots.count > 15 && album.shots.count < 84)
    let corner = Pose(turn: look(0.4, -0.2), place: Vec3(-0.5, 1.6, -0.4)), seen = lidar(corner), chosen = album.choose(seen, eye, corner, time)
    check("nearly everything is in a picture", album.known(seen, eye, corner) > 0.75 && !chosen.isEmpty && chosen.count <= RoomAlbum.views)
    let since = Date(), around = scan.view(from: corner)
    print("the remembered view: \(-since.timeIntervalSinceNow * 1000) ms, \(around.metres.filter { $0 > 0 }.count * 100 / around.metres.count)% filled")
    var same = 0, total = 0
    for x in stride(from: Float(-0.55), through: 0.55, by: 0.05) {
        for y in stride(from: Float(-0.4), through: 0.4, by: 0.05) {
            let ray = Vec3(x, y, -1)
            guard let a = eye.project(ray).flatMap({ seen.nearest($0, radius: 0) }), let b = Scan.wideLens.project(ray).flatMap({ around.nearest($0, radius: 1) }) else { continue }
            total += 1
            if abs(a - b) < 0.15 + 0.05 * a { same += 1 }
        }
    }
    check("it is the same room: \(same) of \(total)", total > 200 && same * 100 > total * 85)

    // The way into a picture, as the shader goes it: the same place of the room by both ways.
    if let first = chosen.first {
        func go(_ way: [SIMD4<Float>], _ p: Vec3) -> Vec3 {
            let sum: SIMD4<Float> = way[0] * p.x + way[1] * p.y + way[2] * p.z + way[3]
            return Vec3(sum.x, sum.y, sum.z)
        }
        let way = album.shots[first].way(first), p = eye.ray(Vec2(0.45, 0.6)) * 2, place = go(RoomAlbum.columns(corner), p)
        check("the way into a picture", near(place, corner.act(p)) && near(album.shots[first].pose.act(go(way, place)), place, 1e-3) && Int(way[5].x) == first && way.count == 6)
    }

    // From above.
    if let plan = Plan(scan.all) {
        let spot = plan.place(corner.place)
        print("the plan: \(plan.metres) square metres, \(plan.wide) x \(plan.high), \(plan.size)")
        check("the plan of the flat", plan.metres > 3 && plan.wide > 10 && plan.high > 10 && plan.picture.count == plan.wide * plan.high * 4)
        check("you are in it: \(spot)", spot.x > 0 && spot.x < 1 && spot.y > 0 && spot.y < 1)
        let figure = Speck.figure(corner.place, Vec3(0, 0, -1), floor: plan.floor)
        check("the figure is small enough: \(figure.count)", !figure.isEmpty && figure.count * MemoryLayout<Speck>.stride <= 4096)
    } else { check("the plan of the flat", false) }
    check("no plan of nothing", Plan([]) == nil)

    // Kept on the disk and given other numbers.
    let copy = Scan(most: 300_000)
    copy.restore(scan.data)
    check("kept", copy.count > scan.count * 6 / 10 && copy.share(seen, eye, at: corner) > 0.8)
    let shift = recount(from: Pose(), to: Pose(turn: look(0.7, 0), place: Vec3(1, 0.2, -2)))
    copy.move(shift)
    let turned = Pose(turn: (simd_quatf(shift) * corner.turn).normalized, place: { let q: SIMD4<Float> = shift * SIMD4<Float>(corner.place, 1); return Vec3(q.x, q.y, q.z) }())
    check("moved: \(copy.share(seen, eye, at: turned))", copy.share(seen, eye, at: turned) > 0.7 && copy.share(seen, eye, at: corner) < 0.6)

    // In the dark: somebody stands there now, 15 looks a second, 0.8 m a second, and the sensor drifts.
    guest = [(Vec3(-0.3, 0, -2.4), Vec3(0.2, 1.75, -2.1))]
    let path: [Vec2] = [Vec2(0, 0.8), Vec2(0.3, -1.2), Vec2(1.4, -1.95), Vec2(2.55, -1.95), Vec2(3.6, -1.9), Vec2(4.6, -0.6), Vec2(5.0, 0.9), Vec2(3.6, 0.6)]
    var at = path[0], leg = 1, yaw: Float = 0, t = 1000.0, sum: Float = 0, worst: Float = 0, known = 0, wrong = 0, steps = 0
    func step() -> (real: Pose, sensor: simd_quatf) {
        let dt: Float = 1.0 / 15, way = path[leg] - at, far = length(way)
        if far < 0.06 { leg += 1 } else { at += way / far * min(far, 0.8 * dt) }
        t += Double(dt)
        var turn = atan2(-way.x, -way.y) + 0.6 * sin(Float(t - 1000) * 1.3) - yaw
        turn = atan2(sin(turn), cos(turn))
        yaw += max(-1.6 * dt, min(1.6 * dt, turn))
        let real = Pose(turn: look(yaw, -0.25 + 0.15 * sin(Float(t - 1000) * 0.9)), place: Vec3(at.x, 1.6 + 0.02 * sin(Float(t - 1000) * 11), at.y))
        return (real, look(0.035 * Float(t - 1000) / 60 + 0.5, 0) * real.turn)
    }
    for _ in 0..<5 { let now = step(); scan.hold(now.real, sensor: now.sensor, time: t) }
    var slow = 0.0
    while leg < path.count {
        let now = step(), map = lidar(now.real), from = Date()
        steps += 1
        if let found = scan.follow(map, eye, sensor: now.sensor, time: t) {
            known += 1
            let off = length(found.place - now.real.place)
            sum += off
            worst = max(worst, off)
            if off > 0.12 { wrong += 1 }
        }
        slow -= from.timeIntervalSinceNow
    }
    print("in the dark: \(steps) looks, \(known) times sure, \(sum / Float(max(1, known)) * 100) cm off, \(worst * 100) cm at worst, \(slow / Double(max(1, steps)) * 1000) ms a look")
    check("it knows where you are in the dark", known > steps * 7 / 10 && sum / Float(max(1, known)) < 0.05)
    check("and hardly ever shows it in a wrong place: \(wrong)", wrong * 12 < steps)
}

// MARK: Shader
if let device = MTLCreateSystemDefaultDevice() {
    do {
        let library = try device.makeLibrary(source: Shader.source, options: nil)
        check("shader functions", Set(library.functionNames) == ["screenCorner", "picture", "pane", "cursor", "shots", "haze", "dots", "threadCorner", "threadLight", "speckCorner", "speckLight", "laid"])
    } catch { check("shader: \(error)", false) }
} else {
    print("no graphics here: the shader was not checked")
}

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
