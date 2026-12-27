import AVFoundation
import QuartzCore
import UIKit
import simd

struct Settings: Equatable {
    var choice = LidarChoice.auto
    var twoEyes = true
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
        press.holdTime = Self.speeds[speed].seconds
    }

    var frame: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestFrame }
    var closer: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestCloser }
    var depth: DepthFrame? { lock.lock(); defer { lock.unlock() }; return latestDepth }
    var hasLidar: Bool { plan?.hasLidar == true }
    /// How many times closer the binoculars show, 0 = closed.
    var zoom: Float { panes.contains { $0.kind == .binoculars } ? Self.zooms[zoomStep] : 0 }

    func start() {
        started = CACurrentMediaTime()
        // Also with the ring switch on silent: a press must be heard.
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
        try? AVAudioSession.sharedInstance().setActive(true)
        motion.start()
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
        cameras.stop()
        motion.stop()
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
            let head = self.motion.head(at: depth.time)
            let point = head.act(found.point), normal = head.act(found.normal)
            DispatchQueue.main.async { self.wall = (point, normal, depth.time) }
        }
    }

    private func look(at frame: CameraFrame) {
        let from = CACurrentMediaTime()
        // Nothing is pressed without staying on a button, so a finger may be recognised generously.
        let found = finder.look(at: frame.pixels, eased: true)
        let head = motion.head(at: frame.time)
        var distance: Float?
        if let found, found.pointing, let depth, abs(depth.time - frame.time) < 0.15 {
            // The head may have turned between the picture and the depth.
            let turned = simd_float3x3(motion.head(at: depth.time).inverse * head)
            let toDepth = Rigid(rotation: depth.toDepth.rotation * turned, shift: depth.toDepth.shift)
            let known = depth.toDepth != Rigid()
            distance = [found.tip, found.inner].compactMap {
                let ray = frame.lens.ray($0)
                return known ? Finger.distance(along: ray, in: depth.map, lens: depth.lens, toDepth: toDepth)
                    : Finger.roughly(along: ray, in: depth.map, lens: depth.lens, turn: toDepth.rotation)
            }.min()
        }
        let tip = found.map { head.act(normalize(frame.lens.ray($0.tip))) }
        let points = found?.pointing ?? false, took = CACurrentMediaTime() - from, measured = distance
        lock.lock()
        handBusy = false
        lock.unlock()
        DispatchQueue.main.async { self.handle(frame.time, tip: tip, points: points, distance: measured, took: took) }
    }

    // MARK: The finger, on the main thread

    func handle(_ t: Double, tip: Vec3?, points: Bool, distance: Float?, took: Double) {
        looks += 1
        handTime += (took - handTime) * (looks == 1 ? 1 : 0.05)
        guard let tip, points else {
            if let tip { pointer = Pointer(direction: tip, progress: 0, points: false) }
            if t - fingerAt > 0.3 {
                if tip == nil { pointer = nil }
                over = nil
                fill = 0
                fingerDistance = nil
                _ = press.update(t: t, target: nil, tip: Vec3(0, 0, -1), distance: nil)
            }
            if t - fingerAt > 0.8 { moving = nil } // let go where it is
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
        for pane in panes.reversed() {
            guard let place = pane.quad.hit(direction) else { continue }
            let kept = over.flatMap { $0.kind == pane.kind ? $0.element : nil }
            if let element = Panel.element(at: place, in: pane.look, kept: kept) { target = (pane.kind, element) }
            break // the window behind it is covered
        }
        let action = target.flatMap { target in panes.first { $0.kind == target.kind }?.look.elements[target.element].action }
        let number = target.map { $0.kind.rawValue * 1000 + $0.element }
        let result = press.update(t: t, target: number, tip: direction, distance: distance, repeats: action?.repeats ?? false)
        if let target, over == nil || over! != target { Sounds.touch(); over = target } else if target == nil { over = nil }
        fill = Int(result.progress * 20)
        pointer = Pointer(direction: direction, progress: result.progress, points: true)
        if result.pressed, let action, let target {
            if result.way == .push { pushes += 1 } else { holds += 1 }
            Sounds.press()
            pressed = (target.kind, target.element, CACurrentMediaTime() + 0.18)
            run(action, on: target.kind, direction, t)
        }
    }

    private func drag(_ direction: Vec3, _ t: Double) {
        guard var m = moving, let index = panes.firstIndex(where: { $0.kind == m.kind }) else { moving = nil; return }
        let old = panes[index].quad
        let aim = m.offset.act(direction)
        panes[index].quad = .facing(aim, distance: length(old.centre), width: length(old.right), aspect: m.kind.aspect)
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
        if part >= 1 { moving = nil; Sounds.press() }
    }

    private func run(_ action: Action, on kind: Kind, _ direction: Vec3, _ t: Double) {
        let index = panes.firstIndex { $0.kind == kind }
        switch action {
        case .open(let wanted): toggle(wanted)
        case .close: close(kind)
        case .gather: gather()
        case .move:
            guard let index else { return }
            let centre = normalize(panes[index].quad.centre)
            moving = (kind, simd_quatf(from: direction, to: centre), t, direction, t, false)
        case .wall:
            guard let index, let wall, t - wall.t < 3 else { Sounds.refuse(); return }
            let away = length(wall.point), old = panes[index].quad
            let ahead = motion.head(at: t).act(Vec3(0, 0, -1))
            panes[index].quad = .flat(at: wall.point + wall.normal * 0.02, normal: wall.normal,
                                      width: length(old.right) / length(old.centre) * away, aspect: kind.aspect, fallbackUp: ahead)
        case .smaller, .bigger:
            guard let index else { return }
            let quad = panes[index].quad, now = length(quad.right) / length(quad.centre)
            let next = min(1.6, max(0.25, now * (action == .bigger ? 1.12 : 1 / 1.12)))
            panes[index].quad = quad.scaled(next / now)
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
            guard let index, let place = panes[index].quad.hit(direction) else { return }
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
        if kind == .binoculars { cameras.closer(true) }
        if kind == .youtube { Web.shared.wake() }
        // The big ones take the menu's place: it moves below them.
        if Self.big.contains(kind), let menu = panes.firstIndex(where: { $0.kind == .menu }) {
            panes[menu].quad = home(.menu, up: -44)
            if kind == .settings { panes.removeAll { $0.kind == .youtube }; Web.shared.pause() }
        }
    }

    private func close(_ kind: Kind) {
        panes.removeAll { $0.kind == kind }
        if kind == .binoculars { cameras.closer(false) }
        if kind == .youtube { Web.shared.pause() }
        if kind == .timer, timer.ringing { stopTimer(); timer.left = 300 }
        if !panes.contains(where: { Self.big.contains($0.kind) }), let menu = panes.firstIndex(where: { $0.kind == .menu }) {
            panes[menu].quad = home(.menu)
        }
    }

    /// Everything comes back to where you look now.
    private func gather() {
        let big = panes.contains { Self.big.contains($0.kind) }
        for index in panes.indices {
            let kind = panes[index].kind
            panes[index].quad = kind == .menu && big ? home(.menu, up: -44) : home(kind)
            panes[index].bornAt = CACurrentMediaTime()
        }
    }

    private func home(_ kind: Kind, up: Float? = nil) -> Quad {
        let look = motion.head(at: CACurrentMediaTime()).act(Vec3(0, 0, -1))
        let yaw = atan2(-look.x, -look.z) + kind.home.left * .pi / 180
        let pitch = (up ?? kind.home.up) * .pi / 180
        let direction = Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
        return .facing(direction, distance: kind.home.away, width: kind.home.width, aspect: kind.aspect)
    }

    /// Called for every picture on the screen.
    func tick(_ now: Double) {
        drawn += 1
        if !placed, motion.works || now - started > 1.5, now - started > 0.6 { placed = true; open(.menu) }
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
                Line(text: "Наведи палец на кнопку и держи, пока она не заполнится", box: CGRect(x: 36, y: 664, width: 1208, height: 50), size: 34, alpha: 0.85, centred: true),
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
        lines.append("\(plan?.rawValue ?? "нет камеры") · \(planNotes)")
        return lines.joined(separator: "\n")
    }

    #if targetEnvironment(simulator)
    /// For pictures made on the build machine: there is no camera and no hand, so we pretend.
    private func rehearse() {
        let wanted = ProcessInfo.processInfo.environment["LOOK"] ?? "menu"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            if let kind = ["youtube": Kind.youtube, "page": .youtube, "timer": .timer, "binoculars": .binoculars, "settings": .settings][wanted] { open(kind) }
            if wanted == "page" {
                Web.shared.view.loadHTMLString("<body style='margin:0;background:#063;color:#fff;font:40px sans-serif'><div style='position:absolute;inset:0;border:14px solid #fc0'></div><p style='text-align:center;margin-top:150px'>PAGE <span id=n>0</span></p><script>setInterval(()=>n.textContent++,100)</script>", baseURL: nil)
            }
            let from = CACurrentMediaTime()
            Foundation.Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [self] _ in
                let t = CACurrentMediaTime() - from
                guard let pane = panes.last else { return }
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
            "Камеры: \(plan?.rawValue ?? "не работают") (\(planNotes))",
            "0,5× + лидар + зум вместе: \(Phone.together([Phone.wide, Phone.lidar, Phone.tele]) ? "да" : "нет")",
            "Палец виден: \(percent(fingers, looks)), глубина есть: \(percent(measured, fingers))",
        ]
        if closest.isFinite { lines.append(String(format: "Расстояние: от %.0f до %.0f см", closest * 100, furthest * 100)) }
        lines.append("Нажатий тычком: \(pushes), удержанием: \(holds)")
        lines.append("Датчик движения: \(motion.works ? "работает" : "молчит")")
        lines.append("Экран: \(Int(Double(drawn) / seconds)) к/с, рука: \(Int(handTime * 1000)) мс, проба: \(Int(seconds)) с")
        return lines.joined(separator: "\n")
    }
}
