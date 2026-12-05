// Chimera Modeler (macOS): checks run without a window.
//   "Chimera Modeler" --selftest out.txt          the same ray checks as the web version's ?selftest, through the Metal shader
//   "Chimera Modeler" --capture out.png [--scene demo|pool|path.json] [--size 1200x800]
import AppKit
import MetalKit
import simd

enum Headless {
    static func makeRenderer(_ state: AppState) -> Renderer? {
        let v = MTKView(frame: CGRect(x: 0, y: 0, width: 64, height: 64), device: MTLCreateSystemDefaultDevice())
        return Renderer(view: v, state: state)
    }

    static func run(_ args: [String]) -> Bool {
        if let i = args.firstIndex(of: "--selftest") {
            let out = i + 1 < args.count ? args[i + 1] : "/dev/stdout"
            let state = AppState(fresh: true)
            guard let r = makeRenderer(state) else { write("no Metal", to: out); return true }
            let (ok, lines) = selftest(state: state, renderer: r)
            write((ok ? "PASS" : "FAIL") + "\n" + lines.joined(separator: "\n") + "\n", to: out)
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
            var w = 1200, h = 800
            if let j = args.firstIndex(of: "--size"), j + 1 < args.count {
                let p = args[j + 1].split(separator: "x").compactMap { Int($0) }
                if p.count == 2 { w = p[0]; h = p[1] }
            }
            var samples = 0
            if let j = args.firstIndex(of: "--path"), j + 1 < args.count { samples = Int(args[j + 1]) ?? 256 }
            // --gentle: small GPU jobs with breaks between, so a long render leaves the Mac usable (about 1.5x slower)
            let gentle = args.contains("--gentle")
            let budget = gentle ? 12.0 : 60.0, pause = gentle ? 8.0 : 0.0
            let t0 = Date()
            guard let r = makeRenderer(state),
                  let img = samples > 0 ? r.renderPath(width: w, height: h, samples: samples, budgetMs: budget, pauseMs: pause) : r.capture(width: w, height: h),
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
        // the caustic map's energy: a sheet of IOR-1 'glass' under an overhead sun lands as plain sunlight, 3 x (1, 0.93, 0.84)
        state.doc.settings.floor = true; state.doc.settings.lightEl = 90; state.doc.settings.sunPower = 1; state.doc.settings.sunSize = 0.5
        state.doc.parts = [P("box") { $0.size = [0.6, 0.04, 0.6]; $0.pos = [0, 0.6, 0]; $0.color = "#ffffff"; $0.mat = Mat(rough: 0, glass: 1, ior: 1) }]
        renderer.runPhotonPasses(24)
        let e = renderer.causticProbe(x: 0, z: 0, halfTexels: 24)
        let want = SIMD3<Double>(3, 2.79, 2.52)
        let cok = renderer.causticOn && abs(e.x / want.x - 1) < 0.08 && abs(e.y / want.y - 1) < 0.08 && abs(e.z / want.z - 1) < 0.08
        allOK = allOK && cok
        lines.append(String(format: "%@ caustic map: light through a flat sheet = plain sunlight  got %.3f %.3f %.3f  want 3 2.79 2.52", cok ? "ok  " : "FAIL", e.x, e.y, e.z))
        let n = lines.count, bad = lines.filter { $0.hasPrefix("FAIL") }.count
        lines.insert("\(n - bad) of \(n) passed", at: 0)
        return (allOK, lines)
    }
}
