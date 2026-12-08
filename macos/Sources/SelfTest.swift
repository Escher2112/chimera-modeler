// Chimera Modeler (macOS): checks run without a window.
//   "Chimera Modeler" --selftest out.txt          the same ray checks as the web version's ?selftest, through the Metal shader
//   "Chimera Modeler" --capture out.png [--scene demo|pool|path.json] [--size 1200x800] [--path samples] [--gentle]
//   "Chimera Modeler" --bake mesh.stl --res 2048     bake a mesh into the cache (Application Support/mesh-cache), timed
import AppKit
import MetalKit
import simd
import SwiftUI

enum Headless {
    static func makeRenderer(_ state: AppState) -> Renderer? {
        let v = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: MTLCreateSystemDefaultDevice())
        return Renderer(view: v, state: state)
    }

    static var active = false                         // a headless run: terrains are made on the spot
    static func run(_ args: [String]) -> Bool {
        active = args.contains { ["--selftest", "--capture", "--scenarios", "--settle", "--wallpaper", "--bake", "--plant"].contains($0) }
        // A windowless app is a candidate for App Nap, which stretches short sleeps a lot: the gentle renders (which pause
        // between GPU jobs) and the bakes crawled because of it. Say this is work the user asked for.
        let headless = ["--selftest", "--capture", "--bake", "--plant", "--arch", "--scenarios", "--settle", "--section", "--fillet-study"].contains { args.contains($0) }
        let activity = headless ? ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Chimera Modeler headless run") : nil
        defer { if let a = activity { ProcessInfo.processInfo.endActivity(a) } }
        if let i = args.firstIndex(of: "--selftest") {
            let out = i + 1 < args.count ? args[i + 1] : "/dev/stdout"
            let state = AppState(fresh: true)
            guard let r = makeRenderer(state) else { write("no Metal", to: out); return true }
            let (ok, lines) = selftest(state: state, renderer: r)
            write((ok ? "PASS" : "FAIL") + "\n" + lines.joined(separator: "\n") + "\n", to: out)
            return true
        }
        // --plant palm --seed 3 [--out folder]: grow a plant and write its OBJ files (for scripted scenes)
        if let i = args.firstIndex(of: "--plant"), i + 1 < args.count {
            guard let p = plantPresets.first(where: { $0.key == args[i + 1] }) else { print("presets: " + plantPresets.map(\.key).joined(separator: ", ")); return true }
            var seed = 1
            if let j = args.firstIndex(of: "--seed"), j + 1 < args.count { seed = Int(args[j + 1]) ?? 1 }
            var folder = AppState.plantsFolder
            if let j = args.firstIndex(of: "--out"), j + 1 < args.count { folder = URL(fileURLWithPath: args[j + 1]) }
            let t0 = Date()
            do {
                let (b, f, n) = try PlantGrower.write(p, seed: seed, to: folder)
                print(String(format: "grew %@ (seed %d): %d triangles, %.2f s", p.label, seed, n, Date().timeIntervalSince(t0)))
                print(b.path); if let f { print(f.path) }
            } catch { print("couldn't: \(error.localizedDescription)") }
            return true
        }
        // --arch column|vase|balustrade [--order tuscan|doric|ionic|corinthian] [--shape urn|amphora|krater] --out file.obj
        if let i = args.firstIndex(of: "--arch"), i + 1 < args.count {
            var s = ArchSpec()
            s.kind = args[i + 1]
            if let j = args.firstIndex(of: "--order"), j + 1 < args.count { s.setOrder(args[j + 1]) }
            if let j = args.firstIndex(of: "--shape"), j + 1 < args.count { s.setShape(args[j + 1]) }
            let out = args.firstIndex(of: "--out").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "arch.obj"
            let parts = ArchBuilder.build(s)
            try? PlantGrower.obj(parts).write(toFile: out, atomically: true, encoding: .utf8)
            print("\(s.kind) \(s.kind == "vase" ? s.shape : s.order): \(parts.count) pieces, \(parts.reduce(0) { $0 + $1.1.count } / 3) triangles -> \(out)")
            return true
        }
        if let i = args.firstIndex(of: "--bake"), i + 1 < args.count {
            let file = URL(fileURLWithPath: args[i + 1]).standardizedFileURL.path
            var res = 1024
            if let j = args.firstIndex(of: "--res"), j + 1 < args.count { res = Int(args[j + 1]) ?? 1024 }
            let lib = MeshLibrary()
            lib.syncNow([MeshRef(id: "bake", name: URL(fileURLWithPath: file).lastPathComponent, file: file, resolution: res)]) { print($0) }
            if let v = lib.volumes["bake"] {
                print(String(format: "grid %d x %d x %d cells, cell %.4g (file units), cache %@", v.grid.cells.x, v.grid.cells.y, v.grid.cells.z,
                             v.grid.cell, MeshVolume.cacheFolder().appendingPathComponent(v.key + ".sdf").path))
            }
            return true
        }
        // --guide: the rendering guide (Composition.swift); --frame scene.json --size WxH [--wallpaper]: the framing check
        if args.contains("--guide") { print(renderingGuide); return true }
        if let i = args.firstIndex(of: "--frame"), i + 1 < args.count {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])), let doc = try? JSONDecoder().decode(SceneDoc.self, from: d) else {
                print("couldn't read \(args[i + 1])"); return true
            }
            var w = 1600, h = 1000
            if let j = args.firstIndex(of: "--size"), j + 1 < args.count {
                let p = args[j + 1].split(separator: "x").compactMap { Int($0) }
                if p.count == 2 { w = p[0]; h = p[1] }
            }
            print(frameReport(doc, width: w, height: h, wallpaper: args.contains("--wallpaper")).joined(separator: "\n"))
            return true
        }
        // --settle scene.json --part NAME [--at X,Y] [--part NAME [--at X,Y] ...] --on FABRIC [--size WxH] [--out file.json]:
        // rest parts on a fabric (Rest a part on it, in the inspector), each in its own dent, and write the scene back. With
        // --at, the part is first moved to where it shows at that spot of the picture (0.333,0.667 = the lower-left thirds point).
        if let i = args.firstIndex(of: "--settle"), i + 1 < args.count {
            func arg(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            let path = args[i + 1]
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)), let doc = try? JSONDecoder().decode(SceneDoc.self, from: d) else {
                print("couldn't read \(path)"); return true
            }
            let state = AppState(fresh: true)
            state.load(doc, url: nil)
            // --part may be given several times: each part gets its own dent; two rounds, so each also feels the others' dents
            let names = args.indices.filter { args[$0] == "--part" && $0 + 1 < args.count }.map { args[$0 + 1] }
            let ps = names.compactMap { n in state.doc.parts.first { $0.name == n } }
            guard !ps.isEmpty, ps.count == names.count, let fn = arg("--on"), let f = state.doc.parts.first(where: { $0.name == fn && $0.type == "fabric" }) else {
                print("--part NAME [--part NAME ...] --on FABRIC-NAME (part names)"); return true
            }
            // --at x,y after a --part (shares of the picture, 0,0 = top left; with --size WxH for its shape): place that part where
            // it will be seen there, resting on the fabric. A few rounds: the ray through that spot of the picture meets the
            // height the part rests at, which moves a little as it settles.
            var cam = OrbitCamera()
            if let c = doc.camera { cam.apply(c) }
            var aspect = 1.6
            if let sz = arg("--size") { let q = sz.split(separator: "x").compactMap { Double($0) }; if q.count == 2 { aspect = q[0] / q[1] } }
            for k in args.indices where args[k] == "--part" && k + 3 < args.count && args[k + 2] == "--at" {
                let xy = args[k + 3].split(separator: ",").compactMap { Double($0) }
                guard xy.count == 2, let p = state.doc.parts.first(where: { $0.name == args[k + 1] }) else { continue }
                let b = cam.basis, t = tan(cam.fov * .pi / 360)
                let d = simd_normalize(-b.back + b.right * ((xy[0] * 2 - 1) * t * aspect) + b.up * ((1 - xy[1] * 2) * t))
                for _ in 0..<6 {
                    guard let i = state.doc.parts.firstIndex(where: { $0.id == p.id }), d.y < -1e-6 else { break }
                    let py = state.doc.parts[i].pos[1], hit = cam.position + d * ((py - cam.position.y) / d.y)
                    state.doc.parts[i].pos = [r4(hit.x), py, r4(hit.z)]
                    state.restOnFabric(p.id, fabric: f.id)
                }
            }
            for _ in 0..<2 { for p in ps { state.restOnFabric(p.id, fabric: f.id) } }
            var out = state.doc
            out.camera = doc.camera
            try? state.encoded(out).write(to: URL(fileURLWithPath: arg("--out") ?? path))
            for p in ps { print(String(format: "%@ rests at y %.4f on %@", p.name, state.doc.parts.first { $0.id == p.id }!.pos[1], fn)) }
            return true
        }
        if let i = args.firstIndex(of: "--scenarios") {   // twenty scenes modelled step by step, checked after every step
            let out = i + 1 < args.count ? args[i + 1] : "scenarios"
            let ok = runScenarios(outDir: URL(fileURLWithPath: out))
            print(ok ? "PASS" : "FAIL")
            return true
        }
        if let i = args.firstIndex(of: "--desktops-snapshot"), i + 1 < args.count {   // out.png: the Desktop Backgrounds window, drawn off screen
            let out = args[i + 1]
            let state = AppState(fresh: true)
            let size = NSSize(width: 1040, height: 880)
            let host = NSHostingView(rootView: DesktopsView(state: state).frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor)))
            host.frame = NSRect(origin: .zero, size: size)
            // a real window (controls only draw in one), parked beyond the right edge of every display: nothing shows, and
            // as an accessory app with no Dock icon it never becomes active, so it never takes the keyboard. The run loop
            // turns a while so the monitors' pictures and the library's thumbnails (loaded on background queues) arrive.
            NSApplication.shared.setActivationPolicy(.accessory)
            let far = NSScreen.screens.reduce(CGFloat(0)) { max($0, $1.frame.maxX) } + 4000
            let win = NSWindow(contentRect: NSRect(x: far, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
            win.contentView = host
            win.setFrameOrigin(NSPoint(x: far, y: 0))
            win.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(4))
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                print("wrote \(out)")
            }
            win.orderOut(nil)
            return true
        }
        if let i = args.firstIndex(of: "--fusion-test") {   // JSONDIR OBJDIR N out.txt: rebuild designs, score against Autodesk's meshes
            guard i + 4 < args.count else { print("usage: --fusion-test JSONDIR OBJDIR N out.txt"); return true }
            let jdir = URL(fileURLWithPath: args[i + 1]), odir = URL(fileURLWithPath: args[i + 2]), n = Int(args[i + 3]) ?? 50
            let files = ((try? FileManager.default.contentsOfDirectory(atPath: jdir.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted().prefix(n)
            var lines: [String] = [], ious: [Double] = []
            var rng = SplitMix(2112)
            for f in files {
                let id = (f as NSString).deletingPathExtension
                let obj = odir.appendingPathComponent(id + ".obj").path
                guard let data = try? Data(contentsOf: jdir.appendingPathComponent(f)), let objText = try? String(contentsOfFile: obj, encoding: .utf8) else { lines.append("\(id)\tmissing files"); continue }
                let des = FusionImport.design(data)
                if des.parts.isEmpty { lines.append("\(id)\tno parts\t\(des.notes.joined(separator: "; "))"); ious.append(0); continue }
                // Autodesk's own finished solid: its mesh's box (cm in the file, metres here)
                var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
                for l in objText.split(whereSeparator: { $0.isNewline }) where l.hasPrefix("v ") {   // CRLF: "\\r\\n" is one Character
                    let v = l.split(separator: " ").dropFirst().compactMap { Double($0) }
                    if v.count >= 3 { let p = SIMD3(v[0], v[1], v[2]) * 0.01; lo = simd_min(lo, p); hi = simd_max(hi, p) }
                }
                guard lo.x.isFinite else { lines.append("\(id)\tempty mesh"); continue }
                let c = (lo + hi) / 2
                var ours = SceneDoc(); ours.parts = des.parts; ours.settings.floor = false; ours.normalizeTree()
                // the points: the design's box, a tenth wider
                let span = (hi - lo) * 1.1, base = c - span / 2
                let pts = (0..<30_000).map { _ in SIMD3<Float>(base + span * SIMD3(rng.uniform(), rng.uniform(), rng.uniform())) }
                func measure(_ d: SceneDoc) -> [Float] {
                    let st = AppState(fresh: true)
                    st.load(d, url: nil)
                    guard let r = makeRenderer(st) else { return [] }
                    return r.sdfProbe(pts)
                }
                // Autodesk's solid, exactly (rays against its triangles); ours, from the GPU
                let refIn = ReferenceSolid.inside(pts.map { SIMD3<Double>($0) }, ReferenceSolid.triangles(obj: objText, scale: 0.01))
                let b = measure(ours)
                guard b.count == pts.count else { lines.append("\(id)\tno GPU"); continue }
                var inter = 0, uni = 0
                for k in pts.indices { let ia = refIn[k], ib = b[k] < 0; if ia && ib { inter += 1 }; if ia || ib { uni += 1 } }
                let iou = uni > 0 ? Double(inter) / Double(uni) : 0
                ious.append(iou)
                let ops = des.parts.map(\.op)
                lines.append(String(format: "%@\t%.4f\t%d extrudes (%d cut)\t%@", id, iou, des.parts.count, ops.filter { $0 == "subtract" }.count, des.notes.joined(separator: "; ")))
                print(lines.last!); fflush(stdout)
            }
            let sorted = ious.sorted(), m = ious.reduce(0, +) / Double(max(ious.count, 1))
            func share(_ t: Double) -> Double { Double(ious.filter { $0 >= t }.count) / Double(max(ious.count, 1)) * 100 }
            let summary = String(format: "%d designs: mean IoU %.4f, median %.4f; at least 0.99: %.1f%%, 0.95: %.1f%%, 0.90: %.1f%%", ious.count, m, sorted.isEmpty ? 0 : sorted[sorted.count / 2], share(0.99), share(0.95), share(0.90))
            print(summary)
            try? ([summary] + lines).joined(separator: "\n").write(toFile: args[i + 4], atomically: true, encoding: .utf8)
            return true
        }
        if let i = args.firstIndex(of: "--blob-david") {     // in.json out.json [blobs]: the scan's mesh part rebuilt from blobs
            guard i + 2 < args.count, let data = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])),
                  let src = try? JSONDecoder().decode(SceneDoc.self, from: data), let scan = src.parts.first(where: { $0.type == "mesh" }) else { print("usage: --blob-david in.json out.json [blobs]"); return true }
            let count = i + 3 < args.count ? Int(args[i + 3]) ?? 400 : 400
            // a scene of the scan alone: the GPU measures it
            let state = AppState(fresh: true)
            var only = src; only.parts = [scan]; only.settings.floor = false; only.groups = []
            only.normalizeTree()
            state.load(only, url: nil)
            state.meshes.syncNow(state.doc.meshes) { print($0) }
            guard let r = makeRenderer(state) else { print("no GPU"); return true }
            // the region: the scan's box, turned into the world, a little wider
            let R = rotationXYZ(scan.rot)
            var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
            for sx in [-1.0, 1.0] { for sy in [-1.0, 1.0] { for sz in [-1.0, 1.0] {
                let v = SIMD3(sx * scan.size[0], sy * scan.size[1], sz * scan.size[2])
                let w = SIMD3(R[0][0] * v.x + R[0][1] * v.y + R[0][2] * v.z, R[1][0] * v.x + R[1][1] * v.y + R[1][2] * v.z, R[2][0] * v.x + R[2][1] * v.y + R[2][2] * v.z) + SIMD3(scan.pos[0], scan.pos[1], scan.pos[2])
                lo = simd_min(lo, w); hi = simd_max(hi, w)
            } } }
            lo -= 0.03; hi += 0.03
            let t0 = Date()
            let k = i + 4 < args.count ? Double(args[i + 4]) ?? 0.003 : 0.003
            let detail = i + 5 < args.count ? Int(args[i + 5]) ?? 1 : 1
            // --fit-engine cpu | gpu | one: the reference, batches (the default), or the GPU one blob at a time in the CPU's order
            var engine = BlobFit.engine
            if let j = args.firstIndex(of: "--fit-engine"), j + 1 < args.count { engine = ["cpu": .cpu, "one": .gpuOneByOne][args[j + 1]] ?? .gpu }
            // --fit-seed N: a different set of random draws (samples, seeds, order); the spread across seeds is the fit's own noise
            var seed: UInt64 = 0xDA71D
            if let j = args.firstIndex(of: "--fit-seed"), j + 1 < args.count, let v = UInt64(args[j + 1]) { seed = v }
            print("fit seed: \(seed)")
            let rep = BlobFit.fit(probe: { r.sdfProbe($0) }, box: (lo, hi), count: count, k: k, detail: detail, engine: engine, seed: seed) { print($0); fflush(stdout) }
            // the scene: the original's settings, camera and everything but the scan; David as an object of anatomy groups
            var d = src
            d.name = "Blob David"
            d.parts = src.parts.filter { $0.type != "mesh" }
            d.meshes = []
            let top = CSGGroup(name: "Blob David")
            var groups = [top]
            var byName: [String: String] = [:]
            for name in Array(Set(rep.labels)).sorted() {
                var g = CSGGroup(name: name); g.parent = top.id; g.style = "goop"; g.blend = k
                groups.append(g); byName[name] = g.id
            }
            for (j, b) in rep.blobs.enumerated() {
                var p = Part(type: "ellipsoid")
                p.name = "\(rep.labels[j]) \(j + 1)"
                // to a hundredth of a millimetre, and no smaller than the fit allowed (it once clamped to 2 mm here whatever
                // the fit had: a silent difference between what was fitted and what renders)
                func r5(_ v: Double) -> Double { (v * 100_000).rounded() / 100_000 }
                p.pos = [r5(b.c.x), r5(b.c.y), r5(b.c.z)]
                p.size = [max(r5(b.r.x), rep.minR), max(r5(b.r.y), rep.minR), max(r5(b.r.z), rep.minR)]
                p.rot = [b.rot.x, b.rot.y, b.rot.z]
                p.style = "goop"; p.blend = k; p.round = 0
                p.color = scan.color; p.mat = scan.mat
                p.parent = byName[rep.labels[j]] ?? top.id; p.group = "Blob David"
                d.parts.append(p)
            }
            d.groups += groups
            d.normalizeTree()
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? enc.encode(d).write(to: URL(fileURLWithPath: args[i + 2]))
            // THE STAGE CHECK: the scene as written, read back and drawn by the renderer (David alone), must be the model the
            // fit made: its distance at the fit's 20,000 surface points against the fit's own
            var roundTrip = "round trip: not checked"
            if let back = try? JSONDecoder().decode(SceneDoc.self, from: Data(contentsOf: URL(fileURLWithPath: args[i + 2]))) {
                var only2 = back
                only2.parts = back.parts.filter { $0.type == "ellipsoid" }
                only2.settings.floor = false
                let st2 = AppState(fresh: true)
                st2.load(only2, url: nil)
                if let r2 = makeRenderer(st2) {
                    let got = r2.sdfProbe(rep.check.map { SIMD3<Float>($0.0) })
                    let diffs = zip(got, rep.check).map { abs(Double($0) - $1.1) }.sorted()
                    if !diffs.isEmpty {
                        roundTrip = String(format: "round trip (the written scene, drawn by the renderer, against the fit at %d surface points): mean %.4f mm, 99%% under %.4f mm, worst %.3f mm",
                                           diffs.count, diffs.reduce(0, +) / Double(diffs.count) * 1000, diffs[Int(Double(diffs.count) * 0.99)] * 1000, diffs.last! * 1000)
                    }
                }
            }
            print(roundTrip)
            let tally = Dictionary(grouping: rep.labels, by: { $0 }).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
            let summary = rep.log + [roundTrip, String(format: "time %.0f s", Date().timeIntervalSince(t0)), "groups: " + tally]
            try? summary.joined(separator: "\n").write(toFile: (args[i + 2] as NSString).deletingPathExtension + "-report.txt", atomically: true, encoding: .utf8)
            print(summary.suffix(2).joined(separator: "\n"))
            return true
        }
        // model.json scan.json out.json: specks and nicks. Points stepped onto the MODEL's surface that lie more than 0.6 mm
        // outside the scan are extra material; the small adding blobs (Detail groups) whose surface passes through them go.
        // Points more than 0.6 mm inside it are a nick; the carving blobs through them go. Body blobs are only reported:
        // a body blob's tip may poke out of the scan rightly, the carving trims it.
        if let i = args.firstIndex(of: "--blob-despeck"), i + 3 < args.count {
            func doc(_ p: String) -> SceneDoc? { (try? Data(contentsOf: URL(fileURLWithPath: p))).flatMap { try? JSONDecoder().decode(SceneDoc.self, from: $0) } }
            guard var model = doc(args[i + 1]), let src = doc(args[i + 2]), let scan = src.parts.first(where: { $0.type == "mesh" }) else { print("usage: --blob-despeck model.json scan.json out.json"); return true }
            var keep: [AppState] = []
            func renderer(_ d: SceneDoc) -> Renderer? {
                let st = AppState(fresh: true); st.load(d, url: nil); st.meshes.syncNow(st.doc.meshes); keep.append(st)
                let r = makeRenderer(st); r?.gridMargin = 0.01; r?.gridTargetCells = 262_144
                return r
            }
            var sd = src; sd.parts = [scan]; sd.groups = []; sd.settings.floor = false; sd.settings.water = false; sd.normalizeTree()
            for g in model.groups.indices { model.groups[g].bake = 0 }
            var md = model; md.parts = model.parts.filter { $0.type == "ellipsoid" }; md.settings.floor = false; md.settings.water = false; md.lights = []; md.normalizeTree()
            guard let rS = renderer(sd), let rM = renderer(md) else { print("no GPU"); return true }
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
            for p in md.parts { let c = SIMD3<Float>(Float(p.pos[0]), Float(p.pos[1]), Float(p.pos[2])); lo = simd_min(lo, c); hi = simd_max(hi, c) }
            lo -= 0.03; hi += 0.03
            var rng = SplitMix(0xD5EC)
            let U = (0..<1_500_000).map { _ in lo + (hi - lo) * SIMD3(Float(rng.uniform()), Float(rng.uniform()), Float(rng.uniform())) }
            let du = rM.sdfProbe(U)
            var near: [SIMD3<Float>] = []
            for k in U.indices where abs(du[k]) < 0.01 { for _ in 0..<6 { near.append(U[k] + SIMD3(Float(rng.uniform() - 0.5), Float(rng.uniform() - 0.5), Float(rng.uniform() - 0.5)) * 0.008) } }
            var x = near
            let h: Float = 0.0003
            for _ in 0..<3 {
                var b: [SIMD3<Float>] = []; b.reserveCapacity(x.count * 7)
                for p in x { b += [p, p + SIMD3(h, 0, 0), p - SIMD3(h, 0, 0), p + SIMD3(0, h, 0), p - SIMD3(0, h, 0), p + SIMD3(0, 0, h), p - SIMD3(0, 0, h)] }
                let v = rM.sdfProbe(b)
                for j in x.indices { let o = 7 * j; let g = SIMD3(v[o + 1] - v[o + 2], v[o + 3] - v[o + 4], v[o + 5] - v[o + 6]) / (2 * h); let L = simd_length(g); if L > 0.3 { x[j] -= g / L * v[o] } }
            }
            let fm = rM.sdfProbe(x)
            let onM = x.indices.filter { abs(fm[$0]) < 0.00005 }.map { x[$0] }
            let sAt = rS.sdfProbe(onM)
            let extra = onM.indices.filter { sAt[$0] > 0.0006 }.map { onM[$0] }, nick = onM.indices.filter { sAt[$0] < -0.0006 }.map { onM[$0] }
            print("the model's surface: \(onM.count) points; \(extra.count) over 0.6 mm outside the scan, \(nick.count) over 0.6 mm inside it")
            // where the worst extra material is (beyond the band, no carving round can see it)
            let far = onM.indices.filter { sAt[$0] > 0.003 }.sorted { sAt[$0] > sAt[$1] }
            if !far.isEmpty {
                print("  \(far.count) model-surface points over 3 mm outside the scan; the worst: " + far.prefix(6).map { String(format: "(%.3f %.3f %.3f) %.1f mm", onM[$0].x, onM[$0].y, onM[$0].z, sAt[$0] * 1000) }.joined(separator: ", "))
            }
            let groupOf = Dictionary(uniqueKeysWithValues: model.groups.map { ($0.id, $0) })
            func kind(_ p: Part) -> String { let g = groupOf[p.parent]; return g?.op == "subtract" ? "carve" : (g?.name.hasPrefix("Detail") == true ? "detail" : "body") }
            var hash: [Int64: [Int]] = [:]
            let cellH: Float = 0.01
            func key(_ c: SIMD3<Float>) -> Int64 { let q = SIMD3<Int64>(Int64((c.x / cellH).rounded(.down)), Int64((c.y / cellH).rounded(.down)), Int64((c.z / cellH).rounded(.down))); return (q.x & 0x1FFFFF) | ((q.y & 0x1FFFFF) << 21) | ((q.z & 0x1FFFFF) << 42) }
            for (j, p) in model.parts.enumerated() where p.type == "ellipsoid" { hash[key(SIMD3<Float>(Float(p.pos[0]), Float(p.pos[1]), Float(p.pos[2]))), default: []].append(j) }
            func onBlobs(_ pts: [SIMD3<Float>], want: String) -> (Set<Int>, Int) {
                var hit = Set<Int>(), body = 0
                for q in pts {
                    let c = SIMD3<Int64>(Int64((q.x / cellH).rounded(.down)), Int64((q.y / cellH).rounded(.down)), Int64((q.z / cellH).rounded(.down)))
                    for dz in -3...3 { for dy in -3...3 { for dx in -3...3 {
                        let k = ((c.x + Int64(dx)) & 0x1FFFFF) | (((c.y + Int64(dy)) & 0x1FFFFF) << 21) | (((c.z + Int64(dz)) & 0x1FFFFF) << 42)
                        for j in hash[k] ?? [] {
                            let p = model.parts[j]
                            let b = Blob(c: SIMD3(p.pos[0], p.pos[1], p.pos[2]), r: SIMD3(p.size[0], p.size[1], p.size[2]), rot: SIMD3(p.rot[0], p.rot[1], p.rot[2]))
                            guard abs(BlobFit.dist(b, BlobFit.rows(b.rot), SIMD3<Double>(q))) < 0.00025 else { continue }
                            let kd = kind(p)
                            if kd == want { hit.insert(j) } else if kd == "body" { body += 1 }
                        }
                    } } }
                }
                return (hit, body)
            }
            let (specks, bodyX) = onBlobs(extra, want: "detail"), (nicks, bodyN) = onBlobs(nick, want: "carve")
            // floaters: a body blob lying wholly outside the scan (its centre farther out than its largest radius) is trimmed
            // by no carving; it is loose material, wherever it is (Athene's 786-blob body left one 5 cm out)
            let bodyIdx = model.parts.indices.filter { model.parts[$0].type == "ellipsoid" && kind(model.parts[$0]) == "body" }
            let cD = rS.sdfProbe(bodyIdx.map { SIMD3<Float>(Float(model.parts[$0].pos[0]), Float(model.parts[$0].pos[1]), Float(model.parts[$0].pos[2])) })
            let floaters = Set(bodyIdx.indices.filter { Double(cD[$0]) > model.parts[bodyIdx[$0]].size.max()! }.map { bodyIdx[$0] })
            if !floaters.isEmpty { print("removing \(floaters.count) body blobs lying wholly outside the scan (floaters)") }
            print("removing \(specks.count) adding blobs (specks) and \(nicks.count) carving blobs (nicks); body blobs touching them, left alone: \(bodyX + bodyN)")
            let gone = specks.union(nicks).union(floaters)
            model.parts = model.parts.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
            model.normalizeTree()
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
            try? enc.encode(model).write(to: URL(fileURLWithPath: args[i + 3]))
            print("wrote \(args[i + 3]): \(model.parts.filter { $0.type == "ellipsoid" }.count) blobs")
            _ = keep
            return true
        }
        // diagnostic: the self-test's blob group, probed by a default renderer and by a measuring one (margin, cells)
        if let i = args.firstIndex(of: "--debug-margin"), i + 2 < args.count {
            let margin = Double(args[i + 1]) ?? 0.01, cells = Double(args[i + 2]) ?? 262_144
            var rng = SplitMix(4242)
            func u() -> Double { rng.uniform() }
            var d = SceneDoc(); d.settings.floor = false
            var g = CSGGroup(name: "Blobs"); g.id = "Gdbg"
            for _ in 0..<30 {
                var e = Part(type: "ellipsoid"); e.pos = [-0.12 + 0.24 * u(), 0.3 + 0.15 * u(), -0.12 + 0.24 * u()]
                e.size = [0.02 + 0.05 * u(), 0.02 + 0.05 * u(), 0.02 + 0.05 * u()]; e.rot = [360 * u(), 360 * u(), 360 * u()]
                e.style = "goop"; e.blend = 0.01; e.round = 0; e.parent = g.id; d.parts.append(e)
            }
            d.groups = [g]; d.normalizeTree()
            let a1 = AppState(fresh: true); a1.load(d, url: nil)
            let a2 = AppState(fresh: true); a2.load(d, url: nil)
            guard let r1 = makeRenderer(a1), let r2 = makeRenderer(a2) else { return true }
            r2.gridMargin = margin; r2.gridTargetCells = cells
            let pts = (0..<200_000).map { _ in SIMD3<Float>(Float(-0.3 + 0.6 * u()), Float(0.1 + 0.6 * u()), Float(-0.3 + 0.6 * u())) }
            let v1 = r1.sdfProbe(pts), v2 = r2.sdfProbe(pts)
            var worst = (0.0, 0)
            var n = 0
            for k in pts.indices where abs(v1[k]) < 0.004 { n += 1; let dd = abs(Double(v1[k] - v2[k])); if dd > worst.0 { worst = (dd, k) } }
            let p = pts[worst.1]
            print(String(format: "margin %.3f, cells %.0f: %d points near the surface, worst difference %.3f mm at (%.4f %.4f %.4f): default %.4f, measuring %.4f",
                         margin, cells, n, worst.0 * 1000, p.x, p.y, p.z, v1[worst.1], v2[worst.1]))
            return true
        }
        // model.json scan.json: a blob statue against its scan, BOTH ways, measured by the GPU on each as drawn. The scan's
        // surface to the model (points stepped onto the scan), the model's surface to the scan (points stepped onto the
        // model: this is what finds a bump or a loose blob the other way cannot see), and inside/outside disagreements.
        if let i = args.firstIndex(of: "--blob-compare"), i + 2 < args.count {
            func doc(_ p: String) -> SceneDoc? { (try? Data(contentsOf: URL(fileURLWithPath: p))).flatMap { try? JSONDecoder().decode(SceneDoc.self, from: $0) } }
            guard let model = doc(args[i + 1]), let src = doc(args[i + 2]), let scan = src.parts.first(where: { $0.type == "mesh" }) else { print("usage: --blob-compare model.json scan.json"); return true }
            var keep: [AppState] = []                         // a renderer holds its state unowned: the states live here
            func renderer(_ d: SceneDoc) -> Renderer? {
                let st = AppState(fresh: true); st.load(d, url: nil); st.meshes.syncNow(st.doc.meshes)
                keep.append(st)
                let r = makeRenderer(st); r?.gridMargin = 0.01; r?.gridTargetCells = 262_144
                return r
            }
            var sd = src; sd.parts = [scan]; sd.groups = []; sd.settings.floor = false; sd.settings.water = false; sd.normalizeTree()
            var md = model; md.parts = model.parts.filter { $0.type == "ellipsoid" }; md.settings.floor = false; md.settings.water = false; md.lights = []; md.normalizeTree()
            // --baked N: measure the model as its stored field at N cells (is the bake as true as the blobs?)
            let bakedAt = args.firstIndex(of: "--baked").flatMap { $0 + 1 < args.count ? Int(args[$0 + 1]) : nil }
            for g in md.groups.indices { md.groups[g].bake = (bakedAt != nil && md.groups[g].parent.isEmpty) ? (bakedAt ?? 0) : 0 }
            guard let rS = renderer(sd), let rM0 = renderer(md) else { print("no GPU"); return true }
            var rM = rM0
            if bakedAt != nil, let st = keep.last {
                st.bakes.bakeAllNow { print($0) }
                if let rb = makeRenderer(st) { rM = rb }              // the drawn scene: the stand-in, not the blobs
            }
            let R = rotationXYZ(scan.rot)
            var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
            for sx in [-1.0, 1.0] { for sy in [-1.0, 1.0] { for sz in [-1.0, 1.0] {
                let v = SIMD3(sx * scan.size[0], sy * scan.size[1], sz * scan.size[2])
                lo = simd_min(lo, SIMD3(R[0][0] * v.x + R[0][1] * v.y + R[0][2] * v.z, R[1][0] * v.x + R[1][1] * v.y + R[1][2] * v.z, R[2][0] * v.x + R[2][1] * v.y + R[2][2] * v.z) + SIMD3(scan.pos[0], scan.pos[1], scan.pos[2]))
                hi = simd_max(hi, SIMD3(R[0][0] * v.x + R[0][1] * v.y + R[0][2] * v.z, R[1][0] * v.x + R[1][1] * v.y + R[1][2] * v.z, R[2][0] * v.x + R[2][1] * v.y + R[2][2] * v.z) + SIMD3(scan.pos[0], scan.pos[1], scan.pos[2]))
            } } }
            lo -= 0.03; hi += 0.03
            var rng = SplitMix(0xC0FFEE)
            let span = SIMD3<Float>(hi - lo), l0 = SIMD3<Float>(lo)
            var P = (0..<1_000_000).map { _ in l0 + span * SIMD3(Float(rng.uniform()), Float(rng.uniform()), Float(rng.uniform())) }
            let dS0 = rS.sdfProbe(P), dM0 = rM.sdfProbe(P)
            // more near either surface
            var near: [SIMD3<Float>] = []
            for k in P.indices where abs(dS0[k]) < 0.02 || abs(dM0[k]) < 0.02 { for _ in 0..<4 { near.append(P[k] + SIMD3(Float(rng.uniform() - 0.5), Float(rng.uniform() - 0.5), Float(rng.uniform() - 0.5)) * 0.01) } }
            P += near
            let dS = dS0 + rS.sdfProbe(near), dM = dM0 + rM.sdfProbe(near)
            var wrong = 0, counted = 0, wrongIn = 0
            for k in P.indices where abs(dS[k]) > 0.0005 { counted += 1; if (dS[k] < 0) != (dM[k] < 0) { wrong += 1; if dM[k] < 0 { wrongIn += 1 } } }
            // points stepped onto a surface (three Newton steps along that field's gradient), measured in the other field
            func onto(_ r: Renderer, _ pts: [SIMD3<Float>]) -> [SIMD3<Float>] {
                var x = pts
                let h: Float = 0.0003
                for _ in 0..<3 {
                    var b: [SIMD3<Float>] = []; b.reserveCapacity(x.count * 7)
                    for p in x { b += [p, p + SIMD3(h, 0, 0), p - SIMD3(h, 0, 0), p + SIMD3(0, h, 0), p - SIMD3(0, h, 0), p + SIMD3(0, 0, h), p - SIMD3(0, 0, h)] }
                    let v = r.sdfProbe(b)
                    for i in x.indices { let o = 7 * i; let g = SIMD3(v[o + 1] - v[o + 2], v[o + 3] - v[o + 4], v[o + 5] - v[o + 6]) / (2 * h); let L = simd_length(g); if L > 0.3 { x[i] -= g / L * v[o] } }
                }
                let f = r.sdfProbe(x)
                return x.indices.filter { abs(f[$0]) < 0.00005 }.map { x[$0] }
            }
            func summary(_ e: [Float]) -> String {
                let s = e.map { abs(Double($0)) }.sorted()
                guard !s.isEmpty else { return "none" }
                return String(format: "mean %.3f mm, 95%% under %.3f mm, 99%% under %.3f mm, worst %.2f mm (%d points)", s.reduce(0, +) / Double(s.count) * 1000,
                              s[Int(Double(s.count) * 0.95)] * 1000, s[Int(Double(s.count) * 0.99)] * 1000, s.last! * 1000, s.count)
            }
            let onScan = onto(rS, P.indices.filter { abs(dS[$0]) < 0.004 }.prefix(400_000).map { P[$0] })
            let onModel = onto(rM, P.indices.filter { abs(dM[$0]) < 0.004 }.prefix(400_000).map { P[$0] })
            print("the scan's surface to the model: " + summary(rM.sdfProbe(onScan)))
            print("the model's surface to the scan: " + summary(rS.sdfProbe(onModel)))
            // the head alone (the top sixth of the box), where the eye goes
            let topY = Float(hi.y) - Float(hi.y - lo.y) / 6
            let headScan = onScan.filter { $0.y > topY }, headModel = onModel.filter { $0.y > topY }
            print("  the head: the scan's surface to the model: " + summary(rM.sdfProbe(headScan)))
            print("  the head: the model's surface to the scan: " + summary(rS.sdfProbe(headModel)))
            print(String(format: "inside/outside: %d of %d points over 0.5 mm from the scan's surface disagree (%.4f%%): %d where the model has material the scan doesn't, %d the other way",
                         wrong, counted, 100 * Double(wrong) / Double(max(counted, 1)), wrongIn, wrong - wrongIn))
            _ = keep
            return true
        }
        // scene.json out.svg [--plane front|top|side] [--at metres] [--cell-mm 0.05] [--margin-mm 5]: a section (Drawing.swift)
        if let i = args.firstIndex(of: "--section"), i + 2 < args.count,
           let d = (try? Data(contentsOf: URL(fileURLWithPath: args[i + 1]))).flatMap({ try? JSONDecoder().decode(SceneDoc.self, from: $0) }) {
            func num(_ f: String) -> Double? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } }
            func str(_ f: String) -> String? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            var doc = d
            doc.settings.floor = false; doc.settings.water = false; doc.lights = []
            let st = AppState(fresh: true)
            st.load(doc, url: nil)
            st.meshes.syncNow(st.doc.meshes) { print($0) }
            guard let r = makeRenderer(st), let (blo, bhi) = GroupBaker.contentBox(doc) else { print("no GPU, or nothing to cut"); return true }
            r.gridMargin = 0.01; r.gridTargetCells = 262_144
            let name = str("--plane") ?? "front"
            guard var plane = Drawing.Plane.named(name) else { print("planes: front (xy), top (xz), side (zy)"); return true }
            let n = simd_cross(plane.u, plane.v)
            plane.origin = n * (num("--at") ?? 0)
            // the box's corners on the plane, and a margin round them
            var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
            for c in 0..<8 {
                let p = SIMD3<Double>(c & 1 == 0 ? Double(blo.x) : Double(bhi.x), c & 2 == 0 ? Double(blo.y) : Double(bhi.y), c & 4 == 0 ? Double(blo.z) : Double(bhi.z))
                let q = SIMD2(simd_dot(p - plane.origin, plane.u), simd_dot(p - plane.origin, plane.v))
                lo = simd_min(lo, q); hi = simd_max(hi, q)
            }
            let m = (num("--margin-mm") ?? 5) / 1000, cell = (num("--cell-mm") ?? 0.05) / 1000
            lo -= m; hi += m
            let t0 = Date()
            guard let s = Drawing.slice(plane, lo: lo, hi: hi, cell: cell, probe: { r.sdfProbe($0) }) else { print("the section is too large: raise --cell-mm"); return true }
            let t1 = Date()
            let lines = Drawing.contours(s)
            let t2 = Date()
            // SVG in millimetres, the sheet's y down
            let W = (hi.x - lo.x) * 1000, H = (hi.y - lo.y) * 1000
            var svg = String(format: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%.2fmm\" height=\"%.2fmm\" viewBox=\"0 0 %.3f %.3f\">\n", W, H, W, H)
            svg += "<rect width=\"100%\" height=\"100%\" fill=\"white\"/>\n"
            for l in lines {
                let pts = l.map { String(format: "%.4f,%.4f", ($0.x - lo.x) * 1000, (hi.y - $0.y) * 1000) }.joined(separator: " ")
                svg += "<polyline fill=\"none\" stroke=\"black\" stroke-width=\"0.25\" points=\"\(pts)\"/>\n"
            }
            svg += "</svg>\n"
            try? svg.write(toFile: args[i + 2], atomically: true, encoding: .utf8)
            print(String(format: "section %@ at %.4f m: %d x %d points (%.3f mm cells) measured in %.2f s, %d outlines (%d points) traced in %.2f s -> %@",
                         name, num("--at") ?? 0, s.nx, s.ny, cell * 1000, t1.timeIntervalSince(t0), lines.count, lines.reduce(0) { $0 + $1.count }, t2.timeIntervalSince(t1), args[i + 2]))
            return true
        }
        // the blend styles' fillets measured on sections, square and leaning corners (stage 0 of docs/DRAWINGS-PLAN.md)
        if args.contains("--fillet-study") {
            let k = 0.001, K = k / (1 - 0.5.squareRoot())
            print(String(format: "blend k = %.1f mm; a Round blend's radius where faces meet square should be K = %.4f mm", k * 1000, K * 1000))
            for tilt in [0.0, 15, 30, 45] {
                for style in blendStyles {
                    let st = AppState(fresh: true); st.load(Drawing.filletScene(style: style, k: k, tilt: tilt), url: nil)
                    guard let r = makeRenderer(st) else { print("no GPU"); return true }
                    r.gridMargin = 0.01; r.gridTargetCells = 262_144
                    let t = tilt * .pi / 180, R = Drawing.bossR
                    let corner = SIMD2(R / cos(t), Drawing.plateTop)                     // where the leaning side meets the top
                    let side = SIMD2(sin(t), cos(t)), nrm = SIMD2(cos(t), -sin(t))     // the side's direction up, its outward normal
                    let reach = 8 * k
                    guard let s = Drawing.slice(Drawing.Plane.named("front")!, lo: corner - 0.002, hi: corner + reach + 0.002, cell: 1e-5, probe: { r.sdfProbe($0) }) else { continue }
                    // the blend's own points: on the outline near the corner, off both faces (the plate's top, the boss's side)
                    let pts = Drawing.contours(s).flatMap { $0 }.filter { p in
                        let offTop = p.y - Drawing.plateTop, offSide = simd_dot(p - corner, nrm)
                        return simd_length(p - corner) < reach && offTop > 2e-6 && offSide > 2e-6 && simd_dot(p - corner, side) > -1e-9
                    }
                    let pull = pts.map { simd_length($0 - corner) }.min() ?? 0
                    if let f = Drawing.fitCircle(pts) {
                        print(String(format: "  corner %4.0f deg  %-8@  fitted R %7.4f mm  worst off the circle %.4f mm  pulled in %.4f mm  (%d points)",
                                     90 - tilt, style, f.radius * 1000, f.maxDev * 1000, pull * 1000, pts.count))
                    } else { print("  corner \(90 - tilt) deg  \(style): no fit (\(pts.count) points)") }
                }
            }
            return true
        }
        // scene.json out.stl --height-mm H [--cell-mm c] [--hollow-mm t] [--baked N]: a sealed print mesh (PrintExport.swift)
        if let i = args.firstIndex(of: "--export-print"), i + 2 < args.count,
           let d = (try? Data(contentsOf: URL(fileURLWithPath: args[i + 1]))).flatMap({ try? JSONDecoder().decode(SceneDoc.self, from: $0) }) {
            func num(_ f: String) -> Double? { args.firstIndex(of: f).flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } }
            var doc = d
            doc.settings.floor = false; doc.settings.water = false; doc.lights = []
            let baked = num("--baked").map(Int.init)
            for g in doc.groups.indices { doc.groups[g].bake = (baked != nil && doc.groups[g].parent.isEmpty) ? (baked ?? 0) : 0 }
            let st = AppState(fresh: true)
            st.load(doc, url: nil)
            st.meshes.syncNow(st.doc.meshes) { print($0) }
            if baked != nil { st.bakes.bakeAllNow { print($0) } }
            guard let r = makeRenderer(st) else { print("no GPU"); return true }
            r.gridTargetCells = 262_144
            let t0 = Date()
            if let res = PrintExport.export(doc: doc, probeAt: { m in r.gridMargin = m; return { r.sdfProbe($0) } }, to: URL(fileURLWithPath: args[i + 2]),
                                            heightMM: num("--height-mm") ?? 150, cellMM: num("--cell-mm") ?? 0.1, hollowMM: num("--hollow-mm"), log: { print($0) }) {
                print(String(format: "wrote %@: %d triangles, %.1f MB; %d open edges, %d edges shared by 3+ triangles (sealed: %@); Euler %d; volume %.1f cm3, area %.1f cm2; %.1f s",
                             args[i + 2], res.triangles, Double(res.bytes) / 1e6, res.open, res.nonManifold, (res.open == 0 && res.nonManifold == 0) ? "yes" : "NO",
                             res.euler, res.volumeMM3 / 1000, res.areaMM2 / 100, Date().timeIntervalSince(t0)))
            }
            return true
        }
        // body.json scan.json out.json [blob budget]: BlobCarve's rounds on top of a BlobFit body (BlobCarve.swift)
        if let i = args.firstIndex(of: "--blob-carve"), i + 3 < args.count {
            func doc(_ p: String) -> SceneDoc? { (try? Data(contentsOf: URL(fileURLWithPath: p))).flatMap { try? JSONDecoder().decode(SceneDoc.self, from: $0) } }
            guard let body = doc(args[i + 1]), let src = doc(args[i + 2]), let scan = src.parts.first(where: { $0.type == "mesh" }) else { print("usage: --blob-carve body.json scan.json out.json [budget]"); return true }
            let out = args[i + 3], budget = i + 4 < args.count ? Int(args[i + 4]) ?? 40000 : 40000
            var log: [String] = []
            func say(_ s: String) { log.append(s); print(s); fflush(stdout) }
            let t0 = Date()
            // the scan alone, measured by the GPU (as --blob-david)
            let ss = AppState(fresh: true)
            var only = src; only.parts = [scan]; only.settings.floor = false; only.settings.water = false; only.groups = []; only.normalizeTree()
            ss.load(only, url: nil)
            ss.meshes.syncNow(ss.doc.meshes) { print($0) }
            guard let rScan = makeRenderer(ss) else { print("no GPU"); return true }
            let R = rotationXYZ(scan.rot)
            var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
            for sx in [-1.0, 1.0] { for sy in [-1.0, 1.0] { for sz in [-1.0, 1.0] {
                let v = SIMD3(sx * scan.size[0], sy * scan.size[1], sz * scan.size[2])
                let w = SIMD3(R[0][0] * v.x + R[0][1] * v.y + R[0][2] * v.z, R[1][0] * v.x + R[1][1] * v.y + R[1][2] * v.z, R[2][0] * v.x + R[2][1] * v.y + R[2][2] * v.z) + SIMD3(scan.pos[0], scan.pos[1], scan.pos[2])
                lo = simd_min(lo, w); hi = simd_max(hi, w)
            } } }
            lo -= 0.03; hi += 0.03
            let H = Float(hi.y - lo.y), cx = Float((lo.x + hi.x) / 2), ly = Float(lo.y)
            let focus: (SIMD3<Float>) -> Bool = { p in let h = (p.y - ly) / H; return h > 0.84 || h < 0.12 || abs(p.x - cx) > 0.13 * H }
            let band = BlobCarve.skin(probe: { rScan.sdfProbe($0) }, box: (lo, hi), spacing: 0.0018, fine: 0.0009, focus: focus, cap: 2_400_000) { say($0) }
            say("band: \(band.surf.count) surface points, \(band.p.count) points in all (offsets \(BlobCarve.offsets.map { $0 * 1000 }) mm)")
            let grid = BlobCarve.PGrid(band.p, cell: 0.005)
            // the statue: the body's blobs and groups; each round two groups under its top group
            let blobParts = body.parts.filter { $0.type == "ellipsoid" }
            guard let first = blobParts.first, let g1 = body.groups.first(where: { $0.id == first.parent }) else { print("the body has no blobs"); return true }
            let top = g1.parent.isEmpty ? g1.id : g1.parent
            let done = body.groups.filter { $0.name.hasPrefix("Detail ") }.count      // resuming: the new rounds number after these
            func r6(_ v: Double) -> Double { (v * 1_000_000).rounded() / 1_000_000 }
            func statue(_ layers: [BlobCarve.Layer], blobsOnly: Bool) -> SceneDoc {
                var d = body
                if blobsOnly { d.parts = blobParts; d.settings.floor = false; d.settings.water = false; d.lights = [] }
                for (r0, L) in layers.enumerated() {
                    let r = r0 + done
                    var gd = CSGGroup(name: "Detail \(r + 1)", parent: top); gd.id = "Gdetail\(r + 1)"; gd.style = "goop"; gd.blend = L.kd
                    var gc = CSGGroup(name: "Carving \(r + 1)", parent: top); gc.id = "Gcarve\(r + 1)"; gc.style = "goop"; gc.blend = L.kc; gc.op = "subtract"
                    d.groups += [gd, gc]
                    for (kind, list, g, k) in [("Detail", L.detail, gd.id, L.kd), ("Carve", L.carve, gc.id, L.kc)] {
                        for (j, b) in list.enumerated() {
                            var p = first
                            p.id = "\(kind.lowercased())\(r + 1)-\(j + 1)"; p.name = "\(kind) \(r + 1).\(j + 1)"
                            p.pos = [r6(b.c.x), r6(b.c.y), r6(b.c.z)]; p.size = [r6(b.r.x), r6(b.r.y), r6(b.r.z)]; p.rot = [b.rot.x, b.rot.y, b.rot.z]
                            p.style = "goop"; p.blend = k; p.round = 0; p.op = "add"; p.parent = g
                            d.parts.append(p)
                        }
                    }
                }
                d.normalizeTree()
                return d
            }
            func measureAt(_ d: SceneDoc, _ q: [SIMD3<Float>]) -> [Double] {
                let st = AppState(fresh: true)
                st.load(d, url: nil)
                guard let r = makeRenderer(st) else { return [] }
                r.gridMargin = 0.01; r.gridTargetCells = 262_144
                return r.sdfProbe(q).map(Double.init)
            }
            func measure(_ d: SceneDoc) -> [Double] { measureAt(d, band.p) }
            func stats(_ B: [Double], _ label: String) -> (Double, Double) {
                var e = band.surf.map { abs(B[$0]) }.sorted()
                let m = e.reduce(0, +) / Double(max(e.count, 1)), p95 = e[min(Int(Double(e.count) * 0.95), e.count - 1)]
                var head: [Double] = []
                for j in band.surf { let h = (band.p[j].y - ly) / H; if h > 0.84 { head.append(abs(B[j])) } }
                head.sort()
                e = []
                say(String(format: "%@: surface error mean %.3f mm, 95%% under %.3f mm; the head: mean %.3f mm, 95%% under %.3f mm",
                           label, m * 1000, p95 * 1000, head.reduce(0, +) / Double(max(head.count, 1)) * 1000, head.isEmpty ? 0 : head[Int(Double(head.count) * 0.95)] * 1000))
                return (m, p95)
            }
            var layers: [BlobCarve.Layer] = []
            var B = measure(statue([], blobsOnly: true))
            guard B.count == band.p.count else { print("no GPU"); return true }
            var (mean, _) = stats(B, "the body (\(blobParts.count) blobs)")
            var total = blobParts.count
            // the schedule: CHIMERA_CARVE="4,2.8" (mm, the first rounds' scale) and "/0.05" for a fixed tau (mm) on all of them
            let env = ProcessInfo.processInfo.environment["CHIMERA_CARVE"] ?? "4,2.8,2,1.5,1.1,0.8"
            let tauFixed = env.split(separator: "/").dropFirst().first.flatMap { Double($0) }.map { $0 / 1000 }
            let sched = (env.split(separator: "/").first ?? "").split(separator: ",").compactMap { Double($0) }.map { $0 / 1000 }
            say("schedule: \(sched.map { $0 * 1000 }) mm" + (tauFixed.map { String(format: ", every round where off by over %.2f mm", $0 * 1000) } ?? ""))
            for s in sched {
                // the fine skin round this round's seeds (BlobCarve.round, densify): a grid on each seed's tangent plane, a
                // third of s apart and 2.5 s out, stepped onto the scan, one per cube of that spacing, with layers along the
                // normal at -1.5, -0.6, -0.25, 0, 0.25, 0.6, 1.5 s; the scan and the statue so far measured at each
                let densify: ([(SIMD3<Double>, SIMD3<Double>)]) -> (p: [SIMD3<Float>], d: [Float], b: [Double]) = { cubes in
                    let h = Float(0.35 * s), reachR = Float(2.5 * s), m = Int(reachR / h)
                    var q: [SIMD3<Float>] = []
                    for (c, n) in cubes {
                        let nf = SIMD3<Float>(n), cf = SIMD3<Float>(c)
                        let a = simd_normalize(simd_cross(nf, abs(nf.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0))), b = simd_cross(nf, a)
                        for i in -m...m { for j in -m...m {
                            let u = Float(i) * h, v = Float(j) * h
                            if u * u + v * v <= reachR * reachR { q.append(cf + a * u + b * v) }
                        } }
                    }
                    var seen = Set<Int64>(), surf: [(SIMD3<Float>, SIMD3<Float>)] = []
                    for (p, n) in BlobCarve.project(q, probe: { rScan.sdfProbe($0) }) {
                        let c = p / h
                        let k = (Int64(c.x.rounded(.down)) & 0x1FFFFF) | ((Int64(c.y.rounded(.down)) & 0x1FFFFF) << 21) | ((Int64(c.z.rounded(.down)) & 0x1FFFFF) << 42)
                        if seen.insert(k).inserted { surf.append((p, n)) }
                    }
                    let ts: [Float] = [-1.5, -0.6, -0.25, 0, 0.25, 0.6, 1.5].map { $0 * Float(s) }
                    var pp: [SIMD3<Float>] = []
                    pp.reserveCapacity(surf.count * ts.count)
                    for (p, n) in surf { for t in ts { pp.append(p + n * t) } }
                    return (pp, rScan.sdfProbe(pp), measureAt(statue(layers, blobsOnly: true), pp))
                }
                let L = BlobCarve.round(band: band, grid: grid, B: B, s: s, cap: min(12000, max(budget - total, 0)), tau: tauFixed,
                                        scanProbe: { rScan.sdfProbe($0) }, densify: densify) { say($0) }
                if total >= budget { break }
                if L.detail.isEmpty && L.carve.isEmpty { continue }
                let cpu = BlobCarve.cpuModel(band: band, grid: grid, B: B, layer: L)
                layers.append(L)
                let gpu = measure(statue(layers, blobsOnly: true))
                guard gpu.count == band.p.count else { say("no GPU"); break }
                // THE STAGE CHECK: the fitter's statue against the renderer's, within 3 mm of the surface
                var diffs: [Double] = []
                for j in band.p.indices where abs(band.d[j]) < 0.003 { diffs.append(abs(cpu[j] - gpu[j])) }
                diffs.sort()
                say(String(format: "  stage check (fitter vs renderer at %d points near the surface): mean %.4f mm, 99%% under %.4f mm, worst %.3f mm",
                           diffs.count, diffs.reduce(0, +) / Double(max(diffs.count, 1)) * 1000, diffs.isEmpty ? 0 : diffs[Int(Double(diffs.count) * 0.99)] * 1000, (diffs.last ?? 0) * 1000))
                B = gpu
                total += L.detail.count + L.carve.count
                let (m, p95) = stats(B, String(format: "after round s %.2f mm, %d blobs", s * 1000, total))
                if m > mean * 0.98 && s < 0.0011 { say("  (no longer improving)") }
                mean = m
                if total >= budget { say("blob budget reached"); break }
                if m < 0.00004 && p95 < 0.00012 { say("parity reached"); break }
            }
            let final = statue(layers, blobsOnly: false)
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
            try? enc.encode(final).write(to: URL(fileURLWithPath: out))
            say(String(format: "wrote %@: %d blobs (%d body, %d detail, %d carving) in %d rounds, %.0f s", out, total, blobParts.count,
                       layers.reduce(0) { $0 + $1.detail.count }, layers.reduce(0) { $0 + $1.carve.count }, layers.count, Date().timeIntervalSince(t0)))
            try? log.joined(separator: "\n").write(toFile: (out as NSString).deletingPathExtension + "-report.txt", atomically: true, encoding: .utf8)
            return true
        }
        if let i = args.firstIndex(of: "--sketch-demo") {   // a scene with a sketched, fully defined plate, extruded 8 mm
            let out = i + 1 < args.count ? args[i + 1] : "sketch-demo.json"
            var d = SceneDoc()
            d.name = "sketch demo"
            var p = Part(type: "extrude")
            p.name = "plate"; p.profile = nil; p.sketch = Sketch.demoPlate()
            var e = ExtrudeSpec(); e.mode = "one"; e.d1 = 0.008; p.extrude = e
            p.rot = [-90, 0, 0]; p.pos = [-0.06, 0, 0.04]; p.color = "#b8bcc4"; p.mat = Mat(rough: 0.35, metal: 1); p.round = 0.0008
            p.fitToSketch()
            d.parts = [p]
            d.camera = CameraState(pos: [0.12, 0.16, 0.2], target: [0, 0, 0])
            d.normalizeTree()
            let rep = d.parts[0].sketch!.solve()
            print("demo plate: \(rep.converged ? "solved" : "NOT solved"), \(rep.dof) degrees of freedom left, \(d.parts[0].sketch!.constraints.count) constraints")
            if ProcessInfo.processInfo.environment["CHIMERA_DIFF"] != nil {
                let sk = d.parts[0].sketch!
                for p in sk.points where !rep.defined.contains(p.id) {
                    let uses = sk.curves.filter { $0.p.contains(p.id) }.map { "\($0.kind) \($0.id)" } + sk.constraints.filter { $0.refs.contains(p.id) }.map { "\($0.kind)" }
                    print(String(format: "  free: %@ at (%.4f, %.4f): ", p.id, p.x, p.y) + uses.joined(separator: ", "))
                }
            }
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? enc.encode(d).write(to: URL(fileURLWithPath: out))
            return true
        }
        if let i = args.firstIndex(of: "--capture") {
            let out = i + 1 < args.count ? args[i + 1] : "capture.png"
            let state = AppState(fresh: true)
            if let j = args.firstIndex(of: "--scene"), j + 1 < args.count {
                let s = args[j + 1]
                if s == "pool" { state.load(poolScene(), url: nil) }
                else if s == "demo" { state.load(demoScene(), url: nil) }
                else if let d = try? Data(contentsOf: URL(fileURLWithPath: s)), let doc = try? JSONDecoder().decode(SceneDoc.self, from: d) { state.load(doc, url: nil) }
            }
            state.meshes.syncNow(state.doc.meshes) { print($0) }
            state.bakes.bakeAllNow { print($0) }               // baked groups (Bake.swift): from the cache, or baked now
            // --deviation NAME [--deviation-mm 1]: the deviation overlay from that part (Deviation.swift), its numbers printed
            if let j = args.firstIndex(of: "--deviation"), j + 1 < args.count, let p = state.doc.parts.first(where: { $0.name == args[j + 1] }) {
                let mm = args.firstIndex(of: "--deviation-mm").flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } ?? 1
                state.deviation = AppState.Deviation(ref: p.id, rangeMM: mm)
            }
            var w = 1200, h = 800
            if let j = args.firstIndex(of: "--size"), j + 1 < args.count {
                let p = args[j + 1].split(separator: "x").compactMap { Int($0) }
                if p.count == 2 { w = p[0]; h = p[1] }
            }
            var samples = 0
            if let j = args.firstIndex(of: "--path"), j + 1 < args.count { samples = Int(args[j + 1]) ?? 256 }
            // --gentle: shorter GPU jobs with an equal rest after each, so a long render leaves the Mac usable (about 2x slower)
            let gentle = args.contains("--gentle")
            // --denoise: write the cleaned picture to out.png and the picture as traced to out-noisy.png
            let denoise = args.contains("--denoise")
            let budget = gentle ? 30.0 : 60.0, duty = gentle ? 0.5 : 1.0
            let t0 = Date()
            guard let r = makeRenderer(state).map({ r -> Renderer in
                      if ProcessInfo.processInfo.environment["CHIMERA_NOGRID"] != nil { r.partGridEnabled = false }   // for timing comparisons
                      if state.deviation != nil, let st = r.deviationStats() {
                          print(String(format: "deviation: mean %+.4f mm, mean |d| %.4f, 95%% within %.4f, worst %+.4f / %+.4f mm, %d points",
                                       st.mean * 1000, st.meanAbs * 1000, st.p95 * 1000, st.most * 1000, st.least * 1000, st.n))
                      }
                      return r }),
                  let img = samples > 0 ? r.renderPath(width: w, height: h, samples: samples, budgetMs: budget, duty: duty, denoise: denoise, raw: { img in
                      if let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) {
                          try? data.write(to: URL(fileURLWithPath: (out as NSString).deletingPathExtension + "-noisy.png"))
                      }
                  }, progress: { done in
                      if done % 64 == 0 { print(String(format: "  %d of %d samples, %.0f s", done, samples, Date().timeIntervalSince(t0))); fflush(stdout) }
                      return true
                  }) : r.capture(width: w, height: h),
                  let data = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { return true }
            print(String(format: "rendered %dx%d, %d samples, %.1f s", w, h, samples, Date().timeIntervalSince(t0)))
            try? data.write(to: URL(fileURLWithPath: out))
            return true
        }
        return false
    }

    private static func write(_ s: String, to path: String) {
        if path == "/dev/stdout" { print(s) } else { try? s.write(toFile: path, atomically: true, encoding: .utf8) }
    }

    // ------------------------------------------------------------ the ray checks (mirror of web/js/selftest.js)
    static func selftest(state: AppState, renderer: Renderer) -> (Bool, [String]) {
        var lines: [String] = []
        var allOK = true
        state.doc.settings.floor = false
        func P(_ type: String, _ edit: (inout Part) -> Void = { _ in }) -> Part {
            var p = Part(type: type); p.pos = [0, 0, 0]; p.blend = 0; p.round = 0; edit(&p); return p
        }
        func along(_ dir: SIMD3<Double>, _ at: SIMD3<Double> = .zero) -> (SIMD3<Double>, SIMD3<Double>) { (at - dir * 4, dir) }
        func check(_ name: String, _ parts: [Part], _ ray: (SIMD3<Double>, SIMD3<Double>), point: SIMD3<Double>? = nil, index: Int? = nil, none: Bool = false) {
            state.doc.parts = parts
            let h = renderer.pick(ro: ray.0, rd: ray.1)
            var ok = true
            if none { ok = h.kind == .none }
            if let e = point { ok = ok && h.point != nil && simd_length(h.point! - e) < 2e-3 * 1.8 }
            if let e = index { ok = ok && h.index == e }
            allOK = allOK && ok
            let got = h.point.map { String(format: "%.4f, %.4f, %.4f", $0.x, $0.y, $0.z) } ?? "\(h.kind)"
            let want = point.map { String(format: "%.4f, %.4f, %.4f", $0.x, $0.y, $0.z) } ?? (none ? "none" : "-")
            lines.append("\(ok ? "ok  " : "FAIL") \(name)  got \(got) idx \(h.index.map(String.init) ?? "-")  want \(want)\(index.map { " idx \($0)" } ?? "")")
        }
        let X = SIMD3<Double>(-1, 0, 0), Y = SIMD3<Double>(0, -1, 0), Z = SIMD3<Double>(0, 0, -1)
        check("sphere +x", [P("sphere") { $0.size = [0.5, 0.5, 0.5] }], along(X), point: SIMD3(0.5, 0, 0))
        check("sphere +y", [P("sphere") { $0.size = [0.5, 0.5, 0.5] }], along(Y), point: SIMD3(0, 0.5, 0))
        check("box +x", [P("box") { $0.size = [0.5, 0.3, 0.2] }], along(X), point: SIMD3(0.5, 0, 0))
        check("box +y", [P("box") { $0.size = [0.5, 0.3, 0.2] }], along(Y), point: SIMD3(0, 0.3, 0))
        check("box +z", [P("box") { $0.size = [0.5, 0.3, 0.2] }], along(Z), point: SIMD3(0, 0, 0.2))
        check("rounded box face", [P("box") { $0.size = [0.5, 0.3, 0.2]; $0.round = 0.1 }], along(X), point: SIMD3(0.5, 0, 0))
        check("cylinder side", [P("cylinder") { $0.size = [0.4, 0.3, 0.4] }], along(Z), point: SIMD3(0, 0, 0.4))
        check("cylinder top", [P("cylinder") { $0.size = [0.4, 0.3, 0.4] }], along(Y), point: SIMD3(0, 0.3, 0))
        check("capsule side", [P("capsule") { $0.size = [0.2, 0.3, 0.2] }], along(X), point: SIMD3(0.2, 0, 0))
        check("capsule top", [P("capsule") { $0.size = [0.2, 0.3, 0.2] }], along(Y), point: SIMD3(0, 0.5, 0))
        check("torus top", [P("torus") { $0.size = [0.5, 0.1, 0] }], along(Y, SIMD3(0.5, 0, 0)), point: SIMD3(0.5, 0.1, 0))
        check("torus outer", [P("torus") { $0.size = [0.5, 0.1, 0] }], along(X), point: SIMD3(0.6, 0, 0))
        check("cone top", [P("cone") { $0.size = [0.4, 0.3, 0.1] }], along(Y), point: SIMD3(0, 0.3, 0))
        check("cone bottom", [P("cone") { $0.size = [0.4, 0.3, 0.1] }], along(SIMD3(0, 1, 0)), point: SIMD3(0, -0.3, 0))
        check("cone side, mid height", [P("cone") { $0.size = [0.4, 0.3, 0.1] }], along(X), point: SIMD3(0.25, 0, 0))
        check("ellipsoid +x", [P("ellipsoid") { $0.size = [0.5, 0.3, 0.2] }], along(X), point: SIMD3(0.5, 0, 0))
        check("ellipsoid +y", [P("ellipsoid") { $0.size = [0.5, 0.3, 0.2] }], along(Y), point: SIMD3(0, 0.3, 0))
        check("ellipsoid +z", [P("ellipsoid") { $0.size = [0.5, 0.3, 0.2] }], along(Z), point: SIMD3(0, 0, 0.2))
        check("box rot z90 top", [P("box") { $0.size = [0.6, 0.2, 0.1]; $0.rot = [0, 0, 90] }], along(Y), point: SIMD3(0, 0.6, 0))
        check("box rot z90 side", [P("box") { $0.size = [0.6, 0.2, 0.1]; $0.rot = [0, 0, 90] }], along(X), point: SIMD3(0.2, 0, 0))
        do {   // an odd rotation, against a slab test built from simd's own rotations (Rx * Ry * Rz), not rotationXYZ
            let part = P("box") { $0.size = [0.5, 0.2, 0.3]; $0.rot = [30, 45, 60]; $0.pos = [0.1, 0.2, -0.15] }
            let d2r = Double.pi / 180
            let R = simd_double3x3(simd_quatd(angle: 30 * d2r, axis: SIMD3(1, 0, 0))) * simd_double3x3(simd_quatd(angle: 45 * d2r, axis: SIMD3(0, 1, 0)))
                * simd_double3x3(simd_quatd(angle: 60 * d2r, axis: SIMD3(0, 0, 1)))
            let ro = SIMD3<Double>(1.7, 1.3, 2.1), rd = simd_normalize(SIMD3<Double>(-1.6, -1.05, -2.3))
            let lro = R.transpose * (ro - SIMD3(0.1, 0.2, -0.15)), lrd = R.transpose * rd
            var t0 = -Double.infinity, t1 = Double.infinity
            for a in 0..<3 {
                let h = part.size[a], ta = (-h - lro[a]) / lrd[a], tb = (h - lro[a]) / lrd[a]
                t0 = max(t0, min(ta, tb)); t1 = min(t1, max(ta, tb))
            }
            check("box rot (30,45,60) vs slab test", [part], (ro, rd), point: ro + rd * t0)
        }
        let k = 0.1, yk = ((0.5 + k) * (0.5 + k) - 0.25).squareRoot(), yc = ((0.5 + k / 2) * (0.5 + k / 2) - 0.25).squareRoot()
        for (style, y) in [("smooth", yk), ("smoother", yk), ("round", yk), ("goop", yk), ("chamfer", yc)] {
            let parts = [P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [-0.5, 0, 0] }, P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [0.5, 0, 0]; $0.blend = k; $0.style = style }]
            check("blend \(style) at the seam", parts, along(Y), point: SIMD3(0, y, 0))
        }
        check("subtract dimple", [P("box") { $0.size = [0.5, 0.5, 0.5] }, P("sphere") { $0.op = "subtract"; $0.size = [0.3, 0.3, 0.3]; $0.pos = [0, 0.5, 0]; $0.blend = 0.05 }],
              along(Y), point: SIMD3(0, 0.2, 0), index: 1)
        check("intersect", [P("sphere") { $0.size = [0.5, 0.5, 0.5] }, P("box") { $0.op = "intersect"; $0.size = [0.3, 0.3, 0.3] }], along(X), point: SIMD3(0.3, 0, 0))
        check("paint keeps shape, owns colour", [P("sphere") { $0.size = [0.5, 0.5, 0.5] }, P("box") { $0.op = "paint"; $0.size = [0.6, 0.2, 0.6]; $0.pos = [0, 0.5, 0] }],
              along(Y), point: SIMD3(0, 0.5, 0), index: 1)
        check("mirror x copy", [P("sphere") { $0.size = [0.3, 0.3, 0.3]; $0.pos = [1, 0, 0]; $0.mirror = [true, false, false] }], along(Y, SIMD3(-1, 0, 0)),
              point: SIMD3(-1, 0.3, 0), index: 0)
        check("pick picks the right part", [P("sphere") { $0.size = [0.3, 0.3, 0.3]; $0.pos = [-1, 0, 0] }, P("sphere") { $0.size = [0.3, 0.3, 0.3]; $0.pos = [1, 0, 0] }],
              along(Y, SIMD3(1, 0, 0)), index: 1)
        check("hidden part is skipped", [P("sphere") { $0.size = [0.3, 0.3, 0.3]; $0.hidden = true }, P("sphere") { $0.size = [0.2, 0.2, 0.2] }], along(Y),
              point: SIMD3(0, 0.2, 0), index: 1)
        check("empty scene misses", [], along(Y), none: true)
        // objects: blending stays inside an object; different objects meet with a hard edge; a cut stays in its object
        let ya = (0.25 - 0.16).squareRoot(), yb = (0.36 - 0.16).squareRoot()
        check("objects: no blend across objects", [P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [-0.4, 0, 0]; $0.group = "a" },
                                                    P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [0.4, 0, 0]; $0.blend = 0.1; $0.group = "b" }],
              along(Y), point: SIMD3(0, ya, 0))
        check("objects: blends inside one object", [P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [-0.4, 0, 0]; $0.group = "a" },
                                                     P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [0.4, 0, 0]; $0.blend = 0.1; $0.group = "a" }],
              along(Y), point: SIMD3(0, yb, 0))
        check("objects: a cut stays in its object", [P("box") { $0.size = [0.5, 0.5, 0.5]; $0.group = "a" },
                                                      P("sphere") { $0.size = [0.2, 0.2, 0.2]; $0.pos = [0, 0.55, 0]; $0.group = "b" },
                                                      P("sphere") { $0.op = "subtract"; $0.size = [0.3, 0.3, 0.3]; $0.pos = [0, 0.5, 0]; $0.group = "a" }],
              along(Y), point: SIMD3(0, 0.75, 0), index: 1)
        // ---------------------------------------------------------------- profiles: extrude and revolve
        do {
            let sq = ProfileSpec([[-1, -1], [1, -1], [1, 1], [-1, 1]])
            let ext = P("extrude") { $0.profile = sq; $0.size = [0.5, 0.3, 0.2] }
            check("extrude: a square is a box (+x)", [ext], along(X), point: SIMD3(0.5, 0, 0))
            check("extrude: a square is a box (+y)", [ext], along(Y), point: SIMD3(0, 0.3, 0))
            check("extrude: a square is a box (+z, its depth)", [ext], along(Z), point: SIMD3(0, 0, 0.2))
            check("extrude: rounded edges leave the faces where they were", [P("extrude") { $0.profile = sq; $0.size = [0.5, 0.3, 0.2]; $0.round = 0.08 }], along(X), point: SIMD3(0.5, 0, 0))
            let tri = P("extrude") { $0.profile = ProfileSpec([[-1, -1], [1, -1], [0, 1]]); $0.size = [0.5, 0.5, 0.2] }
            check("extrude: a triangle's apex", [tri], along(Y), point: SIMD3(0, 0.5, 0))
            check("extrude: a triangle's slanted side", [tri], along(X), point: SIMD3(0.25, 0, 0))
            check("revolve: a rectangle is a cylinder (side)", [P("revolve") { $0.profile = revolvePresets.last!.1; $0.size = [0.4, 0.3, 0.4] }], along(X), point: SIMD3(0.4, 0, 0))
            check("revolve: a rectangle is a cylinder (top)", [P("revolve") { $0.profile = revolvePresets.last!.1; $0.size = [0.4, 0.3, 0.4] }], along(Y), point: SIMD3(0, 0.3, 0))
            let semi = ProfileSpec((0...32).map { k -> [Double] in let a = -Double.pi / 2 + Double.pi * Double(k) / 32; return [max(0, cos(a)), sin(a)] })
            check("revolve: a half circle is a ball (side)", [P("revolve") { $0.profile = semi; $0.size = [0.5, 0.5, 0.5] }], along(Z), point: SIMD3(0, 0, 0.5))
            check("revolve: a half circle is a ball (top)", [P("revolve") { $0.profile = semi; $0.size = [0.5, 0.5, 0.5] }], along(Y), point: SIMD3(0, 0.5, 0))
            check("revolve: a smooth bead keeps its top on the axis", [P("revolve") { $0.profile = revolvePresets.first { $0.0 == "Bead" }!.1; $0.size = [0.3, 0.4, 0.3] }], along(Y), point: SIMD3(0, 0.4, 0))
            check("revolve: a smooth bead's waist", [P("revolve") { $0.profile = revolvePresets.first { $0.0 == "Bead" }!.1; $0.size = [0.3, 0.4, 0.3] }], along(X), point: SIMD3(0.3, 0, 0))
            let disk = P("extrude") { $0.profile = extrudePresets[2].1; $0.size = [0.4, 0.4, 0.1] }
            let diag = simd_normalize(SIMD3<Double>(-1, -1, 0))
            check("extrude: a disk of two arcs (+x)", [disk], along(X), point: SIMD3(0.4, 0, 0))
            check("extrude: a disk of two arcs (diagonal: still radius 0.4)", [disk], along(diag), point: SIMD3(0.4 / 2.0.squareRoot(), 0.4 / 2.0.squareRoot(), 0))
            let arch = P("extrude") { $0.profile = extrudePresets[1].1; $0.size = [0.5, 0.5, 0.1] }
            check("extrude: the arch's crown is a true half circle (top 0.5)", [arch], along(Y), point: SIMD3(0, 0.5, 0))
            check("extrude: the arch's opening (inner arc 0.3 up)", [arch], along(-Y, SIMD3(0, 0, 0)), point: SIMD3(0, 0.3, 0))
            check("extrude: the arch's crown at 45 degrees", [arch], along(diag), point: SIMD3(0.5 / 2.0.squareRoot(), 0.5 / 2.0.squareRoot(), 0))
            check("revolve: a ball of one arc (side)", [P("revolve") { $0.profile = revolvePresets[2].1; $0.size = [0.35, 0.35, 0.35] }], along(Z), point: SIMD3(0, 0, 0.35))
            check("revolve: a ball of one arc (diagonal)", [P("revolve") { $0.profile = revolvePresets[2].1; $0.size = [0.35, 0.35, 0.35] }], along(diag), point: SIMD3(0.35 / 2.0.squareRoot(), 0.35 / 2.0.squareRoot(), 0))
            let rsq = P("extrude") { $0.profile = extrudePresets[3].1; $0.size = [0.5, 0.5, 0.1] }
            check("extrude: a rounded square's flat side", [rsq], along(X), point: SIMD3(0.5, 0, 0))
            check("extrude: a rounded square's corner arc (radius 0.15)", [rsq], along(diag), point: SIMD3(0.35 + 0.15 / 2.0.squareRoot(), 0.35 + 0.15 / 2.0.squareRoot(), 0))
            check("revolve: in a group with a cut", [P("revolve") { $0.profile = revolvePresets.last!.1; $0.size = [0.4, 0.3, 0.4] },
                                                     P("box") { $0.op = "subtract"; $0.size = [0.5, 0.2, 0.5]; $0.pos = [0, 0.3, 0] }], along(Y), point: SIMD3(0, 0.1, 0))
        }
        // ---------------------------------------------------------------- the sketcher (Sketch.swift)
        do {
            func line(_ ok: Bool, _ text: String) { lines.append((ok ? "ok   " : "FAIL ") + text); allOK = allOK && ok }
            // a rectangle drawn crooked, then constrained: two horizontal, two vertical, 100 x 50 mm, one corner fixed
            var sk = Sketch()
            let a = sk.addPoint(0, 0, fixed: true), b = sk.addPoint(0.093, 0.011), c = sk.addPoint(0.104, 0.062), d = sk.addPoint(-0.008, 0.047)
            let l1 = sk.addLine(a, b), l2 = sk.addLine(b, c), l3 = sk.addLine(c, d), l4 = sk.addLine(d, a)
            sk.constrain("horizontal", [l1]); sk.constrain("horizontal", [l3]); sk.constrain("vertical", [l2]); sk.constrain("vertical", [l4])
            sk.constrain("length", [l1], value: 0.1)
            var rep = sk.solve()
            line(rep.converged && rep.dof == 1, "sketch: a rectangle with one size given has 1 degree of freedom left (got \(rep.dof))")
            let k2 = sk.constrain("length", [l2], value: 0.05)
            rep = sk.solve()
            let pc = sk.P(c)
            line(rep.converged && rep.dof == 0 && simd_length(pc - SIMD2(0.1, 0.05)) < 1e-9 && rep.defined.count == 4,
                 String(format: "sketch: fully defined at 100 x 50 mm: the far corner at (%.6f, %.6f), 0 degrees of freedom, every point decided", pc.x, pc.y))
            // a dimension changed: the shape follows
            if let i = sk.constraints.firstIndex(where: { $0.id == k2 }) { sk.constraints[i].value = 0.03 }
            rep = sk.solve()
            line(rep.converged && abs(sk.P(c).y - 0.03) < 1e-9, "sketch: changing a dimension moves the shape (height 50 -> 30 mm)")
            // a conflict: the top edge also told to be vertical
            var bad = sk
            bad.constrain("vertical", [l3])
            let rb = bad.solve()
            line(!rb.converged && !rb.failing.isEmpty, "sketch: a constraint that can't be met is caught (\(rb.failing.count) flagged)")
            // dragging an under-constrained sketch: the point goes where it's pulled, the constraints still hold
            var free = sk
            free.constraints.removeAll { $0.id == k2 }
            _ = free.solve(drag: (c, SIMD2(0.1, 0.08)))
            line(abs(free.P(c).y - 0.08) < 2e-3 && abs(free.P(c).x - 0.1) < 1e-9 && abs(free.P(d).y - free.P(c).y) < 1e-9,
                 String(format: "sketch: dragging a corner stretches the rectangle and keeps it square (corner at %.4f, %.4f)", free.P(c).x, free.P(c).y))
            // what a dimension doesn't hold stays where it was (2026-12-07, found recording the tutorial: a hole's distance from
            // a plate's left edge flung the hole 22 mm down. The free coordinate's gradient is rounding noise, and it was
            // divided by a damping of 1e-14: the solver's steps in directions nothing holds must be ~nothing)
            do {
                var h = Sketch()
                let ls = h.addRectangle(SIMD2(-0.038, -0.022), SIMD2(0.041, 0.026))
                let o = h.addPoint(0.001, 0.001), ci = h.addCircle(centre: o, r: 0.009)
                func dimension(_ kind: String, _ refs: [String], _ v: Double) {        // as the Dimension tool: at its size, then typed
                    let id = h.constrain(kind, refs, value: h.measure(kind, refs)); _ = h.solve()
                    if let i = h.constraints.firstIndex(where: { $0.id == id }) { h.constraints[i].value = v }; _ = h.solve()
                }
                dimension("length", [ls[2]], 0.08); dimension("length", [ls[3]], 0.05); dimension("diameter", [ci], 0.02)
                let y0 = h.P(o).y
                dimension("distance", [o, ls[3]], 0.04)
                let left = h.P(h.curve(ls[3])!.p[0]).x
                line(abs(h.P(o).y - y0) < 1e-6 && abs(h.P(o).x - left - 0.04) < 1e-9,       // before the fix: 22 mm; after: 0.00009 mm
                     String(format: "sketch: a hole dimensioned 40 mm from the left edge moves only across (it moved %.7f mm up or down)", (h.P(o).y - y0) * 1000))
                let b0 = h.P(h.curve(ls[0])!.p[0]).y
                dimension("distance", [o, ls[0]], 0.025)
                line(abs(h.P(o).y - h.P(h.curve(ls[0])!.p[0]).y - 0.025) < 1e-9 && abs(h.P(h.curve(ls[0])!.p[0]).y - b0) < 5e-3,
                     String(format: "sketch: then 25 mm from the bottom edge: the hole sits there (%.4f mm above it)", (h.P(o).y - h.P(h.curve(ls[0])!.p[0]).y) * 1000))
            }
            // a slot: two lines tangent to two arcs, radius 10 mm, centres 60 mm apart
            var sl = Sketch()
            let o1 = sl.addPoint(0, 0, fixed: true), o2 = sl.addPoint(0.058, 0.002)
            let s1 = sl.addPoint(0.003, -0.011), s2 = sl.addPoint(0.061, -0.008), s3 = sl.addPoint(0.06, 0.012), s4 = sl.addPoint(-0.002, 0.009)
            let ln1 = sl.addLine(s1, s2), ln2 = sl.addLine(s3, s4)
            let ar1 = sl.addArc(centre: o2, start: s2, end: s3), ar2 = sl.addArc(centre: o1, start: s4, end: s1)
            sl.constrain("tangent", [ln1, ar1]); sl.constrain("tangent", [ln1, ar2]); sl.constrain("tangent", [ln2, ar1]); sl.constrain("tangent", [ln2, ar2])
            sl.constrain("radius", [ar2], value: 0.01); sl.constrain("equal", [ar1, ar2]); sl.constrain("horizontal", [o1, o2]); sl.constrain("distance", [o1, o2], value: 0.06)
            let rs = sl.solve()
            let ys = [sl.P(s1).y, sl.P(s2).y, sl.P(s3).y, sl.P(s4).y]
            line(rs.converged && abs(ys[0] + 0.01) < 1e-7 && abs(ys[2] - 0.01) < 1e-7 && abs(sl.P(o2).x - 0.06) < 1e-9,
                 String(format: "sketch: a slot of tangent lines and arcs solves exact (edges at y %.5f and %.5f m)", ys[0], ys[2]))
            // an angle: a line at 30 degrees from a horizontal one
            var an = Sketch()
            let q0 = an.addPoint(0, 0, fixed: true), q1 = an.addPoint(0.1, 0, fixed: true), q2 = an.addPoint(0.07, 0.06)
            let h1 = an.addLine(q0, q1), h2 = an.addLine(q0, q2)
            an.constrain("angle", [h1, h2], value: 30 * .pi / 180); an.constrain("length", [h2], value: 0.08)
            _ = an.solve()
            let ang = atan2(an.P(q2).y, an.P(q2).x) * 180 / .pi
            line(abs(ang - 30) < 1e-6 && abs(simd_length(an.P(q2)) - 0.08) < 1e-9, String(format: "sketch: an angle dimension holds (%.6f degrees)", ang))
            // feet and inches, the way plans are written
            let ft = parseLength("4' 6\"", "mm") ?? 0, cm = parseLength("3.5 cm", "mm") ?? 0, plain = parseLength("12", "in") ?? 0
            line(abs(ft - 1.3716) < 1e-9 && abs(cm - 0.035) < 1e-12 && abs(plain - 0.3048) < 1e-12, "sketch: lengths typed as 4' 6\", 3.5 cm, and 12 in a sketch in inches read right")
            // the editing kit, each on a known shape
            do {
                // trim: a cross; clicking the right arm of the horizontal line removes it to the crossing
                var t = Sketch()
                let h = t.addLine(t.addPoint(-0.05, 0), t.addPoint(0.05, 0)); _ = t.addLine(t.addPoint(0, -0.05), t.addPoint(0, 0.05))
                t.trim(h, at: SIMD2(0.03, 0.001))
                let hl = t.curve(h)!
                line(abs(t.P(hl.p[0]).x + 0.05) < 1e-12 && abs(t.P(hl.p[1]).x) < 1e-12 && t.curves.count == 2,
                     "sketch tools: trim cuts a line back to where it crosses another")
                // fillet: a 100 x 50 rectangle's corner rounded 10 mm: tangent, solved, the arc's radius held
                var f = Sketch()
                _ = f.addRectangle(SIMD2(0, 0), SIMD2(0.1, 0.05))
                let corner = f.points.first { abs($0.x - 0.1) < 1e-12 && abs($0.y - 0.05) < 1e-12 }!.id
                let arc = f.fillet(at: corner, radius: 0.01)
                let rf = f.solve()
                let ac = arc.flatMap { f.curve($0) }
                line(rf.converged && ac != nil && abs(f.radius(ac!) - 0.01) < 1e-9 && simd_length(f.P(ac!.p[0]) - SIMD2(0.09, 0.04)) < 1e-9,
                     "sketch tools: a fillet rounds a corner, tangent, radius 10 mm about (90, 40) mm")
                // a fillet keeps the part's sizes: a 100 x 50 rectangle (fixed corner, both sizes given) rounded 10 mm at the
                // top right stays 100 x 50 (the corner lives on as a virtual sharp) and stays fully defined
                var v = Sketch()
                let vl = v.addRectangle(SIMD2(0, 0), SIMD2(0.1, 0.05))
                if let i = v.points.firstIndex(where: { $0.id == v.curve(vl[0])!.p[0] }) { v.points[i].fixed = true }
                v.constrain("length", [vl[0]], value: 0.1); v.constrain("length", [vl[1]], value: 0.05)
                _ = v.solve()
                let vc = v.curve(vl[1])!.p[1]
                _ = v.fillet(at: vc, radius: 0.01)
                let rv = v.solve()
                let top = v.curve(vl[2])!
                line(rv.converged && rv.dof == 0 && abs(v.P(vc).y - 0.05) < 1e-9 && abs(v.P(top.p[0]).y - 0.05) < 1e-9 && abs(v.P(top.p[0]).x - 0.09) < 1e-9,
                     String(format: "sketch tools: a fillet keeps the sizes (corner kept at %.1f mm high as a virtual sharp; %d degrees of freedom)", v.P(vc).y * 1000, rv.dof))
                // offset: that rectangle 5 mm outward: the copy spans 110 x 60 mm
                var o = Sketch()
                let rl = o.addRectangle(SIMD2(0, 0), SIMD2(0.1, 0.05))
                let made = o.offset(rl, by: 0.005)
                let pts = Set(made.flatMap { o.curve($0)!.p }).map { o.P($0) }
                let lo = pts.reduce(SIMD2<Double>(1, 1)) { simd_min($0, $1) }, hi = pts.reduce(SIMD2<Double>(-1, -1)) { simd_max($0, $1) }
                line(made.count == 4 && simd_length(lo - SIMD2(-0.005, -0.005)) < 1e-9 && simd_length(hi - SIMD2(0.105, 0.055)) < 1e-9,
                     String(format: "sketch tools: offset 5 mm outward makes a 110 x 60 mm loop (%.1f x %.1f mm)", (hi - lo).x * 1000, (hi - lo).y * 1000))
                // mirror: a slanted line mirrored in the y axis lands symmetric, and stays so after solving
                var m = Sketch()
                let axis = m.addLine(m.addPoint(0, -0.1), m.addPoint(0, 0.1), construction: true)
                let sl = m.addLine(m.addPoint(0.02, 0), m.addPoint(0.06, 0.03))
                let mm = m.mirror([sl], in: axis)
                _ = m.solve()
                let mc = m.curve(mm.first ?? "")
                line(mc != nil && simd_length(m.P(mc!.p[1]) - SIMD2(-0.06, 0.03)) < 1e-9, "sketch tools: mirror copies a line across the axis, held symmetric")
                // patterns: 4 holes in a row 20 mm apart; 6 holes round a centre
                var pt = Sketch()
                let hole = pt.addCircle(centre: pt.addPoint(0, 0), r: 0.003)
                let row = pt.patternLinear([hole], count: 4, step: SIMD2(0.02, 0))
                let ring = pt.patternCircular([hole], count: 6, centre: SIMD2(0, -0.05), total: 2 * .pi)
                let lastRow = pt.P(pt.curve(row.last!)!.p[0])
                line(row.count == 3 && ring.count == 5 && abs(lastRow.x - 0.06) < 1e-12, "sketch tools: a linear pattern (4 in a row, 20 mm apart) and a circular one (6 round a centre)")
            }
            // drawings in: a DXF (a closed polyline with one bulged side, in millimetres, and a circle) and an SVG
            do {
                let dxf = "0\nSECTION\n2\nHEADER\n9\n$INSUNITS\n70\n4\n0\nENDSEC\n0\nSECTION\n2\nENTITIES\n0\nLWPOLYLINE\n90\n4\n70\n1\n10\n0\n20\n0\n10\n100\n20\n0\n42\n1\n10\n100\n20\n50\n10\n0\n20\n50\n0\nCIRCLE\n10\n30\n20\n25\n40\n10\n0\nENDSEC\n0\nEOF\n"
                let d = DrawingImport.dxf(dxf)
                let segs = d?.segments ?? []
                let reachX = segs.flatMap { s in (0...16).map { arcPoint(s.0, s.1, s.2, Double($0) / 16).x } }.max() ?? 0
                line(d != nil && d!.curves.count == 5 && abs(reachX - 0.125) < 1e-6,
                     String(format: "drawings in: a DXF outline with a bulged side (a half circle out to x = 125 mm: %.3f) and a hole", reachX * 1000))
                let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='100mm' height='50mm' viewBox='0 0 100 50'><rect x='0' y='0' width='100' height='50'/><circle cx='70' cy='25' r='10'/><path d='M10 10 L30 10 A10 10 0 0 1 30 30 L10 30 Z'/></svg>"
                let v = DrawingImport.svg(svg.data(using: .utf8)!)
                let circ = v?.curves.first { $0.kind == "circle" }
                line(v != nil && circ != nil && abs(circ!.r - 0.01) < 1e-9 && abs(v!.P(circ!.p[0]).y + 0.025) < 1e-9,
                     "drawings in: an SVG in millimetres (viewBox), y turned up: a rectangle, a 10 mm circle at (70, -25) mm, a path with an arc")
            }
            // the shape: a 100 x 60 mm plate with a 20 mm hole, extruded 10 mm: the GPU sees through the hole and not beside it
            var pl = Sketch()
            let r0 = pl.addPoint(-0.05, -0.03), r1 = pl.addPoint(0.05, -0.03), r2 = pl.addPoint(0.05, 0.03), r3 = pl.addPoint(-0.05, 0.03)
            pl.addLine(r0, r1); pl.addLine(r1, r2); pl.addLine(r2, r3); pl.addLine(r3, r0)
            pl.addCircle(centre: pl.addPoint(0.02, 0), r: 0.01)
            pl.addLine(pl.addPoint(0.06, 0.05), pl.addPoint(0.08, 0.05))       // a stray open stroke: left out
            var plate = P("extrude") { $0.sketch = pl; $0.extrude = ExtrudeSpec(); $0.extrude?.mode = "one"; $0.extrude?.d1 = 0.01; $0.round = 0 }
            plate.fitToSketch()
            check("extrude from a sketch: the plate's face (one side: 0 to 10 mm)", [plate], along(-Z, SIMD3(-0.02, 0, 0)), point: SIMD3(-0.02, 0, 0))
            check("extrude from a sketch: its far face at 10 mm", [plate], along(Z, SIMD3(-0.02, 0, 0)), point: SIMD3(-0.02, 0, 0.01))
            check("extrude from a sketch: the hole's wall, from inside the hole", [plate], (SIMD3(0.02, 0, 0.005), SIMD3(1, 0, 0)), point: SIMD3(0.03, 0, 0.005))
            check("extrude from a sketch: nothing through the hole's middle", [plate], along(Z, SIMD3(0.02, 0, 0)), none: true)
            // a taper of 20 degrees narrows the far end: at 10 mm out, the side is in by 10 tan 20 = 3.64 mm
            var tp = plate; tp.extrude?.taper = 20
            check("extrude: a 20 degree taper draws the side in with height", [tp], along(X, SIMD3(0, 0, 0.0099)), point: SIMD3(0.05 - 0.0099 * tan(20 * .pi / 180), 0, 0.0099))
            // sweep: a 10 mm pipe along a straight 200 mm path on x: its top 10 mm up, its open end capped flat at x = 200 mm
            var path = Sketch(); path.addLine(path.addPoint(0, 0), path.addPoint(0.2, 0))
            var prof = Sketch(); prof.addCircle(centre: prof.addPoint(0, 0), r: 0.01)
            var pipe = P("sweep") { $0.sketch = prof; $0.sketch2 = path }
            pipe.fitToSketch()
            check("sweep: a pipe's top along its path", [pipe], along(Z, SIMD3(0.1, 0, 0)), point: SIMD3(0.1, 0, 0.01))
            check("sweep: its side", [pipe], along(Y, SIMD3(0.1, 0, 0)), point: SIMD3(0.1, 0.01, 0))
            check("sweep: its open end capped flat", [pipe], along(X, SIMD3(0, 0.004, 0.003)), point: SIMD3(0.2, 0.004, 0.003))
            // a closed square path (a frame): no caps anywhere, the profile all round
            var sq = Sketch(); _ = sq.addRectangle(SIMD2(-0.1, -0.1), SIMD2(0.1, 0.1))
            var bar = Sketch(); _ = bar.addRectangle(SIMD2(-0.01, -0.005), SIMD2(0.01, 0.005))
            var frame = P("sweep") { $0.sketch = bar; $0.sketch2 = sq }
            frame.fitToSketch()
            check("sweep round a closed square: the frame's outer edge 10 mm past the path", [frame], along(X, SIMD3(0, 0, 0)), point: SIMD3(0.11, 0, 0))
            check("sweep round a closed square: its top 5 mm up", [frame], along(Z, SIMD3(0.1, 0, 0)), point: SIMD3(0.1, 0, 0.005))
            check("sweep round a closed square: nothing in the middle", [frame], along(-Z, SIMD3(0, 0, 0)), none: true)
            check("sweep round a closed square: nothing runs on past a corner", [frame], along(Z, SIMD3(0.14, 0.1, 0)), none: true)
            check("sweep round a closed square: the corner turns round (10 mm out on the diagonal)", [frame], (SIMD3(0.2, 0.2, 0.001), simd_normalize(SIMD3(-1, -1, 0))), point: SIMD3(0.1 + 0.01 / 2.0.squareRoot(), 0.1 + 0.01 / 2.0.squareRoot(), 0.001))
            // loft: a 100 mm square (z 0) into a 40 mm circle (z 80 mm): half way up, the side at 35 mm (the blend's middle)
            var lf = P("loft") {
                var b = Sketch(); _ = b.addRectangle(SIMD2(-0.05, -0.05), SIMD2(0.05, 0.05)); $0.sketch = b
                var t = Sketch(); t.addCircle(centre: t.addPoint(0, 0), r: 0.02); $0.sketch2 = t
                var e = ExtrudeSpec(); e.mode = "one"; e.d1 = 0.08; $0.extrude = e; $0.round = 0
            }
            lf.fitToSketch()
            check("loft: square to circle, half way up the side is half way between (35 mm)", [lf], along(X, SIMD3(0, 0, 0.04)), point: SIMD3(0.035, 0, 0.04))
            check("loft: its top is the circle", [lf], along(Z, SIMD3(0.015, 0, 0)), point: SIMD3(0.015, 0, 0.08))
            check("loft: its foot is the square (a corner, from below)", [lf], along(-Z, SIMD3(0.045, 0.045, 0)), point: SIMD3(0.045, 0.045, 0))
            // half a turn: a ring of rectangle 20..30 mm x 20 mm revolved 180 degrees lies only on +z
            var rg = Sketch()
            let g0 = rg.addPoint(0.02, -0.01), g1 = rg.addPoint(0.03, -0.01), g2 = rg.addPoint(0.03, 0.01), g3 = rg.addPoint(0.02, 0.01)
            rg.addLine(g0, g1); rg.addLine(g1, g2); rg.addLine(g2, g3); rg.addLine(g3, g0)
            var ring = P("revolve") { $0.sketch = rg; $0.extrude = ExtrudeSpec(); $0.extrude?.angle = 180 }
            ring.fitToSketch()
            check("revolve 180 degrees: the ring on +z", [ring], along(-Y, SIMD3(0, 0, 0.025)), point: SIMD3(0, -0.01, 0.025))
            check("revolve 180 degrees: its cut face at z = 0", [ring], along(SIMD3(0, 0, 1), SIMD3(0.025, 0, 0)), point: SIMD3(0.025, 0, 0))
            check("revolve 180 degrees: nothing on -z", [ring], along(-Y, SIMD3(0, 0, -0.025)), none: true)
        }
        // ---------------------------------------------------------------- the CSG tree (groups inside groups)
        do {
            func G(_ id: String, _ parent: String = "", op: String = "add", blend: Double = 0, hidden: Bool = false) -> CSGGroup {
                var g = CSGGroup(name: id, parent: parent); g.id = id; g.op = op; g.blend = blend; g.hidden = hidden; return g
            }
            func tree(_ name: String, _ groups: [CSGGroup], _ parts: [Part], _ ray: (SIMD3<Double>, SIMD3<Double>), point: SIMD3<Double>? = nil, none: Bool = false) {
                state.doc.groups = groups
                check(name, parts, ray, point: point, none: none)
                state.doc.groups = []
            }
            // (A - B) + (C - D): D, a ball over the gap between two boxes, cuts C's top but never A's
            let abcd = [G("O"), G("AB", "O"), G("CD", "O")]
            let A = P("box") { $0.size = [0.4, 0.4, 0.4]; $0.pos = [-0.5, 0, 0]; $0.parent = "AB" }
            let B = P("sphere") { $0.op = "subtract"; $0.size = [0.15, 0.15, 0.15]; $0.pos = [-0.9, 0.4, 0]; $0.parent = "AB" }
            let C = P("box") { $0.size = [0.4, 0.4, 0.4]; $0.pos = [0.5, 0, 0]; $0.parent = "CD" }
            let D = P("sphere") { $0.op = "subtract"; $0.size = [0.3, 0.3, 0.3]; $0.pos = [0, 0.4, 0]; $0.parent = "CD" }
            tree("tree: (A - B) + (C - D): D leaves A's top whole", abcd, [A, B, C, D], along(Y, SIMD3(-0.2, 0, 0)), point: SIMD3(-0.2, 0.4, 0))
            tree("tree: (A - B) + (C - D): D cuts C's top", abcd, [A, B, C, D], along(Y, SIMD3(0.2, 0, 0)), point: SIMD3(0.2, 0.4 - (0.09 - 0.04).squareRoot(), 0))
            // a whole group subtracted: two balls cut out of a box together
            let cut = [G("O"), G("cut", "O", op: "subtract")]
            let box = P("box") { $0.size = [0.5, 0.5, 0.5]; $0.parent = "O" }
            let s1 = P("sphere") { $0.size = [0.2, 0.2, 0.2]; $0.pos = [-0.2, 0.5, 0]; $0.parent = "cut" }
            let s2 = P("sphere") { $0.size = [0.2, 0.2, 0.2]; $0.pos = [0.2, 0.5, 0]; $0.parent = "cut" }
            tree("tree: a subtracted group cuts with all its parts (first ball)", cut, [box, s1, s2], along(Y, SIMD3(-0.2, 0, 0)), point: SIMD3(-0.2, 0.3, 0))
            tree("tree: a subtracted group cuts with all its parts (second ball)", cut, [box, s1, s2], along(Y, SIMD3(0.2, 0, 0)), point: SIMD3(0.2, 0.3, 0))
            // an intersected group: a big box kept only inside a ball
            let inter = [G("O"), G("keep", "O", op: "intersect")]
            let big = P("box") { $0.size = [1, 1, 1]; $0.parent = "O" }
            let ball = P("sphere") { $0.size = [0.4, 0.4, 0.4]; $0.parent = "keep" }
            tree("tree: an intersected group keeps only what is inside it", inter, [big, ball], along(X), point: SIMD3(0.4, 0, 0))
            // two groups in one object, the second blending into the first: the same seam as two blended balls
            let kb = 0.1, yk2 = ((0.5 + kb) * (0.5 + kb) - 0.25).squareRoot()
            let blendTree = [G("O"), G("L", "O"), G("R", "O", blend: kb)]
            tree("tree: a group blends into the group before it", blendTree,
                 [P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [-0.5, 0, 0]; $0.parent = "L" }, P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [0.5, 0, 0]; $0.parent = "R" }],
                 along(Y), point: SIMD3(0, yk2, 0))
            // sixteen levels deep
            var deep: [CSGGroup] = [G("d0")]
            for k in 1..<maxTreeDepth { deep.append(G("d\(k)", "d\(k - 1)")) }
            tree("tree: a part 16 groups deep", deep, [P("sphere") { $0.size = [0.3, 0.3, 0.3]; $0.parent = "d\(maxTreeDepth - 1)" }], along(Y), point: SIMD3(0, 0.3, 0))
            tree("tree: a hidden group hides all inside it", [G("O"), G("h", "O", hidden: true)],
                 [P("sphere") { $0.size = [0.3, 0.3, 0.3]; $0.parent = "h" }], along(Y), none: true)
            // the part grid and group skipping against the plain walk: a nested scene with cut and kept groups, 40 rays
            var gs: [CSGGroup] = [G("slab")]
            var ps: [Part] = [P("box") { $0.size = [40, 0.2, 40]; $0.pos = [0, -0.4, 0]; $0.parent = "slab" }]
            var rng = SystemRandomNumberGenerator()
            func r(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &rng) }
            for o in 0..<6 {
                gs.append(G("o\(o)")); gs.append(G("o\(o)a", "o\(o)")); gs.append(G("o\(o)c", "o\(o)", op: o % 2 == 0 ? "subtract" : "intersect"))
                let c = SIMD3(r(-2.5, 2.5), r(0.2, 1), r(-2.5, 2.5))
                for k in 0..<3 { ps.append(P(k == 0 ? "box" : "sphere") { p in p.size = [0.3, 0.25, 0.2]; p.pos = [c.x + r(-0.3, 0.3), c.y, c.z + r(-0.3, 0.3)]; p.blend = 0.05; p.parent = "o\(o)a" }) }
                ps.append(P("sphere") { p in p.size = [o % 2 == 0 ? 0.2 : 0.45, 0.2, 0.2].map { $0 }; p.size = [p.size[0], p.size[0], p.size[0]]; p.pos = [c.x, c.y + 0.2, c.z]; p.parent = "o\(o)c" })
            }
            state.doc.groups = gs; state.doc.parts = ps
            var worst = 0.0, misses = 0
            for _ in 0..<40 {
                let ro = SIMD3<Double>(r(-4, 4), r(2, 4), r(3, 6)), rd = simd_normalize(SIMD3<Double>(r(-2.5, 2.5), r(0, 1), r(-2.5, 2.5)) - ro)
                renderer.partGridEnabled = true; state.touch()
                let a = renderer.pick(ro: ro, rd: rd)
                renderer.partGridEnabled = false; state.touch()
                let b = renderer.pick(ro: ro, rd: rd)
                if a.kind != b.kind || a.index != b.index { misses += 1; continue }
                if let pa = a.point, let pb = b.point { worst = max(worst, simd_length(pa - pb)) }
            }
            renderer.partGridEnabled = true; state.touch(); state.doc.groups = []
            let ok = misses == 0 && worst < 2e-3
            allOK = allOK && ok
            lines.append(String(format: "%@ tree + part grid: 40 rays through 6 objects with cut and kept groups, grid on vs off: %d disagree, worst %.5f", ok ? "ok  " : "FAIL", misses, worst))
        }
        // ---------------------------------------------------------------- meshes
        // Meshes made in memory, baked here (not from the cache), then the same ray checks as the shapes above.
        if let dev = renderer.device as MTLDevice? {
            func bakeT(_ tris: [SIMD3<Float>], _ res: Int, _ id: String) -> MeshVolume? {
                let key = MeshVolume.cacheKey(file: "selftest:" + id, resolution: res)
                guard let v = try? MeshBaker.bake(tris: tris, resolution: res, key: key, device: dev, progress: { _, _ in }) else { return nil }
                state.meshes.insert(v, for: id)
                return v
            }
            let t0 = Date()
            let sphere = TestMesh.sphere(radius: 0.5, levels: 4)
            let vs = bakeT(sphere, 256, "sph"), vf = bakeT(stride(from: 0, to: sphere.count, by: 3).flatMap { [sphere[$0], sphere[$0 + 2], sphere[$0 + 1]] }, 256, "flip")
            let vb = bakeT(TestMesh.box([0.5, 0.2, 0.3]), 256, "box"), vo = bakeT(TestMesh.box([0.4, 0.3, 0.2], missing: 3), 256, "open")
            lines.append(String(format: "     (4 test meshes baked in %.2f s)", Date().timeIntervalSince(t0)))
            if let vs, let vf, let vb, let vo {
                state.doc.meshes = [MeshRef(id: "sph", name: "sphere", file: "", resolution: 256), MeshRef(id: "flip", name: "inside-out sphere", file: "", resolution: 256),
                                    MeshRef(id: "box", name: "box", file: "", resolution: 256), MeshRef(id: "open", name: "open box", file: "", resolution: 256)]
                func M(_ id: String, _ v: MeshVolume, _ edit: (inout Part) -> Void = { _ in }) -> Part {
                    P("mesh") { $0.mesh = id; $0.size = [Double(v.grid.half.x), Double(v.grid.half.y), Double(v.grid.half.z)]; edit(&$0) }
                }
                // the stored numbers themselves, against the true distance to a sphere of radius 0.5 (the triangles sit up
                // to 3e-4 inside it), at every point of every kept brick that is within the band
                do {
                    let g = vs.grid, B = g.bricks
                    let ix = vs.index.contents().bindMemory(to: UInt32.self, capacity: Int(B.x * B.y * B.z))
                    var worst = 0.0, n = 0
                    // through the lookup the shader uses (MeshVolume.sample: the bricks are stored at levels, Adaptive.swift)
                    for b in 0..<Int(B.x * B.y * B.z) where ix[b] != 0 {
                        let bc = SIMD3<Float>(Float(b % Int(B.x)), Float((b / Int(B.x)) % Int(B.y)), Float(b / Int(B.x * B.y))) * 8
                        for l in 0..<729 {
                            let q = bc + SIMD3(Float(l % 9), Float((l / 9) % 9), Float(l / 81)) * 0.999 + 0.0005   // inside this brick
                            let p = g.gridMin + q * g.cell
                            let want = Double(simd_length(p)) - 0.5, got = Double(vs.sample(q)) * Double(g.cell)
                            if abs(want) < Double(MeshBaker.band * g.cell) { worst = max(worst, abs(got - want)); n += 1 }
                        }
                    }
                    let ok = worst < 1.5e-3 && n > 1000
                    allOK = allOK && ok
                    lines.append(String(format: "%@ mesh bake: %d stored points near a sphere, worst error %.5f  want < 0.0015", ok ? "ok  " : "FAIL", n, worst))
                }
                check("mesh: sphere +x", [M("sph", vs)], along(X), point: SIMD3(0.5, 0, 0))
                check("mesh: sphere scaled x2", [M("sph", vs) { $0.size = $0.size.map { $0 * 2 } }], along(Y), point: SIMD3(0, 1, 0))
                check("mesh: inside-out triangles still solid", [M("flip", vf)], along(Z), point: SIMD3(0, 0, 0.5))
                check("mesh: grow 0.05", [M("sph", vs) { $0.round = 0.05 }], along(X), point: SIMD3(0.55, 0, 0))
                check("mesh: open box (a face missing) still solid", [M("open", vo)], along(X), point: SIMD3(0.4, 0, 0))
                do {   // a box mesh turned (30, 45, 60), against the same slab test as the box shape
                    let part = M("box", vb) { $0.rot = [30, 45, 60]; $0.pos = [0.1, 0.2, -0.15] }
                    let d2r = Double.pi / 180
                    let R = simd_double3x3(simd_quatd(angle: 30 * d2r, axis: SIMD3(1, 0, 0))) * simd_double3x3(simd_quatd(angle: 45 * d2r, axis: SIMD3(0, 1, 0)))
                        * simd_double3x3(simd_quatd(angle: 60 * d2r, axis: SIMD3(0, 0, 1)))
                    let ro = SIMD3<Double>(1.7, 1.3, 2.1), rd = simd_normalize(SIMD3<Double>(-1.6, -1.05, -2.3))
                    let lro = R.transpose * (ro - SIMD3(0.1, 0.2, -0.15)), lrd = R.transpose * rd
                    var t0 = -Double.infinity, t1 = Double.infinity
                    let hs = [0.5, 0.2, 0.3]
                    for a in 0..<3 {
                        let ta = (-hs[a] - lro[a]) / lrd[a], tb = (hs[a] - lro[a]) / lrd[a]
                        t0 = max(t0, min(ta, tb)); t1 = min(t1, max(ta, tb))
                    }
                    check("mesh: box turned (30,45,60) vs slab test", [part], (ro, rd), point: ro + rd * t0)
                }
                check("mesh: a slab cuts it clean", [M("sph", vs), P("box") { $0.op = "subtract"; $0.size = [1, 0.5, 1]; $0.pos = [0, 0.7, 0] }],
                      along(Y), point: SIMD3(0, 0.2, 0), index: 1)
                let yb2 = (0.36 - 0.16).squareRoot()
                check("mesh: blends with a sphere in its object", [M("sph", vs) { $0.pos = [-0.4, 0, 0]; $0.group = "a" },
                                                                   P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [0.4, 0, 0]; $0.blend = 0.1; $0.group = "a" }],
                      along(Y), point: SIMD3(0, yb2, 0))
                // parts: an inside-out open box with a rod standing up through its open top. Each part is its own solid, so
                // the rod stays solid above the box (one winding number over both parts at once lost it near the opening).
                do {
                    let ob = TestMesh.box([0.4, 0.3, 0.2], missing: 3)
                    let flipped = stride(from: 0, to: ob.count, by: 3).flatMap { [ob[$0], ob[$0 + 2], ob[$0 + 1]] }
                    let rod = TestMesh.box([0.05, 0.5, 0.05]).map { $0 + SIMD3<Float>(0, 0.3, 0) }
                    let key = MeshVolume.cacheKey(file: "selftest:parts", resolution: 256)
                    if let vp = try? MeshBaker.bake(parts: [flipped, rod], resolution: 256, key: key, device: dev, progress: { _, _ in }) {
                        state.meshes.insert(vp, for: "parts")
                        state.doc.meshes.append(MeshRef(id: "parts", name: "box and rod", file: "", resolution: 256))
                        // the part's box = the mesh's box (x ±0.4, y -0.3..0.8, z ±0.2), centred at the origin: y shifts by 0.25
                        check("mesh parts: the rod's top above an open box", [M("parts", vp)], along(SIMD3(0, -1, 0)), point: SIMD3(0, 0.55, 0))
                        check("mesh parts: the rod's side above the box", [M("parts", vp)], along(X, SIMD3(0, 0.4, 0)), point: SIMD3(0.05, 0.4, 0))
                    } else { allOK = false; lines.append("FAIL mesh parts bake") }
                }
                check("mesh: no blend across objects", [M("sph", vs) { $0.pos = [-0.4, 0, 0]; $0.group = "a" },
                                                         P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.pos = [0.4, 0, 0]; $0.blend = 0.1; $0.group = "b" }],
                      along(Y), point: SIMD3(0, (0.25 - 0.16).squareRoot(), 0))
                // the cache file: written and read back, byte for byte
                let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-selftest.sdf")
                var same = false
                if (try? vs.write(to: tmp)) != nil, let back = MeshVolume.read(tmp, key: vs.key, device: dev) {
                    same = back.grid == vs.grid && back.brickCount == vs.brickCount
                        && memcmp(back.index.contents(), vs.index.contents(), vs.index.length) == 0
                        && memcmp(back.coarse.contents(), vs.coarse.contents(), vs.coarse.length) == 0
                        && back.bricks.length >= vs.bricks.length && memcmp(back.bricks.contents(), vs.bricks.contents(), vs.bricks.length) == 0
                }
                try? FileManager.default.removeItem(at: tmp)
                allOK = allOK && same
                lines.append("\(same ? "ok  " : "FAIL") mesh cache file: written and read back identical")
                state.doc.meshes = []
            } else { allOK = false; lines.append("FAIL mesh bake failed") }
            // the readers: one box written five ways comes back as 12 triangles with the same corners
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-mesh-readers")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let bx = TestMesh.box([0.5, 0.25, 0.125])
            var stlB = Data(count: 80); var n32 = UInt32(12); stlB.append(Data(bytes: &n32, count: 4))
            for t in 0..<12 { stlB.append(Data(count: 12)); for k in 0..<3 { var c = bx[3 * t + k]; stlB.append(Data(bytes: &c, count: 12)) }; stlB.append(Data(count: 2)) }
            var stlA = "solid t\n", objT = "", plyA = "ply\nformat ascii 1.0\nelement vertex 36\nproperty float x\nproperty float y\nproperty float z\nelement face 12\nproperty list uchar int vertex_indices\nend_header\n"
            for t in 0..<12 {
                stlA += "facet normal 0 0 0\nouter loop\n" + (0..<3).map { "vertex \(bx[3 * t + $0].x) \(bx[3 * t + $0].y) \(bx[3 * t + $0].z)\n" }.joined() + "endloop\nendfacet\n"
            }
            for c in bx { objT += "v \(c.x) \(c.y) \(c.z)\n"; plyA += "\(c.x) \(c.y) \(c.z)\n" }
            for t in 0..<12 { objT += "f \(3 * t + 1)/1/1 \(3 * t + 2)//2 \(3 * t + 3)\n"; plyA += "3 \(3 * t) \(3 * t + 1) \(3 * t + 2)\n" }
            var plyB = Data("ply\nformat binary_little_endian 1.0\nelement vertex 36\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nelement face 12\nproperty list uchar uint vertex_indices\nend_header\n".utf8)
            for c in bx { var q = c; plyB.append(Data(bytes: &q, count: 12)); plyB.append(Data([200])) }
            for t in 0..<12 { plyB.append(Data([3])); for k in 0..<3 { var i = UInt32(3 * t + k); plyB.append(Data(bytes: &i, count: 4)) } }
            let files: [(String, Data)] = [("b.stl", stlB), ("a.stl", Data(stlA.utf8)), ("q.obj", Data(objT.utf8)), ("a.ply", Data(plyA.utf8)), ("b.ply", plyB)]
            var readOK = true, report: [String] = []
            for (name, data) in files {
                let u = dir.appendingPathComponent(name)
                try? data.write(to: u)
                let t = (try? MeshFile.load(u)) ?? []
                let good = t.count == 36 && zip(t, bx).allSatisfy { simd_length($0 - $1) < 1e-5 }
                readOK = readOK && good
                report.append("\(name) \(t.count / 3)")
            }
            try? FileManager.default.removeItem(at: dir)
            allOK = allOK && readOK
            lines.append("\(readOK ? "ok  " : "FAIL") mesh readers: binary STL, text STL, OBJ, text PLY, binary PLY (\(report.joined(separator: ", ")))")
        }
        // the part grid: a scene big enough to use it (blends, a cut, an object clipped by an intersect, a huge slab), forty
        // rays cast with the grid on and with it off must land on the same points
        do {
            var ps: [Part] = [P("box") { $0.size = [60, 0.2, 60]; $0.pos = [0, -0.4, 0]; $0.group = "slab" }]
            var rng = SystemRandomNumberGenerator()
            func r(_ a: Double, _ b: Double) -> Double { Double.random(in: a...b, using: &rng) }
            for k in 0..<18 {
                ps.append(P(k % 3 == 0 ? "box" : "sphere") { p in
                    p.size = [0.25, 0.2, 0.15].map { $0 * (0.6 + 0.6 * Double(k % 4) / 3) }
                    p.pos = [r(-2.5, 2.5), r(0, 1.2), r(-2.5, 2.5)]; p.rot = [r(0, 90), r(0, 90), 0]
                    p.blend = k % 2 == 0 ? 0.08 : 0; p.group = "g\(k / 3)"
                })
            }
            ps.append(P("sphere") { $0.op = "subtract"; $0.size = [0.3, 0.3, 0.3]; $0.pos = ps[2].pos; $0.group = ps[2].group })
            ps.append(P("box") { $0.op = "intersect"; $0.size = [0.18, 2, 0.18]; $0.pos = ps[4].pos; $0.group = ps[4].group })
            state.doc.parts = ps
            var worst = 0.0, misses = 0
            for k in 0..<40 {
                let ro = SIMD3<Double>(r(-4, 4), r(2, 4), r(3, 6)), target = SIMD3<Double>(r(-2.5, 2.5), r(0, 1), r(-2.5, 2.5))
                let rd = simd_normalize(target - ro)
                renderer.partGridEnabled = true; state.touch()
                let a = renderer.pick(ro: ro, rd: rd)
                renderer.partGridEnabled = false; state.touch()
                let b = renderer.pick(ro: ro, rd: rd)
                if a.kind != b.kind || a.index != b.index { misses += 1; continue }
                if let pa = a.point, let pb = b.point { worst = max(worst, simd_length(pa - pb)) }
                _ = k
            }
            renderer.partGridEnabled = true; state.touch()
            let ok = misses == 0 && worst < 2e-3
            allOK = allOK && ok
            lines.append(String(format: "%@ part grid: 40 rays through 21 parts, grid on vs off: %d disagree, worst %.5f  want 0, < 0.002", ok ? "ok  " : "FAIL", misses, worst))
        }
        // ---------------------------------------------------------------- the fabric (Model.swift FabricSpec, Shaders.metal fabricDist)
        do {
            // (1) the height maths on the CPU, for every surface with a dent: the written slope matches finite differences,
            // and the shader's safety bounds hold (the steepest slope and the sharpest bend found stay under G and K)
            var rng = SystemRandomNumberGenerator()
            for wave in ["swell", "eggcrate", "ripples"] {
                var f = FabricSpec(); f.wave = wave; f.amp = 0.1; f.length = 0.9; f.angle = 33; f.sag = 0.06; f.sagRadius = 0.3; f.sagAt = [0.2, -0.1]
                let sh = fabricShape(f, halfThick: 0.008)
                var gradErr = 0.0, slope = 0.0, bend = 0.0
                let e = 1e-4
                for _ in 0..<3000 {
                    let x = Double.random(in: -1.5...1.5, using: &rng), z = Double.random(in: -1.5...1.5, using: &rng)
                    let c = fabricHeight(f, x, z)
                    let fx = (fabricHeight(f, x + e, z).h - fabricHeight(f, x - e, z).h) / (2 * e)
                    let fz = (fabricHeight(f, x, z + e).h - fabricHeight(f, x, z - e).h) / (2 * e)
                    gradErr = max(gradErr, abs(fx - c.gx), abs(fz - c.gz))
                    slope = max(slope, (c.gx * c.gx + c.gz * c.gz).squareRoot())
                    let hxx = (fabricHeight(f, x + e, z).h - 2 * c.h + fabricHeight(f, x - e, z).h) / (e * e)
                    let hzz = (fabricHeight(f, x, z + e).h - 2 * c.h + fabricHeight(f, x, z - e).h) / (e * e)
                    let hxz = (fabricHeight(f, x + e, z + e).h - fabricHeight(f, x + e, z - e).h - fabricHeight(f, x - e, z + e).h + fabricHeight(f, x - e, z - e).h) / (4 * e * e)
                    let m = (hxx + hzz) / 2, r = (((hxx - hzz) / 2) * ((hxx - hzz) / 2) + hxz * hxz).squareRoot()
                    bend = max(bend, abs(m) + r)
                }
                let ok = gradErr < 1e-5 && slope <= sh.G && bend <= sh.K
                allOK = allOK && ok
                lines.append(String(format: "%@ fabric %@ + dent: slope vs finite differences off by %.1e (want < 1e-5); steepest %.3f <= G %.3f; sharpest bend %.2f <= K %.2f",
                                    ok ? "ok  " : "FAIL", wave, gradErr, slope, sh.G, bend, sh.K))
            }
            // (2) the shader against the CPU: straight down onto tile centres, each tile's top is its centre's height plus
            // its half thickness measured upright on the slope (ht x L)
            func fab(_ edit: (inout FabricSpec) -> Void) -> Part {
                P("fabric") { p in var f = FabricSpec(); edit(&f); p.fabric = f; p.size = [1.0, 0.008, 1.0] }
            }
            var f = FabricSpec(); f.wave = "swell"; f.amp = 0.08; f.length = 1.1; f.angle = 20; f.sag = 0.05; f.sagRadius = 0.3; f.sagAt = [0.1, 0.1]
            let sheet = fab { $0 = f }
            for (i, j) in [(0, 0), (3, -2), (-4, 5), (1, 1), (7, 7), (-9, -3)] {
                let cx = Double(i) * f.pitch, cz = Double(j) * f.pitch, c = fabricHeight(f, cx, cz)
                let top = c.h + 0.008 * (1 + c.gx * c.gx + c.gz * c.gz).squareRoot()
                check("fabric: tile (\(i), \(j)) top, shader vs CPU", [sheet], along(Y, SIMD3(cx, top, cz)), point: SIMD3(cx, top, cz))
            }
            // several dents (one per ball): the shader reads the extra ones from rows after the block's fixed five
            var fm = f; fm.dents = [[-0.4, 0.3, 0.06, 0.25], [0.5, -0.5, 0.04, 0.2]]; fm.dentParts = ["a", "b"]
            let sheetM = fab { $0 = fm }
            for (i, j) in [(-4, 3), (5, -5), (-3, 2)] {
                let cx = Double(i) * fm.pitch, cz = Double(j) * fm.pitch, c = fabricHeight(fm, cx, cz)
                let top = c.h + 0.008 * (1 + c.gx * c.gx + c.gz * c.gz).squareRoot()
                check("fabric with 3 dents: tile (\(i), \(j)) top, shader vs CPU", [sheetM], along(Y, SIMD3(cx, top, cz)), point: SIMD3(cx, top, cz))
            }
            let flat = fab { $0.wave = "flat" }
            check("fabric: a ray down the gap between two tiles goes through", [flat], along(Y, SIMD3(0.5 * f.pitch, 0, 0)), none: true)
            check("fabric: a flat tile's top", [flat], along(Y, SIMD3(0.01, 0, 0.02)), point: SIMD3(0.01, 0.008, 0.02))
            let ring = fab { $0.wave = "flat"; $0.hole = 0.5 }
            check("fabric with holes: a ray down a hole goes through", [ring], along(Y, SIMD3(f.pitch, 0, 0)), none: true)
            let hs = f.pitch * (1 - f.gap) / 2
            check("fabric with holes: the ring itself", [ring], along(Y, SIMD3(f.pitch + 0.75 * hs, 0, 0)), point: SIMD3(f.pitch + 0.75 * hs, 0.008, 0))
            check("fabric: past its edge, nothing", [flat], along(Y, SIMD3(1.3, 0, 0)), none: true)
            // (3) resting a ball on it: on a flat sheet it sits on the tiles' tops; in a dent it sinks lower
            let r0 = fabricRestHeight(FabricSpec(), size: [1, 0.008, 1], x: 0, z: 0, radius: 0.3)
            var fd = FabricSpec(); fd.wave = "flat"; fd.sag = 0.05; fd.sagRadius = 0.4
            let r1 = fabricRestHeight(fd, size: [1, 0.008, 1], x: 0, z: 0, radius: 0.3)
            var ff = FabricSpec(); ff.wave = "flat"
            let rf = fabricRestHeight(ff, size: [1, 0.008, 1], x: 0, z: 0, radius: 0.3)
            let rok = abs(rf - 0.308) < 1e-9 && r1 < rf - 0.01 && r0.isFinite
            allOK = allOK && rok
            lines.append(String(format: "%@ fabric: a 0.3 m ball rests at %.4f on a flat sheet (want 0.3080), %.4f in a 5 cm dent (lower)", rok ? "ok  " : "FAIL", rf, r1))
            // (4) the file: a fabric part comes back the same; a fabric without its block gets the defaults
            var fp = Part(type: "fabric"); fp.fabric = f
            let back = try? JSONDecoder().decode(Part.self, from: JSONEncoder().encode(fp))
            let bare = try? JSONDecoder().decode(Part.self, from: Data(#"{"type":"fabric"}"#.utf8))
            let fok = back == fp && bare?.fabric == FabricSpec() && (try? JSONEncoder().encode(Part(type: "sphere")))
                .map { !String(decoding: $0, as: UTF8.self).contains("fabric") } == true
            allOK = allOK && fok
            lines.append("\(fok ? "ok  " : "FAIL") fabric in the file: saved and read back the same; missing block = defaults; other parts carry no fabric key")
            // (5) the weave. On a flat sheet: at a crossing the strand on top has its top at a + ht (a = lift x ht), at the
            // next crossing the other strand is on top, halfway along a strand its top is ht measured upright on its slope
            // (ht sqrt(1 + (a pi / pitch)^2)), and rays go through the openings. The CPU's weaveTop says the same.
            var wf = FabricSpec(); wf.wave = "flat"; wf.pattern = "weave"; wf.pitch = 0.1; wf.gap = 0.3; wf.lift = 1.1; wf.bevel = 0.5
            let wht = 0.008, wa = wf.lift * wht, wk = Double.pi / wf.pitch, wmid = wht * (1 + wa * wa * wk * wk).squareRoot()
            let woven = P("fabric") { p in p.fabric = wf; p.size = [1.0, wht, 1.0] }
            check("weave: at a crossing, the strand on top", [woven], along(Y, SIMD3(0, 0, 0)), point: SIMD3(0, wa + wht, 0))
            check("weave: the next crossing, the other strand on top", [woven], along(Y, SIMD3(0.1, 0, 0)), point: SIMD3(0.1, wa + wht, 0))
            check("weave: halfway along a strand, its top upright on its slope", [woven], along(Y, SIMD3(0.05, 0, 0)), point: SIMD3(0.05, wmid, 0))
            check("weave: a ray down an opening goes through", [woven], along(Y, SIMD3(0.05, 0, 0.05)), none: true)
            let cpuTops = [weaveTop(wf, size: [1, wht, 1], u: 0, v: 0), weaveTop(wf, size: [1, wht, 1], u: 0.1, v: 0),
                           weaveTop(wf, size: [1, wht, 1], u: 0.05, v: 0), weaveTop(wf, size: [1, wht, 1], u: 0.05, v: 0.05)]
            let rw = fabricRestHeight(wf, size: [1, wht, 1], x: 0, z: 0, radius: 0.3)
            let wok = abs((cpuTops[0] ?? 0) - (wa + wht)) < 1e-12 && abs((cpuTops[1] ?? 0) - (wa + wht)) < 1e-12
                && abs((cpuTops[2] ?? 0) - wmid) < 1e-12 && cpuTops[3] == nil && abs(rw - (wa + wht + 0.3)) < 1e-9
            allOK = allOK && wok
            lines.append(String(format: "%@ weave on the CPU: tops %.4f, %.4f, %.4f, an opening; a 0.3 m ball rests at %.4f (want %.4f)",
                                wok ? "ok  " : "FAIL", cpuTops[0] ?? -1, cpuTops[1] ?? -1, cpuTops[2] ?? -1, rw, wa + wht + 0.3))
            // oval strands (Round edges 2) and half-oval (1.5): the same tops at a crossing and halfway along, and the openings
            for bev in [1.5, 2.0] {
                var wo = wf; wo.bevel = bev; wo.gap = 0.667
                let ov = P("fabric") { p in p.fabric = wo; p.size = [1.0, wht, 1.0] }
                check("weave, round edges \(bev): at a crossing", [ov], along(Y, SIMD3(0, 0, 0)), point: SIMD3(0, wa + wht, 0))
                check("weave, round edges \(bev): halfway along a strand", [ov], along(Y, SIMD3(0.05, 0, 0)), point: SIMD3(0.05, wmid, 0))
                check("weave, round edges \(bev): an opening", [ov], along(Y, SIMD3(0.05, 0, 0.05)), none: true)
            }
            // on a swell, coming in along the surface's normal at a crossing: the top is a + ht out along that normal
            var sw = wf; sw.wave = "swell"; sw.amp = 0.08; sw.length = 1.1; sw.angle = 20
            let wovenS = P("fabric") { p in p.fabric = sw; p.size = [1.0, wht, 1.0] }
            for (i, j) in [(0, 0), (3, -2), (-4, 5)] {
                let u = Double(i) * sw.pitch, v = Double(j) * sw.pitch, c = fabricHeight(sw, u, v)
                let nrm = simd_normalize(SIMD3(-c.gx, 1, -c.gz)), top = SIMD3(u, c.h, v) + nrm * (wa + wht)
                check("weave on a swell: crossing (\(i), \(j)), down the normal", [wovenS], (top + nrm * 4, -nrm), point: top)
            }
        }
        // undo compares encoded snapshots: they must be the same bytes every time (they were not, 2026-12-05)
        do {
            state.doc = demoScene()
            state.doc.materials = starterMaterials()
            state.doc.lights = [Light("area", name: "panel", pos: [0, 2.5, 0], power: 100)]
            state.doc.parts.append(Part(type: "fabric"))
            let ok = state.snapshotIsStable()
            allOK = allOK && ok
            lines.append("\(ok ? "ok  " : "FAIL") undo snapshot: the same scene encodes to the same bytes 20 times (17 materials, a light, a fabric)")
        }
        // the SpaceMouse, driven by a virtual SpacePilot (SpaceMouseTests.swift)
        let smh = runSpaceMouseHarness()
        allOK = allOK && smh.ok
        lines += smh.lines
        // the material table: every part's row 6 points at a material whose colour is what the part should look like, and a
        // layer points at its material (absolute rows; a silent error here would just paint the wrong colour)
        do {
            var d = SceneDoc()
            var steel = Mat(); steel.metal = 1
            d.materials = [MaterialDef("A", "#ff0000", Mat(), id: "a"),
                           MaterialDef("B", "#00ff00", steel, layers: [MaterialLayer("a", "edges", threshold: 0.3, softness: 0)], id: "b")]
            d.parts = [P("sphere") { $0.material = "b" }, P("box") { $0.color = "#0000ff" }, P("sphere") { $0.material = "a"; $0.group = "other" },
                       P("box") { $0.material = "gone"; $0.color = "#ffff00" }]
            var out: [SIMD4<Float>] = []
            let rows = packScene(d.parts, library: d.materials, into: &out).rows
            var ok = rows.filter { $0 >= 0 }.count == 4
            for (k, r) in rows.enumerated() where r >= 0 {
                let m = Int(out[k * 8 + 6].x)
                let want = hexToLinear(d.parts[r].material == "gone" ? "#ffff00" : d.look(d.parts[r]).color)
                ok = ok && m >= rows.count * 8 && m + 5 < out.count && simd_distance(SIMD3(out[m].x, out[m].y, out[m].z), want) < 1e-5
            }
            let mb = Int(out[rows.firstIndex { $0 >= 0 && d.parts[$0].material == "b" }! * 8 + 6].x)
            let ls = Int(out[mb + 5].x), lc = Int(out[mb + 5].y)
            ok = ok && out[mb + 1].x == 1 && lc == 1 && ls + 1 < out.count && Int(out[ls].x) == Int(out[rows.firstIndex { $0 >= 0 && d.parts[$0].material == "a" }! * 8 + 6].x)
            allOK = allOK && ok
            lines.append("\(ok ? "ok  " : "FAIL") material table: 4 parts (library, own, library, missing) point at the right colours; a layer at its material")
        }
        // the scene file format: decode a scene written by the web version's format rules, including a bad part
        let json = #"{"format":"chimera-sdf","version":1,"parts":[{"type":"sphere","pos":[0,1,0],"mat":{"rough":0.2,"glass":1}},{"type":"blob"},{"type":"box","size":[1,2,3],"op":"subtract"}]}"#
        if let d = try? JSONDecoder().decode(SceneDoc.self, from: Data(json.utf8)) {
            let ok = d.parts.count == 2 && d.parts[0].mat.glass == 1 && d.parts[0].mat.rough == 0.2 && d.parts[1].op == "subtract" && d.parts[1].size == [1, 2, 3]
            allOK = allOK && ok
            lines.append("\(ok ? "ok  " : "FAIL") scene file: 2 good parts kept, the unknown one dropped, fields read")
        } else { allOK = false; lines.append("FAIL scene file did not decode") }
        // the path tracer, white-furnace style: the world glows 1 everywhere, no floor, no sun
        state.doc.settings.bounces = 16
        func furnace(_ name: String, env: Int32, mat: Mat, color: String, _ lo: Double, _ hi: Double) {
            state.doc.parts = [P("sphere") { $0.size = [0.5, 0.5, 0.5]; $0.mat = mat; $0.color = color }]
            let v = renderer.ptProbe(ro: SIMD3(0, 0, 3), rd: SIMD3(0, 0, -1), samples: 1024) { u in
                u.flags.z = env; u.flags.x = 0; u.powers.x = 0; u.powers.y = 1
            }
            let lum = (v.x + v.y + v.z) / 3
            let ok = lum >= lo && lum <= hi
            allOK = allOK && ok
            lines.append(String(format: "%@ %@  got %.4f  want %.2f to %.2f", ok ? "ok  " : "FAIL", name, lum, lo, hi))
        }
        furnace("furnace: white diffuse ball ~1", env: 3, mat: Mat(rough: 1), color: "#ffffff", 0.9, 1.03)
        furnace("furnace: mirror ball ~1", env: 3, mat: Mat(rough: 0.02, metal: 1), color: "#ffffff", 0.96, 1.03)
        furnace("furnace: clear glass ball ~1", env: 3, mat: Mat(rough: 0, glass: 1, ior: 1.5), color: "#ffffff", 0.95, 1.03)
        furnace("furnace: rough metal ball <= 1", env: 3, mat: Mat(rough: 0.6, metal: 1), color: "#ffffff", 0.8, 1.03)
        furnace("glowing ball gives its glow (dark world)", env: 2, mat: Mat(rough: 1, glow: 2), color: "#ffffff", 1.95, 2.1)
        // lights, against physics: a white matte slab whose top is at y = 0, lit only by the scene's lights (dark world, no
        // sun). The surface's reflectance: diffuse (1 - F0) / pi plus a rough GGX lobe at normal incidence F0 / (4 pi), F0 = 0.04
        do {
            let f = (1 - 0.04) / Double.pi + 0.04 / (4 * Double.pi)
            func probe(_ lights: [Light], ro: SIMD3<Double> = SIMD3(0, 1, 0), rd: SIMD3<Double> = SIMD3(0, -1, 0), samples: Int = 1024) -> Double {
                state.doc.parts = [P("box") { $0.size = [3, 0.5, 3]; $0.pos = [0, -0.5, 0]; $0.mat = Mat(rough: 1); $0.color = "#ffffff" }]
                state.doc.lights = lights
                let v = renderer.ptProbe(ro: ro, rd: rd, samples: samples) { u in u.flags.z = 2; u.flags.x = 0; u.powers.x = 0; u.powers.y = 0 }
                return Double(v.x + v.y + v.z) / 3
            }
            var bulb = Light("point", name: "bulb", pos: [0, 2, 0], power: 100); bulb.radius = 0
            let E = 100 / (4 * Double.pi) / 4
            let got = probe([bulb]), want = f * E
            var ok = abs(got / want - 1) < 0.02
            lines.append(String(format: "%@ lights: a 100 W bulb 2 m above white matte gives E = P/(4 pi d^2): radiance got %.4f want %.4f", ok ? "ok  " : "FAIL", got, want))
            allOK = allOK && ok
            // a 1 m square panel of 100 W, 2 m up, facing down: its irradiance at the point below, integrated numerically
            var panel = Light("area", name: "panel", pos: [0, 2, 0], power: 100); panel.size = [1, 1]; panel.visible = false
            let Le = 100 / Double.pi, h = 2.0, n = 400
            var Ea = 0.0
            for i in 0..<n { for j in 0..<n {
                let x = (Double(i) + 0.5) / Double(n) - 0.5, z = (Double(j) + 0.5) / Double(n) - 0.5, d2 = x * x + z * z + h * h
                Ea += Le * (h * h / d2) / d2 / Double(n * n)          // cos at the panel x cos at the floor = h^2 / d^2
            } }
            let gotA = probe([panel], samples: 4096), wantA = f * Ea
            ok = abs(gotA / wantA - 1) < 0.03
            lines.append(String(format: "%@ lights: a 1 m square 100 W panel 2 m up, integrated: radiance got %.4f want %.4f", ok ? "ok  " : "FAIL", gotA, wantA))
            allOK = allOK && ok
            var spot = Light("spot", name: "spot", pos: [0, 2, 0], power: 100); spot.radius = 0; spot.cone = 20; spot.softEdge = 4
            let inBeam = probe([spot]), outBeam = probe([spot], ro: SIMD3(1.5, 1, 0))
            ok = abs(inBeam / want - 1) < 0.02 && outBeam < 1e-4
            lines.append(String(format: "%@ lights: a 20-degree spot lights the spot below like the bulb (%.4f) and nothing 37 degrees out (%.5f)", ok ? "ok  " : "FAIL", inBeam, outBeam))
            allOK = allOK && ok
            // Multiple importance sampling (2026-12-06): a light the camera can see is found two ways (aimed at, and met by a
            // reflected ray) and the two are weighted; a hidden one only by aiming. Both must give the same light.
            var panelV = panel; panelV.visible = true
            let gotV = probe([panelV], samples: 4096)
            ok = abs(gotV / wantA - 1) < 0.03
            lines.append(String(format: "%@ lights (MIS): the same panel, visible, on matte gives the same: got %.4f want %.4f", ok ? "ok  " : "FAIL", gotV, wantA))
            allOK = allOK && ok
            var ball = Light("point", name: "ball", pos: [0, 2, 0], power: 100); ball.radius = 0.1
            let gotB = probe([ball], samples: 4096)
            ok = abs(gotB / want - 1) < 0.02
            lines.append(String(format: "%@ lights (MIS): a 10 cm bulb 2 m up, sampled by the cone it fills: E = I / d^2 exactly: got %.4f want %.4f", ok ? "ok  " : "FAIL", gotB, want))
            allOK = allOK && ok
            // shiny metal (roughness 0.12, which counted as a mirror before; and 0.3) mirroring a 1 m panel: visible and hidden agree
            func probeMat(_ mat: Mat, _ lights: [Light], samples: Int) -> Double {
                state.doc.parts = [P("box") { $0.size = [3, 0.5, 3]; $0.pos = [0, -0.5, 0]; $0.mat = mat; $0.color = "#d6d1c9" }]
                state.doc.lights = lights
                let v = renderer.ptProbe(ro: SIMD3(-1, 1, 0), rd: simd_normalize(SIMD3(1, -1, 0)), samples: samples) { u in u.flags.z = 2; u.flags.x = 0; u.powers.x = 0; u.powers.y = 0 }
                return Double(v.x + v.y + v.z) / 3
            }
            for r in [0.12, 0.3] {
                // 1 W: light sampling alone on a shiny lobe makes rare huge samples, and they must stay under the firefly cap (20)
                var mirrored = Light("area", name: "mirrored", pos: [2, 2, 0], power: 1); mirrored.size = [1, 1]
                mirrored.visible = false
                let hidden = probeMat(Mat(rough: r, metal: 1), [mirrored], samples: 16384)
                mirrored.visible = true
                let seen = probeMat(Mat(rough: r, metal: 1), [mirrored], samples: 16384)
                ok = abs(seen / hidden - 1) < 0.04 && hidden > 0.001
                lines.append(String(format: "%@ lights (MIS): metal at roughness %.2f mirroring a panel: weighted %.4f vs light sampling alone %.4f", ok ? "ok  " : "FAIL", r, seen, hidden))
                allOK = allOK && ok
            }
            // the sun, overhead, on white matte: light sampling and reflection weighted must still give E = 3 x its colour
            do {
                state.doc.parts = [P("box") { $0.size = [3, 0.5, 3]; $0.pos = [0, -0.5, 0]; $0.mat = Mat(rough: 1); $0.color = "#ffffff" }]
                state.doc.lights = []
                state.doc.settings.lightEl = 90; state.doc.settings.sunSize = 2.5
                let v = renderer.ptProbe(ro: SIMD3(0, 1, 0), rd: SIMD3(0, -1, 0), samples: 4096) { u in u.flags.z = 2; u.flags.x = 0; u.powers.x = 1; u.powers.y = 0 }
                let sc = hexToLinear(state.doc.settings.sunColor)
                let wantS = f * 3 * Double(sc.x + sc.y + sc.z) / 3, gotS = Double(v.x + v.y + v.z) / 3
                ok = abs(gotS / wantS - 1) < 0.02
                lines.append(String(format: "%@ sun (MIS): overhead on white matte: radiance got %.4f want %.4f", ok ? "ok  " : "FAIL", gotS, wantS))
                allOK = allOK && ok
            }
            // haze, against its own formula: in a world that glows 1 everywhere, with haze 0.3 per metre at the ground thinning over
            // 2 m and coloured #808080 (0.2159 linear): a level ray into the sky is swallowed (the haze's colour); a ray straight
            // up from 1 m crosses depth 0.3 x 2 x e^-0.5 = 0.3639, so it shows e^-0.3639 of the world plus the rest in haze
            do {
                state.doc.parts = []; state.doc.lights = []
                state.doc.settings.haze = 0.3; state.doc.settings.hazeHeight = 2; state.doc.settings.hazeColor = "#808080"
                func hz(_ rd: SIMD3<Double>) -> Double {
                    let v = renderer.ptProbe(ro: SIMD3(0, 1, 0), rd: rd, samples: 64) { u in u.flags.z = 3; u.flags.x = 0; u.powers.x = 0; u.powers.y = 1 }
                    return Double(v.x + v.y + v.z) / 3
                }
                let hc = Double(hexToLinear("#808080").x), T = exp(-0.3 * 2 * exp(-0.5))
                let level = hz(SIMD3(1, 0, 0)), up = hz(SIMD3(0, 1, 0))
                ok = abs(level - hc) < 1e-3 && abs(up - (T + hc * (1 - T))) < 1e-3
                lines.append(String(format: "%@ haze: level into the sky %.4f (want its colour %.4f); straight up %.4f (want %.4f)", ok ? "ok  " : "FAIL", level, hc, up, T + hc * (1 - T)))
                allOK = allOK && ok
                state.doc.settings.haze = 0
            }
            // tiles: white tiles 20 cm across with black grout, on a floor slab, in that glowing world: a tile's middle shows its
            // white (about 1, give or take its 8% tone), a grout line its black (only the surface's own small shine)
            do {
                state.doc.lights = []
                state.doc.materials = [MaterialDef("Tiles", "#ffffff", Mat(rough: 1), pattern: "tiles", color2: "#000000", scale: 0.2, id: "tl")]
                state.doc.parts = [P("box") { $0.size = [3, 0.5, 3]; $0.pos = [0, -0.5, 0]; $0.material = "tl" }]
                func at(_ x: Double, _ z: Double) -> Double {
                    let v = renderer.ptProbe(ro: SIMD3(x, 1, z), rd: SIMD3(0, -1, 0), samples: 512) { u in u.flags.z = 3; u.flags.x = 0; u.powers.x = 0; u.powers.y = 1 }
                    return Double(v.x + v.y + v.z) / 3
                }
                let tile = at(0.1, 0.1), grout = at(0.2, 0.1)
                ok = tile > 0.75 && grout < 0.15
                lines.append(String(format: "%@ tiles: a tile's middle %.3f (white), a grout line %.3f (black)", ok ? "ok  " : "FAIL", tile, grout))
                allOK = allOK && ok
                state.doc.materials = []
            }
            // ------------------------------------------------------------ baked groups (Bake.swift)
            do {
                // an object: a box, a group of 30 goop blobs added (blend 1 cm), and a group of 6 blobs cut out of it (blend
                // 5 mm); both groups baked at 256. The baked scene's field against the live one's, point by point. (Fixed
                // group ids: a rerun replaces its cache files instead of adding more.)
                var rng = SplitMix(4242)
                func u() -> Double { rng.uniform() }
                var d = SceneDoc(); d.settings.floor = false
                var thing = CSGGroup(name: "Thing"); thing.id = "Gselftestthing"
                var blobs = CSGGroup(name: "Blobs", parent: thing.id); blobs.id = "Gselftestblobs"; blobs.blend = 0.01; blobs.bake = 256
                var cut = CSGGroup(name: "Cut", parent: thing.id); cut.id = "Gselftestcut"; cut.op = "subtract"; cut.blend = 0.005; cut.bake = 256
                var box = Part(type: "box"); box.pos = [0, 0.15, 0]; box.size = [0.2, 0.15, 0.2]; box.round = 0.02; box.blend = 0; box.parent = thing.id
                d.parts = [box]
                for _ in 0..<30 {
                    var e = Part(type: "ellipsoid"); e.pos = [-0.12 + 0.24 * u(), 0.3 + 0.15 * u(), -0.12 + 0.24 * u()]
                    e.size = [0.02 + 0.05 * u(), 0.02 + 0.05 * u(), 0.02 + 0.05 * u()]; e.rot = [360 * u(), 360 * u(), 360 * u()]
                    e.style = "goop"; e.blend = 0.01; e.round = 0; e.parent = blobs.id; d.parts.append(e)
                }
                for _ in 0..<6 {
                    var e = Part(type: "ellipsoid"); e.pos = [-0.15 + 0.3 * u(), 0.28 + 0.04 * u(), -0.15 + 0.3 * u()]
                    e.size = [0.03 + 0.03 * u(), 0.03 + 0.03 * u(), 0.03 + 0.03 * u()]; e.style = "goop"; e.blend = 0.006; e.round = 0; e.parent = cut.id; d.parts.append(e)
                }
                d.groups = [thing, blobs, cut]
                d.normalizeTree()
                let sL = AppState(fresh: true); sL.load(d, url: nil)
                let sB = AppState(fresh: true); sB.load(d, url: nil); sB.bakes.bakeAllNow()
                if let rL = makeRenderer(sL), let rB = makeRenderer(sB), let vb = sB.bakes.ready(blobs.id), let vc = sB.bakes.ready(cut.id) {
                    let pts = (0..<40_000).map { _ in SIMD3<Float>(Float(-0.35 + 0.7 * u()), Float(-0.02 + 0.6 * u()), Float(-0.35 + 0.7 * u())) }
                    let dl = rL.sdfProbe(pts), db = rB.sdfProbe(pts)
                    let cell = Double(max(vb.grid.cell, vc.grid.cell))
                    var near: [Double] = [], agree = 0, far = 0
                    for k in pts.indices {
                        let a = Double(dl[k]), b = Double(db[k])
                        if abs(a) < 0.004 { near.append(abs(a - b)) }
                        if abs(a) > 2 * cell { far += 1; if (a < 0) == (b < 0) { agree += 1 } }
                    }
                    near.sort()
                    let p99 = near.isEmpty ? 1 : near[Int(Double(near.count) * 0.99)]
                    // the stand-ins really are drawn: the baked scene packs 1 box + 2 stand-ins, the live one 37 parts
                    let drawn = GroupBaker.renderParts(sB.doc, volumes: sB.meshes.volumes, keys: sB.bakes.keys).parts.count
                    // full detail in the skin only, the blend zone from the coarse grid (12-07): the same blob group the old
                    // way (every brick of its blend zone kept whole) for the memory it saves
                    var oldBytes = 0
                    let sO = AppState(fresh: true); sO.load(GroupBaker.subtree(d, blobs.id), url: nil)
                    if let rO = makeRenderer(sO), let dev = sO.meshes.device {
                        rO.gridTargetCells = 262_144
                        oldBytes = GroupBaker.bake(GroupBaker.subtree(d, blobs.id), resolution: 256, key: "old-rule", device: dev,
                                                   probeAt: { m in rO.gridMargin = m; return { rO.sdfProbe($0) } }, joinZone: GroupBaker.joinZone(blobs),
                                                   fullZone: true, adaptive: false, progress: { _ in })?.bytes ?? 0   // the old way entirely
                    }
                    let ok = p99 < 0.6 * cell && Double(agree) / Double(max(far, 1)) > 0.999 && drawn == 3 && near.count > 500 && vb.bytes < oldBytes
                    lines.append(String(format: "%@ baked groups: a blob group and a cut group baked at 256 (cell %.2f mm); at %d points near the surface the baked field differs from the live one by %.3f mm (99%%, want under 0.6 cell); inside/outside agree at %.2f%% of %d points over 2 cells away; %d parts drawn (want 3); the blob group stored in %@ (the old way, its whole blend zone at full detail and no adaptive bricks: %@)",
                                        ok ? "ok  " : "FAIL", cell * 1000, near.count, p99 * 1000, 100 * Double(agree) / Double(max(far, 1)), far, drawn,
                                        MemoryGovernor.gb(Int64(vb.bytes)), MemoryGovernor.gb(Int64(oldBytes))))
                    allOK = allOK && ok
                } else { lines.append("FAIL baked groups: the bake did not happen"); allOK = false }
            }
            // ------------------------------------------------------------ carving pads (BlobCarve.swift)
            do {
                // a pad's short axis must lie along the surface normal it was seeded for: a pad laid across the surface
                // would still fit something, wrongly, with nothing to say so
                var rng = SplitMix(77)
                var worst = 0.0
                for _ in 0..<1000 {
                    let n = simd_normalize(SIMD3(rng.uniform() - 0.5, rng.uniform() - 0.5, rng.uniform() - 0.5))
                    let R = BlobFit.rows(BlobCarve.padRotation(n))
                    let axis = SIMD3(R[0][2], R[1][2], R[2][2])          // the blob's local z in the world (q = R^T v)
                    worst = max(worst, acos(max(-1, min(1, simd_dot(axis, n)))) * 180 / .pi)
                    // and the distance agrees: a point one short radius out along n is on the pad's surface
                    let b = Blob(c: .zero, r: SIMD3(0.01, 0.01, 0.002), rot: BlobCarve.padRotation(n))
                    worst = max(worst, abs(BlobFit.dist(b, R, n * 0.002)) * 1e4)   // 0.1 mm off would read as 1 degree
                }
                let ok = worst < 0.05
                lines.append(String(format: "%@ carving pads: the short axis along the normal over 1,000 normals, worst %.4f degrees (and the surface where it should be)", ok ? "ok  " : "FAIL", worst))
                allOK = allOK && ok
            }
            // ------------------------------------------------------------ export for printing (PrintExport.swift)
            do {
                // Two solids with volumes known in closed form, exported at 1 mm cells, millimetres = model millimetres
                // (the print height asked for is the solid's own height):
                //  a sphere, radius 100 mm: 200 mm tall, volume 4/3 pi R^3, one closed surface (Euler 2);
                //  the same sphere bored through along y by a 30 mm radius cylinder (a napkin ring): L = 2 sqrt(R^2 - a^2) tall,
                //  volume pi L^3 / 6 whatever R is, one handle (Euler 0).
                // Sealed means every edge shared by exactly two triangles. Volumes within 0.5%.
                let R = 0.1, a = 0.03, L = 2 * (R * R - a * a).squareRoot()
                func solid(_ bore: Bool) -> SceneDoc {
                    var d = SceneDoc(); d.settings.floor = false; d.settings.water = false; d.lights = []
                    var s = Part(type: "sphere"); s.size = [R, R, R]; s.pos = [0, 0, 0]; s.blend = 0; s.round = 0
                    d.parts = [s]
                    if bore { var c = Part(type: "cylinder"); c.size = [a, 0.5, a]; c.pos = [0, 0, 0]; c.op = "subtract"; c.blend = 0; c.round = 0; d.parts.append(c) }
                    return d
                }
                var notes: [String] = [], ok = true
                for (bore, want, wantEuler, height) in [(false, 4.0 / 3 * Double.pi * pow(R * 1000, 3), 2, 2 * R * 1000), (true, Double.pi * pow(L * 1000, 3) / 6, 0, L * 1000)] {
                    let doc = solid(bore)
                    let st = AppState(fresh: true); st.load(doc, url: nil)
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-selftest-print-\(bore ? "ring" : "sphere").stl")
                    if let r = makeRenderer(st),
                       let res = PrintExport.export(doc: doc, probeAt: { m in r.gridMargin = m; return { r.sdfProbe($0) } }, to: url, heightMM: height, cellMM: 1, hollowMM: nil, log: { _ in }) {
                        let err = abs(res.volumeMM3 - want) / want
                        let good = res.open == 0 && res.nonManifold == 0 && res.euler == wantEuler && err < 0.005
                        ok = ok && good
                        notes.append(String(format: "%@ %d triangles, %d open edges, %d edges on 3+, Euler %d (want %d), volume %.1f cm3 (want %.1f, %.2f%% off)",
                                            bore ? "the ring:" : "the sphere:", res.triangles, res.open, res.nonManifold, res.euler, wantEuler, res.volumeMM3 / 1000, want / 1000, 100 * err))
                    } else { ok = false; notes.append("\(bore ? "the ring" : "the sphere"): no export") }
                    try? FileManager.default.removeItem(at: url)
                }
                lines.append("\(ok ? "ok  " : "FAIL") print export: sealed meshes with the right volume and shape; " + notes.joined(separator: "; "))
                allOK = allOK && ok
            }
            // ------------------------------------------------------------ drawings: sections (Drawing.swift)
            do {
                // A plate with a cylinder boss joined by a ROUND blend of k = 1 mm, cut through the boss's axis. Where the boss's
                // side meets the plate's top square, smin2's circular blend (Shaders.metal, style 2) makes an exact quarter
                // circle of radius K = k / (1 - sqrt(1/2)) = 3.4142 mm, centred K out from both faces. Measured two ways: a
                // circle fitted to the section's outline, and (independently) how far the outline pulls in from the sharp
                // corner, which for that circle is K (sqrt 2 - 1). Then a CHAMFER blend: the straight cut a + b = k.
                let k = 0.001, K = k / (1 - 0.5.squareRoot())
                let corner = SIMD2(Drawing.bossR, Drawing.plateTop)
                func section(_ style: String) -> (Drawing.Slice, Double)? {
                    let st = AppState(fresh: true); st.load(Drawing.filletScene(style: style, k: k), url: nil)
                    guard let r = makeRenderer(st) else { return nil }
                    r.gridMargin = 0.01; r.gridTargetCells = 262_144
                    let t0 = Date()
                    guard let s = Drawing.slice(Drawing.Plane.named("front")!, lo: corner - 0.001, hi: corner + K + 0.002, cell: 1e-5, probe: { r.sdfProbe($0) }) else { return nil }
                    return (s, Date().timeIntervalSince(t0))
                }
                if let (s, secs) = section("round") {
                    let pts = Drawing.filletPoints(s, corner: corner, reach: K)
                    let pull = pts.map { simd_length($0 - corner) }.min() ?? 0
                    if let f = Drawing.fitCircle(pts) {
                        let cOff = simd_length(f.centre - (corner + SIMD2(K, K)))
                        let ok = abs(f.radius - K) < 2e-6 && cOff < 2e-6 && f.maxDev < 2e-6 && abs(pull - K * (2.0.squareRoot() - 1)) < 2e-6
                        lines.append(String(format: "%@ drawings: a Round blend's fillet on a section is a true circle: R %.4f mm (want k/(1-sqrt(1/2)) = %.4f), centre %.4f mm off, worst point %.5f mm off the circle; the corner pulled in %.4f mm (want K(sqrt2-1) = %.4f); %d outline points, %d x %d grid in %.2f s",
                                            ok ? "ok  " : "FAIL", f.radius * 1000, K * 1000, cOff * 1000, f.maxDev * 1000, pull * 1000, K * (2.0.squareRoot() - 1) * 1000, pts.count, s.nx, s.ny, secs))
                        allOK = allOK && ok
                    } else { lines.append("FAIL drawings: no circle fitted to the Round fillet (\(pts.count) outline points)"); allOK = false }
                } else { lines.append("FAIL drawings: no section"); allOK = false }
                if let (s, _) = section("chamfer") {
                    // the cut: points of the outline in the corner zone, on the line (x - 15 mm) + (y - 10 mm) = k
                    let pts = Drawing.filletPoints(s, corner: corner, reach: k)
                    let worst = pts.map { abs(($0.x - corner.x) + ($0.y - corner.y) - k) / 2.0.squareRoot() }.max() ?? 1
                    let ok = pts.count > 50 && worst < 2e-6
                    lines.append(String(format: "%@ drawings: a Chamfer blend on a section is a straight 45-degree cut with legs k = 1 mm (worst point %.5f mm off it, %d points)", ok ? "ok  " : "FAIL", worst * 1000, pts.count))
                    allOK = allOK && ok
                } else { lines.append("FAIL drawings: no chamfer section"); allOK = false }
            }
            // the drawing workspace (DrawingView.swift): a bracket (a 100 x 10 x 50 mm plate, a 30 mm boss 12 mm tall on it,
            // bored 16 mm, two 8 mm holes 36 mm either side), drawn: the three principal views as outlines, third-angle, and
            // SECTION A-A through the boss's middle
            do {
                var d = SceneDoc(); d.settings.floor = false; d.settings.water = false; d.lights = []
                func P(_ t: String, _ name: String, _ op: String, _ pos: [Double], _ size: [Double]) -> Part {
                    var p = Part(type: t); p.name = name; p.op = op; p.pos = pos; p.size = size; p.round = 0; p.blend = 0; return p
                }
                d.parts = [P("box", "Plate", "add", [0, 0.005, 0], [0.05, 0.005, 0.025]), P("cylinder", "Boss", "add", [0, 0.016, 0], [0.015, 0.006, 0.015]),
                           P("cylinder", "Bore", "subtract", [0, 0.012, 0], [0.008, 0.03, 0.008]),
                           P("cylinder", "Hole left", "subtract", [-0.036, 0.005, 0], [0.004, 0.03, 0.004]), P("cylinder", "Hole right", "subtract", [0.036, 0.005, 0], [0.004, 0.03, 0.004])]
                let st = AppState(fresh: true); st.load(d, url: nil)
                if let boss = st.doc.parts.first(where: { $0.name == "Boss" }) { st.select(boss.id) }
                let dc = DrawingController(state: st)
                func view(_ n: String) -> DrawingController.View? { dc.views.first { $0.note == n } }
                func size(_ x: DrawingController.View?) -> SIMD2<Double> { x.map { ($0.hi - $0.lo) * 1000 } ?? .zero }
                let front = view("front"), top = view("top"), side = view("right side"), sec = dc.views.first { $0.kind == .section }
                let tol = 0.25                                         // mm: a few of the views' rays (100 mm / 2000 = 0.05 mm apart)
                func near(_ a: SIMD2<Double>, _ w: Double, _ h: Double) -> Bool { abs(a.x - w) < tol && abs(a.y - h) < tol }
                // the top view's closed outlines, by size: the plate, the boss, the bore, the two holes
                let loops = (top?.lines ?? []).filter { $0.count > 3 && simd_length($0.first! - $0.last!) < 1e-9 }.map { l -> SIMD2<Double> in
                    var a = SIMD2<Double>(repeating: .infinity), b = -a; for q in l { a = simd_min(a, q); b = simd_max(b, q) }; return (b - a) * 1000
                }
                let want: [(Double, Int)] = [(100, 1), (30, 1), (16, 1), (8, 2)]
                let loopsOK = want.allSatisfy { w, n in loops.filter { abs($0.x - w) < tol && abs($0.y - (w == 100 ? 50 : w)) < tol }.count == n }
                // the front view: the step where the boss stands on the plate, a line along y = 10 mm across the boss's width
                let stepLen = (front?.lines ?? []).reduce(0.0) { acc, l in
                    acc + zip(l, l.dropFirst()).reduce(0.0) { a2, s in
                        let (p, q) = s
                        return a2 + ((abs(p.y - 0.010) < 1e-4 && abs(q.y - 0.010) < 1e-4 && abs(p.x) <= 0.0151 && abs(q.x) <= 0.0151) ? simd_length(q - p) : 0)
                    }
                }
                let marks = top?.centreMarks.count ?? 0, fl = front?.centreLines.count ?? 0, sl = side?.centreLines.count ?? 0
                let placed = top != nil && side != nil && sec != nil && front != nil
                    && top!.offset.x == 0 && side!.offset.y == 0
                    && top!.lo.y * 1000 + top!.offset.y > front!.hi.y * 1000 && side!.lo.x * 1000 + side!.offset.x > front!.hi.x * 1000
                    && sec!.lo.x * 1000 + sec!.offset.x > top!.hi.x * 1000 + top!.offset.x
                let ok = near(size(front), 100, 22) && near(size(top), 100, 50) && near(size(side), 50, 22) && near(size(sec), 100, 22)
                    && (sec?.lines.count ?? 0) == 4 && loopsOK && stepLen > 0.028 && marks == 3 && fl == 3 && sl == 1 && placed && top?.cut != nil
                lines.append(String(format: "%@ drawing: a bracket drawn third-angle: front %.1f x %.1f mm, top %.1f x %.1f, side %.1f x %.1f (want 100 x 22, 100 x 50, 50 x 22); the top view's outlines %@ (want the plate, a 30 mm boss, a 16 mm bore, two 8 mm holes); the boss's step in the front view %.1f mm long (want 30); centre marks %d (want 3), centre lines %d front, %d side (want 3, 1); SECTION A-A %.1f x %.1f in %d pieces (want 100 x 22, 4) beside the top view, its cutting line on the top view",
                                    ok ? "ok  " : "FAIL", size(front).x, size(front).y, size(top).x, size(top).y, size(side).x, size(side).y,
                                    loops.map { String(format: "%.1fx%.1f", $0.x, $0.y) }.joined(separator: " "), stepLen * 1000, marks, fl, sl, size(sec).x, size(sec).y, sec?.lines.count ?? 0))
                allOK = allOK && ok
                // Dimensions on (DrawingDims.swift), with GD&T: every size once, holes located from the left and front edges
                // (basic), callouts n X with THRU, datums A B C, the notes. The same bracket: no blends, so no radii.
                dc.dimensionsOn = true
                let texts = dc.dims.map { ($0.basic ? "[" + $0.text + "]" : $0.text) }.sorted()
                let wantTexts = ["10", "100", "22", "50", "2X Ø8 THRU", "Ø16 THRU", "Ø30", "[14]", "[25]", "[50]", "[86]"].sorted()
                let frames = dc.dims.filter { !$0.frame.isEmpty }.map { $0.frame.joined(separator: " ") }
                let ok2 = texts == wantTexts && frames.count == 2 && frames.allSatisfy { $0 == "⌖ Ø0.2 Ⓜ A B C" }
                    && dc.datums.map(\.letter).sorted() == ["A", "B", "C"] && dc.notes.count == 4
                lines.append(String(format: "%@ drawing, Dimensions on: %@ (want 10 100 22 50, 2X Ø8 THRU, Ø16 THRU, Ø30, basic [14] [25] [50] [86]); %d position frames to A B C (want 2); datums %@; %d notes",
                                    ok2 ? "ok  " : "FAIL", texts.joined(separator: " "), frames.count, dc.datums.map(\.letter).joined(separator: " "), dc.notes.count))
                allOK = allOK && ok2
                // Stage 4: a dimension drives the model (DrawingDims.swift setDimension), the datums staying put. On the
                // same bracket: the holes 8 -> 10, the width 100 -> 120 (its left face stays), the left hole 14 -> 20 from
                // the left, the plate 10 -> 12 thick (the boss rides up on it), the height 24 -> 30 (the boss's top), the
                // boss given a Round fillet and its R typed in; then one undo takes back exactly the last one.
                func setD(_ text: String, _ v: Double) -> Bool {
                    guard let i = dc.dims.firstIndex(where: { $0.text == text }) else { return false }
                    return dc.setDimension(i, mm: v)
                }
                func part(_ n: String) -> Part? { st.doc.parts.first { $0.name == n } }
                func eq(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 1e-9 } ?? false }
                var steps: [String] = []
                func check(_ what: String, _ c: Bool) { steps.append((c ? "" : "✗ ") + what) }
                check("Ø8 -> 10", setD("2X Ø8 THRU", 10) && eq(part("Hole left")?.size[0], 0.005) && eq(part("Hole right")?.size[2], 0.005)
                      && dc.dims.contains { $0.text == "2X Ø10 THRU" })
                check("100 -> 120", setD("100", 120) && eq(part("Plate")?.size[0], 0.06) && eq(part("Plate")?.pos[0], 0.01)
                      && dc.dims.contains { $0.text == "120" })
                check("14 -> 20", setD("14", 20) && eq(part("Hole left")?.pos[0], -0.03) && eq(part("Hole right")?.pos[0], 0.036)
                      && dc.dims.contains { $0.text == "20" && $0.basic })
                check("10 -> 12", setD("10", 12) && eq(part("Plate")?.size[1], 0.006) && eq(part("Plate")?.pos[1], 0.006)
                      && eq(part("Boss")?.pos[1], 0.018) && eq(part("Bore")?.pos[1], 0.012) && dc.dims.contains { $0.text == "24" })
                check("24 -> 30", setD("24", 30) && eq(part("Boss").map { $0.pos[1] + $0.size[1] }, 0.030) && eq(part("Boss").map { $0.pos[1] - $0.size[1] }, 0.012)
                      && dc.dims.contains { $0.text == "30" })
                if let k = st.doc.parts.firstIndex(where: { $0.name == "Boss" }) {
                    var d2 = st.doc; d2.parts[k].blend = 0.001; d2.parts[k].style = "round"; st.doc = d2; st.commit(); dc.recut()
                }
                let rText = dc.dims.first { $0.text.hasPrefix("R") && !$0.text.contains("TYP") }?.text ?? "none"
                check("\(rText) -> 5", setD(rText, 5) && eq(part("Boss")?.blend, 0.005 * (1 - 0.5.squareRoot())) && dc.dims.contains { $0.text == "R5" })
                st.undo(); dc.recut()
                check("undo", eq(part("Boss")?.blend, 0.001) && eq(part("Boss")?.size[1], 0.009))
                // a reference is refused: nothing drives the SECTION or a measured size that isn't one part's
                let refused = dc.dims.filter { $0.driver == nil }.count
                let ok3 = !steps.contains { $0.hasPrefix("✗") }
                lines.append(String(format: "%@ drawing, stage 4 (a dimension drives the model, the datums stay): %@; %d of %d dimensions drive",
                                    ok3 ? "ok  " : "FAIL", steps.joined(separator: ", "), dc.dims.count - refused, dc.dims.count))
                allOK = allOK && ok3
                dc.close()
            }
            // ------------------------------------------------------------ the deviation overlay (Deviation.swift, stage A0)
            // A reference sphere of 50 mm (hidden) and a model sphere: (1) 50.5 mm round the same centre, so the model stands
            // +0.5 mm outside the reference everywhere; (2) 50 mm moved 1 mm along x, so it runs from -1 to +1 mm. Then the
            // picture: the middle pixel of case 1 (seen face-on: lit 1.0) must be the legend's band 8 colour, Swift = Metal.
            do {
                var d = SceneDoc(); d.settings.floor = false; d.settings.water = false; d.lights = []
                var ref = Part(type: "sphere"); ref.name = "Ref"; ref.pos = [0, 0, 0]; ref.size = [0.05, 0.05, 0.05]; ref.hidden = true; ref.blend = 0
                var mod = Part(type: "sphere"); mod.name = "Model"; mod.pos = [0, 0, 0]; mod.size = [0.0505, 0.0505, 0.0505]; mod.blend = 0
                d.parts = [ref, mod]
                let st = AppState(fresh: true); st.load(d, url: nil)
                st.deviation = AppState.Deviation(ref: st.doc.parts[0].id, rangeMM: 1)
                st.camera.target = SIMD3(0, 0, 0); st.camera.yaw = 0; st.camera.pitch = 0; st.camera.distance = 0.4
                if let r = makeRenderer(st), let s1 = r.deviationStats(perSide: 200) {
                    let ok1 = abs(s1.mean - 0.0005) < 2e-6 && abs(s1.most - 0.0005) < 2e-6 && abs(s1.least - 0.0005) < 2e-6 && s1.n > 1000
                    // the picture's middle pixel against the legend's colour for +0.5 mm on a 1 mm scale
                    var pxOK = false, got = [0, 0, 0], want = [0, 0, 0]
                    if let img = r.capture(width: 64, height: 64) {
                        let rep = NSBitmapImageRep(cgImage: img)
                        var px = [Int](repeating: 0, count: 4)
                        rep.getPixel(&px, atX: 32, y: 32)
                        let c = DeviationMap.colour(band: DeviationMap.band(0.0005, full: 0.001))
                        got = Array(px.prefix(3)); want = [c.x, c.y, c.z].map { Int(($0 * 255).rounded()) }
                        pxOK = zip(got, want).allSatisfy { abs($0 - $1) <= 3 }
                    }
                    var d2 = st.doc; d2.parts[1].size = [0.05, 0.05, 0.05]; d2.parts[1].pos = [0.001, 0, 0]; st.doc = d2
                    let s2 = r.deviationStats(perSide: 200)
                    let ok2 = s2.map { abs($0.most - 0.001) < 1e-5 && abs($0.least + 0.001) < 1e-5 && abs($0.mean) < 5e-5 } ?? false
                    // band edges: 11 bands over -1..+1 mm, zero in the middle one; past the scale its own colours
                    let bandsOK = DeviationMap.band(0, full: 1) == 5 && DeviationMap.band(0.0909, full: 1) == 5 && DeviationMap.band(0.0910, full: 1) == 6
                        && DeviationMap.band(-1.01, full: 1) == -1 && DeviationMap.band(1.01, full: 1) == 11 && DeviationMap.band(-1, full: 1) == 0
                    let ok = ok1 && ok2 && pxOK && bandsOK
                    lines.append(String(format: "%@ deviation overlay: a 50.5 mm sphere against a 50 mm one reads mean %+.4f, worst %+.4f / %+.4f mm (want +0.5 everywhere, %d points); moved 1 mm: worst %+.4f / %+.4f, mean %+.4f (want +1, -1, 0); the picture's colour %@ (the legend's %@); bands %@",
                                        ok ? "ok  " : "FAIL", s1.mean * 1000, s1.most * 1000, s1.least * 1000, s1.n, (s2?.most ?? 0) * 1000, (s2?.least ?? 0) * 1000, (s2?.mean ?? 0) * 1000,
                                        got.map(String.init).joined(separator: ","), want.map(String.init).joined(separator: ","), bandsOK ? "ok" : "wrong"))
                    allOK = allOK && ok
                } else { lines.append("FAIL deviation overlay: no renderer or no numbers"); allOK = false }
            }
            // ------------------------------------------------------------ point clouds (PointCloud.swift)
            // A sphere of 250 mm "scanned": 60,000 points on it with 0.3 mm of noise, 1,200 strays scattered round it, no
            // normals, written as a text file. Read back, cleaned, baked at 256: the strays must go, every normal must face
            // out, and the field near the surface must be the sphere's own distance. Plus a points-only PLY with normals.
            do {
                var rng = SplitMix(2112)
                func u() -> Double { rng.uniform() }
                func gauss() -> Double { (-2 * log(max(u(), 1e-12))).squareRoot() * cos(2 * .pi * u()) }
                let R = 0.25
                var text = "", truth = 0
                for _ in 0..<60_000 {
                    let z = 2 * u() - 1, t = 2 * .pi * u(), s = (1 - z * z).squareRoot()
                    let rr = R + 0.0003 * gauss()
                    text += String(format: "%.6f %.6f %.6f\n", rr * s * cos(t), rr * s * sin(t), rr * z); truth += 1
                }
                for _ in 0..<1_200 { text += String(format: "%.6f, %.6f, %.6f\n", 0.8 * u() - 0.4, 0.8 * u() - 0.4, 0.8 * u() - 0.4) }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-selftest-cloud.xyz")
                try? text.write(to: url, atomically: true, encoding: .utf8)
                var said: [String] = []
                if let c = try? PointCloud.load(url), let dev = MTLCreateSystemDefaultDevice() {
                    let (cl, rep) = CloudClean.clean(c)
                    // strays left: points more than 5 mm off the sphere (one lying on the surface can't be told from the scan)
                    let strays = cl.points.filter { abs(Double(simd_length($0)) - R) > 0.005 }.count
                    let outward = zip(cl.points, cl.normals ?? []).filter { simd_dot($0.0, $0.1) > 0 }.count
                    let outFrac = Double(outward) / Double(max(cl.points.count, 1))
                    // where the surface ended up: along 5,000 rays from the middle, the stored field's zero (stepping out
                    // 0.05 cells at a time from 3 cells inside), its radius against the sphere's
                    func surfaceError(_ v: MeshVolume) -> [Double] {
                        var err: [Double] = []
                        let cellD = Double(v.grid.cell)
                        for _ in 0..<5_000 {
                            let z = 2 * u() - 1, t = 2 * .pi * u(), s = (1 - z * z).squareRoot()
                            let dir = SIMD3<Double>(s * cos(t), s * sin(t), z)
                            func f(_ rr: Double) -> Double {
                                let p = SIMD3<Float>(dir * rr)
                                return Double(v.sample((p - v.grid.gridMin) / v.grid.cell))
                            }
                            var a = R - 3 * cellD, fa = f(a)
                            while a < R + 3 * cellD {
                                let b = a + 0.05 * cellD, fb = f(b)
                                if fa <= 0 && fb > 0 { err.append(a + (b - a) * (-fa) / (fb - fa) - R); break }
                                a = b; fa = fb
                            }
                        }
                        return err
                    }
                    func stats(_ e: [Double]) -> (p95: Double, worst: Double, mean: Double) {
                        let a = e.map { abs($0) }.sorted()
                        return (a.isEmpty ? 1 : a[Int(Double(a.count) * 0.95)], a.last ?? 1, e.reduce(0, +) / Double(max(e.count, 1)))
                    }
                    // faithful (smoothing 1.5 x the spacing: the noise comes through, averaged over ~4 points) and smoothed (3 x)
                    let vSmooth: MeshVolume? = { let keep = CloudBaker.smoothing; CloudBaker.smoothing = 3; defer { CloudBaker.smoothing = keep }
                                                 return try? CloudBaker.bake(c, resolution: 256, key: "selftest-cloud-3", device: dev) }()
                    if let v = try? CloudBaker.bake(c, resolution: 256, key: "selftest-cloud", device: dev, log: { said.append($0) }), let vSmooth {
                        let err = surfaceError(v), errS = surfaceError(vSmooth)
                        let (p95, worst, meanF) = stats(err), (p95S, worstS, meanS) = stats(errS)
                        // what noise alone leaves: the surface averages n = (sum w)^2 / sum w^2 = 2 pi h^2 x density points
                        // (Gaussian weights), so 95% within 1.96 x 0.3 mm / sqrt(n); density = 60,000 / the sphere's area
                        func theory(_ sm: Double) -> Double {
                            let spacing = Double(rep.spacing), h = sm * spacing, density = 60_000 / (4 * .pi * R * R)
                            return 1.96 * 0.0003 / (2 * .pi * h * h * density).squareRoot()
                        }
                        // a points-only PLY (text) with normals: read as a cloud, its normals kept
                        var ply = "ply\nformat ascii 1.0\nelement vertex 500\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nend_header\n"
                        for k in 0..<500 { let a = Double(k) * 0.0126; ply += String(format: "%.5f %.5f 0 %.5f %.5f 0\n", cos(a), sin(a), cos(a), sin(a)) }
                        let plyURL = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-selftest-cloud.ply")
                        try? ply.write(to: plyURL, atomically: true, encoding: .utf8)
                        let pc = try? PointCloud.load(plyURL)
                        let plyOK = PointCloud.isCloud(plyURL) && pc?.points.count == 500 && pc?.normals?.count == 500
                        try? FileManager.default.removeItem(at: plyURL)
                        // a small, tightly curved sphere (20 mm, 8,000 points, no noise): the curvature bias would put the
                        // surface h^2 / 2R off (about 0.04 mm here); averaged out, it must sit within 0.01 mm on average
                        var small = ""
                        for _ in 0..<8_000 {
                            let z = 2 * u() - 1, t = 2 * .pi * u(), s = (1 - z * z).squareRoot()
                            small += String(format: "%.7f %.7f %.7f\n", 0.02 * s * cos(t), 0.02 * s * sin(t), 0.02 * z)
                        }
                        let smallURL = FileManager.default.temporaryDirectory.appendingPathComponent("chimera-selftest-small.xyz")
                        try? small.write(to: smallURL, atomically: true, encoding: .utf8)
                        var smallMean = 1.0, smallN = 0
                        if let sc = try? PointCloud.load(smallURL), let sv = try? CloudBaker.bake(sc, resolution: 256, key: "selftest-small", device: dev) {
                            var e: [Double] = []
                            let cd = Double(sv.grid.cell)
                            for _ in 0..<2_000 {
                                let z = 2 * u() - 1, t = 2 * .pi * u(), s = (1 - z * z).squareRoot()
                                let dir = SIMD3<Double>(s * cos(t), s * sin(t), z)
                                func f(_ rr: Double) -> Double { Double(sv.sample((SIMD3<Float>(dir * rr) - sv.grid.gridMin) / sv.grid.cell)) }
                                var a = 0.02 - 3 * cd, fa = f(a)
                                while a < 0.02 + 3 * cd { let b = a + 0.05 * cd, fb = f(b); if fa <= 0 && fb > 0 { e.append(a + (b - a) * (-fa) / (fb - fa) - 0.02); break }; a = b; fa = fb }
                            }
                            smallN = e.count; smallMean = e.reduce(0, +) / Double(max(e.count, 1))
                        }
                        try? FileManager.default.removeItem(at: smallURL)
                        let ok = smallN > 1_900 && abs(smallMean) < 0.00001 && rep.dropped >= 1_100 && strays < 10 && outFrac > 0.995 && err.count > 4_900 && p95 < 1.5 * theory(1.5) && errS.count > 4_900 && p95S < 1.5 * theory(3) && p95S < p95 && worstS < 0.0006 && plyOK && PointCloud.isCloud(url)
                        lines.append(String(format: "%@ point cloud: 60,000 points on a 250 mm sphere (0.3 mm noise) + 1,200 strays: %d dropped, %d strays left more than 5 mm off (want under 10); normals made, %.2f%% face out; baked at 256 (cell %.2f mm): the surface it made within %.3f mm of the true sphere (95%%; faithful, smoothing 1.5x spacing; noise alone leaves %.3f), worst %.3f mm; smoothed (3x) %.3f mm (noise alone %.3f), worst %.3f; mean offset %+.3f / %+.3f mm; a 20 mm sphere's surface off by %+.4f mm on average (want within 0.01); %@; a points-only PLY with normals %@",
                                            ok ? "ok  " : "FAIL", rep.dropped, strays, outFrac * 100, Double(v.grid.cell) * 1000, p95 * 1000, theory(1.5) * 1000, worst * 1000, p95S * 1000, theory(3) * 1000, worstS * 1000, meanF * 1000, meanS * 1000, smallMean * 1000,
                                            said.last ?? "", plyOK ? "read as a cloud, normals kept" : "NOT read right"))
                        allOK = allOK && ok
                    } else { lines.append("FAIL point cloud: the bake failed"); allOK = false }
                } else { lines.append("FAIL point cloud: the file didn't read"); allOK = false }
                // the GPU's bake against the CPU's (the reference), value by value, before either is stored adaptively: the
                // same cloud, the same kept bricks; every value within half's rounding (0.002 cells + 0.1%), bar a handful
                // where a point sits on the 3h edge to within float rounding (one side sums it, the other doesn't)
                if let c = try? PointCloud.load(url), let dev = MTLCreateSystemDefaultDevice() {
                    var sayG: [String] = [], sayC: [String] = []
                    let tg = Date()
                    let vg = try? CloudBaker.bake(c, resolution: 256, key: "selftest-cloud-gpu", device: dev, log: { sayG.append($0) }, gpu: true, compact: false)
                    let dg = Date().timeIntervalSince(tg), tc = Date()
                    let vc = try? CloudBaker.bake(c, resolution: 256, key: "selftest-cloud-cpu", device: dev, log: { sayC.append($0) }, gpu: false, compact: false)
                    let dc = Date().timeIntervalSince(tc)
                    if let vg, let vc, vg.brickCount == vc.brickCount, vg.bricks.length == vc.bricks.length, vg.brickCount > 0 {
                        let n = vg.brickCount * 729
                        let a = vg.bricks.contents().bindMemory(to: Float16.self, capacity: n), b = vc.bricks.contents().bindMemory(to: Float16.self, capacity: n)
                        var worst: Float = 0, off = 0, nan = 0
                        for i in 0..<n {
                            let x = Float(a[i]), y = Float(b[i])
                            if x.isNaN || y.isNaN { nan += 1; continue }
                            let d = abs(x - y)
                            if d > 0.002 + 0.001 * abs(y) { off += 1 }
                            worst = max(worst, d)
                        }
                        // the k-d tree's nearest point (pruned by each range's whole box since 12-07) against every point
                        // tried, at 2,000 places from the sphere's middle out to 3x its size away
                        let tree = KDTree(c.points)
                        var kdWrong = 0
                        for _ in 0..<2_000 {
                            let q = SIMD3<Float>(Float(2.4 * u() - 1.2), Float(2.4 * u() - 1.2), Float(2.4 * u() - 1.2))
                            let (_, kd) = tree.nearest(q)
                            let (_, kh) = tree.nearest(q, hint: Int(u() * Double(c.points.count)) % c.points.count)   // any hint: the same answer
                            let bf = c.points.reduce(Float.infinity) { min($0, simd_distance_squared($1, q)) }
                            if kd != bf || kh != bf { kdWrong += 1 }
                        }
                        let ok = nan == 0 && off <= n / 100_000 && sayG.last?.contains("bricks (GPU)") == true && kdWrong == 0
                        lines.append(String(format: "%@ k-d tree nearest point: %d of 2,000 places (out to 3x the cloud's size; with and without a hint) differ from the brute-force answer", kdWrong == 0 ? "ok  " : "FAIL", kdWrong))
                        lines.append(String(format: "%@ point cloud on the GPU: %d values (%d bricks) against the CPU's: %d outside half's rounding (want at most %d), worst %.4f cells, %d NaN; GPU bake %.2f s, CPU %.2f s (%.1fx); %@",
                                            ok ? "ok  " : "FAIL", n, vg.brickCount, off, n / 100_000, worst, nan, dg, dc, dc / max(dg, 1e-3), sayG.last ?? ""))
                        allOK = allOK && ok
                    } else { lines.append("FAIL point cloud on the GPU: the two bakes didn't both finish with the same bricks"); allOK = false }
                }
                try? FileManager.default.removeItem(at: url)
            }
            // ------------------------------------------------------------ the blob fit on the GPU (BlobFitGPU.swift)
            // A small figure (a 12 cm body, an 8 cm head and a rod of an arm, blended), fitted with 30 blobs three ways: the
            // CPU (the reference), the GPU one blob at a time in the CPU's own order (like for like), and the GPU in batches
            // (the default). Each GPU fit checks its sums and its first step against the CPU's in double; all three must
            // come out about as close to the figure.
            do {
                func figure(_ p: SIMD3<Float>) -> Float {
                    let body = simd_length(p - SIMD3(0, 0.12, 0)) - 0.12, head = simd_length(p - SIMD3(0, 0.30, 0)) - 0.08
                    let a = SIMD3<Float>(0.08, 0.16, 0), b = SIMD3<Float>(0.24, 0.24, 0.02), ab = b - a
                    let t = max(0, min(1, simd_dot(p - a, ab) / simd_dot(ab, ab)))
                    let arm = simd_length(p - (a + ab * t)) - 0.03
                    func smin(_ x: Float, _ y: Float, _ k: Float) -> Float { let h = max(k - abs(x - y), 0) / k; return min(x, y) - h * h * k * 0.25 }
                    return smin(smin(body, head, 0.03), arm, 0.02)
                }
                let probe: ([SIMD3<Float>]) -> [Float] = { $0.map(figure) }
                let box = (SIMD3<Double>(-0.15, -0.03, -0.15), SIMD3<Double>(0.30, 0.41, 0.15))
                var runs: [(BlobFit.Report, Double)] = []
                for e in [BlobFit.Engine.cpu, .gpuOneByOne, .gpu] {
                    let t0 = Date()
                    let r = BlobFit.fit(probe: probe, box: box, count: 30, k: 0.003, samples: 30_000, engine: e) { _ in }
                    runs.append((r, Date().timeIntervalSince(t0)))
                }
                let (cpu, tc) = runs[0], (one, t1) = runs[1], (bat, tb) = runs[2]
                func close(_ r: BlobFit.Report) -> Bool { r.meanIn < cpu.meanIn * 1.15 + 0.00005 && r.p95In < cpu.p95In * 1.15 + 0.0001 }
                let checks = (one.log + bat.log).filter { $0.hasPrefix("GPU check") }
                let ok = cpu.meanIn < 0.002 && one.engine == "GPU" && bat.engine == "GPU" && close(one) && close(bat)
                    && checks.count == 4 && !checks.contains { $0.contains("FAILED") }
                lines.append(String(format: "%@ blob fit on the GPU: a small figure, 30 blobs; surface error mean / 95%%: CPU %.3f / %.3f mm (%d blobs, %.1f s), GPU one by one %.3f / %.3f mm (%d, %.1f s), GPU in batches %.3f / %.3f mm (%d, %.1f s; %.1fx); %@",
                                    ok ? "ok  " : "FAIL", cpu.meanIn * 1000, cpu.p95In * 1000, cpu.blobs.count, tc, one.meanIn * 1000, one.p95In * 1000, one.blobs.count, t1,
                                    bat.meanIn * 1000, bat.p95In * 1000, bat.blobs.count, tb, tc / max(tb, 1e-3), checks.joined(separator: "; ")))
                allOK = allOK && ok
            }
            // ------------------------------------------------------------ adaptive bricks (Adaptive.swift)
            // 24 goop blobs in one group, baked at 256 both ways (every kept brick full; then each as coarse as its values
            // allow). The CPU's lookup on each (sample) must agree within the tolerance everywhere; the GPU's (meshDist,
            // through the renderer) must equal the CPU's on the adaptive one; across brick faces the field may jump by no
            // more than the tolerance. Then what it saved.
            do {
                var rng = SplitMix(777)
                func u() -> Double { rng.uniform() }
                var d = SceneDoc(); d.settings.floor = false; d.settings.water = false; d.lights = []
                var g = CSGGroup(); g.id = "Gadapt"; g.name = "Adaptive"; g.bake = 256
                d.groups = [g]
                d.parts = (0..<24).map { _ in
                    var e = Part(type: "ellipsoid"); e.pos = [0.2 * u() - 0.1, 0.2 * u(), 0.2 * u() - 0.1]
                    e.size = [0.02 + 0.04 * u(), 0.02 + 0.04 * u(), 0.02 + 0.04 * u()]; e.rot = [360 * u(), 360 * u(), 360 * u()]
                    e.style = "goop"; e.blend = 0.01; e.round = 0; e.parent = "Gadapt"; return e
                }
                let sB = AppState(fresh: true); sB.load(d, url: nil); sB.bakes.bakeAllNow()
                let sub = GroupBaker.subtree(d, "Gadapt")
                let sF = AppState(fresh: true); sF.load(sub, url: nil)
                let rF = makeRenderer(sF)
                rF?.gridTargetCells = 262_144                       // as the bake's own measuring renderer
                if let va = sB.bakes.ready("Gadapt"), let rB = makeRenderer(sB), let rF, let dev = sF.meshes.device,
                   let vf = GroupBaker.bake(sub, resolution: 256, key: "full", device: dev, probeAt: { m in rF.gridMargin = m; return { rF.sdfProbe($0) } },
                                            joinZone: 0, adaptive: false, progress: { _ in }) {
                    let cells = SIMD3<Float>(va.grid.cells), cell = va.grid.cell
                    // points all over the kept bricks and the coarse grid alike
                    let gpts = (0..<60_000).map { _ in SIMD3<Float>(Float(u()), Float(u()), Float(u())) * (cells - 0.01) + 0.005 }
                    // how far the field moved, as a share of what was allowed there (1 = exactly the allowance)
                    var worstFA: Float = 0
                    for q in gpts { let f = vf.sample(q); worstFA = max(worstFA, abs(va.sample(q) - f) / BrickCode.allowed(f, BrickCode.tolerance)) }
                    let world = gpts.map { va.grid.gridMin + $0 * cell }
                    let gpu = rB.sdfProbe(world)
                    var worstGC: Float = 0
                    for k in gpts.indices { worstGC = max(worstGC, abs(gpu[k] / cell - va.sample(gpts[k]))) }
                    // across brick faces: just either side of x = 8k (in cells), at random y, z
                    // between two kept bricks (where levels meet) and between a kept brick and the coarse grid
                    var worstJump: Float = 0, worstKC: Float = 0, kcAt: Float = 0
                    let B = va.grid.bricks
                    func kept(_ q: SIMD3<Float>) -> Bool {
                        let b = SIMD3<Int32>(min(Int32(q.x / 8), B.x - 1), min(Int32(q.y / 8), B.y - 1), min(Int32(q.z / 8), B.z - 1))
                        return va.index.contents().load(fromByteOffset: Int((b.z * B.y + b.y) * B.x + b.x) * 4, as: UInt32.self) != 0
                    }
                    for _ in 0..<200_000 {
                        let bx = Float(1 + Int(u() * Double(B.x - 1))) * 8
                        let y = Float(u()) * (cells.y - 0.01), z = Float(u()) * (cells.z - 0.01)
                        let a = SIMD3(bx - 0.0005, y, z), c = SIMD3(bx + 0.0005, y, z)
                        let j = abs(va.sample(a) - va.sample(c))
                        let allow = BrickCode.allowed(min(abs(va.sample(a)), abs(va.sample(c))), BrickCode.tolerance)
                        if kept(a) && kept(c) { worstJump = max(worstJump, j / allow) } else if kept(a) != kept(c), j > worstKC { worstKC = j; kcAt = va.sample(a) }
                    }
                    let lv = (0...2).map { l in (0..<(va.index.length / 4)).reduce(0) { n, b in
                        let e = va.index.contents().load(fromByteOffset: b * 4, as: UInt32.self); return n + (e != 0 && BrickCode.level(e) == l ? 1 : 0) } }
                    let tol = BrickCode.tolerance
                    let ok = worstFA <= 1.05 && worstGC < 1e-3 && worstJump <= 1.6 && va.bricks.length < vf.bricks.length && lv.reduce(0, +) == va.brickCount
                    lines.append(String(format: "%@ adaptive bricks: %d kept bricks stored %d full / %d at half / %d at quarter detail: %@ of brick data instead of %@; the field moved %.2f of its allowance at most (%.2f cells at the surface + 1%% of the distance; want <= 1); GPU = CPU lookup to %.6f cells; the jump where kept bricks meet %.2f of the allowance at most; where one meets the coarse grid %.2f cells (at a value of %.1f cells)",
                                        ok ? "ok  " : "FAIL", va.brickCount, lv[0], lv[1], lv[2], MemoryGovernor.gb(Int64(va.bricks.length)), MemoryGovernor.gb(Int64(vf.bricks.length)),
                                        worstFA, tol, worstGC, worstJump, worstKC, kcAt))
                    allOK = allOK && ok
                } else { lines.append("FAIL adaptive bricks: the bakes did not happen"); allOK = false }
            }
            // ------------------------------------------------------------ the memory governor (Memory.swift)
            // Three goop-blended spheres (the blend zone that blew a demo up to 45 GB): asked for at 1024 under a 60 MB test
            // budget, the bake must come down in resolution until it fits, and say so; asked for at 128 it must fit as is.
            do {
                let avail = MemoryGovernor.available(), phys = MemoryGovernor.physical
                var d = SceneDoc(); d.settings.floor = false; d.settings.water = false; d.lights = []
                var g = CSGGroup(); g.id = "Gmem"; g.name = "Goop"; g.style = "goop"; g.blend = 0.003
                d.groups = [g]
                d.parts = [[-0.012, 0.0, 0.0], [0.012, 0.0, 0.0], [0.0, 0.015, 0.0]].map { pos in
                    var p = Part(type: "sphere"); p.pos = pos; p.size = [0.01, 0.01, 0.01]; p.style = "goop"; p.blend = 0.003; p.parent = "Gmem"; return p
                }
                var said: [String] = []
                MemoryGovernor.testBudget = 60_000_000
                func bakeAt(_ res: Int) -> MeshVolume? {
                    let st = AppState(fresh: true); st.load(GroupBaker.subtree(d, "Gmem"), url: nil)
                    guard let r = makeRenderer(st), let dev = st.meshes.device else { return nil }
                    r.gridTargetCells = 262_144
                    return GroupBaker.bakeWithin(GroupBaker.subtree(d, "Gmem"), resolution: res, key: "memtest", device: dev,
                                                 probeAt: { m in r.gridMargin = m; return { r.sdfProbe($0) } }, joinZone: GroupBaker.joinZone(g),
                                                 name: "Goop", log: { said.append($0) }, progress: { _ in })
                }
                let big = bakeAt(1024), small = bakeAt(128)
                MemoryGovernor.testBudget = nil
                let ok = avail > 0 && avail <= phys
                    && (big.map { $0.resolution < 1024 && $0.bytes <= 60_000_000 } ?? false) && said.contains { $0.contains("instead of 1024") }
                    && (small.map { $0.resolution == 128 } ?? false)
                lines.append(String(format: "%@ memory governor: %@ free of %@ (budget now %@); goop blobs asked at 1024 under a 60 MB budget came out at %d, %@ (%@); at 128: %d",
                                    ok ? "ok  " : "FAIL", MemoryGovernor.gb(avail), MemoryGovernor.gb(phys), MemoryGovernor.gb(MemoryGovernor.jobBudget()),
                                    big?.resolution ?? 0, MemoryGovernor.gb(Int64(big?.bytes ?? 0)), said.first ?? "nothing said", small?.resolution ?? 0))
                allOK = allOK && ok
            }
            // ------------------------------------------------------------ desktop backgrounds (Desktops.swift)
            do {
                // the frame rule: a vertical monitor in a wide view keeps the view's field; a wider one narrows it to the
                // frame's share of the height. Checked against the frame drawn over the view, worked out on its own.
                let f1 = monitorFov(viewFov: 40, viewAspect: 1.6, monitorAspect: 1080.0 / 1920)
                let f2 = monitorFov(viewFov: 40, viewAspect: 1.6, monitorAspect: 16.0 / 9)
                let r1 = monitorFrameRect(viewAspect: 1.6, monitorAspect: 1080.0 / 1920), r2 = monitorFrameRect(viewAspect: 1.6, monitorAspect: 16.0 / 9)
                let okFov = abs(f1 - 40) < 1e-9 && abs(tan(f2 * .pi / 360) - r2.h * tan(20 * .pi / 180)) < 1e-12 && abs(r2.w - 1) < 1e-12 && abs(r1.h - 1) < 1e-12
                let okShape = abs(r1.w * 1.6 / r1.h - 0.5625) < 1e-12 && abs(r2.w * 1.6 / r2.h - 16.0 / 9) < 1e-12
                    && abs(r1.x - (1 - r1.w) / 2) < 1e-12 && abs(r2.y - (1 - r2.h) / 2) < 1e-12
                // a saved field of view comes back; a file without one gives 40; the default camera saves none
                var cam = OrbitCamera(); cam.set(pos: [1, 2, 3], target: [0, 0, 0]); cam.fov = 28.5
                var c2 = OrbitCamera(); if let b = try? JSONDecoder().decode(CameraState.self, from: JSONEncoder().encode(cam.state)) { c2.apply(b) }
                var c3 = OrbitCamera(); c3.fov = 70
                if let o = try? JSONDecoder().decode(CameraState.self, from: Data(#"{"pos":[1,2,3],"target":[0,0,0]}"#.utf8)) { c3.apply(o) }
                let okCam = abs(c2.fov - 28.5) < 1e-9 && c3.fov == 40 && OrbitCamera().state.fov == nil
                // the monitors: each found, with its panel's own pixels turned the way the monitor is, and a UUID of its own
                let ms = Monitor.all()
                let okMon = !ms.isEmpty && Set(ms.map(\.id)).count == ms.count
                    && ms.allSatisfy { $0.pixelW > 0 && $0.pixelH > 0 && ($0.pixelH > $0.pixelW) == ($0.frame.height > $0.frame.width) && $0.menuShare >= 0 && $0.menuShare < 0.1 }
                let ok = okFov && okShape && okCam && okMon
                lines.append("\(ok ? "ok  " : "FAIL") desktops: the monitor's frame and the render's field agree (vertical keeps 40, 16:9 in a 1.6 view gives \(String(format: "%.3f", f2))), a saved field of view round-trips, \(ms.count) monitors: "
                             + ms.map { "\($0.name) \($0.pixelW)x\($0.pixelH) menu bar \(String(format: "%.3f", $0.menuShare))\($0.main ? " main" : "")" }.joined(separator: ", "))
                allOK = allOK && ok
            }
            // ------------------------------------------------------------ the Fusion 360 Gallery test (only where its data is kept)
            do {
                let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Chimera Modeler/fusion-gallery")
                let dir = FileManager.default.fileExists(atPath: docs.path) ? docs : AppState.folder.appendingPathComponent("fusion-gallery")
                let jd = dir.appendingPathComponent("json"), od = dir.appendingPathComponent("obj")
                let files = ((try? FileManager.default.contentsOfDirectory(atPath: jd.path)) ?? []).filter { $0.hasSuffix(".json") }.sorted().prefix(50)
                if files.isEmpty { lines.append("skip fusion gallery: no local data (non-commercial licence: never shipped)") }
                else {
                    var ious: [Double] = []
                    var rng = SplitMix(2112)
                    for f in files {
                        let id = (f as NSString).deletingPathExtension
                        guard let data = try? Data(contentsOf: jd.appendingPathComponent(f)), let obj = try? String(contentsOfFile: od.appendingPathComponent(id + ".obj").path, encoding: .utf8) else { continue }
                        let tris = ReferenceSolid.triangles(obj: obj, scale: 0.01)
                        var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
                        for t in tris { lo = simd_min(lo, simd_min(t.0, simd_min(t.1, t.2))); hi = simd_max(hi, simd_max(t.0, simd_max(t.1, t.2))) }
                        let des = FusionImport.design(data)
                        state.doc.parts = des.parts; state.doc.groups = []; state.doc.settings.floor = false; state.doc.normalizeTree(); state.commit()
                        let span = (hi - lo) * 1.1, base = (lo + hi) / 2 - span / 2
                        let pts = (0..<8000).map { _ in base + span * SIMD3(rng.uniform(), rng.uniform(), rng.uniform()) }
                        let ref = ReferenceSolid.inside(pts, tris), ours = renderer.sdfProbe(pts.map { SIMD3<Float>($0) })
                        var inter = 0, uni = 0
                        for k in pts.indices { let a = ref[k], b = ours[k] < 0; if a && b { inter += 1 }; if a || b { uni += 1 } }
                        ious.append(uni > 0 ? Double(inter) / Double(uni) : 0)
                    }
                    let m = ious.reduce(0, +) / Double(max(ious.count, 1))
                    let ok = ious.count >= 40 && m >= 0.98
                    lines.append(String(format: "%@ fusion gallery: %d real designs rebuilt from their sketches and extrudes, mean overlap with Autodesk's own solids %.4f (want 0.98)", ok ? "ok  " : "FAIL", ious.count, m))
                    allOK = allOK && ok
                    state.doc.parts = []; state.commit()
                }
            }
            // ------------------------------------------------------------ sketching on a face
            do {
                func line(_ ok: Bool, _ text: String) { lines.append((ok ? "ok   " : "FAIL ") + text); allOK = allOK && ok }
                // the rotation made from a normal carries the part's own z onto it, at any angle
                var worstN = 0.0
                var rng = SplitMix(31)
                for k in 0..<40 {
                    var n = simd_normalize(SIMD3(rng.uniform() - 0.5, rng.uniform() - 0.5, rng.uniform() - 0.5))
                    if k == 0 { n = SIMD3(0, 1, 0) } else if k == 1 { n = SIMD3(0, -1, 0) } else if k == 2 { n = simd_normalize(SIMD3(0.001, 1, 0)) }
                    let x = abs(n.y) < 0.99 ? simd_normalize(simd_cross(SIMD3(0, 1, 0), n)) : SIMD3(1, 0, 0), y = simd_cross(n, x)
                    let R = rotationXYZ(eulerXYZ([[x.x, y.x, n.x], [x.y, y.y, n.y], [x.z, y.z, n.z]]))
                    worstN = max(worstN, simd_length(SIMD3(R[0][2], R[1][2], R[2][2]) - n))
                }
                line(worstN < 1e-3, String(format: "sketch on a face: the plane's normal from 40 directions, the part's z lands on it (within %.5f; angles kept to 0.01 degree)", worstN))
                // the GPU's normal on a box's top, then a 10 mm hole sketched there and cut 5 mm deep
                state.doc.parts = []; state.doc.lights = []; state.doc.groups = []
                var box = Part(type: "box"); box.pos = [0, 0.05, 0]; box.size = [0.1, 0.05, 0.1]; box.round = 0
                state.doc.parts = [box]; state.doc.normalizeTree(); state.commit()
                let hit = renderer.pick(ro: SIMD3(0.02, 1, 0.01), rd: SIMD3(0, -1, 0))
                let nOK = hit.normal.map { simd_length($0 - SIMD3(0, 1, 0)) < 1e-3 } ?? false
                if let i = hit.index, let hp = hit.point, let n = hit.normal {
                    state.sketchOnFace(part: i, point: hp, normal: n)
                    if let ctl = state.sketcher {
                        ctl.apply { s in s.addCircle(centre: s.addPoint(0, 0), r: 0.005) }
                        if let k = state.doc.parts.firstIndex(where: { $0.id == ctl.partId }) {
                            state.doc.parts[k].op = "subtract"; state.doc.parts[k].extrude = { var e = ExtrudeSpec(); e.mode = "one"; e.d1 = -0.005; return e }()
                            state.doc.parts[k].extrude?.mode = "two"; state.doc.parts[k].extrude?.d1 = 0.001; state.doc.parts[k].extrude?.d2 = 0.005
                            state.doc.parts[k].fitToSketch(); state.commit()
                        }
                        ctl.finish()
                    }
                }
                let down = renderer.pick(ro: SIMD3(0.02, 1, 0.01), rd: SIMD3(0, -1, 0))
                let beside = renderer.pick(ro: SIMD3(0.04, 1, 0.01), rd: SIMD3(0, -1, 0))
                line(nOK && abs((down.point?.y ?? 0) - 0.095) < 2e-4 && abs((beside.point?.y ?? 0) - 0.1) < 2e-4,
                     String(format: "sketch on a face: the box top's normal straight up; a 10 mm hole sketched there and cut 5 mm: its floor at %.4f m, the top beside it at %.4f m", down.point?.y ?? -1, beside.point?.y ?? -1))
                state.doc.parts = []; state.commit()
            }
            // ------------------------------------------------------------ the ocean (Ocean.swift), stage by stage
            do {
                func line(_ ok: Bool, _ text: String) { lines.append((ok ? "ok   " : "FAIL ") + text); allOK = allOK && ok }
                let N = OceanField.N
                // 1. the FFT's convention: one wave 4 cycles across along x (and its mirror) -> 2 cos(2 pi 4 x / N), the same
                //    down every row; the same along z; i kx times it -> its x derivative (the sign every slope rests on)
                let setup = OceanField.makeSetup()
                var re = [Double](repeating: 0, count: N * N), im = re
                re[4] = 1; re[N - 4] = 1
                OceanField.inverseFFT(&re, &im, setup: setup)
                var okX = abs(re[0] - 2) < 1e-9 && abs(re[32] + 2) < 1e-9 && abs(re[77 * N + 32] + 2) < 1e-9 && im.allSatisfy { abs($0) < 1e-9 }
                re = [Double](repeating: 0, count: N * N); im = re
                re[4 * N] = 1; re[(N - 4) * N] = 1
                OceanField.inverseFFT(&re, &im, setup: setup)
                okX = okX && abs(re[0] - 2) < 1e-9 && abs(re[32 * N] + 2) < 1e-9 && abs(re[32 * N + 77] + 2) < 1e-9
                // slope: F = i kx h with kx = +-2 pi 4 / N (per texel): i k (1) at +4, i (-k) (1) at -4
                let kk = 2 * Double.pi * 4 / Double(N)
                re = [Double](repeating: 0, count: N * N); im = re
                im[4] = kk; im[N - 4] = -kk
                OceanField.inverseFFT(&re, &im, setup: setup)
                let wantSlope = -2 * kk * sin(kk * 10)            // d/dx of 2 cos(k x) at x = 10 texels
                okX = okX && abs(re[10] - wantSlope) < 1e-9
                OceanField.freeSetup(setup)
                line(okX, "ocean: the inverse FFT's axes, scale and sign (a single wave along x, along z, and its slope)")
                // 2. the generated sea, U 8 m/s, fetch 120 km, wind toward 30 degrees
                let f = OceanField(OceanSpec(wind: 8, windDir: 30, fetchKm: 120, seed: 0))
                line(abs(f.fieldVarianceSpatial / f.fieldVarianceSpectral - 1) < 1e-6,
                     String(format: "ocean: Parseval: the height's variance over the grids %.6f = the sum of |h|^2 %.6f", f.fieldVarianceSpatial, f.fieldVarianceSpectral))
                line(abs(f.bandVarianceGrid / f.bandVarianceQuad - 1) < 0.08,
                     String(format: "ocean: the grids hold the spectrum: %.5f m^2 on the grids vs %.5f m^2 by quadrature of S(w) over the same band", f.bandVarianceGrid, f.bandVarianceQuad))
                line(abs(f.fieldVarianceSpectral / f.bandVarianceGrid - 1) < 0.25,
                     String(format: "ocean: this seed's sea has %.5f m^2 (random amplitudes; expected %.5f)", f.fieldVarianceSpectral, f.bandVarianceGrid))
                var dd = f.meanDirection - 30
                while dd > 180 { dd -= 360 }; while dd < -180 { dd += 360 }
                line(abs(dd) < 3, String(format: "ocean: the waves run with the wind: mean direction %.1f degrees (wind 30)", f.meanDirection))
                // Hs against the fetch-limited growth law gHs/U^2 = 1.6e-3 sqrt(gF/U^2) (Coastal Engineering Manual): a
                // sanity check of the spectrum's scale (the two fits differ by about a quarter)
                let hsLaw = 1.6e-3 * (9.81 * 120000 / 64).squareRoot() * 64 / 9.81
                line(f.hs / hsLaw > 0.7 && f.hs / hsLaw < 1.5, String(format: "ocean: significant wave height %.2f m (growth law %.2f m); peak wavelength %.1f m", f.hs, hsLaw, f.peakWavelength))
                // whitecaps calibrated to the measurements: the threshold for 1.8% (12 m/s) leaves 1.8% of fresh points under it
                let w12 = OceanField.whitecapCoverage(12)
                let thrW = f.foldThreshold(coverage: w12, amp: 1, chop: 0.8)
                var under = 0
                var rngW = SplitMix(99)
                for _ in 0..<20000 { if f.surface(at: SIMD2(rngW.uniform(), rngW.uniform()) * f.L[0], amp: 1, chop: 0.8, newton: 1).jacobian < thrW { under += 1 } }
                let frac = Double(under) / 20000
                line(abs(w12 - 0.0179) < 0.0005 && abs(frac / w12 - 1) < 0.2,
                     String(format: "ocean: whitecaps at 12 m/s cover %.2f%% (Monahan and O'Muircheartaigh: %.2f%%); fold threshold J < %.3f", frac * 100, w12 * 100, thrW))
                // 3. each map against its neighbour's finite differences (cascades 0 and 1: their bands sit well under
                //    the grid's limit): slope x/z vs d eta, dDx/dx vs d Dx/dx, dDx/dz vs d Dx/dz
                func corr(_ a: [Double], _ b: [Double]) -> Double {
                    let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
                    var sab = 0.0, saa = 0.0, sbb = 0.0
                    for i in a.indices { sab += (a[i] - ma) * (b[i] - mb); saa += (a[i] - ma) * (a[i] - ma); sbb += (b[i] - mb) * (b[i] - mb) }
                    return sab / max((saa * sbb).squareRoot(), 1e-30)
                }
                var worst = 1.0
                for cc in 0..<2 {
                    let A = f.maps[cc * 2], B = f.maps[cc * 2 + 1], h = f.L[cc] / Double(N)
                    func at(_ m: [SIMD4<Float>], _ x: Int, _ z: Int) -> SIMD4<Double> { let v = m[(z & (N - 1)) * N + (x & (N - 1))]; return SIMD4(Double(v.x), Double(v.y), Double(v.z), Double(v.w)) }
                    var fdSx = [Double](), mapSx = [Double](), fdSz = [Double](), mapSz = [Double](), fdDxx = [Double](), mapDxx = [Double](), fdDxz = [Double](), mapDxz = [Double]()
                    for z in stride(from: 0, to: N, by: 3) { for x in stride(from: 0, to: N, by: 3) {
                        fdSx.append((at(A, x + 1, z).y - at(A, x - 1, z).y) / (2 * h)); mapSx.append(at(B, x, z).x)
                        fdSz.append((at(A, x, z + 1).y - at(A, x, z - 1).y) / (2 * h)); mapSz.append(at(B, x, z).y)
                        fdDxx.append((at(A, x + 1, z).x - at(A, x - 1, z).x) / (2 * h)); mapDxx.append(at(B, x, z).z)
                        fdDxz.append((at(A, x, z + 1).x - at(A, x, z - 1).x) / (2 * h)); mapDxz.append(at(A, x, z).w)
                    } }
                    worst = min(worst, corr(fdSx, mapSx), corr(fdSz, mapSz), corr(fdDxx, mapDxx), corr(fdDxz, mapDxz))
                }
                line(worst > 0.97, String(format: "ocean: slopes and the displacement's derivatives match finite differences of the maps (worst correlation %.4f)", worst))
                // 4. crests fold, troughs don't: the Jacobian falls where the sea stands high (Gerstner's sense of chop)
                var hs = [Double](), js = [Double]()
                var rng = SplitMix(7)
                for _ in 0..<3000 { let X = SIMD2(rng.uniform() * 400, rng.uniform() * 400); let r = f.surface(at: X, amp: 1, chop: 1); hs.append(r.height); js.append(r.jacobian) }
                let cj = corr(hs, js)
                line(cj < -0.3, String(format: "ocean: whitecaps belong on crests: correlation of height and Jacobian %.3f (want clearly negative)", cj))
                // 5. the normal, a second way: finite differences of the height over world points (undoing the chop with
                //    6 steps) against the analytic normal of the displaced surface
                var errSum = 0.0, tiltSum = 0.0
                for _ in 0..<400 {
                    let X = SIMD2(rng.uniform() * 400, rng.uniform() * 400), e = 0.02
                    let n = f.surface(at: X, amp: 1, chop: 1, newton: 5).normal
                    let hx = (f.surface(at: X + SIMD2(e, 0), amp: 1, chop: 1, newton: 5).height - f.surface(at: X - SIMD2(e, 0), amp: 1, chop: 1, newton: 5).height) / (2 * e)
                    let hz = (f.surface(at: X + SIMD2(0, e), amp: 1, chop: 1, newton: 5).height - f.surface(at: X - SIMD2(0, e), amp: 1, chop: 1, newton: 5).height) / (2 * e)
                    let nfd = simd_normalize(SIMD3(-hx, 1, -hz))
                    errSum += acos(min(1, simd_dot(n, nfd))); tiltSum += acos(min(1, n.y))
                }
                line(errSum / tiltSum < 0.2, String(format: "ocean: the analytic normal vs finite differences of the surface: mean error %.2f degrees on a mean tilt of %.2f", errSum / 400 * 180 / .pi, tiltSum / 400 * 180 / .pi))
                // 6. the GPU reads the same sea: straight down onto it (no blur), its height, normal and Jacobian at 24
                //    points against the CPU's twin; then slanting rays land on the surface (the march and its halving)
                state.doc.parts = []; state.doc.lights = []
                state.doc.settings.floor = true; state.doc.settings.floorY = 0; state.doc.settings.water = true
                state.doc.settings.waterWaves = 1; state.doc.settings.waterChop = 1; state.doc.settings.waterWind = 8
                state.doc.settings.waterWindDir = 30; state.doc.settings.waterFetch = 120; state.doc.settings.waterSeed = 0; state.doc.settings.waterFoam = 1
                state.commit()
                var dH = 0.0, dHit = 0.0, dN = 0.0, dJ = 0.0, got = 0
                for _ in 0..<24 {
                    let X = SIMD2(rng.uniform() * 300 - 150, rng.uniform() * 300 - 150)
                    guard let s = renderer.seaProbe(ro: SIMD3(X.x, 20, X.y), rd: SIMD3(0, -1, 0)) else { continue }
                    got += 1
                    let cpu = f.surface(at: X, amp: 1, chop: 1, newton: 2), cpu1 = f.surface(at: X, amp: 1, chop: 1, newton: 1)
                    dH = max(dH, abs(s.height - cpu.height)); dHit = max(dHit, abs(s.point.y - cpu1.height))
                    dN = max(dN, acos(min(1, simd_dot(simd_normalize(s.normal), cpu.normal))) * 180 / .pi); dJ = max(dJ, abs(s.jacobian - cpu.jacobian))
                }
                line(got == 24 && dH < 2e-3 && dHit < 3e-3 && dN < 0.3 && dJ < 2e-3,
                     String(format: "ocean: GPU = CPU straight down (%d of 24): height within %.4f m, the hit within %.4f m, normal within %.3f degrees, Jacobian within %.4f", got, dH, dHit, dN, dJ))
                var dSlant = 0.0, gotS = 0
                for k in 0..<16 {
                    let a = Double(k) * 0.39, ro = SIMD3(cos(a) * 40, 6.0, sin(a) * 40), rd = simd_normalize(SIMD3(-cos(a) * 40, -6.0 - Double(k % 4), -sin(a) * 40))
                    guard let s = renderer.seaProbe(ro: ro, rd: rd) else { continue }
                    gotS += 1
                    dSlant = max(dSlant, abs(s.point.y - f.surface(at: SIMD2(s.point.x, s.point.z), amp: 1, chop: 1, newton: 1).height))
                }
                line(gotS == 16 && dSlant < 6e-3, String(format: "ocean: slanting rays land on the waves (%d of 16): within %.4f m of the surface", gotS, dSlant))
                // 7. far water: a pixel 4 m wide can't show the small waves, so their slope variance becomes roughness; with
                //    everything averaged away, the total slope variance against Cox and Munk's sun-glitter measurements
                //    (0.003 + 5.12e-3 U, clean sea): a sanity check of the slopes' scale
                let near = renderer.seaProbe(ro: SIMD3(3, 20, 5), rd: SIMD3(0, -1, 0), footprint: 1e-6)?.variance ?? -1
                let far = renderer.seaProbe(ro: SIMD3(3, 20, 5), rd: SIMD3(0, -1, 0), footprint: 0.2)?.variance ?? -1
                let all = renderer.seaProbe(ro: SIMD3(3, 20, 5), rd: SIMD3(0, -1, 0), footprint: 1e4)?.variance ?? -1
                let cox = 0.003 + 5.12e-3 * 8
                let wantAll = f.tailSlopeVar + f.slopeVarianceGrid
                line(abs(near / f.tailSlopeVar - 1) < 0.01 && far > near && all > far && abs(all / wantAll - 1) < 0.01,
                     String(format: "ocean: roughness grows with distance: slope variance %.4f (sharp = the tail past the grids %.4f) -> %.4f (4 m pixel) -> %.4f (all averaged = tail + grids %.4f)", near, f.tailSlopeVar, far, all, wantAll))
                line(all / cox > 0.5 && all / cox < 2,
                     String(format: "ocean: the slopes' scale against Cox and Munk's sun-glitter measurements: %.4f vs %.4f (0.003 + 5.12e-3 U)", all, cox))
                state.doc.settings.water = false; state.doc.settings.floor = false
                state.commit()
            }
            // ------------------------------------------------------------ terrain (Terrain.swift)
            do {
                func line(_ ok: Bool, _ text: String) { lines.append((ok ? "ok   " : "FAIL ") + text); allOK = allOK && ok }
                var spec = TerrainSpec()
                spec.seed = 11
                let a = TerrainField(spec, res: 256), b = TerrainField(spec, res: 256)
                line(a.height == b.height && a.flow == b.flow, "terrain: the same spec makes the same land (seeded; a saved scene reopens identical)")
                line(a.erodedVolume > 0 && a.depositedVolume > 0.3 * a.erodedVolume && a.depositedVolume <= a.erodedVolume * 1.0001,
                     String(format: "terrain: rain moved earth: %d drops eroded %.2f and laid down %.2f (never more than taken)", a.droplets, a.erodedVolume, a.depositedVolume))
                // water gathers low: the flow in the lowest fifth of the land against the highest fifth
                let idx = a.height.indices.sorted { a.height[$0] < a.height[$1] }, n5 = idx.count / 5
                let low = idx.prefix(n5).reduce(0.0) { $0 + Double(a.flow[$1]) } / Double(n5), high = idx.suffix(n5).reduce(0.0) { $0 + Double(a.flow[$1]) } / Double(n5)
                line(low > high * 1.3, String(format: "terrain: water gathers in the low ground: mean flow %.3f low vs %.3f high", low, high))
                // scree: weathering leaves fewer faces steeper than the talus
                func steep(_ f: TerrainField, _ lim: Float) -> Double {
                    var c = 0
                    for y in 0..<(f.res - 1) { for x in 0..<(f.res - 1) { let k = y * f.res + x; if max(abs(f.height[k + 1] - f.height[k]), abs(f.height[k + f.res] - f.height[k])) > lim { c += 1 } } }
                    return Double(c) / Double(f.res * f.res)
                }
                var s0 = spec; s0.scree = 0; var s1 = spec; s1.scree = 1
                let f0 = TerrainField(s0, res: 256), f1 = TerrainField(s1, res: 256), lim = TerrainField.talus(1, 256) * 1.5
                line(steep(f1, lim) < steep(f0, lim) * 0.6, String(format: "terrain: scree softens the cliffs: %.2f%% of faces too steep to hold with no weathering, %.2f%% with it", steep(f0, lim) * 100, steep(f1, lim) * 100))
                // the GPU stands on the same ground: straight down and slanting, the hit against the CPU's own reading
                state.doc.parts = []; state.doc.lights = []; state.doc.groups = []
                state.doc.settings.floor = false; state.doc.settings.water = false
                var tp = Part(type: "terrain"); tp.pos = [0, 3, 0]; tp.size = [20, 3, 20]; tp.terrain = spec
                state.doc.parts = [tp]; state.doc.normalizeTree(); state.commit()
                guard let field = state.terrains.fields(for: state.doc.parts)[tp.id] else { line(false, "terrain: no field made"); throw CancellationError() }
                var worst = 0.0, hits = 0
                var rng = SplitMix(5)
                for k in 0..<40 {
                    let x = rng.uniform() * 36 - 18, z = rng.uniform() * 36 - 18
                    let ro: SIMD3<Double>, rd: SIMD3<Double>
                    if k < 20 { ro = SIMD3(x, 12, z); rd = SIMD3(0, -1, 0) }
                    else { ro = SIMD3(x + 14, 14, z + 9); rd = simd_normalize(SIMD3(-14, -14 + rng.uniform() * 8, -9)) }
                    let r = renderer.pick(ro: ro, rd: rd)
                    guard r.kind == .part, let p = r.point else {
                        // a miss must be a true one: walk the ray on the CPU in 2 cm steps through the box
                        var t = 0.0, under = false
                        while t < 60 && !under {
                            let q = ro + rd * t
                            if abs(q.x) < 20 && abs(q.z) < 20 && q.y < 2 * 3 * field.heightAt(u: q.x / 40 + 0.5, v: q.z / 40 + 0.5) { under = true }
                            t += 0.02
                        }
                        if under { worst = 99 }
                        continue
                    }
                    hits += 1
                    let want = 0 + 2 * 3 * field.heightAt(u: p.x / 40 + 0.5, v: p.z / 40 + 0.5)   // pos.y - size.y + 2 size.y h
                    worst = max(worst, abs(p.y - want))
                }
                line(hits >= 20 && worst < 0.01, String(format: "terrain: GPU hits land on the CPU's ground (%d of 40, straight down and slanting; every miss a true one): within %.4f m", hits, worst))
                // forests: the ecosystem's rules hold for every tree placed, and the GPU's trees stand where the slots say
                var fs = ForestSpec(); fs.on = tp.id; fs.spacing = 0.5; fs.height = 0.6; fs.treeline = 0.5; fs.maxSlope = 25; fs.density = 1
                var fp = Part(type: "forest"); fp.pos = [0, 3.3, 0]; fp.size = [20, 3.3, 20]; fp.forest = fs
                let rows = ForestBuilder.gpu(fs, forest: fp, ground: (tp, field), waterLevel: nil)
                let nx = Int(rows[0].x), sp = Double(rows[0].z), mn = SIMD2(Double(rows[1].x), Double(rows[1].y))
                var placed = 0, broken = 0
                for k in 2..<rows.count where rows[k].w != 0 {
                    placed += 1
                    let i = (k - 2) % nx, j = (k - 2) / nx
                    let wx = mn.x + (Double(i) + 0.5) * sp + Double(rows[k].x), wz = mn.y + (Double(j) + 0.5) * sp + Double(rows[k].y)
                    let u = wx / 40 + 0.5, v = wz / 40 + 0.5, h01 = field.heightAt(u: u, v: v), du = 1.0 / Double(field.res - 1)
                    let gx = (field.heightAt(u: u + du, v: v) - field.heightAt(u: u - du, v: v)) * 6 / (2 * du * 40)
                    let gz = (field.heightAt(u: u, v: v + du) - field.heightAt(u: u, v: v - du)) * 6 / (2 * du * 40)
                    let slope = atan((gx * gx + gz * gz).squareRoot()) * 180 / .pi
                    if h01 > 0.5 + 0.026 || slope > 25 + 3.01 { broken += 1 }
                }
                line(placed > 200 && broken == 0, "terrain: a forest grows only where it may: \(placed) trees, \(broken) above the tree line or on ground too steep")
                // on the floor, every slot filled; straight down onto a conifer's tip: the top tier's apex, 0.96 of its height up
                var ff = ForestSpec(); ff.kind = "conifer"; ff.spacing = 2; ff.height = 3; ff.density = 1; ff.variation = 0
                var fl = Part(type: "forest"); fl.pos = [0, 2, 0]; fl.size = [5, 2, 5]; fl.forest = ff
                state.doc.parts = [fl]; state.doc.normalizeTree(); state.commit()
                let fr = ForestBuilder.gpu(ff, forest: fl, ground: nil, waterLevel: nil)
                let fnx = Int(fr[0].x), fsp = Double(fr[0].z), fmn = SIMD2(Double(fr[1].x), Double(fr[1].y))
                var tipErr = 0.0, tips = 0
                for k in 2..<fr.count where fr[k].w > 0 {
                    let i = (k - 2) % fnx, j = (k - 2) / fnx
                    let x = fmn.x + (Double(i) + 0.5) * fsp + Double(fr[k].x), z = fmn.y + (Double(j) + 0.5) * fsp + Double(fr[k].y)
                    let r = renderer.pick(ro: SIMD3(x, 9, z), rd: SIMD3(0, -1, 0))
                    guard r.kind == .part, let p = r.point else { tipErr = 99; continue }
                    tips += 1
                    tipErr = max(tipErr, abs(p.y - 0.96 * 3 * Double(fr[k].w)))
                }
                line(fr.count - 2 == fnx * Int(fr[0].y) && tips == fnx * Int(fr[0].y) && tipErr < 0.1,
                     String(format: "forest: every slot filled on open ground, and the GPU meets each conifer's tip where its slot puts it (%d trees, within %.3f m)", tips, tipErr))
                state.doc.parts = []; state.commit()
            } catch {}
            // open water, calm, seen from straight above in that same glowing world: the surface reflects F = ((1.33-1)/(2.33))^2
            // of it, and the rest enters the matte body, which gives back its colour: F + (1 - F) x the colour (#808080)
            do {
                state.doc.parts = []; state.doc.lights = []
                state.doc.settings.floor = true; state.doc.settings.floorY = 0; state.doc.settings.water = true
                state.doc.settings.waterWaves = 0; state.doc.settings.waterColor = "#808080"
                let v = renderer.ptProbe(ro: SIMD3(0, 1, 0), rd: SIMD3(0, -1, 0), samples: 8192) { u in u.flags.z = 3; u.flags.x = 1; u.powers.x = 0; u.powers.y = 1 }
                let got = Double(v.x + v.y + v.z) / 3, F = pow(0.33 / 2.33, 2), albedo = Double(hexToLinear("#808080").x), want = F + (1 - F) * albedo
                ok = abs(got / want - 1) < 0.015
                lines.append(String(format: "%@ open water, calm, from above in a glowing world: got %.4f want F + (1-F) colour = %.4f", ok ? "ok  " : "FAIL", got, want))
                allOK = allOK && ok
                state.doc.settings.water = false; state.doc.settings.floor = false
            }
            // (10 W: a sample is capped at the firefly limit, 20, and a 100 W panel seen head-on is 31.8; both are pure white)
            panel.visible = true; panel.power = 10
            let seen = probe([panel], ro: SIMD3(0, 1, 0), rd: SIMD3(0, 1, 0), samples: 64)
            ok = abs(seen / (Le / 10) - 1) < 0.01
            lines.append(String(format: "%@ lights: a 10 W panel seen straight on glows with its radiance P/(pi area): got %.3f want %.3f", ok ? "ok  " : "FAIL", seen, Le / 10))
            allOK = allOK && ok
            state.doc.lights = []
        }
        // the caustic map's energy: a sheet of IOR-1 'glass' under an overhead sun lands as plain sunlight, 3 x (1, 0.93, 0.84)
        state.doc.settings.floor = true; state.doc.settings.lightEl = 90; state.doc.settings.sunPower = 1; state.doc.settings.sunSize = 0.5
        state.doc.parts = [P("box") { $0.size = [0.6, 0.04, 0.6]; $0.pos = [0, 0.6, 0]; $0.color = "#ffffff"; $0.mat = Mat(rough: 0, glass: 1, ior: 1) }]
        renderer.runPhotonPasses(24)
        let e = renderer.causticProbe(x: 0, z: 0, halfTexels: 24)
        let want = SIMD3<Double>(3, 2.79, 2.52)
        let cok = renderer.causticOn && abs(e.x / want.x - 1) < 0.08 && abs(e.y / want.y - 1) < 0.08 && abs(e.z / want.z - 1) < 0.08
        allOK = allOK && cok
        lines.append(String(format: "%@ caustic map: light through a flat sheet = plain sunlight  got %.3f %.3f %.3f  want 3 2.79 2.52", cok ? "ok  " : "FAIL", e.x, e.y, e.z))
        // caustics on any surface: the same sheet over a white block; the light through it lands on the block's top in the
        // hash grid, and must also add up to plain sunlight
        state.doc.parts = [P("box") { $0.size = [0.6, 0.04, 0.6]; $0.pos = [0, 0.9, 0]; $0.color = "#ffffff"; $0.mat = Mat(rough: 0, glass: 1, ior: 1); $0.group = "sheet" },
                           P("box") { $0.size = [0.5, 0.2, 0.5]; $0.pos = [0, 0.2, 0]; $0.color = "#ffffff"; $0.mat = Mat(rough: 1); $0.group = "block" }]
        renderer.runPhotonPasses(24)
        let eh = renderer.causticHashProbe(SIMD3(0, 0.4, 0), normal: SIMD3(0, 1, 0), half: 12)
        let hok = abs(eh.x / want.x - 1) < 0.08 && abs(eh.y / want.y - 1) < 0.08 && abs(eh.z / want.z - 1) < 0.08
        allOK = allOK && hok
        lines.append(String(format: "%@ caustics on a part: light through the sheet onto a block = plain sunlight  got %.3f %.3f %.3f  want 3 2.79 2.52", hok ? "ok  " : "FAIL", eh.x, eh.y, eh.z))
        // a tilted receiver: the area per cell is cell^2 / (|nx| + |ny| + |nz|); a 45-degree block top under the same sun gets
        // cos 45 of the sunlight
        state.doc.parts[1].rot = [0, 0, 45]
        renderer.runPhotonPasses(24)
        let n45 = SIMD3<Double>(-0.5.squareRoot(), 0.5.squareRoot(), 0)
        let top45 = n45 * 0.2
        let et = renderer.causticHashProbe(SIMD3(0, 0.2, 0) + top45, normal: n45, half: 8)
        let tw = want * 0.5.squareRoot()
        let tok = abs(et.x / tw.x - 1) < 0.25
        allOK = allOK && tok
        lines.append(String(format: "%@ caustics on a 45-degree face = sunlight x cos 45 (within 25%%: the grid's area estimate)  got %.3f  want %.3f", tok ? "ok  " : "FAIL", et.x, tw.x))
        let n = lines.count, bad = lines.filter { $0.hasPrefix("FAIL") }.count
        lines.insert("\(n - bad) of \(n) passed", at: 0)
        return (allOK, lines)
    }
}
