import MetalKit
import UIKit
import simd

/// The same order as in Shader.swift.
private struct Uniforms {
    var warp = matrix_identity_float3x3
    var toDepth = matrix_identity_float3x3
    var panel = matrix_identity_float3x3
    var layout = SIMD4<Float>(repeating: 0)
    var optics = SIMD4<Float>(repeating: 0)
    var video = SIMD4<Float>(repeating: 0)
    var depth = SIMD4<Float>(repeating: 0)
    var cursor = SIMD4<Float>(repeating: 0)
    var show = SIMD4<Float>(repeating: 0)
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
        index = (index + 1) % textures.count
        current.replace(region: MTLRegionMake2D(0, 0, current.width, current.height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: rowBytes)
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    private let world: World
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let cache: CVMetalTextureCache
    private let panelTextures: TextureRing
    private let canvas: CGContext
    private var depthTextures: TextureRing?
    private var depthTime = 0.0
    private var drawnPanel: PanelState?
    private let empty: MTLTexture

    struct Failure: LocalizedError { let errorDescription: String? }

    init(view: MTKView, world: World) throws {
        self.world = world
        let width = Int(Panel.size.width), height = Int(Panel.size.height)
        guard let device = view.device, let queue = device.makeCommandQueue(),
              let panels = TextureRing(device, .rgba8Unorm, width: width, height: height, mipmaps: true),
              let blank = TextureRing(device, .rgba8Unorm, width: 1, height: 1, mipmaps: false),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure(errorDescription: "графика не запустилась") }
        blank.fill([UInt8](repeating: 0, count: 4), rowBytes: 4)
        // UIKit draws from the top down.
        canvas.translateBy(x: 0, y: CGFloat(height))
        canvas.scaleBy(x: 1, y: -1)

        let library = try device.makeLibrary(source: Shader.source, options: nil)
        let what = MTLRenderPipelineDescriptor()
        what.vertexFunction = library.makeFunction(name: "screenCorner")
        what.fragmentFunction = library.makeFunction(name: "picture")
        what.colorAttachments[0].pixelFormat = view.colorPixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: what)

        var made: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, device, nil, &made)
        guard let pictures = made else { throw Failure(errorDescription: "графика не принимает картинку с камеры") }
        self.device = device
        self.queue = queue
        self.canvas = canvas
        cache = pictures
        panelTextures = panels
        empty = blank.current
        super.init()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // The picture will be seen one refresh later: turn it to where the head will be by then.
        let now = CACurrentMediaTime() + 1.0 / 60
        world.tick(now)
        guard let commands = queue.makeCommandBuffer() else { return }
        drawPanel(commands)
        guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { commands.commit(); return }

        let head = world.motion.head(at: now)
        var u = Uniforms()
        var video = empty, depth = empty
        var kept: CVMetalTexture?
        var halfTangent = ViewLayout.usualHalfTangent
        var aspect: Float = 4.0 / 3

        if let frame = world.frame, let made = texture(of: frame.pixels), let picture = CVMetalTextureGetTexture(made) {
            kept = made
            video = picture
            aspect = Float(picture.width) / Float(picture.height)
            halfTangent = 0.5 / frame.lens.focal.y
            u.video = frame.lens.numbers
            u.warp = simd_float3x3(world.motion.head(at: frame.time).inverse * head)
            u.show.x = 1
        }
        if let seen = world.depth, let ready = depthTexture(seen) {
            depth = ready
            u.depth = seen.lens.numbers
            u.toDepth = seen.toDepth.rotation * simd_float3x3(world.motion.head(at: seen.time).inverse * head)
            u.show.y = 1
            u.show.z = world.panel.colours ? 1 : 0
        }

        let settings = world.settings
        let size = view.bounds.size
        let layout = ViewLayout.make(stereo: settings.twoEyes, width: Float(max(size.width, 1)), height: Float(max(size.height, 1)),
                                     halfTangent: halfTangent, aspect: aspect, eyes: settings.eyes)
        u.layout = SIMD4(layout.stereo ? 1 : 0, layout.eyeAspect, layout.scale, layout.shift)

        let away = length(world.quad.centre)
        u.panel = world.quad.toPlace * simd_float3x3(head)
        u.optics = SIMD4(layout.lens, layout.stereo ? settings.eyes / 2000 / max(0.5, away) : 0, away, 1)
        if let pointer = world.pointer {
            let d = head.inverse.act(pointer.direction)
            if d.z < -0.1 { u.cursor = SIMD4(d.x / -d.z, d.y / -d.z, pointer.progress, 1) }
        }

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(video, index: 0)
        encoder.setFragmentTexture(depth, index: 1)
        encoder.setFragmentTexture(panelTextures.current, index: 2)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commands.present(drawable)
        let untilDrawn = kept // the camera picture must live until then
        commands.addCompletedHandler { _ in _ = untilDrawn }
        commands.commit()
    }

    private func texture(of pixels: CVPixelBuffer) -> CVMetalTexture? {
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, .bgra8Unorm,
                                                  CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels), 0, &made)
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

    private func drawPanel(_ commands: MTLCommandBuffer) {
        guard world.panel != drawnPanel, let bytes = canvas.data else { return }
        drawnPanel = world.panel
        canvas.clear(CGRect(origin: .zero, size: Panel.size))
        UIGraphicsPushContext(canvas)
        Panel.draw(world.panel)
        UIGraphicsPopContext()
        panelTextures.fill(bytes, rowBytes: canvas.bytesPerRow)
        if let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: panelTextures.current)
            blit.endEncoding()
        }
    }
}
