import MetalKit
import UIKit

// Draws every window in a painted room into pictures, with the app's own drawing and shader.
// Runs directly on the build machine (as a Mac Catalyst tool), so it needs no simulator.

let folder = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "look"
guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { print("no graphics here"); exit(2) }

func texture(_ image: CGImage) throws -> MTLTexture {
    try MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: false, .generateMipmaps: true])
}

func paint(_ size: CGSize, _ draw: () -> Void) -> CGImage {
    let canvas = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    canvas.translateBy(x: 0, y: size.height)
    canvas.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(canvas)
    draw()
    UIGraphicsPopContext()
    return canvas.makeImage()!
}

let roomSize = CGSize(width: 1440, height: 1080)
let room = paint(roomSize) {
    UIColor(red: 0.78, green: 0.74, blue: 0.68, alpha: 1).setFill(); UIRectFill(CGRect(origin: .zero, size: roomSize))
    UIColor(red: 0.45, green: 0.33, blue: 0.24, alpha: 1).setFill(); UIRectFill(CGRect(x: 0, y: 760, width: 1440, height: 320))
    UIColor(red: 0.55, green: 0.75, blue: 0.92, alpha: 1).setFill(); UIRectFill(CGRect(x: 180, y: 240, width: 300, height: 330))
    UIColor(red: 0.25, green: 0.4, blue: 0.33, alpha: 1).setFill(); UIRectFill(CGRect(x: 820, y: 560, width: 430, height: 230))
    UIColor(red: 0.85, green: 0.35, blue: 0.25, alpha: 1).setFill(); UIRectFill(CGRect(x: 640, y: 420, width: 110, height: 150))
}

struct Uniforms {
    var warp = matrix_identity_float3x3, toDepth = matrix_identity_float3x3, toZoom = matrix_identity_float3x3
    var layout = SIMD4<Float>(repeating: 0), optics = SIMD4<Float>(repeating: 0), video = SIMD4<Float>(repeating: 0)
    var depth = SIMD4<Float>(repeating: 0), zoom = SIMD4<Float>(repeating: 0), cursor = SIMD4<Float>(repeating: 0)
    var show = SIMD4<Float>(repeating: 0), binoculars = SIMD4<Float>(repeating: 0)
    var apart = SIMD4<Float>(repeating: 0)
}
struct PaneUniforms { var place = matrix_identity_float3x3, look = SIMD4<Float>(repeating: 0) }

let library = try device.makeLibrary(source: Shader.source, options: nil)
func pipeline(_ name: String, over: Bool) throws -> MTLRenderPipelineState {
    let what = MTLRenderPipelineDescriptor()
    what.vertexFunction = library.makeFunction(name: "screenCorner")
    what.fragmentFunction = library.makeFunction(name: name)
    let colour = what.colorAttachments[0]!
    colour.pixelFormat = .bgra8Unorm
    colour.isBlendingEnabled = over
    colour.sourceRGBBlendFactor = .one; colour.sourceAlphaBlendFactor = .one
    colour.destinationRGBBlendFactor = over ? .oneMinusSourceAlpha : .zero
    colour.destinationAlphaBlendFactor = over ? .oneMinusSourceAlpha : .zero
    return try device.makeRenderPipelineState(descriptor: what)
}
let roomPass = try pipeline("picture", over: false), panePass = try pipeline("pane", over: true), cursorPass = try pipeline("cursor", over: true)
let video = try texture(room)

/// The finger points to the middle of this button.
func shot(_ name: String, _ looks: [(Look, Float)], stereo: Bool, finger: Int?, zoom: Float = 0) throws {
    let points = Vec2(874, 402), width = Int(points.x) * 2, height = Int(points.y) * 2
    let lens = Lens(fieldOfView: 104, aspect: 4.0 / 3)
    let layout = ViewLayout.make(stereo: stereo, width: points.x, height: points.y, halfTangent: 0.5 / lens.focal.y, aspect: 4.0 / 3, eyes: 63)
    func parallax(_ away: Float) -> Float { layout.stereo ? 63 / 2000 / max(0.5, away) : 0 }
    let what = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    what.usage = [.renderTarget, .shaderRead]
    what.storageMode = .private
    guard let target = device.makeTexture(descriptor: what), let commands = queue.makeCommandBuffer(),
          let out = device.makeBuffer(length: width * height * 4, options: .storageModeShared) else { return }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

    var u = Uniforms()
    u.layout = SIMD4(layout.stereo ? 1 : 0, layout.eyeAspect, layout.scale, layout.shift)
    u.video = lens.numbers
    u.show = SIMD4(1, 0, 0, 1)
    u.binoculars = SIMD4(zoom, 0.42, 0, 0)
    let quads = looks.map { look, up -> Quad in
        let home = look.kind.home, yaw = home.left * .pi / 180, pitch = up * .pi / 180
        return .facing(Vec3(-sin(yaw) * cos(pitch), sin(pitch), -cos(yaw) * cos(pitch)), distance: home.away, width: home.width, aspect: look.kind.aspect)
    }
    if let finger, let look = looks.last?.0, let quad = quads.last {
        let box = look.elements[finger].box
        let p = quad.corner + quad.right * Float(box.midX / look.kind.size.width) + quad.down * Float(box.midY / look.kind.size.height)
        u.optics = SIMD4(layout.lens, parallax(length(quad.centre)), 0, 0)
        u.cursor = SIMD4(p.x / -p.z, p.y / -p.z, Float(look.fill) / 20, 1)
    } else { u.optics = SIMD4(layout.lens, 0, 0, 0) }
    encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
    encoder.setRenderPipelineState(roomPass)
    for i in 0..<3 { encoder.setFragmentTexture(video, index: i) }
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.setRenderPipelineState(panePass)
    for ((look, _), quad) in zip(looks, quads) {
        let away = length(quad.centre)
        var w = PaneUniforms(place: quad.toPlace, look: SIMD4(parallax(away), away, 1, 0))
        encoder.setFragmentBytes(&w, length: MemoryLayout<PaneUniforms>.stride, index: 1)
        encoder.setFragmentTexture(try texture(paint(look.kind.size) { Panel.draw(look) }), index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
    encoder.setRenderPipelineState(cursorPass)
    encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    encoder.endEncoding()
    if let blit = commands.makeBlitCommandEncoder() {
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: out, destinationOffset: 0, destinationBytesPerRow: width * 4, destinationBytesPerImage: width * height * 4)
        blit.endEncoding()
    }
    commands.commit()
    commands.waitUntilCompleted()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    guard let picture = CGContext(data: out.contents(), width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)?.makeImage() else { return }
    try UIImage(cgImage: picture).pngData()?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    print("drew \(name)")
}

/// What the app shows in this window, with the finger on one button.
let world = World(settings: Settings())
func look(_ kind: Kind, over: Int?, fill: Int = 11) -> Look {
    var made = world.look(kind)
    made.over = over
    made.fill = fill
    return made
}
try shot("menu", [(look(.menu, over: 0), Kind.menu.home.up)], stereo: false, finger: 0)
try shot("menu-goggles", [(look(.menu, over: 1), Kind.menu.home.up)], stereo: true, finger: 1)
try shot("timer", [(look(.menu, over: nil), Kind.menu.home.up), (look(.timer, over: 4), 0)], stereo: false, finger: 4)
try shot("settings", [(look(.menu, over: nil), -44), (look(.settings, over: 0), Kind.settings.home.up)], stereo: false, finger: 0)
try shot("binoculars", [(look(.menu, over: nil), -44), (look(.binoculars, over: 1), Kind.binoculars.home.up)], stereo: true, finger: 1, zoom: 3)
try shot("youtube", [(look(.menu, over: nil), -44), (look(.youtube, over: 2), Kind.youtube.home.up)], stereo: true, finger: 2)