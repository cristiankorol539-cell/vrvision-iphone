import MetalKit
import UIKit
import WebKit
import simd

/// The same order as in Shader.swift.
private struct Uniforms {
    var warp = matrix_identity_float3x3
    var toDepth = matrix_identity_float3x3
    var toZoom = matrix_identity_float3x3
    var layout = SIMD4<Float>(repeating: 0)
    var optics = SIMD4<Float>(repeating: 0)
    var video = SIMD4<Float>(repeating: 0)
    var depth = SIMD4<Float>(repeating: 0)
    var zoom = SIMD4<Float>(repeating: 0)
    var cursor = SIMD4<Float>(repeating: 0)
    var show = SIMD4<Float>(repeating: 0)
    var binoculars = SIMD4<Float>(repeating: 0)
    var apart = SIMD4<Float>(repeating: 0)
    var sky = matrix_identity_float3x3
    var place = SIMD4<Float>(repeating: 0)
    var dark = SIMD4<Float>(1, 0, 0, 0)
    var lean = simd_float3x3(diagonal: .zero)
    var step = SIMD4<Float>(repeating: 0)
}

private struct Small {
    var place = matrix_identity_float4x4
    var how = SIMD4<Float>(repeating: 0)
}

private struct PaneUniforms {
    var place = matrix_identity_float3x3
    var look = SIMD4<Float>(repeating: 0)
    var box = SIMD4<Float>(repeating: 0)
    var touch = SIMD4<Float>(repeating: 0)
    var size = SIMD4<Float>(repeating: 1)
}

/// Three textures in turn: one may still be on its way to the screen while the next is filled.
private final class TextureRing {
    private let textures: [MTLTexture]
    private var index = 0
    var current: MTLTexture { textures[index] }

    init?(_ device: MTLDevice, _ format: MTLPixelFormat, width: Int, height: Int, mipmaps: Bool) {
        let what = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: mipmaps)
        what.usage = .shaderRead
        what.storageMode = .shared
        textures = (0..<3).compactMap { _ in device.makeTexture(descriptor: what) }
        if textures.count < 3 { return nil }
    }

    func fill(_ bytes: UnsafeRawPointer, rowBytes: Int) {
        prepare(bytes, rowBytes: rowBytes)
        advance()
    }

    /// Fills the next one, beside the main thread; nobody looks at it before advance().
    func prepare(_ bytes: UnsafeRawPointer, rowBytes: Int) {
        let next = textures[(index + 1) % textures.count]
        next.replace(region: MTLRegionMake2D(0, 0, next.width, next.height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: rowBytes)
    }

    func advance() { index = (index + 1) % textures.count }
}

/// The same order as Stroke in the shader.
private struct Stroke {
    var place = matrix_identity_float4x4
    var paint = SIMD4<Float>(repeating: 1), how = SIMD4<Float>(repeating: 0)
}

/// The drawn picture of one window.
private final class PaneArt {
    let textures: TextureRing
    let canvas: CGContext
    var drawn: Look?
    var busy = false, ready = false, filled = false // painted beside the main thread, so that no picture comes late

    init?(_ device: MTLDevice, _ kind: Kind) {
        let width = Int(kind.size.width), height = Int(kind.size.height)
        guard let textures = TextureRing(device, .rgba8Unorm, width: width, height: height, mipmaps: true),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // UIKit draws from the top down.
        canvas.translateBy(x: 0, y: CGFloat(height))
        canvas.scaleBy(x: 1, y: -1)
        self.textures = textures
        self.canvas = canvas
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    private let world: World
    private let stage: WebStage, friend: WebStage
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let room: MTLRenderPipelineState
    private let window: MTLRenderPipelineState
    private let cursor: MTLRenderPipelineState
    private let shots: MTLRenderPipelineState
    private let thread: MTLRenderPipelineState
    private var spools: [Int: MTLBuffer] = [:] // the points of the finished lines
    private var checkedAt = 0.0
    private var counted = 0, slow = 0, calmUntil = 0.0 // pictures since then; how often in a row there were too few
    private var heat = 0 // see step()
    private var sparing = false
    private var ahead = 1.0 / 60 // how long it takes until a picture is seen: measured, see learn()
    private var drew = (at: 0.0, picture: 0.0, pose: Pose()) // the last picture on the screen: when, from which one of the camera, seen from where
    private var base = Pose(), stirredAt = 0.0, rests = false // nothing has happened since then: the goggles lie on a table
    private var dimmedAt = -1.0 // the camera's picture that is in light now
    private var pageShown = true, callShown = true
    private let cache: CVMetalTextureCache
    private var art: [Kind: PaneArt] = [:]
    private let painter = DispatchQueue(label: "art", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private var depthTextures: TextureRing?
    private var depthTime = 0.0
    private var wideTextures: TextureRing?, wideTime = 0.0
    private let empty: MTLTexture, noAlbum: MTLTexture
    private let haze: MTLRenderPipelineState
    private let dots: MTLRenderPipelineState
    private let speck: MTLRenderPipelineState, laid: MTLRenderPipelineState, nearest: MTLDepthStencilState // the little model of the flat
    private var sheets: (colour: MTLTexture, depth: MTLTexture)?, speckBuffer: (number: Int, count: Int, buffer: MTLBuffer)?
    private let light: MTLTexture // the camera's picture, tiny: for what lies beyond its edge

    struct Failure: LocalizedError { let errorDescription: String? }

    init(view: MTKView, world: World, stage: WebStage, friend: WebStage) throws {
        self.world = world
        self.stage = stage
        self.friend = friend
        guard let device = view.device, let queue = device.makeCommandQueue(),
              let blank = TextureRing(device, .rgba8Unorm, width: 1, height: 1, mipmaps: false)
        else { throw Failure(errorDescription: "графика не запустилась") }
        blank.fill([UInt8](repeating: 0, count: 4), rowBytes: 4)

        let library = try device.makeLibrary(source: Shader.source, options: nil)
        func pipeline(_ name: String, over: Bool, format: MTLPixelFormat? = nil, corners: String = "screenCorner", deep: Bool = false) throws -> MTLRenderPipelineState {
            let what = MTLRenderPipelineDescriptor()
            if deep { what.depthAttachmentPixelFormat = .depth32Float }
            what.vertexFunction = library.makeFunction(name: corners)
            what.fragmentFunction = library.makeFunction(name: name)
            what.colorAttachments[0].pixelFormat = format ?? view.colorPixelFormat
            if over {
                what.colorAttachments[0].isBlendingEnabled = true
                what.colorAttachments[0].sourceRGBBlendFactor = .one
                what.colorAttachments[0].sourceAlphaBlendFactor = .one
                what.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                what.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: what)
        }
        room = try pipeline("picture", over: false)
        window = try pipeline("pane", over: true)
        cursor = try pipeline("cursor", over: true)
        shots = try pipeline("shots", over: true)
        thread = try pipeline("threadLight", over: true, corners: "threadCorner")
        dots = try pipeline("dots", over: true)
        speck = try pipeline("speckLight", over: false, format: .rgba8Unorm, corners: "speckCorner", deep: true)
        laid = try pipeline("laid", over: true)
        let first = MTLDepthStencilDescriptor()
        first.depthCompareFunction = .less
        first.isDepthWriteEnabled = true
        guard let sorted = device.makeDepthStencilState(descriptor: first) else { throw Failure(errorDescription: "графика не запустилась") }
        nearest = sorted
        haze = try pipeline("haze", over: false, format: .rgba16Float) // fine steps: at night it is made much lighter
        let tiny = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 64, height: 48, mipmapped: true)
        tiny.usage = [.shaderRead, .renderTarget]
        tiny.storageMode = .private
        let nothing = MTLTextureDescriptor()
        nothing.textureType = .type2DArray
        nothing.usage = .shaderRead
        guard let light = device.makeTexture(descriptor: tiny), let noAlbum = device.makeTexture(descriptor: nothing) else { throw Failure(errorDescription: "графике не хватило памяти") }
        self.light = light
        self.noAlbum = noAlbum

        var made: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &made)
        guard let pictures = made else { throw Failure(errorDescription: "графика не принимает картинку с камеры") }
        self.device = device
        self.queue = queue
        cache = pictures
        empty = blank.current
        super.init()
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    /// Fewer pictures by the phone's own wish, or by yours.
    private var thrifty: Bool { world.spares || ProcessInfo.processInfo.isLowPowerModeEnabled }

    /// How much has to be saved. 1: a little warm, a nearly empty battery, or somebody wants to save. 2: hot. 3: the phone is about to help itself.
    private func step() -> Int {
        let state = ProcessInfo.processInfo.thermalState
        if state == .critical { return 3 }
        if state == .serious { return 2 }
        let phone = UIDevice.current, level = phone.batteryLevel // below 0: unknown
        let low = level >= 0 && level < 0.2 && phone.batteryState == .unplugged
        return state == .fair || low || thrifty ? 1 : 0
    }

    /// 120 pictures a second, but not in a phone that is already hot, and not on a table.
    private func pace(_ view: MTKView, _ now: Double) {
        let real = Double(counted) / max(0.1, now - checkedAt), most = UIScreen.main.maximumFramesPerSecond
        counted = 0
        checkedAt = now
        heat = step()
        world.cool(heat, rests: rests)
        // Now 80, now 110 a second looks jerky: an even 60 is smoother. After a while it may try again.
        if view.preferredFramesPerSecond > 60, real > 5, real < Double(view.preferredFramesPerSecond) * 0.85 { slow += 1 } else { slow = 0 }
        if slow >= 2 { slow = 0; calmUntil = now + 90 }
        if heat > 1 { calmUntil = max(calmUntil, now + 30) } // or it would go to and fro
        sparing = thrifty
        let few = rests || now < calmUntil || sparing
        let wanted = few ? min(60, most) : most
        if view.preferredFramesPerSecond != wanted { view.preferredFramesPerSecond = wanted; slow = 0 }
    }

    /// How long the last picture really took to the screen. Slowly, so that nothing trembles.
    private func learn(_ delay: Double) {
        guard delay > 0.004, delay < 0.07 else { return } // it was never shown (its time is 0 then), or something had stopped for a moment
        ahead += (min(0.045, max(0.008, delay)) - ahead) * 0.02
        world.delay = ahead
    }

    /// True: this picture would look like the last one, so it is left out. Nothing else saves that much.
    /// While the head is still, the camera's own pictures are enough. As soon as it turns by a third of a dot, every picture is drawn again.
    private func same(_ pose: Pose, _ view: MTKView, _ now: Double) -> Bool {
        let calm = world.calm(now)
        let swayed: Float = 2 * length((base.turn.inverse * pose.turn).imag), strayed: Float = length(pose.place - base.place)
        if !calm || swayed > 0.003 || strayed > 0.004 { stirredAt = now; base = pose }
        // On a table: 45 seconds without the smallest movement. A head is never that still.
        let watched = world.casts != .nothing || world.panes.contains { $0.kind == .lumix || $0.kind == .binoculars }
        let lies = !watched && now - stirredAt > 45 && world.motion.still(now) > 45
        if lies != rests { rests = lies; pace(view, now) }

        let limits: [Float] = [0.0004, 0.0009, 0.0013, 0.0026] // radians: a third of a dot, two thirds, one, two
        let limit: Float = rests ? 0.0026 : limits[heat], wait: Double = rests ? 0.095 : 0.03
        let turned: Float = 2 * length((drew.pose.turn.inverse * pose.turn).imag), went: Float = length(pose.place - drew.pose.place)
        var changed = !calm || turned > limit || now - drew.at > wait
        if rests || heat > 1 { changed = changed || went > limit } else { changed = changed || world.frame?.time != drew.picture }
        guard changed else { world.spared += 1; return true }
        drew.at = now
        drew.pose = pose
        return false
    }

    /// Where on the screen these points are, for each eye, with a little margin. rim: around something, seen from the head.
    private static func parts(_ rim: [Vec3], _ shift: Float, _ layout: ViewLayout, _ wide: Int, _ tall: Int) -> [MTLScissorRect] {
        let size = Vec2(Float(wide), Float(tall)), half = layout.stereo ? wide / 2 : wide
        var all: [MTLScissorRect] = []
        for eye in 0..<(layout.stereo ? 2 : 1) {
            let map = EyeMap(layout: layout, size: size, parallax: eye == 0 ? shift : -shift)
            let aside: Float = eye == 0 ? 0 : size.x / 2 * (1 - layout.shift)
            var low = Vec2(repeating: .infinity), high = Vec2(repeating: -.infinity)
            for one in rim {
                guard let at = map.place(one) else { return [MTLScissorRect(x: 0, y: 0, width: wide, height: tall)] } // partly behind you
                low = simd_min(low, at)
                high = simd_max(high, at)
            }
            let first = half * eye, last = half * (eye + 1)
            let left: Float = max(Float(first), low.x + aside - 12), right: Float = min(Float(last), high.x + aside + 12)
            let top: Float = max(0, low.y - 12), bottom: Float = min(size.y, high.y + 12)
            guard right - left >= 1, bottom - top >= 1 else { continue }
            let x = Int(left), y = Int(top)
            all.append(MTLScissorRect(x: x, y: y, width: min(last, Int(right) + 1) - x, height: min(tall, Int(bottom) + 1) - y))
        }
        return all
    }

    private static func rim(_ quad: Quad, _ back: simd_quatf) -> [Vec3] {
        let c = quad.corners
        return (0..<16).map { i -> Vec3 in
            let from = c[i / 4], to = c[(i / 4 + 1) % 4], part = Float(i % 4) / 4
            return back.act(from + (to - from) * part)
        }
    }

    /// Around a dot. middle: x, y at z = -1.
    private static func rim(_ middle: Vec2, _ radius: Float) -> [Vec3] {
        (0..<8).map { i -> Vec3 in
            let a = Float(i) * Float.pi / 4
            return Vec3(middle.x + radius * cos(a), middle.y + radius * sin(a), -1)
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    /// Makes the tiny picture of this very moment, and its still smaller copies.
    private func dim(_ video: MTLTexture, _ tint: MTLTexture, _ depth: MTLTexture, _ uniforms: Uniforms, _ commands: MTLCommandBuffer) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = light
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var u = uniforms
        encoder.setRenderPipelineState(haze)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(video, index: 0)
        encoder.setFragmentTexture(depth, index: 1)
        encoder.setFragmentTexture(tint, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        guard let blit = commands.makeBlitCommandEncoder() else { return false }
        blit.generateMipmaps(for: light)
        blit.endEncoding()
        return true
    }

    /// The little flat on a sheet of its own: there the nearest piece wins.
    private func built(_ model: World.Model, _ u: Uniforms, _ depth: MTLTexture, _ size: CGSize, _ commands: MTLCommandBuffer) -> MTLTexture? {
        let wide = Int(size.width), high = Int(size.height), stride = MemoryLayout<Speck>.stride
        guard wide > 1, high > 0, !model.specks.isEmpty else { return nil }
        if sheets?.colour.width != wide || sheets?.colour.height != high {
            let what = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: wide, height: high, mipmapped: false)
            what.usage = [.shaderRead, .renderTarget]
            what.storageMode = .private
            let deep = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: wide, height: high, mipmapped: false)
            deep.usage = .renderTarget
            deep.storageMode = .private
            guard let first = device.makeTexture(descriptor: what), let second = device.makeTexture(descriptor: deep) else { return nil }
            sheets = (first, second)
        }
        if speckBuffer?.number != model.number {
            guard let made = device.makeBuffer(bytes: model.specks, length: model.specks.count * stride, options: .storageModeShared) else { return nil }
            speckBuffer = (model.number, model.specks.count, made)
        }
        guard let sheets, let speckBuffer else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = sheets.colour
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = sheets.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = u
        encoder.setRenderPipelineState(speck)
        encoder.setDepthStencilState(nearest)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(depth, index: 1)
        let two = u.layout.x > 0.5, half = two ? wide / 2 : wide, dots = Float(high) / 2 / max(0.05, u.layout.z)
        for eye in two ? [Float(1), -1] : [0] {
            let left = eye < 0 ? half : 0
            encoder.setViewport(MTLViewport(originX: Double(left), originY: 0, width: Double(half), height: Double(high), znear: 0, zfar: 1))
            encoder.setScissorRect(MTLScissorRect(x: left, y: 0, width: half, height: high))
            var small = Small(place: model.place, how: SIMD4(model.grain * 1.35, eye, dots, model.shown))
            encoder.setVertexBytes(&small, length: MemoryLayout<Small>.stride, index: 1)
            encoder.setVertexBuffer(speckBuffer.buffer, offset: 0, index: 2)
            encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: speckBuffer.count)
            if !model.figure.isEmpty, model.figure.count * stride <= 4096 {
                small.how.x = model.grain * 3.4
                encoder.setVertexBytes(&small, length: MemoryLayout<Small>.stride, index: 1)
                encoder.setVertexBytes(model.figure, length: model.figure.count * stride, index: 2)
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: model.figure.count)
            }
        }
        encoder.endEncoding()
        return sheets.colour
    }

    func draw(in view: MTKView) {
        // The picture will be seen a moment later: turn it to where the head will be by then.
        let began = CACurrentMediaTime(), now = began + ahead
        world.tick(now)
        counted += 1
        if now - checkedAt > 2 { pace(view, now) }
        let pose = world.pose(at: now)
        if same(pose, view, now) { return }
        guard let commands = queue.makeCommandBuffer() else { return }
        let panes = world.panes
        for pane in panes { draw(pane, commands) }
        // The web page is an ordinary view: it must move together with the picture under it.
        let withPage = panes.contains { $0.kind.hasPage }
        if let layer = view.layer as? CAMetalLayer, layer.presentsWithTransaction != withPage { layer.presentsWithTransaction = withPage }
        let head = pose.turn, back = head.inverse
        var u = Uniforms()
        var video = empty, depth = empty, closer = empty, tint = empty
        var kept: [CVMetalTexture] = []
        var halfTangent = ViewLayout.usualHalfTangent
        var aspect: Float = 4.0 / 3

        if let frame = world.frame, let made = texture(of: frame.pixels), let picture = CVMetalTextureGetTexture(made) {
            kept.append(made)
            video = picture
            if CVPixelBufferGetPlaneCount(frame.pixels) == 2, let second = texture(of: frame.pixels, colour: true), let colours = CVMetalTextureGetTexture(second) {
                kept.append(second)
                tint = colours
                u.apart.w = 1
            }
            aspect = Float(picture.width) / Float(picture.height)
            halfTangent = 0.5 / frame.lens.focal.y
            u.video = frame.lens.numbers
            let taken = world.taken(frame.time), rows = world.rows, then = world.pose(at: taken)
            u.warp = simd_float3x3(then.turn.inverse * head)
            // The lower rows were taken later than the upper ones.
            if abs(rows) > 0.0005 {
                u.lean = simd_float3x3(world.pose(at: taken + rows / 2).turn.inverse * head) - simd_float3x3(world.pose(at: taken - rows / 2).turn.inverse * head)
            }
            // And you have gone on a little since then: near things move more than far ones.
            let went: Vec3 = pose.place - then.place, far: Float = length(went)
            if far > 0.0005 { u.step = SIMD4(back.act(went * min(1, 0.08 / far)), 1) }
            u.show.x = 1
            drew.picture = frame.time
        }
        let seen = world.wholeDepth
        var memory = [SIMD4<Float>](repeating: .zero, count: 13), album = noAlbum, beside = empty // how the room looks in the light
        if let seen, let ready = depthTexture(seen) {
            let felt = world.pose(at: world.inRoom ? world.taken(seen.time) : seen.time)
            if let known = world.memory(from: felt, pose, began) {
                memory = known.list
                if let pictures = world.recall.texture { album = pictures } else { memory[0].x = 0 }
                if let around = known.wide {
                    if wideTextures == nil { wideTextures = TextureRing(device, .r32Float, width: Scan.wide, height: Scan.high, mipmaps: false) }
                    if around.time != wideTime { wideTime = around.time; wideTextures?.fill(around.map.metres, rowBytes: Scan.wide * 4) }
                    if let made = wideTextures { beside = made.current } else { memory[0].w = 0 }
                }
            }
            depth = ready
            u.depth = seen.lens.numbers
            u.toDepth = seen.toDepth.rotation * simd_float3x3(felt.turn.inverse * head)
            u.apart = SIMD4(seen.toDepth.shift, u.apart.w)
            u.show.y = 1
            u.show.z = world.painted ? 2 : world.colours ? 1 : 0
        }
        let zoom = world.zoom
        let plain: Float = heat > 2 ? 2 : (heat > 1 || sparing ? 1 : 0)
        u.binoculars = SIMD4(zoom, 0.42, 0, plain)
        if zoom > 0, let seen, let frame = world.closer, now - frame.time < 1, // a moment without a new one: better the last than another camera's
           let made = texture(of: frame.pixels), let picture = CVMetalTextureGetTexture(made) {
            kept.append(made)
            closer = picture
            u.zoom = frame.lens.numbers
            u.toZoom = seen.toDepth.rotation * simd_float3x3(world.pose(at: frame.time).turn.inverse * head)
            u.binoculars.z = 1
        }

        let settings = world.settings
        let size = Vec2(Float(max(view.bounds.width, 1)), Float(max(view.bounds.height, 1)))
        let layout = ViewLayout.make(stereo: settings.twoEyes, width: size.x, height: size.y, halfTangent: halfTangent, aspect: aspect, eyes: settings.eyes, larger: world.larger)
        func parallax(_ away: Float) -> Float { layout.stereo ? settings.eyes / 2000 / max(0.5, away) : 0 }
        u.layout = SIMD4(layout.stereo ? 1 : 0, layout.eyeAspect, layout.scale, layout.shift)
        let pointer = world.pointer
        // From the head, the farthest first.
        let windows = panes.map { (kind: $0.kind, bornAt: $0.bornAt, quad: $0.quad.moved(by: -pose.place), world: $0.quad) }
            .sorted { length($0.quad.centre) > length($1.quad.centre) }
        // The dot lies on the window it points to.
        let touched = pointer.flatMap { p in windows.last { $0.kind != .voice && $0.quad.hit(p.direction) != nil } } ?? windows.last { $0.kind != .voice }
        let plays = world.plays
        u.optics = SIMD4(layout.lens, parallax(plays ? 2 : world.penAway ?? touched.map { length($0.quad.centre) } ?? 1), layout.stereo ? settings.eyes / 2000 : 0, plays ? 1 : 0)
        u.sky = simd_float3x3(head)
        u.place = SIMD4(world.night, world.dusk, Float(now.truncatingRemainder(dividingBy: 1000)), 1.1)
        u.dark = SIMD4(world.gain, world.gain > 1.6 ? 1 : 0, world.shapes, plays ? 0 : world.glow?.lit ?? 0)
        if let pointer {
            let d = back.act(pointer.direction)
            if d.z < -0.1 { u.cursor = SIMD4(d.x / -d.z, d.y / -d.z, pointer.progress, 1) }
            u.show.w = pointer.points ? 1 : 0
        }

        // Once for every picture of the camera, not for every one on the screen.
        if u.show.x > 0, dimmedAt != drew.picture, dim(video, tint, depth, u, commands) { dimmedAt = drew.picture }
        let beyond = u.show.x > 0 && dimmedAt == drew.picture ? light : empty
        let model = world.model(now, pose), figure = model.flatMap { built($0, u, depth, view.drawableSize, commands) }
        if model == nil, sheets != nil { sheets = nil; speckBuffer = nil } // some megabytes
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { commands.commit(); return }
        let marks = world.marks(now, pose)
        // Lines nearer than every window lie over them, the others are behind.
        let front = windows.filter { $0.kind != .voice }.map { length($0.quad.centre) }.min() ?? 0
        let threads = world.threads(pose).map { line in (line: line, points: spool(line)) }
        for gone in spools.keys where !threads.contains(where: { $0.line.id == gone }) { spools[gone] = nil }
        func strokes(near: Bool, _ encoder: MTLRenderCommandEncoder, _ u: inout Uniforms, _ width: Double, _ height: Double) {
            let some = threads.filter { ($0.line.away < front) == near && $0.points != nil }
            guard !some.isEmpty else { return }
            encoder.setRenderPipelineState(thread)
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            let two = u.layout.x > 0.5
            for eye in two ? [Float(1), -1] : [0] {
                encoder.setViewport(MTLViewport(originX: eye < 0 ? width / 2 : 0, originY: 0, width: two ? width / 2 : width, height: height, znear: 0, zfar: 1))
                for one in some {
                    var stroke = Stroke(place: one.line.place, paint: SIMD4(one.line.colour, 1), how: SIMD4(one.line.half, Float(one.line.points.count), eye, 0))
                    encoder.setVertexBytes(&stroke, length: MemoryLayout<Stroke>.stride, index: 1)
                    encoder.setFragmentBytes(&stroke, length: MemoryLayout<Stroke>.stride, index: 1)
                    encoder.setVertexBuffer(one.points, offset: 0, index: 2)
                    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * (one.line.points.count + 2))
                }
            }
            encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: width, height: height, znear: 0, zfar: 1))
        }
        /// The room itself, also for the friend.
        func place(_ encoder: MTLRenderCommandEncoder, _ u: inout Uniforms, _ width: Double, _ height: Double) {
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setRenderPipelineState(room)
            encoder.setFragmentTexture(video, index: 0)
            encoder.setFragmentTexture(depth, index: 1)
            encoder.setFragmentTexture(closer, index: 2)
            encoder.setFragmentTexture(tint, index: 3)
            encoder.setFragmentTexture(beyond, index: 4)
            encoder.setFragmentTexture(album, index: 5)
            encoder.setFragmentTexture(beside, index: 6)
            encoder.setFragmentBytes(memory, length: memory.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            if !marks.isEmpty {
                encoder.setRenderPipelineState(shots)
                encoder.setFragmentBytes(marks, length: marks.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            strokes(near: false, encoder, &u, width, height)
            encoder.setRenderPipelineState(window)
            encoder.setFragmentTexture(video, index: 2)
        }
        let wide = Double(view.drawableSize.width), high = Double(view.drawableSize.height)
        place(encoder, &u, wide, high)
        let across = drawable.texture.width, along = drawable.texture.height
        /// Only there: a window or a dot is small, and all around it nothing has to be worked out.
        func within(_ rim: [Vec3], _ shift: Float) {
            for part in Self.parts(rim, shift, layout, across, along) {
                encoder.setScissorRect(part)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: across, height: along))
        }

        typealias Page = (corners: [Vec3], away: Float, opacity: Float, size: CGSize)
        var page: Page?, call: Page?
        var parts: [(uniforms: PaneUniforms, texture: MTLTexture)] = [] // the same windows once more, for the friend
        let casts = world.casts
        func four(_ box: CGRect) -> SIMD4<Float> { SIMD4(Float(box.minX), Float(box.minY), Float(box.width), Float(box.height)) }
        for pane in windows {
            guard let drawing = art[pane.kind], drawing.filled else { continue }
            // Comes softly, like in the big headsets.
            let age = Float(min(1, max(0, (now - pane.bornAt) / 0.35))), soft = 1 - (1 - age) * (1 - age) * (1 - age)
            let quad = pane.quad.scaled(0.86 + 0.14 * soft), away = length(quad.centre)
            var w = PaneUniforms(place: quad.toPlace * simd_float3x3(head), look: SIMD4(parallax(away), away, soft, 0))
            let size = pane.kind.size
            w.size = SIMD4(Float(size.width), Float(size.height), 0, 0)
            if let glow = world.glow, glow.kind == pane.kind {
                w.box = four(glow.box.insetBy(dx: -8 * CGFloat(glow.lit), dy: -8 * CGFloat(glow.lit)))
                w.touch = SIMD4(glow.fill, glow.lit, glow.flash, Float(Panel.roundness(glow.box)))
            }
            encoder.setFragmentBytes(&w, length: MemoryLayout<PaneUniforms>.stride, index: 1)
            encoder.setFragmentTexture(drawing.textures.current, index: 0)
            let ahead = quad.corners.contains { back.act($0).z < 0 } // not behind you
            if ahead { within(Self.rim(quad, back), parallax(away)) }
            if casts == .all, ahead { w.look.x = 0; parts.append((w, drawing.textures.current)) }
            if pane.kind.hasPage {
                let box = pane.kind.pageBox.insetBy(dx: Kind.frame, dy: Kind.frame)
                let left = Float(box.minX / size.width), top = Float(box.minY / size.height)
                let wide = Float(box.width / size.width), high = Float(box.height / size.height)
                let c: Vec3 = quad.corner + quad.right * left + quad.down * top
                let r: Vec3 = quad.right * wide, d: Vec3 = quad.down * high
                // The page lies over everything, so it steps back behind a wall or a closer window.
                let part = Quad(corner: c, right: r, down: d) // the keyboard may lie over the buttons
                let covered = world.hidden(pane.world, pose) || windows.contains { !$0.kind.hasPage && $0.kind != .voice && length($0.quad.centre) < away && ($0.kind == .keyboard ? part : quad).hit($0.quad.centre) != nil }
                if !covered {
                    let found: Page = ([c, c + r, c + r + d, c + d].map { back.act($0) }, away, soft, Web.shared.size(in: pane.kind))
                    if pane.kind == .call { call = found } else { page = found }
                }
                if casts == .all, ahead, pane.kind.isPage, let still = snapshot(now) {
                    parts.append((PaneUniforms(place: part.toPlace * simd_float3x3(head), look: SIMD4(0, away, soft, 0), size: SIMD4(Float(still.width), Float(still.height), 0, 0)), still))
                }
            }
        }
        if let figure {
            encoder.setRenderPipelineState(laid)
            encoder.setFragmentTexture(figure, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        strokes(near: true, encoder, &u, wide, high) // drawn closer than every window: over them
        let points = world.dots(pose, parallax)
        if !points.isEmpty {
            encoder.setRenderPipelineState(dots)
            // One by one, the last first: in the list the first lies on top.
            for index in stride(from: points.count - 2, to: 0, by: -2) {
                let at = points[index], one: [SIMD4<Float>] = [SIMD4<Float>(1, 0, 0, 0), at, points[index + 1]]
                encoder.setFragmentBytes(one, length: one.count * MemoryLayout<SIMD4<Float>>.stride, index: 1)
                within(Self.rim(Vec2(at.x, at.y), at.z * 2.1), at.w)
            }
        }
        let onKey = world.glow.map { $0.kind == .keyboard && $0.lit > 0.4 } ?? false // the dot would cover the letter
        if u.cursor.w > 0, !world.onlyTips, !onKey {
            encoder.setRenderPipelineState(cursor)
            within(Self.rim(Vec2(u.cursor.x, u.cursor.y), 0.085), u.optics.y)
        }
        encoder.endEncoding()

        func lay() {
            let tip = pointer.map { back.act($0.direction) }, full = pointer?.progress ?? 0, ready = pointer?.ready ?? false
            let callFirst = (call?.away ?? .infinity) < (page?.away ?? .infinity)
            // What is hidden already need not be hidden again for every picture.
            if page != nil || pageShown {
                stage.show(page?.corners, of: page?.size, EyeMap(layout: layout, size: size, parallax: page.map { parallax($0.away) } ?? 0), opacity: page?.opacity ?? 0, finger: tip, progress: full, ready: ready, inFront: !callFirst)
            }
            if call != nil || callShown {
                friend.show(call?.corners, of: call?.size, EyeMap(layout: layout, size: size, parallax: call.map { parallax($0.away) } ?? 0), opacity: call?.opacity ?? 0, finger: tip, progress: full, ready: false, inFront: callFirst)
            }
            pageShown = page != nil
            callShown = call != nil
        }

        #if !targetEnvironment(simulator)
        drawable.addPresentedHandler { [weak self] shown in
            let took = shown.presentedTime - began
            DispatchQueue.main.async { self?.learn(took) }
        }
        #endif
        let untilDrawn = kept // the camera pictures must live until then
        commands.addCompletedHandler { _ in _ = untilDrawn }
        if withPage {
            commands.commit()
            commands.waitUntilScheduled()
            // The page and the picture under it change in the same moment.
            CATransaction.begin()
            lay()
            drawable.present()
            CATransaction.commit()
        } else {
            lay()
            commands.present(drawable)
            commands.commit()
        }

        // For the friend: one picture instead of two, in the camera's own shape, and never in the way of yours.
        guard casts != .nothing, u.show.x > 0, let caster = world.caster, let canvas = caster.canvas(now, hot: ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue) else { return }
        let sketch = MTLRenderPassDescriptor()
        sketch.colorAttachments[0].texture = canvas.texture
        sketch.colorAttachments[0].loadAction = .dontCare
        sketch.colorAttachments[0].storeAction = .store
        guard let more = queue.makeCommandBuffer(), let sheet = more.makeRenderCommandEncoder(descriptor: sketch) else { caster.drop(); return }
        let flat = ViewLayout.make(stereo: false, width: Float(Caster.width), height: Float(Caster.height), halfTangent: halfTangent, aspect: aspect, eyes: settings.eyes)
        var v = u
        v.layout = SIMD4(0, flat.eyeAspect, flat.scale, flat.shift)
        v.optics = SIMD4(flat.lens, 0, 0, plays ? 1 : 0)
        place(sheet, &v, Double(Caster.width), Double(Caster.height))
        for var part in parts {
            sheet.setFragmentBytes(&part.uniforms, length: MemoryLayout<PaneUniforms>.stride, index: 1)
            sheet.setFragmentTexture(part.texture, index: 0)
            sheet.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        strokes(near: true, sheet, &v, Double(Caster.width), Double(Caster.height))
        if casts == .all, u.cursor.w > 0 {
            sheet.setRenderPipelineState(cursor)
            sheet.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        sheet.endEncoding()
        more.addCompletedHandler { _ in
            withExtendedLifetime((untilDrawn, canvas.keep)) {}
            caster.pack(canvas.pixels, now)
        }
        more.commit()
    }

    /// The points of a line for the graphics chip. Only the one you are drawing changes.
    private func spool(_ line: World.Thread) -> MTLBuffer? {
        guard !line.points.isEmpty else { return nil }
        if line.id > 0, let ready = spools[line.id] { return ready }
        let made = device.makeBuffer(bytes: line.points, length: line.points.count * MemoryLayout<Vec3>.stride)
        if line.id > 0 { spools[line.id] = made }
        return made
    }

    private var still: MTLTexture?
    private var stillAt = 0.0, taking = false

    /// The page as a picture, a few times a second: only for the friend. You see the page itself.
    private func snapshot(_ now: Double) -> MTLTexture? {
        if !taking, now - stillAt > 0.2 {
            taking = true
            stillAt = now
            let how = WKSnapshotConfiguration()
            how.afterScreenUpdates = false
            how.snapshotWidth = 360 // in points: enough for the friend, and quickly done
            Web.shared.view.takeSnapshot(with: how) { [weak self] image, _ in
                guard let self else { return }
                guard let picture = image?.cgImage else { self.taking = false; return }
                self.painter.async {
                    let made = try? MTKTextureLoader(device: self.device).newTexture(cgImage: picture, options: [.SRGB: false, .textureUsage: MTLTextureUsage.shaderRead.rawValue])
                    DispatchQueue.main.async {
                        if let made { self.still = made }
                        self.taking = false
                    }
                }
            }
        }
        return still
    }

    /// The camera's picture as a texture. In two parts (light, colour) when it comes from ARKit.
    private func texture(of pixels: CVPixelBuffer, colour: Bool = false) -> CVMetalTexture? {
        let parts = CVPixelBufferGetPlaneCount(pixels) == 2, plane = colour ? 1 : 0
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            nil, cache, pixels, nil, parts ? (colour ? .rg8Unorm : .r8Unorm) : .bgra8Unorm,
            parts ? CVPixelBufferGetWidthOfPlane(pixels, plane) : CVPixelBufferGetWidth(pixels),
            parts ? CVPixelBufferGetHeightOfPlane(pixels, plane) : CVPixelBufferGetHeight(pixels), plane, &made)
        return made
    }

    private func depthTexture(_ seen: DepthFrame) -> MTLTexture? {
        if depthTextures?.current.width != seen.map.width || depthTextures?.current.height != seen.map.height {
            depthTextures = TextureRing(device, .r32Float, width: seen.map.width, height: seen.map.height, mipmaps: false)
            depthTime = 0
        }
        if seen.time != depthTime {
            depthTime = seen.time
            depthTextures?.fill(seen.map.metres, rowBytes: seen.map.width * 4)
        }
        return depthTextures?.current
    }

    private func draw(_ pane: World.Pane, _ commands: MTLCommandBuffer) {
        if art[pane.kind] == nil { art[pane.kind] = PaneArt(device, pane.kind) }
        guard let drawing = art[pane.kind], let bytes = drawing.canvas.data else { return }
        if drawing.ready {
            drawing.ready = false
            drawing.busy = false
            drawing.filled = true
            drawing.textures.advance()
            if let blit = commands.makeBlitCommandEncoder() {
                blit.generateMipmaps(for: drawing.textures.current)
                blit.endEncoding()
            }
        }
        var look = pane.look
        if pane.kind == .lumix { look.live = world.monitor.picture.map { Live(number: $0.number, data: $0.data) } }
        guard !drawing.busy, drawing.drawn != look else { return }
        // Thirty times a second only the camera's picture changes: the buttons need not be painted again.
        var before = drawing.drawn
        before?.live = look.live
        let only = before == look ? look.live : nil
        drawing.busy = true
        drawing.drawn = look
        painter.async {
            if let only {
                UIGraphicsPushContext(drawing.canvas)
                Panel.draw(only, in: look.kind)
                UIGraphicsPopContext()
                drawing.textures.prepare(bytes, rowBytes: drawing.canvas.bytesPerRow)
                DispatchQueue.main.async { drawing.ready = true }
                return
            }
            drawing.canvas.clear(CGRect(origin: .zero, size: look.kind.size))
            UIGraphicsPushContext(drawing.canvas)
            Panel.draw(look)
            UIGraphicsPopContext()
            drawing.textures.prepare(bytes, rowBytes: drawing.canvas.bytesPerRow)
            DispatchQueue.main.async { drawing.ready = true }
        }
    }
}