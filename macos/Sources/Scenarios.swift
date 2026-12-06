// Chimera Modeler (macOS): the scenario harness. `"Chimera Modeler" --scenarios OUTDIR` models twenty scenes the way a
// person would, through the same calls the buttons, menus and sliders make (addPart with the op picked, the inspector's
// field edits followed by commit, Duplicate, Delete, Separate, the list's up/down, hide, presets, the material library,
// plants, architecture, mesh import, settings, the camera). After EVERY step it checks:
//   1. the scene survives save + open unchanged (byte for byte),
//   2. undo then redo gives back exactly the same scene,
//   3. a small studio render has no error magenta and is not blank.
// Each finished scene is saved (OUTDIR/NN-name.json), rendered (studio and path-traced, denoised) and put on a contact
// sheet (OUTDIR/contact-sheet.png). Note: plants and architecture write their OBJ files to the app's usual folders.
import AppKit
import Foundation
import simd

final class ScenarioRunner {
    let state = AppState(fresh: true)
    let renderer: Renderer
    var steps = 0, failures: [String] = []
    var scenario = ""

    init?() {
        guard let r = Headless.makeRenderer(state) else { return nil }
        renderer = r
    }
    func fail(_ s: String) { failures.append("\(scenario): \(s)"); print("     problem: " + s); fflush(stdout) }

    // ---- the three checks, after every step
    func verify(_ what: String, render: Bool = true) {
        steps += 1
        guard let a = try? state.encoded(state.doc) else { fail("\(what): the scene would not encode"); return }
        if let d = try? JSONDecoder().decode(SceneDoc.self, from: a), let b = try? state.encoded(d) {
            if a != b {
                fail("\(what): the scene changed after save + open (\(firstDifference(a, b)))")
                if ProcessInfo.processInfo.environment["CHIMERA_DIFF"] != nil {     // both versions round the first difference
                    let x = [UInt8](a), y = [UInt8](b)
                    let i = (0..<min(x.count, y.count)).first { x[$0] != y[$0] } ?? min(x.count, y.count)
                    func around(_ v: [UInt8]) -> String { String(decoding: v[max(0, i - 160)..<min(v.count, i + 160)], as: UTF8.self) }
                    print("     saved:  " + around(x).replacingOccurrences(of: "\n", with: " ")); print("     reread: " + around(y).replacingOccurrences(of: "\n", with: " "))
                }
            }
        } else { fail("\(what): the saved scene would not open") }
        if state.canUndo {
            let sel = state.selectedPart?.id, selL = state.selLight, extra = state.extraSel, selG = state.selGroups   // undo + redo drops the selection
            state.undo(); state.redo()
            state.select(sel); state.extraSel = extra; state.selLight = selL; state.selGroups = selG
            if (try? state.encoded(state.doc)) != a { fail("\(what): undo then redo did not give back the same scene") }
        }
        if render {
            if !state.doc.meshes.isEmpty { state.meshes.syncNow(state.doc.meshes) }
            guard let img = renderer.capture(width: 96, height: 64) else { fail("\(what): no picture"); return }
            let px = pixels(img)
            var magenta = 0, black = 0
            for i in stride(from: 0, to: px.count, by: 4) {
                if px[i] > 250 && px[i + 1] < 5 && px[i + 2] > 250 { magenta += 1 }
                if px[i] < 2 && px[i + 1] < 2 && px[i + 2] < 2 { black += 1 }
            }
            if magenta > 0 { fail("\(what): \(magenta) error-magenta pixels") }
            if black > px.count / 4 * 98 / 100 { fail("\(what): the picture is blank") }
        }
    }
    private func firstDifference(_ a: Data, _ b: Data) -> String {
        let x = [UInt8](a), y = [UInt8](b)
        let n = min(x.count, y.count)
        let i = (0..<n).first { x[$0] != y[$0] } ?? n
        let lo = max(0, i - 40)
        return "near: " + (String(bytes: x[lo..<min(x.count, i + 40)], encoding: .utf8) ?? "?")
    }
    func pixels(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        buf.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            ctx?.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }

    // ---- what a person does
    func begin(_ name: String) { scenario = name; state.load(SceneDoc(), url: nil); state.doc.name = name }
    // pick the op, press a shape button (a new object when nothing is selected), then set its fields as the inspector does
    @discardableResult func add(_ type: String, _ pos: [Double], _ size: [Double]? = nil, newObject: Bool = false,
                                _ f: (inout Part) -> Void = { _ in }) -> String {
        add(type, "add", pos, size, newObject: newObject, f)
    }
    @discardableResult func add(_ type: String, _ op: String, _ pos: [Double], _ size: [Double]? = nil, newObject: Bool = false,
                                _ f: (inout Part) -> Void = { _ in }) -> String {
        if newObject { state.select(nil) }
        state.newOp = op
        state.addPart(type)
        verify("add \(type) (\(op))", render: false)
        edit("set up the new \(type)") { p in p.pos = pos; if let size { p.size = size }; f(&p) }
        return state.selectedPart?.id ?? ""
    }
    func edit(_ what: String, _ f: (inout Part) -> Void) {
        guard let i = state.selectedIndex else { fail("\(what): nothing selected"); return }
        f(&state.doc.parts[i]); state.commit(); verify(what)
    }
    func settings(_ what: String, render: Bool = true, _ f: (inout Settings) -> Void) { f(&state.doc.settings); state.commit(); verify(what, render: render) }
    func act(_ what: String, render: Bool = true, _ f: () -> Void) { f(); verify(what, render: render) }
    func starter(_ id: String) -> MaterialDef { starterMaterials().first { $0.id == id }! }
    func use(_ material: String) {
        guard let id = state.selectedPart?.id else { fail("use \(material): nothing selected"); return }
        act("give it \(material)") { state.addToLibrary(starter(material), assignTo: id) }
    }
    func editMaterial(_ id: String, _ what: String, _ f: (inout MaterialDef) -> Void) {
        guard let i = state.doc.materials.firstIndex(where: { $0.id == id }) else { fail("\(what): no material \(id)"); return }
        f(&state.doc.materials[i]); state.commit(); verify(what)
    }

    // ---- the end of a scenario: save, render both ways
    var keepCamera = false
    func finish(_ n: Int, to dir: URL) -> CGImage? {
        if !keepCamera { state.frameAll() }
        keepCamera = false
        if !state.doc.meshes.isEmpty { state.meshes.syncNow(state.doc.meshes) }
        let base = dir.appendingPathComponent(String(format: "%02d-%@", n, scenario.replacingOccurrences(of: " ", with: "-")))
        try? state.encoded(state.doc).write(to: base.appendingPathExtension("json"))
        if let s = renderer.capture(width: 480, height: 320) { writePNG(s, base.path + "-studio.png") }
        let p = renderer.renderPath(width: 480, height: 320, samples: 24, budgetMs: 60, duty: 1, denoise: true)
        if let p { writePNG(p, base.path + "-path.png") } else { fail("the path tracer gave no picture") }
        return p
    }
    func writePNG(_ img: CGImage, _ path: String) {
        if let d = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) { try? d.write(to: URL(fileURLWithPath: path)) }
    }
}

// a small mesh file to import: a tetrahedron and a cube as two parts (o lines), so the import keeps them separate
private func writeTestOBJ(_ url: URL) {
    var s = "o tetra\nv 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 3 2\nf 1 2 4\nf 1 4 3\nf 2 3 4\no cube\n"
    let c: [[Double]] = [[2, 0, 0], [3, 0, 0], [3, 1, 0], [2, 1, 0], [2, 0, 1], [3, 0, 1], [3, 1, 1], [2, 1, 1]]
    for v in c { s += "v \(v[0]) \(v[1]) \(v[2])\n" }
    for f in [[5, 8, 7, 6], [5, 6, 10, 9], [6, 7, 11, 10], [7, 8, 12, 11], [8, 5, 9, 12], [9, 10, 11, 12]] {
        s += "f \(f[0]) \(f[1]) \(f[2])\nf \(f[0]) \(f[2]) \(f[3])\n"
    }
    try? s.write(to: url, atomically: true, encoding: .utf8)
}

func runScenarios(outDir: URL) -> Bool {
    try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
    guard let R = ScenarioRunner() else { print("FAIL no Metal device"); return false }
    var sheet: [(String, CGImage)] = []
    let t0 = Date()
    let only = ProcessInfo.processInfo.environment["CHIMERA_SCENARIO"]   // run just the scenes whose name contains this
    func scene(_ name: String, _ build: () -> Void) {
        if let only, !only.split(separator: ",").contains(where: { name.contains($0) }) { return }
        R.begin(name)
        let f0 = R.failures.count, s0 = R.steps
        build()
        if let img = R.finish(sheet.count + 1, to: outDir) { sheet.append((name, img)) }
        print(String(format: "%@ %2d. %@: %d steps%@", R.failures.count == f0 ? "ok  " : "FAIL", sheet.count, name, R.steps - s0,
                     R.failures.count == f0 ? "" : ", \(R.failures.count - f0) problems"))
        fflush(stdout)
    }

    scene("snowman") {
        R.add("sphere", [0, 0.5, 0], [0.5, 0.5, 0.5], newObject: true) { $0.color = "#f4f4f4"; $0.name = "body" }
        R.add("sphere", [0, 1.15, 0], [0.36, 0.36, 0.36]) { $0.blend = 0.12; $0.style = "smoother" }
        R.add("sphere", [0, 1.65, 0], [0.24, 0.24, 0.24]) { $0.blend = 0.08 }
        R.add("cone", [0, 1.65, 0.33], [0.05, 0.16, 0.05]) { $0.rot = [90, 0, 0]; $0.color = "#e07020" }
        R.add("sphere", "paint", [0.09, 1.74, 0.2], [0.035, 0.035, 0.035]) { $0.color = "#111111"; $0.mirror = [true, false, false] }
        for y in [0.95, 1.15, 1.35] { R.add("sphere", "paint", [0, y, 0.36], [0.04, 0.04, 0.04]) { $0.color = "#202020"; $0.blend = 0 } }
        R.act("clay preset") { R.state.select(R.state.doc.parts[0].id); R.state.applyPreset("clay") }
        R.act("undo the preset") { R.state.undo() }
        R.act("redo the preset") { R.state.redo() }
    }
    scene("cup with a hard-edged handle") {
        let cup = R.add("cylinder", [0, 0.45, 0], [0.4, 0.45, 0.4], newObject: true) { $0.round = 0.03 }
        R.add("cylinder", "subtract", [0, 0.55, 0], [0.34, 0.45, 0.34]) { $0.blend = 0.03 }
        R.add("torus", [0.45, 0.5, 0], [0.18, 0.05, 0.18]) { $0.rot = [90, 0, 0]; $0.blend = 0.06; $0.style = "round"; $0.hardEdge = true; $0.color = "#c03030" }
        R.state.select(cup); R.use("terracotta")
        R.act("hard edge off and on") { R.edit("hard edge off") { $0.hardEdge = false }; R.edit("hard edge on") { $0.hardEdge = true } }
    }
    scene("every primitive") {
        for (k, t) in primitiveTypes.enumerated() {
            R.add(t, [Double(k) * 1.1 - 3.3, 0.5, 0], nil, newObject: true) { p in p.round = typeInfo[t]!.round ? 0.05 : 0; p.rot = [10, Double(k) * 20, 0] }
        }
    }
    scene("every blend style") {
        for (k, st) in blendStyles.enumerated() {
            let x = Double(k) * 1.3 - 2.6
            R.add("box", [x, 0.35, 0], [0.35, 0.35, 0.35], newObject: true) { $0.round = 0.02 }
            R.add("sphere", [x + 0.3, 0.75, 0], [0.3, 0.3, 0.3]) { $0.blend = 0.2; $0.style = st }
        }
    }
    scene("every op and the order") {
        R.add("box", [0, 0.5, 0], [0.5, 0.5, 0.5], newObject: true) { $0.round = 0.04 }
        R.add("sphere", "subtract", [0.4, 0.9, 0.4], [0.35, 0.35, 0.35]) { $0.blend = 0.05 }
        R.add("sphere", "intersect", [0, 0.5, 0], [0.72, 0.72, 0.72]) { $0.blend = 0.03 }
        R.add("box", "paint", [0, 0.25, 0], [0.6, 0.06, 0.6]) { $0.color = "#d4a017"; $0.blend = 0 }
        R.act("move the paint up the list") { R.state.moveSelected(-1) }
        R.act("and back down") { R.state.moveSelected(1) }
        R.act("hide the intersect") { R.state.toggleHidden(R.state.doc.parts[2].id) }
        R.act("show it again") { R.state.toggleHidden(R.state.doc.parts[2].id) }
    }
    scene("objects never melt") {
        let a = R.add("sphere", [-0.3, 0.5, 0], [0.5, 0.5, 0.5], newObject: true) { $0.blend = 0.3 }
        R.add("sphere", [0.4, 0.5, 0], [0.4, 0.4, 0.4], newObject: true) { $0.blend = 0.3; $0.color = "#3070c0" }
        R.act("join it to the first object") { R.state.setGroup(R.state.doc.parts.first { $0.id == a }!.group) }
        R.act("separate it again") { R.state.separateSelected() }
        R.act("duplicate") { R.state.duplicate() }
        R.edit("move the copy") { $0.pos = [1.3, 0.4, 0] }
        R.act("delete it") { R.state.deleteSelected() }
    }
    scene("mirrors") {
        R.add("box", [0, 0.6, 0], [0.3, 0.6, 0.3], newObject: true) { $0.round = 0.05 }
        R.add("sphere", [0.5, 0.9, 0.3], [0.18, 0.18, 0.18]) { $0.mirror = [true, false, false]; $0.blend = 0.08 }
        R.add("capsule", [0.3, 0.2, 0.35], [0.08, 0.2, 0.08]) { $0.mirror = [true, false, true]; $0.blend = 0.06 }
        R.edit("mirror y as well") { $0.mirror = [true, true, true]; $0.pos = [0.3, 1.0, 0.35] }
    }
    scene("material library") {
        let ids = starterMaterials().map { $0.id }
        for (k, id) in ids.enumerated() {
            R.add("sphere", [Double(k % 6) * 0.9 - 2.25, 0.35, Double(k / 6) * 0.9 - 0.9], [0.35, 0.35, 0.35], newObject: true)
            R.use(id)
        }
        R.editMaterial("carrara", "recolour a shared material") { $0.color = "#f2e8dc" }
        // undo must reach the material library (it did not until 2026-12-05; the generic undo/redo check cannot see that)
        func carrara() -> String { R.state.doc.materials.first { $0.id == "carrara" }?.color ?? "" }
        R.act("undo the recolour") { R.state.undo() }
        if carrara() != "#ebe7e0" { R.fail("undo did not revert a material edit (colour is \(carrara()))") }
        R.act("redo the recolour") { R.state.redo() }
        if carrara() != "#f2e8dc" { R.fail("redo did not bring the material edit back (colour is \(carrara()))") }
        R.add("box", [0, 0.25, 2], [0.6, 0.25, 0.3], newObject: true) { $0.color = "#5080a0" }
        R.act("make its own material shared") { R.state.shareMaterial(of: R.state.selectedPart!.id) }
    }
    scene("every layer mask") {
        R.state.addToLibrary(R.starter("moss"), assignTo: nil)
        R.state.addToLibrary(R.starter("grime"), assignTo: nil)
        for (k, mask) in layerMasks.enumerated() {
            R.add("box", [Double(k) * 0.9 - 2.7, 0.35, 0], [0.35, 0.35, 0.35], newObject: true) { $0.round = 0.06; $0.rot = [0, 30, 0] }
            R.act("share it") { R.state.shareMaterial(of: R.state.selectedPart!.id) }
            let id = R.state.selectedPart!.material
            R.editMaterial(id, "add a \(mask) layer") { m in
                m.color = "#8a8478"
                var l = MaterialLayer(mask == "cavity" ? "grime" : "moss", mask, threshold: mask == "height" ? 0.4 : (mask.hasPrefix("facing") ? 0.5 : 0.3),
                                      softness: k % 2 == 0 ? 0 : 0.15, scale: mask == "noise" ? 0.2 : 0.04)
                l.invert = mask == "facing down"
                m.layers = [l]
            }
        }
    }
    scene("every pattern with bump") {
        for (k, pat) in materialPatterns.enumerated() {
            R.add("sphere", [Double(k % 5) * 1.0 - 2.0, 0.4, Double(k / 5) * 1.0 - 0.5], [0.4, 0.4, 0.4], newObject: true)
            R.act("share it") { R.state.shareMaterial(of: R.state.selectedPart!.id) }
            R.editMaterial(R.state.selectedPart!.material, "pattern \(pat)") { m in
                m.pattern = pat; m.color2 = "#303846"; m.patternScale = 0.15; m.bump = pat == "checker" ? 0 : 0.8; m.contrast = 1.2
            }
        }
    }
    scene("glass water and metal") {
        R.add("sphere", [-0.8, 0.5, 0], [0.5, 0.5, 0.5], newObject: true) { $0.mat.glass = 1; $0.mat.ior = 1.5; $0.mat.rough = 0.02; $0.color = "#e8f4ff" }
        R.add("box", [0.6, 0.15, 0.2], [0.7, 0.15, 0.7], newObject: true) { $0.mat.glass = 1; $0.mat.ior = 1.33; $0.mat.waves = 0.8; $0.mat.waveSize = 0.6; $0.color = "#9fd4e8" }
        R.add("torus", [0.6, 0.7, -0.4], [0.35, 0.08, 0.35], newObject: true) { $0.mat.metal = 1; $0.mat.rough = 0.1; $0.color = "#e1c16e"; $0.rot = [70, 0, 0] }
        R.add("sphere", [-0.2, 0.25, 0.9], [0.25, 0.25, 0.25], newObject: true) { $0.mat.glow = 4; $0.color = "#ffb060" }
        R.settings("sky world with clouds") { $0.env = "sky"; $0.clouds = 0.5; $0.lightEl = 30; $0.sunColor = "#ffd8a8" }
    }
    scene("garden of plants") {
        for (k, key) in ["palm", "bush", "fern", "reeds", "cypress"].enumerated() {
            R.state.camera.target = SIMD3(Double(k) * 1.6 - 3.2, 0, 0)
            R.state.select(nil)
            R.act("grow a \(key)") { R.state.addPlant(key, seed: 7 + k, resolution: 256) }
        }
    }
    scene("architecture") {
        var s = ArchSpec()
        for (k, order) in ["tuscan", "doric", "ionic", "corinthian"].enumerated() {
            s.kind = ArchKind.column.rawValue; s.setOrder(order); s.height = 2.5
            R.state.camera.target = SIMD3(Double(k) * 1.0 - 1.5, 0, 0)
            R.state.select(nil)
            R.act("a \(order) column") { R.state.addArchitecture(s, material: ["Marble", "Stone", "Bronze", "Brass"][k], resolution: 512) }
        }
        for (k, shape) in ["urn", "amphora", "krater"].enumerated() {
            s.kind = ArchKind.vase.rawValue; s.setShape(shape)
            R.state.camera.target = SIMD3(Double(k) * 1.0 - 1.0, 0, 1.4)
            R.state.select(nil)
            R.act("a \(shape)") { R.state.addArchitecture(s, material: "Terracotta", resolution: 512) }
        }
        s.kind = ArchKind.vase.rawValue; s.setShape("goblet")
        R.state.camera.target = SIMD3(2.2, 0, 1.4); R.state.select(nil)
        R.act("a glass goblet") { R.state.addArchitecture(s, material: "Glass", resolution: 1024) }
        if let g = R.state.selectedPart {                     // hollow: a ray down its middle stops at the bowl's floor (0.555 of its height)
            R.state.meshes.syncNow(R.state.doc.meshes)
            let y = R.renderer.pick(ro: SIMD3(g.pos[0], 2, g.pos[2]), rd: SIMD3(0, -1, 0)).point?.y ?? 9
            let fy = R.state.doc.settings.floorY
            if !(y > fy + 0.2 * 0.5 && y < fy + 0.2 * 0.62) { R.fail("the goblet is not hollow: a ray down its middle stopped at y \(y)") }
        }
        s.kind = ArchKind.balustrade.rawValue; s.length = 3.5
        R.state.camera.target = SIMD3(0, 0, -1.2)
        R.state.select(nil)
        R.act("a balustrade") { R.state.addArchitecture(s, material: "Stone", resolution: 512) }
    }
    scene("imported mesh carved") {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-scenario-mesh.obj")
        writeTestOBJ(url)
        R.state.select(nil)
        R.act("import a two-part mesh") { R.state.addMesh(url: url, parts: nil, resolution: 256, zUp: false) }
        if let mesh = R.state.doc.parts.last(where: { $0.type == "mesh" }) {
            R.state.select(mesh.id)
            R.act("scale it") { R.state.setMeshScale(1.5) }
            R.act("finer grid") { R.state.setMeshResolution(mesh.mesh, 512) }
            R.add("sphere", "subtract", [mesh.pos[0], mesh.pos[1] + 0.3, mesh.pos[2] + 0.3], [0.35, 0.35, 0.35]) { $0.blend = 0.04 }
            R.add("sphere", "paint", [mesh.pos[0] - 0.3, mesh.pos[1], mesh.pos[2]], [0.4, 0.4, 0.4]) { $0.color = "#30a050"; $0.blend = 0.05 }
        } else { R.fail("the mesh part did not appear") }
    }
    scene("every setting") {
        R.add("sphere", [0, 0.5, 0], [0.5, 0.5, 0.5], newObject: true) { $0.color = "#c04040" }
        for env in worlds { R.settings("world \(env)") { $0.env = env } }
        R.settings("sun low and orange") { $0.lightAz = -60; $0.lightEl = 12; $0.sunColor = "#ff9a50"; $0.sunSize = 5; $0.sunPower = 1.6 }
        R.settings("sky, exposure, background") { $0.skyPower = 0.5; $0.exposure = 1.4; $0.bg = 0.6 }
        R.settings("floor off") { $0.floor = false }
        R.settings("floor on, coloured, raised") { $0.floor = true; $0.floorColor = "#304050"; $0.floorY = -0.2; $0.grid = false }
        R.settings("shadows and AO off") { $0.shadows = false; $0.ao = false }
        R.settings("shadows and AO on") { $0.shadows = true; $0.ao = true }
        R.settings("bounces, aperture, samples") { $0.bounces = 3; $0.aperture = 0.03; $0.maxSamples = 64 }
        R.settings("clouds") { $0.env = "sky"; $0.clouds = 0.8; $0.cloudSize = 2; $0.cloudSeed = 3 }
        R.settings("half resolution") { $0.res = 0.5 }
    }
    scene("camera and views") {
        let id = R.add("box", [1, 0.4, -1], [0.4, 0.4, 0.4], newObject: true)
        R.add("sphere", [-1, 0.4, 1], [0.4, 0.4, 0.4], newObject: true)
        for v in ["Front view", "Back view", "Right view", "Top view", "Frame all"] { R.act(v) { R.state.spaceMouseAction(v) } }
        R.state.select(id)
        R.act("focus on the box") { R.state.focusSelected() }
        R.act("frame everything") { R.state.frameAll() }
        for g in ["Move handles", "Rotate handles", "Size handles", "Deselect"] { R.act(g, render: false) { R.state.spaceMouseAction(g) } }
    }
    scene("change the shape type") {
        R.add("sphere", [0, 0.5, 0], [0.4, 0.4, 0.4], newObject: true) { $0.color = "#7050c0"; $0.round = 0.05 }
        for t in primitiveTypes { R.act("turn it into a \(t)") { R.state.setType(t) } }
    }
    scene("undo storm") {
        for k in 0..<24 {
            R.add(primitiveTypes[k % 7], partOps[k % 3], [Double(k % 6) * 0.6 - 1.5, 0.3 + Double(k / 6) * 0.5, 0], [0.25, 0.25, 0.25], newObject: k % 4 == 0) {
                $0.blend = Double(k % 5) * 0.05; $0.style = blendStyles[k % 5]
            }
        }
        let full = try? R.state.encoded(R.state.doc)
        var n = 0
        while R.state.canUndo && n < 60 { R.state.undo(); n += 1 }
        R.verify("after \(n) undos")
        while R.state.canRedo { R.state.redo() }
        R.verify("after redoing them all")
        if (try? R.state.encoded(R.state.doc)) != full { R.fail("undoing \(n) steps and redoing them all did not give back the same scene") }
    }
    scene("pool") {
        R.act("open the pool") { R.state.loadBuiltIn(poolScene()) }
        R.act("open the demo") { R.state.loadBuiltIn(demoScene()) }
        R.act("pool again") { R.state.loadBuiltIn(poolScene()) }
    }
    scene("a room lit by a ceiling grid") {
        R.add("box", [0, 2.85, 0], [3.2, 0.1, 2.4], newObject: true) { $0.color = "#e8e4dc"; $0.name = "ceiling" }
        R.add("box", [0, 1.4, -2.4], [3.2, 1.5, 0.1], newObject: true) { $0.color = "#c9b9a0"; $0.name = "back wall" }
        R.add("box", [-3.2, 1.4, 0], [0.1, 1.5, 2.4], newObject: true) { $0.color = "#b8c4c9"; $0.name = "left wall" }
        R.add("sphere", [-0.9, 0.45, 0.2], [0.45, 0.45, 0.45], newObject: true) { $0.color = "#c03a2b"; $0.mat.rough = 0.3 }
        R.add("cylinder", [1.2, 1.0, -1.2], [0.22, 1.0, 0.22], newObject: true) { $0.color = "#eeeae2" }
        R.act("add a ceiling panel") { R.state.addLight("area") }
        if let id = R.state.selLight, let i = R.state.doc.lights.firstIndex(where: { $0.id == id }) {
            R.state.doc.lights[i].pos = [0, 2.74, 0]; R.state.doc.lights[i].size = [0.6, 0.6]
            R.state.commit(); R.verify("set the panel under the ceiling")
            R.act("repeat it 3 x 4, every 3 feet") { R.state.repeatLight(id, rows: 3, cols: 4, spacingX: 3 * 0.3048, spacingZ: 3 * 0.3048) }
            if R.state.doc.lights.filter({ $0.type == "area" }).count != 12 { R.fail("the grid did not make 12 panels") }
        } else { R.fail("adding a light selected nothing") }
        R.act("a warm bulb by the ball") { R.state.addLight("point") }
        if let i = R.state.doc.lights.firstIndex(where: { $0.id == R.state.selLight }) {
            R.state.doc.lights[i].pos = [-0.2, 1.1, 0.9]; R.state.commit(); R.verify("place the bulb")
        }
        R.act("a spot on the column") { R.state.addLight("spot") }
        if let i = R.state.doc.lights.firstIndex(where: { $0.id == R.state.selLight }) {
            R.state.doc.lights[i].pos = [1.2, 2.7, 0.6]; R.state.doc.lights[i].rot = [-25, 0, 0]; R.state.doc.lights[i].cone = 18
            R.state.commit(); R.verify("aim the spot")
            R.act("switch the spot off and on") { R.state.doc.lights[i].hidden = true; R.state.commit(); R.state.doc.lights[i].hidden = false; R.state.commit() }
            R.act("duplicate and delete a light") { R.state.duplicateLight(R.state.doc.lights[i].id); R.state.deleteLight(R.state.selLight ?? "") }
        }
        R.settings("night: no sun, a dim world") { $0.env = "dark"; $0.sunPower = 0; $0.skyPower = 0.05; $0.floorColor = "#8a8378"; $0.grid = false }
        R.state.camera.set(pos: [2.6, 1.5, 3.6], target: [-0.3, 1.0, -0.6]); R.keepCamera = true
    }
    scene("a metal fabric with a glass ball") {
        R.act("press Fabric") { R.state.select(nil); R.state.addPart("fabric") }
        let fab = R.state.selectedPart?.id ?? ""
        if R.state.selectedPart?.type != "fabric" { R.fail("the Fabric button made no fabric") }
        R.edit("make it 4 m square") { $0.pos = [0, 0.3, 0]; $0.size = [2, 0.008, 2] }
        func fabric(_ what: String, _ f: @escaping (inout FabricSpec) -> Void) { R.act(what) { R.state.editFabric(fab, f); R.state.commit() } }
        fabric("tiles every 8 cm") { $0.pitch = 0.08 }
        fabric("rounder corners") { $0.corner = 0.8 }
        for w in fabricWaves { fabric("surface: \(w)") { $0.wave = w } }
        fabric("back to the swell, taller") { $0.wave = "swell"; $0.amp = 0.12; $0.length = 1.4 }
        fabric("holes: a see-through mesh") { $0.hole = 0.5 }
        fabric("solid again") { $0.hole = 0 }
        fabric("made of woven strands") { $0.pattern = "weave" }
        fabric("strands rise and dip further") { $0.lift = 1.6 }
        fabric("round wire: square-edged off, fully round") { $0.bevel = 1; $0.gap = 0.5 }
        fabric("woven on ripples") { $0.wave = "ripples" }
        fabric("tiles again, on the swell") { $0.pattern = "tiles"; $0.wave = "swell"; $0.lift = 1.05; $0.gap = 0.12 }
        fabric("a dent") { $0.sag = 0.06; $0.sagRadius = 0.35 }
        let ball = R.add("sphere", [0.4, 1.2, -0.2], [0.3, 0.3, 0.3], newObject: true) { $0.color = "#3a7bd5"; $0.mat = Mat(rough: 0, glass: 1, ior: 1.5) }
        R.act("rest the ball on the fabric") { R.state.restOnFabric(ball, fabric: fab) }
        if let s = R.state.doc.parts.first(where: { $0.id == fab })?.fabric, let b = R.state.doc.parts.first(where: { $0.id == ball }) {
            if s.sagAt != [0.4, -0.2] { R.fail("the dent is not under the ball: \(s.sagAt)") }
            if !(b.pos[1] > 0.3 && b.pos[1] < 0.3 + 0.12 + 0.3 + 0.02) { R.fail("the ball did not come to rest on the sheet: y \(b.pos[1])") }
        }
        let ball2 = R.add("sphere", [-0.6, 1.2, 0.5], [0.2, 0.2, 0.2], newObject: true) { $0.color = "#e89a2c"; $0.mat = Mat(rough: 0, glass: 1, ior: 1.5) }
        R.act("rest a second ball: it gets a dent of its own") { R.state.restOnFabric(ball2, fabric: fab) }
        if let s = R.state.doc.parts.first(where: { $0.id == fab })?.fabric {
            if s.dents.count != 1 || s.dentParts != [ball2] || s.sagAt != [0.4, -0.2] { R.fail("the second ball did not get its own dent (dents \(s.dents), first dent at \(s.sagAt))") }
        }
        R.act("rest it again: its dent moves, no new one") { R.state.restOnFabric(ball2, fabric: fab) }
        if R.state.doc.parts.first(where: { $0.id == fab })?.fabric?.dents.count != 1 { R.fail("resting the same ball twice made a second dent") }
        R.act("guides on and off") { R.state.guides.thirds = true; R.state.guides.vanishing = true; R.state.guides = AppState.Guides() }
        R.act("a big soft panel") { R.state.addLight("area") }
        if let i = R.state.doc.lights.firstIndex(where: { $0.id == R.state.selLight }) {
            R.state.doc.lights[i].pos = [-1.2, 2.4, 0.8]; R.state.doc.lights[i].rot = [20, 0, -25]; R.state.doc.lights[i].size = [1.6, 1.0]
            R.state.doc.lights[i].power = 60; R.state.commit(); R.verify("aim the panel")
        }
        R.settings("dark world, no floor") { $0.env = "dark"; $0.sunPower = 0; $0.skyPower = 0.2; $0.floor = false }
        R.state.camera.set(pos: [1.9, 2.3, 2.4], target: [0.2, 0.3, -0.1]); R.keepCamera = true
    }
    scene("grouping: three objects moved, turned and sized as one") {
        let a = R.add("box", [-0.6, 0.3, 0], [0.3, 0.3, 0.3], newObject: true) { $0.round = 0.05 }
        let b = R.add("sphere", [0.2, 0.3, 0.2], [0.3, 0.3, 0.3], newObject: true)
        let c = R.add("cylinder", [0.9, 0.4, -0.2], [0.2, 0.4, 0.2], newObject: true)
        let d = R.add("cone", [0, 0.3, -1.2], [0.3, 0.3, 0.05], newObject: true)        // stays out of the group
        R.act("click the box") { R.state.click(a, extend: false) }
        R.act("shift-click the sphere") { R.state.click(b, extend: true) }
        R.act("shift-click the cylinder") { R.state.click(c, extend: true) }
        if Set(R.state.selection) != [a, b, c] { R.fail("shift-click did not add to the selection: \(R.state.selection.count) selected") }
        R.act("group them") { R.state.groupSelected() }
        R.act("click elsewhere, then the sphere: the whole group comes") { R.state.select(nil); R.state.click(b, extend: false) }
        if Set(R.state.selection) != [a, b, c] { R.fail("a click on one part of the group did not select the group") }
        func pos(_ id: String) -> SIMD3<Double> { let p = R.state.doc.parts.first { $0.id == id }!; return SIMD3(p.pos[0], p.pos[1], p.pos[2]) }
        func gaps() -> [Double] { [simd_distance(pos(a), pos(b)), simd_distance(pos(b), pos(c)), simd_distance(pos(a), pos(c))] }
        let g0 = gaps(), d0 = pos(d), a0 = pos(a)
        R.act("move the group up and along") { R.state.applyToParts(R.state.selectedParts, pivot: R.state.selectionPivot, move: SIMD3(0.3, 0.5, 0)); R.state.commit() }
        if simd_distance(pos(a), a0 + SIMD3(0.3, 0.5, 0)) > 1e-3 || zip(gaps(), g0).contains(where: { abs($0 - $1) > 1e-3 }) || pos(d) != d0 {
            R.fail("moving the group did not move all three by the same step (or moved the cone)")
        }
        R.act("turn the group 90 degrees") {
            R.state.applyToParts(R.state.selectedParts, pivot: R.state.selectionPivot, turn: simd_quatd(angle: .pi / 2, axis: SIMD3(0, 1, 0))); R.state.commit()
        }
        if zip(gaps(), g0).contains(where: { abs($0 - $1) > 2e-3 }) { R.fail("turning the group changed the distances between its parts") }
        if let box = R.state.doc.parts.first(where: { $0.id == a }), abs(abs(box.rot[1]) - 90) > 0.1 { R.fail("the box did not turn with the group: \(box.rot)") }
        R.act("size the group 1.5 times") { R.state.applyToParts(R.state.selectedParts, pivot: R.state.selectionPivot, scale: 1.5); R.state.commit() }
        if zip(gaps(), g0).contains(where: { abs($0 - 1.5 * $1) > 3e-3 }) { R.fail("sizing the group did not scale the distances 1.5 times") }
        if let sph = R.state.doc.parts.first(where: { $0.id == b }), abs(sph.size[0] - 0.45) > 1e-3 { R.fail("the sphere did not grow with the group: \(sph.size)") }
        R.act("shift-click the cone in, then out again") { R.state.click(d, extend: true); R.state.click(d, extend: true) }
        if Set(R.state.selection) != [a, b, c] { R.fail("shift-clicking the cone twice did not leave the group selected") }
        R.act("undo the sizing") { R.state.undo() }
        if zip(gaps(), g0).contains(where: { abs($0 - $1) > 2e-3 }) { R.fail("undo did not take the sizing back") }
        R.act("redo it") { R.state.redo() }
        R.act("duplicate the group") { R.state.click(a, extend: false); R.state.duplicate() }
        let copies = R.state.selectedParts, origParent = R.state.doc.parts.first { $0.id == a }!.parent
        if copies.count != 3 || R.state.doc.parts.count != 7 || copies.contains(where: { $0.parent == origParent }) || R.state.selGroups.count != 1
            || R.state.selectedGroup?.closed != true {
            R.fail("duplicating the group did not make a separate one-piece group of three copies")
        }
        R.act("ungroup the copies") { R.state.ungroupSelected() }
        R.act("select the copies again and delete them") {
            for (k, q) in copies.enumerated() { R.state.click(q.id, extend: k > 0) }
            R.state.deleteSelected()
        }
        if R.state.doc.parts.count != 4 { R.fail("deleting the selection left \(R.state.doc.parts.count) parts, not 4") }
        R.act("select all, then deselect") { R.state.selectAllParts(); R.state.select(nil) }
        // repetition: a column (a capsule and its base) repeated 4 across every 3 feet, then a ring of 6 round a centre
        let col = R.add("capsule", [3, 0.8, 2], [0.12, 0.6, 0.12], newObject: true)
        let base = R.add("box", [3, 0.08, 2], [0.2, 0.08, 0.2], newObject: true)
        R.act("select the column and its base, group them") { R.state.click(col, extend: false); R.state.click(base, extend: true); R.state.groupSelected() }
        let n0 = R.state.doc.parts.count
        R.act("repeat 4 across, every 3 feet") { R.state.repeatGrid(rows: 1, cols: 4, dx: 0.9144, dz: 0.9144) }
        if R.state.doc.parts.count != n0 + 6 { R.fail("4 across made \(R.state.doc.parts.count - n0) new parts, not 6") }
        let xs = R.state.doc.parts.filter { $0.type == "capsule" && abs($0.pos[2] - 2) < 1e-6 }.map { $0.pos[0] }.sorted()
        if xs.count != 4 || zip(xs, xs.dropFirst()).contains(where: { abs($1 - $0 - 0.9144) > 1e-3 }) { R.fail("the columns are not 3 feet apart: \(xs)") }
        let colGroups = R.state.doc.parts.filter { $0.type == "capsule" }.map(\.parent)
        if Set(colGroups).count < 4 || colGroups.contains(where: { gid in (R.state.doc.groups.first { $0.id == gid }?.blend ?? 1) != 0 }) {
            R.fail("the copies are not each in a group of their own joining with a clean edge (they would melt together)")
        }
        R.act("undo the row") { R.state.undo() }
        R.act("a ring of 6 round (3, 0, 0)") { R.state.click(col, extend: false); R.state.repeatRing(count: 6, centre: SIMD3(3, 0, 0)) }
        let ring = R.state.doc.parts.filter { $0.type == "capsule" }.map { simd_distance(SIMD2($0.pos[0], $0.pos[2]), SIMD2(3, 0)) }
        if ring.count != 6 || ring.contains(where: { abs($0 - 2) > 1e-3 }) { R.fail("the ring's columns are not all 2 m from the centre: \(ring)") }
    }
    scene("the CSG tree: nest, unnest, reorder, drop in") {
        // a box with two holes, each hole a group of its own; a handle; then the tree moves around under it
        let box = R.add("box", [0, 0.4, 0], [0.6, 0.4, 0.4], newObject: true) { $0.round = 0.03; $0.name = "body" }
        let h1 = R.add("cylinder", "subtract", [-0.25, 0.8, 0], [0.12, 0.3, 0.12]) { $0.name = "hole 1" }
        let h2 = R.add("cylinder", "subtract", [0.25, 0.8, 0], [0.12, 0.3, 0.12]) { $0.name = "hole 2" }
        let knob = R.add("sphere", [0.25, 0.9, 0], [0.1, 0.1, 0.1]) { $0.name = "knob"; $0.blend = 0 }
        func parentName(_ id: String) -> String { R.state.doc.groups.first { $0.id == R.state.doc.parts.first { $0.id == id }!.parent }?.name ?? "?" }
        func depthOf(_ id: String) -> Int { R.state.doc.depth(ofGroup: R.state.doc.parts.first { $0.id == id }!.parent) }
        R.act("group the second hole with the knob") { R.state.click(h2, extend: false); R.state.click(knob, extend: true); R.state.groupSelected() }
        let inner = R.state.selectedGroup?.id ?? ""
        if depthOf(knob) != 2 || parentName(h2) != parentName(knob) { R.fail("grouping did not nest the hole and the knob one level down") }
        // the knob comes after the hole in its group, so the hole doesn't cut the knob: the knob stands in the hole's place
        R.state.meshes.syncNow(R.state.doc.meshes)
        let top = R.renderer.pick(ro: SIMD3(0.25, 3, 0), rd: SIMD3(0, -1, 0)).point?.y ?? 0
        if abs(top - 1.0) > 0.01 { R.fail("the knob is not on top of the cut in its group: hit y \(top)") }
        R.act("the knob earlier than the hole: now the hole cuts it away") { R.state.clickPartItself(knob, extend: false); R.state.moveNode(-1) }
        let top2 = R.renderer.pick(ro: SIMD3(0.25, 3, 0), rd: SIMD3(0, -1, 0)).point?.y ?? 9
        if top2 > 0.95 { R.fail("moving the knob before the hole did not let the hole cut it: hit y \(top2)") }
        R.act("the knob later again") { R.state.moveNode(1) }
        R.act("the inner group as a whole: blend it a little into the body") {
            R.state.selectGroup(inner, extend: false)
            if let i = R.state.doc.groupIndex(inner) { R.state.doc.groups[i].blend = 0.04; R.state.commit() }
        }
        R.act("the first hole into the group above it (none: it is first) then the knob out a level") {
            R.state.clickPartItself(h1, extend: false); R.state.intoGroupAbove()
            R.state.clickPartItself(knob, extend: false); R.state.outOneLevel()
        }
        if depthOf(knob) != 1 { R.fail("out a level did not bring the knob up to the body's level (depth \(depthOf(knob)))") }
        R.act("and back into the group above it") { R.state.clickPartItself(knob, extend: false); R.state.intoGroupAbove() }
        if depthOf(knob) != 2 { R.fail("into the group above did not put the knob back (depth \(depthOf(knob)))") }
        // a turned shape (a vase from the designer) dropped into the inner group keeps its place there
        var spec = ArchSpec(); spec.kind = ArchKind.vase.rawValue; spec.setShape("urn"); spec.vaseHeight = 0.3; spec.belly = 0.12; spec.neck = 0.08; spec.foot = 0.07
        R.state.camera.target = SIMD3(1.5, 0, 0); R.state.select(nil)
        R.act("a small urn from the designer") { R.state.addArchitecture(spec, material: "Terracotta", resolution: 512) }
        let urn = R.state.selectedPart?.id ?? ""
        if urn.isEmpty { R.fail("the designer's urn did not arrive") }
        R.act("drag the urn onto the inner group in the list") { R.state.dropNode(urn, onto: inner) }
        if R.state.doc.parts.first(where: { $0.id == urn })?.parent != inner {
            print("     debug: urn parent \(R.state.doc.parts.first(where: { $0.id == urn })?.parent ?? "none"), inner \(inner), groups \(R.state.doc.groups.map(\.id))")
        }
        if R.state.doc.parts.first(where: { $0.id == urn })?.parent != inner { R.fail("the urn did not land in the inner group") }
        R.act("drag it out onto the body (it goes just before the body, in the body's group)") { R.state.dropNode(urn, onto: box) }
        if R.state.doc.parts.first(where: { $0.id == urn })?.parent != R.state.doc.parts.first(where: { $0.id == box })?.parent { R.fail("the urn did not land beside the body") }
        // sixteen levels: group and group again; the seventeenth is refused
        R.act("group the knob over and over, sixteen levels down") { for _ in 0..<20 { R.state.clickPartItself(knob, extend: false); R.state.groupSelected() } }
        if depthOf(knob) != maxTreeDepth { R.fail("nesting stopped at depth \(depthOf(knob)), not \(maxTreeDepth)") }
        R.act("ungroup all the way back") { for _ in 0..<20 { R.state.clickPartItself(knob, extend: false); R.state.selectGroup(R.state.doc.parts.first { $0.id == knob }!.parent, extend: false); R.state.ungroupSelected() } }
        if depthOf(knob) != 1 { R.fail("ungrouping did not bring the knob back to the top level's group (depth \(depthOf(knob)))") }
        R.act("undo, redo") { R.state.undo(); R.state.redo() }
    }
    scene("terrain: an island range, eroded and painted") {
        R.add("terrain", [0, 2, 0], [12, 2, 12], newObject: true) { $0.name = "range" }
        R.edit("more ridges, a new lie of the land") { $0.terrain?.ridges = 0.85; $0.terrain?.seed = 3 }
        R.edit("heavy rain") { $0.terrain?.erosion = 1 }
        R.edit("no weathering, then a lot") { $0.terrain?.scree = 0 }
        R.edit("scree back") { $0.terrain?.scree = 0.8 }
        for look in terrainLooks { R.edit("look: \(look)") { $0.terrain?.look = look } }
        R.edit("alpine, snow low") { $0.terrain?.look = "alpine"; $0.terrain?.snow = 0.45 }
        for e in terrainEdges { R.edit("edge: \(e)") { $0.terrain?.edge = e } }
        R.edit("taller and wider") { $0.size = [16, 3, 16]; $0.pos = [0, 3, 0] }
        R.settings("the sea round it") { $0.floor = true; $0.floorY = 1.0; $0.water = true; $0.env = "sky"; $0.lightEl = 25 }
        R.add("sphere", [3, 6, 2], [0.6, 0.6, 0.6], newObject: true) { $0.name = "a ball over it"; $0.color = "#c03a2a" }
        R.act("plant a forest on the range") { if let t = R.state.doc.parts.first(where: { $0.type == "terrain" }) { R.state.plantForest(on: t.id) } }
        for k in forestKinds { R.edit("trees: \(k)") { $0.forest?.kind = k } }
        R.edit("a lower tree line, only gentle ground") { $0.forest?.treeline = 0.4; $0.forest?.maxSlope = 20 }
        R.edit("trees that crowd the gullies") { $0.forest?.moisture = 1 }
    }
    scene("sketcher: draw, constrain, dimension, extrude") {
        R.act("a new sketch on the floor") { R.state.newSketch("extrude") }
        guard let ctl = R.state.sketcher else { R.fail("the sketcher didn't open"); return }
        R.act("a rectangle, crooked") { ctl.apply { s in _ = s.addRectangle(SIMD2(0, 0), SIMD2(0.11, 0.07)) } }
        R.act("the corner pinned") { ctl.selection = [ctl.sketch.points[0].id]; ctl.constrainSelection("fix") }
        R.act("dimension the bottom 120 mm") {
            let l = ctl.sketch.curves[0].id
            ctl.apply { s in _ = s.constrain("length", [l], value: 0.11) }
            if let k = ctl.sketch.constraints.last?.id { ctl.setDimension(k, "120") }
        }
        R.act("and the side 3 in") {
            let l = ctl.sketch.curves[1].id
            ctl.apply { s in _ = s.constrain("length", [l], value: 0.07) }
            if let k = ctl.sketch.constraints.last?.id { ctl.setDimension(k, "3 in") }
        }
        if ctl.report.dof != 0 { R.fail("the rectangle isn't fully defined: \(ctl.report.dof) left") }
        R.act("a conflicting constraint is refused") {
            let before = ctl.sketch
            ctl.selection = [ctl.sketch.curves[0].id]; ctl.constrainSelection("vertical")
            if ctl.sketch != before { R.fail("a conflict was let in") }
        }
        R.act("a hole and its diameter") {
            ctl.apply { s in let o = s.addPoint(0.03, 0.03); let c = s.addCircle(centre: o, r: 0.006); _ = s.constrain("diameter", [c], value: 0.012) }
        }
        R.act("round a corner") { if let p = ctl.sketch.points.first(where: { abs($0.x - 0.12) < 1e-6 && abs($0.y - 0.0762) < 1e-6 }) { ctl.apply { s in _ = s.fillet(at: p.id, radius: 0.01) } } else { R.fail("no top-right corner") } }
        R.act("extrude 10 mm, then a 5 degree taper") {
            if let i = R.state.doc.parts.firstIndex(where: { $0.id == ctl.partId }) {
                R.state.doc.parts[i].extrude?.d1 = 0.01; R.state.doc.parts[i].extrude?.taper = 5; R.state.doc.parts[i].fitToSketch(); R.state.commit()
            }
        }
        R.act("undo, redo") { ctl.undo(); ctl.redo() }
        R.act("finish") { ctl.finish() }
        if R.state.sketcher != nil { R.fail("still sketching") }
        if let p = R.state.doc.parts.first(where: { $0.id == ctl.partId }) {
            if abs(p.size[0] - 0.12) > 1e-4 || abs(p.size[1] - 0.0762) > 1e-4 { R.fail(String(format: "the part's size didn't follow the sketch: %.4f x %.4f", p.size[0], p.size[1])) }
        }
        R.state.camera.set(pos: [0.15, 0.18, 0.22], target: [0.06, 0, -0.03]); R.keepCamera = true
    }
    scene("NX-class: planes, faces, sweeps, lofts") {
        R.act("a sketch facing front, a disk 60 mm across, extruded 20 mm") {
            R.state.newSketch("extrude", plane: "front")
            if let c = R.state.sketcher { c.apply { s in s.addCircle(centre: s.addPoint(0, 0.05), r: 0.03) }; c.finish() }
        }
        R.act("a sketch from the side, a rectangle") {
            R.state.newSketch("extrude", plane: "side")
            if let c = R.state.sketcher { c.apply { s in _ = s.addRectangle(SIMD2(-0.02, 0), SIMD2(0.02, 0.04)) }; c.finish() }
        }
        R.act("a sweep: its path made a closed square frame") {
            R.state.newSketch("sweep")
            if let c = R.state.sketcher {
                c.which = "sketch2"
                c.apply { s in s = Sketch(); _ = s.addRectangle(SIMD2(-0.1, -0.08), SIMD2(0.1, 0.08)) }
                c.which = "sketch"
                c.apply { s in s = Sketch(); _ = s.addRectangle(SIMD2(-0.012, 0), SIMD2(0.012, 0.015)) }
                c.finish()
            }
        }
        R.act("a loft: square into a circle, 80 mm high") { R.state.newSketch("loft"); R.state.sketcher?.finish() }
        R.act("sketch on the disk's face: a hexagon cut 5 mm") {
            if let i = R.state.doc.parts.firstIndex(where: { $0.name.hasPrefix("Extrude") }) {
                let p = R.state.doc.parts[i]
                R.state.sketchOnFace(part: i, point: SIMD3(p.pos[0], p.pos[1] + 0.05, p.pos[2] + 0.05), normal: SIMD3(0, 0, 1))
                if let c = R.state.sketcher {
                    c.apply { s in _ = s.addPolygon(centre: .zero, corner: SIMD2(0.012, 0), sides: 6) }
                    if let k = R.state.doc.parts.firstIndex(where: { $0.id == c.partId }) {
                        R.state.doc.parts[k].op = "subtract"; R.state.doc.parts[k].extrude?.mode = "two"; R.state.doc.parts[k].extrude?.d1 = 0.001; R.state.doc.parts[k].extrude?.d2 = 0.005
                        R.state.doc.parts[k].fitToSketch(); R.state.commit()
                    }
                    c.finish()
                }
            } else { R.fail("no extrude to sketch on") }
        }
        R.act("the loft's top edited: a smaller circle") {
            if let p = R.state.doc.parts.first(where: { $0.type == "loft" }) {
                R.state.openSketch(p.id)
                if let c = R.state.sketcher { c.which = "sketch2"; c.apply { s in s = Sketch(); s.addCircle(centre: s.addPoint(0, 0), r: 0.02) }; c.finish() }
            }
        }
        if R.state.doc.parts.filter({ $0.type == "sweep" || $0.type == "loft" }).count != 2 { R.fail("expected a sweep and a loft") }
        R.state.camera.set(pos: [0.45, 0.35, 0.55], target: [0, 0.03, 0]); R.keepCamera = true
    }
    scene("profiles: extrude and revolve") {
        let arch = R.add("extrude", [-1.2, 0.6, 0], [0.5, 0.6, 0.12], newObject: true) { $0.name = "arch"; $0.color = "#e2d6bc" }
        R.edit("rounder edges") { $0.round = 0.04 }
        for (name, pr) in extrudePresets { R.edit("extrude a \(name.lowercased())") { $0.profile = pr } }
        R.edit("back to the arch") { $0.profile = extrudePresets[1].1 }
        R.edit("move a point") { if var pr = $0.profile { pr.points[4] = [0.6, -0.8]; $0.profile = pr } }
        R.edit("bend the top of the square into an arc") { $0.profile = extrudePresets[0].1; $0.profile?.points[2] = [1, 1, 0.6] }
        R.edit("smooth it") { $0.profile?.smooth = true }
        R.edit("straight again") { $0.profile?.smooth = false }
        R.add("revolve", [0.6, 0.5, 0], [0.35, 0.5, 0.35], newObject: true) { $0.name = "vase"; $0.color = "#3a6fd0"; $0.mat = Mat(rough: 0.2, coat: 0.6) }
        for (name, pr) in revolvePresets { R.edit("revolve a \(name.lowercased())") { $0.profile = pr } }
        R.edit("back to the vase, smooth") { $0.profile = revolvePresets[0].1; $0.profile?.smooth = true }
        R.add("cylinder", "subtract", [0.6, 0.95, 0], [0.22, 0.3, 0.22]) { $0.name = "hollow" }
        R.act("size the vase with the handles' sums (taller)") {
            if let i = R.state.doc.parts.firstIndex(where: { $0.name == "vase" }) { R.state.doc.parts[i].size = scaledSize("revolve", R.state.doc.parts[i].size, SIMD3(1, 1.3, 1), uniform: false); R.state.commit() }
        }
        R.act("group the arch and the vase, then turn them") {
            R.state.clickPartItself(arch, extend: false)
            if let v = R.state.doc.parts.first(where: { $0.name == "vase" }) { R.state.clickPartItself(v.id, extend: true) }
            R.state.groupSelected()
            R.state.applyToParts(R.state.selectedParts, pivot: R.state.selectionPivot, turn: simd_quatd(angle: .pi / 8, axis: SIMD3(0, 1, 0))); R.state.commit()
        }
        R.settings("studio, soft") { $0.env = "studio" }
    }
    scene("a room with designed light fixtures") {
        R.add("box", [0, 2.85, 0], [3.2, 0.1, 2.4], newObject: true) { $0.color = "#e8e4dc"; $0.name = "ceiling" }      // its underside at 2.75
        R.add("box", [0, 1.4, -2.4], [3.2, 1.5, 0.1], newObject: true) { $0.color = "#c9b9a0"; $0.name = "back wall" }   // its face at z -2.3
        R.add("sphere", [-0.9, 0.45, 0.2], [0.45, 0.45, 0.45], newObject: true) { $0.color = "#3a6fd0"; $0.mat.rough = 0.3 }
        func at(_ x: Double, _ y: Double, _ z: Double) { R.state.camera.target = SIMD3(x, y, z) }
        let l0 = R.state.doc.lights.count
        at(0, 1.2, 0)
        R.act("a 2 x 3 grid of ceiling panels, every 3 feet") { R.state.addFixture(FixtureSpec(), mountY: 2.75, rows: 2, cols: 3, spacing: 0.9144) }
        if R.state.doc.lights.filter({ $0.type == "area" && !$0.part.isEmpty }).count != 6 { R.fail("the panel grid did not bring 6 attached panel lights") }
        if R.state.selection.count < 2 { R.fail("adding a fixture did not select it as a group") }
        var can = FixtureSpec(); can.kind = "can"; can.power = 12; can.kelvin = 3000
        at(1.8, 1.2, 0.6); R.act("a recessed can") { R.state.addFixture(can, mountY: 2.75) }
        var pend = FixtureSpec(); pend.kind = "pendant"; pend.power = 15; pend.kelvin = 2700; pend.finish = "Black"; pend.radius = 0.18; pend.drop = 0.7
        at(-1.8, 1.2, 0.6); R.act("a pendant") { R.state.addFixture(pend, mountY: 2.75) }
        let pendant = R.state.selectedParts, bulb = R.state.doc.lights.last!
        let w0 = lightWorld(bulb, parts: R.state.doc.parts).pos
        R.act("move the pendant: its bulb comes along") { R.state.applyToParts(pendant, pivot: R.state.selectionPivot, move: SIMD3(0.5, 0, 0)); R.state.commit() }
        if simd_distance(lightWorld(bulb, parts: R.state.doc.parts).pos, w0 + SIMD3(0.5, 0, 0)) > 1e-3 { R.fail("the pendant's bulb did not move with it") }
        var chand = FixtureSpec(); chand.kind = "chandelier"; chand.power = 30; chand.kelvin = 1900; chand.finish = "Brass"; chand.arms = 6; chand.tiers = 2
        at(0, 1.2, 0.9); R.act("a two-tier chandelier") { R.state.addFixture(chand, mountY: 2.75) }
        let flames = R.state.doc.lights.count
        R.act("duplicate the chandelier: its flames come too") { R.state.duplicate() }
        if R.state.doc.lights.count != flames + 12 { R.fail("duplicating the chandelier made \(R.state.doc.lights.count - flames) flames, not 12") }
        R.act("delete the copy: its flames go with it") { R.state.deleteSelected() }
        if R.state.doc.lights.count != flames { R.fail("deleting the copy left \(R.state.doc.lights.count - flames) of its flames behind") }
        var sconce = FixtureSpec(); sconce.kind = "sconce"; sconce.power = 8; sconce.kelvin = 2700; sconce.finish = "Brass"
        at(1.2, 1.7, -2.3); R.act("a sconce on the back wall") { R.state.addFixture(sconce, mountY: 2.75) }
        if R.state.doc.lights.count != l0 + 6 + 1 + 1 + 12 + 1 { R.fail("the room has \(R.state.doc.lights.count - l0) fixture lights, not 21") }
        R.settings("night: no sun, a dim world") { $0.env = "dark"; $0.sunPower = 0; $0.skyPower = 0.05; $0.floorColor = "#8a8378"; $0.grid = false }
        R.state.camera.set(pos: [2.6, 1.5, 3.6], target: [-0.2, 1.4, -0.6]); R.keepCamera = true
    }
    scene("an ocean at golden hour, in haze") {
        R.add("box", [-1.4, 0.25, -2.5], [1.6, 0.25, 1.1], newObject: true) { $0.color = "#e2d6bc"; $0.mat.rough = 0.8; $0.name = "platform" }
        R.add("cylinder", [-2.4, 1.55, -2.6], [0.18, 1.05, 0.18], newObject: true) { $0.color = "#ece6dc"; $0.name = "column" }
        R.act("repeat the column: 2 across, 6 feet apart") { R.state.repeatGrid(rows: 1, cols: 2, dx: 1.8288, dz: 1) }
        R.settings("open sky, sun low in the west") { $0.env = "sky"; $0.lightAz = 250; $0.lightEl = 9; $0.sunColor = "#ffc88a"; $0.clouds = 0.35 }
        R.settings("the floor becomes open water") { $0.floor = true; $0.floorY = 0; $0.water = true }
        R.settings("a stronger wind over a long fetch") { $0.waterWind = 14; $0.waterFetch = 400; $0.waterWaves = 1.2 }
        R.settings("the wind swings round, a new wave pattern") { $0.waterWindDir = 200; $0.waterSeed = 3 }
        R.settings("glassy chop, no foam") { $0.waterChop = 0; $0.waterFoam = 0 }
        R.settings("calm water") { $0.waterWaves = 0 }
        R.settings("a little wind again, deep teal") { $0.waterWaves = 0.9; $0.waterWind = 6; $0.waterChop = 1; $0.waterFoam = 1; $0.waterColor = "#0b3a40" }
        R.settings("haze along the horizon") { $0.haze = 0.012; $0.hazeHeight = 40; $0.hazeColor = "#d8b89a" }
        R.settings("thick haze, then clear again") { $0.haze = 0.2; $0.hazeHeight = 5 }
        R.settings("back to a light haze") { $0.haze = 0.012; $0.hazeHeight = 40 }
        R.act("the platform in floor tiles") {
            var t = MaterialDef("Terrace tiles", "#d8cbb0", Mat(rough: 0.7), pattern: "tiles", color2: "#5a5248", scale: 0.3)
            t.id = "terrace"; R.state.addToLibrary(t, assignTo: R.state.doc.parts[0].id)
        }
        R.act("a mosaic on a column") {
            var m = MaterialDef("Sea mosaic", "#2a6f8f", Mat(rough: 0.35), pattern: "mosaic", color2: "#c9e4ea", scale: 0.04)
            m.id = "seamosaic"; R.state.addToLibrary(m, assignTo: R.state.doc.parts[1].id)
        }
        R.state.camera.set(pos: [0, 1.6, 5.5], target: [-0.6, 1.4, -6]); R.keepCamera = true
    }
    scene("a big random scene") {
        var g = SystemRandomNumberGenerator()
        let lib = starterMaterials()
        for k in 0..<150 {
            let t = primitiveTypes[Int.random(in: 0..<7, using: &g)]
            R.add(t, ["add", "add", "add", "subtract", "paint"][Int.random(in: 0..<5, using: &g)],
                  [Double.random(in: -3...3, using: &g), Double.random(in: 0.2...2, using: &g), Double.random(in: -3...3, using: &g)],
                  [0.1 + Double.random(in: 0...0.3, using: &g), 0.1 + Double.random(in: 0...0.3, using: &g), 0.1 + Double.random(in: 0...0.3, using: &g)],
                  newObject: k % 5 == 0) { p in
                p.blend = Double.random(in: 0...0.2, using: &g); p.style = blendStyles[Int.random(in: 0..<5, using: &g)]
                p.rot = [Double.random(in: 0...90, using: &g), Double.random(in: 0...90, using: &g), 0]
                p.hardEdge = Bool.random(using: &g)
            }
            if k % 10 == 0 { R.use(lib[Int.random(in: 0..<lib.count, using: &g)].id) }
        }
    }

    // the contact sheet: four across
    let cols = 4, tw = 480, th = 320, rows = (sheet.count + cols - 1) / cols
    if let ctx = CGContext(data: nil, width: cols * tw, height: rows * (th + 28), bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        ctx.setFillColor(CGColor(gray: 0.12, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: cols * tw, height: rows * (th + 28)))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        for (k, (name, img)) in sheet.enumerated() {
            let x = (k % cols) * tw, y = (rows - 1 - k / cols) * (th + 28)
            ctx.draw(img, in: CGRect(x: x, y: y + 28, width: tw, height: th))
            NSString(string: "\(k + 1). \(name)").draw(at: NSPoint(x: x + 8, y: y + 6),
                withAttributes: [.font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white])
        }
        NSGraphicsContext.current = nil
        if let img = ctx.makeImage() { R.writePNG(img, outDir.appendingPathComponent("contact-sheet.png").path) }
    }
    print(String(format: "%d scenarios, %d steps, %d problems, %.0f s", sheet.count, R.steps, R.failures.count, Date().timeIntervalSince(t0)))
    for f in R.failures.prefix(60) { print("  - " + f) }
    return R.failures.isEmpty
}
