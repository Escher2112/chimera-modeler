// Chimera Modeler (macOS): procedural architecture. Columns of the four classical orders, vases turned on a lathe, and
// balustrades, built from a handful of numbers and added to the scene as mesh parts (Y up, metres, standing on y = 0).
// Every piece is a closed solid of its own (an OBJ object), so the bake treats each as one and their union is the shape.
// The Python version used to build the Roman Daydream remake is examples/roman/architecture.py; this is the same idea,
// grown into a designer (ArchitectureView).
import Foundation
import simd

enum ArchKind: String, CaseIterable, Identifiable { case column, vase, balustrade; var id: String { rawValue } }
enum ColumnOrder: String, CaseIterable, Identifiable { case tuscan, doric, ionic, corinthian; var id: String { rawValue } }
enum ColumnBase: String, CaseIterable, Identifiable { case none, tuscan, attic; var id: String { rawValue } }
enum VaseShape: String, CaseIterable, Identifiable { case urn, amphora, krater, goblet; var id: String { rawValue } }

struct ArchSpec: Equatable, Codable {
    var kind = ArchKind.column.rawValue
    // column
    var order = ColumnOrder.ionic.rawValue
    var height = 4.0                  // metres, plinth to the top of the capital
    var radius = 0.25                 // the shaft's radius at the bottom
    var taper = 0.14                  // how much narrower the top of the shaft is (entasis), 0..0.3
    var flutes = 24                   // 0 = a smooth shaft
    var fluteDepth = 0.07             // the flutes' depth, as a share of the radius
    var base = ColumnBase.attic.rawValue
    var plinth = true
    var voluteSize = 1.0              // Ionic and Corinthian scrolls, relative
    var leafRows = 2                  // Corinthian acanthus rows
    // vase
    var shape = VaseShape.urn.rawValue
    var vaseHeight = 0.6
    var belly = 0.3                   // the widest radius
    var neck = 0.22                   // the radius at the neck
    var foot = 0.17                   // the radius of the foot
    var handles = true
    // balustrade
    var length = 3.0
    var balusters = 9
    var railHeight = 0.95

    // each order and each vase shape arrives with its own proportions; sliders can change anything afterwards
    mutating func setOrder(_ o: String) {
        order = o
        switch ColumnOrder(rawValue: o) ?? .ionic {
        case .tuscan: flutes = 0; base = "tuscan"; plinth = true; taper = 0.18
        case .doric: flutes = 20; fluteDepth = 0.09; base = "none"; plinth = false; taper = 0.2
        case .ionic: flutes = 24; fluteDepth = 0.07; base = "attic"; plinth = true; taper = 0.14
        case .corinthian: flutes = 24; fluteDepth = 0.07; base = "attic"; plinth = true; taper = 0.12
        }
    }
    mutating func setShape(_ s: String) {
        shape = s
        switch VaseShape(rawValue: s) ?? .urn {
        case .urn: vaseHeight = 0.6; belly = 0.3; neck = 0.22; foot = 0.17; handles = true
        case .amphora: vaseHeight = 1.0; belly = 0.24; neck = 0.075; foot = 0.07; handles = true
        case .krater: vaseHeight = 0.55; belly = 0.3; neck = 0.3; foot = 0.14; handles = true
        case .goblet: vaseHeight = 0.2; belly = 0.045; neck = 0.04; foot = 0.038; handles = false   // a wine goblet, real size
        }
    }

    var key: String {                 // the same design gives the same file (and the same baked field)
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]   // sorted: an unsorted encoding is not the same bytes twice
        let data = (try? e.encode(self)) ?? Data()
        var h: UInt64 = 1469598103934665603
        for b in data { h = (h ^ UInt64(b)) &* 1099511628211 }
        return "\(kind)-" + String(h % 0xFFFFFFFF, radix: 36)
    }
}

enum ArchBuilder {
    typealias Tris = [SIMD3<Float>]
    static func f(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Float> { SIMD3(Float(x), Float(y), Float(z)) }

    // a surface of revolution about Y: profile from the bottom centre (r = 0) round to the top centre (r = 0);
    // radius(r, y, angle) may reshape it (flutes)
    static func lathe(_ profile: [(Double, Double)], seg: Int = 64, radius: ((Double, Double, Double) -> Double)? = nil) -> Tris {
        var rings: [[SIMD3<Float>]] = []
        for (r, y) in profile {
            rings.append((0..<seg).map { k in
                let a = 2 * Double.pi * Double(k) / Double(seg)
                let rr = radius?(r, y, a) ?? r
                return f(rr * cos(a), y, rr * sin(a))
            })
        }
        var t: Tris = []
        for i in 0..<(rings.count - 1) {
            let A = rings[i], B = rings[i + 1]
            for k in 0..<seg {
                let j = (k + 1) % seg
                t += [A[k], B[k], B[j], A[k], B[j], A[j]]
            }
        }
        return t
    }
    static func box(_ c: SIMD3<Double>, _ h: SIMD3<Double>) -> Tris {
        var v: [SIMD3<Float>] = []
        for sx in [-1.0, 1] { for sy in [-1.0, 1] { for sz in [-1.0, 1] { v.append(f(c.x + sx * h.x, c.y + sy * h.y, c.z + sz * h.z)) } } }
        let q = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
        return q.flatMap { [v[$0.0], v[$0.1], v[$0.2], v[$0.0], v[$0.2], v[$0.3]] }
    }
    // a tube along a path, capped; radius(t) for t in 0...1
    static func sweep(_ path: [SIMD3<Double>], radius: (Double) -> Double, sides: Int = 10) -> Tris {
        guard path.count >= 2 else { return [] }
        var rings: [[SIMD3<Float>]] = []
        for (i, p) in path.enumerated() {
            let d = simd_normalize(path[min(i + 1, path.count - 1)] - path[max(i - 1, 0)])
            let (x, y) = PlantGrower.frame(d)
            let r = radius(Double(i) / Double(path.count - 1))
            rings.append((0..<sides).map { s in
                let a = 2 * Double.pi * Double(s) / Double(sides)
                return PlantGrower.f3(p + (x * cos(a) + y * sin(a)) * r)
            })
        }
        var t: Tris = []
        for i in 0..<(rings.count - 1) {
            for s in 0..<sides {
                let j = (s + 1) % sides
                t += [rings[i][s], rings[i + 1][s], rings[i + 1][j], rings[i][s], rings[i + 1][j], rings[i][j]]
            }
        }
        for (ring, c) in [(rings[0], path[0]), (rings[rings.count - 1], path[path.count - 1])] {
            for s in 0..<sides { t += [PlantGrower.f3(c), ring[s], ring[(s + 1) % sides]] }
        }
        return t
    }
    // a flat spiral scroll (a volute): starts at radius r0 and winds inward, in the plane spanned by u and v around c
    static func volute(_ c: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>, r0: Double, thick: Double, turns: Double = 1.6) -> Tris {
        let pts = (0..<90).map { k -> SIMD3<Double> in
            let phi = Double(k) / 89 * turns * 2 * .pi
            let r = r0 * exp(-0.16 * phi)
            return c + u * (r * cos(phi + .pi / 2)) + v * (r * sin(phi + .pi / 2))
        }
        return sweep(pts, radius: { thick * (1 - 0.5 * $0) }, sides: 8)
    }

    // ---------------------------------------------------------------- columns
    static func column(_ s: ArchSpec) -> [(String, Tris)] {
        let order = ColumnOrder(rawValue: s.order) ?? .ionic
        let R = s.radius, H = s.height
        var parts: [(String, Tris)] = []
        var y = 0.0
        if s.plinth {
            parts.append(("plinth", box(SIMD3(0, R * 0.25, 0), SIMD3(R * 1.36, R * 0.25, R * 1.36))))
            y = R * 0.5
        }
        switch ColumnBase(rawValue: s.base) ?? .none {
        case .attic:                                         // torus, scotia, torus
            let b = [(0.0, y), (R * 1.2, y), (R * 1.3, y + R * 0.06), (R * 1.34, y + R * 0.16), (R * 1.3, y + R * 0.26), (R * 1.2, y + R * 0.32),
                     (R * 1.1, y + R * 0.34), (R * 1.05, y + R * 0.42), (R * 1.06, y + R * 0.5), (R * 1.13, y + R * 0.54), (R * 1.17, y + R * 0.6),
                     (R * 1.14, y + R * 0.68), (R * 1.07, y + R * 0.72), (R * 1.02, y + R * 0.76), (0, y + R * 0.76)]
            parts.append(("base", lathe(b, seg: 72))); y += R * 0.72
        case .tuscan:                                        // one torus
            let b = [(0.0, y), (R * 1.18, y), (R * 1.26, y + R * 0.12), (R * 1.26, y + R * 0.26), (R * 1.16, y + R * 0.38), (R * 1.04, y + R * 0.42), (0, y + R * 0.42)]
            parts.append(("base", lathe(b, seg: 72))); y += R * 0.38
        case .none: break
        }
        // the capital's height, by order, in radii
        let capH: Double = order == .corinthian ? 2.3 : (order == .ionic ? 1.4 : 0.9)
        let y0 = y, y1 = max(y0 + R, H - capH * R)
        let topR = R * (1 - s.taper)
        let n = max(0, s.flutes), depth = s.fluteDepth * R
        let doric = order == .doric
        func shaftR(_ r: Double, _ yy: Double, _ a: Double) -> Double {
            if r == 0 { return 0 }
            let t = (yy - y0) / (y1 - y0)
            let Rt = R - (R - topR) * pow(t, 1.4)                      // entasis: straight low down, narrowing above
            guard n > 0 else { return Rt }
            let u = (a * Double(n) / (2 * .pi)).truncatingRemainder(dividingBy: 1)
            // Doric flutes meet at sharp edges; the others leave a flat fillet between them
            let half = doric ? 0.5 : 0.42
            let g = abs(u - 0.5) < half ? (1 - pow((u - 0.5) / half, 2)).squareRoot() : 0
            let ends = min(1, (yy - y0) / (R * 0.32), (y1 - yy) / (R * 0.32))
            return Rt - depth * g * max(0, ends)
        }
        let rows = 60
        var prof: [(Double, Double)] = [(0, y0)]
        for k in 0...rows { prof.append((1, y0 + (y1 - y0) * Double(k) / Double(rows))) }
        prof.append((0, y1))
        parts.append(("shaft", lathe(prof, seg: max(64, n * 8), radius: shaftR)))
        // capitals
        let c = y1
        parts.append(("astragal", lathe([(0, c - R * 0.08), (topR * 1.02, c - R * 0.08), (topR * 1.08, c), (topR * 1.02, c + R * 0.08), (0, c + R * 0.08)], seg: 64)))
        switch order {
        case .tuscan, .doric:
            parts.append(("echinus", lathe([(0, c), (topR, c), (topR * 1.25, c + R * 0.25), (topR * 1.42, c + R * 0.45), (0, c + R * 0.45)], seg: 64)))
            parts.append(("abacus", box(SIMD3(0, c + R * 0.62, 0), SIMD3(R * 1.42, R * 0.17, R * 1.42))))
        case .ionic:
            parts.append(("echinus", lathe([(0, c + R * 0.04), (topR, c + R * 0.04), (topR * 1.22, c + R * 0.24), (topR * 1.28, c + R * 0.44), (topR * 1.2, c + R * 0.6), (0, c + R * 0.6)], seg: 64)))
            parts.append(("cushion", box(SIMD3(0, c + R * 0.84, 0), SIMD3(R * 1.44, R * 0.3, R * 0.96))))
            parts.append(("abacus", box(SIMD3(0, c + R * 1.24, 0), SIMD3(R * 1.44, R * 0.14, R * 1.44))))
            let vs = s.voluteSize
            for sx in [-1.0, 1] {
                let cx = sx * R * 1.36, cy = c + R * 0.72
                parts.append(("bolster", sweep((0...12).map { SIMD3(cx, cy, -R * 0.96 + R * 1.92 * Double($0) / 12) },
                                               radius: { R * 0.42 * vs - R * 0.1 * vs * sin(.pi * $0) }, sides: 18)))
                for sz in [-1.0, 1] {
                    parts.append(("volute", volute(SIMD3(cx, cy, sz * R * 0.98), u: SIMD3(sx, 0, 0), v: SIMD3(0, 1, 0), r0: R * 0.38 * vs, thick: R * 0.064 * vs)))
                }
            }
        case .corinthian:
            // an inverted bell wrapped in rows of acanthus leaves that curl outward, small volutes at the corners, and an
            // abacus with its corners cut
            let bellTop = c + R * 1.95
            parts.append(("bell", lathe([(0, c), (topR, c), (topR * 1.02, c + R * 0.6), (topR * 1.12, c + R * 1.3), (topR * 1.3, bellTop), (0, bellTop)], seg: 64)))
            let rowsN = max(1, min(3, s.leafRows))
            for row in 0..<rowsN {
                let count = 8
                let yb = c + R * (0.05 + 0.55 * Double(row))
                let len = R * (0.95 - 0.12 * Double(row) + 0.35 * Double(rowsN - 1 - row) * 0)
                for k in 0..<count {
                    let a = 2 * Double.pi * (Double(k) + (row % 2 == 0 ? 0 : 0.5)) / Double(count)
                    let out = SIMD3(cos(a), 0, sin(a)), tan = SIMD3(-sin(a), 0, cos(a))
                    let h = simd_normalize(SIMD3(0, 1, 0) + out * 0.22)
                    let base = SIMD3(0, yb, 0) + out * (topR * 0.98)
                    // l = -tangent, so the leaf's face points inward and its curl carries the tip outward
                    parts.append(("acanthus", PlantGrower.leaf(base: base, h: h, l: -tan, u: simd_cross(h, -tan), length: len * 1.35,
                                                              width: len * 0.62, thick: R * 0.03, curl: 0.42)))
                }
            }
            for k in 0..<4 {                                         // corner volutes on the diagonals
                let a = Double.pi / 4 + Double(k) * Double.pi / 2
                let out = SIMD3(cos(a), 0, sin(a)), tan = SIMD3(-sin(a), 0, cos(a))
                let ctr = SIMD3(0, bellTop - R * 0.22, 0) + out * (topR * 1.42)
                parts.append(("volute", volute(ctr, u: out, v: SIMD3(0, 1, 0), r0: R * 0.2 * s.voluteSize, thick: R * 0.04 * s.voluteSize, turns: 1.3)))
                _ = tan
            }
            parts.append(("abacus", box(SIMD3(0, bellTop + R * 0.12, 0), SIMD3(R * 1.5, R * 0.12, R * 1.5))))
        }
        return parts
    }

    // ---------------------------------------------------------------- vases
    static func vase(_ s: ArchSpec) -> [(String, Tris)] {
        let H = s.vaseHeight, B = s.belly, N = s.neck, F = s.foot
        var prof: [(Double, Double)]
        switch VaseShape(rawValue: s.shape) ?? .urn {
        case .urn:
            prof = [(0, 0), (F, 0), (F, 0.05 * H), (F * 0.75, 0.08 * H), (F * 0.52, 0.13 * H), (F * 0.5, 0.2 * H), (B * 0.47, 0.25 * H),
                    (B * 0.75, 0.33 * H), (B * 0.94, 0.46 * H), (B, 0.58 * H), (B * 0.96, 0.71 * H), (N * 1.1, 0.81 * H), (N, 0.88 * H),
                    (N * 0.98, 0.91 * H), (N * 1.12, 0.94 * H), (N * 1.2, 0.97 * H), (N * 1.18, 0.99 * H), (N * 1.06, H), (0, H * 0.97)]
        case .amphora:
            prof = [(0, 0), (F * 0.35, 0), (F * 0.45, 0.06 * H), (B * 0.55, 0.2 * H), (B * 0.88, 0.38 * H), (B, 0.55 * H), (B * 0.9, 0.68 * H),
                    (N * 1.3, 0.76 * H), (N, 0.82 * H), (N * 0.95, 0.94 * H), (N * 1.15, 0.97 * H), (N * 1.12, H), (0, H * 0.98)]
        case .krater:
            prof = [(0, 0), (F, 0), (F, 0.06 * H), (F * 0.55, 0.12 * H), (F * 0.5, 0.2 * H), (B * 0.55, 0.3 * H), (B * 0.8, 0.45 * H),
                    (B * 0.92, 0.62 * H), (B * 1.0, 0.8 * H), (B * 1.08, 0.94 * H), (B * 1.12, H), (B * 1.04, H), (0, H * 0.95)]
        case .goblet:
            // a hollow cup: up the outside (foot, stem with a knob, bowl), over the rim (belly = the bowl's widest, neck = the
            // rim), and back down the inside to the bowl's floor; walls 6% of the bowl's radius (at least 2.5 mm)
            let S = F * 0.16, w = max(0.0025, 0.06 * B)
            prof = [(0, 0), (F, 0), (F, 0.02 * H), (F * 0.45, 0.05 * H), (S, 0.09 * H), (S, 0.38 * H), (S * 1.9, 0.42 * H), (S, 0.46 * H),
                    (S, 0.5 * H), (B * 0.35, 0.53 * H), (B * 0.75, 0.6 * H), (B * 0.97, 0.72 * H), (B, 0.82 * H), (N, H),
                    (N - w, H), (B - w, 0.82 * H), (B * 0.97 - w, 0.72 * H), (B * 0.75 - w, 0.61 * H), (B * 0.35 - w * 0.5, 0.56 * H),
                    (0, 0.555 * H)]
        }
        var parts: [(String, Tris)] = [("body", lathe(prof, seg: 72))]
        if s.handles {
            for sx in [-1.0, 1] {
                let (r0, y0, r1, y1) = s.shape == VaseShape.amphora.rawValue
                    ? (N * 1.0, 0.92 * H, B * 0.82, 0.68 * H) : (B * 0.9, 0.5 * H, B * 0.98, 0.78 * H)
                let pts = (0...20).map { k -> SIMD3<Double> in
                    let t = Double(k) / 20
                    let bulge = sin(.pi * t) * max(B, N) * 0.28
                    return SIMD3(sx * (r0 + (r1 - r0) * t + bulge), y0 + (y1 - y0) * t, 0)
                }
                parts.append(("handle", sweep(pts, radius: { _ in max(H * 0.022, 0.006) }, sides: 10)))
            }
        }
        return parts
    }

    // ---------------------------------------------------------------- balustrades
    static func balustrade(_ s: ArchSpec) -> [(String, Tris)] {
        let L = s.length, H = s.railHeight, n = max(2, s.balusters)
        let base = H * 0.12, cap = H * 0.1, bh = H - base - cap
        let w = min(L / Double(n) * 0.36, bh * 0.16)
        var parts: [(String, Tris)] = [("plinth", box(SIMD3(0, base / 2, 0), SIMD3(L / 2, base / 2, w * 1.5))),
                                       ("handrail", box(SIMD3(0, H - cap / 2, 0), SIMD3(L / 2 + w * 0.3, cap / 2, w * 1.65)))]
        // one baluster: a double-bellied turned post
        let prof: [(Double, Double)] = [(0, 0), (w, 0), (w, 0.08), (w * 0.62, 0.12), (w * 0.55, 0.18), (w * 0.9, 0.34), (w * 0.98, 0.42),
                                        (w * 0.7, 0.52), (w * 0.42, 0.6), (w * 0.38, 0.66), (w * 0.6, 0.76), (w * 0.64, 0.84), (w * 0.5, 0.9),
                                        (w * 0.9, 0.94), (w * 0.9, 1.0), (0, 1.0)]
        let one = lathe(prof.map { ($0.0, $0.1 * bh) }, seg: 32)
        for i in 0..<n {
            let x = -L / 2 + L * (Double(i) + 0.5) / Double(n)
            parts.append(("baluster", one.map { $0 + f(x, base, 0) }))
        }
        return parts
    }

    static func build(_ s: ArchSpec) -> [(String, Tris)] {
        switch ArchKind(rawValue: s.kind) ?? .column {
        case .column: return column(s)
        case .vase: return vase(s)
        case .balustrade: return balustrade(s)
        }
    }
    // writes the design next to the app's other files; the name comes from the design, so the same design reuses its bake
    static func write(_ s: ArchSpec, to folder: URL) throws -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(s.key + ".obj")
        if !FileManager.default.fileExists(atPath: url.path) {
            try PlantGrower.obj(build(s)).write(to: url, atomically: true, encoding: .utf8)
        }
        return url
    }
}
