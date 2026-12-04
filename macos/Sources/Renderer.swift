// Chimera Modeler (macOS): the Metal renderer. Draws only when something changed: a quick half-resolution picture while
// anything moves, then one full picture when it stops. Handles and outlines are drawn on top as thick lines.
import MetalKit
import simd

// Must match `struct Uniforms` in Shaders.metal field for field. Only float4 / int4 / float4x4, so there is no hidden
// padding on either side; `magic.x = 1234.5` is checked by the shader (magenta screen if the layouts ever disagree).
struct Uniforms {
    var invProj = matrix_identity_float4x4
    var camWorld = matrix_identity_float4x4
    var viewProj = matrix_identity_float4x4
    var camPos = SIMD4<Float>.zero
    var bound = SIMD4<Float>.zero
    var lightDir = SIMD4<Float>.zero
    var floorCol = SIMD4<Float>.zero
    var res = SIMD4<Float>.zero
    var counts = SIMD4<Int32>.zero
    var flags = SIMD4<Int32>.zero
    var powers = SIMD4<Float>.zero
    var pickNdc = SIMD4<Float>.zero
    var pickRo = SIMD4<Float>.zero
    var pickRd = SIMD4<Float>.zero
    var magic = SIMD4<Float>(1234.5, 0, 0, 0)
}

struct Segment { var a: SIMD4<Float>; var b: SIMD4<Float>; var color: SIMD4<Float> }   // a.w = width in pixels
struct LineUniforms { var viewProj: simd_float4x4; var viewport: SIMD4<Float> }

enum Quality { case draft, final
    var steps: Int32 { self == .draft ? 110 : 220 }
    var shadow: Int32 { self == .draft ? 24 : 64 }
    var ao: Int32 { self == .draft ? 3 : 6 }
}

struct PickResult { var kind: Kind; var index: Int?; var point: SIMD3<Double>?
    enum Kind { case part, floor, none }
}

final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let studioPipe: MTLRenderPipelineState
    private let presentPipe: MTLRenderPipelineState
    private let linePipe: MTLRenderPipelineState
    private let pickPipe: MTLComputePipelineState
    private var partsBuf: MTLBuffer
    private var packed: [SIMD4<Float>] = []
    private(set) var rows: [Int] = []
    private var bound = SIMD4<Float>.zero
    private var sceneTex: MTLTexture?
    private var packedVersion = -1, drawnVersion = -1
    private var drawnQuality = Quality.final
    private var drawnSize = CGSize.zero
    var overlayDirty = true
    unowned let state: AppState
    var overlay: (() -> [Segment])?                      // the viewport supplies the outlines and handles
    private(set) var lastFrameMs: Double = 0
    private var draftTimes: [CFTimeInterval] = []
    private(set) var movingFPS: Double = 0
    weak var view: MTKView?

    init?(view: MTKView, state: AppState) {
        guard let dev = view.device ?? MTLCreateSystemDefaultDevice(), let q = dev.makeCommandQueue(),
              let lib = dev.makeDefaultLibrary() else { return nil }
        device = dev; queue = q; self.state = state; self.view = view
        view.colorPixelFormat = .bgra8Unorm
        func pipe(_ v: String, _ f: String, _ fmt: MTLPixelFormat, blend: Bool = false) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            d.colorAttachments[0].pixelFormat = fmt
            if blend {
                d.colorAttachments[0].isBlendingEnabled = true
                d.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                d.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                d.colorAttachments[0].sourceAlphaBlendFactor = .one
                d.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try? dev.makeRenderPipelineState(descriptor: d)
        }
        guard let sp = pipe("fullscreenVertex", "studioFragment", .rgba16Float),
              let pp = pipe("fullscreenVertex", "presentFragment", .bgra8Unorm),
              let lp = pipe("lineVertex", "lineFragment", .bgra8Unorm, blend: true),
              let pk = lib.makeFunction(name: "pickKernel"), let pkp = try? dev.makeComputePipelineState(function: pk),
              let pb = dev.makeBuffer(length: 1024 * 8 * 16, options: .storageModeShared) else { return nil }
        studioPipe = sp; presentPipe = pp; linePipe = lp; pickPipe = pkp; partsBuf = pb
        precondition(MemoryLayout<Uniforms>.stride == 3 * 64 + 12 * 16, "Uniforms layout changed: update Shaders.metal too")
        super.init()
    }

    // ------------------------------------------------------------ uniforms
    private func repackIfNeeded() {
        guard packedVersion != state.version else { return }
        rows = packParts(state.doc.parts, into: &packed)
        packed.withUnsafeBytes { raw in partsBuf.contents().copyMemory(from: raw.baseAddress!, byteCount: min(raw.count, partsBuf.length)) }
        bound = sceneBound(state.doc.parts)
        packedVersion = state.version
    }

    func uniforms(width: Int, height: Int, quality: Quality) -> Uniforms {
        let s = state.doc.settings, cam = state.camera
        var u = Uniforms()
        let aspect = Double(width) / Double(max(height, 1))
        let proj = cam.projection(aspect: aspect), world = cam.worldMatrix
        u.invProj = proj.inverse
        u.camWorld = world
        u.viewProj = proj * world.inverse
        let p = cam.position
        u.camPos = SIMD4(Float(p.x), Float(p.y), Float(p.z), 0)
        u.bound = bound
        let az: Double = s.lightAz * Double.pi / 180
        let el: Double = s.lightEl * Double.pi / 180
        let sunCos: Double = cos(max(0.05, s.sunSize) * Double.pi / 180)
        let lx = Float(cos(el) * sin(az)), ly = Float(sin(el)), lz = Float(cos(el) * cos(az))
        u.lightDir = SIMD4<Float>(lx, ly, lz, Float(sunCos))
        let fc: SIMD3<Float> = hexToLinear(s.floorColor)
        u.floorCol = SIMD4<Float>(fc.x, fc.y, fc.z, Float(s.floorY))
        let halfFov: Double = cam.fov * Double.pi / 360
        let pixEps = Float(2 * tan(halfFov)) / Float(max(height, 1))
        u.res = SIMD4<Float>(Float(width), Float(height), pixEps, 0.9)
        u.counts = SIMD4(Int32(rows.count), quality.steps, s.shadows ? quality.shadow : 0, s.ao ? quality.ao : 0)
        u.flags = SIMD4(s.floor ? 1 : 0, s.grid ? 1 : 0, Int32(max(0, worlds.firstIndex(of: s.env) ?? 0)), 0)
        u.powers = SIMD4(Float(s.sunPower), Float(s.skyPower), Float(s.exposure), Float(s.bg))
        return u
    }

    // ------------------------------------------------------------ drawing
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { overlayDirty = true }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let moving = state.interacting || now - state.lastTouch < 0.16
        let size = view.drawableSize
        let need = state.version != drawnVersion || overlayDirty || size != drawnSize || (!moving && drawnQuality == .draft)
        guard need, size.width >= 1, size.height >= 1 else { return }
        let q: Quality = moving ? .draft : .final
        repackIfNeeded()
        let backing = Double(view.window?.backingScaleFactor ?? 2)
        let scale = max(0.2, state.doc.settings.res / backing) * (q == .draft ? 0.5 : 1)
        let w = max(1, Int(Double(size.width) * scale)), h = max(1, Int(Double(size.height) * scale))
        if sceneTex == nil || sceneTex!.width != w || sceneTex!.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            sceneTex = device.makeTexture(descriptor: d)
        }
        guard let tex = sceneTex, let cmd = queue.makeCommandBuffer(), let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable else { return }
        var u = uniforms(width: w, height: h, quality: q)
        let t0 = CACurrentMediaTime()

        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = tex
        sp.colorAttachments[0].loadAction = .dontCare
        sp.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
            enc.setRenderPipelineState(studioPipe)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentBuffer(partsBuf, offset: 0, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        rpd.colorAttachments[0].loadAction = .dontCare
        if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setRenderPipelineState(presentPipe)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            drawLines(enc, size: size)
            enc.endEncoding()
        }
        cmd.present(drawable)
        cmd.addCompletedHandler { [weak self] _ in
            let ms = (CACurrentMediaTime() - t0) * 1000
            DispatchQueue.main.async { self?.lastFrameMs = ms }
        }
        cmd.commit()
        drawnVersion = state.version
        drawnQuality = q
        drawnSize = size
        overlayDirty = false
        if q == .draft {
            draftTimes.append(now)
            if draftTimes.count > 20 { draftTimes.removeFirst() }
            if draftTimes.count > 4 { movingFPS = Double(draftTimes.count - 1) / (draftTimes.last! - draftTimes.first!) }
        } else {
            draftTimes.removeAll()
        }
    }

    private func drawLines(_ enc: MTLRenderCommandEncoder, size: CGSize) {
        guard let segs = overlay?(), !segs.isEmpty,
              let buf = device.makeBuffer(bytes: segs, length: segs.count * MemoryLayout<Segment>.stride, options: .storageModeShared) else { return }
        let cam = state.camera
        var lu = LineUniforms(viewProj: cam.projection(aspect: Double(size.width / size.height)) * cam.viewMatrix,
                              viewport: SIMD4(Float(size.width), Float(size.height), 0, 0))
        enc.setRenderPipelineState(linePipe)
        enc.setVertexBuffer(buf, offset: 0, index: 0)
        enc.setVertexBytes(&lu, length: MemoryLayout<LineUniforms>.stride, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: segs.count)
    }

    // ------------------------------------------------------------ picking
    private func runPick(_ u: Uniforms) -> PickResult {
        var uu = u
        guard let out = device.makeBuffer(length: 16, options: .storageModeShared), let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return PickResult(kind: .none) }
        enc.setComputePipelineState(pickPipe)
        enc.setBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setBuffer(partsBuf, offset: 0, index: 1)
        enc.setBuffer(out, offset: 0, index: 2)
        enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let v = out.contents().load(as: SIMD4<Float>.self)
        let code = Int(v.x.rounded())
        let pt = SIMD3<Double>(Double(v.y), Double(v.z), Double(v.w))
        if code >= 0, code < rows.count { return PickResult(kind: .part, index: rows[code], point: pt) }
        if code == -2 { return PickResult(kind: .floor, index: nil, point: pt) }
        return PickResult(kind: .none, index: nil, point: nil)
    }
    // ndc: -1..1 both ways, y up
    func pick(ndc: SIMD2<Double>, aspect: Double) -> PickResult {
        repackIfNeeded()
        var u = uniforms(width: Int(1000 * aspect), height: 1000, quality: .final)
        u.counts.y = 400
        u.flags.w = 1
        u.pickNdc = SIMD4(Float(ndc.x), Float(ndc.y), 0, 0)
        return runPick(u)
    }
    func pick(ro: SIMD3<Double>, rd: SIMD3<Double>) -> PickResult {
        repackIfNeeded()
        var u = uniforms(width: 1000, height: 1000, quality: .final)
        u.res.z = 1e-6
        u.counts.y = 400
        u.flags.w = 2
        u.pickRo = SIMD4(Float(ro.x), Float(ro.y), Float(ro.z), 0)
        u.pickRd = SIMD4(Float(rd.x), Float(rd.y), Float(rd.z), 0)
        return runPick(u)
    }

    // ------------------------------------------------------------ a still picture, off screen (Export image)
    func capture(width: Int, height: Int) -> CGImage? {
        repackIfNeeded()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let o = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        o.usage = [.renderTarget]
        o.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d), let outTex = device.makeTexture(descriptor: o),
              let cmd = queue.makeCommandBuffer() else { return nil }
        var u = uniforms(width: width, height: height, quality: .final)
        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = tex
        sp.colorAttachments[0].loadAction = .dontCare
        sp.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
            enc.setRenderPipelineState(studioPipe)
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentBuffer(partsBuf, offset: 0, index: 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        // the present shader writes 8-bit colour; reuse it with an rgba8 target
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = device.makeDefaultLibrary()?.makeFunction(name: "fullscreenVertex")
        desc.fragmentFunction = device.makeDefaultLibrary()?.makeFunction(name: "presentFragment")
        desc.colorAttachments[0].pixelFormat = .rgba8Unorm
        guard let pp = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }
        let op = MTLRenderPassDescriptor()
        op.colorAttachments[0].texture = outTex
        op.colorAttachments[0].loadAction = .dontCare
        op.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: op) {
            enc.setRenderPipelineState(pp)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        outTex.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
