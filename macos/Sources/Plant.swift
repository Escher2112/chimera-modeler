// Chimera Modeler (macOS): plants grown from L-systems.
//
// A bracketed L-system (Lindenmayer; the symbols and the turtle follow Prusinkiewicz & Lindenmayer, "The Algorithmic
// Beauty of Plants", 1990): a start string is rewritten by rules a number of times, then a 3D turtle reads the result and
// draws it. Branches become tapered tubes, leaves and blossoms become thin closed solids (never single-sided sheets, so the
// mesh bakes into a clean distance field), and the plant goes in the scene as a mesh part like any other: it can be cut,
// blended and painted. Stems and leaves are one mesh; blossoms are a second one, so they can take their own colour.
//
// Symbols (a number in brackets after a symbol overrides its default):
//   F(len)  draw a branch segment forward          f(len)  move forward without drawing
//   +  -    turn left / right (about the up axis)   &  ^    pitch down / up (about the left axis)
//   \  /    roll left / right (about the heading)   |       turn around
//   [  ]    remember / return to the turtle's state $       roll until the leaf side faces up
//   "(r)    multiply the segment length by r        !(r)    multiply the branch width by r
//   L(s)    a leaf, s times the segment length      K(s)    a blossom
// After every segment the heading bends toward gravity by the preset's tropism (how fronds arch and droop).
import Foundation
import simd

struct PlantPreset {
    let key: String
    let label: String
    let note: String
    var axiom: String
    var rules: [Character: [(Double, String)]]      // weighted choices (stochastic L-system)
    var finals: [Character: String] = [:]           // what a symbol becomes after the last rewrite
    var iterations: Int
    var angle: Double                               // degrees, for + - & ^ \ / without a number
    var step: Double                                // the first segment's length
    var width: Double                               // the trunk's radius
    var tropism = 0.0                               // how strongly each segment bends toward the ground
    var leafWidth = 0.18                            // a leaf's width / its length
    var leafCurl = 0.15                             // how far a leaf droops along its length, / its length
    var jitter = 0.08                               // random variation of angles and lengths
}

let plantPresets: [PlantPreset] = {
    // a potted palm (kentia / areca style): fronds around a short trunk, arching out and down, paired leaflets along each
    var fronds = ""
    for i in 0..<11 {
        let tilt = 14 + Double(i) * 4.2                                 // inner fronds upright, outer ones leaning out
        fronds += "/(137.5)[&(\(String(format: "%.1f", tilt)))W]"
    }
    let palm = PlantPreset(key: "palm", label: "Palm", note: "a potted palm: arching fronds with paired leaflets",
                           axiom: "!(1)F(0.08)!(0.8)F(0.06)" + fronds,
                           rules: ["W": [(1, "!(0.32)F(0.07)R")],
                                   "R": [(1, "F[+(68)$L(2.6)][-(68)$L(2.6)]\"(0.94)!(0.95)R")]],
                           iterations: 20, angle: 20, step: 0.045, width: 0.022, tropism: 0.075, leafWidth: 0.11, leafCurl: 0.25)
    // the bush of ABOP figure 1.25 (three branches, rolled, at every fork), with leaves along the stems and blossoms at the tips
    let bush = PlantPreset(key: "bush", label: "Flowering bush", note: "ABOP's bush (fig. 1.25) with blossoms at the tips",
                           axiom: "!(1)F(0.12)A",
                           rules: ["A": [(1, "[&F$L(1.4)!(0.72)A]/////\"(0.9)[&F$L(1.4)!(0.72)A]///////\"(0.9)[&F$L(1.4)!(0.72)A]")],
                                   "F": [(1, "S/////F")], "S": [(1, "F$L(1.2)")]],
                           finals: ["A": "K(0.9)"],
                           iterations: 5, angle: 22.5, step: 0.06, width: 0.016, tropism: 0.02, leafWidth: 0.45, leafCurl: 0.1)
    // a fern: fronds of leaflets that are themselves rows of small leaves
    var fernFronds = ""
    for i in 0..<9 { fernFronds += "/(137.5)[&(\(String(format: "%.0f", 18 + Double(i) * 5)))W]" }
    let fern = PlantPreset(key: "fern", label: "Fern", note: "fronds of leaflets of little leaves",
                           axiom: "!(1)F(0.02)" + fernFronds,
                           rules: ["W": [(1, "!(0.35)R")],
                                   "R": [(1, "F[+(70)$P][-(70)$P]\"(0.92)R")],
                                   "P": [(1, "!(0.5)\"(0.45)F[+(60)$L(1.6)][-(60)$L(1.6)]F[+(60)$L(1.4)][-(60)$L(1.4)]F$L(1.4)")]],
                           iterations: 16, angle: 20, step: 0.05, width: 0.012, tropism: 0.09, leafWidth: 0.35, leafCurl: 0.1)
    // reeds: a clump of tall blades bending in the breeze, for the edge of a pool
    var blades = ""
    for i in 0..<16 { blades += "/(137.5)[&(\(String(format: "%.0f", 3 + Double(i % 5) * 4)))f(0.01)B]" }
    let reeds = PlantPreset(key: "reeds", label: "Reeds", note: "a clump of tall blades",
                            axiom: blades,
                            rules: ["B": [(0.7, "$L(9)"), (0.3, "$L(7)")]],
                            iterations: 1, angle: 10, step: 0.08, width: 0.006, tropism: 0, leafWidth: 0.035, leafCurl: 0.3)
    // an Italian cypress: a tall trunk with short branches all the way up, held close to the trunk, thick with scale
    // leaves; the branches shorten toward the top, which gives the narrow flame shape
    let cypress = PlantPreset(key: "cypress", label: "Cypress", note: "a tall, narrow Italian cypress",
                              axiom: "!(1)F(0.08)A",
                              rules: ["A": [(1, "F[&(30)B]/(137.5)[&(36)B]/(137.5)[&(26)B]/(137.5)\"(0.968)!(0.95)A")],
                                      "B": [(1, "!(0.35)F[+(32)$L(1.2)][-(32)$L(1.2)]F[+(32)$L(1.15)][-(32)$L(1.15)]F[+(30)$L(1.1)][-(30)$L(1.1)]F[+(28)$L(1)][-(28)$L(1)]$L(1.1)")]],
                              iterations: 34, angle: 20, step: 0.15, width: 0.08, tropism: 0, leafWidth: 0.55, leafCurl: 0.05, jitter: 0.14)
    return [palm, bush, fern, reeds, cypress]
}()

enum PlantGrower {
    struct Module { var sym: Character; var arg: Double? }

    // "F(0.1)+[L]" -> modules
    static func parse(_ s: String) -> [Module] {
        var out: [Module] = []
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            i += 1
            if c == " " { continue }
            var arg: Double? = nil
            if i < chars.count && chars[i] == "(", let close = chars[i...].firstIndex(of: ")") {
                arg = Double(String(chars[(i + 1)..<close]))
                i = close + 1
            }
            out.append(Module(sym: c, arg: arg))
        }
        return out
    }

    struct RNG { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 11) / Double(1 << 53) } }

    static func expand(_ p: PlantPreset, rng: inout RNG) -> [Module] {
        let rules = p.rules.mapValues { $0.map { ($0.0, parse($0.1)) } }
        let finals = p.finals.mapValues { parse($0) }
        var cur = parse(p.axiom)
        for _ in 0..<p.iterations {
            var next: [Module] = []
            next.reserveCapacity(cur.count * 3)
            for m in cur {
                if let choices = rules[m.sym] {
                    let total = choices.reduce(0) { $0 + $1.0 }
                    var pick = rng.next() * total
                    var chosen = choices[0].1
                    for ch in choices { if pick < ch.0 { chosen = ch.1; break }; pick -= ch.0 }
                    next += chosen
                } else { next.append(m) }
                if next.count > 400_000 { break }          // a runaway rule set stops here instead of eating memory
            }
            cur = next
        }
        return cur.flatMap { finals[$0.sym] ?? [$0] }
    }

    // Grows the plant: (stems and leaves, blossoms), Y up, its base at the origin, in metres if step is in metres.
    static func grow(_ p: PlantPreset, seed: Int) -> (body: [SIMD3<Float>], blossoms: [SIMD3<Float>]) {
        var rng = RNG(s: UInt64(truncatingIfNeeded: seed &* 7919 &+ 104729))
        let mods = expand(p, rng: &rng)
        struct Turtle { var pos: SIMD3<Double>; var h: SIMD3<Double>; var l: SIMD3<Double>; var u: SIMD3<Double>; var len: Double; var width: Double }
        var t = Turtle(pos: .zero, h: SIMD3(0, 1, 0), l: SIMD3(-1, 0, 0), u: SIMD3(0, 0, 1), len: p.step, width: p.width)
        var stack: [Turtle] = []
        var body: [SIMD3<Float>] = [], blossoms: [SIMD3<Float>] = []
        func rot(_ v: SIMD3<Double>, _ axis: SIMD3<Double>, _ deg: Double) -> SIMD3<Double> {
            let a = deg * .pi / 180, k = simd_normalize(axis)
            return v * cos(a) + simd_cross(k, v) * sin(a) + k * simd_dot(k, v) * (1 - cos(a))
        }
        func jit(_ x: Double) -> Double { x * (1 + p.jitter * (rng.next() * 2 - 1)) }
        let minWidth = p.width * 0.08
        for m in mods {
            switch m.sym {
            case "F", "f":
                let len = jit(m.arg ?? t.len)
                let a = t.pos
                t.pos += t.h * len
                if m.sym == "F" { body += tube(a, t.pos, r0: max(t.width, minWidth), r1: max(t.width * 0.94, minWidth), sides: 7) }
                if p.tropism > 0 {                                   // bend toward the ground (ABOP 2.4)
                    let axis = simd_cross(t.h, SIMD3(0, -1, 0))
                    let s = simd_length(axis)
                    if s > 1e-6 {
                        let deg = p.tropism * s * 180 / .pi
                        t.h = simd_normalize(rot(t.h, axis, deg)); t.l = simd_normalize(rot(t.l, axis, deg)); t.u = simd_cross(t.h, t.l)
                    }
                }
            case "+", "-":
                let d = jit(m.arg ?? p.angle) * (m.sym == "+" ? 1 : -1)
                t.h = rot(t.h, t.u, d); t.l = rot(t.l, t.u, d)
            case "&", "^":
                let d = jit(m.arg ?? p.angle) * (m.sym == "&" ? 1 : -1)
                t.h = rot(t.h, t.l, d); t.u = rot(t.u, t.l, d)
            case "\\", "/":
                let d = jit(m.arg ?? p.angle) * (m.sym == "\\" ? 1 : -1)
                t.l = rot(t.l, t.h, d); t.u = rot(t.u, t.h, d)
            case "|":
                t.h = -t.h; t.l = -t.l
            case "$":                                                 // roll so the left axis is level: leaves face up
                let v = SIMD3<Double>(0, 1, 0)
                let c = simd_cross(v, t.h)
                if simd_length(c) > 1e-6 { t.l = simd_normalize(c); t.u = simd_cross(t.h, t.l) }
            case "[": stack.append(t)
            case "]": if let s = stack.popLast() { t = s }
            case "\"": t.len *= m.arg ?? 0.9
            case "!": t.width *= m.arg ?? 0.7
            case "L":
                let len = jit((m.arg ?? 1) * t.len)
                body += leaf(base: t.pos, h: t.h, l: t.l, u: t.u, length: len, width: len * p.leafWidth,
                             thick: max(p.width * 0.12, len * 0.012), curl: p.leafCurl)
            case "K":
                blossoms += blossom(t.pos + t.h * t.len * 0.3, radius: (m.arg ?? 1) * t.len * 0.32, u: t.h)
            default: break
            }
        }
        return (body, blossoms)
    }

    // ---------------------------------------------------------------- shapes (all closed, outward-facing)
    static func frame(_ d: SIMD3<Double>) -> (SIMD3<Double>, SIMD3<Double>) {
        let a = abs(d.y) < 0.9 ? SIMD3<Double>(0, 1, 0) : SIMD3<Double>(1, 0, 0)
        let x = simd_normalize(simd_cross(a, d))
        return (x, simd_cross(d, x))
    }
    static func f3(_ v: SIMD3<Double>) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }

    // a tapered tube from a to b, capped at both ends
    static func tube(_ a: SIMD3<Double>, _ b: SIMD3<Double>, r0: Double, r1: Double, sides: Int) -> [SIMD3<Float>] {
        let d = b - a
        guard simd_length(d) > 1e-9 else { return [] }
        let (x, y) = frame(simd_normalize(d))
        var ra: [SIMD3<Double>] = [], rb: [SIMD3<Double>] = []
        for i in 0..<sides {
            let ang = Double(i) / Double(sides) * 2 * .pi
            let off = x * cos(ang) + y * sin(ang)
            ra.append(a + off * r0); rb.append(b + off * r1)
        }
        var out: [SIMD3<Float>] = []
        for i in 0..<sides {
            let j = (i + 1) % sides
            out += [ra[i], ra[j], rb[j], ra[i], rb[j], rb[i]].map(f3)
            out += [a, ra[j], ra[i]].map(f3)                       // the cap at a faces back along -d
            out += [b, rb[i], rb[j]].map(f3)
        }
        return out
    }

    // A leaf: a lance-shaped blade along h, as wide as `width`, lying in the h-l plane and drooping by `curl` (a fraction of
    // its length) toward -u, made as a thin closed slab `thick` deep.
    static func leaf(base: SIMD3<Double>, h: SIMD3<Double>, l: SIMD3<Double>, u: SIMD3<Double>, length: Double, width: Double,
                     thick: Double, curl: Double) -> [SIMD3<Float>] {
        let n = 8
        var top: [[SIMD3<Double>]] = [], bot: [[SIMD3<Double>]] = []      // [station][left, middle, right]
        for k in 0...n {
            let s = Double(k) / Double(n)
            let w = width * 0.5 * pow(sin(.pi * min(max(s, 0.02), 1.0)), 0.75) * (1 - 0.35 * s)
            let droop = -u * (curl * length * s * s)
            let c = base + h * (length * s) + droop
            let ts = s < 1 ? thick * 0.5 * (1 - 0.6 * s) : 0.0001
            top.append([c - l * w + u * ts, c + u * ts * 1.4, c + l * w + u * ts])
            bot.append([c - l * w - u * ts, c - u * ts * 1.4, c + l * w - u * ts])
        }
        var out: [SIMD3<Float>] = []
        for k in 0..<n {
            for j in 0..<2 {
                let a = top[k][j], b = top[k][j + 1], c = top[k + 1][j + 1], d = top[k + 1][j]
                out += [a, d, c, a, c, b].map(f3)
                let e = bot[k][j], f = bot[k][j + 1], g = bot[k + 1][j + 1], hh = bot[k + 1][j]
                out += [e, g, hh, e, f, g].map(f3)
            }
            // the rim on both edges
            for j in [0, 2] {
                let a = top[k][j], b = top[k + 1][j], c = bot[k + 1][j], d = bot[k][j]
                out += (j == 0 ? [a, c, b, a, d, c] : [a, b, c, a, c, d]).map(f3)
            }
        }
        // close the base and the tip
        for (ring, flip) in [(0, true), (n, false)] {
            let tp = top[ring], bt = bot[ring]
            for j in 0..<2 {
                let q = [tp[j], tp[j + 1], bt[j + 1], bt[j]]
                out += (flip ? [q[0], q[1], q[2], q[0], q[2], q[3]] : [q[0], q[2], q[1], q[0], q[3], q[2]]).map(f3)
            }
        }
        return out
    }

    // a blossom: five rounded petals around a centre, as a small closed solid
    static func blossom(_ c: SIMD3<Double>, radius r: Double, u: SIMD3<Double>) -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        let (x, y) = frame(simd_normalize(u))
        for i in 0..<5 {
            let a = Double(i) / 5 * 2 * .pi
            let dir = x * cos(a) + y * sin(a)
            out += TestMesh.sphere(radius: Float(r * 0.55), levels: 1).map { f3(c + dir * r * 0.6 + simd_normalize(u) * r * 0.15) + $0 }
        }
        out += TestMesh.sphere(radius: Float(r * 0.4), levels: 1).map { f3(c + simd_normalize(u) * r * 0.3) + $0 }
        return out
    }

    // the plant as OBJ text, one object per part (so the bake treats each as a solid of its own)
    static func obj(_ parts: [(String, [SIMD3<Float>])]) -> String {
        var s = "# grown by Chimera Modeler's L-system plants\n"
        var base = 1
        for (name, tris) in parts where !tris.isEmpty {
            s += "o \(name)\n"
            for v in tris { s += String(format: "v %.5f %.5f %.5f\n", v.x, v.y, v.z) }
            for t in 0..<(tris.count / 3) { s += "f \(base + 3 * t) \(base + 3 * t + 1) \(base + 3 * t + 2)\n" }
            base += tris.count
        }
        return s
    }

    // Grows a preset and writes it next to the app's other files: (the body's OBJ, the blossoms' OBJ if any)
    static func write(_ p: PlantPreset, seed: Int, to folder: URL) throws -> (URL, URL?, Int) {
        let (body, bl) = grow(p, seed: seed)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let b = folder.appendingPathComponent("\(p.key)-\(seed).obj")
        try obj([("stems_and_leaves", body)]).write(to: b, atomically: true, encoding: .utf8)
        var f: URL? = nil
        if !bl.isEmpty {
            f = folder.appendingPathComponent("\(p.key)-\(seed)-blossoms.obj")
            try obj([("blossoms", bl)]).write(to: f!, atomically: true, encoding: .utf8)
        }
        return (b, f, (body.count + bl.count) / 3)
    }
}
