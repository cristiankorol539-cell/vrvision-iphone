import Foundation
import Metal
import UIKit
import simd

private extension SIMD4 where Scalar == Float {
    var xyz: Vec3 { Vec3(x, y, z) }
}

/// Remembers the room while it is light. In the dark it knows where you are in it, and how everything there looks.
final class Recall {
    struct State: Equatable {
        var metres = 0, pictures = 0
        var known: Float = 0 // how much of what you look at is in a picture
        var quick = false, dark = false, sure = false, found = false
    }

    /// What the remembered room looks like from there, further to all sides than the LiDAR sees.
    struct Wide { let map: DepthMap; let pose: Pose; let time: Double }

    private static let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("room.scan")
    static var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    private let queue = DispatchQueue(label: "recall", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private let lock = NSLock()

    // Behind the lock.
    private var busy = false, lookedAt = 0.0, loading = false
    private var lostAt: Double?  // since when ARKit does not know where you are
    private var forgotten = false // he does not want the room remembered: until the next scan
    private var here: (time: Double, pose: Pose, speed: Vec3)? // in the dark, by our own count
    private var views: [(layer: Int, shot: RoomAlbum.Shot)] = []
    private var wide: Wide?, askedAt = 0.0 // only for whoever stands in the dark
    private var now = State()
    private var pictures: MTLTexture?

    // Only on the queue.
    private lazy var scan = Scan()
    private var album = RoomAlbum()
    private var prints: [(picture: Data, far: Data, across: Int)] = [] // the same pictures, small, for the disk
    private var unsureAt: Double?, doubtAt: Double?
    private var shift: (m: simd_float4x4, times: Int)? // how far the old count and the new one are apart, and how often that was found
    private var learntAt = 0.0, choseAt = 0.0, snappedAt = 0.0
    private var before: (time: Double, turn: simd_quatf)?

    var state: State { lock.lock(); defer { lock.unlock() }; return now }
    var texture: MTLTexture? { lock.lock(); defer { lock.unlock() }; return pictures }
    /// Is there enough of the room to keep it for the next time?
    var worth: Bool { lock.lock(); defer { lock.unlock() }; return loading || now.pictures >= 3 && now.metres >= 5 }

    /// Where you are, while ARKit does not know it.
    func place(_ time: Double) -> (time: Double, pose: Pose, speed: Vec3)? {
        lock.lock()
        defer { lock.unlock() }
        return here.flatMap { time - $0.time < 0.5 ? $0 : nil }
    }

    /// The pictures that show best what you look at, and in the dark the remembered shapes around you.
    func seen(dark: Bool, _ time: Double) -> (ways: [SIMD4<Float>], count: Int, wide: Wide?) {
        lock.lock()
        if dark { askedAt = time }
        let trusts = now.sure || here != nil, chosen = trusts ? views : [], around = trusts && dark ? wide : nil
        lock.unlock()
        return (chosen.flatMap { $0.shot.way($0.layer) }, chosen.count, around)
    }

    // MARK: What the camera and the LiDAR see

    /// sure: ARKit knows where you are. light: how light most of the picture is, 0...1.
    func take(_ frame: CameraFrame, _ depth: DepthFrame, _ pose: Pose, sure: Bool, sensor: simd_quatf, light: Float) {
        lock.lock()
        if sure { lostAt = nil } else if lostAt == nil { lostAt = depth.time }
        // In a place that is in no memory it would search forever with all its might.
        let lost = here == nil && depth.time - (lostAt ?? depth.time) > 5
        let due = !busy && !forgotten && depth.time - lookedAt > (sure ? 0.1 : lost ? 0.4 : 0.05)
        if due { busy = true; lookedAt = depth.time }
        lock.unlock()
        guard due else { return }
        queue.async { [self] in
            look(frame, depth, pose, sure, sensor, light)
            lock.lock()
            busy = false
            lock.unlock()
        }
    }

    private func look(_ frame: CameraFrame, _ depth: DepthFrame, _ pose: Pose, _ sure: Bool, _ sensor: simd_quatf, _ light: Float) {
        let t = depth.time
        var quick = false
        if let before, t > before.time { quick = 2 * length((before.turn.inverse * sensor).imag) / Float(t - before.time) > 0.6 }
        before = (t, sensor)
        let dark = light < 0.1
        lock.lock()
        now.quick = quick
        now.dark = dark
        now.sure = sure
        lock.unlock()

        guard sure else {
            if unsureAt == nil { unsureAt = t }
            _ = follow(depth, sensor)
            return
        }
        if let since = unsureAt {
            unsureAt = nil
            if t - since > 1 { doubtAt = t }
        }
        // ARKit is back. Does it still count as before? Otherwise the old places and the new ones would be mixed.
        if let since = doubtAt {
            if scan.count < 3000 || scan.share(depth.map, depth.lens, at: pose) > 0.6 { doubtAt = nil }
            else {
                // One look may miss or be wrong: only what many looks agree on counts.
                if let found = follow(depth, sensor) {
                    let m = recount(from: found, to: pose)
                    if let known = shift, Self.agree(known.m, m) { shift = (m, known.times + 1) } else { shift = (m, 1) }
                }
                let agreed = (shift?.times ?? 0) >= 15
                guard t - since > (agreed ? 3 : shift == nil ? 4 : 15) else { return }
                if agreed, let m = shift?.m {
                    scan.move(m)
                    album.move(m)
                    choseAt = 0
                }
                doubtAt = nil
            }
            shift = nil
        }
        lock.lock()
        here = nil
        now.found = false
        let known = now.known, asked = t - askedAt < 1
        lock.unlock()
        scan.hold(pose, sensor: sensor, time: t)
        // What is known already need not be felt again and again.
        guard t - learntAt > (asked ? 0.12 : known > 0.97 ? 0.8 : 0.2) else { return }
        learntAt = t
        if !dark { scan.learn(depth.map, depth.lens, pose) }
        let shows = album.known(depth.map, depth.lens, pose)
        if !dark, !quick, shows < 0.85, t - snappedAt > 0.35, let index = album.room(for: pose, t) { snap(frame, depth, pose, index) }
        choose(depth, pose) // after it: a new picture may lie where an old one was
        lock.lock()
        now.known = shows
        now.metres = scan.squareMetres
        now.pictures = album.shots.count
        lock.unlock()
    }

    private static func agree(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool {
        let off: Vec3 = a.columns.3.xyz - b.columns.3.xyz
        return length(off) < 0.25 && dot(a.columns.0.xyz, b.columns.0.xyz) > 0.995 && dot(a.columns.2.xyz, b.columns.2.xyz) > 0.995
    }

    /// ARKit has begun to count anew: the same room, other numbers.
    func renumber(_ m: simd_float4x4) {
        lock.lock()
        here = nil
        views = []
        wide = nil
        lock.unlock()
        queue.async { [self] in
            scan.move(m)
            album.move(m)
            unsureAt = nil
            doubtAt = nil
            shift = nil
            choseAt = 0
        }
    }

    /// He walks through the room to have it remembered.
    func listen() { lock.lock(); forgotten = false; lock.unlock() }

    private func follow(_ depth: DepthFrame, _ sensor: simd_quatf) -> Pose? {
        let found = scan.follow(depth.map, depth.lens, sensor: sensor, time: depth.time)
        lock.lock()
        if let found { here = (depth.time, found, scan.speed) } else if let old = here, depth.time - old.time > 0.5 { here = nil }
        now.found = here != nil
        lock.unlock()
        if let found, depth.time - choseAt > 0.1 { choose(depth, found) }
        return found
    }

    private func choose(_ depth: DepthFrame, _ pose: Pose) {
        choseAt = depth.time
        lock.lock()
        let asked = depth.time - askedAt < 1
        lock.unlock()
        var around: Wide?
        if asked, scan.count > 3000 {
            var map = scan.view(from: pose)
            map.metres = map.filled(within: 4)
            around = Wide(map: map, pose: pose, time: depth.time)
        }
        let chosen = around.map { album.choose($0.map, Scan.wideLens, pose, depth.time) } ?? album.choose(depth.map, depth.lens, pose, depth.time)
        lock.lock()
        wide = around
        views = chosen.filter { $0 < album.shots.count }.map { ($0, album.shots[$0]) }
        lock.unlock()
    }

    // MARK: The flat from above

    /// The plan and the little model, in the colours of the pictures. Worked out beside everything else. nil: too little is known.
    func model(_ done: @escaping ((plan: Plan, specks: [Speck])?) -> Void) {
        queue.async { [self] in
            let pieces = scan.all, shots = album.shots, pictures = texture
            DispatchQueue.global(qos: .utility).async {
                let made = Plan(pieces).map { plan in (plan: plan, specks: Self.specks(pieces, shots, pictures, plan.floor)) }
                DispatchQueue.main.async { done(made) }
            }
        }
    }

    private static func specks(_ pieces: [Scan.Piece], _ shots: [RoomAlbum.Shot], _ pictures: MTLTexture?, _ floor: Float) -> [Speck] {
        let most = 160_000, width = RoomAlbum.width, height = RoomAlbum.height
        var shown = pieces.filter { Speck.shows($0, floor: floor) }
        if shown.count > most { let all = shown; shown = (0..<most).map { all[$0 * all.count / most] } }
        var colours = shown.map { Speck.plain($0, floor: floor) }, best = [Float](repeating: 0, count: shown.count)
        if let pictures {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            for (layer, shot) in shots.enumerated() where layer < pictures.arrayLength {
                bytes.withUnsafeMutableBytes { raw in
                    guard let start = raw.baseAddress else { return }
                    pictures.getBytes(start, bytesPerRow: width * 4, bytesPerImage: width * height * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, slice: layer)
                }
                let back = shot.pose.turn.inverse
                for i in shown.indices {
                    let one = shown[i], off = one.place - shot.pose.place, away = length(off)
                    guard away > 0.4, away < 6 else { continue }
                    let clear = -dot(off, one.side) / (away * away) // from near and from straight ahead it shows most
                    guard clear > 0.03, clear > best[i], shot.sees(one.place) != nil, let at = shot.lens.project(back.act(off)) else { continue }
                    let x = min(width - 1, max(0, Int(at.x * Float(width)))), y = min(height - 1, max(0, Int(at.y * Float(height)))), j = (y * width + x) * 4
                    best[i] = clear
                    colours[i] = SIMD3(bytes[j], bytes[j + 1], bytes[j + 2])
                }
            }
        }
        return shown.indices.map { Speck(shown[$0].place, shown[$0].side, colours[$0]) }
    }

    // MARK: Pictures

    private func snap(_ frame: CameraFrame, _ depth: DepthFrame, _ pose: Pose, _ index: Int) {
        let far = depth.map.metres.map { UInt8(max(0, min(255, $0 / RoomAlbum.reach * 255))) }
        guard abs(frame.time - depth.time) < 0.001, var bytes = Self.bytes(frame.pixels) else { return }
        guard let picture = Self.jpeg(&bytes) else { return }
        Self.add(far, across: depth.map.width, to: &bytes)
        guard upload(bytes, index) else { return }
        snappedAt = depth.time
        album.put(RoomAlbum.Shot(pose: pose, lens: frame.lens, far: RoomAlbum.coarse(depth.map), usedAt: depth.time, takenAt: depth.time), at: index)
        let print = (picture: picture, far: Data(far), across: depth.map.width)
        if index < prints.count { prints[index] = print } else { prints.append(print) }
    }

    /// The camera's picture, small, as red, green and blue. The fourth byte is left for the distance.
    private static func bytes(_ pixels: CVPixelBuffer) -> [UInt8]? {
        guard CVPixelBufferGetPlaneCount(pixels) == 2 else { return nil }
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let first = CVPixelBufferGetBaseAddressOfPlane(pixels, 0), let second = CVPixelBufferGetBaseAddressOfPlane(pixels, 1) else { return nil }
        let wide = CVPixelBufferGetWidthOfPlane(pixels, 0), high = CVPixelBufferGetHeightOfPlane(pixels, 0)
        let rowLight = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0), rowTint = CVPixelBufferGetBytesPerRowOfPlane(pixels, 1)
        guard wide >= RoomAlbum.width * 2, high >= RoomAlbum.height * 2 else { return nil }
        let light = first.assumingMemoryBound(to: UInt8.self), tint = second.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 255, count: RoomAlbum.width * RoomAlbum.height * 4)
        let stepX = wide / RoomAlbum.width, stepY = high / RoomAlbum.height
        for y in 0..<RoomAlbum.height {
            let top = y * high / RoomAlbum.height, rowOut = y * RoomAlbum.width * 4
            for x in 0..<RoomAlbum.width {
                let left = x * wide / RoomAlbum.width
                var sum = 0
                for j in 0..<stepY { for i in 0..<stepX { sum += Int(light[(top + j) * rowLight + left + i]) } }
                let l = Float(sum) / Float(stepX * stepY), at = (top / 2) * rowTint + (left / 2) * 2
                let b = Float(tint[at]) - 128, r = Float(tint[at + 1]) - 128, i = rowOut + x * 4
                out[i] = UInt8(max(0, min(255, l + 1.402 * r)))
                out[i + 1] = UInt8(max(0, min(255, l - 0.344 * b - 0.714 * r)))
                out[i + 2] = UInt8(max(0, min(255, l + 1.772 * b)))
            }
        }
        return out
    }

    private static func add(_ far: [UInt8], across: Int, to bytes: inout [UInt8]) {
        let down = far.count / max(1, across)
        guard down > 0, far.count == across * down else { return }
        for y in 0..<RoomAlbum.height {
            let row = y * down / RoomAlbum.height * across
            for x in 0..<RoomAlbum.width { bytes[(y * RoomAlbum.width + x) * 4 + 3] = far[row + x * across / RoomAlbum.width] }
        }
    }

    private static func context(_ raw: UnsafeMutableRawPointer) -> CGContext? {
        CGContext(data: raw, width: RoomAlbum.width, height: RoomAlbum.height, bitsPerComponent: 8, bytesPerRow: RoomAlbum.width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    private static func jpeg(_ bytes: inout [UInt8]) -> Data? {
        bytes.withUnsafeMutableBytes { raw in
            raw.baseAddress.flatMap { context($0)?.makeImage() }.flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.85) }
        }
    }

    private func upload(_ bytes: [UInt8], _ index: Int) -> Bool {
        guard index < RoomAlbum.most else { return false }
        if texture == nil {
            let what = MTLTextureDescriptor()
            what.textureType = .type2DArray
            what.pixelFormat = .rgba8Unorm
            what.width = RoomAlbum.width
            what.height = RoomAlbum.height
            what.arrayLength = RoomAlbum.most
            what.usage = .shaderRead
            what.storageMode = .shared
            let made = MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: what)
            lock.lock()
            pictures = made
            lock.unlock()
        }
        guard let texture else { return false }
        bytes.withUnsafeBytes { raw in
            guard let start = raw.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, RoomAlbum.width, RoomAlbum.height), mipmapLevel: 0, slice: index, withBytes: start,
                            bytesPerRow: RoomAlbum.width * 4, bytesPerImage: RoomAlbum.width * RoomAlbum.height * 4)
        }
        return true
    }

    // MARK: For the next time

    private struct Saved: Codable {
        struct One: Codable {
            var turn: [Float], place: [Float], lens: [Float]
            var picture: Data, far: Data, across: Int
        }
        var pieces: Data
        var shots: [One]
    }

    /// The room is found again: what was learnt last time has the right numbers now.
    func bringBack() {
        lock.lock()
        loading = true
        lock.unlock()
        queue.async { [self] in
            load()
            lock.lock()
            loading = false
            now.metres = scan.squareMetres
            now.pictures = album.shots.count
            lock.unlock()
        }
    }

    private func load() {
        guard let packed = try? Data(contentsOf: Self.file), let data = try? (packed as NSData).decompressed(using: .lzfse),
              let saved = try? PropertyListDecoder().decode(Saved.self, from: data as Data) else { return }
        clear()
        scan.restore(saved.pieces)
        for one in saved.shots where one.turn.count == 4 && one.place.count == 3 && one.lens.count == 4 {
            guard let image = UIImage(data: one.picture)?.cgImage, one.across > 0, one.far.count % one.across == 0, one.far.count >= RoomAlbum.across * RoomAlbum.down else { continue }
            var bytes = [UInt8](repeating: 0, count: RoomAlbum.width * RoomAlbum.height * 4)
            bytes.withUnsafeMutableBytes { raw in
                guard let start = raw.baseAddress else { return }
                Self.context(start)?.draw(image, in: CGRect(x: 0, y: 0, width: RoomAlbum.width, height: RoomAlbum.height))
            }
            let far = [UInt8](one.far), index = album.shots.count
            Self.add(far, across: one.across, to: &bytes)
            guard upload(bytes, index) else { return }
            let map = DepthMap(width: one.across, height: far.count / one.across, metres: far.map { Float($0) / 255 * RoomAlbum.reach })
            let lens = Lens(matrix: simd_float3x3(Vec3(one.lens[0], 0, 0), Vec3(0, one.lens[1], 0), Vec3(one.lens[2], one.lens[3], 1)), size: Vec2(1, 1))
            let turn = simd_quatf(ix: one.turn[0], iy: one.turn[1], iz: one.turn[2], r: one.turn[3]).normalized
            album.put(RoomAlbum.Shot(pose: Pose(turn: turn, place: Vec3(one.place[0], one.place[1], one.place[2])), lens: lens, far: RoomAlbum.coarse(map), usedAt: 0, takenAt: 0), at: index)
            prints.append((one.picture, one.far, one.across))
        }
    }

    /// Belongs to ARKit's map: both are written in the same moment. Not on a thread that draws.
    func write() {
        var saved: Saved?
        queue.sync {
            guard album.shots.count == prints.count, !prints.isEmpty else { return }
            saved = Saved(pieces: scan.data, shots: zip(album.shots, prints).map { shot, print in
                let q = shot.pose.turn.vector, p = shot.pose.place, l = shot.lens.numbers
                return Saved.One(turn: [q.x, q.y, q.z, q.w], place: [p.x, p.y, p.z], lens: [l.x, l.y, l.z, l.w], picture: print.picture, far: print.far, across: print.across)
            })
        }
        let coder = PropertyListEncoder()
        coder.outputFormat = .binary
        guard let saved, let data = try? coder.encode(saved), let packed = try? (data as NSData).compressed(using: .lzfse) else { return }
        guard !isForgotten else { return } // packing takes a while
        try? (packed as Data).write(to: Self.file, options: .atomic)
        if isForgotten { leave() }
    }

    private var isForgotten: Bool { lock.lock(); defer { lock.unlock() }; return forgotten }

    /// The map on the disk is of another room now: these pictures no longer fit to it.
    func leave() { try? FileManager.default.removeItem(at: Self.file) }

    func forget() {
        lock.lock()
        forgotten = true
        lock.unlock()
        leave()
        queue.async { [self] in
            clear()
            leave() // something was still being written
            lock.lock()
            now = State()
            here = nil
            lock.unlock()
        }
    }

    private func clear() {
        scan.forget()
        album = RoomAlbum()
        prints = []
        unsureAt = nil
        doubtAt = nil
        lock.lock()
        views = []
        wide = nil
        lock.unlock()
    }
}
