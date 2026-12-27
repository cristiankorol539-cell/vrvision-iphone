import AVFoundation
import QuartzCore
import UIKit
import simd

struct Settings: Equatable {
    var choice = LidarChoice.auto
    var twoEyes = true
    var inRoom = true    // windows hang in the room (ARKit, 1x camera), or the wide 0.5x picture
    var eyes: Float = 63 // millimetres between the eyes
}

/// Everything that is around you: the camera picture, the depth, the finger and the windows.
final class World {
    struct Pointer { var direction: Vec3; var progress: Float; var points: Bool }

    struct Pane {
        let kind: Kind
        var quad: Quad
        var bornAt: Double
        var look: Look
        var anchor: UUID? = nil // a place in the room that ARKit keeps
        var local: Quad? = nil  // the window as seen from there
        var locked = false      // hangs on a wall
    }

    struct Timer {
        var left = 300.0
        var endAt: Double?
        var ringing = false
    }

    static let speeds: [(name: String, seconds: Double)] = [("Быстро", 0.5), ("Обычно", 0.7), ("Спокойно", 1.0)]
    static let zooms: [Float] = [2, 3, 5, 8]
    private static let big: Set<Kind> = [.youtube, .settings, .binoculars] // the menu moves down for them

    let settings: Settings
    let motion = Motion()
    let inRoom: Bool
    private let room = Room()
    private var latestPose: (time: Double, pose: Pose)?
    private var here = Vec3(repeating: 0) // the head, when the finger was seen
    private var held: (kind: Kind, grab: Grab, hands: Int, seen: Double, docked: Bool)?
    private var openAt = -Double.infinity
    private var closedTimes = 0
    private var empty = (at: Vec3(0, 0, -1), since: 0.0)
    private var savedAt = 0.0
    private let cameras = Cameras()
    private let finder = HandFinder()
    private let handQueue = DispatchQueue(label: "hands", qos: .userInitiated)
    private let wallQueue = DispatchQueue(label: "wall", qos: .utility)

    // Written by the camera threads.
    private let lock = NSLock()
    private var latestFrame: CameraFrame?
    private var latestCloser: CameraFrame?
    private var latestDepth: DepthFrame?
    private var handBusy = false
    private var wallAt = 0.0
    private var lidarRuns = false
    private var holding = false

    // Only the main thread.
    private(set) var panes: [Pane] = [] // the last one is in front
    private(set) var pointer: Pointer?
    private(set) var colours = false
    private var press = Press()
    private var steady = SteadyDirection()
    private var over: (kind: Kind, element: Int)?
    private var fill = 0
    private var pressed: (kind: Kind, element: Int, until: Double)?
    private var fingerAt = -Double.infinity
    private var fingerDistance: Float?
    private var wall: (point: Vec3, normal: Vec3, t: Double)?
    private var moving: (kind: Kind, offset: simd_quatf, since: Double, stillAt: Vec3, stillFrom: Double, moved: Bool)?
    private var timer = Timer()
    private var zoomStep = 0
    private var speed = min(2, max(0, UserDefaults.standard.object(forKey: "speed") as? Int ?? 1))
    private var plan: Cameras.Plan?
    private var planNotes = "камеры включаются"
    private var placed = false

    private var started = CACurrentMediaTime()
    private var drawn = 0, looks = 0, fingers = 0, measured = 0, pushes = 0, holds = 0
    private var closest = Float.infinity
    private var furthest: Float = 0
    private var handTime = 0.0

    init(settings: Settings) {
        self.settings = settings
        inRoom = settings.inRoom && Room.works
        press.holdTime = Self.speeds[speed].seconds
    }

    var frame: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestFrame }
    var closer: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestCloser }
    var depth: DepthFrame? { lock.lock(); defer { lock.unlock() }; return latestDepth }
    var hasLidar: Bool { inRoom ? Room.hasDepth && settings.choice != .off : plan?.hasLidar == true }
    /// How many times closer the binoculars show, 0 = closed.
    var zoom: Float { panes.contains { $0.kind == .binoculars } ? Self.zooms[zoomStep] : 0 }

    func start() {
        started = CACurrentMediaTime()
        // Also with the ring switch on silent: a press must be heard.
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        motion.start()
        if inRoom {
            room.onFrame = { [weak self] frame, pose in
                guard let self else { return }
                self.lock.lock()
                self.latestPose = (frame.time, pose)
                self.lock.unlock()
                self.take(frame)
            }
            room.onDepth = { [weak self] in self?.take($0) }
            room.onBack = { [weak self] kept in DispatchQueue.main.async { self?.bringBack(kept) } }
            room.start(depth: settings.choice != .off)
            return
        }
        cameras.onFrame = { [weak self] in self?.take($0) }
        cameras.onDepth = { [weak self] in self?.take($0) }
        cameras.onCloser = { [weak self] frame in
            guard let self else { return }
            self.lock.lock()
            self.latestCloser = frame
            self.lock.unlock()
        }
        cameras.onPlan = { [weak self] plan, notes in
            guard let self else { return }
            self.plan = plan
            self.planNotes = notes
            self.lock.lock()
            self.lidarRuns = self.hasLidar
            if !self.lidarRuns { self.latestDepth = nil; self.latestCloser = nil }
            self.lock.unlock()
        }
        cameras.start(settings.choice)
        #if targetEnvironment(simulator)
        rehearse()
        #endif
    }

    func stop() {
        Sounds.alarm(false)
        if inRoom { room.save(kept) { [room] in room.stop() } }
        cameras.stop()
        motion.stop()
    }

    /// The room keeps the place, the motion sensor adds the last few milliseconds.
    func pose(at t: Double) -> Pose {
        lock.lock()
        let last = latestPose
        lock.unlock()
        guard let last else { return Pose(turn: motion.head(at: t)) }
        return Pose(turn: last.pose.turn * (motion.head(at: last.time).inverse * motion.head(at: t)), place: last.pose.place)
    }

    // MARK: Camera threads

    private func take(_ frame: CameraFrame) {
        lock.lock()
        latestFrame = frame
        let free = !handBusy
        if free { handBusy = true }
        lock.unlock()
        if free { handQueue.async { self.look(at: frame) } }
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
            let head = self.pose(at: depth.time)
            let point = head.act(found.point), normal = head.turn.act(found.normal)
            DispatchQueue.main.async { self.wall = (point, normal, depth.time) }
        }
    }

    private func look(at frame: CameraFrame) {
        let from = CACurrentMediaTime()
        // Nothing is pressed without staying on a button, so a finger may be recognised generously.
        lock.lock()
        let busy = holding
        lock.unlock()
        let found = finder.look(at: frame.pixels, eased: true, holding: busy)
        let head = pose(at: frame.time)
        let near = depth.flatMap { abs($0.time - frame.time) < 0.15 ? $0 : nil }
        // The head may have turned between the picture and the depth.
        let turned = near.map { simd_float3x3(pose(at: $0.time).turn.inverse * head.turn) }
        func measure(_ ray: Vec3) -> Float? {
            guard let near, let turned else { return nil }
            let toDepth = Rigid(rotation: near.toDepth.rotation * turned, shift: near.toDepth.shift)
            return near.exact ? Finger.distance(along: ray, in: near.map, lens: near.lens, toDepth: toDepth)
                : Finger.roughly(along: ray, in: near.map, lens: near.lens, turn: toDepth.rotation)
        }
        let points = found?.pointing ?? false
        let distance = points ? [found!.tip, found!.inner].compactMap { measure(frame.lens.ray($0)) }.min() : nil
        let tip = found.map { head.turn.act(normalize(frame.lens.ray($0.tip))) }
        let grips = (found?.hands ?? []).filter(\.closed).map { hand -> Grip in
            let ray = frame.lens.ray(hand.place)
            return Grip(direction: head.turn.act(normalize(ray)), distance: measure(ray))
        }
        let open = (found?.hands ?? []).contains { !$0.closed }
        let took = CACurrentMediaTime() - from
        lock.lock()
        handBusy = false
        lock.unlock()
        DispatchQueue.main.async { self.handle(frame.time, tip: tip, points: points, distance: distance, grips: grips, open: open, place: head.place, took: took) }
    }
    // MARK: The finger, on the main thread

    func handle(_ t: Double, tip: Vec3?, points: Bool, distance: Float?, grips: [Grip] = [], open: Bool = false,
                place: Vec3 = Vec3(repeating: 0), took: Double) {
        here = place
        looks += 1
        handTime += (took - handTime) * (looks == 1 ? 1 : 0.05)
        if hold(grips, open, t) { over = nil; fill = 0; fingerAt = t; return }
        guard let tip, points else {
            if let tip { pointer = Pointer(direction: tip, progress: 0, points: false) }
            if t - fingerAt > 0.3 {
                if tip == nil { pointer = nil }
                over = nil
                fill = 0
                fingerDistance = nil
                _ = press.update(t: t, target: nil, tip: Vec3(0, 0, -1), distance: nil)
            }
            if t - fingerAt > 0.8, let m = moving { // let go where it is
                moving = nil
                if let index = panes.firstIndex(where: { $0.kind == m.kind }) { settle(index) }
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
        if moving != nil { drag(direction, t); return }

        var target: (kind: Kind, element: Int)?
        var window = false
        for index in nearFirst {
            let pane = panes[index]
            guard let place = pane.quad.moved(by: -here).hit(direction) else { continue }
            window = true
            let kept = over.flatMap { $0.kind == pane.kind ? $0.element : nil }
            if let element = Panel.element(at: place, in: pane.look, kept: kept) { target = (pane.kind, element) }
            break // the window behind it is covered
        }
        let action = target.flatMap { target in panes.first { $0.kind == target.kind }?.look.elements[target.element].action }
        let number = target.map { $0.kind.rawValue * 1000 + $0.element }
        let result = press.update(t: t, target: number, tip: direction, distance: distance, repeats: action?.repeats ?? false)
        if let target, over == nil || over! != target { Sounds.touch(); over = target } else if target == nil { over = nil }
        fill = Int(result.progress * 20)
        pointer = Pointer(direction: direction, progress: max(result.progress, window ? 0 : callMenu(direction, t)), points: true)
        if window { empty = (direction, t) }
        if result.pressed, let action, let target {
            if result.way == .push { pushes += 1 } else { holds += 1 }
            Sounds.press()
            pressed = (target.kind, target.element, CACurrentMediaTime() + 0.18)
            run(action, on: target.kind, direction, t)
        }
    }

    private var nearFirst: [Int] {
        panes.indices.sorted { length(panes[$0].quad.centre - here) < length(panes[$1].quad.centre - here) }
    }

    /// Pointing at nothing for a moment brings the menu, wherever you are. Returns how far the ring is.
    private func callMenu(_ direction: Vec3, _ t: Double) -> Float {
        if length(direction - empty.at) > 0.08 { empty = (direction, t) }
        let part = (t - empty.since - 0.5) / 1.0
        guard part >= 1 else { return Float(max(0, part)) }
        empty.since = t + 3
        Sounds.press()
        if let index = panes.firstIndex(where: { $0.kind == .menu }) {
            put(index, home(.menu))
            panes[index].bornAt = CACurrentMediaTime()
        } else { open(.menu) }
        return 0
    }

    /// A closed hand takes the window, like a tablet; at a wall it sticks to it. True while a hand holds one.
    private func hold(_ grips: [Grip], _ open: Bool, _ t: Double) -> Bool {
        if open { openAt = t }
        closedTimes = grips.isEmpty ? 0 : closedTimes + 1
        if var h = held, let index = panes.firstIndex(where: { $0.kind == h.kind }) {
            if grips.isEmpty {
                if t - h.seen > (open ? 0.12 : 0.5) { letGo(index, h.docked) }
                return true
            }
            h.seen = t
            if grips.count != h.hands {
                h.grab = Grab(grips, window: panes[index].quad.moved(by: -here))
                h.hands = grips.count
            }
            let next = h.grab.update(grips, t)
            var quad = Quad.facing(next.direction, distance: next.distance, width: next.width, aspect: h.kind.aspect)
            var docked = false
            if let wall, t - wall.t < 2, abs(wall.normal.y) < 0.35,
               let away = Plane(point: wall.point, normal: wall.normal).away(from: here, along: next.direction), next.distance > away - 0.45 {
                quad = .flat(at: next.direction * away + wall.normal * 0.02, normal: wall.normal,
                             width: next.width * away / next.distance, aspect: h.kind.aspect, fallbackUp: Vec3(0, 0, -1))
                docked = true
            }
            panes[index].quad = quad.moved(by: here)
            panes[index].locked = docked
            if docked != h.docked { if docked { Sounds.press() } else { Sounds.touch() } }
            h.docked = docked
            held = h
            pointer = Pointer(direction: grips[0].direction, progress: 0, points: true)
            return true
        }
        held = nil
        guard closedTimes >= 2, t - openAt < 1.5, let grip = grips.first,
              let index = nearFirst.first(where: { panes[$0].quad.moved(by: -here).scaled(1.15).hit(grip.direction) != nil }) else { return false }
        loosen(index)
        moving = nil
        held = (panes[index].kind, Grab(grips, window: panes[index].quad.moved(by: -here)), grips.count, t, false)
        lock.lock()
        holding = true
        lock.unlock()
        Sounds.touch()
        return true
    }

    private func letGo(_ index: Int, _ docked: Bool) {
        held = nil
        lock.lock()
        holding = false
        lock.unlock()
        panes[index].locked = docked
        settle(index)
        Sounds.press()
    }

    // MARK: Places in the room

    private func put(_ index: Int, _ quad: Quad, locked: Bool = false) {
        loosen(index)
        panes[index].quad = quad
        panes[index].locked = locked
        settle(index)
    }

    /// From now on ARKit keeps this window where it is.
    private func settle(_ index: Int) {
        guard inRoom, panes[index].anchor == nil else { return }
        let centre = panes[index].quad.centre
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(centre, 1)
        panes[index].anchor = room.pin(m)
        panes[index].local = panes[index].quad.moved(by: -centre)
    }

    private func loosen(_ index: Int) {
        if let id = panes[index].anchor { room.unpin(id) }
        panes[index].anchor = nil
        panes[index].local = nil
    }

    private var kept: [Kept] {
        panes.compactMap { pane in
            guard pane.kind != .menu, pane.kind != .binoculars, let id = pane.anchor, let q = pane.local else { return nil }
            return Kept(kind: pane.kind.rawValue, anchor: id, numbers: [q.corner, q.right, q.down].flatMap { [$0.x, $0.y, $0.z] })
        }
    }

    /// The room is found again: the windows are where they were, and the menu comes to you.
    private func bringBack(_ list: [Kept]) {
        for one in list {
            guard let kind = Kind(rawValue: one.kind), let quad = one.quad else { continue }
            if let index = panes.firstIndex(where: { $0.kind == kind }) { panes.remove(at: index) }
            guard let m = room.transform(one.anchor) else { continue }
            panes.append(Pane(kind: kind, quad: quad.act(m), bornAt: CACurrentMediaTime(), look: look(kind), anchor: one.anchor, local: quad))
            if kind == .youtube { Web.shared.wake() }
        }
        if let index = panes.firstIndex(where: { $0.kind == .menu }) { put(index, home(.menu, up: list.isEmpty ? nil : -30)) }
        Sounds.press()
    }

    /// A wall between you and the window: then it cannot be seen.
    func hidden(_ quad: Quad, _ head: Pose) -> Bool {
        guard inRoom, let depth else { return false }
        let p = head.turn.inverse.act(quad.centre - head.place)
        guard -p.z > 1.8, let place = depth.lens.project(p), let metres = depth.map.nearest(place, radius: 2) else { return false }
        return -p.z - metres > 0.6
    }

    private func drag(_ direction: Vec3, _ t: Double) {
        guard var m = moving, let index = panes.firstIndex(where: { $0.kind == m.kind }) else { moving = nil; return }
        let old = panes[index].quad.moved(by: -here)
        let aim = m.offset.act(direction)
        panes[index].quad = Quad.facing(aim, distance: length(old.centre), width: length(old.right), aspect: m.kind.aspect).moved(by: here)
        if length(direction - m.stillAt) > 0.045 {
            m.moved = m.moved || length(direction - m.stillAt) > 0.045
            m.stillAt = direction
            m.stillFrom = t
        }
        // Still for a moment: it stays there.
        let wait = m.moved ? 0.9 : 3.0
        let part = min(1, (t - m.stillFrom) / wait)
        pointer = Pointer(direction: direction, progress: m.moved ? Float(part) : 0, points: true)
        moving = m
        if part >= 1 { moving = nil; settle(index); Sounds.press() }
    }

    private func run(_ action: Action, on kind: Kind, _ direction: Vec3, _ t: Double) {
        let index = panes.firstIndex { $0.kind == kind }
        switch action {
        case .open(let wanted): toggle(wanted)
        case .close: close(kind)
        case .gather: gather()
        case .move:
            guard let index else { return }
            loosen(index)
            panes[index].locked = false
            let centre = normalize(panes[index].quad.centre - here)
            moving = (kind, simd_quatf(from: direction, to: centre), t, direction, t, false)
        case .wall:
            guard let index, let wall, t - wall.t < 3 else { Sounds.refuse(); return }
            let old = panes[index].quad.moved(by: -here), aim = normalize(old.centre)
            let ahead = pose(at: t).turn.act(Vec3(0, 0, -1))
            // Straight behind the window, or else where you look.
            let centre = Plane(point: wall.point, normal: wall.normal).away(from: here, along: aim).map { aim * $0 } ?? wall.point - here
            let quad = Quad.flat(at: centre + wall.normal * 0.02, normal: wall.normal,
                                 width: length(old.right) / length(old.centre) * length(centre), aspect: kind.aspect, fallbackUp: ahead)
            put(index, quad.moved(by: here), locked: true)
        case .smaller, .bigger:
            guard let index else { return }
            let quad = panes[index].quad, now = length(quad.right) / length(quad.centre - here)
            let next = min(1.6, max(0.25, now * (action == .bigger ? 1.12 : 1 / 1.12)))
            put(index, quad.scaled(next / now), locked: panes[index].locked)
        case .addMinute(let minutes):
            if timer.endAt != nil { timer.endAt! += Double(minutes) * 60 }
            else { timer.left = min(5940, max(0, timer.left + Double(minutes) * 60)) }
        case .resetTimer: stopTimer(); timer.left = 0
        case .runTimer:
            let now = CACurrentMediaTime()
            if timer.ringing { stopTimer(); timer.left = 300 }
            else if let end = timer.endAt { timer.left = max(0, end - now); timer.endAt = nil }
            else if timer.left > 0 { timer.endAt = now + timer.left }
        case .zoom(let way): zoomStep = min(Self.zooms.count - 1, max(0, zoomStep + way))
        case .speed:
            speed = (speed + 1) % Self.speeds.count
            press.holdTime = Self.speeds[speed].seconds
            UserDefaults.standard.set(speed, forKey: "speed")
        case .colours: colours.toggle()
        case .web(let what): Web.shared.run(what)
        case .touch:
            guard let index, let place = panes[index].quad.moved(by: -here).hit(direction) else { return }
            Web.shared.touch(Vec2(place.x, place.y * Float(kind.size.height / Panel.webBox.height)))
        }
    }

    private func stopTimer() {
        timer.endAt = nil
        timer.ringing = false
        Sounds.alarm(false)
    }

    // MARK: Windows

    private func toggle(_ kind: Kind) {
        if panes.contains(where: { $0.kind == kind }) { close(kind) } else { open(kind) }
    }

    func open(_ kind: Kind) {
        panes.append(Pane(kind: kind, quad: home(kind), bornAt: CACurrentMediaTime(), look: look(kind)))
        settle(panes.count - 1)
        if kind == .binoculars { cameras.closer(true) }
        if kind == .youtube { Web.shared.wake() }
        // The big ones take the menu's place: it moves below them.
        if Self.big.contains(kind), let menu = panes.firstIndex(where: { $0.kind == .menu }) {
            put(menu, home(.menu, up: -44))
        }
    }

    private func close(_ kind: Kind) {
        if let index = panes.firstIndex(where: { $0.kind == kind }) { loosen(index); panes.remove(at: index) }
        if kind == .binoculars { cameras.closer(false) }
        if kind == .youtube { Web.shared.pause() }
        if kind == .timer, timer.ringing { stopTimer(); timer.left = 300 }
        if !panes.contains(where: { Self.big.contains($0.kind) }), let menu = panes.firstIndex(where: { $0.kind == .menu }) {
            put(menu, home(.menu))
        }
    }

    /// Everything comes back to where you look now.
    private func gather() {
        let big = panes.contains { Self.big.contains($0.kind) }
        for index in panes.indices {
            let kind = panes[index].kind
            put(index, kind == .menu && big ? home(.menu, up: -44) : home(kind))
            panes[index].bornAt = CACurrentMediaTime()
        }
    }

    private func home(_ kind: Kind, up: Float? = nil) -> Quad {
        let head = pose(at: CACurrentMediaTime()), look = head.turn.act(Vec3(0, 0, -1))
        let yaw = atan2(-look.x, -look.z) + kind.home.left * .pi / 180
        let pitch = (up ?? kind.home.up) * .pi / 180
        let direction = Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
        return .facing(direction, distance: kind.home.away, width: kind.home.width, aspect: kind.aspect).moved(by: head.place)
    }

    /// Called for every picture on the screen.
    func tick(_ now: Double) {
        drawn += 1
        for index in panes.indices {
            if let id = panes[index].anchor, let local = panes[index].local, let m = room.transform(id) { panes[index].quad = local.act(m) }
        }
        if inRoom, now - savedAt > 30, held == nil {
            if savedAt > 0 { room.save(kept) }
            savedAt = now
        }
        if !placed, motion.works || now - started > 1.5, now - started > (inRoom ? 1.5 : 0.6) { placed = true; open(.menu) }
        if let shown = pressed, now > shown.until { pressed = nil }
        if let end = timer.endAt, now >= end {
            timer.endAt = nil
            timer.left = 0
            timer.ringing = true
            Sounds.alarm(true)
            if !panes.contains(where: { $0.kind == .timer }) { open(.timer) }
        }
        for index in panes.indices { panes[index].look = look(panes[index].kind) }
    }

    // MARK: What the windows show

    func look(_ kind: Kind) -> Look {
        var look = Look(kind: kind)
        let size = kind.size
        func row(_ y: CGFloat, _ height: CGFloat, _ items: [Element]) {
            let gap: CGFloat = 18, left: CGFloat = 36
            let width = (size.width - 2 * left - gap * CGFloat(items.count - 1)) / CGFloat(items.count)
            for (index, item) in items.enumerated() {
                var placed = item
                placed.box = CGRect(x: left + (width + gap) * CGFloat(index), y: y, width: width, height: height)
                look.elements.append(placed)
            }
        }
        func button(_ action: Action, _ title: String, _ symbol: String = "", note: String = "", on: Bool = false, colour: UInt32 = 0, works: Bool = true) -> Element {
            Element(action: action, box: .zero, title: title, note: note, symbol: symbol, works: works, on: on, colour: colour)
        }
        func isOpen(_ kind: Kind) -> String { panes.contains { $0.kind == kind } ? "Открыто" : "" }

        switch kind {
        case .menu:
            look.lines = [
                Line(text: "VR Vision", box: CGRect(x: 56, y: 34, width: 600, height: 80), size: 58, bold: true),
                Line(text: Self.clock.string(from: Date()), box: CGRect(x: 1040, y: 34, width: 200, height: 80), size: 58, bold: true),
                Line(text: "Кнопка: наведи палец и держи. Окно: возьми щипком, как планшет", box: CGRect(x: 36, y: 664, width: 1208, height: 50), size: 34, alpha: 0.85, centred: true),
            ]
            row(140, 300, [
                button(.open(.youtube), "YouTube", "play.rectangle.fill", note: isOpen(.youtube), colour: 0xD9302C),
                button(.open(.timer), "Таймер", "timer", note: timer.endAt != nil ? clockText : isOpen(.timer), colour: 0xE07B18),
                button(.open(.binoculars), "Бинокль", "binoculars.fill", note: isOpen(.binoculars), colour: 0x178F86),
                button(.open(.settings), "Настройки", "gearshape.fill", note: isOpen(.settings), colour: 0x5C6472),
            ])
            row(470, 150, [
                button(.gather, "Ко мне", "arrow.down.right.and.arrow.up.left"), button(.move, moving?.kind == .menu ? "Замри" : "Двигать", "arrow.up.and.down.and.arrow.left.and.right", on: moving?.kind == .menu),
                button(.smaller, "", "minus"), button(.bigger, "", "plus"),
            ])
        case .timer:
            look.alarm = timer.ringing
            look.lines = [Line(text: timer.ringing ? "Время!" : clockText, box: CGRect(x: 0, y: 40, width: size.width, height: 210), size: 168, bold: true, centred: true)]
            row(270, 130, [button(.addMinute(-1), "−1"), button(.addMinute(1), "+1"), button(.addMinute(5), "+5"), button(.resetTimer, "Сброс")])
            let title = timer.ringing ? "Стоп" : timer.endAt != nil ? "Пауза" : "Старт"
            row(424, 130, [button(.runTimer, title, timer.endAt == nil && !timer.ringing ? "play.fill" : "pause.fill", colour: 0x2B9E4F, works: timer.ringing || timer.endAt != nil || timer.left > 0)])
        case .binoculars:
            look.lines = [Line(text: "\(Int(zoom == 0 ? Self.zooms[zoomStep] : zoom))×", box: CGRect(x: 360, y: 70, width: 280, height: 190), size: 140, bold: true, centred: true)]
            look.elements = [
                Element(action: .zoom(-1), box: CGRect(x: 36, y: 60, width: 300, height: 200), title: "Дальше", symbol: "minus.magnifyingglass", works: zoomStep > 0),
                Element(action: .zoom(1), box: CGRect(x: 664, y: 60, width: 300, height: 200), title: "Ближе", symbol: "plus.magnifyingglass", works: zoomStep < Self.zooms.count - 1),
            ]
        case .settings:
            look.lines = [
                Line(text: "Настройки", box: CGRect(x: 56, y: 34, width: 700, height: 80), size: 58, bold: true),
                Line(text: details, box: CGRect(x: 56, y: 360, width: 1168, height: 230), size: 32, alpha: 0.8),
            ]
            row(140, 190, [
                button(.speed, "Нажатие", "hand.point.up.left.fill", note: Self.speeds[speed].name),
                button(.colours, "Цвета глубины", "cube.transparent", note: hasLidar ? (colours ? "Включены" : "Выключены") : "Нужен лидар", on: colours, works: hasLidar),
            ])
        case .youtube:
            let cell = CGSize(width: Panel.webBox.width / CGFloat(Panel.touchColumns), height: Panel.webBox.height / CGFloat(Panel.touchRows))
            row(738, 116, [
                button(.web(.back), "", "chevron.backward"), button(.web(.back10), "", "gobackward.10"), button(.web(.play), "", "playpause.fill", colour: 0xD9302C),
                button(.web(.on10), "", "goforward.10"), button(.web(.up), "", "arrow.up"), button(.web(.down), "", "arrow.down"), button(.web(.home), "", "house.fill"),
            ])
            for y in 0..<Panel.touchRows {
                for x in 0..<Panel.touchColumns {
                    look.elements.append(Element(action: .touch(y * Panel.touchColumns + x),
                                                 box: CGRect(x: CGFloat(x) * cell.width, y: CGFloat(y) * cell.height, width: cell.width, height: cell.height), hidden: true))
                }
            }
        }
        if kind != .menu { look.elements += Panel.bar(kind, hasWall: hasLidar, moving: moving?.kind == kind) }
        look.held = held?.kind == kind || moving?.kind == kind
        look.locked = panes.first { $0.kind == kind }?.locked ?? false
        if let over, over.kind == kind { look.over = over.element; look.fill = fill }
        if let pressed, pressed.kind == kind { look.pressed = pressed.element }
        return look
    }

    private static let clock: DateFormatter = {
        let made = DateFormatter()
        made.dateFormat = "HH:mm"
        return made
    }()

    private var clockText: String {
        let left = Int((timer.endAt.map { max(0, $0 - CACurrentMediaTime()) } ?? timer.left).rounded(.up))
        return String(format: "%02d:%02d", left / 60, left % 60)
    }

    private var details: String {
        var lines: [String] = []
        if let d = fingerDistance { lines.append(String(format: "Палец: %.0f см", d * 100)) }
        else { lines.append(pointer == nil ? "Палец: не вижу" : pointer!.points ? "Палец вижу, глубину нет" : "Руку вижу, палец не вытянут") }
        if let wall, CACurrentMediaTime() - wall.t < 1.5 { lines[0] += String(format: " · стена: %.1f м", length(wall.point)) }
        lines.append(inRoom ? "Комната: \(room.state)" : "\(plan?.rawValue ?? "нет камеры") · \(planNotes)")
        lines.append("Потерял меню: укажи пальцем в пустое место и подержи")
        return lines.joined(separator: "\n")
    }

    #if targetEnvironment(simulator)
    /// For pictures made on the build machine: there is no camera and no hand, so we pretend.
    private func rehearse() {
        let wanted = ProcessInfo.processInfo.environment["LOOK"] ?? "menu"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            if let kind = ["youtube": Kind.youtube, "page": .youtube, "timer": .timer, "binoculars": .binoculars, "settings": .settings, "walk": .youtube][wanted] { open(kind) }
            if wanted == "page" {
                Web.shared.view.loadHTMLString("<body style='margin:0;background:#063;color:#fff;font:40px sans-serif'><div style='position:absolute;inset:0;border:14px solid #fc0'></div><p style='text-align:center;margin-top:150px'>PAGE <span id=n>0</span></p><script>setInterval(()=>n.textContent++,100)</script>", baseURL: nil)
            }
            let from = CACurrentMediaTime()
            Foundation.Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [self] _ in
                let t = CACurrentMediaTime() - from
                guard let pane = panes.last else { return }
                if wanted == "walk" { // half a metre to the side: the windows must stay where they are
                    lock.lock()
                    latestPose = (0, Pose(place: Vec3(Float(min(0.5, t * 0.2)), 0, 0)))
                    lock.unlock()
                    return
                }
                if wanted == "hold" {
                    let to = normalize(Vec3(Float(min(0.35, t * 0.1)), 0.1, -1))
                    handle(CACurrentMediaTime(), tip: nil, points: false, distance: nil, grips: t > 0.3 ? [Grip(direction: t > 0.6 ? to : Vec3(0, -0.1, -1), distance: 0.45)] : [], open: t < 0.3, took: 0)
                    return
                }
                let box = pane.look.elements.first?.box ?? .zero
                let x = Float(box.midX / pane.kind.size.width), y = Float(box.midY / pane.kind.size.height)
                // Never long enough to press: the picture shows a button that is filling up.
                let on = t.truncatingRemainder(dividingBy: 0.9) < 0.6
                handle(CACurrentMediaTime(), tip: on ? normalize(pane.quad.corner + pane.quad.right * x + pane.quad.down * y) : nil, points: on, distance: nil, took: 0)
            }
        }
    }
    #endif

    /// For the start screen: what to send back after a test.
    var report: String {
        let seconds = max(1, CACurrentMediaTime() - started)
        func percent(_ part: Int, _ all: Int) -> String { all == 0 ? "–" : "\(100 * part / all)%" }
        var lines = [
            "\(Phone.name), iOS \(UIDevice.current.systemVersion), версия \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?")",
            inRoom ? "Комната: \(room.state), лидар \(hasLidar ? "есть" : "нет"), окон закреплено: \(kept.count)" : "Камеры: \(plan?.rawValue ?? "не работают") (\(planNotes))",
            "Палец виден: \(percent(fingers, looks)), глубина есть: \(percent(measured, fingers))",
        ]
        if closest.isFinite { lines.append(String(format: "Расстояние: от %.0f до %.0f см", closest * 100, furthest * 100)) }
        lines.append("Нажатий тычком: \(pushes), удержанием: \(holds)")
        lines.append("Датчик движения: \(motion.works ? "работает" : "молчит")")
        lines.append("Экран: \(Int(Double(drawn) / seconds)) к/с, рука: \(Int(handTime * 1000)) мс, проба: \(Int(seconds)) с")
        return lines.joined(separator: "\n")
    }
}
