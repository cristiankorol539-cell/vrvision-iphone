import AudioToolbox
import QuartzCore
import UIKit
import simd

struct Settings: Equatable {
    var choice = LidarChoice.auto
    var twoEyes = true
    var eyes: Float = 63 // millimetres between the eyes
}

/// Everything that is around you: the camera picture, the depth, the finger and the window.
final class World {
    struct Pointer { var direction: Vec3; var progress: Float }

    let settings: Settings
    let motion = Motion()
    private let cameras = Cameras()
    private let finder = HandFinder()
    private let handQueue = DispatchQueue(label: "hands", qos: .userInitiated)
    private let wallQueue = DispatchQueue(label: "wall", qos: .utility)

    // Written by the camera threads.
    private let lock = NSLock()
    private var latestFrame: CameraFrame?
    private var latestDepth: DepthFrame?
    private var handBusy = false
    private var wallAt = 0.0
    private var lidarRuns = false

    // Only the main thread.
    private(set) var panel = PanelState()
    private(set) var quad = Quad.facing(Vec3(0, 0, -1), distance: World.usualDistance, width: 0.8 * World.usualDistance, aspect: Panel.aspect)
    private(set) var pointer: Pointer?
    private var press = Press()
    private var steady = SteadyDirection()
    private var fingerAt = -Double.infinity
    private var fingerDistance: Float?
    private var wall: (point: Vec3, normal: Vec3, t: Double)?
    private var placed = false
    private var textAt = 0.0
    private var pressedUntil = 0.0
    private var plan: Cameras.Plan?
    private var planNotes = "камеры включаются"

    private var started = CACurrentMediaTime()
    private var drawn = 0
    private var looks = 0
    private var fingers = 0
    private var measured = 0
    private var closest = Float.infinity
    private var furthest: Float = 0
    private var pushes = 0
    private var holds = 0
    private var handTime = 0.0

    static let usualDistance: Float = 1

    init(settings: Settings) { self.settings = settings }

    var frame: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestFrame }
    var depth: DepthFrame? { lock.lock(); defer { lock.unlock() }; return latestDepth }

    func start() {
        started = CACurrentMediaTime()
        motion.start()
        cameras.onFrame = { [weak self] in self?.take($0) }
        cameras.onDepth = { [weak self] in self?.take($0) }
        cameras.onPlan = { [weak self] plan, notes in
            guard let self else { return }
            self.plan = plan
            self.planNotes = notes
            self.panel.hasLidar = plan?.hasLidar == true
            self.lock.lock()
            self.lidarRuns = self.panel.hasLidar
            if !self.lidarRuns { self.latestDepth = nil }
            self.lock.unlock()
        }
        cameras.start(settings.choice)
    }

    func stop() {
        cameras.stop()
        motion.stop()
    }

    // MARK: Camera threads

    private func take(_ frame: CameraFrame) {
        lock.lock()
        latestFrame = frame
        let free = !handBusy
        if free { handBusy = true }
        let eased = lidarRuns
        lock.unlock()
        if free { handQueue.async { self.look(at: frame, eased: eased) } }
    }

    private func take(_ depth: DepthFrame) {
        lock.lock()
        latestDepth = depth
        let due = depth.time - wallAt > 0.3
        if due { wallAt = depth.time }
        lock.unlock()
        guard due else { return }
        wallQueue.async {
            guard let found = Wall.find(in: depth.map, lens: depth.lens, toDepth: depth.toDepth), found.share > 0.35 else { return }
            let head = self.motion.head(at: depth.time)
            let point = head.act(found.point), normal = head.act(found.normal)
            DispatchQueue.main.async { self.wall = (point, normal, depth.time) }
        }
    }

    private func look(at frame: CameraFrame, eased: Bool) {
        let from = CACurrentMediaTime()
        let found = finder.look(at: frame.pixels, eased: eased)
        let head = motion.head(at: frame.time)
        var distance: Float?
        if let found, found.pointing, let depth, abs(depth.time - frame.time) < 0.15 {
            // The head may have turned between the picture and the depth.
            let turned = simd_float3x3(motion.head(at: depth.time).inverse * head)
            let toDepth = Rigid(rotation: depth.toDepth.rotation * turned, shift: depth.toDepth.shift)
            distance = [found.tip, found.inner].compactMap {
                Finger.distance(along: frame.lens.ray($0), in: depth.map, lens: depth.lens, toDepth: toDepth)
            }.min()
        }
        let tip = found.flatMap { $0.pointing ? head.act(normalize(frame.lens.ray($0.tip))) : nil }
        let took = CACurrentMediaTime() - from, measured = distance
        lock.lock()
        handBusy = false
        lock.unlock()
        DispatchQueue.main.async { self.handle(frame.time, tip: tip, distance: measured, took: took) }
    }

    // MARK: Main thread

    private func handle(_ t: Double, tip: Vec3?, distance: Float?, took: Double) {
        looks += 1
        handTime += (took - handTime) * (looks == 1 ? 1 : 0.05)
        guard let tip else {
            if t - fingerAt > 0.3 {
                pointer = nil
                panel.over = nil
                fingerDistance = nil
                _ = press.update(t: t, target: nil, tip: Vec3(0, 0, -1), distance: nil)
            }
            return
        }
        fingers += 1
        fingerAt = t
        fingerDistance = distance
        if let distance {
            measured += 1
            closest = min(closest, distance)
            furthest = max(furthest, distance)
        }
        let direction = steady.add(tip, t)
        let button = quad.hit(direction).flatMap(Panel.button).flatMap { Panel.usable($0, panel) ? $0 : nil }
        let result = press.update(t: t, target: button?.rawValue, tip: direction, distance: distance)
        pointer = Pointer(direction: direction, progress: result.progress)
        panel.over = button?.rawValue
        if result.pressed, let button {
            if result.way == .push { pushes += 1 } else { holds += 1 }
            run(button, t)
        }
    }

    private func run(_ button: Panel.Button, _ t: Double) {
        AudioServicesPlaySystemSound(1104)
        panel.pressed = button.rawValue
        pressedUntil = CACurrentMediaTime() + 0.25
        switch button {
        case .press: panel.presses += 1
        case .front: putInFront()
        case .colours: panel.colours.toggle()
        case .wall:
            guard let wall, t - wall.t < 2 else { return }
            let away = length(wall.point)
            let ahead = motion.head(at: t).act(Vec3(0, 0, -1))
            quad = .flat(at: wall.point + wall.normal * 0.02, normal: wall.normal, width: 0.8 * away, aspect: Panel.aspect, fallbackUp: ahead)
        }
    }

    private func putInFront() {
        let look = motion.head(at: CACurrentMediaTime()).act(Vec3(0, 0, -1))
        quad = .facing(look, distance: Self.usualDistance, width: 0.8 * Self.usualDistance, aspect: Panel.aspect)
    }

    /// Called for every picture on the screen.
    func tick(_ now: Double) {
        drawn += 1
        if !placed, motion.works, now - started > 0.7 { placed = true; putInFront() }
        if panel.pressed != nil, now > pressedUntil { panel.pressed = nil }
        guard now - textAt > 0.2 else { return }
        textAt = now
        if let d = fingerDistance { panel.finger = String(format: "Палец: %.0f см", d * 100) }
        else { panel.finger = pointer == nil ? "Палец: не вижу" : panel.hasLidar ? "Палец вижу, глубину нет" : "Палец вижу" }
        if let wall, now - wall.t < 1.5 {
            panel.wall = String(format: "Стена: %.2f м", length(wall.point)).replacingOccurrences(of: ".", with: ",")
        } else {
            panel.wall = panel.hasLidar ? "Стена: не вижу" : ""
        }
        let camera = plan?.rawValue ?? "нет камеры"
        panel.details = "\(camera) · \(planNotes)\nрука \(Int(handTime * 1000)) мс · тычком \(pushes) · кружком \(holds)"
    }

    /// For the start screen: what to send back after the test.
    var report: String {
        let seconds = max(1, CACurrentMediaTime() - started)
        func percent(_ part: Int, _ all: Int) -> String { all == 0 ? "–" : "\(100 * part / all)%" }
        var lines = [
            "\(Phone.name), iOS \(UIDevice.current.systemVersion)",
            "Камеры: \(plan?.rawValue ?? "не работают") (\(planNotes))",
            "0,5× + лидар вместе: \(Phone.together([Phone.wide, Phone.lidar]) ? "да" : "нет")",
            "0,5× + лидар + зум вместе: \(Phone.together([Phone.wide, Phone.lidar, Phone.tele]) ? "да" : "нет")",
            "Палец виден: \(percent(fingers, looks)), глубина есть: \(percent(measured, fingers))",
        ]
        if closest.isFinite { lines.append(String(format: "Расстояние: от %.0f до %.0f см", closest * 100, furthest * 100)) }
        lines.append("Нажатий тычком: \(pushes), кружком: \(holds)")
        lines.append("Датчик движения: \(motion.works ? "работает" : "молчит")")
        lines.append("Экран: \(Int(Double(drawn) / seconds)) к/с, рука: \(Int(handTime * 1000)) мс, проба: \(Int(seconds)) с")
        return lines.joined(separator: "\n")
    }
}
