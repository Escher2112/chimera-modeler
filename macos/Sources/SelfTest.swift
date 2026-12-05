// Chimera Modeler (macOS): checks run without a window.
//   "Chimera Modeler" --selftest out.txt          the same ray checks as the web version's ?selftest, through the Metal shader
//   "Chimera Modeler" --capture out.png [--scene demo|pool|path.json] [--size 1200x800] [--path samples] [--gentle]
//   "Chimera Modeler" --bake mesh.stl --res 2048     bake a mesh into the cache (Application Support/mesh-cache), timed
import AppKit
import MetalKit
import simd

enum Headless {
    static func makeRenderer(_ state: AppState) -> Renderer? {
        let v = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: MTLCreateSystemDefaultDevice())
        return Renderer(view: v, state: state)
    }

    static func run(_ args: [String]) -> Bool {
        // A windowless app is a candidate for App Nap, which stretches short sleeps a lot: the gentle renders (which pause
        // between GPU jobs) and the bakes crawled because of it. Say this is work the user asked for.
        let headless = ["--selftest", "--capture", "--bake", "--plant", "--arch", "--scenarios"].contains { args.contains($0) }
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
        if let i = args.firstIndex(of: "--scenarios") {   // twenty scenes modelled step by step, checked after every step
            let out = i + 1 < args.count ? args[i + 1] : "scenarios"
            let ok = runScenarios(outDir: URL(fileURLWithPath: out))
            print(ok ? "PASS" : "FAIL")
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
                    let br = vs.bricks.contents().bindMemory(to: Float16.self, capacity: vs.brickCount * 729)
                    var worst = 0.0, n = 0
                    for b in 0..<Int(B.x * B.y * B.z) where ix[b] != 0 {
                        let bc = SIMD3<Float>(Float(b % Int(B.x)), Float((b / Int(B.x)) % Int(B.y)), Float(b / Int(B.x * B.y))) * 8
                        for l in 0..<729 {
                            let p = g.gridMin + (bc + SIMD3(Float(l % 9), Float((l / 9) % 9), Float(l / 81))) * g.cell
                            let want = Double(simd_length(p)) - 0.5, got = Double(Float(br[(Int(ix[b]) - 1) * 729 + l])) * Double(g.cell)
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
                        && memcmp(back.bricks.contents(), vs.bricks.contents(), vs.brickCount * 729 * 2) == 0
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
        // undo compares encoded snapshots: they must be the same bytes every time (they were not, 2026-12-05)
        do {
            state.doc = demoScene()
            state.doc.materials = starterMaterials()
            state.doc.lights = [Light("area", name: "panel", pos: [0, 2.5, 0], power: 100)]
            let ok = state.snapshotIsStable()
            allOK = allOK && ok
            lines.append("\(ok ? "ok  " : "FAIL") undo snapshot: the same scene encodes to the same bytes 20 times (17 materials, a light)")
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
            let rows = packScene(d.parts, library: d.materials, into: &out)
            var ok = rows.count == 4
            for (k, r) in rows.enumerated() {
                let m = Int(out[k * 8 + 6].x)
                let want = hexToLinear(d.parts[r].material == "gone" ? "#ffff00" : d.look(d.parts[r]).color)
                ok = ok && m >= rows.count * 8 && m + 5 < out.count && simd_distance(SIMD3(out[m].x, out[m].y, out[m].z), want) < 1e-5
            }
            let mb = Int(out[rows.firstIndex { d.parts[$0].material == "b" }! * 8 + 6].x)
            let ls = Int(out[mb + 5].x), lc = Int(out[mb + 5].y)
            ok = ok && out[mb + 1].x == 1 && lc == 1 && ls + 1 < out.count && Int(out[ls].x) == Int(out[rows.firstIndex { d.parts[$0].material == "a" }! * 8 + 6].x)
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
