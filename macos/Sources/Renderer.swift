// Chimera Modeler (macOS): the Metal renderer.
// Studio view: draws only when something changed, half resolution while anything moves, full when it stops.
// Path-traced view: a few rows of samples per frame, sized to a GPU time budget (8 ms a frame normally, 40 ms when
// "render flat out" is on), so the rest of the Mac stays smooth; it pauses while the app is in the background.
// Caustics: photons from the sun into a floor map, alongside either view. Handles and outlines are drawn on top.
import AppKit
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
    var sunCol = SIMD4<Float>(1, 0.93, 0.84, 0)        // rgb sun colour (linear), w cloud cover
    var sky = SIMD4<Float>(1, 0, 0, 0)                 // x cloud size, y cloud seed
    var gridO = SIMD4<Float>.zero                      // the part grid: corner, cell size
    var gridX = SIMD4<Float>.zero                      // x margin
    var gridN = SIMD4<Int32>.zero                      // cells per axis, w = 1 when on
    var lights = SIMD4<Float>.zero         // x first light row in the parts buffer, y light count (appendLights)
    var haze = SIMD4<Float>.zero           // x thickness at the ground (per metre), y the height it thins over; colour (linear) in hazeCol
    var hazeCol = SIMD4<Float>.zero
    var water = SIMD4<Float>.zero          // x 1 = the floor is open water, y waves (amplitude), z choppiness, w foam
    var waterCol = SIMD4<Float>.zero       // rgb: the water body's colour (linear)
    var ocean = SIMD4<Float>.zero          // x how far out the true wave surface is traced (metres)
    var dev = SIMD4<Float>.zero            // the deviation overlay: x 1 = on, y full scale (metres), z the reference's row (Deviation.swift)
}
// Must match `struct PTParams` in Shaders.metal (6 x 16 bytes).
struct PTParams {
    var a = SIMD4<Int32>.zero
    var b = SIMD4<Float>.zero
    var recv = SIMD4<Float>.zero
    var c = SIMD4<Float>.zero
    var launch = SIMD4<Float>.zero
    var hash = SIMD4<Float>.zero                        // x grid cell size, y 1 when the grid holds anything
}

struct Segment { var a: SIMD4<Float>; var b: SIMD4<Float>; var color: SIMD4<Float> }   // a.w = width in pixels
struct LineUniforms { var viewProj: simd_float4x4; var viewport: SIMD4<Float> }

enum Quality { case draft, final, pathTrace
    var steps: Int32 { self == .draft ? 110 : 220 }
    var shadow: Int32 { self == .draft ? 24 : 64 }
    var ao: Int32 { self == .draft ? 3 : 6 }
}

struct PickResult { var kind: Kind; var index: Int?; var point: SIMD3<Double>?; var normal: SIMD3<Double>? = nil
    enum Kind { case part, floor, none }
}

final class Renderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    private let studioPipe, presentPipe, linePipe, displayPipe, present8Pipe, display8Pipe: MTLRenderPipelineState
    private let pickPipe, ptPipe, photonPipe: MTLComputePipelineState
    private var probePipe: MTLComputePipelineState?
    private var devPipe: MTLComputePipelineState?             // the deviation reference's distance (devProbeKernel)
    private(set) var devRow: Int?                             // where the deviation reference was packed (its row), when it is on
    private var viewPipe: MTLComputePipelineState?            // drawings: orthographic views (viewKernel)
    private let dnPrep, dnStep, dnFinish: MTLComputePipelineState      // the denoiser (Shaders.metal, Dammertz/SVGF)
    private let dummyAux: MTLTexture                                      // bound when a pass keeps no denoiser sums
    private var partsBuf: MTLBuffer
    private var meshTable: MTLBuffer                      // one MeshInfoGPU per baked mesh in the scene (Mesh.swift)
    private var meshSlots: [String: Int] = [:]
    private var meshResources: [MTLResource] = []         // the meshes' buffers: every pass must declare it reads them
    private var meshVersion = -1
    private var grid = PartGrid()
    private var gridCells: MTLBuffer, gridList: MTLBuffer
    // the sea (Ocean.swift): its buffer, rebuilt when the sea state (wind, direction, fetch, seed) changes
    private var oceanBuf: MTLBuffer
    private var oceanSpec: OceanSpec?
    private(set) var ocean: OceanField?
    var partGridEnabled = true                            // the self-test turns it off to compare
    var gridMargin: Double? = nil { didSet { packedVersion = -1 } }      // a measuring renderer: a small margin, many cells
    var gridTargetCells: Double = 32768 { didSet { packedVersion = -1 } }
    private(set) var droppedRows = 0                      // rows past maxProgramRows (Model.swift): shown, never silent
    private var packed: [SIMD4<Float>] = []
    private var lightInfo = (first: 0, count: 0)
    private(set) var rows: [Int] = []
    private var bound = SIMD4<Float>.zero
    private var sceneTex: MTLTexture?
    private var packedVersion = -1, drawnVersion = -1
    private var drawnQuality = Quality.final
    private var drawnSize = CGSize.zero
    var overlayDirty = true
    unowned let state: AppState
    var overlay: (() -> [Segment])?
    private(set) var lastFrameMs: Double = 0
    private var draftTimes: [CFTimeInterval] = []
    private(set) var movingFPS: Double = 0
    weak var view: MTKView?

    // path tracing
    private var acc: MTLTexture?
    private var auxA: MTLTexture?, auxB: MTLTexture?                      // the denoiser's sums beside acc
    private var denoised: MTLTexture?
    private var denoisedPasses = -1
    private var accVersion = -1
    private var ptRow = 0
    private(set) var ptPasses = 0                         // complete passes over every pixel = samples per pixel
    private var msPerRow = 0.05                           // measured, so each frame's band fits the budget
    private var photonChunksThisPass = 0                  // caustic photons get frames of their own: one photon pass per sample pass
    var forceActive = false                               // agent renders run even when the app isn't in front

    // caustics
    let causticRes = 1024
    let photonGrid = 384
    private let photonChunk = 36864
    private var causBuf: MTLBuffer
    private(set) var causticOn = false
    private var causticVersion = -1
    private var photonsDone = 0
    private var recv = SIMD4<Float>.zero, launch = SIMD4<Float>.zero
    private var texelW: Float = 0.01
    // caustics on any surface: a hash grid of photon power (keys + rgb), see Shaders.metal
    static let hashSlots = 1 << 21
    private let hashKeys: MTLBuffer, hashFlux: MTLBuffer
    private var hashCell: Float = 0.01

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
        func compute(_ n: String) -> MTLComputePipelineState? { lib.makeFunction(name: n).flatMap { try? dev.makeComputePipelineState(function: $0) } }
        guard let sp = pipe("fullscreenVertex", "studioFragment", .rgba16Float),
              let pp = pipe("fullscreenVertex", "presentFragment", .bgra8Unorm),
              let p8 = pipe("fullscreenVertex", "presentFragment", .rgba8Unorm),
              let lp = pipe("lineVertex", "lineFragment", .bgra8Unorm, blend: true),
              let dp = pipe("fullscreenVertex", "ptDisplayFragment", .rgba16Float),
              let d8 = pipe("fullscreenVertex", "ptDisplayFragment", .rgba8Unorm),
              let pkp = compute("pickKernel"), let ptp = compute("ptKernel"), let php = compute("photonKernel"),
              let dp1 = compute("denoisePrep"), let dp2 = compute("denoiseStep"), let dp3 = compute("denoiseFinish"),
              let pb = dev.makeBuffer(length: 1024 * 8 * 16, options: .storageModeShared),
              let cb = dev.makeBuffer(length: 1024 * 1024 * 3 * 4, options: .storageModePrivate),
              let mt = dev.makeBuffer(length: MemoryLayout<MeshInfoGPU>.stride, options: .storageModeShared),
              let hk = dev.makeBuffer(length: Renderer.hashSlots * 4, options: .storageModeShared),
              let hf = dev.makeBuffer(length: Renderer.hashSlots * 12, options: .storageModeShared) else { return nil }
        meshTable = mt; hashKeys = hk; hashFlux = hf
        guard let gc = dev.makeBuffer(length: 16, options: .storageModeShared), let gl = dev.makeBuffer(length: 16, options: .storageModeShared) else { return nil }
        gridCells = gc; gridList = gl
        guard let ob = dev.makeBuffer(length: 64 * 16, options: .storageModeShared) else { return nil }   // header only: N = 0, no sea
        memset(ob.contents(), 0, ob.length)
        oceanBuf = ob
        studioPipe = sp; presentPipe = pp; present8Pipe = p8; linePipe = lp; displayPipe = dp; display8Pipe = d8
        pickPipe = pkp; ptPipe = ptp; photonPipe = php; partsBuf = pb; causBuf = cb
        dnPrep = dp1; dnStep = dp2; dnFinish = dp3
        let dd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        dd.usage = [.shaderRead, .shaderWrite]
        guard let dt = dev.makeTexture(descriptor: dd) else { return nil }
        dummyAux = dt
        probePipe = compute("sdfProbeKernel")
        devPipe = compute("devProbeKernel")
        viewPipe = compute("viewKernel")
        precondition(MemoryLayout<Uniforms>.stride == 3 * 64 + 24 * 16, "Uniforms layout changed: update Shaders.metal too")   // 24: + dev (12-07)
        precondition(MemoryLayout<PTParams>.stride == 6 * 16, "PTParams layout changed: update Shaders.metal too")
        precondition(MemoryLayout<MeshInfoGPU>.stride == 112, "MeshInfoGPU layout changed: update MeshInfo in Shaders.metal too")
        super.init()
    }

    // ------------------------------------------------------------ scene and uniforms
    // the mesh table follows the library: a mesh that finished baking gets a slot, and the parts are packed again
    private func refreshMeshes() {
        let lib = state.meshes
        guard meshVersion != lib.version else { return }
        meshVersion = lib.version
        var infos: [MeshInfoGPU] = []
        meshSlots = [:]
        meshResources = []
        for r in state.doc.meshes where meshSlots[r.id] == nil {
            guard let v = lib.volumes[r.id] else { continue }
            meshSlots[r.id] = infos.count
            infos.append(MeshInfoGPU(v))
            meshResources += [v.index, v.coarse, v.bricks]
        }
        for (id, v) in lib.volumes.sorted(by: { $0.key < $1.key }) where id.hasPrefix(GroupBaker.prefix) {   // baked groups (Bake.swift)
            meshSlots[id] = infos.count
            infos.append(MeshInfoGPU(v))
            meshResources += [v.index, v.coarse, v.bricks]
        }
        if infos.isEmpty { infos.append(MeshInfoGPU()) }
        if let b = device.makeBuffer(bytes: infos, length: infos.count * MemoryLayout<MeshInfoGPU>.stride, options: .storageModeShared) { meshTable = b }
        packedVersion = -1
    }
    private func bindMeshes(_ enc: MTLComputeCommandEncoder) {
        enc.setBuffer(gridCells, offset: 0, index: 7)
        enc.setBuffer(gridList, offset: 0, index: 8)
        enc.setBuffer(oceanBuf, offset: 0, index: 9)
        enc.setBuffer(meshTable, offset: 0, index: 4)
        if !meshResources.isEmpty { enc.useResources(meshResources, usage: .read) }
    }
    private func refreshOcean() {
        let s = state.doc.settings
        guard s.water else { return }
        let spec = OceanSpec(wind: s.waterWind, windDir: s.waterWindDir, fetchKm: s.waterFetch, seed: Int(s.waterSeed))
        guard spec != oceanSpec else { return }
        let f = OceanField(spec)
        let bytes = f.gpu.count * MemoryLayout<SIMD4<Float>>.stride
        if oceanBuf.length < bytes, let b = device.makeBuffer(length: bytes, options: .storageModeShared) { oceanBuf = b }
        guard oceanBuf.length >= bytes else { return }
        f.gpu.withUnsafeBytes { oceanBuf.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        oceanSpec = spec; ocean = f
    }
    private func repackIfNeeded() {
        refreshMeshes()
        refreshOcean()
        guard packedVersion != state.version else { return }
        // baked groups whose stored field is current are drawn as one stand-in part each (Bake.swift); rows still name the
        // scene's own parts (a stand-in: its group's first part), so picking is unchanged
        let (drawn, toDoc) = GroupBaker.renderParts(state.doc, volumes: state.meshes.volumes, keys: state.bakes.keys)
        let pp = packScene(drawn, groups: state.doc.groups, library: state.doc.materials, meshSlots: meshSlots,
                           terrains: state.terrains.fields(for: drawn),
                           waterLevel: state.doc.settings.water && state.doc.settings.floor ? state.doc.settings.floorY : nil, into: &packed)
        rows = pp.rows.map { $0 >= 0 ? toDoc[$0] : -1 }   // per program row: the scene part it is, or -1 for a group's row
        lightInfo = appendLights(state.doc.lights, parts: state.doc.parts, to: &packed)
        // the deviation reference (Deviation.swift), packed alone after everything else, shown or not: the shader measures
        // the model against it. Its program is an object group round it; its own row is the one that names part 0.
        devRow = nil
        if let dv = state.deviation, var ref = state.doc.parts.first(where: { $0.id == dv.ref }) {
            ref.hidden = false; ref.op = "add"
            var tmp: [SIMD4<Float>] = []
            let rp = packScene([ref], library: [], meshSlots: meshSlots, terrains: state.terrains.fields(for: [ref]), into: &tmp)
            if let k = rp.rows.firstIndex(of: 0) {
                while packed.count % 8 != 0 { packed.append(.zero) }
                let off = packed.count
                if ["fabric", "extrude", "revolve", "terrain", "forest", "sweep", "loft"].contains(ref.type) { tmp[k * 8 + 7].x += Float(off) }
                packed += tmp
                devRow = off / 8 + k
            }
        }
        grid = partGridEnabled ? buildPartGrid(drawn, program: pp, targetCells: gridTargetCells, margin: gridMargin) : PartGrid()
        droppedRows = pp.dropped
        if pp.dropped > 0 { print("Chimera: the scene has more than \(maxProgramRows) rows; \(pp.dropped) left off") }
        if grid.on {
            if let b = device.makeBuffer(bytes: grid.cells, length: grid.cells.count * 8, options: .storageModeShared) { gridCells = b }
            if !grid.list.isEmpty, let b = device.makeBuffer(bytes: grid.list, length: grid.list.count * 4, options: .storageModeShared) { gridList = b }
        }
        if packed.count * 16 > partsBuf.length, let b = device.makeBuffer(length: packed.count * 16 * 2, options: .storageModeShared) { partsBuf = b }
        packed.withUnsafeBytes { raw in partsBuf.contents().copyMemory(from: raw.baseAddress!, byteCount: min(raw.count, partsBuf.length)) }
        bound = sceneBound(drawn)
        packedVersion = state.version
        if causticVersion != state.docVersion { causticSetup() }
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
        let sc = hexToLinear(s.sunColor)
        u.sunCol = SIMD4(sc.x, sc.y, sc.z, Float(s.clouds))
        u.sky = SIMD4(Float(s.cloudSize), Float(s.cloudSeed), 0, 0)
        if grid.on {
            u.gridO = SIMD4(grid.origin, grid.cell); u.gridX = SIMD4(grid.margin, 0, 0, 0)
            u.gridN = SIMD4(grid.dims.x, grid.dims.y, grid.dims.z, 1)
        }
        u.lights = SIMD4(Float(lightInfo.first), Float(lightInfo.count), 0, 0)
        if let dv = state.deviation, let row = devRow { u.dev = SIMD4(1, Float(dv.rangeMM / 1000), Float(row), 0) }
        let hc = hexToLinear(s.hazeColor)
        u.haze = SIMD4(Float(s.haze), Float(s.hazeHeight), 0, 0); u.hazeCol = SIMD4(hc.x, hc.y, hc.z, 0)
        let wc = hexToLinear(s.waterColor)
        u.water = SIMD4(s.water ? 1 : 0, Float(s.waterWaves), Float(s.waterChop), Float(s.waterFoam)); u.waterCol = SIMD4(wc.x, wc.y, wc.z, 0)
        // the true wave surface is traced out to where its highest crest is a speck (150 x the crest height), then the flat sea
        let crest = (ocean?.hmax ?? 0) * s.waterWaves
        // whitecaps: the fold below which the measured coverage for this wind lies (Ocean.swift foldThreshold), times
        // foam^2 (Foam 2 = 4x the sea's own); the trails take 4x that again. 1.6x for the noise that breaks foam into patches.
        var fold = SIMD2<Float>(-100, -100)
        if s.water, let o = ocean, s.waterFoam > 0, s.waterWaves > 0 {
            let w = OceanField.whitecapCoverage(s.waterWind) * s.waterFoam * s.waterFoam * 1.6
            fold = SIMD2(Float(o.foldThreshold(coverage: w, amp: s.waterWaves, chop: s.waterChop)), Float(o.foldThreshold(coverage: min(w * 4, 0.6), amp: s.waterWaves, chop: s.waterChop)))
        }
        u.ocean = SIMD4(Float(min(max(150 * crest, 20), 1500)), fold.x, fold.y, 0)
        return u
    }

    private func ptParams(rowStart: Int, rowCount: Int, splat: Float = 1.5) -> PTParams {
        let s = state.doc.settings
        var p = PTParams()
        p.a = SIMD4(0, Int32(s.bounces), Int32(rowStart), Int32(rowCount))
        p.b = SIMD4(Float(s.aperture), Float(state.camera.distance), 20, 1)
        p.recv = SIMD4(recv.x, recv.y, recv.z, causticOn && photonsDone > 0 && s.floor ? 1 : 0)
        p.hash = SIMD4(hashCell, causticOn && photonsDone > 0 ? 1 : 0, 0, 0)
        let passes = Float(photonsDone) / Float(photonGrid * photonGrid)
        p.c = SIMD4(passes > 0 ? 1 / passes : 0, Float(causticRes), texelW, splat)
        p.launch = launch
        return p
    }

    // ------------------------------------------------------------ caustics
    // Only worth doing when something can focus sunlight: glass, or a mirror-like metal. Photons are aimed at those parts
    // alone (their bounding sphere, not the whole scene's), so none are wasted on plain surfaces. They land on the floor's
    // map, or in the hash grid on any other surface (cells 1/450 of the scene's radius).
    private func causticSetup() {
        causticVersion = state.docVersion
        let s = state.doc.settings
        let doc = state.doc
        let focusing = doc.parts.filter { p in let m = doc.look(p).mat; return !p.hidden && p.op == "add" && (m.glass > 0 || (m.metal > 0.5 && m.rough < 0.2)) }
        let fb = sceneBound(focusing)
        causticOn = !focusing.isEmpty && fb.w > 0 && bound.w > 0 && s.sunPower > 0
        // the floor's map covers where light focused by those parts can land: their sphere, pushed out by how far light
        // travels from their top down to the floor at this sun height (a low sun throws it far)
        let el = s.lightEl * .pi / 180
        let drop = max(0, Double(fb.y + fb.w) - s.floorY)
        let half = max(0.5, Double(fb.w) + drop / max(tan(el), 0.15))
        recv = SIMD4(fb.x, fb.z, Float(half), 0)
        launch = SIMD4(fb.x, fb.y, fb.z, fb.w * 1.05)
        texelW = Float(2 * half) / Float(causticRes)
        hashCell = max(fb.w / 400, 1e-4)                  // caustics land near what focuses them: size the grid by that
        photonsDone = 0
        if let cmd = queue.makeCommandBuffer(), let blit = cmd.makeBlitCommandEncoder() {
            blit.fill(buffer: causBuf, range: 0..<causBuf.length, value: 0)
            blit.fill(buffer: hashKeys, range: 0..<hashKeys.length, value: 0)
            blit.fill(buffer: hashFlux, range: 0..<hashFlux.length, value: 0)
            blit.endEncoding()
            cmd.commit()
        }
    }
    private func bindHash(_ enc: MTLComputeCommandEncoder) {
        enc.setBuffer(hashKeys, offset: 0, index: 5)
        enc.setBuffer(hashFlux, offset: 0, index: 6)
    }
    private func encodePhotons(_ cmd: MTLCommandBuffer, count: Int, splat: Float, uniforms u: Uniforms) {
        guard causticOn, let enc = cmd.makeComputeCommandEncoder() else { return }
        let total = photonGrid * photonGrid
        let start = photonsDone % total
        let n = min(count, total - start)
        var uu = u
        uu.res.z = 1e-5                                   // photons land on the surface itself (to 1e-4), not a pixel's width off it:
        uu.counts.y = 400                                 // the hash grid's cells are smaller than a pixel's footprint
        var p = ptParams(rowStart: 0, rowCount: 0, splat: splat)
        p.a = SIMD4(Int32(photonGrid), Int32(photonsDone / total), Int32(start), Int32(n))
        enc.setComputePipelineState(photonPipe)
        enc.setBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setBuffer(partsBuf, offset: 0, index: 1)
        enc.setBytes(&p, length: MemoryLayout<PTParams>.stride, index: 2)
        enc.setBuffer(causBuf, offset: 0, index: 3)
        bindMeshes(enc)
        bindHash(enc)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        enc.endEncoding()
        photonsDone += n
    }
    var causticPasses: Double { Double(photonsDone) / Double(photonGrid * photonGrid) }

    // ------------------------------------------------------------ drawing
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { overlayDirty = true }

    private func renderSize(_ size: CGSize, _ q: Quality, backing: Double) -> (Int, Int) {
        let scale = max(0.2, state.doc.settings.res / backing) * (q == .draft ? 0.5 : 1)
        return (max(1, Int(Double(size.width) * scale)), max(1, Int(Double(size.height) * scale)))
    }
    private func ensureSceneTex(_ w: Int, _ h: Int) -> MTLTexture? {
        if sceneTex == nil || sceneTex!.width != w || sceneTex!.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            sceneTex = device.makeTexture(descriptor: d)
        }
        return sceneTex
    }
    private func ensureAcc(_ w: Int, _ h: Int, _ cmd: MTLCommandBuffer) -> MTLTexture? {
        if acc == nil || acc!.width != w || acc!.height != h {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            acc = device.makeTexture(descriptor: d)
            auxA = device.makeTexture(descriptor: d)
            auxB = device.makeTexture(descriptor: d)
            accVersion = -1
        }
        if accVersion != state.version, let a = acc {            // anything changed: start the picture again
            clear(a, cmd)
            if let x = auxA { clear(x, cmd) }
            if let y = auxB { clear(y, cmd) }
            denoised = nil; denoisedPasses = -1
            accVersion = state.version
            ptRow = 0
            ptPasses = 0
            photonChunksThisPass = 0
        }
        return acc
    }
    private func clear(_ tex: MTLTexture, _ cmd: MTLCommandBuffer) {
        // a cleared rgba32Float texture via a render pass with a clear colour of zero
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = tex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        cmd.makeRenderCommandEncoder(descriptor: rp)?.endEncoding()
    }
    // A job must fill the GPU. Each pixel's path is a long chain of steps, so a job of a few rows takes nearly as long as
    // a big one while most of the GPU sits idle; a time budget alone then shrinks jobs to 4 rows and the render crawls
    // (measured: 7x the cost per row). 65,536 pixels a job keeps every core busy.
    private func minRows(_ width: Int) -> Int { max(4, (65536 + width - 1) / max(width, 1)) }
    private func encodePT(_ cmd: MTLCommandBuffer, acc: MTLTexture, aux: (MTLTexture, MTLTexture)? = nil, rowStart: Int, rowCount: Int, uniforms u: Uniforms) {
        guard let enc = cmd.makeComputeCommandEncoder() else { return }
        var uu = u
        var p = ptParams(rowStart: rowStart, rowCount: rowCount)
        p.a.x = aux == nil ? 0 : 1
        enc.setComputePipelineState(ptPipe)
        enc.setBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setBuffer(partsBuf, offset: 0, index: 1)
        enc.setBytes(&p, length: MemoryLayout<PTParams>.stride, index: 2)
        enc.setBuffer(causBuf, offset: 0, index: 3)
        bindMeshes(enc)
        bindHash(enc)
        enc.setTexture(acc, index: 0)
        enc.setTexture(aux?.0 ?? dummyAux, index: 1)
        enc.setTexture(aux?.1 ?? dummyAux, index: 2)
        enc.dispatchThreads(MTLSize(width: acc.width, height: rowCount, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        enc.endEncoding()
    }

    var pathTracing: Bool { state.renderMode == .path }
    private var appActive: Bool { NSApp?.isActive ?? true }
    var ptTarget: Int { Int(state.doc.settings.maxSamples) }

    func draw(in view: MTKView) {
        let now = CACurrentMediaTime()
        let moving = state.interacting || now - state.lastTouch < 0.16
        let size = view.drawableSize
        guard size.width >= 1, size.height >= 1 else { return }
        let ptWork = pathTracing && !moving && (appActive || forceActive || state.flatOut) && (ptPasses < ptTarget || accVersion != state.version)
        let studioCaustics = !pathTracing && !moving && causticOn && causticPasses < 24
        let need = state.version != drawnVersion || overlayDirty || size != drawnSize || (!moving && drawnQuality == .draft) || ptWork || studioCaustics
        guard need else { return }
        repackIfNeeded()
        let backing = Double(view.window?.backingScaleFactor ?? 2)
        guard let cmd = queue.makeCommandBuffer() else { return }
        let t0 = CACurrentMediaTime()
        let q: Quality = moving ? .draft : (pathTracing ? .pathTrace : .final)
        let (w, h) = renderSize(size, q == .draft ? .draft : .final, backing: backing)
        guard let tex = ensureSceneTex(w, h) else { return }
        let u = uniforms(width: w, height: h, quality: q == .draft ? .draft : .final)
        var ptRowsThisFrame = 0

        if q == .pathTrace, let a = ensureAcc(w, h, cmd) {
            if ptWork && ptPasses < ptTarget {
                let budget = state.flatOut || forceActive ? 40.0 : 16.0
                // Photons and rows never share a frame: the time per row is learned from the frames that only trace rows
                // (mixing them made the bands shrink to a few rows and the render crawl).
                if causticOn && causticPasses < 600 && ptRow == 0 && photonChunksThisPass < photonGrid * photonGrid / photonChunk {
                    encodePhotons(cmd, count: photonChunk, splat: 1.5, uniforms: u)
                    photonChunksThisPass += 1
                } else {
                    ptRowsThisFrame = min(h - ptRow, max(minRows(w), Int(budget / max(msPerRow, 1e-4))))
                    encodePT(cmd, acc: a, aux: auxA.flatMap { x in auxB.map { (x, $0) } }, rowStart: ptRow, rowCount: ptRowsThisFrame, uniforms: u)
                    ptRow += ptRowsThisFrame
                    if ptRow >= h { ptRow = 0; ptPasses += 1; photonChunksThisPass = 0 }
                }
            }
            // the cleaned-up view, refreshed each time a whole pass of samples is in
            var shown = a
            if state.denoise, ptPasses > 0, let x = auxA, let y = auxB {
                if denoisedPasses != ptPasses || denoised == nil { denoised = encodeDenoise(cmd, acc: a, auxA: x, auxB: y); denoisedPasses = ptPasses }
                if let dn = denoised { shown = dn }
            }
            var uu = u
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = tex
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(displayPipe)
                enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentTexture(shown, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        } else {
            if causticOn && causticPasses < (moving ? 1 : 24) {
                encodePhotons(cmd, count: moving ? photonChunk : photonChunk * 2, splat: moving ? 3 : 1.5, uniforms: u)
            }
            encodeStudio(cmd, tex, u)
        }
        guard let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else { cmd.commit(); return }
        rpd.colorAttachments[0].loadAction = .dontCare
        if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            enc.setRenderPipelineState(presentPipe)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            drawLines(enc, size: size)
            enc.endEncoding()
        }
        cmd.present(drawable)
        Perf.shared.add("cpu", (CACurrentMediaTime() - now) * 1000)
        Perf.shared.count(q == .draft ? "draft" : "final")
        let rowsDone = ptRowsThisFrame
        cmd.addCompletedHandler { [weak self] cb in
            let ms = cb.gpuEndTime > cb.gpuStartTime ? (cb.gpuEndTime - cb.gpuStartTime) * 1000 : (CACurrentMediaTime() - t0) * 1000
            Perf.shared.add("gpu", ms)
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastFrameMs = ms
                if rowsDone > 0 { self.msPerRow = 0.7 * self.msPerRow + 0.3 * (ms / Double(rowsDone)) }   // learn the cost per row
            }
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

    // band: only these rows (the rest of tex kept), for a still drawn a band at a time
    private func encodeStudio(_ cmd: MTLCommandBuffer, _ tex: MTLTexture, _ u: Uniforms, band: MTLScissorRect? = nil) {
        var uu = u
        var p = ptParams(rowStart: 0, rowCount: 0)
        let sp = MTLRenderPassDescriptor()
        sp.colorAttachments[0].texture = tex
        sp.colorAttachments[0].loadAction = band == nil ? .dontCare : .load
        sp.colorAttachments[0].storeAction = .store
        if let enc = cmd.makeRenderCommandEncoder(descriptor: sp) {
            enc.setRenderPipelineState(studioPipe)
            if let band { enc.setScissorRect(band) }
            enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentBuffer(partsBuf, offset: 0, index: 1)
            enc.setFragmentBytes(&p, length: MemoryLayout<PTParams>.stride, index: 2)
            enc.setFragmentBuffer(causBuf, offset: 0, index: 3)
            enc.setFragmentBuffer(meshTable, offset: 0, index: 4)
            enc.setFragmentBuffer(hashKeys, offset: 0, index: 5)
            enc.setFragmentBuffer(hashFlux, offset: 0, index: 6)
            enc.setFragmentBuffer(gridCells, offset: 0, index: 7)
            enc.setFragmentBuffer(gridList, offset: 0, index: 8)
            enc.setFragmentBuffer(oceanBuf, offset: 0, index: 9)
            if !meshResources.isEmpty { enc.useResources(meshResources, usage: .read, stages: .fragment) }
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            enc.endEncoding()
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
        guard let out = device.makeBuffer(length: 48, options: .storageModeShared), let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return PickResult(kind: .none) }
        enc.setComputePipelineState(pickPipe)
        enc.setBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setBuffer(partsBuf, offset: 0, index: 1)
        enc.setBuffer(out, offset: 0, index: 2)
        bindMeshes(enc)
        enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        let v = out.contents().load(as: SIMD4<Float>.self)
        let code = Int(v.x.rounded())
        let pt = SIMD3<Double>(Double(v.y), Double(v.z), Double(v.w))
        let nv = out.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2)[1]
        if code >= 0, code < rows.count, rows[code] >= 0 { return PickResult(kind: .part, index: rows[code], point: pt, normal: simd_normalize(SIMD3(Double(nv.x), Double(nv.y), Double(nv.z)))) }
        if code == -2 { return PickResult(kind: .floor, index: nil, point: pt) }
        return PickResult(kind: .none, index: nil, point: nil)
    }
    func pick(ndc: SIMD2<Double>, aspect: Double) -> PickResult {
        repackIfNeeded()
        var u = uniforms(width: Int(1000 * aspect), height: 1000, quality: .final)
        u.counts.y = 400
        u.flags.w = 1
        u.pickNdc = SIMD4(Float(ndc.x), Float(ndc.y), 0, 0)
        return runPick(u)
    }
    // the sea where a ray meets it (the self-test): the point, the surface's normal and height there, its Jacobian, the
    // slope variance turned roughness, and the foam
    func seaProbe(ro: SIMD3<Double>, rd: SIMD3<Double>, footprint: Float = 1e-6) -> (point: SIMD3<Double>, normal: SIMD3<Double>, height: Double, jacobian: Double, variance: Double, foam: Double)? {
        repackIfNeeded()
        var u = uniforms(width: 1000, height: 1000, quality: .final)
        u.res.z = footprint
        u.counts.y = 400
        u.flags.w = 2
        u.pickRo = SIMD4(Float(ro.x), Float(ro.y), Float(ro.z), 1)
        u.pickRd = SIMD4(Float(rd.x), Float(rd.y), Float(rd.z), 0)
        guard let out = device.makeBuffer(length: 48, options: .storageModeShared), let cmd = queue.makeCommandBuffer(),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(pickPipe)
        enc.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        enc.setBuffer(partsBuf, offset: 0, index: 1)
        enc.setBuffer(out, offset: 0, index: 2)
        bindMeshes(enc)
        enc.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit(); cmd.waitUntilCompleted()
        let v = out.contents().bindMemory(to: SIMD4<Float>.self, capacity: 3)
        guard Int(v[0].x.rounded()) == -2 else { return nil }
        let d = { (x: SIMD4<Float>) in SIMD3<Double>(Double(x.x), Double(x.y), Double(x.z)) }
        return (d(SIMD4(v[0].y, v[0].z, v[0].w, 0)), d(v[1]), Double(v[1].w), Double(v[2].x), Double(v[2].y), Double(v[2].z))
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

    // ------------------------------------------------------------ still pictures (export, headless, agents)
    private func readRGBA8(_ tex: MTLTexture) -> CGImage? {
        let w = tex.width, h = tex.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    private func rgba8Target(_ w: Int, _ h: Int) -> MTLTexture? {
        let o = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: w, height: h, mipmapped: false)
        o.usage = [.renderTarget]
        o.storageMode = .shared
        return device.makeTexture(descriptor: o)
    }
    private func fullscreen(_ cmd: MTLCommandBuffer, _ pipe: MTLRenderPipelineState, into target: MTLTexture, _ setup: (MTLRenderCommandEncoder) -> Void) {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cmd.makeRenderCommandEncoder(descriptor: rp) else { return }
        enc.setRenderPipelineState(pipe)
        setup(enc)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
    }
    // the studio view at an exact size
    func capture(width: Int, height: Int) -> CGImage? {
        repackIfNeeded()
        if causticOn {                                   // let the floor's caustics fill in first
            while causticPasses < 24, let cmd = queue.makeCommandBuffer() {
                encodePhotons(cmd, count: photonChunk * 4, splat: 1.5, uniforms: uniforms(width: width, height: height, quality: .final))
                cmd.commit(); cmd.waitUntilCompleted()
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let tex = device.makeTexture(descriptor: d), let out = rgba8Target(width, height) else { return nil }
        // a band of 32 rows per GPU job: one job for the whole picture ran past the GPU's time limit on a 35,000-blob scene
        // (2026-12-07: the still came out black, or black in squares), as the path tracer's banded passes already avoid
        let u = uniforms(width: width, height: height, quality: .final)
        var y = 0
        while y < height {
            guard let c = queue.makeCommandBuffer() else { return nil }
            encodeStudio(c, tex, u, band: MTLScissorRect(x: 0, y: y, width: width, height: min(32, height - y)))
            c.commit(); c.waitUntilCompleted()
            y += 32
        }
        guard let cmd = queue.makeCommandBuffer() else { return nil }
        fullscreen(cmd, present8Pipe, into: out) { $0.setFragmentTexture(tex, index: 0) }
        cmd.commit()
        cmd.waitUntilCompleted()
        return readRGBA8(out)
    }
    // A path-traced picture: runs to `samples` in GPU jobs of about `budgetMs` each (never smaller than fills the GPU), so
    // even a big render never hogs the GPU in one go. duty < 1 rests between jobs: 0.5 leaves the GPU idle as long as each
    // job ran. progress(samplesDone) can stop it early by returning false.
    // denoise: also keep the denoiser's sums and return the cleaned picture; raw (if given) receives the picture as traced.
    func renderPath(width: Int, height: Int, samples: Int, budgetMs: Double = 40, duty: Double = 1, denoise: Bool = false,
                    raw: ((CGImage) -> Void)? = nil, progress: ((Int) -> Bool)? = nil) -> CGImage? {
        repackIfNeeded()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        guard let a = device.makeTexture(descriptor: d) else { return nil }
        var aux: (MTLTexture, MTLTexture)? = nil
        if denoise, let x = device.makeTexture(descriptor: d), let y = device.makeTexture(descriptor: d) { aux = (x, y) }
        let u = uniforms(width: width, height: height, quality: .final)
        if let cmd = queue.makeCommandBuffer() { clear(a, cmd); if let (x, y) = aux { clear(x, cmd); clear(y, cmd) }; cmd.commit() }
        var row = 0, done = 0, perRow = 0.05
        var stats = (jobs: 0, gpuMs: 0.0, rows: 0)
        let wall0 = CACurrentMediaTime()
        defer {
            if ProcessInfo.processInfo.environment["CHIMERA_PERF"] != nil {
                print(String(format: "renderPath: %d jobs, %.1f rows a job, GPU %.1f ms a job (%.0f%% of %.1f s wall)", stats.jobs,
                             Double(stats.rows) / Double(max(stats.jobs, 1)), stats.gpuMs / Double(max(stats.jobs, 1)),
                             stats.gpuMs / 10 / (CACurrentMediaTime() - wall0), CACurrentMediaTime() - wall0))
            }
        }
        while done < samples {
            // two photon passes per sample pass (caustics need more photons than the picture needs samples), in jobs of their
            // own (so the time per row below is the rows' alone)
            if row == 0 && causticOn && causticPasses < 600 {
                for _ in 0..<(2 * photonGrid * photonGrid / photonChunk) {
                    guard let pc = queue.makeCommandBuffer() else { break }
                    encodePhotons(pc, count: photonChunk, splat: 1.5, uniforms: u)
                    pc.commit(); pc.waitUntilCompleted()
                    let pm = (pc.gpuEndTime - pc.gpuStartTime) * 1000
                    if duty < 1, pm > 0 { usleep(useconds_t(min(pm * (1 / duty - 1), 500) * 1000)) }
                }
            }
            guard let cmd = queue.makeCommandBuffer() else { break }
            let n = min(height - row, max(minRows(width), Int(budgetMs / max(perRow, 1e-4))))
            encodePT(cmd, acc: a, aux: aux, rowStart: row, rowCount: n, uniforms: u)
            cmd.commit()
            cmd.waitUntilCompleted()
            let ms = (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
            if ms > 0 { perRow = 0.7 * perRow + 0.3 * ms / Double(n) }
            stats.jobs += 1; stats.gpuMs += ms; stats.rows += n
            if duty < 1, ms > 0 { usleep(useconds_t(min(ms * (1 / duty - 1), 500) * 1000)) }   // the GPU is the rest of the Mac's too
            row += n
            if row >= height { row = 0; done += 1; if let p = progress, !p(done) { break } }
        }
        var uu = u
        func toImage(_ t: MTLTexture) -> CGImage? {
            guard let cmd = queue.makeCommandBuffer(), let o = rgba8Target(width, height) else { return nil }
            fullscreen(cmd, display8Pipe, into: o) { enc in
                enc.setFragmentBytes(&uu, length: MemoryLayout<Uniforms>.stride, index: 0)
                enc.setFragmentTexture(t, index: 0)
            }
            cmd.commit()
            cmd.waitUntilCompleted()
            return readRGBA8(o)
        }
        guard let (x, y) = aux else { return toImage(a) }
        if let r = raw, let img = toImage(a) { r(img) }
        guard let cmd = queue.makeCommandBuffer(), let dn = encodeDenoise(cmd, acc: a, auxA: x, auxB: y) else { return toImage(a) }
        cmd.commit()
        cmd.waitUntilCompleted()
        return toImage(dn)
    }

    // The denoiser: prep (divide out the surface colour, measure the noise and the distance's slope), five a-trous steps
    // spreading 1, 2, 4, 8, 16 pixels, then the colour back on. Returns a texture in the accumulation layout (count 1).
    private func encodeDenoise(_ cmd: MTLCommandBuffer, acc a: MTLTexture, auxA: MTLTexture, auxB: MTLTexture) -> MTLTexture? {
        let w = a.width, h = a.height
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        guard let illum = device.makeTexture(descriptor: d), let pong = device.makeTexture(descriptor: d),
              let guide = device.makeTexture(descriptor: d), let slope = device.makeTexture(descriptor: d),
              let out = device.makeTexture(descriptor: d) else { return nil }
        let tg = MTLSize(width: 8, height: 8, depth: 1), grid = MTLSize(width: w, height: h, depth: 1)
        func run(_ p: MTLComputePipelineState, _ tex: [MTLTexture], _ step: Int32? = nil) {
            guard let enc = cmd.makeComputeCommandEncoder() else { return }
            enc.setComputePipelineState(p)
            for (i, t) in tex.enumerated() { enc.setTexture(t, index: i) }
            if let s = step { var v = SIMD4<Int32>(s, 0, 0, 0); enc.setBytes(&v, length: 16, index: 0) }
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
            enc.endEncoding()
        }
        run(dnPrep, [a, auxA, auxB, illum, guide, slope])
        var src = illum, dst = pong
        for i in 0..<5 {
            run(dnStep, [src, guide, slope, dst], Int32(1 << i))
            swap(&src, &dst)
        }
        run(dnFinish, [src, a, auxA, out])
        return out
    }
    // the on-screen path-traced picture as it is now (Export image in the path-traced view)
    func capturePathNow() -> CGImage? {
        guard let a0 = acc, ptPasses > 0 || ptRow > 0, let out = rgba8Target(a0.width, a0.height), let cmd = queue.makeCommandBuffer() else { return nil }
        let a = state.denoise ? (denoised ?? a0) : a0
        var u = uniforms(width: a.width, height: a.height, quality: .final)
        fullscreen(cmd, display8Pipe, into: out) { enc in
            enc.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setFragmentTexture(a, index: 0)
        }
        cmd.commit()
        cmd.waitUntilCompleted()
        return readRGBA8(out)
    }

    // the scene's distance at each point (BlobFit.swift: the scan as a distance field), in batches
    func sdfProbe(_ pts: [SIMD3<Float>]) -> [Float] { probe(pts, probePipe) }
    // the deviation reference's signed distance at each point (1e9 everywhere when the overlay is off)
    func deviationProbe(_ pts: [SIMD3<Float>]) -> [Float] { probe(pts, devPipe) }
    private func probe(_ pts: [SIMD3<Float>], _ pipe: MTLComputePipelineState?) -> [Float] {
        repackIfNeeded()
        guard let pipe, !pts.isEmpty else { return [] }
        var out = [Float](repeating: 0, count: pts.count)
        let u0 = uniforms(width: 1000, height: 1000, quality: .final)
        let batch = 262_144
        var start = 0
        while start < pts.count {
            let n = min(batch, pts.count - start)
            var pp = pts[start..<(start + n)].map { SIMD4<Float>($0, 0) }
            guard let pb = device.makeBuffer(bytes: &pp, length: n * 16, options: .storageModeShared),
                  let ob = device.makeBuffer(length: n * 4, options: .storageModeShared),
                  let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { break }
            var u = u0, nn = UInt32(n)
            u.res.z = 1e-6
            enc.setComputePipelineState(pipe)
            enc.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setBuffer(partsBuf, offset: 0, index: 1)
            bindMeshes(enc)
            enc.setBuffer(pb, offset: 0, index: 10)
            enc.setBuffer(ob, offset: 0, index: 11)
            enc.setBytes(&nn, length: 4, index: 12)
            enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            enc.endEncoding()
            cmd.commit(); cmd.waitUntilCompleted()
            let f = ob.contents().bindMemory(to: Float.self, capacity: n)
            for k in 0..<n { out[start + k] = f[k] }
            start += n
        }
        return out
    }

    // Orthographic rays for a drawing's view (Drawing.swift): from each origin along dir, the first surface's distance (or -1)
    // and its normal (measured across nrmEps), and the row of the part that owns the point (-1: none). hitEps: how close
    // counts as on the surface (metres).
    // graze: how close each ray skimmed past a surface before it hit (a local minimum of the distance; 1e9: never)
    // minStep: no march step shorter (a ray alongside a wall would otherwise creep)
    func viewProbe(_ origins: [SIMD3<Float>], dir: SIMD3<Float>, hitEps: Float, nrmEps: Float, minStep: Float = 0) -> (hits: [SIMD4<Float>], owners: [Int32], graze: [Float]) {
        repackIfNeeded()
        guard let pipe = viewPipe, !origins.isEmpty else { return ([], [], []) }
        var hits = [SIMD4<Float>](repeating: SIMD4(-1, 0, 0, 0), count: origins.count), owners = [Int32](repeating: -1, count: origins.count)
        var grazes = [Float](repeating: 1e9, count: origins.count)
        var u0 = uniforms(width: 1000, height: 1000, quality: .final)
        u0.res.z = 1e-6
        let batch = 262_144
        var start = 0
        while start < origins.count {
            let n = min(batch, origins.count - start)
            var pp = origins[start..<(start + n)].map { SIMD4<Float>($0, 0) }
            guard let pb = device.makeBuffer(bytes: &pp, length: n * 16, options: .storageModeShared),
                  let ob = device.makeBuffer(length: n * 16, options: .storageModeShared),
                  let wb = device.makeBuffer(length: n * 4, options: .storageModeShared),
                  let gb = device.makeBuffer(length: n * 4, options: .storageModeShared),
                  let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { break }
            var u = u0, nn = UInt32(n), d4 = SIMD4<Float>(dir, minStep), e2 = SIMD2<Float>(hitEps, nrmEps)
            enc.setComputePipelineState(pipe)
            enc.setBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            enc.setBuffer(partsBuf, offset: 0, index: 1)
            bindMeshes(enc)
            enc.setBuffer(pb, offset: 0, index: 10)
            enc.setBuffer(ob, offset: 0, index: 11)
            enc.setBuffer(wb, offset: 0, index: 12)
            enc.setBytes(&d4, length: 16, index: 13)
            enc.setBytes(&e2, length: 8, index: 14)
            enc.setBytes(&nn, length: 4, index: 15)
            enc.setBuffer(gb, offset: 0, index: 16)
            enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            enc.endEncoding()
            cmd.commit(); cmd.waitUntilCompleted()
            let f = ob.contents().bindMemory(to: SIMD4<Float>.self, capacity: n), w = wb.contents().bindMemory(to: Int32.self, capacity: n)
            let gp = gb.contents().bindMemory(to: Float.self, capacity: n)
            for k in 0..<n { hits[start + k] = f[k]; owners[start + k] = w[k]; grazes[start + k] = gp[k] }
            start += n
        }
        return (hits, owners, grazes)
    }

    // ------------------------------------------------------------ test probes
    // average radiance along ONE fixed ray over many samples (the white-furnace checks)
    func ptProbe(ro: SIMD3<Double>, rd: SIMD3<Double>, samples: Int, setup: (inout Uniforms) -> Void) -> SIMD3<Double> {
        repackIfNeeded()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .shared
        guard let a = device.makeTexture(descriptor: d) else { return .zero }
        var u = uniforms(width: 64, height: 64, quality: .final)
        u.flags.w = 2
        u.pickRo = SIMD4(Float(ro.x), Float(ro.y), Float(ro.z), 0)
        u.pickRd = SIMD4(Float(rd.x), Float(rd.y), Float(rd.z), 0)
        setup(&u)
        if let cmd = queue.makeCommandBuffer() { clear(a, cmd); cmd.commit(); cmd.waitUntilCompleted() }
        var left = samples
        while left > 0, let cmd = queue.makeCommandBuffer() {
            for _ in 0..<min(64, left) { encodePT(cmd, acc: a, rowStart: 0, rowCount: 1, uniforms: u) }
            left -= min(64, left)
            cmd.commit(); cmd.waitUntilCompleted()
        }
        var px = [Float](repeating: 0, count: 4)
        a.getBytes(&px, bytesPerRow: 16, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        return SIMD3(Double(px[0]), Double(px[1]), Double(px[2])) / Double(max(px[3], 1))
    }
    // the caustic map's average irradiance over a small square of floor around (x, z)
    func causticProbe(x: Double, z: Double, halfTexels: Int = 8) -> SIMD3<Double> {
        let n = causticRes
        guard let shared = device.makeBuffer(length: causBuf.length, options: .storageModeShared), let cmd = queue.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else { return .zero }
        blit.copy(from: causBuf, sourceOffset: 0, to: shared, destinationOffset: 0, size: causBuf.length)
        blit.endEncoding()
        cmd.commit(); cmd.waitUntilCompleted()
        let f = shared.contents().bindMemory(to: Float.self, capacity: n * n * 3)
        let cx = Int(((x - Double(recv.x)) / (2 * Double(recv.z)) + 0.5) * Double(n)), cz = Int(((z - Double(recv.y)) / (2 * Double(recv.z)) + 0.5) * Double(n))
        var sum = SIMD3<Double>.zero, cnt = 0.0
        for j in (cz - halfTexels)...(cz + halfTexels) { for i in (cx - halfTexels)...(cx + halfTexels) where i >= 0 && j >= 0 && i < n && j < n {
            let k = (j * n + i) * 3
            sum += SIMD3(Double(f[k]), Double(f[k + 1]), Double(f[k + 2])); cnt += 1
        } }
        let passes = causticPasses
        return passes > 0 ? sum / cnt / passes : .zero
    }
    // the same key and slot as cellKey / cellSlot in Shaders.metal
    private static func mix32(_ x: UInt32) -> UInt32 { var h = x; h ^= h >> 16; h = h &* 0x7feb352d; h ^= h >> 15; h = h &* 0x846ca68b; h ^= h >> 16; return h }
    static func cellKey(_ c: SIMD3<Int32>) -> UInt32 {
        let k = mix32(UInt32(bitPattern: c.x) &+ mix32(UInt32(bitPattern: c.y) &+ mix32(UInt32(bitPattern: c.z) &+ 0x9e3779b9)))
        return k == 0 ? 1 : k
    }
    static func cellSlot(_ c: SIMD3<Int32>) -> Int {
        Int(mix32(UInt32(bitPattern: c.z) ^ mix32(UInt32(bitPattern: c.y) ^ mix32(UInt32(bitPattern: c.x) ^ 0x85ebca6b))) & UInt32(hashSlots - 1))
    }
    // the hash grid's irradiance on a surface facing n, averaged over a square of (2 half + 1)^2 cells around p
    func causticHashProbe(_ p: SIMD3<Double>, normal n: SIMD3<Double>, half: Int = 6) -> SIMD3<Double> {
        guard causticOn, photonsDone > 0 else { return .zero }
        let keys = hashKeys.contents().bindMemory(to: UInt32.self, capacity: Renderer.hashSlots)
        let flux = hashFlux.contents().bindMemory(to: Float.self, capacity: Renderer.hashSlots * 3)
        let key = Renderer.cellKey, slot = Renderer.cellSlot
        let r = Double(hashCell)
        let t1 = simd_normalize(abs(n.y) < 0.9 ? simd_cross(n, SIMD3(0, 1, 0)) : simd_cross(n, SIMD3(1, 0, 0))), t2 = simd_cross(n, t1)
        var sum = SIMD3<Double>.zero, cnt = 0.0
        for j in -half...half { for i in -half...half {
            let q = p + (t1 * Double(i) + t2 * Double(j)) * r
            let c = SIMD3<Int32>(Int32((q.x / r).rounded(.down)), Int32((q.y / r).rounded(.down)), Int32((q.z / r).rounded(.down)))
            var s = slot(c)
            let k = key(c)
            for _ in 0..<16 {
                if keys[s] == k { sum += SIMD3(Double(flux[s * 3]), Double(flux[s * 3 + 1]), Double(flux[s * 3 + 2])); break }
                if keys[s] == 0 { break }
                s = (s + 1) & (Renderer.hashSlots - 1)
            }
            cnt += 1
        } }
        let area = r * r / max(abs(n.x) + abs(n.y) + abs(n.z), 1)
        return sum / cnt / area / causticPasses
    }
    func runPhotonPasses(_ passes: Int) {
        repackIfNeeded()
        let u = uniforms(width: 64, height: 64, quality: .final)
        for _ in 0..<(passes * 4) {
            guard let cmd = queue.makeCommandBuffer() else { break }
            encodePhotons(cmd, count: photonChunk, splat: 1.5, uniforms: u)
            cmd.commit(); cmd.waitUntilCompleted()
        }
    }
}
