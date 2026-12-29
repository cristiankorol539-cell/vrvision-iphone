import Foundation
import simd

/// A window that waits in the room until you come back.
struct Kept: Codable, Equatable {
    var kind: Int
    var anchor: UUID
    var numbers: [Float] // corner, right, down, seen from the anchor
    var site: Int? = nil // the page in it

    var quad: Quad? {
        guard numbers.count == 9 else { return nil }
        func v(_ i: Int) -> Vec3 { Vec3(numbers[i], numbers[i + 1], numbers[i + 2]) }
        return Quad(corner: v(0), right: v(3), down: v(6))
    }
}

#if canImport(ARKit) && !targetEnvironment(macCatalyst)
import ARKit
import AVFoundation

/// Apple's ARKit: knows where you are in the room, also after a walk to the kitchen and back.
/// It shows the room only through the 1x camera; that is its rule, not ours.
final class Room: NSObject, ARSessionDelegate {
    static var works: Bool { ARWorldTrackingConfiguration.isSupported }
    static var hasDepth: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }
    private static let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static let mapFile = folder.appendingPathComponent("room.map")
    private static let listFile = folder.appendingPathComponent("room.json")

    var onFrame: ((CameraFrame, Pose) -> Void)?
    var onDepth: ((DepthFrame) -> Void)?
    var onBack: (([Kept], simd_float4x4) -> Void)? // the saved room is found again; its places have other numbers now
    var onNew: ((simd_float4x4) -> Void)?          // it is not found: everything starts afresh, with other numbers, too
    var head: ((Double) -> simd_quatf)?            // from the motion sensor: it goes on while ARKit is lost
    var onSaved: ((Bool) -> Void)?                 // the map is on the disk; false: without a memory of how the room looks
    /// Only for whoever is told of a frame, on the same thread: the places in it can be trusted.
    var sure: Bool { normal && searching == nil }

    private let session = ARSession()
    private let queue = DispatchQueue(label: "room", qos: .userInteractive, autoreleaseFrequency: .workItem)
    private let lock = NSLock()
    private var anchors: [UUID: simd_float4x4] = [:]
    private var pins: [UUID: ARAnchor] = [:]
    private var text = "осматриваюсь"
    private var searching: Double? // since when we look for the saved room
    private var foundAt: Double?   // since when we are in it again
    private var elsewhere = false  // this is not the saved room
    private var saved: [Kept]?     // what lies in the files
    private let disk = DispatchQueue(label: "room.disk", qos: .utility)
    private var depth = true
    private var depthAt = 0.0
    private var looked = 0.0, notedAt = 0.0 // how long we looked for the old room, only while something could be seen
    private var fresh = false, normal = false
    private var last: (t: Double, pose: Pose)? // in the picture before
    private var left: (t: Double, pose: Pose, head: simd_quatf)? // where you were when ARKit began anew
    private var change = matrix_identity_float4x4
    private var limit: Double?, briskAt = 0.0
    private var owed = false // he has walked through his flat, but it is not on the disk yet
    private var way: ARWorldTrackingConfiguration?
    private var inDark = false, helped = false
    private var failures = 0
    private var over = false // you have left: nothing may start the camera again

    var state: String { lock.lock(); defer { lock.unlock() }; return text }
    func transform(_ id: UUID) -> simd_float4x4? { lock.lock(); defer { lock.unlock() }; return anchors[id] }

    /// again: look for the room of the last time, also when no window hangs in it.
    func start(depth: Bool, again: Bool) {
        self.depth = depth
        session.delegate = self
        session.delegateQueue = queue
        queue.async { [self] in
            let map = (try? Data(contentsOf: Self.mapFile)).flatMap { try? NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: $0) }
            run(Self.list().isEmpty && !again ? nil : map)
        }
    }

    private static func list() -> [Kept] {
        (try? Data(contentsOf: listFile)).flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
    }

    private func run(_ map: ARWorldMap?) {
        let way = ARWorldTrackingConfiguration()
        way.worldAlignment = .gravity
        way.isLightEstimationEnabled = false // nobody asks for it
        if depth, Self.hasDepth { way.frameSemantics = .sceneDepth }
        way.initialWorldMap = map
        searching = map == nil ? nil : ProcessInfo.processInfo.systemUptime
        self.way = way
        go([.resetTracking, .removeExistingAnchors])
    }

    /// How the camera takes its pictures now. It tells whether the room is dark, whatever the picture looks like.
    var exposure: (seconds: Double, sensitivity: Float)? {
        ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera.map { ($0.exposureDuration.seconds, $0.iso) }
    }

    /// night: half as many pictures, and each of them gets twice the light. For that the picture stops for a moment,
    /// so only you decide about it. help: more light in every picture; that changes nothing else.
    func dark(_ on: Bool, help: Bool) {
        queue.async { [self] in
            let light = on && help
            defer { helped = light }
            guard on != inDark else { if light != helped { helped = light; expose(after: 0) }; return }
            helped = light
            inDark = on
            if searching == nil { way?.initialWorldMap = nil }
            go([]) // the room and its windows stay as they are
        }
    }

    private func go(_ options: ARSession.RunOptions) {
        guard let way, !over else { return }
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        if let usual = formats.first {
            let slow = formats.first { $0.framesPerSecond == 30 && $0.imageResolution == usual.imageResolution && $0.captureDeviceType == usual.captureDeviceType }
            way.videoFormat = inDark ? slow ?? usual : usual
        }
        session.run(way, options: options)
        briskAt = ProcessInfo.processInfo.systemUptime + 3
        expose(anew: true)
    }

    /// In good light every picture is taken quicker: less is smeared when the head turns, and lamps do not flicker.
    /// Where it gets darker the camera needs its time again.
    private func quicken(_ time: Double) {
        guard time > briskAt, let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        briskAt = time + 0.5
        let format = device.activeFormat
        let wanted = inDark ? nil : Shutter.limit(seconds: device.exposureDuration.seconds, sensitivity: device.iso, limit: limit, most: format.maxISO)
        guard wanted != limit else { return }
        let next = wanted.map { CMTime(seconds: $0, preferredTimescale: 60_000) }
        if let next, next <= format.minExposureDuration || next >= format.maxExposureDuration { return }
        guard (try? device.lockForConfiguration()) != nil else { return }
        device.activeMaxExposureDuration = next ?? .invalid
        device.unlockForConfiguration()
        limit = wanted
    }

    /// Where you are now by the old count: the sensor knows how the head has turned meanwhile.
    private func still(_ old: Pose, _ then: simd_quatf, _ time: Double) -> Pose {
        guard let now = head?(time) else { return old }
        return Pose(turn: (old.turn * (then.inverse * now)).normalized, place: old.place)
    }

    private func expose(after wait: Double = 0.7, anew: Bool = false) {
        // ARKit sets the camera itself when it starts, so ask a moment later.
        queue.asyncAfter(deadline: .now() + wait) { [self] in
            guard let device = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera, (try? device.lockForConfiguration()) != nil else { return }
            device.setExposureTargetBias(helped ? min(2, device.maxExposureTargetBias) : 0)
            if anew { device.activeMaxExposureDuration = .invalid; limit = nil } // the time before may have left its limit
            device.unlockForConfiguration()
        }
    }

    func pin(_ transform: simd_float4x4) -> UUID {
        let anchor = ARAnchor(name: "window", transform: transform)
        lock.lock()
        anchors[anchor.identifier] = transform
        pins[anchor.identifier] = anchor
        lock.unlock()
        session.add(anchor: anchor)
        return anchor.identifier
    }

    func unpin(_ id: UUID) {
        lock.lock()
        anchors[id] = nil
        let anchor = pins.removeValue(forKey: id)
        lock.unlock()
        if let anchor { session.remove(anchor: anchor) }
    }

    /// Remembers the room and the windows in it, for the next time.
    /// again: the same windows, but by now ARKit knows the room better. memory: how the room looks is kept, too. scanned: he has asked for it.
    func save(_ kept: [Kept], again: Bool = false, memory: Bool = false, scanned: Bool = false, then: @escaping () -> Void = {}) {
        queue.async { [self] in
            // The old room is not found yet, or nothing hangs in the new one: keep the old one.
            let empty = kept.isEmpty && !memory
            if scanned, memory { owed = true } else if empty { owed = false }
            let walked = scanned || (owed && memory) // it did not work at once: the next time counts as his walk, too
            guard searching == nil, normal || empty || walked, !(elsewhere && kept.isEmpty && !walked), again || kept != saved else { then(); return }
            // He has walked through his flat once: only another walk may take its place, not a window in a strange room.
            guard !(elsewhere && Recall.exists && !(walked && memory)) else { then(); return }
            guard !empty else {
                try? Data("[]".utf8).write(to: Self.listFile, options: .atomic)
                saved = kept
                then()
                return
            }
            session.getCurrentWorldMap { [self] map, _ in
                then() // the camera may rest now, the file can wait
                // Packing the map takes a moment: not on a thread that draws.
                disk.async { [self] in
                    // Places of windows that are gone would pile up in the file.
                    map?.anchors.removeAll { one in one.name == "window" && !kept.contains { $0.anchor == one.identifier } }
                    if let map, let data = try? NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true),
                       let list = try? JSONEncoder().encode(kept),
                       (try? data.write(to: Self.mapFile, options: .atomic)) != nil,
                       (try? list.write(to: Self.listFile, options: .atomic)) != nil {
                        onSaved?(memory)
                        queue.async { [self] in saved = kept; elsewhere = false; if memory { owed = false } }
                    }
                }
            }
        }
    }
    func stop() {
        session.pause() // at once: another camera may be waiting for this one
        queue.async { [self] in over = true; session.pause() }
    }

    // MARK: What ARKit tells

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let camera = frame.camera
        let size = Vec2(Float(camera.imageResolution.width), Float(camera.imageResolution.height))
        let lens = Lens(matrix: camera.intrinsics, size: size)
        let m = camera.transform
        let found = Pose(turn: simd_quatf(m), place: Vec3(m.columns.3.x, m.columns.3.y, m.columns.3.z))
        var pose = found
        // ARKit has begun anew and is not sure yet: until then the windows stay where they are.
        if let left { if case .normal = camera.trackingState {} else { pose = still(left.pose, left.head, frame.timestamp) } }
        onFrame?(CameraFrame(pixels: frame.capturedImage, time: frame.timestamp, lens: lens), pose)
        note(frame, pose) // after it: who hears of a new room asks for the place of the head
        last = (frame.timestamp, pose)
        quicken(frame.timestamp)

        guard let pixels = frame.sceneDepth?.depthMap, frame.timestamp - depthAt > 0.03 else { return }
        depthAt = frame.timestamp
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixels) else { return }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels), rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        var metres = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: Float.self)
            for x in 0..<width where row[x].isFinite && row[x] > 0.05 { metres[y * width + x] = row[x] }
        }
        // ARKit already laid the depth over the picture: the same lens, no shift.
        onDepth?(DepthFrame(map: DepthMap(width: width, height: height, metres: metres), time: frame.timestamp, lens: lens, toDepth: Rigid(), exact: true))
    }

    private func note(_ frame: ARFrame, _ pose: Pose) {
        let time = frame.timestamp, step = min(0.1, max(0, time - notedAt))
        notedAt = time
        normal = false
        var now: String
        switch frame.camera.trackingState {
        case .normal:
            now = "держу комнату"
            normal = true
            failures = 0
            looked = 0
            if fresh {
                fresh = false
                let way = left.map { recount(from: still($0.pose, $0.head, time), to: pose) } ?? matrix_identity_float4x4
                left = nil
                onNew?(way)
            }
            if searching != nil {
                // The windows' places come with the room or a moment after it.
                keep(frame.anchors)
                if foundAt == nil { change = last.map { recount(from: still($0.pose, head?($0.t) ?? $0.pose.turn, time), to: pose) } ?? matrix_identity_float4x4 }
                let list = Self.list(), since = foundAt ?? time
                foundAt = since
                if list.allSatisfy({ transform($0.anchor) != nil }) || time - since > 3 {
                    searching = nil
                    saved = list
                    onBack?(list, change)
                } else { now = "вешаю окна на место" }
            }
        case .notAvailable: now = "комнату не вижу"
        case .limited(.relocalizing):
            now = "ищу прежнюю комнату, осмотрись"
            // Not while the phone is on its way into the goggles and sees nothing.
            if frame.rawFeaturePoints.map({ $0.points.count > 50 }) ?? true { looked += step }
        case .limited(.excessiveMotion): now = "слишком быстро"
        case .limited(.insufficientFeatures): now = "мало деталей или темно"
        case .limited: now = "осматриваюсь"
        }
        if looked > 30 {
            looked = 0
            now = "новая комната"
            elsewhere = true
            fresh = true
            left = (time, pose, head?(time) ?? pose.turn)
            run(nil)
        }
        lock.lock()
        text = now
        lock.unlock()
    }

    func session(_ session: ARSession, didAdd new: [ARAnchor]) { keep(new) }
    func session(_ session: ARSession, didUpdate changed: [ARAnchor]) { keep(changed) }

    private func keep(_ some: [ARAnchor]) {
        lock.lock()
        for one in some where one.name == "window" {
            anchors[one.identifier] = one.transform
            pins[one.identifier] = one
        }
        lock.unlock()
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        lock.lock()
        text = error.localizedDescription
        lock.unlock()
        failures += 1
        let wait: Double = failures > 3 ? 5 : 1 // never give up: the picture would stand still for good
        inDark = false // the usual way always worked
        helped = false
        queue.asyncAfter(deadline: .now() + wait) { [self] in
            if searching == nil { way?.initialWorldMap = nil } // do not look for the old room again
            go([])
        }
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
    func sessionInterruptionEnded(_ session: ARSession) { expose() }
}
#else
/// Where there is no ARKit.
final class Room {
    static let works = false, hasDepth = false
    var onFrame: ((CameraFrame, Pose) -> Void)?
    var onDepth: ((DepthFrame) -> Void)?
    var onBack: (([Kept], simd_float4x4) -> Void)?
    var onNew: ((simd_float4x4) -> Void)?
    var head: ((Double) -> simd_quatf)?
    let state = ""
    func transform(_ id: UUID) -> simd_float4x4? { nil }
    var onSaved: ((Bool) -> Void)?
    let sure = false
    func start(depth: Bool, again: Bool) {}
    func pin(_ transform: simd_float4x4) -> UUID { UUID() }
    func unpin(_ id: UUID) {}
    func save(_ kept: [Kept], again: Bool = false, memory: Bool = false, scanned: Bool = false, then: @escaping () -> Void = {}) { then() }
    var exposure: (seconds: Double, sensitivity: Float)? { nil }
    func dark(_ on: Bool, help: Bool) {}
    func stop() {}
}
#endif