import AVFoundation
import Metal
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
    struct Pointer { var direction: Vec3; var progress: Float; var points: Bool; var ready = false }
    /// The light on the button under the finger.
    struct Glow { let kind: Kind; var box: CGRect; var lit: Float = 0; var fill: Float = 0; var flash: Float = 0 }

    struct Pane {
        let kind: Kind
        var quad: Quad // where you see it; it glides to its goal
        var goal: Quad
        var bornAt: Double
        var look: Look
        var anchor: UUID? = nil // a place in the room that ARKit keeps
        var local: Quad? = nil  // the window as seen from there
        var locked = false      // hangs on a wall

        init(_ kind: Kind, _ quad: Quad, _ look: Look) {
            self.kind = kind
            self.quad = quad
            goal = quad
            bornAt = CACurrentMediaTime()
            self.look = look
        }
    }

    struct Timer {
        var left = 300.0
        var endAt: Double?
        var ringing = false
    }

    static let speeds: [(name: String, seconds: Double)] = [("Быстро", 0.5), ("Обычно", 0.7), ("Спокойно", 1.0)]
    static let zooms: [Float] = [2, 3, 5, 8]
    static let sizes: [(name: String, larger: Float)] = [("Как в жизни", 1), ("Крупнее", 1.15), ("Ещё крупнее", 1.3)]
    private static let big: Set<Kind> = [.web, .phone, .settings, .binoculars, .game, .camera, .chat, .call, .sites, .lumix, .plan] // the menu moves down for them

    private static let passing: Set<Kind> = [.menu, .binoculars, .game, .camera, .voice, .keyboard, .chat, .call, .sites, .paint, .lumix, .plan] // not worth remembering for the next time

    let settings: Settings
    let motion = Motion()
    /// The big camera's live picture.
    let monitor = LumixLink.app
    let inRoom: Bool
    private let room = Room()
    private var latestPose: (time: Double, pose: Pose)?
    private var here = Vec3(repeating: 0) // the head, when the finger was seen
    private var held: (kind: Kind, grab: Grab, hands: Int, seen: Double, docked: Bool, all: Double, past: [(t: Double, goal: Quad, docked: Bool)], at: Vec3)?
    private var openHands: [Vec3] = [] // where the hands are that are not closed
    private var openAt = -Double.infinity
    private var closedTimes = 0, looseTimes = 0
    private var sheet: (pull: Pull, at: Vec3, seen: Double)? // closed fingers on the page pull it along
    private var pulls = 0, late = 0
    private var powerAt = 0.0, powerTold: Float = 1, heatTold = false
    /// He has asked her to spare the battery.
    private(set) var spares = false
    private var tips: (goal: [Vec3], shown: [Vec3], t: Double) = ([], [], 0) // thumb and index finger, in the room
    private var lit: [Kind: SIMD4<Float>] = [:] // the dots beside a window: 0 quiet, 1 a finger is near, 2 held
    private var empty = (at: Vec3(0, 0, -1), since: 0.0)
    let recall = Recall()
    private var tracked = Pose() // by ARKit's own word; only on the room's thread
    private var latestSpeed = Vec3(repeating: 0) // behind the lock
    private var timing = CameraClock.Timing()    // behind the lock: when the camera's pictures are really taken
    private var clock = CameraClock(), clockLooks = 0, clockAt = 0.0 // only on the camera's thread
    private var steps: [(t: Double, place: Vec3)] = []               // the same: where you were a moment ago
    var onRoom: (() -> Void)? // from the wide camera into the room: the goggles start anew
    private var wantsScan = false, leaving = false
    private var scan: (since: Double, aside: [Pane], told: Double)? // walking through the room; the windows wait
    private var blue: Float = 0 // what is not remembered yet
    private let cameras = Cameras()
    private let finder = HandFinder()
    private let handQueue = DispatchQueue(label: "hands", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let wallQueue = DispatchQueue(label: "wall", qos: .utility)
    private let recorder = Recorder()
    private let darkroom = Darkroom() // only for the hand

    // Written by the camera threads.
    private let lock = NSLock()
    private var latestFrame: CameraFrame?
    private var latestCloser: CameraFrame?
    private var latestDepth: DepthFrame?
    private var latestWhole: DepthFrame?, wantsWhole = false // the same for the eyes: as the camera would see it, without gaps
    private var handBusy = false
    private var heat = 0, resting = false // how much has to be saved, see Renderer.step; nobody wears the goggles
    private var mapAt = 0.0, closeAt = 0.0 // the LiDAR's last picture, and the last one with something within an arm's length
    var spared = 0 // pictures that were not drawn, because nothing had changed
    var delay = 0.0 // how long it takes until a picture is seen, measured by the renderer
    private var handSeen = 0.0, handLooked = 0.0 // without a hand there is no need to look at every picture
    private var wallAt = 0.0
    private var levels: [Float] = [], levelsAt = 0.0, lighter: Float = 1
    private var lidarRuns = false
    private var holding = false

    // Only the main thread.
    private(set) var panes: [Pane] = [] // the last one is in front
    private(set) var pointer: Pointer? // glides after the finger
    private(set) var glow: Glow?
    private var aim: Pointer?          // where the finger was seen
    private var swipe = Swipe()
    private var swipes = 0, strangers = 0
    private var swipedAt = -Double.infinity, quietUntil = -Double.infinity
    private var spent: Vec3? // things have changed under the finger: it must move on before it can press again
    private var lastKey: Int? // the same letter twice takes longer
    private var falling: (t: Double, from: Vec3, at: Vec2)?
    private var emptySeen = 0.0
    private var tickAt = 0.0, lookAt = 0.0
    private var keptAsked: [Kept] = [], keptAt = 0.0, keptDone = 0
    private(set) var colours = false
    private var press = Press()
    private var steady = SteadyDirection()
    private var over: (kind: Kind, element: Int)?
    private var fingerAt = -Double.infinity
    private var fingerDistance: Float?
    private var wall: (point: Vec3, normal: Vec3, t: Double)?
    private var moving: (kind: Kind, from: Vec3, aim: Vec3, stillAt: Vec3, stillFrom: Double, moved: Bool)?
    private var timer = Timer()
    private var zoomStep = 0
    private var speed = min(2, max(0, UserDefaults.standard.object(forKey: "speed") as? Int ?? 1))
    private var size = min(2, max(0, UserDefaults.standard.object(forKey: "size") as? Int ?? 1))
    private var plan: Cameras.Plan?
    private var planNotes = "камеры включаются"
    private var placed = false

    static let arounds = ["Комната", "Полумрак", "Озеро ночью"]
    private var around = 0
    private var aroundFrom = Vec3(repeating: 0)  // where you stood when it began
    private var cinema: (goal: Quad, locked: Bool, around: Int)? // how it was before the film
    private(set) var night: Float = 0, dusk: Float = 0

    private var lowLight = LowLight()
    private var nightMode = LowLight.Mode(rawValue: UserDefaults.standard.integer(forKey: "night")) ?? .auto
    /// On "Авто" the LiDAR takes over by itself as soon as the camera sees nothing, and gives it back with the light.
    private var mood: LowLight.Mode {
        guard nightMode == .auto, hasLidar, sense.black, scan == nil else { return nightMode }
        return inRoom && recall.worth ? .memory : .paint
    }
    private var moodWas: LowLight.Mode?
    private var darkToldAt = -Double.infinity
    var painted: Bool { let now = mood; return (now == .paint || now == .memory) && hasLidar }
    private(set) var shapes: Float = 0 // how much of the LiDAR's shapes, where the camera sees nothing
    var gain: Float { lowLight.gain }

    private var sense = DarkSense(), senseAt = 0.0 // is it dark in the room? That, not the picture, decides whether the camera gets help
    private var switches = 0
    private var away: NSObjectProtocol?

    // The flat from above, and as a little model
    private var flat: (number: Int, plan: Plan, specks: [Speck])?
    private var flatAt = -Double.infinity, flatBusy = false, flatMetres = -1
    private var models = true, spins = true, spun: Float = 0

    // Hands that only the LiDAR feels
    private var feltPointer = FeltPointer() // only on the hands' queue
    private var felt: FeltHand?, felts = 0

    private var gallery = Gallery()
    private var kick = Kick()
    private var flash = (direction: Vec3(0, 0, -1), t: -Double.infinity)
    private var kicks = 0

    // Drawing in the air
    private var sketch = Sketch()
    private var pen: (seen: Double, away: Float, at: Double, direction: Vec3)? // the closed fingers, and how far they are
    private var penTimes = 0, penKnock = 0.0
    private var tool = 0, ink = 0, thick = 1, falls = false
    private var easel: UUID? // the place in the room that keeps the drawing
    static let inks: [(name: String, colour: UInt32)] = [("Белый", 0xF4F4F0), ("Красный", 0xF23B3B), ("Жёлтый", 0xFFC928), ("Зелёный", 0x3BD16F), ("Синий", 0x3D8BFF), ("Розовый", 0xF25CC8)]
    /// For the ring: it stands where the fingers are.
    var penAway: Float? { pen?.away }

    private var photoAt: Double?
    private var snap: (at: Double, friend: String)? // a photo for a friend is about to be taken
    private var snapTo: String?
    private var filmFrom: Double?
    private var saving: String?

    // Bayra
    private let voice = Voice()
    private var ear = Ear()
    private var listens = UserDefaults.standard.object(forKey: "voice") as? Bool ?? true
    private var attentive = false, waits = false
    private var words = (text: "", until: -Double.infinity) // what she shows
    private var scanSaid = ""
    private var shown = ""
    private var calls = 0, orders = 0, misses = 0
    private var riddles: [String] = [] // what she did not understand
    private var inCall = false // the friend has the microphone
    private var heard = "", greeted = false // the last words from the microphone; said once whether she listens

    // The keyboard
    private var keyboard = Keyboard(latin: UserDefaults.standard.bool(forKey: "latin"))
    private var field: Field?     // where the letters go
    private var fieldAt = 0.0
    private var menuWaits = false // it comes back after the writing
    private var again = 0         // the same key, pressed on and on

    // Friends
    private let caller = Caller.shared
    private let messenger = Messenger.shared
    private var chatWith: String? { // whose messages are shown, and who gets called
        didSet { if chatWith != oldValue { older = 0; if oldValue != nil { draft = "" } } } // it was meant for somebody else
    }
    private var older = 0         // so many messages back
    private var toChat = false // the keyboard writes a message, not into a page
    private var draft = "" {
        didSet { if chatWith == nil, !draft.isEmpty { chatWith = friend?.id } } // it stays with him, even if somebody else writes meanwhile
    }
    private var dictates = false, raw = "" // the next sentence is a message; the sentence as the phone wrote it
    private var bubbles: [String: CGSize] = [:]
    private var talk = Caller.Talk.no
    private var ringAt = 0.0
    let caster = MTLCreateSystemDefaultDevice().flatMap { Caster($0) }
    /// What the friend may see just now.
    var casts: Caller.Show { talk == .on && !caller.broken ? caller.show : .nothing }

    private var started = CACurrentMediaTime()
    private var drawn = 0, looks = 0, fingers = 0, measured = 0, pushes = 0, holds = 0
    private var closest = Float.infinity
    private var furthest: Float = 0
    private var handTime = 0.0

    init(settings: Settings) {
        self.settings = settings
        inRoom = settings.inRoom && Room.works
    }

    var frame: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestFrame }
    var closer: CameraFrame? { lock.lock(); defer { lock.unlock() }; return latestCloser }
    var depth: DepthFrame? { lock.lock(); defer { lock.unlock() }; return latestDepth }
    /// Only to look at, never to measure a finger.
    var wholeDepth: DepthFrame? { lock.lock(); defer { lock.unlock() }; return latestWhole ?? latestDepth }
    var hasLidar: Bool { inRoom ? Room.hasDepth && settings.choice != .off : plan?.hasLidar == true }
    /// How much bigger than in life everything looks. The 1x camera sees less than the eye: bigger, it fills more of the view.
    var larger: Float { inRoom ? Self.sizes[size].larger : 1 }
    /// How many times closer the binoculars show, 0 = closed.
    var zoom: Float { panes.contains { $0.kind == .binoculars } ? Self.zooms[zoomStep] : 0 }

    func start() {
        started = CACurrentMediaTime()
        greeted = false
        wantsScan = inRoom && UserDefaults.standard.bool(forKey: "scanNext")
        UserDefaults.standard.removeObject(forKey: "scanNext")
        UIDevice.current.isBatteryMonitoringEnabled = true
        powerAt = 0
        if isOpen(.lumix) { monitor.begin() }
        Web.shared.onField = { [weak self] found, touched in
            guard let self else { return }
            self.field = found
            if touched, found != nil, !self.isOpen(.keyboard) || self.toChat { self.openKeyboard(chat: false); self.field = found; self.quietUntil = CACurrentMediaTime() + 0.6 }
            self.lookAt = 0
        }
        meet()
        voice.onWords = { [weak self] text in self?.raw = text; self?.heard = String(text.suffix(60)); self?.ear.hear(text, CACurrentMediaTime()) }
        voice.onSpoken = { [weak self] in
            guard let self, self.waits else { return }
            self.waits = false
            self.ear.wake(CACurrentMediaTime())
        }
        voice.onNews = { [weak self] text in self?.tell("Байра: " + text, 5) }
        voice.onSound = { [recorder] sound, t in recorder.hear(sound, t) } // the films get it
        if listens, Voice.allowed { voice.start() } else { Voice.onlySound() }
        motion.start()
        recorder.onSnap = { [weak self] data in
            guard let self, let data, let friend = self.snapTo.flatMap({ self.messenger.book.friend($0) }) else { return }
            self.messenger.send(photo: data, to: friend)
            self.older = 0
            self.tell("Фото → \(friend.name)", 3)
        }
        gallery.best = UserDefaults.standard.integer(forKey: "best")
        recorder.onDone = { [weak self] saved in
            guard let self else { return }
            if saved { self.saving = "Сохранено в «Фото»" }
            else { self.saving = Recorder.allowed ? "Не сохранилось" : "Разреши доступ: Настройки → VR Vision → Фото" }
            if !saved, self.filmFrom != nil { self.recorder.stop(); self.filmFrom = nil }
            if let saving = self.saving, !self.isOpen(.camera) { self.tell(saving) }
            self.lookAt = 0
        }
        // Whoever answers a call takes no photo, and what was filmed so far is kept.
        away = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.photoAt = nil
            self.snap = nil
            if self.filmFrom != nil { self.recorder.stop(); self.filmFrom = nil; self.saving = "Сохраняю…" }
        }
        nightCamera()
        if let known = UserDefaults.standard.array(forKey: inRoom ? "clock.room" : "clock.wide") as? [Double], known.count == 2 {
            clock = CameraClock(CameraClock.Timing(late: known[0], rows: known[1]))
            timing = clock.timing
        }
        if inRoom {
            room.onFrame = { [weak self] frame, pose in
                guard let self else { return }
                self.tracked = pose
                let own = self.recall.place(frame.time) // in the dark
                let speed = self.walks(frame.time, pose.place)
                self.lock.lock()
                if let own { self.latestPose = (own.time + self.timing.late, own.pose) } else { self.latestPose = (frame.time + self.timing.late, pose) }
                self.latestSpeed = own?.speed ?? speed
                self.lock.unlock()
                self.take(frame)
            }
            room.onDepth = { [weak self] depth in
                guard let self else { return }
                self.take(depth)
                self.lock.lock()
                let frame = self.latestFrame, light = self.levels.isEmpty ? 0 : self.levels[self.levels.count / 2]
                self.lock.unlock()
                if let frame { self.recall.take(frame, depth, self.tracked, sure: self.room.sure, sensor: self.motion.head(at: depth.time), light: light) }
            }
            room.onSaved = { [recall] memory in if memory { recall.write() } else { recall.leave() } }
            room.head = { [motion] in motion.head(at: $0) }
            room.onBack = { [weak self] kept, change in
                self?.recall.bringBack()
                DispatchQueue.main.async { self?.bringBack(kept, change) }
            }
            room.onNew = { [weak self] change in
                self?.recall.renumber(change)
                DispatchQueue.main.async { self?.recounted(change) }
            }
            room.start(depth: settings.choice != .off, again: Recall.exists)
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
            if !self.lidarRuns { self.latestDepth = nil; self.latestWhole = nil; self.latestCloser = nil }
            self.lock.unlock()
        }
        cameras.start(settings.choice)
        #if targetEnvironment(simulator)
        rehearse()
        #endif
    }

    func stop() {
        monitor.end()
        if let away { NotificationCenter.default.removeObserver(away) }
        if plays { gallery.stop(); keepBest() }
        Sounds.alarm(false)
        recorder.stop()
        if attentive { attentive = false; Web.shared.hush(false) } // or the film would stay without sound
        voice.stop()
        Web.shared.onField = nil
        part()
        // The big screen of a film is no place to remember.
        saveDrawing()
        if inRoom { if cinema == nil { room.save(kept, again: true, memory: recall.worth, scanned: scan != nil) { [room] in room.stop() } } else { room.stop() } }
        cameras.stop()
        motion.stop()
    }

    /// The room keeps the place, the motion sensor adds the last few milliseconds.
    func pose(at t: Double) -> Pose {
        lock.lock()
        let last = latestPose, speed = latestSpeed
        lock.unlock()
        guard let last else { return Pose(turn: motion.head(at: t)) }
        let since = Float(min(0.1, max(0, t - last.time)))
        return Pose(turn: last.pose.turn * (motion.head(at: last.time).inverse * motion.head(at: t)), place: last.pose.place + speed * since)
    }

    /// For the shader, see rememberedAt: how the room looks in the light. from: where the depth was taken. nil: nobody asks for it now.
    func memory(from pose: Pose, _ head: Pose, _ time: Double) -> (list: [SIMD4<Float>], wide: Recall.Wide?)? {
        let dark = shapes > 0.001 && painted && lowLight.gain > 1.8 // in the light nobody sees it
        guard inRoom, blue > 0.001 || dark else { return nil }
        let seen = recall.seen(dark: dark, time), around = seen.wide?.pose ?? head
        let own: Float = mood == .memory ? 1 : 0, wide: Float = seen.wide == nil ? 0 : 1
        var list: [SIMD4<Float>] = [SIMD4<Float>(Float(seen.count), own, blue, wide)] + RoomAlbum.columns(pose)
        list += RoomAlbum.columns(Pose(turn: (around.turn.inverse * head.turn).normalized)).prefix(3)
        list.append(Scan.wideLens.numbers)
        return (list + RoomAlbum.columns(around) + seen.ways, seen.wide)
    }

    // MARK: Camera threads

    /// When the middle row of this picture was really taken.
    func taken(_ stamp: Double) -> Double { lock.lock(); defer { lock.unlock() }; return stamp + timing.late }
    /// From the first row of a picture to the last one, in seconds.
    var rows: Double { lock.lock(); defer { lock.unlock() }; return timing.rows }

    /// How fast you walk, from the places of the last moments. Standing still is standing still: nothing may tremble.
    private func walks(_ t: Double, _ place: Vec3) -> Vec3 {
        // Nobody walks faster than two metres a second here: then ARKit has only corrected itself.
        if let last = steps.last, t <= last.t || t - last.t > 0.1 || length(place - last.place) > 0.005 + 2 * Float(t - last.t) { steps = [] }
        steps.append((t, place))
        while steps.count > 2, t - steps[1].t > 0.045 { steps.removeFirst() }
        guard let from = steps.first, t - from.t > 0.025 else { return Vec3(repeating: 0) }
        let speed: Vec3 = (place - from.place) / Float(t - from.t), size: Float = length(speed)
        guard size > 0.03, size < 4 else { return Vec3(repeating: 0) }
        return speed * min(1, (size - 0.03) / 0.09)
    }

    /// Looks how well the picture and the motion sensor go together, while the head turns.
    private func compare(_ frame: CameraFrame) {
        guard frame.time > clockAt else { return }
        let head: (Double) -> simd_quatf = { [motion] in motion.head(at: $0) }
        guard motion.works, CameraClock.turns(at: frame.time, head) else { return }
        let pixels = frame.pixels
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let parts = CVPixelBufferGetPlaneCount(pixels) == 2
        guard let base = parts ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels) else { return }
        let bytes = base.assumingMemoryBound(to: UInt8.self) + (parts ? 0 : 1) // of colours the green one
        guard let small = GreyPicture.from(bytes, width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels),
                                           rowBytes: parts ? CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) : CVPixelBufferGetBytesPerRow(pixels), step: parts ? 1 : 4) else { return }
        clock.look(small, frame.lens, at: frame.time, head)
        guard clock.sure, clock.looks > clockLooks else { return }
        let first = clockLooks == 0
        clockLooks = clock.looks
        lock.lock()
        timing = clock.timing
        lock.unlock()
        if first || clockLooks % 120 == 0 { UserDefaults.standard.set([clock.timing.late, clock.timing.rows], forKey: inRoom ? "clock.room" : "clock.wide") }
        if clockLooks > 900, clockLooks % 150 == 0 { clockAt = frame.time + 20 } // it is known by now: a look now and then
    }
    private func take(_ frame: CameraFrame) {
        lock.lock()
        latestFrame = frame
        // The LiDAR sees nothing within an arm's length: there is no hand either, a look now and then is enough.
        let clear = inRoom && frame.time - mapAt < 0.3 && frame.time - closeAt > 0.5
        let follows = frame.time - handSeen < (clear ? 1.0 : 3.0)
        let quick: [Double] = [0, 0, 0.03, 0.045], usual: [Double] = [0.06, 0.09, 0.12, 0.19]
        let pause: Double = follows ? quick[heat] : (clear || resting ? 0.19 : usual[heat])
        let free = !handBusy && frame.time - handLooked > pause
        if free { handLooked = frame.time }
        if free { handBusy = true }
        let measure = frame.time - levelsAt > 0.2
        if measure { levelsAt = frame.time }
        lock.unlock()
        if measure {
            let found = Self.light(frame.pixels).sorted()
            lock.lock()
            levels = found
            lock.unlock()
        }
        if free { handQueue.async { self.look(at: frame) } }
        recorder.take(frame)
        compare(frame)
    }

    /// step: 0...3, see Renderer.step.
    func cool(_ step: Int, rests: Bool) { lock.lock(); heat = min(3, max(0, step)); resting = rests; lock.unlock() }

    /// Nothing glides and no hand is there: only the head and the camera change what you see.
    func calm(_ now: Double) -> Bool {
        guard !(models && flat != nil && isOpen(.plan)) else { return false }
        guard aim == nil, pointer == nil, held == nil, moving == nil, sheet == nil, tips.shown.isEmpty, tips.goal.isEmpty else { return false }
        guard !plays, now - flash.t > 0.4, sketch.live.isEmpty, !sketch.lines.contains(where: { $0.falls }) else { return false }
        if let glow, glow.lit > 0.004 || glow.flash > 0.004 { return false }
        for pane in panes {
            if now - pane.bornAt < 0.5 { return false }
            let off: Float = length(pane.quad.corner - pane.goal.corner)
            let wider: Float = length(pane.quad.right - pane.goal.right)
            let taller: Float = length(pane.quad.down - pane.goal.down)
            if off + wider + taller > 0.001 { return false }
        }
        return true
    }

    /// Is anything within an arm's length? What the LiDAR does not know counts, too. A hand covers dozens of these places.
    private static func reaches(_ map: DepthMap) -> Bool {
        var found = 0
        for y in stride(from: 2, to: map.height, by: 4) {
            for x in stride(from: 2, to: map.width, by: 4) where map.metres[y * map.width + x] < 1 { found += 1 }
        }
        return found > 3
    }

    /// How light it is, at a thousand places of the picture.
    private static func light(_ pixels: CVPixelBuffer) -> [Float] {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let parts = CVPixelBufferGetPlaneCount(pixels) == 2
        guard let base = parts ? CVPixelBufferGetBaseAddressOfPlane(pixels, 0) : CVPixelBufferGetBaseAddress(pixels) else { return [] }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let rowBytes = parts ? CVPixelBufferGetBytesPerRowOfPlane(pixels, 0) : CVPixelBufferGetBytesPerRow(pixels)
        var found: [Float] = []
        for y in stride(from: height / 60, to: height, by: max(1, height / 30)) {
            let row = (base + y * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: width / 80, to: width, by: max(1, width / 40)) { found.append(Float(parts ? row[x] : row[x * 4 + 1]) / 255) }
        }
        return found
    }

    private func nightCamera() {
        // ARKit's picture stops for a moment when its camera is switched over: that happens only when he asks for the night himself.
        if inRoom { room.dark(nightMode != .auto, help: sense.dark) } else { cameras.dark(mood != .auto, help: sense.dark) }
    }

    private func take(_ depth: DepthFrame) {
        let close = inRoom && Self.reaches(depth.map)
        lock.lock()
        let wants = wantsWhole
        lock.unlock()
        let whole = wants ? DepthFrame(map: depth.map.whole(from: depth.toDepth.shift, lens: depth.lens), time: depth.time, lens: depth.lens,
                                       toDepth: Rigid(rotation: depth.toDepth.rotation), exact: depth.exact) : nil
        lock.lock()
        latestDepth = depth
        latestWhole = whole
        mapAt = depth.time
        if close { closeAt = depth.time }
        let due = depth.time - wallAt > 0.3
        if due { wallAt = depth.time }
        lock.unlock()
        guard due else { return }
        wallQueue.async {
            guard let found = Wall.find(in: depth.map, lens: depth.lens, toDepth: depth.toDepth), found.share > 0.35 else { return }
            let head = self.pose(at: self.inRoom ? self.taken(depth.time) : depth.time)
            let point = head.act(found.point), normal = head.turn.act(found.normal)
            DispatchQueue.main.async { self.wall = (point, normal, depth.time) }
        }
    }

    private func look(at frame: CameraFrame) {
        let from = CACurrentMediaTime()
        // Nothing is pressed without staying on a button, so a finger may be recognised generously.
        lock.lock()
        let busy = holding, light = lighter
        lock.unlock()
        let head = pose(at: taken(frame.time))
        // In the dark Apple's hand tracking finds more in a lighter picture.
        let pixels = light > 2 ? darkroom.small(frame.pixels, light) ?? frame.pixels : frame.pixels
        let near = depth.flatMap { abs($0.time - frame.time) < 0.15 ? $0 : nil }
        // The head may have turned between the picture and the depth.
        let turned: simd_float3x3? = near.map { near in
            let back: simd_quatf = pose(at: inRoom ? taken(near.time) : near.time).turn.inverse
            return simd_float3x3(back * head.turn)
        }
        func measure(_ ray: Vec3) -> Float? {
            guard let near, let turned else { return nil }
            let toDepth = Rigid(rotation: near.toDepth.rotation * turned, shift: near.toDepth.shift)
            return near.exact ? Finger.distance(along: ray, in: near.map, lens: near.lens, toDepth: toDepth)
                : Finger.roughly(along: ray, in: near.map, lens: near.lens, turn: toDepth.rotation)
        }
        // Straight ahead of the camera, in metres.
        func metres(_ place: Vec2) -> Float? {
            guard let near, let turned else { return nil }
            let ray: Vec3 = turned * frame.lens.ray(place)
            guard let at = near.lens.project(near.toDepth.rotation * ray) else { return nil }
            return near.map.nearest(at, radius: 1)
        }
        let found = finder.look(at: pixels, eased: true, holding: busy) { hand, aspect in
            func place(_ p: Vec2) -> Vec2 { Vec2(p.x / aspect, p.y) }
            return Owner.mine(hand, guess: Owner.guess(hand, focal: frame.lens.focal.y), palm: metres(place((hand.middleBase + hand.wrist) / 2)), wrist: metres(place(hand.wrist)))
        }
        // Too dark for the camera: the LiDAR still feels the hand.
        var hand: FeltHand?, way: Vec3?
        if found == nil, light > 5, let near, near.exact || inRoom {
            lock.lock()
            let ready = latestWhole.flatMap { $0.time == near.time ? $0.map : nil }
            lock.unlock()
            let map = ready ?? near.map.whole(from: near.toDepth.shift, lens: near.lens)
            hand = feltPointer.follow(Feel.hands(in: map, lens: near.lens), near.time)
            if let hand { way = pose(at: inRoom ? taken(near.time) : near.time).turn.act(normalize(near.toDepth.rotation.transpose * near.lens.ray(hand.tip))) }
        }
        let others = finder.strangers
        let points = found?.pointing ?? false
        let distance = points ? [found!.tip, found!.inner].compactMap { measure(frame.lens.ray($0)) }.min() : nil
        let tip = way ?? found.map { head.turn.act(normalize(frame.lens.ray($0.tip))) }
        let grips = (found?.hands ?? []).filter(\.loose).map { hand -> Grip in
            let ray = frame.lens.ray(hand.place)
            // Between the fingers the LiDAR may see the room behind them.
            let near = ([hand.place] + hand.tips).compactMap { measure(frame.lens.ray($0)) }.min()
            return Grip(direction: head.turn.act(normalize(ray)), distance: near, firm: hand.closed, tight: hand.tight)
        }
        let fingers = (found?.hands ?? []).flatMap(\.tips).map { head.turn.act(normalize(frame.lens.ray($0))) }
        let opened: [Vec3] = (found?.hands ?? []).filter { !$0.closed }.map { head.turn.act(normalize(frame.lens.ray($0.place))) }
        let took = CACurrentMediaTime() - from
        lock.lock()
        handBusy = false
        if found != nil || hand != nil { handSeen = frame.time }
        lock.unlock()
        DispatchQueue.main.async {
            self.strangers = others
            self.openHands = opened
            self.felt = hand
            if hand != nil { self.felts += 1 }
            if !fingers.isEmpty { self.tips.goal = fingers; self.tips.t = CACurrentMediaTime() }
            self.handle(frame.time, tip: tip, points: points || hand != nil, distance: distance, grips: grips, open: !opened.isEmpty, head: head, took: took)
        }
    }

    // MARK: The finger, on the main thread

    func handle(_ t: Double, tip: Vec3?, points: Bool, distance: Float?, grips: [Grip] = [], open: Bool = false,
                head: Pose = Pose(), took: Double) {
        here = head.place
        looks += 1
        if let f = falling, t - f.t > 0.15 { // a flick has stopped by now, a hand that goes down has not
            if let tip {
                falling = nil
                if length(tip - f.from) < 0.22 { scroll(.down, f.at, t) }
            } else if t - f.t > 0.35 { falling = nil }
        }
        handTime += (took - handTime) * (looks == 1 ? 1 : 0.05)
        if plays {
            if let tip, points || t - fingerAt < 0.3, let aim = kick.update(t, direction: tip, head: head.turn, distance: distance) { fire(aim, t) }
        } else if paint(grips, open, t) { over = nil; fingerAt = t; quietUntil = t + 0.4; return
        } else if leaf(grips, open, t) { over = nil; fingerAt = t; quietUntil = t + 0.4; pulledAt = t; return
        } else if hold(grips, open, t) { over = nil; fingerAt = t; quietUntil = t + 0.6; return }
        guard let tip, points else {
            if let tip {
                let doubt = t - fingerAt <= 0.3 && aim?.points == true // one picture without a finger: the ring must not flicker
                aim = Pointer(direction: tip, progress: doubt ? aim!.progress : 0, points: doubt)
                // In a quick movement the finger is hard to recognise: a swipe goes on all the same.
                if swipe.moving { flick(steady.add(tip, t), head, t, onPage: false) }
            }
            if t - fingerAt > 0.3 {
                _ = press.update(t: t, target: nil, tip: Vec3(0, 0, -1), distance: nil)
                if !press.waits { // it may come back in a moment
                    if tip == nil { aim = nil; spent = nil }
                    over = nil
                    fingerDistance = nil
                }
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
        var window = false, page = false, lit: Vec2?
        for index in nearFirst {
            let pane = panes[index]
            guard let place = pane.quad.moved(by: -here).hit(direction) else { continue }
            window = true
            let kept = over.flatMap { $0.kind == pane.kind ? $0.element : nil }
            if let element = Panel.element(at: place, in: pane.look, kept: kept) {
                target = (pane.kind, element)
                page = pane.look.elements[element].hidden
                if page { lit = pane.kind.onPage(place) }
            }
            break // the window behind it is covered
        }
        flick(direction, head, t, onPage: page)
        if let at = spent, length(direction - at) > 0.045 { spent = nil }
        if swipe.moving || t < quietUntil || spent != nil { target = nil } // the finger is only passing, or a window has just changed under it
        if let felt, !felt.slim, felt.distance >= 0.55 { target = nil } // in the dark a knee looks like a hand
        if target != nil, let lit { Web.shared.hover(lit) }
        let action = target.flatMap { target in panes.first { $0.kind == target.kind }?.look.elements[target.element].action }
        let number = target.map { $0.kind.rawValue * 1000 + (page ? 999 : $0.element) } // a page is one thing, wherever the finger is
        // On a page the finger also rests before a flick, and after one: a tap there takes a little longer.
        let after = t - swipedAt
        let types = target?.kind == .keyboard
        if number != nil, number != lastKey { lastKey = nil }
        // Shorter than half a second, and the letter beside it gets written.
        press.holdTime = types ? (lastKey == nil ? 0.25 + Self.speeds[speed].seconds / 2 : 1) : Self.speeds[speed].seconds + (after < 1.5 ? 0.6 : page ? 0.15 : 0)
        if target == nil || over == nil || over! != target! { again = 0 }
        else if again > 0, action == .key(.erase) { press.holdTime = again > 1 ? 0.25 : 0.6 }
        if let felt { press.holdTime += felt.slim ? 0.2 : 0.5 } // the LiDAR's hand is only a rough one: be surer
        let result = press.update(t: t, target: number, tip: direction, distance: after < 1 || types ? nil : distance, repeats: action?.repeats ?? false, roams: page)
        if press.waits, over != nil { // the finger only trembles at the edge
        } else if let target, over == nil || over! != target {
            if !page, target.kind != .keyboard { Sounds.touch() }
            over = target
        } else if target == nil { over = nil }
        let calls = felt.map { $0.slim || $0.distance < 0.55 } ?? true // not every knee in the dark
        aim = Pointer(direction: direction, progress: max(result.progress, window || plays || !calls ? 0 : callMenu(direction, t)), points: true, ready: page && swipe.ready(t))
        if window || plays { empty = (direction, t) }
        if result.pressed, let action, let target {
            again += 1
            if result.way == .push { pushes += 1 } else { holds += 1 }
            Sounds.press()
            if glow?.kind == target.kind { glow?.flash = 1 }
            lookAt = 0
            run(action, on: target.kind, direction, t)
            if types { lastKey = number } else if page || quietUntil > t { spent = direction }
        }
    }

    /// Closed fingers pull the page along, like in the big headsets. The window itself is taken by its dots or with both hands.
    /// True while they are busy with it.
    private func leaf(_ all: [Grip], _ open: Bool, _ t: Double) -> Bool {
        guard held == nil, let pane = panes.first(where: { $0.kind.isPage }) else { letSheet(thrown: false); return false }
        let quad = pane.quad.moved(by: -here), firm = all.filter(\.firm)
        if var now = sheet {
            // The other hand has come, and really closes: now they hold the window. A hand at rest does not count.
            if all.contains(where: { $0.tight && length($0.direction - now.at) > 0.15 }) { letSheet(thrown: false); openAt = t; return false }
            guard let grip = all.min(by: { length($0.direction - now.at) < length($1.direction - now.at) }), length(grip.direction - now.at) < 0.4 else {
                let gone: Bool = open && opened(near: now.at)
                if t - now.seen > (gone ? 0.06 : 0.3) { letSheet(thrown: true); openAt = t }
                return now.pull.moves
            }
            now.at = grip.direction
            now.seen = t
            let before = now.pull.moves
            if !before, !grip.firm { sheet = nil; return false } // it only looked closed for a moment
            if let place = quad.reach(grip.direction), let by = now.pull.update(grip.direction, place: pane.kind.partOfPage(place), t) {
                if !before {
                    pulls += 1
                    swipe = Swipe()
                    falling = nil
                    lock.lock()
                    holding = true
                    lock.unlock()
                    Sounds.touch()
                    Web.shared.grab(now.pull.start)
                }
                Web.shared.pull(by)
            }
            sheet = now
            if now.pull.moves { aim = Pointer(direction: grip.direction, progress: 0, points: true, ready: true) }
            return now.pull.moves // until the hand moves, a finger that only looks closed may go on pressing
        }
        let presses = aim?.points == true && (aim?.progress ?? 0) > 0.2 // a button is being pressed: be quite sure
        guard firm.count == 1, let grip = firm.first, closedTimes >= (presses ? 4 : 1), t - openAt < 1.5, handleAt(grip.direction) == nil,
              let front = nearFirst.first(where: { panes[$0].quad.moved(by: -here).hit(grip.direction) != nil }), panes[front].kind == pane.kind,
              let place = quad.hit(grip.direction).flatMap({ pane.kind.onPage($0) }) else { return false }
        sheet = (Pull(grip.direction, at: place), grip.direction, t)
        return false
    }

    /// thrown: the page glides on.
    private func letSheet(thrown: Bool) {
        guard let now = sheet else { return }
        sheet = nil
        guard now.pull.moves else { return }
        lock.lock()
        holding = held != nil
        lock.unlock()
        Web.shared.drop(thrown ? now.pull.speed : Vec2(repeating: 0))
    }

    private var pullsPage: Bool { sheet?.pull.moves == true }
    private var pulledAt = -Double.infinity

    /// A flick over a page scrolls it.
    private func flick(_ direction: Vec3, _ head: Pose, _ t: Double, onPage: Bool) {
        // Hands move quickly while you write, too.
        // A swipe that nobody goes on with would keep every button from being pressed.
        // The hand that goes back for the next pull is no swipe either.
        guard !isOpen(.keyboard), t - pulledAt > 1, let pane = panes.first(where: { $0.kind.isPage }) else { swipe = Swipe(); return }
        guard !isOpen(.call) || panes.first(where: { $0.kind == .call })?.quad.moved(by: -here).hit(direction) == nil else { swipe = Swipe(); return }
        let right = normalize(pane.quad.right), up = -normalize(pane.quad.down), seen = head.turn.inverse.act(direction)
        let place = Vec2(dot(direction, right), dot(direction, up)), view = Vec2(seen.x, seen.y) / max(0.2, -seen.z)
        guard let way = swipe.update(t, place: place, view: view, onPage: onPage) else { return }
        swipedAt = t
        let at = pane.quad.moved(by: -here).hit(direction).flatMap { pane.kind.onPage($0) } ?? Vec2(0.5, 0.5)
        if way == .down { falling = (t, direction, at) } else { scroll(way, at, t) }
    }

    private func scroll(_ way: Swipe.Way, _ at: Vec2, _ t: Double) {
        swipes += 1
        swipedAt = t
        Sounds.touch()
        Web.shared.swipe(way, at: at)
    }

    // MARK: Drawing in the air

    /// The hand that was here has opened. The other one may be open all the time.
    private func opened(near place: Vec3) -> Bool { openHands.isEmpty || openHands.contains { length($0 - place) < 0.4 } }

    /// While the paint box is open, closed fingers are the pen (or the hand, or the rubber). True while they are busy with it.
    private func paint(_ all: [Grip], _ open: Bool, _ t: Double) -> Bool {
        guard isOpen(.paint), held == nil, !pullsPage else { if pen != nil { putDown(opened: false) }; return false }
        if var now = pen {
            guard let grip = all.min(by: { length($0.direction - now.direction) < length($1.direction - now.direction) }), length(grip.direction - now.direction) < 0.5 else {
                let gone: Bool = open && opened(near: now.direction)
                if t - now.seen > (gone ? 0.06 : 0.3) { putDown(opened: gone); openAt = t }
                return true
            }
            let dt = Float(min(0.1, max(0.004, t - now.at)))
            // One wild distance is no reason to leap.
            if let away = grip.distance {
                let part: Float = 1 - exp(-dt / 0.07), step: Float = max(-0.12, min(0.12, away - now.away))
                now.away += step * part
            }
            now.seen = t
            now.at = t
            now.direction = grip.direction
            pen = now
            let p = here + grip.direction * now.away
            switch tool {
            case 0: sketch.draw(p, t)
            case 1: sketch.carry(p, t)
            default: if sketch.rub(p, from: here) { Sounds.touch(); lookAt = 0 }
            }
            aim = Pointer(direction: grip.direction, progress: 0, points: true)
            return true
        }
        guard let grip = all.first(where: \.firm), t - openAt < 1.5, handleAt(grip.direction) == nil,
              !panes.contains(where: { $0.kind != .voice && $0.quad.moved(by: -here).scaled(1.12).hit(grip.direction) != nil }) else { penTimes = 0; return false }
        penTimes += 1
        guard penTimes >= 2 else { return true }
        penTimes = 0
        let away = grip.distance ?? 0.5, p = here + grip.direction * away
        if tool == 1, !sketch.take(p, from: here, t) { return true }
        pen = (t, away, t, grip.direction)
        if tool == 0 { sketch.draw(p, t) }
        Sounds.touch()
        return true
    }

    private func putDown(opened: Bool) {
        pen = nil
        if tool == 0 { sketch.lift(colour: ink, half: Sketch.widths[thick], falls: falls, opened: opened) }
        if tool == 1 { sketch.release(falls: falls) }
        lookAt = 0
        if easel == nil, inRoom, let line = sketch.lines.last {
            var m = matrix_identity_float4x4
            m.columns.3 = SIMD4(line.place, 1)
            easel = room.pin(m)
        }
    }

    struct Thread {
        let id: Int // 0: it is being drawn
        let points: [Vec3], place: simd_float4x4
        let colour: Vec3, half: Float, away: Float
    }

    /// All lines, seen from the head, the farthest first.
    func threads(_ head: Pose) -> [Thread] {
        guard !sketch.isEmpty else { return [] }
        let back = simd_float4x4(head.turn.inverse)
        func seen(_ id: Int, _ points: [Vec3], _ turn: simd_quatf, _ at: Vec3, _ colour: Int, _ half: Float) -> Thread {
            var m = simd_float4x4(turn)
            m.columns.3 = SIMD4(at - head.place, 1)
            let c = Self.inks[colour % Self.inks.count].colour
            let red = Float(c >> 16 & 255), green = Float(c >> 8 & 255), blue = Float(c & 255)
            let rgb = Vec3(red, green, blue) / 255
            return Thread(id: id, points: points, place: back * m, colour: rgb, half: half, away: length(at - head.place))
        }
        var all = sketch.lines.map { seen($0.id, $0.points, $0.turn, $0.place, $0.colour, $0.half) }.sorted { $0.away > $1.away }
        if let first = sketch.live.first {
            all.append(seen(0, sketch.live.map { $0 - first }, simd_quatf(ix: 0, iy: 0, iz: 0, r: 1), first, ink, Sketch.widths[thick]))
        }
        return all
    }

    private func letFall(_ dt: Double, _ now: Double) {
        if sketch.floor == nil { sketch.floor = here.y - 1.5 }
        // What the LiDAR takes for a level plane far below the eyes is the floor. The lowest one: a table is higher.
        if let wall, now - wall.t < 1, wall.normal.y > 0.95, wall.point.y < here.y - 0.7, let old = sketch.floor {
            if wall.point.y < old + 0.12 { sketch.floor = old + (wall.point.y - old) * 0.2 }
        }
        let side = wall.flatMap { now - $0.t < 5 && abs($0.normal.y) < 0.35 ? Plane(point: $0.point, normal: $0.normal) : nil }
        sketch.update(dt, wall: night < 0.5 ? side : nil)
        let knock = sketch.hit()
        if knock > 0.6, now - penKnock > 0.12 { penKnock = now; Sounds.touch() }
    }

    private static let sketchFile = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("sketch.json")

    /// What reminds the room of the drawing: a place to find it again, and its version, so that it is saved when it changes.
    private var drawing: Kept? {
        guard let easel, !sketch.lines.isEmpty else { return nil }
        return Kept(kind: Kind.paint.rawValue, anchor: easel, numbers: [Float(sketch.version)] + [Float](repeating: 0, count: 8))
    }

    private func saveDrawing() {
        guard let easel, !sketch.lines.isEmpty, let m = room.transform(easel), let data = sketch.saved(from: m) else { return }
        try? data.write(to: Self.sketchFile, options: .atomic)
    }

    // MARK: The shooting gallery

    var plays: Bool { gallery.runs }

    private func play(_ t: Double) {
        letGoOfAll()
        let ahead = pose(at: t).turn.act(Vec3(0, 0, -1))
        kick = Kick()
        Sounds.loadPistol()
        gallery.begin(t, ahead: atan2(-ahead.x, -ahead.z), seed: UInt64.random(in: 1...UInt64.max))
    }

    private func fire(_ direction: Vec3, _ t: Double) {
        guard !panes.contains(where: { $0.kind != .voice && $0.quad.moved(by: -here).hit(direction) != nil }) else { return } // that is a window
        kicks += 1
        flash = (direction, CACurrentMediaTime()) // not when it was seen: that is already a moment ago
        Sounds.shot()
        // Your own hand is in the way of the depth picture: only the plane of the wall tells how far it goes on.
        let behind = wall.flatMap { wall in t - wall.t < 4 ? Plane(point: wall.point, normal: wall.normal).away(from: here, along: direction) : nil }
        if gallery.shoot(t, eye: here, direction, wall: behind.flatMap { $0 < 6 ? $0 : nil }) > 0 { Sounds.hit() }
        lookAt = 0
    }

    /// How far a target may stand in this direction. nil: a window hangs there.
    private func space(_ direction: Vec3, _ head: Pose) -> Float? {
        if panes.contains(where: { $0.kind != .voice && $0.quad.moved(by: -head.place).scaled(1.2).hit(direction) != nil }) { return nil }
        let ray = head.turn.inverse.act(direction)
        guard let depth, let place = depth.lens.project(ray), let metres = depth.map.nearest(place, radius: 2), metres > 0.8 else { return 2.7 }
        return metres * length(ray) / max(0.2, -ray.z)
    }

    /// Everything of the gallery for the shader, seen from the head: see Shader.shots.
    func marks(_ now: Double, _ head: Pose) -> [SIMD4<Float>] {
        guard plays || now - flash.t < 0.3 else { return [] }
        let back = head.turn.inverse
        var found: [(away: Float, middle: SIMD4<Float>, how: SIMD4<Float>)] = []
        for target in gallery.targets {
            let p = back.act(target.centre(now) - head.place), broken = target.hitAt.map { Float(min(1, max(0.001, (now - $0) / 0.6))) } ?? 0
            found.append((length(p), SIMD4(p, target.size(now)), SIMD4(target.gold ? 1 : 0, broken, 0, 1)))
        }
        for hole in gallery.holes where night < 0.5 { // over the lake there is no wall
            let p = back.act(hole.place - head.place)
            found.append((length(p), SIMD4(p, 0.06), SIMD4(Float((hole.t * 7).truncatingRemainder(dividingBy: 1)), 0, 1, Float(min(1, max(0, (8 - (now - hole.t)) / 2))))))
        }
        found.sort { $0.away < $1.away }
        let d = back.act(flash.direction), ahead = max(0.1, -d.z)
        let strength: Float = d.z < -0.1 ? Float(max(0, 1 - (now - flash.t) / 0.11)) : 0
        let x: Float = d.x / ahead, y: Float = d.y / ahead
        var all: [SIMD4<Float>] = [SIMD4<Float>(x, y, strength, Float(found.count))]
        for one in found { all.append(one.middle); all.append(one.how) }
        return all
    }

    private var nearFirst: [Int] {
        let head = pose(at: CACurrentMediaTime()) // what a wall hides must not be pressed or taken through it
        let seen = panes.indices.filter { panes[$0].kind != .voice && !hidden(panes[$0].quad, head) }
        return seen.sorted { length(panes[$0].quad.centre - here) < length(panes[$1].quad.centre - here) }
    }

    /// Pointing at nothing for a moment brings the menu, wherever you are. Returns how far the ring is.
    private func callMenu(_ direction: Vec3, _ t: Double) -> Float {
        if length(direction - empty.at) > 0.08 || t - emptySeen > 0.3 { empty = (direction, t) }
        emptySeen = t
        let part = (t - empty.since - 0.5) / 1.0
        guard part >= 1 else { return Float(max(0, part)) }
        empty.since = t + 3
        Sounds.press()
        if scan != nil { endScan(shows: true); return 0 }
        if let index = panes.firstIndex(where: { $0.kind == .menu }) {
            put(index, place(for: .menu))
            panes[index].bornAt = CACurrentMediaTime()
        } else { open(.menu) }
        return 0
    }

    /// A closed hand takes the window, like a tablet; at a wall it sticks to it. True while a hand holds one.
    private func hold(_ all: [Grip], _ open: Bool, _ t: Double) -> Bool {
        var grips = held == nil ? all.filter(\.firm) : all
        // Only the other hand is seen: the window must not leap over to it.
        if let h = held, h.hands == 1, grips.count == 1, length(grips[0].direction - h.at) > 0.5 { grips = [] }
        if open { openAt = t }
        looseTimes = all.isEmpty ? 0 : looseTimes + 1
        closedTimes = grips.isEmpty ? 0 : closedTimes + 1
        if var h = held, let index = panes.firstIndex(where: { $0.kind == h.kind }) {
            if grips.isEmpty {
                let gone: Bool = open && opened(near: h.at)
                if t - h.seen > (gone ? 0.12 : 0.5) {
                    // The opening fingers pull the window along: back to where it was just before.
                    if gone, let calm = h.past.last(where: { h.seen - $0.t >= 0.1 }), calm.docked == h.docked,
                       length(normalize(calm.goal.centre - here) - normalize(panes[index].goal.centre - here)) < 0.05 { panes[index].goal = calm.goal }
                    letGo(index, h.docked)
                }
                return true
            }
            h.seen = t
            h.at = grips[0].direction
            if panes[index].anchor != nil { // it was put elsewhere meanwhile, by a word or a call: go on from there
                loosen(index)
                h.grab = Grab(grips, window: panes[index].goal.moved(by: -here))
                h.hands = grips.count
            }
            // The second hand is often not seen for a moment: wait for it, or the size would jump.
            if grips.count >= h.hands { h.all = t } else if t - h.all < 0.2 { held = h; return true }
            if grips.count != h.hands {
                h.grab = Grab(grips, window: panes[index].quad.moved(by: -here))
                h.hands = grips.count
            }
            let next = h.grab.update(grips, t)
            var quad = Quad.facing(next.direction, distance: next.distance, width: next.width, aspect: h.kind.aspect)
            var docked = false
            if night < 0.5, let wall, t - wall.t < 2, abs(wall.normal.y) < 0.35,
               let away = Plane(point: wall.point, normal: wall.normal).away(from: here, along: next.direction), next.distance > away - (h.docked ? 0.65 : 0.45) {
                quad = .flat(at: next.direction * away + wall.normal * 0.02, normal: wall.normal,
                             width: next.width * away / next.distance, aspect: h.kind.aspect, fallbackUp: Vec3(0, 0, -1))
                docked = true
            }
            panes[index].goal = quad.moved(by: here)
            panes[index].locked = docked
            if docked != h.docked { lookAt = 0; if docked { Sounds.press() } else { Sounds.touch() } }
            h.docked = docked
            h.past.append((t: t, goal: panes[index].goal, docked: docked))
            h.past.removeAll { t - $0.t > 0.3 }
            held = h
            aim = Pointer(direction: grips[0].direction, progress: 0, points: true)
            return true
        }
        if held != nil { letGoOfAll() } // its window is closed
        // At a dot nearly closed fingers are enough, wherever they come from. Elsewhere the hand must have been open just before.
        // While the finger is on a button the thumb is often near it: that is no grip, unless it is right at the dot.
        let atDot = looseTimes >= 3 ? all.first { grip in handleAt(grip.direction, within: grip.firm || over == nil ? 0.13 : 0.06) != nil } : nil
        let first = atDot.map { [$0] } ?? grips
        let presses = aim?.points == true && (aim?.progress ?? 0) > 0.2
        guard atDot != nil || (sheet == nil && closedTimes >= (presses ? 5 : 2) && t - openAt < 1.5), let grip = first.first,
              let index = (atDot == nil ? nil : handleAt(grip.direction)) ?? nearFirst.first(where: { panes[$0].quad.moved(by: -here).scaled(1.15).hit(grip.direction) != nil }) else { return false }
        loosen(index)
        panes[index].goal = panes[index].quad // from where you see it
        if let m = moving, m.kind != panes[index].kind, let other = panes.firstIndex(where: { $0.kind == m.kind }) { settle(other) }
        moving = nil
        lookAt = 0
        held = (panes[index].kind, Grab(first, window: panes[index].quad.moved(by: -here)), first.count, t, false, t, [], grip.direction)
        lock.lock()
        holding = true
        lock.unlock()
        Sounds.touch()
        return true
    }

    /// The window whose dot is in this direction.
    private func handleAt(_ direction: Vec3, within: Float = 0.13) -> Int? {
        var best: (index: Int, off: Float)?
        for index in nearFirst where panes[index].kind != .keyboard {
            let quad = panes[index].quad.moved(by: -here)
            // On the page itself closed fingers pull the page: there only the dot itself takes the window.
            let most: Float = panes[index].kind.isPage && quad.hit(direction) != nil ? min(within, 0.05) : within
            for dot in quad.handles {
                let off = length(normalize(dot) - direction)
                if off < (best?.off ?? most) { best = (index, off) }
            }
        }
        return best?.index
    }

    /// The dots on the fingers say it all: no ring is needed.
    var onlyTips: Bool { !tips.shown.isEmpty && (held != nil || pullsPage || aim?.points != true) }

    private func lightDots(_ dt: Double) {
        if CACurrentMediaTime() - tips.t > 0.3 { tips.goal = [] }
        if tips.shown.count != tips.goal.count { tips.shown = tips.goal }
        let quick = Float(1 - exp(-dt / 0.022)), slow = Float(1 - exp(-dt / 0.07))
        for i in tips.shown.indices { tips.shown[i] = normalize(tips.shown[i] + (tips.goal[i] - tips.shown[i]) * quick) }
        for pane in panes {
            let dots = pane.quad.moved(by: -here).handles
            var now = lit[pane.kind] ?? SIMD4<Float>(repeating: 0)
            for i in 0..<4 {
                let way = normalize(dots[i])
                let near = tips.shown.contains { length(way - $0) < 0.16 }
                let goal: Float = held?.kind == pane.kind ? 2 : near ? 1 : 0
                now[i] += (goal - now[i]) * slow
            }
            lit[pane.kind] = now
        }
    }

    /// The dots beside the windows and on your fingers for the shader, seen from the head: see Shader.dots.
    func dots(_ head: Pose, _ parallax: (Float) -> Float) -> [SIMD4<Float>] {
        guard !plays else { return [] }
        let back = head.turn.inverse, blue = Vec3(0.25, 0.7, 1), white = Vec3(1, 1, 1)
        var list: [SIMD4<Float>] = []
        func add(_ way: Vec3, _ radius: Float, _ shift: Float, _ colour: Vec3, _ clear: Float) {
            let p = back.act(way)
            guard p.z < -0.1 else { return }
            list.append(SIMD4(p.x / -p.z, p.y / -p.z, radius, shift))
            list.append(SIMD4(colour, clear))
        }
        for pane in panes where pane.kind != .voice && pane.kind != .keyboard && !hidden(pane.quad, head) {
            let quad = pane.quad.moved(by: -head.place), away = length(quad.centre), lights = lit[pane.kind] ?? SIMD4<Float>(repeating: 0)
            let closer = panes.filter { $0.kind != pane.kind && $0.kind != .voice }.map { $0.quad.moved(by: -head.place) }.filter { length($0.centre) < away - 0.02 }
            for (i, dot) in quad.handles.enumerated() where !closer.contains(where: { $0.hit(dot) != nil }) {
                let near = min(1, lights[i]), taken = max(0, lights[i] - 1)
                add(dot, 0.009 + 0.009 * near + 0.003 * taken, parallax(length(dot)), white + (blue - white) * taken, 0.5 + 0.5 * near)
            }
        }
        let aside = aim?.points == true && held == nil && !pullsPage && !tips.shown.contains { handleAt($0) != nil } // pointing: the ring is enough
        if !aside { for way in tips.shown { add(way, held == nil ? 0.011 : 0.014, 0, held == nil ? white : blue, 0.95) } }
        return list.isEmpty ? [] : [SIMD4(Float(list.count / 2), 0, 0, 0)] + list
    }

    /// The windows are about to go elsewhere: no hand holds one any more.
    private func letGoOfAll() {
        letSheet(thrown: false)
        moving = nil
        held = nil
        lock.lock()
        holding = false
        lock.unlock()
        for index in panes.indices { settle(index) } // or the room would forget the one that was in the hand
    }

    private func letGo(_ index: Int, _ docked: Bool) {
        held = nil
        lock.lock()
        holding = false
        lock.unlock()
        panes[index].locked = docked
        lookAt = 0
        settle(index)
        Sounds.press()
        if inRoom, !docked { teach("hintStays", 3, "Окно останется здесь, даже если уйдёшь") }
    }

    // MARK: Places in the room

    /// The numbers of all places have changed, you and the room have not: everything stays where you see it.
    private func recounted(_ m: simd_float4x4) {
        if scan != nil { endScan(quiet: true); wantsScan = true } // it goes on with the new numbers
        letGoOfAll()
        func act(_ p: Vec3) -> Vec3 { let q: SIMD4<Float> = m * SIMD4<Float>(p, 1); return Vec3(q.x, q.y, q.z) }
        for index in panes.indices {
            loosen(index)
            panes[index].quad = panes[index].quad.act(m)
            panes[index].goal = panes[index].goal.act(m)
            settle(index)
        }
        if let easel { room.unpin(easel) }
        easel = nil
        sketch.recount(m)
        if let line = sketch.lines.last {
            var place = matrix_identity_float4x4
            place.columns.3 = SIMD4(line.place, 1)
            easel = room.pin(place)
        }
        if let film = cinema { cinema = (film.goal.act(m), film.locked, film.around) }
        aroundFrom = act(aroundFrom)
        here = act(here)
        wall = nil
    }

    private func put(_ index: Int, _ quad: Quad, locked: Bool = false) {
        if moving?.kind == panes[index].kind { moving = nil }
        loosen(index)
        panes[index].goal = quad
        panes[index].locked = locked
        settle(index)
    }

    /// From now on ARKit keeps this window where it is.
    private func settle(_ index: Int) {
        guard inRoom, panes[index].anchor == nil, panes[index].kind != .voice else { return }
        let centre = panes[index].goal.centre
        var m = matrix_identity_float4x4
        m.columns.3 = SIMD4(centre, 1)
        panes[index].anchor = room.pin(m)
        panes[index].local = panes[index].goal.moved(by: -centre)
    }

    private func loosen(_ index: Int) {
        if let id = panes[index].anchor { room.unpin(id) }
        panes[index].anchor = nil
        panes[index].local = nil
    }

    private var kept: [Kept] {
        (drawing.map { [$0] } ?? []) + ((scan?.aside ?? []) + panes).compactMap { pane in
            guard !Self.passing.contains(pane.kind), let id = pane.anchor, let q = pane.local else { return nil }
            return Kept(kind: pane.kind.rawValue, anchor: id, numbers: [q.corner, q.right, q.down].flatMap { [$0.x, $0.y, $0.z] },
                        site: pane.kind.isPage ? Web.shared.site.rawValue : nil)
        }
    }

    /// The room is found again: the windows from the last time are where they were, and those you have opened meanwhile stay where you see them.
    private func bringBack(_ list: [Kept], _ change: simd_float4x4) {
        recounted(change)
        for one in list {
            guard let kind = Kind(rawValue: one.kind), let quad = one.quad else { continue }
            if kind == .paint { // not a window: the drawing itself
                guard let m = room.transform(one.anchor), let data = try? Data(contentsOf: Self.sketchFile) else { room.unpin(one.anchor); continue }
                sketch.bringBack(data, to: m)
                if let easel, easel != one.anchor { room.unpin(easel) }
                easel = one.anchor
                continue
            }
            // The one you have opened just now wins, and there is only one page.
            if panes.contains(where: { $0.kind == kind || kind.isPage && $0.kind.isPage }) { room.unpin(one.anchor); continue }
            if kind.isPage {
                let site = one.site.flatMap { Site(rawValue: $0) } ?? (kind == .web ? Site.youtube : Web.shared.site)
                if site.kind == kind { Web.shared.go(site) }
                guard Web.shared.site.kind == kind else { room.unpin(one.anchor); continue }
            }
            guard let m = room.transform(one.anchor) else { open(kind); continue } // its place is lost: next to you
            var pane = Pane(kind, quad.act(m), look(kind))
            pane.anchor = one.anchor
            pane.local = quad
            panes.append(pane)
            if kind.isPage { Web.shared.wake() }
        }
        if !list.isEmpty { Sounds.press() }
    }

    /// A wall between you and the window: then it cannot be seen.
    func hidden(_ quad: Quad, _ head: Pose) -> Bool {
        guard inRoom, night < 0.5, let depth else { return false } // the lake has no walls
        let p = head.turn.inverse.act(quad.centre - head.place)
        guard -p.z > 1.8, let place = depth.lens.project(p), let metres = depth.map.nearest(place, radius: 2) else { return false }
        return metres > 0.8 && -p.z - metres > 0.6 // nearer: that is your own hand
    }

    private func drag(_ direction: Vec3, _ t: Double) {
        guard var m = moving, let index = panes.firstIndex(where: { $0.kind == m.kind }) else { moving = nil; return }
        let old = panes[index].goal.moved(by: -here)
        let to = carried(m.aim, from: m.from, to: direction)
        panes[index].goal = Quad.facing(to, distance: length(old.centre), width: length(old.right), aspect: m.kind.aspect).moved(by: here)
        if length(direction - m.stillAt) > 0.045 {
            m.moved = m.moved || length(direction - m.stillAt) > 0.045
            m.stillAt = direction
            m.stillFrom = t
        }
        // Still for a moment: it stays there.
        let wait = m.moved ? 0.9 : 3.0
        let part = min(1, (t - m.stillFrom) / wait)
        aim = Pointer(direction: direction, progress: m.moved ? Float(part) : 0, points: true)
        moving = m
        if part >= 1 { moving = nil; lookAt = 0; settle(index); Sounds.press() }
    }

    private func run(_ action: Action, on kind: Kind, _ direction: Vec3, _ t: Double) {
        let index = panes.firstIndex { $0.kind == kind }
        switch action {
        case .open, .site, .close, .gather, .phone, .hang, .compose, .telegram: quietUntil = t + 0.8
        case .cinema: quietUntil = t + 1.5 // the screen grows under the resting finger
        default: break
        }
        switch action {
        case .open(.keyboard): if isOpen(.keyboard), !toChat { close(.keyboard) } else { openKeyboard(chat: false) }
        case .open(let wanted): toggle(wanted)
        case .friend, .quick, .compose, .dictate, .send, .snap, .older, .newer, .telegram, .phone, .hang, .mute, .reveal, .other: social(action, t)
        case .tool(let wanted): tool = wanted
        case .ink(let wanted): ink = wanted; tool = 0
        case .thick: thick = (thick + 1) % Sketch.widths.count
        case .falling: falls.toggle(); sketch.gravity(falls)
        case .undo: sketch.undo()
        case .wipe: sketch.clear()
        case .lumix(let order): monitor.order(order)
        case .site(let site):
            if isOpen(.sites) { close(.sites) }
            if Web.shared.site == site, panes.contains(where: { $0.kind == site.kind }) { close(site.kind); return }
            let other: Kind = site.kind == .web ? .phone : .web // there is only one page
            if panes.contains(where: { $0.kind == other }) { close(other) }
            Web.shared.go(site)
            if !panes.contains(where: { $0.kind == site.kind }) { open(site.kind) }
        case .close: close(kind)
        case .gather: gather()
        case .move:
            guard let index else { return }
            loosen(index)
            panes[index].locked = false
            let centre = normalize(panes[index].quad.centre - here)
            moving = (kind, direction, centre, direction, t, false)
        case .wall:
            guard let index, let wall, t - wall.t < 3 else { Sounds.refuse(); return }
            let old = panes[index].goal.moved(by: -here), aim = normalize(old.centre)
            let ahead = pose(at: t).turn.act(Vec3(0, 1, 0)) // which way is up on the ceiling or on a table
            // Straight behind the window, or else where you look.
            let centre = Plane(point: wall.point, normal: wall.normal).away(from: here, along: aim).map { aim * $0 } ?? wall.point - here
            let quad = Quad.flat(at: centre + wall.normal * 0.02, normal: wall.normal,
                                 width: length(old.right) / length(old.centre) * length(centre), aspect: kind.aspect, fallbackUp: ahead)
            put(index, quad.moved(by: here), locked: true)
        case .smaller, .bigger:
            guard let index else { return }
            let quad = panes[index].goal, now = length(quad.right) / length(quad.centre - here)
            // Close to it, it may already look bigger than that: plus never makes it smaller.
            let next = action == .bigger ? max(now, min(1.6, now * 1.12)) : min(now, max(0.25, now / 1.12))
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
            UserDefaults.standard.set(speed, forKey: "speed")
        case .colours: colours.toggle()
        case .around:
            setAround((around + 1) % (hasLidar ? 3 : 2), t) // without the depth you would not see your hands
        case .cinema: if cinema == nil { startCinema() } else { endCinema() }
        case .night:
            setNight(nightMode.next(lidar: hasLidar, room: inRoom).rawValue)
        case .voice:
            guard Voice.allowed else { tell("Разреши микрофон: Настройки → VR Vision", 5); return }
            listens.toggle()
            UserDefaults.standard.set(listens, forKey: "voice")
            if listens { if !inCall { voice.start() } } else { voice.stop(); ear = Ear(); waits = false }
        case .scan: if scan == nil { startScan() } else { endScan(shows: true) }
        case .model: models.toggle()
        case .spin: spins.toggle()
        case .shoot: if plays { gallery.stop(); keepBest() } else { play(t) }
        case .photo: photoAt = photoAt == nil ? t + 3 : nil
        case .film:
            if filmFrom == nil { recorder.start(); filmFrom = t; saving = nil } else { recorder.stop(); filmFrom = nil; saving = "Сохраняю…" }
        case .larger:
            size = (size + 1) % Self.sizes.count
            UserDefaults.standard.set(size, forKey: "size")
        case .web(let what): Web.shared.run(what)
        case .touch:
            guard let index, let place = panes[index].quad.moved(by: -here).hit(direction), let at = kind.onPage(place) else { return }
            Web.shared.touch(at)
        case .key(let key): write(key, t)
        }
    }

    private func write(_ key: Key, _ t: Double) {
        let latin = keyboard.isLatin, text = keyboard.press(key)
        if keyboard.isLatin != latin { UserDefaults.standard.set(!latin, forKey: "latin") }
        fieldAt = t
        if toChat {
            lookAt = 0
            switch key {
            case .erase: if !draft.isEmpty { draft.removeLast() }
            case .enter: sendDraft()
            case .hide: close(.keyboard); quietUntil = t + 0.8
            default: if let text { draft += text }
            }
            return
        }
        switch key {
        case .erase: Web.shared.erase()
        case .enter, .hide:
            let search = field?.search == true
            if key == .enter { Web.shared.enter() }
            if key == .hide || search { close(.keyboard); quietUntil = t + 0.8 }
        default: if let text { Web.shared.write(text) }
        }
    }

    private func setAround(_ next: Int, _ t: Double) {
        around = next
        aroundFrom = pose(at: t).place
        guard cinema != nil else { return }
        cinema!.around = next
        if hasLidar, next != 2 { endCinema() } // the walls are back, and would hide the big screen
    }

    private func setNight(_ next: Int) {
        if LowLight.Mode(rawValue: next) == .memory, !inRoom, talk != .no { reply("Сначала закончи звонок"); return }
        nightMode = LowLight.Mode(rawValue: next) ?? .auto
        UserDefaults.standard.set(next, forKey: "night")
        nightCamera()
        if nightMode == .memory, !inRoom { toRoom(scan: !Recall.exists); return }
        if nightMode == .memory { tell(recall.worth ? "Память: комната в своих цветах" : Recall.exists ? "Комнату помню, но ещё не узнала: включи свет и осмотрись" : "Память пуста: включи свет и нажми «Скан» в меню", 6) }
    }

    // MARK: The scan

    /// Only ARKit knows where you stand, and it cannot share the wide camera: leave, and come back in the room.
    private func toRoom(scan: Bool) {
        guard Room.works, !leaving else { return }
        if talk != .no { reply("Сначала закончи звонок"); return }
        leaving = true
        UserDefaults.standard.set(true, forKey: "inRoom")
        UserDefaults.standard.set(scan, forKey: "scanNext")
        tell("Перехожу в режим комнаты, пара секунд", 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.onRoom?() }
    }

    /// All windows step aside, and what is not remembered yet is blue: walk until nothing is.
    private func startScan() {
        guard hasLidar, Room.works else { reply("Для скана нужен лидар"); return }
        guard inRoom else { toRoom(scan: true); return }
        guard scan == nil else { return }
        for kind in [Kind.game, .binoculars, .keyboard, .camera] where isOpen(kind) { close(kind) }
        endCinema()
        letGoOfAll()
        around = 0
        colours = false
        let now = CACurrentMediaTime(), aside = panes.filter { $0.kind != .voice }
        panes.removeAll { $0.kind != .voice }
        if aside.contains(where: { $0.kind.isPage }) { Web.shared.pause() }
        scan = (now, aside, 0)
        recall.listen()
        glow = nil
        quietUntil = now + 1.5
    }

    /// shows: how the flat looks now, as a little model.
    private func endScan(shows: Bool = false, quiet: Bool = false) {
        guard let done = scan else { return }
        scan = nil
        let now = CACurrentMediaTime()
        var back: [Pane] = []
        for var pane in done.aside {
            if panes.contains(where: { $0.kind == pane.kind || pane.kind.isPage && $0.kind.isPage }) { if let id = pane.anchor { room.unpin(id) }; continue }
            pane.bornAt = now
            back.append(pane)
        }
        panes = back + panes
        if back.contains(where: { $0.kind.isPage }) { Web.shared.wake() }
        if !panes.contains(where: { $0.kind != .voice }) { open(.menu) }
        quietUntil = now + 1
        if quiet { return }
        let worth = recall.worth
        room.save(kept, again: true, memory: worth, scanned: true)
        tell(worth ? "Запомнила! Выключи свет, и я сама покажу комнату" : "Запомнила мало: походи при свете подольше", 6)
        if shows, worth, !isOpen(.plan) { flatAt = -.infinity; open(.plan) }
    }

    // MARK: The flat from above

    /// Asks for a new model now and then while its window is open.
    private func survey(_ now: Double, _ dt: Double) {
        guard isOpen(.plan) else { if flat != nil, now - flatAt > 60 { flat = nil; flatMetres = -1 }; return } // it takes some megabytes
        if spins, models { spun += Float(min(0.1, dt)) * 0.3 }
        guard !flatBusy, now - flatAt > 4 else { return }
        flatAt = now
        let metres = recall.state.metres
        guard metres != flatMetres else { return }
        flatBusy = true
        recall.model { [weak self] made in
            guard let self else { return }
            self.flatBusy = false
            self.lookAt = 0
            guard let made else { self.flat = nil; return }
            self.flatMetres = metres
            self.flat = ((self.flat?.number ?? 0) + 1, made.plan, made.specks)
        }
    }

    /// Where you are in the flat, if she is sure of it.
    private var spot: Pose? {
        let state = recall.state
        return inRoom && (state.sure || state.found) ? pose(at: CACurrentMediaTime()) : nil
    }

    struct Model {
        let number: Int, specks: [Speck], figure: [Speck]
        let place: simd_float4x4 // from the room into the view
        let grain: Float         // how big one piece is
        let shown: Float
    }

    /// The little flat floats before its window, leaning towards you.
    func model(_ now: Double, _ head: Pose) -> Model? {
        guard models, let flat, let pane = panes.first(where: { $0.kind == .plan }) else { return nil }
        let size = flat.plan.size, long = length(size)
        guard long > 0.5 else { return nil }
        let quad = pane.quad, right = normalize(quad.right), up = -normalize(quad.down), out = cross(right, up)
        let box = Chart.box, whole = Kind.plan.size
        let middle: Vec3 = quad.corner + quad.right * Float(box.midX / whole.width) + quad.down * Float(box.midY / whole.height)
        let age = Float(min(1, max(0, (now - pane.bornAt) / 0.8))), soft = 1 - (1 - age) * (1 - age) * (1 - age)
        let scale: Float = length(quad.right) * 0.66 / long * (0.4 + 0.6 * soft)
        let lean: Float = 0.95 // radians: from above, and a little from the side
        let top: Vec3 = up * cos(lean) + out * sin(lean), front: Vec3 = cross(right, top)
        let stands = simd_quatf(simd_float3x3(right, top, front)) * simd_quatf(angle: spun, axis: Vec3(0, 1, 0)) * flat.plan.turn
        let at: Vec3 = middle + out * (0.05 + 0.4 * scale) - top * (1.1 * scale)
        let back = head.turn.inverse, turn = (back * stands).normalized
        var m = simd_float4x4(turn)
        for i in 0..<3 { m.columns.0[i] *= scale; m.columns.1[i] *= scale; m.columns.2[i] *= scale }
        m.columns.3 = SIMD4(back.act(at - head.place) - turn.act(flat.plan.middle) * scale, 1)
        let figure = spot.map { Speck.figure($0.place, $0.turn.act(Vec3(0, 0, -1)), floor: flat.plan.floor) } ?? []
        return Model(number: flat.number, specks: flat.specks, figure: figure, place: m, grain: Scan.cell * scale, shown: soft)
    }

    private var scanText: String {
        let state = recall.state
        if state.dark { return "Темно: включи свет" }
        if !state.sure { return "Ищу место: медленно осмотрись" }
        if state.quick { return "Помедленнее, картинка смазана" }
        return "\(state.metres) м² · " + (state.known > 0.9 ? "здесь всё есть, иди дальше" : "смотри на синее") + ". Конец: укажи пальцем и держи"
    }

    // MARK: Bayra

    private func isOpen(_ kind: Kind) -> Bool { panes.contains { $0.kind == kind } }

    /// Called for every picture.
    private func listen(_ now: Double) {
        let calling = talk == .on
        if calling != inCall {
            inCall = calling
            if calling {
                voice.stop()
                ear.sleep() // half a sentence from before the call is no order after it
                voice.call()
                tell(caller.show == .nothing ? "На связи. Твою комнату друг не видит" : "На связи", 4)
            } else if listens, Voice.allowed { voice.start() } else { Voice.onlySound() }
        }
        if voice.runs {
            voice.check(now)
            if let event = ear.wait(now, writing: dictates) {
                voice.renew()
                answer(event, now)
            } else if ear.isLong, !ear.attentive(now) { // a film, or people talking: forget it
                ear.clear()
                voice.renew(keep: true)
            }
        }
        let called = voice.runs && ear.attentive(now)
        if called != attentive {
            attentive = called
            Web.shared.hush(called)
            if called { Sounds.touch() } else { dictates = false }
        }
        caption(now)
    }

    /// The line under your view: what she has heard so far, or what she answers. It follows the head, without haste.
    private func caption(_ now: Double) {
        if listens, !greeted, now - started > 4 {
            greeted = true
            tell(!Voice.allowed ? "Байра не слышит: Настройки → VR Vision → «Микрофон» и «Распознавание речи»" : voice.state == "слушает" ? "Байра слушает. Скажи: «Байра, открой ютуб»" : "Байра: \(voice.state)", 6)
        }
        let at = panes.firstIndex { $0.kind == .voice }
        let line = attentive && !ear.said.isEmpty ? ear.said : now < words.until ? words.text : attentive ? "Слушаю…" : nil
        guard let text = line else {
            if let at { panes.remove(at: at) }
            return
        }
        if text != shown { shown = text; lookAt = 0 }
        let place = home(.voice, up: isOpen(.keyboard) ? -12 : nil), eye = pose(at: now).place
        guard let index = at else { panes.append(Pane(.voice, place, look(.voice))); return }
        if length(normalize(place.centre - eye) - normalize(panes[index].goal.centre - eye)) > 0.12 || length(place.centre - panes[index].goal.centre) > 0.15 { panes[index].goal = place }
    }

    private func tell(_ text: String, _ seconds: Double = 2.5) { words = (text, CACurrentMediaTime() + seconds) }

    /// Says it the first few times only.
    private func teach(_ key: String, _ times: Int, _ text: String, _ seconds: Double = 4) {
        let so = UserDefaults.standard.integer(forKey: key)
        guard so < times else { return }
        UserDefaults.standard.set(so + 1, forKey: key)
        tell(text, seconds)
    }

    /// waiting: she listens on, without her name.
    private func reply(_ text: String, waiting: Bool = false) {
        tell(text)
        guard voice.runs else { return }
        waits = waiting
        if waiting { ear.wake(CACurrentMediaTime()) }
        voice.say(text)
    }

    private func answer(_ event: Ear.Event, _ now: Double) {
        let asked = ear.lastSaid
        if dictates, !asked.isEmpty { // it is a message, whatever it sounds like
            dictates = false
            ear.sleep()
            draft += (draft.isEmpty || draft.hasSuffix(" ") ? "" : " ") + raw.trimmingCharacters(in: .whitespacesAndNewlines)
            lookAt = 0
            Sounds.press()
            tell("Проверь и нажми «Отправить»", 4)
            return
        }
        switch event {
        case .called:
            calls += 1
            misses = 0
            reply("Да, я тут", waiting: true)
        case .puzzled where Talker.shared.works: think(asked)
        case .puzzled:
            if !asked.isEmpty { teach("hintTalk", 2, "Чтобы болтать со мной, добавь бесплатный ключ на первом экране", 6) }
            riddles = Array((riddles + [asked]).suffix(4))
            misses += 1
            if misses > 1 { misses = 0; ear.sleep(); tell("Не поняла: \(asked)", 4) } else { reply("Не поняла, повтори", waiting: true) }
        case .wishes(let wishes):
            orders += 1
            misses = 0
            Sounds.press()
            quietUntil = max(quietUntil, now + 0.8) // windows change under a finger that points somewhere
            here = pose(at: now).place
            // The list that is being looked for is not there yet: nothing to choose from.
            let finds = wishes.contains { if case .find = $0 { return true }; return false }
            for wish in wishes {
                if finds, case .pick = wish { continue }
                fulfil(wish, CACurrentMediaTime())
            }
            lookAt = 0
        }
    }

    /// No order: just talk. The free AI answers, and may arrange the windows, too.
    private func think(_ asked: String) {
        guard !asked.isEmpty else { return }
        misses = 0
        let words = raw.split(separator: " ").suffix(asked.split(separator: " ").count).joined(separator: " ") // with its capitals and signs
        let question = Words.split(words).joined(separator: " ") == asked ? words : asked
        let open = panes.filter { ![.voice, .menu, .keyboard].contains($0.kind) }.map { $0.kind.isPage ? Web.shared.site.title : "окно \($0.kind)" }.joined(separator: ", ")
        tell("Думаю…", 14)
        ear.wake(CACurrentMediaTime())
        Talker.shared.ask(question, open: open, clock: Self.clock.string(from: Date())) { [weak self] says, order, worked in
            guard let self else { return }
            let wishes = Words.wishes(Words.split(order)).filter(Mind.allows)
            if !says.isEmpty { self.reply(says, waiting: worked && wishes.isEmpty); self.tell(says, max(4, Double(says.count) * 0.09)) }
            guard worked else { return }
            self.here = self.pose(at: CACurrentMediaTime()).place
            for wish in wishes.prefix(3) { self.fulfil(wish, CACurrentMediaTime()) }
            if !wishes.isEmpty, !says.isEmpty { self.tell(says, max(4, Double(says.count) * 0.09)) }
            self.lookAt = 0
        }
    }

    /// The window you look at. The menu only when there is nothing else.
    private func watched(_ t: Double) -> Kind? {
        let ahead = pose(at: t).turn.act(Vec3(0, 0, -1)), all = panes.filter { $0.kind != .voice }, others = all.filter { $0.kind != .menu }
        func straight(_ pane: Pane) -> Float { dot(normalize(pane.quad.centre - here), ahead) }
        return (others.isEmpty ? all : others).max { straight($0) < straight($1) }?.kind
    }

    /// Opens it, or brings it to you when it is open somewhere.
    private func show(_ kind: Kind, _ site: Site? = nil) {
        let there = isOpen(kind)
        if let site, Web.shared.site != site || !there { run(.site(site), on: .menu, Vec3(0, 0, -1), CACurrentMediaTime()) } else if !there { open(kind) }
        guard there, kind != .web || cinema == nil, let index = panes.firstIndex(where: { $0.kind == kind }) else { return }
        put(index, place(for: kind))
        panes[index].bornAt = CACurrentMediaTime()
    }

    private func fulfil(_ wish: Wish, _ t: Double) {
        let ahead = Vec3(0, 0, -1)
        func press(_ action: Action, _ times: Int = 1) {
            guard let kind = watched(t) else { reply("Нет открытых окон"); return }
            for _ in 0..<times { run(action, on: kind, ahead, t) }
        }
        func page(_ what: () -> Void) { if panes.contains(where: { $0.kind.isPage }) { what() } else { reply("Сначала открой страницу") } }
        /// Closer or further, but as wide as it is.
        func move(_ by: Float) {
            guard let kind = watched(t), let index = panes.firstIndex(where: { $0.kind == kind }) else { reply("Нет открытых окон"); return }
            let old = panes[index].goal.moved(by: -here), away = min(6, max(0.35, length(old.centre) * by))
            put(index, Quad.facing(old.centre, distance: away, width: length(old.right), aspect: kind.aspect).moved(by: here))
        }
        switch wish {
        case .open(let thing):
            if thing == .keyboard {
                if isOpen(.chat) { openKeyboard(chat: true) } else if panes.contains(where: { $0.kind.isPage }) { openKeyboard(chat: false) } else { reply("Сначала открой страницу или чат") }
                return
            }
            show(thing.kind, thing.site)
            tell(thing.site.map { "Открываю \($0.title)" } ?? "Готово")
        case .shut(let thing):
            guard let kind = thing?.kind ?? watched(t), isOpen(kind) else { reply("Уже закрыто"); return }
            close(kind)
            tell("Закрыла")
        case .shutAll:
            for kind in panes.map(\.kind) where kind != .voice { close(kind) }
            tell("Всё убрала. Меню: «Байра, открой меню»", 4)
        case .gather:
            if panes.contains(where: { $0.kind != .voice }) { gather() } else { open(.menu) }
            tell("Всё перед тобой")
        case .wall:
            guard hasLidar else { reply("Стену я вижу только с лидаром"); return }
            guard let wall, t - wall.t < 3 else { reply("Не вижу стену. Посмотри на неё"); return }
            press(.wall)
            tell("Повесила")
        case .bigger: press(.bigger, 3); tell("Больше")
        case .smaller: press(.smaller, 3); tell("Меньше")
        case .nearer: if zoom > 0 { run(.zoom(1), on: .binoculars, ahead, t) } else { move(0.7) }; tell("Ближе")
        case .further: if zoom > 0 { run(.zoom(-1), on: .binoculars, ahead, t) } else { move(1.4) }; tell("Дальше")
        case .cinema(let on):
            guard on else { endCinema(); tell("Кино выключено"); return }
            if !isOpen(.web) { show(.web, .youtube) }
            if cinema == nil { startCinema() }
            tell("Приятного просмотра")
        case .around(let next):
            if next == 2, !hasLidar { setAround(1, t); reply("Озеро работает только с лидаром") } else { setAround(next, t); tell(Self.arounds[next]) }
        case .night(let next):
            if next >= 2, !hasLidar { setNight(1); reply("Лидара нет, делаю ярче") } else { setNight(next); if next != 4 { tell("Ночь: \(nightMode.title)") } }
        case .scan(let on):
            if on { startScan() } else if scan != nil { endScan(shows: true) } else { tell("Хорошо") }
        case .forget:
            endScan()
            recall.forget()
            flat = nil
            flatMetres = -1
            reply("Забыла, как выглядит комната")
        case .play(let on):
            if !on, timer.ringing { stopTimer(); timer.left = 300; return }
            if !on { Web.shared.flow(false) }
            page { Web.shared.play(on); tell(on ? "Играет" : "Пауза") }
        case .skip(let seconds): page { Web.shared.skip(seconds); tell(seconds < 0 ? "Назад на \(Words.spoken(-seconds))" : "Вперёд на \(Words.spoken(seconds))") }
        case .scroll(let down): page { Web.shared.run(down ? .down : .up) }
        case .back: page { Web.shared.run(.back) }
        case .pick(let number):
            page {
                if Web.shared.marked { Web.shared.press(number: number) { [weak self] in self?.pressed($0) }; return }
                Web.shared.pick(number) { [weak self] found in
                    if found { self?.tell("Включаю номер \(number)") } else { self?.reply("Не нашла. Скажи «покажи номера»", waiting: true) }
                }
            }
        case .tap(let text):
            if pressOwn(text, t) { return }
            page { Web.shared.press(words: text) { [weak self] in self?.pressed($0) } }
        case .marks(let on):
            page {
                guard on else { Web.shared.marks(false); tell("Убрала номера"); return }
                Web.shared.marks(true) { [weak self] count in
                    guard count > 0 else { self?.reply("Здесь нечего нажимать"); return }
                    self?.tell("Скажи номер, например «пять»", 5)
                    self?.ear.wake(CACurrentMediaTime()) // without her name
                }
            }
        case .flow(let on):
            page {
                guard on else { Web.shared.flow(false); tell("Больше не листаю"); return }
                Web.shared.flow(true) { [weak self] what in
                    if what.isEmpty { self?.reply("Здесь нечего листать") } else { self?.tell(what == "films" ? "Видео кончится, включу следующее" : "Листаю медленно. Хватит: «Байра, стоп»", 5) }
                }
            }
        case .like: page { Web.shared.like { [weak self] in if $0 == nil { self?.reply("Не вижу лайка на странице") } else { self?.tell("Нажала лайк") } } }
        case .erase(let all):
            if isOpen(.chat), field == nil {
                draft.removeLast(all ? draft.count : draft.lastWord)
                tell(all ? "Стёрла всё" : "Стёрла слово")
                return
            }
            page { Web.shared.wipe(all: all) { [weak self] in if $0 { self?.tell(all ? "Стёрла всё" : "Стёрла слово") } else { self?.reply("Сначала нажми на поле с текстом") } } }
        case .enter:
            if isOpen(.chat), field == nil { if draft.isEmpty { reply("Нечего отправлять") } else { sendDraft() }; return }
            page { Web.shared.enter(); tell("Ввод") }
        case .mute(let on): page { Web.shared.mute(on); tell(on ? "Без звука" : "Со звуком") }
        case .power(let spare):
            if spare { spares = true }
            let heat = ["", ", чуть тёплый", ", горячий", ", очень горячий"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]
            let level = UIDevice.current.batteryLevel
            reply(spare ? "Берегу заряд" : level < 0 ? "Не знаю" : "Заряд \(Int((level * 100).rounded()))%" + heat)
        case .fullPower:
            spares = false
            tell("Снова в полную силу")
        case .find(let text, let thing):
            guard let site = thing.site else { return }
            if Web.shared.site != site || !isOpen(site.kind) { show(site.kind, site) } // one that hangs on the wall stays there
            tell(Web.shared.find(text, in: site) ? "Ищу: \(text)" : "Открываю \(site.title)", 4)
        case .write(let text):
            let words = Words.split(text)
            if let (friend, rest) = messenger.book.addressed(words) { // «напиши Виталию привет»
                chatWith = friend.id
                guard !rest.isEmpty else { show(.chat); openKeyboard(chat: true); return }
                let spoken = raw.split(separator: " ").suffix(rest.count).joined(separator: " ") // with its capitals and signs
                let said = Words.split(spoken) == rest ? spoken : rest.joined(separator: " ")
                messenger.send(said, to: friend)
                tell("\(friend.name) ← \(said)", 4)
                return
            }
            if isOpen(.chat), field == nil { draft += (draft.isEmpty ? "" : " ") + text; tell("Проверь и скажи «Байра, отправь»", 4); return }
            page {
                Web.shared.write(text) { [weak self] found in
                    if found == nil { self?.reply("Сначала нажми на поле, куда писать") } else { self?.tell("Пишу: \(text)", 4) }
                }
            }
        case .volume: reply("Громкость меняют кнопки на телефоне")
        case .timer(let seconds):
            stopTimer()
            timer.left = Double(seconds)
            timer.endAt = t + Double(seconds)
            if !isOpen(.timer) { open(.timer) }
            reply("Таймер на \(Words.spoken(seconds))")
        case .stopTimer:
            stopTimer()
            timer.left = 300
            if isOpen(.timer) { close(.timer) }
            tell("Таймер остановлен")
        case .photo:
            photoAt = t + 1
            tell("Снимаю, замри")
        case .film(let on):
            guard on != (filmFrom != nil) else { tell(on ? "Уже снимаю" : "Я и не снимаю"); return }
            if on, !isOpen(.camera) { open(.camera) }
            run(.film, on: .camera, ahead, t)
            tell(on ? "Снимаю видео" : "Сохраняю…")
        case .shoot:
            if !isOpen(.game) { open(.game) }
            if !plays { run(.shoot, on: .game, ahead, t) }
            tell("Огонь!")
        case .time: reply("Сейчас \(Self.clock.string(from: Date()))")
        case .help:
            if field != nil, isOpen(.keyboard) {
                reply("Скажи: напиши привет, сотри слово, сотри всё или ввод")
                tell("Напиши … · Сотри слово · Сотри всё · Ввод", 7)
            } else if panes.contains(where: { $0.kind.isPage }) {
                reply("Скажи: покажи номера, нажми войти, листай сама, лайк, пауза или найди и что найти")
                tell("Покажи номера · Нажми войти · Листай сама · Лайк · Найди …", 8)
            } else {
                reply("Скажи: открой ютуб, включи кино, ближе, на стену или таймер на пять минут")
                tell("Открой ютуб · Включи кино · Ближе · На стену", 7)
            }
        case .phone(let words):
            if let (friend, _) = messenger.book.addressed(words) { chatWith = friend.id }
            guard let friend = callee else { reply("Сначала добавь друга на первом экране приложения"); return }
            if talk == .no { caller.call(friend.id) }
            tell("Звоню: \(friend.name)", 4)
        case .pickUp: if talk == .incoming, let partner = caller.partner { caller.call(partner) } else { reply("Никто не звонит") }
        case .hangUp: if talk == .no { if isOpen(.call) { close(.call) } } else { caller.hang() }
        case .reveal(let on): if talk == .on { caller.reveal(on ? .room : .nothing) } else { reply("Это работает во время звонка") }
        case .snap(let words):
            if let (friend, _) = messenger.book.addressed(words) { chatWith = friend.id }
            guard friend != nil else { reply("Сначала добавь друга на первом экране приложения"); return }
            snap = nil
            social(.snap, t)
        case .send:
            if !draft.isEmpty { sendDraft() }
            else if panes.contains(where: { $0.kind.isPage }), !isOpen(.chat) { Web.shared.press(words: "отправить") { [weak self] in self?.pressed($0) } }
            else { reply("Нечего отправлять") }
        case .read:
            let news = messenger.book.friends.filter { messenger.book.unread($0.id) > 0 }
            guard let friend = news.first else { reply("Новых сообщений нет"); return }
            let texts = messenger.book.with(friend.id).filter { !$0.mine && !$0.seen }.suffix(3).map(\.text)
            chatWith = friend.id
            messenger.seen(friend.id)
            reply("\(friend.name) пишет: " + texts.joined(separator: ". "))
            tell("\(friend.name): " + texts.joined(separator: " · "), 9)
        case .thanks: reply("Пожалуйста")
        case .quiet: Talker.shared.hush(); reply("Хорошо. Понадоблюсь, позови")
        }
    }

    private func pressed(_ what: String?) {
        guard let what else { reply("Не нашла. Скажи «покажи номера»", waiting: true); return }
        Sounds.press()
        tell(what.isEmpty ? "Нажала" : "Нажала: \(what)")
    }

    /// A button of our own windows by its name: «нажми рисовать».
    private func pressOwn(_ text: String, _ t: Double) -> Bool {
        let wanted = Words.split(text)
        guard !wanted.isEmpty else { return false }
        for pane in panes where pane.kind != .keyboard && pane.kind != .voice {
            guard let one = pane.look.elements.first(where: { !$0.hidden && $0.works && Words.split($0.title) == wanted }) else { continue }
            run(one.action, on: pane.kind, normalize(pane.quad.centre - here), t)
            tell("Нажала: \(one.title)")
            return true
        }
        return false
    }

    /// Under the goggles nobody sees the battery, and a hot phone darkens by itself.
    private func mind(_ now: Double) {
        guard now - powerAt > 20 else { return }
        powerAt = now
        let device = UIDevice.current, level = device.batteryLevel
        if device.batteryState != .unplugged { powerTold = 1 }
        else if level >= 0, let mark = [Float(0.1), 0.2].first(where: { level <= $0 }), mark < powerTold {
            powerTold = mark
            Sounds.finish()
            tell("Осталось \(Int((level * 100).rounded()))% заряда" + (spares ? "" : ". Скажи «Байра, береги батарею»"), 6)
        }
        let heat = ProcessInfo.processInfo.thermalState
        if heat == .critical, !heatTold { heatTold = true; tell("Телефон очень горячий. Сними очки на пару минут", 7) }
        if heat == .nominal || heat == .fair { heatTold = false }
    }

    /// For the menu.
    private var charge: String {
        let level = UIDevice.current.batteryLevel
        return level < 0 ? "" : "\(Int((level * 100).rounded()))%"
    }

    private func keepBest() { UserDefaults.standard.set(gallery.best, forKey: "best") }

    private func stopTimer() {
        timer.endAt = nil
        timer.ringing = false
        Sounds.alarm(false)
    }

    // MARK: Cinema

    /// A screen of more than three metres over the lake, and nothing else in the way.
    private func startCinema() {
        for kind in [Kind.settings, .game, .camera, .binoculars, .keyboard] where panes.contains(where: { $0.kind == kind }) { close(kind) }
        guard let index = panes.firstIndex(where: { $0.kind == .web }) else { return }
        letGoOfAll()
        cinema = (panes[index].goal, panes[index].locked, around)
        around = hasLidar ? 2 : 1
        let head = pose(at: CACurrentMediaTime()), look = head.turn.act(Vec3(0, 0, -1))
        aroundFrom = head.place
        let yaw = atan2(-look.x, -look.z), pitch: Float = 5 * .pi / 180
        let ahead = Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
        put(index, Quad.facing(ahead, distance: 3, width: 3.3, aspect: Kind.web.aspect).moved(by: head.place))
        if let menu = panes.firstIndex(where: { $0.kind == .menu }) { put(menu, home(.menu, up: -44)) }
    }

    private func endCinema() {
        guard let before = cinema else { return }
        cinema = nil
        around = before.around
        if let index = panes.firstIndex(where: { $0.kind == .web }) { put(index, before.goal, locked: before.locked) }
    }

    // MARK: Friends

    private func meet() {
        caller.onChange = { [weak self] in self?.callChanged() }
        caller.onNeed = { [weak self] in self?.caster?.needWhole() }
        caller.onRate = { [weak self] in self?.caster?.rate($0) }
        caster?.onConfig = { [weak self] in self?.caller.config($0) }
        caster?.onPicture = { [weak self] in self?.caller.frame($0, whole: $1, at: $2) }
        messenger.onMessage = { [weak self] message, friend in
            guard let self else { return }
            Sounds.hit()
            self.lookAt = 0
            if self.isOpen(.chat), self.chatWith == friend.id { self.older = 0 } else { self.tell("\(friend.name): \(message.text)", 7) }
            if self.chatWith == nil { self.chatWith = friend.id }
        }
        messenger.start()
        callChanged() // somebody may ring already
    }

    private func part() {
        caller.hang()
        caller.onChange = nil
        caller.onNeed = nil
        caller.onRate = nil
        messenger.onMessage = nil
        caster?.onPicture = nil
        caster?.stop()
    }

    private func callChanged() {
        messenger.refresh()
        lookAt = 0
        guard caller.talk != talk else { return }
        let before = talk
        talk = caller.talk
        if let partner = caller.partner, talk != .no { chatWith = partner }
        switch talk {
        case .incoming:
            ringAt = 0
            if !isOpen(.call) { open(.call) }
            tell("\(friend?.name ?? "Друг") звонит. Скажи: «Байра, ответь»", 8)
        case .out:
            ringAt = 0
            if !isOpen(.call) { open(.call) }
        case .on:
            Sounds.press()
            caster?.needWhole()
            if !isOpen(.call) { open(.call) }
        case .no:
            caster?.stop()
            if isOpen(.call) { close(.call) }
            if before == .on { tell("Звонок закончился", 3) }
        }
    }

    private var friend: Friend? { chatWith.flatMap { messenger.book.friend($0) } ?? messenger.book.latestFirst.first }
    /// Whoever can be called: not the people from Telegram, a bot cannot ring.
    private var callee: Friend? {
        if let friend, friend.telegram == nil { return friend }
        return messenger.book.latestFirst.first { $0.telegram == nil }
    }

    private func openKeyboard(chat: Bool) {
        if isOpen(.keyboard) {
            if toChat == chat { return }
            close(.keyboard)
        }
        toChat = chat
        open(.keyboard)
    }

    private func sendDraft() {
        guard let friend, !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        messenger.send(draft, to: friend)
        draft = ""
        older = 0
        Sounds.touch()
    }

    private func social(_ action: Action, _ t: Double) {
        switch action {
        case .friend(let index):
            guard let one = messenger.book.latestFirst[safe: index] else { return }
            if one.id != friend?.id { draft = "" }
            chatWith = one.id
            older = 0
            quietUntil = t + 0.5
        case .quick(let index): if let friend, let text = Self.quick[safe: index] { messenger.send(text, to: friend); older = 0 }
        case .compose: if isOpen(.keyboard), toChat { close(.keyboard) } else { openKeyboard(chat: true) }
        case .dictate:
            guard voice.runs else { tell(talk == .on ? "Во время звонка микрофон у друга" : "Сначала включи Байру в настройках", 4); return }
            voice.renew()
            raw = ""
            dictates = true
            ear.sleep()
            ear.wake(CACurrentMediaTime())
            tell("Говори, я запишу", 4)
        case .send: sendDraft()
        case .snap: // what the camera sees, without the windows. Time to take the hand away, or to think again
            guard snap == nil, let friend else { snap = nil; return }
            snap = (t + 3, friend.id)
            tell("Через 3 секунды сниму комнату и отправлю: \(friend.name)", 3)
        case .older: if let friend { older = min(max(0, messenger.book.with(friend.id).count - 3), older + 3) }
        case .newer: older = max(0, older - 3)
        case .telegram:
            guard let name = friend?.at else { return }
            Web.shared.message(name, draft)
            draft = ""
            show(.phone, .telegram)
        case .phone:
            if talk == .incoming, let partner = caller.partner { caller.call(partner); return }
            guard talk == .no, let callee else { return }
            chatWith = callee.id
            caller.call(callee.id)
        case .hang: caller.hang()
        case .mute: caller.mute(!caller.muted)
        case .reveal: caller.reveal(Caller.Show(rawValue: (caller.show.rawValue + 1) % 3) ?? .nothing)
        case .other:
            let all = messenger.book.friends.filter { $0.telegram == nil }
            guard let now = all.firstIndex(where: { $0.id == callee?.id }) else { return }
            chatWith = all[(now + 1) % all.count].id
        default: break
        }
    }

    private static let quick = ["Да", "Нет", "Ок", "Позже"]

    // MARK: Windows

    private func toggle(_ kind: Kind) {
        if panes.contains(where: { $0.kind == kind }) { close(kind) } else { open(kind) }
    }

    func open(_ kind: Kind) {
        if scan != nil { endScan(); if isOpen(kind) { return } }
        if kind.isPage, let other = panes.first(where: { $0.kind.isPage })?.kind { close(other) } // there is only one page
        if kind.isPage, let call = panes.firstIndex(where: { $0.kind == .call }) { put(call, home(.call, left: 46)) } // a film and a friend side by side
        if kind == .keyboard { // it takes the menu's place
            field = nil
            fieldAt = 0
            swipe = Swipe()
            menuWaits = isOpen(.menu)
            if menuWaits { close(.menu) }
        }
        panes.append(Pane(kind, place(for: kind), look(kind)))
        settle(panes.count - 1)
        if kind == .binoculars { cameras.closer(true) }
        if kind.isPage { Web.shared.wake(); teach("hintPull", 4, "Листать: сожми пальцы на странице и тяни", 6) }
        if kind == .lumix { monitor.begin() }
        // The big ones take the menu's place: it moves below them.
        if Self.big.contains(kind), let menu = panes.firstIndex(where: { $0.kind == .menu }) {
            put(menu, home(.menu, up: -44))
        }
    }

    private func close(_ kind: Kind) {
        if kind == .web { endCinema() }
        if let index = panes.firstIndex(where: { $0.kind == kind }) { loosen(index); panes.remove(at: index) }
        if kind == .binoculars { cameras.closer(false) }
        if kind == .lumix { monitor.end() }
        if kind.isPage {
            Web.shared.pause()
            if isOpen(.keyboard), !toChat { close(.keyboard) }
        }
        if kind == .chat, isOpen(.keyboard), toChat { close(.keyboard) }
        if kind == .call, talk != .no { caller.hang() } // the microphone must not stay open
        if kind == .keyboard, menuWaits { menuWaits = false; if !isOpen(.menu) { open(.menu) } }
        if kind == .timer, timer.ringing { stopTimer(); timer.left = 300 }
        if kind == .game, plays { gallery.stop(); keepBest() }
        if kind == .camera { photoAt = nil; if filmFrom != nil { recorder.stop(); filmFrom = nil } }
        if !panes.contains(where: { Self.big.contains($0.kind) }), let menu = panes.firstIndex(where: { $0.kind == .menu }) {
            put(menu, home(.menu))
        }
    }

    /// Everything comes back to where you look now.
    private func gather() {
        endCinema()
        letGoOfAll()
        for index in panes.indices where panes[index].kind != .voice {
            put(index, place(for: panes[index].kind))
            panes[index].bornAt = CACurrentMediaTime()
        }
    }

    /// Where it belongs, with everything else that is open now.
    private func place(for kind: Kind) -> Quad {
        if kind == .menu, panes.contains(where: { Self.big.contains($0.kind) }) { return home(.menu, up: -44) }
        guard kind == .keyboard, let page = panes.first(where: { toChat ? $0.kind == .chat : $0.kind.isPage }) else { return home(kind) }
        // Right under the page and closer than it, over its buttons: you see at once what you write.
        let head = pose(at: CACurrentMediaTime()), quad = page.goal.moved(by: -head.place), usual = kind.home
        let edge = quad.corner + quad.right / 2 + quad.down * (toChat ? 0.68 : Float(page.kind.pageBox.height / page.kind.size.height))
        let half = atan(usual.width / kind.aspect / 2 / usual.away), up = (asin(normalize(edge).y) - half) * 180 / .pi - 1
        let ahead = head.turn.act(Vec3(0, 0, -1)), seen = dot(normalize(quad.centre), ahead) > 0.7
        return home(kind, up: min(-12, max(-38, up)), ahead: seen ? quad.centre : nil)
    }

    private func home(_ kind: Kind, up: Float? = nil, ahead: Vec3? = nil, left: Float? = nil) -> Quad {
        let head = pose(at: CACurrentMediaTime()), look = ahead ?? head.turn.act(Vec3(0, 0, -1))
        // The phone reaches further down: these stand beside it then.
        let beside = [Kind.binoculars, .game, .camera].contains(kind) && isOpen(.phone)
        // What you look at stays free: the friend comes to its left, the messages to its right.
        let film = isOpen(.web) || isOpen(.phone), aside: Float = kind == .call && film ? 46 : kind == .chat && (film || isOpen(.call)) ? -46 : kind.home.left
        let yaw = atan2(-look.x, -look.z) + (left ?? (beside ? -27 : aside)) * .pi / 180
        let pitch = (up ?? (beside ? -8 : kind.home.up)) * .pi / 180
        let direction = Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch))
        return .facing(direction, distance: kind.home.away, width: kind.home.width, aspect: kind.aspect).moved(by: head.place)
    }

    /// Called for every picture on the screen.
    func tick(_ now: Double) {
        drawn += 1
        for index in panes.indices {
            if let id = panes[index].anchor, let local = panes[index].local, let m = room.transform(id) { panes[index].goal = local.act(m) }
        }
        glide(min(0.1, max(0, now - tickAt)))
        if !sketch.isEmpty { letFall(now - tickAt, now) }
        let stepped = max(0, now - tickAt)
        if tickAt > 0, now - tickAt > 0.026 { late += 1 }
        tickAt = now
        if inRoom, held == nil, moving == nil, cinema == nil { // a moment after a window has found its place
            let list = kept, memory = recall.worth
            if list != keptAsked { keptAsked = list; keptAt = now; keptDone = 0 }
            // Then once in a while again: by now ARKit has seen more of the room, and finds it better next time.
            else if now - keptAt > (keptDone == 0 ? 3 : keptDone < 4 ? 45 : 300), !(list.isEmpty && !memory && keptDone > 0) { if keptDone == 0 { saveDrawing() }; room.save(list, again: keptDone > 0, memory: memory); keptDone += 1; keptAt = now }
        }
        if wantsScan, placed, now - started > 3 { wantsScan = false; startScan() }
        if let doing = scan, now - doing.told > 0.4 {
            scan?.told = now
            // Something more important may be there: the phone is hot, a friend writes.
            if now >= words.until || words.text == scanSaid { scanSaid = scanText; words = (scanSaid, now + 1.5) }
        }
        if !placed, motion.works || now - started > 1.5, now - started > (inRoom ? 1.5 : 0.6), !inRoom || frame != nil { placed = true; open(.menu) }
        if let end = timer.endAt, now >= end {
            timer.endAt = nil
            timer.left = 0
            timer.ringing = true
            Sounds.alarm(true)
            if !panes.contains(where: { $0.kind == .timer }) { open(.timer) }
        }
        if plays {
            let head = pose(at: now), before = gallery.targets.count
            if gallery.update(now, eye: head.place, room: { self.space($0, head) }) { keepBest(); Sounds.finish(); lookAt = 0 }
            else if gallery.targets.count > before { Sounds.target() }
        }
        if photoAt != nil || filmFrom != nil || snap != nil { recorder.gain = lowLight.gain }
        if let (at, friend) = snap, now >= at {
            snap = nil
            snapTo = friend
            recorder.snap()
            Sounds.picture()
            lookAt = 0
        }
        if let at = photoAt {
            if now >= at { photoAt = nil; saving = "Сохраняю…"; recorder.photo(); Sounds.picture(); lookAt = 0 }
        }
        if talk == .incoming || talk == .out, now - ringAt > (talk == .out ? 4 : 2.5) { ringAt = now; if talk == .out { Sounds.touch() } else { Sounds.finish() } }
        if isOpen(.chat), let friend, older == 0, messenger.book.unread(friend.id) > 0 { messenger.seen(friend.id) }
        listen(now)
        mind(now)
        survey(now, stepped)
        if now - fieldAt > 0.7, isOpen(.keyboard), !toChat { fieldAt = now; Web.shared.askField() } // the page may change it, too
        guard now - lookAt > 0.1 else { return } // clocks and words do not need every picture
        lookAt = now
        for index in panes.indices { panes[index].look = look(panes[index].kind) }
    }

    /// The hand is seen 30 to 60 times a second, and a little trembling: in between everything moves softly.
    private func glide(_ dt: Double) {
        lock.lock()
        let light = levels
        lock.unlock()
        lowLight.update(light, mood, dt: dt)
        // Somebody switches the light on, or it is morning: the camera needs no help any more.
        if !light.isEmpty, tickAt - senseAt > 0.25 {
            senseAt = tickAt
            if let how = inRoom ? room.exposure : cameras.exposure, sense.update(tickAt, picture: light[light.count * 6 / 10], seconds: how.seconds, sensitivity: how.sensitivity) {
                switches += 1
                nightCamera()
            }
            let now = mood
            if now != moodWas {
                if moodWas != nil, nightMode == .auto {
                    nightCamera()
                    if now != .auto, tickAt - darkToldAt > 60 { darkToldAt = tickAt; tell("Темно: дальше вижу лидаром", 3) }
                }
                moodWas = now
            }
        }
        lock.lock()
        lighter = lowLight.gain
        wantsWhole = mood.feels && hasLidar
        lock.unlock()
        shapes += ((mood.feels && hasLidar ? 1 : 0) - shapes) * ease(dt, over: 0.3)
        blue += ((scan != nil ? 1 : 0) - blue) * ease(dt, over: 0.4)
        // The other place fades when you walk away: you must see where you go.
        if night > 0.001 || dusk > 0.001 || around > 0 {
            let gone = around == 0 ? 0 : length(pose(at: CACurrentMediaTime()).place - aroundFrom)
            let stays = 1 - min(1, max(0, (gone - 0.7) / 0.5)), part = ease(dt, over: 0.4)
            night += ((around == 2 ? stays : 0) - night) * part
            dusk += ((around == 1 ? 0.8 * stays : 0) - dusk) * part
        }
        let near = ease(dt, over: held == nil ? 0.07 : 0.045)
        for index in panes.indices {
            if let next = panes[index].quad.toward(panes[index].goal, near) { panes[index].quad = next }
            else { panes[index].quad = panes[index].goal; panes[index].bornAt = CACurrentMediaTime() }
        }

        lightDots(dt)
        if let aim {
            var next = pointer ?? aim
            next.direction = normalize(next.direction + (aim.direction - next.direction) * ease(dt, over: 0.022))
            next.progress += (aim.progress - next.progress) * ease(dt, over: 0.045)
            next.points = aim.points
            next.ready = aim.ready
            pointer = next
        } else { pointer = nil }

        let target = over.flatMap { over in panes.first { $0.kind == over.kind }?.look.elements[safe: over.element] }.flatMap { $0.hidden ? nil : $0.box }
        if let target, let kind = over?.kind {
            if glow?.kind != kind || glow!.lit < 0.05 { glow = Glow(kind: kind, box: target) }
            let part = CGFloat(ease(dt, over: 0.04))
            let box = glow!.box
            let x: CGFloat = box.minX + (target.minX - box.minX) * part
            let y: CGFloat = box.minY + (target.minY - box.minY) * part
            let width: CGFloat = box.width + (target.width - box.width) * part
            let height: CGFloat = box.height + (target.height - box.height) * part
            glow!.box = CGRect(x: x, y: y, width: width, height: height)
            glow!.lit += (1 - glow!.lit) * ease(dt, over: 0.06)
            glow!.fill += ((aim?.progress ?? 0) - glow!.fill) * ease(dt, over: 0.04)
        } else if glow != nil {
            glow!.lit -= glow!.lit * ease(dt, over: 0.09)
            glow!.fill -= glow!.fill * ease(dt, over: 0.05)
        }
        if glow != nil { glow!.flash -= glow!.flash * ease(dt, over: 0.12) }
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
        func tile(_ site: Site) -> Element {
            button(.site(site), site.title, site.symbol, note: Web.shared.site == site ? isOpen(site.kind) : "", colour: site.colour)
        }

        switch kind {
        case .menu:
            look.lines = [
                Line(text: "VR Vision", box: CGRect(x: 56, y: 34, width: 600, height: 80), size: 58, bold: true),
                Line(text: charge, box: CGRect(x: 910, y: 50, width: 120, height: 54), size: 36, alpha: 0.75),
                Line(text: Self.clock.string(from: Date()), box: CGRect(x: 1040, y: 34, width: 200, height: 80), size: 58, bold: true),
                Line(text: voice.runs ? "Скажи «Байра, открой ютуб» или наведи палец на кнопку и держи" : "Кнопка: наведи палец и держи. Окно: возьми щипком за точки сбоку", box: CGRect(x: 36, y: 706, width: 1208, height: 46), size: 34, alpha: 0.9, centred: true),
            ]
            row(122, 150, Site.first.map { tile($0) } + [button(.open(.sites), "Ещё", "square.grid.2x2.fill", note: Site.first.contains(Web.shared.site) || isOpen(Web.shared.site.kind).isEmpty ? isOpen(.sites) : Web.shared.site.title, colour: 0x3E4C63)])
            let unread = messenger.book.allUnread
            row(288, 150, [
                button(.open(.chat), "Чат", "bubble.left.and.bubble.right.fill", note: unread > 0 ? "Новых: \(unread)" : isOpen(.chat), on: unread > 0, colour: 0x1F6FEB),
                button(.open(.call), "Звонок", "video.fill", note: talk == .on ? talkText : talk == .incoming ? "Звонят!" : isOpen(.call), colour: 0x2B9E4F),
                button(.open(.camera), "Камера", "camera.viewfinder", note: filmFrom != nil ? "Снимаю" : isOpen(.camera), colour: 0x6B4FBB),
                button(.open(.paint), "Рисовать", "scribble.variable", note: isOpen(.paint), colour: 0xB8428F),
                button(.open(.binoculars), "Бинокль", "binoculars.fill", note: isOpen(.binoculars), colour: 0x178F86),
                button(.open(.game), "Тир", "target", note: gallery.best > 0 ? "Рекорд \(gallery.best)" : isOpen(.game), colour: 0xB3261E),
            ])
            row(454, 150, [
                button(.around, "Окружение", around == 2 ? "moon.stars.fill" : "mountain.2.fill", note: Self.arounds[around], on: around > 0, colour: around > 0 ? 0x2B4C9B : 0),
                button(.night, "Ночь", mood.feels ? "cube.transparent" : "eye.fill", note: mood == nightMode ? nightMode.title : "Сама: \(mood.title)", on: mood != .auto, colour: mood == .auto ? 0 : 0x1F7A4D),
                button(.open(.lumix), "Lumix", "camera.fill", note: isOpen(.lumix), colour: 0x2F5D8C),
                button(.open(.timer), "Таймер", "timer", note: timer.endAt != nil ? clockText : isOpen(.timer), colour: 0xC96A10),
                button(.open(.settings), "Настройки", "gearshape.fill", note: isOpen(.settings), colour: 0x5C6472),
                button(.gather, "Ко мне", "arrow.down.right.and.arrow.up.left"),
            ])
            row(620, 82, [
                button(.scan, "Скан", "viewfinder", colour: 0x2B4C9B, works: Room.works && hasLidar),
                button(.open(.plan), "Макет", "house.fill", colour: 0x178F86, works: inRoom && recall.worth),
                button(.move, moving?.kind == .menu ? "Замри" : "Двигать", "arrow.up.and.down.and.arrow.left.and.right", on: moving?.kind == .menu),
                button(.smaller, "", "minus"), button(.bigger, "", "plus"),
            ])
        case .timer:
            look.alarm = timer.ringing
            look.lines = [Line(text: timer.ringing ? "Время!" : clockText, box: CGRect(x: 0, y: 40, width: size.width, height: 210), size: 168, bold: true, centred: true)]
            row(270, 130, [button(.addMinute(-1), "−1 мин"), button(.addMinute(1), "+1 мин"), button(.addMinute(5), "+5 мин"), button(.resetTimer, "Сброс")])
            let title = timer.ringing ? "Стоп" : timer.endAt != nil ? "Пауза" : "Старт"
            row(424, 130, [button(.runTimer, title, timer.endAt == nil && !timer.ringing ? "play.fill" : "pause.fill", colour: 0x2B9E4F, works: timer.ringing || timer.endAt != nil || timer.left > 0)])
        case .binoculars:
            look.lines = [Line(text: "\(Int(zoom == 0 ? Self.zooms[zoomStep] : zoom))×", box: CGRect(x: 360, y: 70, width: 280, height: 190), size: 140, bold: true, centred: true)]
            look.elements = [
                Element(action: .zoom(-1), box: CGRect(x: 36, y: 60, width: 300, height: 200), title: "Дальше", symbol: "minus.magnifyingglass", works: zoomStep > 0),
                Element(action: .zoom(1), box: CGRect(x: 664, y: 60, width: 300, height: 200), title: "Ближе", symbol: "plus.magnifyingglass", works: zoomStep < Self.zooms.count - 1),
            ]
        case .game:
            let now = CACurrentMediaTime()
            func number(_ text: String, _ title: String, _ x: CGFloat) {
                look.lines.append(Line(text: text, box: CGRect(x: x, y: 24, width: 300, height: 130), size: 104, bold: true, centred: true))
                look.lines.append(Line(text: title, box: CGRect(x: x, y: 150, width: 300, height: 48), size: 36, alpha: 0.85, centred: true))
            }
            number("\(gallery.score)", gallery.streak > 1 ? "Очки · серия \(gallery.streak)" : "Очки", 36)
            if plays { number("\(Int(gallery.left(now).rounded(.up)))", "Секунд", 350) }
            else if gallery.shots > 0 { number("\(100 * gallery.hits / gallery.shots)%", "Точность", 350) }
            else { number("\(Int(Gallery.seconds))", "Секунд", 350) }
            number("\(gallery.best)", "Рекорд", 664)
            if plays { row(212, 130, [button(.shoot, "Хватит", "stop.fill", colour: 0x5C6472)]) }
            else { row(212, 130, [button(.shoot, gallery.shots > 0 ? "Ещё раз" : "Начать", "target", colour: 0xB3261E)]) }
            look.lines.append(Line(text: "Целься пальцем и резко дёрни руку вверх", box: CGRect(x: 20, y: 358, width: 960, height: 50), size: 38, alpha: 0.9, centred: true))
        case .camera:
            let now = CACurrentMediaTime()
            var photo = button(.photo, "Фото", "camera.fill", note: "Через 3 секунды", colour: 0x6B4FBB)
            if photoAt == nil, gain > 1.5 { photo.note = "Ночное: замри на секунду" }
            if let at = photoAt {
                photo.title = "\(max(1, Int((at - now).rounded(.up))))"
                photo.note = "Убери руку"
            }
            var film = button(.film, "Видео", "video.fill", note: voice.runs ? "Со звуком" : "Без звука", colour: 0x5C6472)
            if let from = filmFrom {
                let seconds = Int(now - from)
                film = button(.film, String(format: "%d:%02d", seconds / 60, seconds % 60), "stop.fill", note: "Остановить", colour: 0xD9302C)
            }
            row(40, 200, [photo, film])
            look.lines = [Line(text: saving ?? "Снимается комната, без окон", box: CGRect(x: 20, y: 268, width: 960, height: 50), size: 36, alpha: 0.9, centred: true)]
        case .settings:
            look.lines = [
                Line(text: "Настройки", box: CGRect(x: 56, y: 34, width: 700, height: 80), size: 58, bold: true),
                Line(text: details, box: CGRect(x: 56, y: 360, width: 1168, height: 230), size: 32, alpha: 0.8),
            ]
            row(140, 190, [
                button(.speed, "Нажатие", "hand.point.up.left.fill", note: Self.speeds[speed].name),
                button(.larger, "Картинка", "plus.magnifyingglass", note: inRoom ? Self.sizes[self.size].name : "Только в комнате", works: inRoom),
                button(.voice, "Байра", "waveform", note: !Voice.allowed ? "Нет доступа" : listens ? "Слушает" : "Выключена", on: voice.runs),
                button(.colours, "Глубина", "cube.transparent", note: hasLidar ? (colours ? "Включена" : "Выключена") : "Нужен лидар", on: colours, works: hasLidar),
            ])
        case .paint:
            look.lines = [Line(text: tool == 0 ? "Сожми пальцы и веди: линия останется в воздухе" : tool == 1 ? "Сожми пальцы у линии и неси. С падением её можно бросить" : "Сожми пальцы и проведи по линии", box: CGRect(x: 20, y: 440, width: 960, height: 46), size: 34, alpha: 0.9, centred: true)]
            row(30, 122, [button(.tool(0), "Рисую", "scribble.variable", on: tool == 0), button(.tool(1), "Беру", "hand.raised.fill", on: tool == 1), button(.tool(2), "Стираю", "eraser.fill", on: tool == 2)])
            row(170, 104, Self.inks.enumerated().map { index, one in button(.ink(index), ink == index ? "✓" : "", on: ink == index, colour: one.colour) })
            row(292, 122, [
                button(.thick, "Линия", "lineweight", note: ["Тонкая", "Обычная", "Толстая"][thick]),
                button(.falling, "Падение", "arrow.down.to.line", note: falls ? "Всё падает" : "Всё висит", on: falls),
                button(.undo, "Назад", "arrow.uturn.backward", works: sketch.canUndo),
                button(.wipe, "Очистить", "trash.fill", works: !sketch.lines.isEmpty),
            ])
        case .plan:
            let title = Line(text: "Моя квартира", box: CGRect(x: 56, y: 34, width: 700, height: 80), size: 58, bold: true)
            if let flat {
                look.lines = [title, Line(text: "\(flat.plan.metres) м² пола", box: CGRect(x: 800, y: 50, width: 424, height: 54), size: 40, alpha: 0.85)]
                if !models {
                    var chart = Chart(number: flat.number, plan: flat.plan)
                    if let spot {
                        // In steps: the window is drawn anew for each of them.
                        let at = flat.plan.place(spot.place), way = flat.plan.way(spot.turn.act(Vec3(0, 0, -1)))
                        let a = (atan2(way.y, way.x) / (Float.pi / 12)).rounded() * (Float.pi / 12)
                        chart.at = Vec2((at.x * 150).rounded() / 150, (at.y * 150).rounded() / 150)
                        chart.way = Vec2(cos(a), sin(a))
                    }
                    look.chart = chart
                }
            } else {
                look.lines = [title, Line(text: flatBusy ? "Собираю макет…" : "Здесь пока пусто: включи свет и нажми «Скан»", box: CGRect(x: 36, y: 380, width: 1208, height: 60), size: 40, alpha: 0.9, centred: true)]
            }
            row(714, 110, [
                button(.model, models ? "Показать план" : "Показать макет", models ? "map.fill" : "cube.fill", colour: 0x178F86, works: flat != nil),
                button(.spin, spins ? "Остановить" : "Крутить", spins ? "pause.fill" : "arrow.triangle.2.circlepath", works: flat != nil && models),
                button(.scan, "Дополнить скан", "viewfinder", colour: 0x2B4C9B, works: Room.works && hasLidar),
            ])
        case .lumix:
            let state = monitor.state, works = state.phase == .live, screen = kind.pageBox.insetBy(dx: Kind.frame, dy: Kind.frame)
            if state.phase != .live || state.silent {
                let (title, text) = LumixLink.advice(state)
                look.lines = [
                    Line(text: title, box: CGRect(x: 70, y: 210, width: 1140, height: 80), size: 56, bold: true, centred: true),
                    Line(text: text, box: CGRect(x: 100, y: 310, width: 1080, height: 330), size: 38, alpha: 0.9, centred: true),
                ]
            } else {
                // Point at a place in the picture: the camera focuses there.
                for place in 0..<48 {
                    let x = place % 8, y = place / 8, wide = screen.width / 8, high = screen.height / 6
                    var spot = Element(action: .lumix(.focus((x * 2 + 1) * 1000 / 16, (y * 2 + 1) * 1000 / 12)), box: CGRect(x: screen.minX + wide * CGFloat(x), y: screen.minY + high * CGFloat(y), width: wide, height: high))
                    spot.hidden = true
                    look.elements.append(spot)
                }
            }
            let left = state.minutes.isEmpty ? "" : "Осталось \(state.minutes) мин", power = state.battery.isEmpty ? "" : "Батарея \(state.battery)"
            row(748, 118, [
                button(.lumix(state.filming ? .stop : .film), state.filming ? "Стоп" : "Запись", state.filming ? "stop.fill" : "record.circle", note: state.note.isEmpty ? left : state.note, colour: state.filming ? 0xD9302C : 0x5C6472, works: works),
                button(.lumix(.photo), "Фото", "camera.fill", note: power, colour: 0x2F5D8C, works: works && !state.filming),
                button(.lumix(.nearer), "Ближе", "minus.circle", note: "Резкость", works: works),
                button(.lumix(.further), "Дальше", "plus.circle", note: "Резкость", works: works),
            ])
        case .sites:
            look.lines = [
                Line(text: "Все сайты", box: CGRect(x: 56, y: 34, width: 700, height: 80), size: 58, bold: true),
                Line(text: "Войти в аккаунты удобнее на первом экране приложения, там обычная клавиатура", box: CGRect(x: 36, y: 452, width: 1208, height: 46), size: 32, alpha: 0.85, centred: true),
            ]
            row(122, 150, Site.allCases.prefix(5).map { tile($0) })
            row(288, 150, Site.allCases.dropFirst(5).map { tile($0) })
        case .call:
            let y = kind.pageBox.maxY + 18, name = callee?.name ?? "друг"
            switch talk {
            case .no:
                var keys = [button(.phone, callee == nil ? "Друзей пока нет" : "Позвонить", "video.fill", note: callee == nil ? "Добавь на первом экране" : name, colour: 0x2B9E4F, works: callee != nil)]
                if messenger.book.friends.filter({ $0.telegram == nil }).count > 1 { keys.append(button(.other, "Другой друг", "person.2.fill")) }
                row(y, 116, keys)
            case .out: row(y, 116, [button(.hang, "Отменить", "phone.down.fill", note: name, colour: 0xD9302C)])
            case .incoming: row(y, 116, [button(.phone, "Ответить", "video.fill", note: name, colour: 0x2B9E4F), button(.hang, "Отклонить", "phone.down.fill", colour: 0xD9302C)])
            case .on:
                row(y, 116, [
                    button(.mute, caller.muted ? "Без звука" : "Микрофон", caller.muted ? "mic.slash.fill" : "mic.fill", note: caller.deaf ? "Нет доступа" : talkText, on: caller.muted),
                    button(.reveal, "Друг видит", caller.show == .nothing ? "eye.slash.fill" : "eye.fill", note: caller.show.title, on: caller.show != .nothing, colour: caller.show == .nothing ? 0 : 0xC96A10),
                    button(.hang, "Завершить", "phone.down.fill", colour: 0xD9302C),
                ])
            }
        case .chat: chat(&look)
        case .voice:
            let long = shown.count > 40, text = shown.count > 76 ? "…" + shown.suffix(75) : shown
            look.lines = [Line(text: text, box: CGRect(x: 20, y: long ? 18 : 38, width: 960, height: long ? 96 : 60), size: long ? 36 : 40, bold: true, centred: true)]
        case .keyboard:
            let text = toChat ? draft : field?.shown ?? "", hint = toChat ? "Сообщение: \(friend?.name ?? "")" : field == nil ? "Нажми на поле на странице" : field!.hint.isEmpty ? "Пиши сюда" : field!.hint
            look.lines = [Line(text: text.isEmpty ? hint : (text.count > 38 ? "…" + text.suffix(37) : text) + (field == nil && !toChat ? "" : "|"),
                               box: CGRect(x: 52, y: 22, width: size.width - 104, height: 80), size: 52, bold: true, alpha: text.isEmpty ? 0.55 : 1)]
            look.elements = keyboard.keys.map { one in
                var made = Element(action: .key(one.key), box: one.box)
                switch one.key {
                case .text(let letter): made.title = letter.uppercased(); made.letter = true // like on every keyboard: easier to read
                case .space: made.title = "Пробел"
                case .erase: made.symbol = "delete.left.fill"; made.letter = true
                case .enter:
                    let search = field?.search == true && !toChat
                    made.title = toChat ? "Отправить" : search ? "Найти" : "Ввод"
                    made.symbol = toChat ? "paperplane.fill" : search ? "magnifyingglass" : "return"
                    made.colour = 0x2F6FDE
                case .shift: made.symbol = keyboard.capital ? "shift.fill" : "shift"; made.on = keyboard.capital; made.letter = true
                case .language: made.title = keyboard.isLatin ? "РУ" : "EN"
                case .signs: made.title = keyboard.page == .signs ? (keyboard.isLatin ? "ABC" : "АБВ") : "123"
                case .hide: made.symbol = "keyboard.chevron.compact.down"; made.letter = true
                }
                return made
            }
        case .web, .phone:
            let box = kind.pageBox, cells = kind.cells
            let cell = CGSize(width: box.width / CGFloat(cells.columns), height: box.height / CGFloat(cells.rows))
            var keys = [button(.web(.back), "", "chevron.backward"), button(.web(.play), "", "playpause.fill", colour: 0xD9302C)]
            if kind == .web {
                keys.insert(button(.web(.back10), "", "gobackward.10"), at: 1)
                keys.append(button(.web(.on10), "", "goforward.10"))
                keys.insert(button(.cinema, "Кино", on: cinema != nil), at: 0)
            }
            keys += [button(.web(.up), "", "arrow.up"), button(.web(.down), "", "arrow.down"), button(.open(.keyboard), "", "keyboard"), button(.web(.home), "", "house.fill")]
            row(box.maxY + 18, kind == .web ? 116 : 104, keys)
            for y in 0..<cells.rows {
                for x in 0..<cells.columns {
                    look.elements.append(Element(action: .touch(y * cells.columns + x),
                                                 box: CGRect(x: CGFloat(x) * cell.width, y: CGFloat(y) * cell.height, width: cell.width, height: cell.height), hidden: true))
                }
            }
        }
        if ![.menu, .voice, .keyboard].contains(kind) { look.elements += Panel.bar(kind, hasWall: hasLidar, moving: moving?.kind == kind) }
        look.held = held?.kind == kind || moving?.kind == kind
        look.locked = panes.first { $0.kind == kind }?.locked ?? false
        return look
    }

    /// Friends on the left, what was written on the right, and under it everything for an answer.
    private func chat(_ look: inout Look) {
        let book = messenger.book, all = book.latestFirst, left: CGFloat = 420, wide: CGFloat = 824
        guard let friend else {
            look.lines = [
                Line(text: "Пока никого нет", box: CGRect(x: 0, y: 260, width: 1280, height: 90), size: 64, bold: true, centred: true),
                Line(text: "На первом экране приложения нажми «Друзья», добавь друга\nи отправь ему ссылку. Там же подключается Telegram", box: CGRect(x: 0, y: 370, width: 1280, height: 110), size: 38, alpha: 0.85, centred: true),
            ]
            return
        }
        for (index, one) in all.prefix(6).enumerated() {
            let unread = book.unread(one.id), here = messenger.online.contains(one.id)
            look.elements.append(Element(action: .friend(index), box: CGRect(x: 36, y: 36 + CGFloat(index) * 134, width: 360, height: 122), title: one.name,
                                         note: unread > 0 ? "Новых: \(unread)" : one.telegram != nil ? "Telegram" : here ? "В сети" : "Не в сети", on: one.id == friend.id, colour: unread > 0 ? 0x1F6FEB : 0))
        }
        // From the newest upwards, as many as fit.
        var bottom: CGFloat = 584
        for message in book.with(friend.id).dropLast(older).reversed() {
            let caption = message.photo == nil ? message.text : message.text.replacingOccurrences(of: "[фото]", with: "").replacingOccurrences(of: "Фото", with: "").trimmingCharacters(in: .whitespaces)
            let key = message.id + (message.photo?.name ?? "")
            let size = bubbles[key] ?? message.photo.map { Panel.bubble($0, words: !caption.isEmpty) } ?? Panel.bubble(message.text, widest: 660)
            bubbles[key] = size
            let tall = min(size.height, 548)
            guard bottom - tall >= 34 else { break }
            let note = Self.clock.string(from: Date(timeIntervalSince1970: message.t)) + (message.mine ? message.arrived ? " ✓" : " …" : "")
            look.bubbles.append(Bubble(text: caption, note: note, box: CGRect(x: message.mine ? left + wide - size.width : left, y: bottom - tall, width: size.width, height: tall), mine: message.mine, photo: message.photo))
            bottom -= tall + 12
        }
        if look.bubbles.isEmpty { look.lines.append(Line(text: "Напиши \(friend.name) первым", box: CGRect(x: left, y: 280, width: wide, height: 60), size: 40, alpha: 0.7, centred: true)) }

        func keys(_ y: CGFloat, _ items: [(Element, CGFloat)]) {
            let gap: CGFloat = 14, all = items.reduce(0) { $0 + $1.1 }
            var x = left
            for (item, part) in items {
                var placed = item
                placed.box = CGRect(x: x, y: y, width: (wide - gap * CGFloat(items.count - 1)) * part / all, height: 78)
                x = placed.box.maxX + gap
                look.elements.append(placed)
            }
        }
        func key(_ action: Action, _ title: String, _ symbol: String = "", colour: UInt32 = 0, works: Bool = true, on: Bool = false) -> Element {
            Element(action: action, box: .zero, title: title, symbol: symbol, works: works, on: on, colour: colour)
        }
        let short = draft.count > 34 ? "…" + draft.suffix(33) : draft
        keys(596, [(key(.compose, draft.isEmpty ? "Написать" : short, "keyboard"), 5), (key(.dictate, dictates ? "Слушаю…" : "Сказать", "mic.fill", on: dictates), 2.2)])
        var answers: [(Element, CGFloat)] = []
        for (index, text) in Self.quick.enumerated() { answers.append((key(.quick(index), text), 1.6)) }
        answers.append((key(.older, "", "arrow.up"), 1))
        answers.append((key(.newer, "", "arrow.down", works: older > 0), 1))
        keys(680, answers)
        var last: [(Element, CGFloat)] = [(key(.send, "Отправить", "paperplane.fill", colour: 0x1F6FEB, works: !draft.isEmpty), 3)]
        last.append((key(.snap, snap.map { "\(max(1, Int(($0.at - CACurrentMediaTime()).rounded(.up))))" } ?? "Фото", "camera.fill", on: snap != nil), 2))
        if friend.telegram == nil { last.append((key(.phone, "Позвонить", "video.fill", colour: 0x2B9E4F, works: talk == .no), 3)) }
        if friend.at != nil { last.append((key(.telegram, "В Telegram", "paperplane", colour: 0x2A9BD8), 3)) }
        keys(764, last)
    }

    private var talkText: String {
        let seconds = Int(CACurrentMediaTime() - (caller.talkingSince ?? CACurrentMediaTime()))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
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
        if let wall, CACurrentMediaTime() - wall.t < 1.5 { lines[0] += String(format: " · стена: %.1f м", length(wall.point - here)) }
        lines.append(inRoom ? "Комната: \(room.state)" + (recall.state.pictures > 0 ? " · в памяти \(recall.state.metres) м²" : "") : "\(plan?.rawValue ?? "нет камеры") · \(planNotes)")
        if gain > 1.2 { lines[1] += String(format: " · темно, светлее в %.1f раза", gain) }
        if listens { lines.append("Байра: \(voice.state) · " + (heard.isEmpty ? voice.levels : "слышала «\(heard.suffix(36))»")) }
        lines.append("Листать: сожми пальцы на странице и тяни. Потерял меню: укажи в пустое место и подержи")
        return lines.joined(separator: "\n")
    }

    #if targetEnvironment(simulator)
    /// For pictures made on the build machine: there is no camera and no hand, so we pretend.
    private func rehearse() {
        let wanted = ProcessInfo.processInfo.environment["LOOK"] ?? "menu"
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            if let kind = ["youtube": Kind.web, "page": .phone, "timer": .timer, "binoculars": .binoculars, "settings": .settings, "walk": .web, "cinema": .web, "keyboard": .web, "game": .game, "camera": .camera, "lumix": .lumix][wanted] {
                if kind.isPage { run(.site(kind == .phone ? .tiktok : .youtube), on: .menu, Vec3(0, 0, -1), 0) } else { open(kind) }
            }
            if wanted == "sites" { open(.sites) }
            if wanted == "pull" { // a long page: the hand pulls it up, throws it, and the number at its top has changed
                run(.site(.instagram), on: .menu, Vec3(0, 0, -1), 0)
                Web.shared.view.loadHTMLString("<meta name=viewport content='width=device-width'><body style='margin:0;font:34px sans-serif'><script>for(let i=1;i<200;i++)document.write('<p style=\"margin:0;padding:18px;background:hsl('+i*24+' 60% 80%)\">Строка '+i+'</p>')</script>", baseURL: nil)
            }
            if wanted == "marks" { // numbers on everything that can be pressed, and one of them lights up under the finger
                run(.site(.youtube), on: .menu, Vec3(0, 0, -1), 0)
                let card = "display:inline-block;width:150px;height:84px;margin:10px;background:#456;color:#fff;font:20px sans-serif;border-radius:12px;padding:12px;text-decoration:none"
                let cards = (1...8).map { "<a href='#\($0)' style='\(card)'>Видео \($0)</a>" }.joined()
                Web.shared.view.loadHTMLString("<meta name=viewport content='width=device-width'><body style='margin:0;background:#f4f4f4'><input placeholder='Поиск' style='font:24px sans-serif;margin:12px;width:380px;height:44px'><button style='font:24px sans-serif;height:50px'>Войти</button><br>\(cards)", baseURL: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [self] in fulfil(.marks(true), CACurrentMediaTime()) }
            }
            if wanted == "paint" { // a spiral, a wave and a box, then all of it falls
                open(.paint)
                let at = Vec3(0, 0, -0.9)
                var spiral: [Vec3] = [], wave: [Vec3] = []
                for i in 0..<160 {
                    let a = Float(i) * 0.16, x: Float = 0.13 * cos(a) - 0.1, y: Float = 0.13 * sin(a), z: Float = Float(i) * 0.0016 - 0.12
                    spiral.append(at + Vec3(x, y, z))
                }
                for i in 0..<120 {
                    let part = Float(i) / 119, x: Float = part * 0.7 - 0.35, y: Float = 0.24 + 0.05 * sin(part * 20)
                    wave.append(at + Vec3(x, y, 0))
                }
                sketch.add(spiral, colour: 1, half: 0.005)
                sketch.add(wave, colour: 4, half: 0.011)
                let corner: Vec3 = at + Vec3(0.12, -0.12, 0)
                let box: [Vec3] = [Vec3(0, 0, 0), Vec3(0.2, 0, 0), Vec3(0.2, 0.2, 0), Vec3(0, 0.2, 0), Vec3(0, 0, 0), Vec3(0, 0, -0.2), Vec3(0.2, 0, -0.2), Vec3(0.2, 0, 0)]
                sketch.add(box.map { corner + $0 }, colour: 2, half: 0.005)
                sketch.add([at + Vec3(0.05, 0.1, 0.1)], colour: 5, half: 0.02)
            }
            if wanted == "chat" {
                messenger.pretend("test1", "Виталий", [(false, "Йо, ты где?"), (true, "Сижу в очках, смотрю ютуб на стене 😎"), (false, "Да ладно! Покажи, как это выглядит. Я сейчас дома, могу созвониться минут через десять"), (true, "Давай, жду")])
                messenger.pretend("test2", "Максим", [(false, "Привет")])
                let garden = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 900)).image { canvas in
                    for (index, colour) in [UIColor.systemTeal, .systemGreen, .systemYellow, .systemOrange].enumerated() {
                        colour.setFill()
                        canvas.fill(CGRect(x: index * 300, y: 0, width: 300, height: 900))
                    }
                }
                if let data = garden.jpegData(compressionQuality: 0.9), let friend = messenger.book.friend("test1") { messenger.send(photo: data, to: friend) }
                chatWith = "test1"
                open(.chat)
            }
            if wanted == "call" { // the friend calls: answer, and show everything
                messenger.pretend(ProcessInfo.processInfo.environment["FRIEND"] ?? "none", "Виталий")
                Foundation.Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in
                    if talk == .incoming, let partner = caller.partner { caller.call(partner) }
                    if talk == .on, caller.show == .nothing { caller.reveal(.all) }
                }
            }
            if ["page", "cinema"].contains(wanted) {
                Web.shared.view.loadHTMLString("<body style='margin:0;background:#063;color:#fff;font:40px sans-serif'><div style='position:absolute;inset:0;border:14px solid #fc0'></div><p style='text-align:center;margin-top:150px'>PAGE <span id=n>0</span></p><script>setInterval(()=>n.textContent++,100)</script>", baseURL: nil)
            }
            if wanted == "voice" { fulfil(.find("рик и морти", .youtube), CACurrentMediaTime()); words.until += 60 }
            if wanted == "keyboard" { // three kinds of fields: what stands in them afterwards shows whether writing works
                let box = "position:absolute;box-sizing:border-box;border:2px solid #888;border-radius:12px;padding:10px;font:26px sans-serif;"
                Web.shared.view.loadHTMLString("""
                <meta name=viewport content='width=device-width'><body style='margin:0;background:#fff'><textarea style='\(box)left:20px;top:20px;width:330px;height:110px'></textarea>
                <div contenteditable style='\(box)left:370px;top:20px;width:330px;height:110px'></div>
                <form onsubmit='n.textContent+=" sent "+q.value;return false'><input id=q type=search placeholder='Поиск' style='\(box)left:20px;top:160px;width:680px;height:60px'></form>
                <p id=n style='\(box)border:0;left:20px;top:240px;width:680px'></p>
                <script>['focusin','beforeinput','input'].forEach(w=>document.addEventListener(w,e=>{n.textContent+=' '+w[0]+(e.data||'').length}))</script>
                """, baseURL: nil)
                let steps: [() -> Void] = [
                    { Web.shared.touch(Vec2(0.25, 0.18)) }, { Web.shared.write("Привет 👋") }, { Web.shared.erase() }, { Web.shared.write("мир") },
                    { Web.shared.touch(Vec2(0.6, 0.18)) }, { Web.shared.write("Телеграмм") }, { Web.shared.erase() },
                    { Web.shared.touch(Vec2(0.5, 0.47)) }, { Web.shared.write("кизару") }, { Web.shared.enter() },
                ]
                for (number, step) in steps.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + 5 + Double(number) * 0.7, execute: step) }
            }
            if wanted == "sky" { around = 2 }
            if wanted == "cinema" { startCinema(); around = 2 }
            if wanted == "game" { play(CACurrentMediaTime()) }
            var misses = false
            let from = CACurrentMediaTime()
            Foundation.Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [self] _ in
                let t = CACurrentMediaTime() - from
                guard let pane = panes.last(where: { $0.kind != .voice }) else { return }
                if wanted == "game" { // a good shot and a bad one in turn
                    let now = CACurrentMediaTime()
                    wall = (Vec3(0, 0, -3), Vec3(0, 0, 1), now)
                    guard let target = gallery.targets.first(where: { $0.hitAt == nil && now - $0.bornAt > 0.5 }) else { return }
                    let way = normalize(target.centre(now) - here)
                    handle(now, tip: way, points: true, distance: nil, took: 0)
                    if now - flash.t > 0.9 { fire(misses ? normalize(way + Vec3(0.12, 0.16, 0)) : way, now); misses.toggle() }
                    return
                }
                if ["cinema", "voice", "call", "chat", "sites", "paint", "lumix"].contains(wanted) { return } // a finger resting on "Кино" would end the film
                if wanted == "walk" { // half a metre to the side: the windows must stay where they are
                    lock.lock()
                    latestPose = (0, Pose(place: Vec3(Float(min(0.5, t * 0.2)), 0, 0)))
                    lock.unlock()
                    return
                }
                if wanted == "keyboard", pane.kind != .keyboard { return }
                if ["menu", "keyboard"].contains(wanted), let target = pane.look.elements[safe: wanted == "menu" ? 1 : 22]?.box { // rests on a button
                    let x = Float(target.midX / pane.kind.size.width), y = Float(target.midY / pane.kind.size.height)
                    handle(CACurrentMediaTime(), tip: normalize(pane.quad.corner + pane.quad.right * x + pane.quad.down * y), points: t.truncatingRemainder(dividingBy: 1.3) < (wanted == "menu" ? 0.55 : 0.35), distance: nil, took: 0)
                    return
                }
                if wanted == "hold" {
                    let to = normalize(Vec3(Float(min(0.35, t * 0.1)), 0.1, -1))
                    tips.goal = [normalize(to + Vec3(-0.03, -0.025, 0)), normalize(to + Vec3(0.02, 0.03, 0))]
                    tips.t = CACurrentMediaTime()
                    handle(CACurrentMediaTime(), tip: nil, points: false, distance: nil, grips: t > 0.3 ? [Grip(direction: t > 0.6 ? to : Vec3(0, -0.1, -1), distance: 0.45)] : [], open: t < 0.3, took: 0)
                    return
                }
                if wanted == "pull" {
                    let down: Float = 0.55 - Float(min(0.22, max(0, t - 3) * 0.25)), closed = t > 2.6 && t < 4
                    let middle: Vec3 = pane.quad.corner + pane.quad.right / 2
                    let to: Vec3 = normalize(middle + pane.quad.down * down)
                    if closed { tips.goal = [normalize(to + Vec3(-0.012, -0.01, 0)), normalize(to + Vec3(0.012, 0.012, 0))]; tips.t = CACurrentMediaTime() }
                    handle(CACurrentMediaTime(), tip: nil, points: false, distance: nil, grips: closed ? [Grip(direction: to, distance: 0.45)] : [], open: !closed, took: 0)
                    return
                }
                let box = pane.look.elements.first?.box ?? .zero
                let x = Float(box.midX / pane.kind.size.width), y = Float(box.midY / pane.kind.size.height)
                // Never long enough to press: the picture shows a button that is filling up.
                let on = t.truncatingRemainder(dividingBy: 1.4) < 0.6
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
            "\(Phone.name), iOS \(UIDevice.current.systemVersion), версия \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))",
            inRoom ? "Комната: \(room.state), лидар \(hasLidar ? "есть" : "нет"), окон закреплено: \(kept.count)" : "Камеры: \(plan?.rawValue ?? "не работают") (\(planNotes))",
            "Палец виден: \(percent(fingers, looks)), глубина есть: \(percent(measured, fingers))",
        ]
        if closest.isFinite { lines.append(String(format: "Расстояние: от %.0f до %.0f см", closest * 100, furthest * 100)) }
        lines.append("Нажатий тычком: \(pushes), удержанием: \(holds), свайпов: \(swipes), протяжек: \(pulls), выстрелов: \(kicks), чужих рук отсеяно: \(strangers)")
        if listens {
            lines.append("Байра: \(voice.state), \(voice.levels), звали \(calls), выполнила \(orders)")
            lines.append(heard.isEmpty ? "Слов не услышала ни разу" : "Последние слова: «\(heard)»")
            if !riddles.isEmpty { lines.append("Не поняла: " + riddles.map { "«\($0)»" }.joined(separator: ", ")) }
        }
        if !caller.stats.isEmpty { lines.append("Звонок: \(caller.stats)") }
        if !Web.shared.troubles.isEmpty { lines.append("Страница: \(Web.shared.troubles)") }
        if nightMode != .auto { lines.append("Ночь: \(nightMode.title), камера меняла свет: \(switches)") }
        if felts > 0 { lines.append("Рука в темноте найдена лидаром: \(felts) раз") }
        lock.lock()
        let known = timing
        lock.unlock()
        lines.append(String(format: "Камера и датчик: снимок позже метки на %.1f мс, строки %.1f мс", known.late * 1000, known.rows * 1000))
        if let how = inRoom ? room.exposure : cameras.exposure { lines.append("Выдержка: 1/\(Int((1 / max(0.0001, how.seconds)).rounded())) с, чувствительность \(Int(how.sensitivity))") }
        let state = recall.state
        if state.pictures > 0 { lines.append("Память: \(state.metres) м², снимков \(state.pictures), \(state.sure ? "место знаю" : state.found ? "место нашла по памяти" : "место потеряла")") }
        lines.append("Нагрев: \(["нет", "слабый", "сильный", "опасный"][min(3, ProcessInfo.processInfo.thermalState.rawValue)]), экран \(UIScreen.main.maximumFramesPerSecond) Гц")
        lines.append("Датчик движения: \(motion.works ? "работает" : "молчит")")
        lines.append("Экономия: пропущено одинаковых кадров \(percent(spared, drawn)), ступень \(heat) из 3")
        lines.append(String(format: "Кадр доходит до глаз за %.0f мс", delay * 1000))
        lines.append("Экран: \(Int(Double(drawn) / seconds)) к/с, опоздало: \(percent(late, drawn)), рука: \(Int(handTime * 1000)) мс, проба: \(Int(seconds)) с")
        return lines.joined(separator: "\n")
    }
}

private extension Thing {
    var site: Site? {
        switch self {
        case .youtube: return .youtube
        case .tiktok: return .tiktok
        case .instagram: return .instagram
        case .telegram: return .telegram
        case .gmail: return .gmail
        case .x: return .x
        case .facebook: return .facebook
        case .twitch: return .twitch
        case .soundcloud: return .soundcloud
        case .google: return .google
        default: return nil
        }
    }

    var kind: Kind {
        switch self {
        case .menu: return .menu
        case .game: return .game
        case .camera: return .camera
        case .binoculars: return .binoculars
        case .timer: return .timer
        case .settings: return .settings
        case .keyboard: return .keyboard
        case .chat: return .chat
        case .paint: return .paint
        case .lumix: return .lumix
        case .plan: return .plan
        case .call: return .call
        case .sites: return .sites
        default: return site?.kind ?? .web
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
