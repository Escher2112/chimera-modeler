// Chimera Modeler (macOS): the scene document. Same format as the web version (SCENE-FORMAT.md): a file saved by one
// opens in the other. Decoding is forgiving the way web/js/scene.js sanitizeScene is: anything missing gets a default,
// anything out of range is clamped, unknown parts are dropped with a warning.
import Foundation
import simd

// "mesh" must stay eighth and "fabric" ninth: the shaders treat type 7 as a mesh (Mesh.swift) and 8 as a fabric (a sheet of
// tiles on a wave surface, FabricSpec below). Neither is in the shape picker: meshes come in through File > Import Mesh,
// a fabric from its own button.
let partTypes = ["sphere", "box", "cylinder", "capsule", "torus", "cone", "ellipsoid", "mesh", "fabric", "extrude", "revolve", "terrain", "forest", "sweep", "loft"]
// the GPU's type code: its place in partTypes, except sweep and loft, which are extrudes with a mode in their block
// (codes 14 and 15 are a group's rows)
func gpuTypeCode(_ t: String) -> Int { (t == "sweep" || t == "loft") ? 9 : (partTypes.firstIndex(of: t) ?? 0) }
let primitiveTypes = Array(partTypes.prefix(7))
let partOps = ["add", "subtract", "intersect", "paint"]
let blendStyles = ["smooth", "smoother", "round", "chamfer", "goop"]
let worlds = ["studio", "sky", "dark"]

struct TypeInfo {
    let label: String
    let size: [Double]
    let round: Bool
    let fields: [(String, Int, Double)]   // label shown, index into size, factor shown
}
let typeInfo: [String: TypeInfo] = [
    "sphere": TypeInfo(label: "Sphere", size: [0.4, 0.4, 0.4], round: false, fields: [("Radius", 0, 1)]),
    "box": TypeInfo(label: "Box", size: [0.4, 0.3, 0.3], round: true, fields: [("Width", 0, 2), ("Height", 1, 2), ("Depth", 2, 2)]),
    "cylinder": TypeInfo(label: "Cylinder", size: [0.3, 0.35, 0.3], round: true, fields: [("Radius", 0, 1), ("Height", 1, 2)]),
    "capsule": TypeInfo(label: "Capsule", size: [0.18, 0.3, 0.18], round: false, fields: [("Radius", 0, 1), ("Length", 1, 2)]),
    "torus": TypeInfo(label: "Torus", size: [0.4, 0.12, 0], round: false, fields: [("Ring radius", 0, 1), ("Tube radius", 1, 1)]),
    "cone": TypeInfo(label: "Cone", size: [0.4, 0.4, 0.05], round: false, fields: [("Bottom radius", 0, 1), ("Top radius", 2, 1), ("Height", 1, 2)]),
    "ellipsoid": TypeInfo(label: "Ellipsoid", size: [0.5, 0.3, 0.35], round: false, fields: [("Radius X", 0, 1), ("Radius Y", 1, 1), ("Radius Z", 2, 1)]),
    "mesh": TypeInfo(label: "Mesh", size: [0.5, 0.5, 0.5], round: false, fields: [("Width", 0, 2), ("Height", 1, 2), ("Depth", 2, 2)]),
    // a fabric's size: half its width and depth (x, z), and half one tile's thickness (y)
    "fabric": TypeInfo(label: "Fabric", size: [1.5, 0.008, 1.5], round: false, fields: [("Width", 0, 2), ("Depth", 2, 2), ("Thickness", 1, 2)]),
    // a profile pushed out along z (size: half width and height of the profile's box, half depth), or spun round y (size:
    // radius, half height); Profiles.swift
    "extrude": TypeInfo(label: "Extrude", size: [0.4, 0.4, 0.1], round: true, fields: [("Width", 0, 2), ("Height", 1, 2), ("Depth", 2, 2)]),
    "revolve": TypeInfo(label: "Revolve", size: [0.3, 0.4, 0.3], round: false, fields: [("Radius", 0, 1), ("Height", 1, 2)]),
    // a heightfield in its box (Terrain.swift): size = half width, half height (the lowest ground to the highest peak), half depth
    "terrain": TypeInfo(label: "Terrain", size: [4, 0.9, 4], round: false, fields: [("Width", 0, 2), ("Height", 1, 2), ("Depth", 2, 2)]),
    // a field of trees over its box (Forest.swift), growing on a terrain part or the floor
    // a profile swept along a path drawn in the part's plane; a blend from one sketch (bottom) to another (top)
    "sweep": TypeInfo(label: "Sweep", size: [0.1, 0.1, 0.02], round: true, fields: [("Width", 0, 2), ("Depth", 1, 2), ("Height", 2, 2)]),
    "loft": TypeInfo(label: "Loft", size: [0.05, 0.05, 0.04], round: true, fields: [("Width", 0, 2), ("Depth", 1, 2), ("Height", 2, 2)]),
    "forest": TypeInfo(label: "Forest", size: [6, 3, 6], round: false, fields: [("Width", 0, 2), ("Height", 1, 2), ("Depth", 2, 2)]),
]

// ------------------------------------------------------------ the fabric: a sheet of soft tiles riding a wave surface
// A grid of rounded tiles (or square rings, for a see-through mesh) with dark gaps between them, each tile lying flat on a
// smooth surface: waves, an egg-crate, ripples spreading from a point, plus a dent (where something heavy sits on it). One
// part however many tiles: the shader finds the nine tiles around a point (Shaders.metal fabricDist). The height function
// is written twice, here (bounds, resting things on it, the self-test) and in the shader; the self-test checks they agree.
// Or, instead of tiles, a WEAVE (2026-12-06): strands going over and under each other, warp along x and weft along z, the
// way CGMatter's woven-basket method in Blender (the Tissue add-on: one woven square on every face of a surface) makes
// them. Here each square of the surface carries one piece of plain weave, laid in the surface's own coordinates so the
// strands run on unbroken from square to square and bend with the waves.
let fabricPatterns = ["tiles", "weave"]
let fabricWaves = ["flat", "swell", "eggcrate", "ripples"]
let fabricWaveLabel = ["flat": "Flat", "swell": "Swell (three crossing waves)", "eggcrate": "Egg crate", "ripples": "Ripples (from the dent)"]
struct FabricSpec: Codable, Equatable {
    var pitch = 0.1                   // from one tile's centre to the next (m)
    var gap = 0.12                    // the dark gap between tiles, as a share of the pitch
    var corner = 0.45                 // the tiles' corners seen from above: 0 square, 1 as round as they go
    var bevel = 1.0                   // the edges: 0 sharp, 1 fully rounded (a pillow); a weave's strands up to 2: fully oval
    var hole = 0.0                    // 0 solid tiles; above 0 each tile is a square ring with a hole this share of its size
    var wave = "swell"
    var amp = 0.08                    // how high the waves go (m)
    var length = 1.2                  // wavelength (m)
    var angle = 25.0                  // the waves' direction (degrees)
    var sag = 0.0                     // a dent this deep (m; negative = a bump)
    var sagRadius = 0.35              // and this wide (m)
    var sagAt: [Double] = [0, 0]      // its centre in the sheet's own x, z; ripples spread from here too
    var pattern = "tiles"             // "tiles" (rounded tiles, or rings with `hole`) or "weave" (strands over and under)
    var lift = 1.05                   // weave: how far each strand rises and dips, in strand half thicknesses (1 = they just touch)
    var dents: [[Double]] = []        // more dents, each [x, z, depth, radius] (the sheet's own x, z): one under every ball, up to 8
    var sagPart = ""                  // the part the first dent is under ("" = none: "Rest a part on it" takes it first)
    var dentParts: [String] = []      // the part each other dent is under, in the same order as `dents`
    init() {}
    enum CodingKeys: String, CodingKey { case pitch, gap, corner, bevel, hole, wave, amp, length, angle, sag, sagRadius, sagAt, pattern, lift, dents, sagPart, dentParts }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        pitch = clampD(c.num(.pitch) ?? 0.1, 0.005, 10); gap = clampD(c.num(.gap) ?? 0.12, 0.02, 0.9)
        corner = clampD(c.num(.corner) ?? 0.45, 0, 1); bevel = clampD(c.num(.bevel) ?? 1, 0, 2); hole = clampD(c.num(.hole) ?? 0, 0, 0.85)
        if let v = c.str(.wave), fabricWaves.contains(v) { wave = v }
        amp = clampD(c.num(.amp) ?? 0.08, 0, 10); length = clampD(c.num(.length) ?? 1.2, 0.01, 1000); angle = c.num(.angle) ?? 25
        sag = clampD(c.num(.sag) ?? 0, -10, 10); sagRadius = clampD(c.num(.sagRadius) ?? 0.35, 0.01, 100)
        if let v = c.nums(.sagAt), v.count == 2 { sagAt = v }
        if let v = c.str(.pattern), fabricPatterns.contains(v) { pattern = v }
        lift = clampD(c.num(.lift) ?? 1.05, 0, 6)
        let ds = ((try? c.decodeIfPresent([[Double]].self, forKey: .dents)) ?? nil) ?? []
        dents = Array(ds.filter { $0.count == 4 && $0.allSatisfy(\.isFinite) }.map { [$0[0], $0[1], clampD($0[2], -10, 10), clampD($0[3], 0.01, 100)] }.prefix(8))
        sagPart = String((c.str(.sagPart) ?? "").prefix(32))
        let dp = ((try? c.decodeIfPresent([String].self, forKey: .dentParts)) ?? nil) ?? []
        dentParts = dents.indices.map { $0 < dp.count ? String(dp[$0].prefix(32)) : "" }
    }
    // every dent: the first (sag, sagRadius, sagAt), then the others; each (x, z, depth, radius)
    var allDents: [[Double]] { (sag != 0 ? [[sagAt[0], sagAt[1], sag, sagRadius]] : []) + dents }
}
// the swell's three waves: weight, wavenumber (times the base), phase; each turned a golden angle from the last
private let swellW = [1.0, 0.55, 0.3], swellM = [1.0, 1.43, 2.07], swellPh = [0.0, 1.7, 4.1], swellSum = 1.85, goldenAngle = 2.39996
// The surface's height at the sheet's own (x, z), and its slope (dh/dx, dh/dz). Shaders.metal fabricH is the same maths.
func fabricHeight(_ f: FabricSpec, _ x: Double, _ z: Double) -> (h: Double, gx: Double, gz: Double) {
    let k = 2 * Double.pi / f.length, a0 = f.angle * .pi / 180
    var h = 0.0, gx = 0.0, gz = 0.0
    switch f.wave {
    case "swell":
        for j in 0..<3 {
            let a = a0 + goldenAngle * Double(j), dx = cos(a), dz = sin(a)
            let kk = k * swellM[j], s = f.amp * swellW[j] / swellSum, arg = kk * (dx * x + dz * z) + swellPh[j]
            h += s * sin(arg); gx += s * kk * cos(arg) * dx; gz += s * kk * cos(arg) * dz
        }
    case "eggcrate":
        let ca = cos(a0), sa = sin(a0), u = ca * x + sa * z, v = -sa * x + ca * z
        h = f.amp * sin(k * u) * sin(k * v)
        let gu = f.amp * k * cos(k * u) * sin(k * v), gv = f.amp * k * sin(k * u) * cos(k * v)
        gx = gu * ca - gv * sa; gz = gu * sa + gv * ca
    case "ripples":
        let dx = x - f.sagAt[0], dz = z - f.sagAt[1], eps = 0.5 / k, D = 4 * Double.pi / k
        let r = (dx * dx + dz * dz + eps * eps).squareRoot(), e = exp(-r / D)
        h = f.amp * cos(k * r) * e
        let dh = f.amp * e * (-k * sin(k * r) - cos(k * r) / D)
        gx = dh * dx / r; gz = dh * dz / r
    default: break
    }
    for d in f.allDents {
        let dx = x - d[0], dz = z - d[1], R = max(d[3], 1e-4)
        let e = exp(-(dx * dx + dz * dz) / (R * R))
        h -= d[2] * e; gx += d[2] * 2 * e / (R * R) * dx; gz += d[2] * 2 * e / (R * R) * dz
    }
    return (h, gx, gz)
}
// What the shader needs to march the sheet safely. G: the steepest the surface gets; K: how sharply it bends (both upper
// bounds, derived per wave in fabricHeight's terms). Every tile lies within `slab` of the surface (above or below): its own
// half thickness, measured upright on a slope (ht * L), plus how far the curved surface leaves a flat tile's plane across
// the tile (K / 2 * reach^2). Far from that slab the distance is at least (|y - h| - slab) / L, L = sqrt(1 + G^2).
// A weave's strands (half width hs, half thickness ht) rise and dip by a = lift * ht, so they lie within wmax of the surface
// along its normal: a plus the half thickness measured upright on the strand's own slope (it climbs at most a * pi / pitch).
struct FabricShape { var hs, rc, re, hi, ri, G, K, slab, L, a: Double }
func fabricShape(_ f: FabricSpec, halfThick ht: Double) -> FabricShape {
    let k = 2 * Double.pi / f.length, A = f.amp
    var G = 0.0, K = 0.0
    switch f.wave {
    case "swell":
        G = A * k * (0..<3).reduce(0) { $0 + swellW[$1] * swellM[$1] } / swellSum
        K = A * k * k * (0..<3).reduce(0) { $0 + swellW[$1] * swellM[$1] * swellM[$1] } / swellSum
    case "eggcrate": G = A * k; K = A * k * k
    case "ripples":
        let D = 4 * Double.pi / k, eps = 0.5 / k
        G = A * (k + 1 / D); K = A * (k * k + 2 * k / D + 1 / (D * D)) + G / eps
    default: break
    }
    for d in f.allDents {                                              // a dent: max slope sqrt(2) e^-1/2 depth / R, curvature 2 depth / R^2
        let R = max(d[3], 1e-4)
        G += abs(d[2]) * 0.8578 / R; K += 2 * abs(d[2]) / (R * R)
    }
    G *= 1.05; K *= 1.05                                               // a margin over the bounds
    let hs = f.pitch * (1 - f.gap) / 2, hi = f.hole * hs
    let rc = f.corner * hs, ri = f.corner * hi
    var re = min(f.bevel, 1) * min(ht, hs)
    if hi > 0 { re = min(re, (hs - hi) / 2 * 0.95) }
    let L = (1 + G * G).squareRoot(), reach = hs * 2.squareRoot() + ht
    if f.pattern == "weave" {
        let a = f.lift * ht, slope = a * Double.pi / f.pitch, wmax = a + ht * (1 + slope * slope).squareRoot()
        return FabricShape(hs: hs, rc: 0, re: min(f.bevel, 1) * min(ht, hs), hi: 0, ri: 0, G: G, K: K, slab: wmax * L + 0.5 * K * wmax * wmax + 1e-4, L: L, a: a)
    }
    return FabricShape(hs: hs, rc: rc, re: re, hi: hi, ri: ri, G: G, K: K, slab: ht * L + 0.5 * K * reach * reach + 1e-4, L: L, a: 0)
}
// The weave in the sheet's surface coordinates (u, v): the top of whatever strand is there, as a height along the surface's
// normal, or nil over an opening. The strand along x at z = j * pitch rises a * cos(pi u / pitch), and the next one dips
// (sign by j's parity); the strand along z at x = i * pitch does the opposite, so at every crossing one goes over.
func weaveTop(_ f: FabricSpec, size s: [Double], u: Double, v: Double) -> Double? {
    let sh = fabricShape(f, halfThick: s[1]), p = f.pitch, k = Double.pi / p, ht = s[1]
    let n = (Int((s[0] / p + 1e-4).rounded(.down)), Int((s[2] / p + 1e-4).rounded(.down)))
    var top: Double? = nil
    let j = Int((v / p).rounded()), i = Int((u / p).rounded())
    let mid = f.bevel > 1 ? 0.3 * sh.hs : sh.hs - sh.re        // an oval strand is full height only near its middle
    if abs(j) <= n.1, abs(v - Double(j) * p) <= mid, abs(u) <= Double(n.0) * p + sh.hs {
        let sg = j % 2 == 0 ? 1.0 : -1.0, wc = sh.a * sg * cos(k * u), sl = sh.a * sg * k * sin(k * u)
        top = max(top ?? -.infinity, wc + ht * (1 + sl * sl).squareRoot())
    }
    if abs(i) <= n.0, abs(u - Double(i) * p) <= mid, abs(v) <= Double(n.1) * p + sh.hs {
        let sg = i % 2 == 0 ? 1.0 : -1.0, wc = -sh.a * sg * cos(k * v), sl = sh.a * sg * k * sin(k * v)
        top = max(top ?? -.infinity, wc + ht * (1 + sl * sl).squareRoot())
    }
    return top
}
// the fixed float4 rows of a fabric block (then one per extra dent)
let fabricRows = 5
// the GPU block for one fabric part: 5 float4 (Shaders.metal fabricDist)
//  0 pitch, tile (or strand) half size, corner radius, edge rounding   1 wave kind, height, wavenumber, direction (radians)
//  2 the first dent's centre x, z, depth, radius            3 hole half size, slab, L, hole corner radius
//  4 pattern (0 tiles, 1 weave), the weave's rise and dip a, the number of other dents, how oval the strands are (0-1)
//  5... one row per other dent
func fabricGPU(_ f: FabricSpec, halfThick ht: Double) -> [SIMD4<Float>] {
    let s = fabricShape(f, halfThick: ht), g = { (v: Double) in Float(v) }
    return [SIMD4(g(f.pitch), g(s.hs), g(s.rc), g(s.re)),
            SIMD4(Float(fabricWaves.firstIndex(of: f.wave) ?? 0), g(f.amp), g(2 * .pi / f.length), g(f.angle * .pi / 180)),
            SIMD4(g(f.sagAt[0]), g(f.sagAt[1]), g(f.sag), g(max(f.sagRadius, 1e-4))),
            SIMD4(g(s.hi), g(s.slab), g(s.L), g(s.ri)),
            SIMD4(Float(fabricPatterns.firstIndex(of: f.pattern) ?? 0), g(s.a), Float(f.dents.count), g(max(0, f.bevel - 1)))]
        + f.dents.map { SIMD4(g($0[0]), g($0[1]), g($0[2]), g(max($0[3], 1e-4))) }
}
// The tile under the sheet's own (x, z): its index, and its frame (centre, along-x, along-z, up), as the shader builds it.
func fabricTile(_ f: FabricSpec, size s: [Double], i: Int, j: Int) -> (c: SIMD3<Double>, t1: SIMD3<Double>, t2: SIMD3<Double>, n: SIMD3<Double>) {
    let cx = Double(i) * f.pitch, cz = Double(j) * f.pitch
    let (h, gx, gz) = fabricHeight(f, cx, cz)
    let n = simd_normalize(SIMD3(-gx, 1, -gz)), t1 = simd_normalize(SIMD3(1, gx, 0))
    return (SIMD3(cx, h, cz), t1, simd_cross(t1, n), n)
}
// Where a ball of radius r, centred over the sheet's own (x, z), comes to rest on the tiles' tops: the sheet's own y of its
// centre. Samples each nearby tile's flat top (inside the rounded edge, outside any hole), or the weave's strand tops.
func fabricRestHeight(_ f: FabricSpec, size s: [Double], x: Double, z: Double, radius r: Double) -> Double {
    let sh = fabricShape(f, halfThick: s[1])
    if f.pattern == "weave" {
        var best = -Double.infinity
        let step = f.pitch / 8, m = Int(((r + f.pitch) / step).rounded(.up))
        for b in -m...m { for a in -m...m {
            let u = x + Double(a) * step, v = z + Double(b) * step
            guard let top = weaveTop(f, size: s, u: u, v: v) else { continue }
            let (h, gx, gz) = fabricHeight(f, u, v)
            let pt = SIMD3(u, h, v) + simd_normalize(SIMD3(-gx, 1, -gz)) * top
            let d2 = (pt.x - x) * (pt.x - x) + (pt.z - z) * (pt.z - z)
            if d2 < r * r { best = max(best, pt.y + (r * r - d2).squareRoot()) }
        } }
        return best.isFinite ? best : fabricHeight(f, x, z).h + sh.a + s[1] + r
    }
    let n = (Int((s[0] / f.pitch + 1e-4).rounded(.down)), Int((s[2] / f.pitch + 1e-4).rounded(.down)))
    let reach = Int(((r + f.pitch) / f.pitch).rounded(.up))
    let bi = Int((x / f.pitch).rounded()), bj = Int((z / f.pitch).rounded())
    var best = -Double.infinity
    let flat = max(sh.hs - sh.re, 0)
    for j in (bj - reach)...(bj + reach) where abs(j) <= n.1 { for i in (bi - reach)...(bi + reach) where abs(i) <= n.0 {
        let t = fabricTile(f, size: s, i: i, j: j)
        for b in 0...8 { for a in 0...8 {
            let u = (Double(a) / 4 - 1) * flat, w = (Double(b) / 4 - 1) * flat
            if sh.hi > 0 && abs(u) < sh.hi + sh.re && abs(w) < sh.hi + sh.re { continue }
            let p = t.c + t.t1 * u + t.t2 * w + t.n * s[1]
            let d2 = (p.x - x) * (p.x - x) + (p.z - z) * (p.z - z)
            if d2 < r * r { best = max(best, p.y + (r * r - d2).squareRoot()) }
        } }
    } }
    return best.isFinite ? best : fabricHeight(f, x, z).h + s[1] + r
}
let opInfo: [String: (label: String, sym: String, tip: String)] = [
    "add": ("Add", "+", "adds to everything above it"),
    "subtract": ("Subtract", "−", "carves out of everything above it"),
    "intersect": ("Intersect", "∩", "keeps only where it overlaps everything above it"),
    "paint": ("Paint", "✎", "colours what is above it without changing the shape"),
]
// how far apart two distances can be and still blend, in units of the blend size (see web/js/scene.js STYLE_INFO)
let styleZone: [String: Double] = ["smooth": 4, "smoother": 6, "round": 1 / (1 - 0.5.squareRoot()), "chamfer": 1, "goop": 12]
let styleLabel: [String: String] = ["smooth": "Smooth", "smoother": "Smoother", "round": "Round", "chamfer": "Chamfer", "goop": "Goop"]

let palette = ["#e0823f", "#4f8fe0", "#e3c25a", "#9b72d8", "#3fbfae", "#d9628f", "#9db85a", "#c9ccd4"]
private var paletteIndex = 0
func nextColor() -> String { defer { paletteIndex += 1 }; return palette[paletteIndex % palette.count] }
func newId() -> String { "p" + String(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "").prefix(7)) }

private extension KeyedDecodingContainer {
    func num(_ k: Key) -> Double? { (try? decodeIfPresent(Double.self, forKey: k)) ?? nil }
    func nums(_ k: Key) -> [Double]? { ((try? decodeIfPresent([Double].self, forKey: k)) ?? nil).map { $0.map { $0.isFinite ? $0 : 0 } } }
    func str(_ k: Key) -> String? { (try? decodeIfPresent(String.self, forKey: k)) ?? nil }
    func bool(_ k: Key) -> Bool? { (try? decodeIfPresent(Bool.self, forKey: k)) ?? nil }
    func vec3(_ k: Key) -> [Double]? {
        guard let v = (try? decodeIfPresent([Double].self, forKey: k)) ?? nil, v.count == 3, v.allSatisfy({ $0.isFinite }) else { return nil }
        return v
    }
}
private func clampD(_ v: Double, _ a: Double, _ b: Double) -> Double { min(b, max(a, v)) }

struct Mat: Codable, Equatable {
    var rough = 0.4, metal = 0.0, glass = 0.0, ior = 1.5, coat = 0.0, glow = 0.0, waves = 0.0, waveSize = 1.0
    init() {}
    init(rough: Double = 0.4, metal: Double = 0, glass: Double = 0, ior: Double = 1.5, coat: Double = 0, glow: Double = 0, waves: Double = 0, waveSize: Double = 1) {
        self.rough = rough; self.metal = metal; self.glass = glass; self.ior = ior; self.coat = coat; self.glow = glow; self.waves = waves; self.waveSize = waveSize
    }
    enum CodingKeys: String, CodingKey { case rough, metal, glass, ior, coat, glow, waves, waveSize }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        rough = clampD(c.num(.rough) ?? 0.4, 0, 1); metal = clampD(c.num(.metal) ?? 0, 0, 1); glass = clampD(c.num(.glass) ?? 0, 0, 1)
        ior = clampD(c.num(.ior) ?? 1.5, 1, 3); coat = clampD(c.num(.coat) ?? 0, 0, 1); glow = clampD(c.num(.glow) ?? 0, 0, 100)
        waves = clampD(c.num(.waves) ?? 0, 0, 3); waveSize = clampD(c.num(.waveSize) ?? 1, 0.05, 20)
    }
}

// ------------------------------------------------------------ library materials (the Materials window)
// A scene keeps a library of named materials; a part can point at one (edit it once, every part using it changes) or keep
// its own flat material as before. A library material is a base, an optional pattern (a solid procedural texture in the
// part's own frame, so it moves and turns with the part), and up to four masked layers: another library material shown
// where its mask says (edges, cavity, facing up or down, height, noise, everywhere), with a threshold and a softness (0 =
// a hard line). On the GPU a layer's material uses its own base and pattern, not its own layers.
// tiles and mosaic (2026-12-06) are laid on the face a surface turns toward (Shaders.metal surfaceDetail), so floors and
// walls both tile; their size is the pattern scale, the second colour is the grout (tiles) or the other end of the tiles'
// colours (mosaic)
let materialPatterns = ["none", "marble", "wood", "granite", "brushed", "hammered", "rust", "concrete", "checker", "noise", "tiles", "mosaic"]
let layerMasks = ["everywhere", "edges", "cavity", "facing up", "facing down", "height", "noise"]

struct MaterialLayer: Codable, Equatable, Identifiable {
    var id = newId()
    var material = ""                 // a library material's id
    var mask = "edges"
    var threshold = 0.5
    var softness = 0.1                // 0 = a hard line
    var scale = 0.02                  // edges / cavity: how far to look (world units); noise: feature size
    var invert = false
    var amount = 1.0
    init() {}
    init(_ material: String, _ mask: String, threshold: Double, softness: Double, scale: Double = 0.02, invert: Bool = false, amount: Double = 1) {
        self.material = material; self.mask = mask; self.threshold = threshold; self.softness = softness; self.scale = scale
        self.invert = invert; self.amount = amount
    }
    enum CodingKeys: String, CodingKey { case id, material, mask, threshold, softness, scale, invert, amount }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = c.str(.id) ?? newId(); material = c.str(.material) ?? ""
        if let v = c.str(.mask), layerMasks.contains(v) { mask = v }
        threshold = c.num(.threshold) ?? 0.5; softness = clampD(c.num(.softness) ?? 0.1, 0, 10); scale = clampD(c.num(.scale) ?? 0.02, 1e-4, 100)
        invert = c.bool(.invert) ?? false; amount = clampD(c.num(.amount) ?? 1, 0, 1)
    }
}

struct MaterialDef: Codable, Equatable, Identifiable {
    var id = newId()
    var name = "Material"
    var color = "#c8c8c8"
    var mat = Mat()
    var pattern = "none"
    var color2 = "#808080"            // the pattern's second colour
    var patternScale = 0.25           // the size of one feature, in world units
    var contrast = 1.0
    var bump = 0.0
    var sheen = 0.0
    var subsurface = 0.0
    var layers: [MaterialLayer] = []
    init() {}
    init(_ name: String, _ color: String, _ mat: Mat, pattern: String = "none", color2: String = "#808080", scale: Double = 0.25,
         contrast: Double = 1, bump: Double = 0, layers: [MaterialLayer] = [], id: String? = nil) {
        self.id = id ?? newId(); self.name = name; self.color = color; self.mat = mat; self.pattern = pattern; self.color2 = color2
        self.patternScale = scale; self.contrast = contrast; self.bump = bump; self.layers = layers
    }
    enum CodingKeys: String, CodingKey { case id, name, color, mat, pattern, color2, patternScale, contrast, bump, sheen, subsurface, layers }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = String((c.str(.id) ?? newId()).prefix(32)); name = String((c.str(.name) ?? "Material").prefix(48))
        if let v = c.str(.color), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { color = v.lowercased() }
        if let v = c.str(.color2), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { color2 = v.lowercased() }
        mat = ((try? c.decodeIfPresent(Mat.self, forKey: .mat)) ?? nil) ?? Mat()
        if let v = c.str(.pattern), materialPatterns.contains(v) { pattern = v }
        patternScale = clampD(c.num(.patternScale) ?? 0.25, 1e-4, 1000); contrast = clampD(c.num(.contrast) ?? 1, 0, 10)
        bump = clampD(c.num(.bump) ?? 0, -5, 5); sheen = clampD(c.num(.sheen) ?? 0, 0, 1); subsurface = clampD(c.num(.subsurface) ?? 0, 0, 100)
        layers = Array((((try? c.decodeIfPresent([MaterialLayer].self, forKey: .layers)) ?? nil) ?? []).prefix(4))
    }
}

// ------------------------------------------------------------ lights (POV-Ray style: point, spot, area)
// Power is in watts, all of it turned into light. A point or spot light of P watts sends P / 4pi watts per steradian; an
// area light (a one-sided rectangle, a perfect diffuser) has radiance P / (pi * area). A spot or area light shines along its
// own -Y (straight down at rotation 0,0,0). A light attached to a part (`part`) has pos and rot relative to that part.
let lightTypes = ["point", "spot", "area"]
struct Light: Codable, Equatable, Identifiable {
    var id = newId()
    var name = "Light"
    var type = "point"
    var pos: [Double] = [0, 2.5, 0]
    var rot: [Double] = [0, 0, 0]
    var color = "#ffffff"
    var kelvin = 0.0                    // > 0: the colour comes from this temperature (2700 warm bulb, 4000 neutral, 6500 daylight)
    var power = 100.0
    var radius = 0.04                   // point and spot: the bulb's radius (soft shadows; 0 = sharp)
    var cone = 30.0                     // spot: half angle of the beam, degrees
    var softEdge = 8.0                  // spot: the degrees over which the beam fades at its edge
    var size: [Double] = [0.6, 0.6]     // area: width (its X) and depth (its Z), metres
    var cells: [Int] = [4, 4]           // area: sampling cells across and along (stratified light samples)
    var visible = true                  // the camera sees the glowing bulb or panel
    var hidden = false                  // switched off
    var part = ""
    init() {}
    init(_ type: String, name: String, pos: [Double], power: Double) { self.type = type; self.name = name; self.pos = pos; self.power = power }
    enum CodingKeys: String, CodingKey { case id, name, type, pos, rot, color, kelvin, power, radius, cone, softEdge, size, cells, visible, hidden, part }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = String((c.str(.id) ?? newId()).prefix(32)); name = String((c.str(.name) ?? "Light").prefix(48))
        if let v = c.str(.type), lightTypes.contains(v) { type = v }
        if let v = c.nums(.pos), v.count == 3 { pos = v }
        if let v = c.nums(.rot), v.count == 3 { rot = v }
        if let v = c.str(.color), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { color = v.lowercased() }
        kelvin = clampD(c.num(.kelvin) ?? 0, 0, 40000); power = clampD(c.num(.power) ?? 100, 0, 1e7)
        radius = clampD(c.num(.radius) ?? 0.04, 0, 100); cone = clampD(c.num(.cone) ?? 30, 0.5, 89); softEdge = clampD(c.num(.softEdge) ?? 8, 0, 89)
        if let v = c.nums(.size), v.count == 2 { size = v.map { clampD($0, 0.001, 1000) } }
        if let v = ((try? c.decodeIfPresent([Int].self, forKey: .cells)) ?? nil), v.count == 2 { cells = v.map { max(1, min(16, $0)) } }
        visible = c.bool(.visible) ?? true; hidden = c.bool(.hidden) ?? false; part = String((c.str(.part) ?? "").prefix(32))
    }
}
// A black body's colour at a temperature, as sRGB 0...1, brightest channel 1. Tanner Helland's curve fit (2012), from
// recall: an approximation, good to a few percent, which is all a light's tint needs.
func kelvinRGB(_ k: Double) -> SIMD3<Double> {
    let t = max(1000, min(40000, k)) / 100
    let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
    let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
    let b = t >= 66 ? 255 : (t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307)
    let v = SIMD3(r, g, b).clamped(lowerBound: .zero, upperBound: SIMD3(repeating: 255)) / 255
    return v / max(v.max(), 1e-6)
}
func lightLinearColor(_ l: Light) -> SIMD3<Float> {
    if l.kelvin > 0 {
        let s = kelvinRGB(l.kelvin)
        func lin(_ c: Double) -> Float { Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) }
        return SIMD3(lin(s.x), lin(s.y), lin(s.z))
    }
    return hexToLinear(l.color)
}
// Where a light really is: attached lights follow their part's position and turn.
func lightWorld(_ l: Light, parts: [Part]) -> (pos: SIMD3<Double>, R: [[Double]]) {
    let Rl = rotationXYZ(l.rot)
    let lp = SIMD3(l.pos[0], l.pos[1], l.pos[2])
    guard !l.part.isEmpty, let p = parts.first(where: { $0.id == l.part }) else { return (lp, Rl) }
    let Rp = rotationXYZ(p.rot)
    func mul(_ A: [[Double]], _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3(A[0][0] * v.x + A[0][1] * v.y + A[0][2] * v.z, A[1][0] * v.x + A[1][1] * v.y + A[1][2] * v.z, A[2][0] * v.x + A[2][1] * v.y + A[2][2] * v.z)
    }
    let R = (0..<3).map { i in (0..<3).map { j in (0..<3).reduce(0.0) { $0 + Rp[i][$1] * Rl[$1][j] } } }
    return (SIMD3(p.pos[0], p.pos[1], p.pos[2]) + mul(Rp, lp), R)
}
// The GPU light table, after everything else in the parts buffer: 5 float4 per light (Shaders.metal lightAt).
//  0 position, type (0 point 1 spot 2 area)   1 direction it shines (unit), bulb radius
//  2 emitted: point/spot intensity (W/sr) or area radiance, per colour channel; w = 1 visible to the camera
//  3 spot: cos of the outer and inner edge; area: its X axis times half the width, half the depth
//  4 area: cells across, cells along
func appendLights(_ lights: [Light], parts: [Part], to out: inout [SIMD4<Float>]) -> (first: Int, count: Int) {
    let first = out.count
    var n = 0
    for l in lights where !l.hidden && l.power > 0 && (l.part.isEmpty || parts.contains { $0.id == l.part && !$0.hidden }) {
        let (p, R) = lightWorld(l, parts: parts)
        let down = SIMD3(-R[0][1], -R[1][1], -R[2][1]), xAxis = SIMD3(R[0][0], R[1][0], R[2][0])
        let col = lightLinearColor(l)
        let f = { (v: Double) in Float(v) }
        let t = Float(lightTypes.firstIndex(of: l.type) ?? 0)
        let area = l.size[0] * l.size[1]
        let e = l.type == "area" ? l.power / (.pi * max(area, 1e-6)) : l.power / (4 * .pi)
        out.append(SIMD4(f(p.x), f(p.y), f(p.z), t))
        out.append(SIMD4(SIMD3<Float>(simd_normalize(down)), f(l.radius)))
        out.append(SIMD4(col * f(e), l.visible ? 1 : 0))
        if l.type == "spot" {
            let outer = l.cone * .pi / 180, inner = max(l.cone - l.softEdge, 0) * .pi / 180
            out.append(SIMD4(f(cos(outer)), f(cos(inner)), 0, 0))
        } else {
            out.append(SIMD4(SIMD3<Float>(simd_normalize(xAxis)) * f(l.size[0] / 2), f(l.size[1] / 2)))
        }
        out.append(SIMD4(Float(l.cells[0]), Float(l.cells[1]), 0, 0))
        n += 1
    }
    return (first, n)
}

struct MatPreset { let key: String; let label: String; let mat: Mat; let color: String? }
let matPresets: [MatPreset] = [
    MatPreset(key: "plastic", label: "Plastic", mat: Mat(rough: 0.35), color: nil),
    MatPreset(key: "clay", label: "Clay", mat: Mat(rough: 0.95), color: nil),
    MatPreset(key: "paint", label: "Car paint", mat: Mat(rough: 0.45, coat: 1), color: nil),
    MatPreset(key: "metal", label: "Metal", mat: Mat(rough: 0.3, metal: 1), color: nil),
    MatPreset(key: "chrome", label: "Chrome", mat: Mat(rough: 0.03, metal: 1), color: "#e6e8ec"),
    MatPreset(key: "gold", label: "Gold", mat: Mat(rough: 0.18, metal: 1), color: "#ffe39e"),
    MatPreset(key: "glass", label: "Glass", mat: Mat(rough: 0, glass: 1, ior: 1.5), color: "#ffffff"),
    MatPreset(key: "frosted", label: "Frosted glass", mat: Mat(rough: 0.35, glass: 1, ior: 1.5), color: "#ffffff"),
    MatPreset(key: "water", label: "Water", mat: Mat(rough: 0, glass: 1, ior: 1.33, waves: 0.6), color: "#dff3f6"),
    MatPreset(key: "diamond", label: "Diamond", mat: Mat(rough: 0, glass: 1, ior: 2.42), color: "#ffffff"),
    MatPreset(key: "glow", label: "Glow", mat: Mat(rough: 0.5, glow: 3), color: nil),
]
func preset(_ key: String) -> MatPreset? { matPresets.first { $0.key == key } }

func restHeight(_ type: String, _ s: [Double]) -> Double {
    if type == "capsule" { return s[1] + s[0] }
    if type == "sphere" { return s[0] }
    if type == "fabric" { return 0.25 }               // clear of the floor with its waves
    return s[1]
}

struct Part: Codable, Equatable, Identifiable {
    var id: String
    var name: String
    var type: String
    var op = "add"
    var pos: [Double]
    var rot: [Double] = [0, 0, 0]
    var size: [Double]
    var round = 0.0
    var blend = 0.08
    var style = "smooth"
    var color: String
    var mirror: [Bool] = [false, false, false]
    var hidden = false
    var mat = Mat()
    var group = ""          // the object it belongs to: parts blend only with parts of the same object
    var mesh = ""           // a mesh part: the MeshRef id in the scene's `meshes`
    var material = ""       // a library material's id ("" = its own flat material)
    var hardEdge = false    // its material meets the others in its object with a crisp line, even where the shapes blend
    var fabric: FabricSpec? // a fabric part's tiles and waves (nil for every other type, and then not saved at all)
    var terrain: TerrainSpec?   // a terrain part's shape, erosion and look (Terrain.swift; nil for every other type)
    var forest: ForestSpec?     // a forest part's trees and where they grow (Forest.swift; nil for every other type)
    var link: String?       // (2026-12-06 morning only: a move-together group; read once, folded into the tree, then dropped)
    var parent = ""         // the CSG group it sits in (SceneDoc.groups); "" = the top-level group named by `group`
    var profile: ProfileSpec?   // an extrude or revolve part's 2D profile (Profiles.swift; nil for every other type)
    var sketch: Sketch?         // its sketch, when drawn in the sketcher (Sketch.swift): then the profile is the sketch's loops
    var sketch2: Sketch?        // a sweep's path, a loft's top profile
    var extrude: ExtrudeSpec?   // how far it runs, its taper, a revolve's angle (Profiles.swift); nil = symmetric, size[2] each way

    init(type: String) {
        let info = typeInfo[type]!
        id = newId(); name = info.label; self.type = type
        size = info.size; pos = [0, restHeight(type, info.size), 0]
        round = info.round ? 0.04 : 0
        color = nextColor()
        if type == "fabric" { fabric = FabricSpec(); color = "#d6d2cb"; mat = Mat(rough: 0.28, metal: 1); blend = 0 }   // platinum-ish
        if type == "extrude" { profile = extrudePresets[1].1; round = 0.02 }      // an arch
        if type == "terrain" { terrain = TerrainSpec(); color = "#8a7d6a"; mat = Mat(rough: 0.92); blend = 0 }
        if type == "forest" { forest = ForestSpec(); forest?.spacing = 1.2; forest?.height = 2.6; color = "#2f4a22"; mat = Mat(rough: 0.85); blend = 0 }
        if type == "revolve" { profile = revolvePresets[0].1 }                    // a vase
    }

    enum CodingKeys: String, CodingKey { case id, name, type, op, pos, rot, size, round, blend, style, color, mirror, hidden, mat, group, mesh, material, hardEdge, fabric, link, parent, profile, terrain, forest, sketch, extrude, sketch2 }
    struct Bad: Error { let why: String }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        guard let t = c.str(.type), typeInfo[t] != nil else { throw Bad(why: "unknown type \(c.str(.type) ?? "none")") }
        self.init(type: t)
        if let v = c.str(.id), !v.isEmpty { id = String(v.prefix(32)) }
        if let v = c.str(.name) { name = String(v.prefix(48)) }
        if let v = c.str(.op), partOps.contains(v) { op = v }
        if let v = c.str(.style), blendStyles.contains(v) { style = v }
        if let v = c.vec3(.pos) { pos = v }
        if let v = c.vec3(.rot) { rot = v }
        if let v = c.vec3(.size) { size = v.map { clampD($0, 0, 1000) } }
        if let v = c.num(.round) { round = clampD(v, t == "mesh" ? -1000 : 0, 1000) }   // a mesh can shrink, too
        if let v = c.num(.blend) { blend = clampD(v, 0, 1000) }
        if let v = c.str(.color), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { color = v.lowercased() }
        if let v = (try? c.decodeIfPresent([Bool].self, forKey: .mirror)) ?? nil, v.count == 3 { mirror = v }
        if let v = c.bool(.hidden) { hidden = v }
        if let v = c.str(.group) { group = String(v.prefix(48)) }
        if let v = c.str(.mesh) { mesh = String(v.prefix(32)) }
        if let v = c.str(.material) { material = String(v.prefix(32)) }
        if let v = c.bool(.hardEdge) { hardEdge = v }
        if let v = (try? c.decodeIfPresent(Mat.self, forKey: .mat)) ?? nil { mat = v }
        if t == "fabric", let v = (try? c.decodeIfPresent(FabricSpec.self, forKey: .fabric)) ?? nil { fabric = v }
        if t == "terrain" { terrain = ((try? c.decodeIfPresent(TerrainSpec.self, forKey: .terrain)) ?? nil) ?? TerrainSpec() }
        if t == "sweep" || t == "loft" {
            sketch = (try? c.decodeIfPresent(Sketch.self, forKey: .sketch)) ?? nil
            sketch2 = (try? c.decodeIfPresent(Sketch.self, forKey: .sketch2)) ?? nil
            extrude = (try? c.decodeIfPresent(ExtrudeSpec.self, forKey: .extrude)) ?? nil
        }
        if t == "forest" { forest = ((try? c.decodeIfPresent(ForestSpec.self, forKey: .forest)) ?? nil) ?? ForestSpec() }
        if let v = c.str(.link), !v.isEmpty { link = String(v.prefix(32)) }
        if let v = c.str(.parent) { parent = String(v.prefix(40)) }
        if t == "extrude" || t == "revolve" {
            // exactly what was saved: a sketched part has no profile; one with neither gets the type's starting shape
            profile = ((try? c.decodeIfPresent(ProfileSpec.self, forKey: .profile)) ?? nil).flatMap { $0.points.count >= 2 ? $0 : nil }
            sketch = (try? c.decodeIfPresent(Sketch.self, forKey: .sketch)) ?? nil
            extrude = (try? c.decodeIfPresent(ExtrudeSpec.self, forKey: .extrude)) ?? nil
            if profile == nil && sketch == nil { profile = t == "extrude" ? extrudePresets[1].1 : revolvePresets[0].1 }
        }
    }

    // a sphere around the centre that holds the part at any rotation
    var boundRadius: Double {
        let s = size
        switch type {
        case "sphere": return s[0]
        case "box", "mesh", "terrain", "forest", "sweep", "loft": return (s[0] * s[0] + s[1] * s[1] + s[2] * s[2]).squareRoot()
        case "extrude": let r = profileReach(self); return (r * r + s[2] * s[2]).squareRoot()
        case "revolve": return profileReach(self)
        case "cylinder": return (s[0] * s[0] + s[1] * s[1]).squareRoot()
        case "capsule": return s[1] + s[0]
        case "torus": return s[0] + s[1]
        case "cone": let r = max(s[0], s[2]); return (r * r + s[1] * s[1]).squareRoot()
        case "fabric":                                   // the sheet's corners at the top of its highest wave (+ a tile)
            let f = fabric ?? FabricSpec()
            let x = s[0] + f.pitch, z = s[2] + f.pitch, y = f.amp + f.allDents.reduce(0) { $0 + abs($1[2]) } + fabricShape(f, halfThick: s[1]).slab + f.pitch
            return (x * x + y * y + z * z).squareRoot()
        default: return max(s[0], s[1], s[2])
        }
    }
    var mirrorCentres: [[Double]] {
        var cs = [pos]
        for a in 0..<3 where mirror[a] { cs += cs.map { var m = $0; m[a] = -m[a]; return m } }
        return cs
    }
}

struct Settings: Codable, Equatable {
    var floor = true, floorY = 0.0, floorColor = "#54565a", grid = true, shadows = true, ao = true
    var lightAz = 35.0, lightEl = 55.0, bg = 1.0, res = 1.0
    var env = "studio", sunSize = 2.5, sunPower = 1.0, skyPower = 1.0, exposure = 1.0, bounces = 6.0, aperture = 0.0, maxSamples = 512.0
    var sunColor = "#fff7ec"                     // the sun's colour (#fff7ec is the white-gold it always was); warm it for golden hour
    var clouds = 0.0, cloudSize = 1.0, cloudSeed = 0.0   // clouds in the open-sky world: cover 0..1, size, which pattern
    // haze (aerial perspective): how thick it is at the ground (per metre; 0 = none), the height over which it thins to a
    // third, and its colour (what the haze itself glows with: the sky's light it scatters toward you)
    var haze = 0.0, hazeHeight = 4.0, hazeColor = "#9aa7b8"
    // the floor as open water to the horizon (Ocean.swift): its body's colour (deep water); the sea state: wind (m/s at
    // 10 m), the way it blows (degrees from +x toward +z), fetch (km of open water it has blown over), and the seed of the
    // waves' pattern; then the look: Waves (0 calm mirror ... 1 as the wind makes them ... 3), choppiness (sharp crests,
    // 0 ... 2), foam (whitecaps where crests fold, 0 ... 2). waterWaveSize is only read from scenes made before 2026-12-06
    // (the old sine waves), to set their wind.
    var water = false, waterColor = "#0b2a33", waterWaves = 1.0, waterWaveSize = 1.5
    var waterWind = 8.0, waterWindDir = 30.0, waterFetch = 120.0, waterChop = 0.8, waterFoam = 1.0, waterSeed = 0.0
    init() {}
    enum CodingKeys: String, CodingKey {
        case floor, floorY, floorColor, grid, shadows, ao, lightAz, lightEl, bg, res, env, sunSize, sunPower, skyPower, exposure, bounces, aperture, maxSamples
        case sunColor, clouds, cloudSize, cloudSeed, haze, hazeHeight, hazeColor, water, waterColor, waterWaves, waterWaveSize
        case waterWind, waterWindDir, waterFetch, waterChop, waterFoam, waterSeed
    }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let z = Settings()
        floor = c.bool(.floor) ?? z.floor; floorY = c.num(.floorY) ?? z.floorY; grid = c.bool(.grid) ?? z.grid
        if let v = c.str(.floorColor), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { floorColor = v }
        shadows = c.bool(.shadows) ?? z.shadows; ao = c.bool(.ao) ?? z.ao
        lightAz = c.num(.lightAz) ?? z.lightAz; lightEl = c.num(.lightEl) ?? z.lightEl; bg = c.num(.bg) ?? z.bg; res = c.num(.res) ?? z.res
        if let v = c.str(.env), worlds.contains(v) { env = v }
        sunSize = c.num(.sunSize) ?? z.sunSize; sunPower = c.num(.sunPower) ?? z.sunPower; skyPower = c.num(.skyPower) ?? z.skyPower
        exposure = c.num(.exposure) ?? z.exposure; bounces = clampD((c.num(.bounces) ?? z.bounces).rounded(), 1, 16)
        aperture = c.num(.aperture) ?? z.aperture; maxSamples = clampD((c.num(.maxSamples) ?? z.maxSamples).rounded(), 1, 100000)
        if let v = c.str(.sunColor), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { sunColor = v.lowercased() }
        clouds = clampD(c.num(.clouds) ?? 0, 0, 1); cloudSize = clampD(c.num(.cloudSize) ?? 1, 0.05, 20); cloudSeed = c.num(.cloudSeed) ?? 0
        haze = clampD(c.num(.haze) ?? 0, 0, 10); hazeHeight = clampD(c.num(.hazeHeight) ?? 4, 0.05, 10000)
        if let v = c.str(.hazeColor), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { hazeColor = v.lowercased() }
        water = c.bool(.water) ?? false
        if let v = c.str(.waterColor), v.range(of: "^#[0-9a-fA-F]{6}$", options: .regularExpression) != nil { waterColor = v.lowercased() }
        waterWaves = clampD(c.num(.waterWaves) ?? (c.contains(.water) ? 0.8 : 1), 0, 3); waterWaveSize = clampD(c.num(.waterWaveSize) ?? 1.5, 0.05, 100)
        // a scene from before the ocean (sine waves "size" metres long): a wind whose waves are about that size
        waterWind = clampD(c.num(.waterWind) ?? (c.contains(.water) ? (3.4 * waterWaveSize).squareRoot() : 8), 0.5, 40)
        waterWindDir = c.num(.waterWindDir) ?? 30; waterFetch = clampD(c.num(.waterFetch) ?? 120, 0.2, 5000)
        waterChop = clampD(c.num(.waterChop) ?? 0.8, 0, 2); waterFoam = clampD(c.num(.waterFoam) ?? 1, 0, 2)
        waterSeed = (c.num(.waterSeed) ?? 0).rounded()
    }
}

struct CameraState: Codable, Equatable { var pos: [Double]; var target: [Double]; var fov: Double? = nil }   // fov: vertical degrees, absent = 40

struct SceneDoc: Codable, Equatable {
    var format = "chimera-sdf"
    var version = 1
    var name = ""
    var settings = Settings()
    var camera: CameraState?
    var parts: [Part] = []
    var meshes: [MeshRef] = []            // the mesh files the scene's mesh parts use
    var materials: [MaterialDef] = []     // the scene's material library
    var lights: [Light] = []              // point, spot and area lights
    var groups: [CSGGroup] = []           // the CSG tree's groups (parts name theirs in `parent`)
    init() {}
    enum CodingKeys: String, CodingKey { case format, version, name, settings, camera, parts, meshes, materials, lights, groups }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        name = String((c.str(.name) ?? "").prefix(64))
        settings = ((try? c.decodeIfPresent(Settings.self, forKey: .settings)) ?? nil) ?? Settings()
        camera = (try? c.decodeIfPresent(CameraState.self, forKey: .camera)) ?? nil
        // each part on its own, so one bad part doesn't lose the scene
        var out: [Part] = []
        var ids = Set<String>()
        if var list = try? c.nestedUnkeyedContainer(forKey: .parts) {
            while !list.isAtEnd {
                if var p = try? list.decode(Part.self) {
                    if ids.contains(p.id) { p.id = newId() }
                    ids.insert(p.id)
                    out.append(p)
                } else if (try? list.decode(Skip.self)) == nil {
                    break                                   // not even an object: stop rather than loop
                }
            }
        }
        parts = out
        meshes = ((try? c.decodeIfPresent([MeshRef].self, forKey: .meshes)) ?? nil) ?? []
        materials = ((try? c.decodeIfPresent([MaterialDef].self, forKey: .materials)) ?? nil) ?? []
        lights = Array((((try? c.decodeIfPresent([Light].self, forKey: .lights)) ?? nil) ?? []).prefix(512))
        groups = Array((((try? c.decodeIfPresent([CSGGroup].self, forKey: .groups)) ?? nil) ?? []).prefix(4096))
    }
    // what a part really looks like: its library material if it has one, else its own
    func look(_ p: Part) -> (color: String, mat: Mat) {
        if !p.material.isEmpty, let m = materials.first(where: { $0.id == p.material }) { return (m.color, m.mat) }
        return (p.color, p.mat)
    }
    private struct Skip: Decodable {}
}

extension SceneDoc {
    // Keep the tree tidy (run on every load and every edit): a part with no (or a lost) parent goes into the top-level group
    // named after its `group` (made if needed; a morning-of-2026-12-06 `link` shared by all of a group's parts makes it one
    // piece); a group whose parent is lost, or that sits in a loop or deeper than the GPU's stack, goes to the top level;
    // groups with no parts left in them go; and every part's `group` is set to its top-level group's name (what the web
    // version, which knows only objects, reads).
    mutating func normalizeTree() {
        var index: [String: Int] = [:]
        for (i, g) in groups.enumerated() { if index[g.id] != nil { groups[i].id = "G" + String(newId().dropFirst()) }; index[groups[i].id] = i }
        var made: [String: Int] = [:]
        for i in parts.indices where parts[i].parent.isEmpty || index[parts[i].parent] == nil {
            let name = parts[i].group
            if let gi = made[name] ?? groups.firstIndex(where: { $0.parent.isEmpty && $0.name == name }) {
                parts[i].parent = groups[gi].id; made[name] = gi
            } else {
                var g = CSGGroup(name: name)
                let mates = parts.filter { ($0.parent.isEmpty || index[$0.parent] == nil) && $0.group == name }
                if let l = mates.first?.link, mates.allSatisfy({ $0.link == l }) { g.closed = true }
                groups.append(g); index[g.id] = groups.count - 1; made[name] = groups.count - 1
                parts[i].parent = g.id
            }
        }
        for i in parts.indices { parts[i].link = nil }
        let t = csgTree(parts, groups)                    // its parents have the loops and the too-deep cut already
        for i in groups.indices {
            let pi = t.parentOfGroup[i]
            groups[i].parent = pi >= 0 ? groups[pi].id : ""
        }
        var used = Set<Int>()
        for i in parts.indices { var j = t.parentOfPart[i]; while j >= 0 && !used.contains(j) { used.insert(j); j = t.parentOfGroup[j] } }
        groups = groups.enumerated().filter { used.contains($0.offset) }.map(\.element)
        let byId = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        for i in parts.indices {
            var g = byId[parts[i].parent]
            while let up = g, !up.parent.isEmpty, let next = byId[up.parent] { g = next }
            parts[i].group = g?.name ?? parts[i].group
        }
    }
    func groupIndex(_ id: String) -> Int? { groups.firstIndex { $0.id == id } }
    // a group's path from the top ("Room / Lamp / Shade"), for pickers
    func groupPath(_ id: String) -> String {
        var names: [String] = [], g = groups.first { $0.id == id }, n = 0
        while let x = g, n < maxTreeDepth + 2 { names.insert(x.name.isEmpty ? "(shared)" : x.name, at: 0); g = groups.first { $0.id == x.parent }; n += 1 }
        return names.joined(separator: " / ")
    }
    // every part inside a group, however deep
    func partsInside(_ id: String) -> [Int] {
        var inside: Set<String> = [id], grew = true
        while grew { grew = false; for g in groups where !inside.contains(g.id) && inside.contains(g.parent) { inside.insert(g.id); grew = true } }
        return parts.indices.filter { inside.contains(parts[$0].parent) }
    }
    func groupsInside(_ id: String) -> [String] {
        var inside: [String] = [], set: Set<String> = [id], grew = true
        while grew { grew = false; for g in groups where !set.contains(g.id) && set.contains(g.parent) { set.insert(g.id); inside.append(g.id); grew = true } }
        return inside
    }
    func depth(ofGroup id: String) -> Int {
        var d = 0, g = groups.first { $0.id == id }
        while let x = g, d <= maxTreeDepth + 1 { d += 1; g = x.parent.isEmpty ? nil : groups.first { $0.id == x.parent } }
        return d
    }
}

func emptyScene() -> SceneDoc { SceneDoc() }

func demoScene() -> SceneDoc {
    var s = SceneDoc()
    s.name = "demo"
    s.camera = CameraState(pos: [2.2, 1.7, 2.9], target: [0, 0.45, 0])
    var base = Part(type: "box"); base.name = "Base"; base.pos = [0, 0.25, 0]; base.size = [0.6, 0.25, 0.4]; base.round = 0.08; base.color = "#4f6fae"; base.blend = 0; base.mat = preset("paint")!.mat
    var head = Part(type: "sphere"); head.name = "Head"; head.pos = [0.22, 0.68, 0]; head.size = [0.36, 0.36, 0.36]; head.color = "#e0823f"; head.blend = 0.12; head.mat = preset("plastic")!.mat
    var ring = Part(type: "torus"); ring.name = "Ring"; ring.pos = [-0.36, 0.62, 0]; ring.rot = [90, 0, 0]; ring.size = [0.24, 0.07, 0]; ring.color = "#ffe39e"; ring.blend = 0.06; ring.mat = preset("gold")!.mat
    var hole = Part(type: "cylinder"); hole.name = "Hole"; hole.op = "subtract"; hole.pos = [0.22, 0.68, 0]; hole.rot = [90, 0, 0]; hole.size = [0.13, 0.6, 0.13]; hole.round = 0; hole.color = "#c9ccd4"; hole.blend = 0.03
    var stripe = Part(type: "box"); stripe.name = "Stripe"; stripe.op = "paint"; stripe.pos = [0, 0.22, 0]; stripe.size = [0.7, 0.04, 0.5]; stripe.round = 0; stripe.color = "#e8e8ec"; stripe.blend = 0.01
    s.parts = [base, head, ring, hole, stripe]
    return s
}

func poolScene() -> SceneDoc {
    var s = SceneDoc()
    s.name = "pool"
    s.settings.env = "sky"; s.settings.lightAz = 30; s.settings.lightEl = 62; s.settings.sunSize = 0.6; s.settings.bounces = 10
    s.settings.floorColor = "#bfe2ec"; s.settings.exposure = 0.8
    s.camera = CameraState(pos: [2.3, 2.1, 2.7], target: [0.35, 0.15, 0.05])
    var walls = Part(type: "box"); walls.name = "Pool walls"; walls.pos = [0, 0.25, 0]; walls.size = [1.2, 0.25, 0.8]; walls.round = 0.03; walls.color = "#e9eef0"; walls.blend = 0; walls.mat = Mat(rough: 0.6); walls.group = "Pool"
    var inside = Part(type: "box"); inside.name = "Pool inside"; inside.op = "subtract"; inside.pos = [0, 0.3, 0]; inside.size = [1.1, 0.4, 0.7]; inside.round = 0; inside.color = "#e9eef0"; inside.blend = 0.02; inside.group = "Pool"
    var water = Part(type: "box"); water.name = "Water"; water.pos = [0, 0.17, 0]; water.size = [1.095, 0.22, 0.695]; water.round = 0; water.color = "#dff3f6"; water.blend = 0; water.mat = preset("water")!.mat; water.group = "Water"
    var ball = Part(type: "sphere"); ball.name = "Glass ball"; ball.pos = [1.75, 0.3, 0.45]; ball.size = [0.3, 0.3, 0.3]; ball.color = "#ffffff"; ball.blend = 0; ball.mat = preset("glass")!.mat; ball.group = "Glass ball"
    s.parts = [walls, inside, water, ball]
    return s
}

// one sphere around everything that adds material: rays only march inside it
func sceneBound(_ parts: [Part]) -> SIMD4<Float> {
    var spheres: [(SIMD3<Double>, Double)] = []
    for p in parts where !p.hidden && p.op == "add" {
        let grow = (p.style == "goop" ? 3 : 1.5) * max(p.blend, 0)
        let r = p.boundRadius + grow + 0.01
        for c in p.mirrorCentres { spheres.append((SIMD3(c[0], c[1], c[2]), r)) }
    }
    guard !spheres.isEmpty else { return .zero }
    var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
    for (c, r) in spheres { lo = simd_min(lo, c - r); hi = simd_max(hi, c + r) }
    let ctr = (lo + hi) / 2
    var r = 0.0
    for (c, rr) in spheres { r = max(r, simd_length(c - ctr) + rr) }
    return SIMD4(Float(ctr.x), Float(ctr.y), Float(ctr.z), Float(r))
}

func hexToLinear(_ hex: String) -> SIMD3<Float> {
    let n = Int(hex.dropFirst(), radix: 16) ?? 0x808080
    func lin(_ v: Int) -> Float { let c = Float(v) / 255; return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4) }
    return SIMD3(lin((n >> 16) & 255), lin((n >> 8) & 255), lin(n & 255))
}

// three.js Matrix4.makeRotationFromEuler, order 'XYZ' (copied from three.core.js so both versions turn things the same);
// returned as rows of R (row-major 3x3)
func rotationXYZ(_ degrees: [Double]) -> [[Double]] {
    let x = degrees[0] * .pi / 180, y = degrees[1] * .pi / 180, z = degrees[2] * .pi / 180
    let a = cos(x), b = sin(x), c = cos(y), d = sin(y), e = cos(z), f = sin(z)
    let ae = a * e, af = a * f, be = b * e, bf = b * f
    return [[c * e, -c * f, d],
            [af + be * d, ae - bf * d, -b * c],
            [bf - ae * d, be + af * d, a * c]]
}
// three.js Euler.setFromRotationMatrix, order 'XYZ'; m = rows of R; result in degrees
func eulerXYZ(_ m: [[Double]]) -> [Double] {
    let m13 = m[0][2]
    let y = asin(max(-1, min(1, m13)))
    var x: Double, z: Double
    if abs(m13) < 0.9999999 { x = atan2(-m[1][2], m[2][2]); z = atan2(-m[0][1], m[0][0]) } else { x = atan2(m[2][1], m[1][1]); z = 0 }
    return [x, y, z].map { ($0 * 180 / .pi * 100).rounded() / 100 }
}

// ------------------------------------------------------------ the CSG tree (2026-12-06)
// Every part sits in a group; groups sit in groups, up to maxTreeDepth deep; the scene's top level holds groups only (the
// "objects" of before). Inside a group its children (parts and groups) come in order, each folding into what came before
// it with its own op (add, subtract, intersect, and for parts paint), blend and style; a group starts from nothing, and when
// it ends its result joins its parent's the same way, with the group's own op, blend and style. So (A - B) + (C - D) is two
// groups, and D never touches A. Order among siblings: where each one's first part is in the scene's part list (so moving
// parts in the list moves things in the tree too). A part with no parent (scenes from before 2026-12-06, and parts made by
// code that only names an object) goes into a top-level group named after its `group`: the same scene as before, exactly.
let maxTreeDepth = 16
let groupOps = ["add", "subtract", "intersect"]
struct CSGGroup: Codable, Equatable, Identifiable {
    var id = "G" + String(newId().dropFirst())
    var name = "Group"
    var parent = ""                // the group it sits in ("" = the scene's top level)
    var op = "add"                 // how it joins what came before it in its parent: add, subtract or intersect
    var blend = 0.0                // how far it flows into that (0 = a clean edge: top-level objects never blend)
    var style = "smooth"
    var hidden = false
    var closed = false             // one piece: a click on any part inside selects the whole group
    var bake = 0                   // > 0: drawn from a stored distance field this many cells across (Bake.swift); 0 = live
    init() {}
    init(name: String, parent: String = "", closed: Bool = false) { self.name = name; self.parent = parent; self.closed = closed }
    enum CodingKeys: String, CodingKey { case id, name, parent, op, blend, style, hidden, closed, bake }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        if let v = c.str(.id), !v.isEmpty { id = String(v.prefix(40)) }
        name = String((c.str(.name) ?? "Group").prefix(48)); parent = String((c.str(.parent) ?? "").prefix(40))
        if let v = c.str(.op), groupOps.contains(v) { op = v }
        blend = clampD(c.num(.blend) ?? 0, 0, 1000)
        if let v = c.str(.style), blendStyles.contains(v) { style = v }
        hidden = c.bool(.hidden) ?? false; closed = c.bool(.closed) ?? false
        if let v = c.num(.bake), meshResolutions.contains(Int(v)) { bake = Int(v) }
    }
}
// The tree as the renderer sees it: the scene's groups, then a stand-in for each object named by parts with no parent.
struct CSGTree {
    var groups: [CSGGroup] = []
    var parentOfPart: [Int] = []       // per part: its group (an index into groups)
    var parentOfGroup: [Int] = []      // per group: its parent group, -1 = the top level
    var depth: [Int] = []              // per group: 1 at the top level
}
func csgTree(_ parts: [Part], _ groups: [CSGGroup]) -> CSGTree {
    var t = CSGTree()
    t.groups = groups
    var index: [String: Int] = [:]
    for (i, g) in groups.enumerated() where index[g.id] == nil { index[g.id] = i }
    var legacy: [String: Int] = [:]
    t.parentOfPart = parts.map { p in
        if !p.parent.isEmpty, let i = index[p.parent] { return i }
        if let i = legacy[p.group] { return i }
        var g = CSGGroup(name: p.group); g.id = "~" + p.group
        t.groups.append(g); legacy[p.group] = t.groups.count - 1
        return t.groups.count - 1
    }
    t.parentOfGroup = t.groups.map { g in g.parent.isEmpty ? -1 : (index[g.parent] ?? -1) }
    // a loop, or a chain deeper than the GPU's stack, is cut: that group goes to the top level
    for i in t.groups.indices {
        var seen: Set<Int> = [i], j = t.parentOfGroup[i], d = 1
        while j >= 0 {
            if seen.contains(j) || d >= maxTreeDepth { t.parentOfGroup[i] = -1; break }
            seen.insert(j); j = t.parentOfGroup[j]; d += 1
        }
    }
    t.depth = t.groups.indices.map { i in var d = 1, j = t.parentOfGroup[i]; while j >= 0 { d += 1; j = t.parentOfGroup[j] }; return d }
    return t
}
enum CSGStep: Equatable { case part(Int), begin(Int), end(Int) }   // a part (index into parts), a group opening or closing
// The program: the tree walked depth first, siblings in order. Hidden parts and hidden groups (and all inside them) are
// left out, and so is any part `include` turns down (a mesh not baked yet); a group with nothing left in it is left out.
func csgProgram(_ parts: [Part], _ t: CSGTree, include: (Int) -> Bool = { _ in true }) -> [CSGStep] {
    let G = t.groups.count
    var hiddenG = [Bool](repeating: false, count: G)
    for g in 0..<G { var j = g; while j >= 0 { if t.groups[j].hidden { hiddenG[g] = true; break }; j = t.parentOfGroup[j] } }
    var first = [Int](repeating: Int.max, count: G)
    var kids = [[(Int, CSGStep)]](repeating: [], count: G + 1)       // [0] = the top level, [g + 1] = group g
    for (i, p) in parts.enumerated() where !p.hidden && include(i) {
        let g = t.parentOfPart[i]
        guard !hiddenG[g] else { continue }
        kids[g + 1].append((i, .part(i)))
        var j = g
        while j >= 0 && first[j] > i { first[j] = i; j = t.parentOfGroup[j] }
    }
    for g in 0..<G where first[g] != Int.max { kids[t.parentOfGroup[g] + 1].append((first[g], .begin(g))) }
    var out: [CSGStep] = []
    func emit(_ list: Int) {
        for (_, s) in kids[list].sorted(by: { $0.0 < $1.0 }) {
            if case .begin(let g) = s { out.append(.begin(g)); emit(g + 1); out.append(.end(g)) } else { out.append(s) }
        }
    }
    emit(0)
    return out
}

// The part grid (the shader's mapD): a box of cells over the scene, each listing (in program order) the rows to run there:
// the parts whose reach (bounding sphere + blend zone) comes within `margin` of the cell, the opening and closing rows of
// every group they sit in, and, wherever a group is present, its intersecting children (an intersecting part or group cuts
// away everything of its group there, even from far off; one whose shapes are all far simply comes out empty, which is
// right). A part left out of a cell is therefore at least (the way out of the cell + margin) away from any point in it.
// The box covers the ordinary parts; a few huge ones (a ground slab) don't stretch it, they are simply in every cell.
// Off (dims 0) for small scenes, where it would cost more than it saves.
struct PartGrid {
    var origin = SIMD3<Float>.zero, cell: Float = 1, margin: Float = 0, dims = SIMD3<Int32>.zero
    var cells: [SIMD2<UInt32>] = [], list: [UInt32] = []
    var on: Bool { dims.x > 0 }
}
// What packing produced: per program row, the part it is (or -1 for a group's row), the steps, and the tree they came from.
struct PackedProgram { var rows: [Int] = []; var steps: [CSGStep] = []; var tree = CSGTree(); var dropped = 0 }
// The most rows the GPU program holds (each part one row, each group two). Was 8192, and a longer program was cut short
// silently (parts past it simply vanished, also from a bake): a 10,000-blob statue needs more. Past this, whole top-level
// groups are left off the end (never half a group) and `dropped` says how many rows went.
let maxProgramRows = 262_144
// margin: nil = the view's (0.3 m, so contact shading and soft shadows read true; 3 cm past 8,192 rows, where 0.3 m would
// list thousands of parts in every cell); a bake's measuring renderer passes its own (only the surface needs to be true)
func buildPartGrid(_ parts: [Part], program pp: PackedProgram, minParts: Int = 12, targetCells: Double = 32768, margin wanted: Double? = nil) -> PartGrid {
    var g = PartGrid()
    let partRows = pp.rows.indices.filter { pp.rows[$0] >= 0 }
    guard partRows.count >= minParts, pp.rows.count <= maxProgramRows else { return g }
    let t = pp.tree
    var beginRow: [Int: Int] = [:], endRow: [Int: Int] = [:]
    for (k, s) in pp.steps.enumerated() {
        if case .begin(let gi) = s { beginRow[gi] = k }
        if case .end(let gi) = s { endRow[gi] = k }
    }
    // the intersecting children of each group ([0] = the top level): part rows, and groups
    var interParts = [[Int]](repeating: [], count: t.groups.count + 1), interGroups = [[Int]](repeating: [], count: t.groups.count + 1)
    for k in partRows where parts[pp.rows[k]].op == "intersect" { interParts[t.parentOfPart[pp.rows[k]] + 1].append(k) }
    for gi in t.groups.indices where t.groups[gi].op == "intersect" && beginRow[gi] != nil { interGroups[t.parentOfGroup[gi] + 1].append(gi) }
    struct Reach { var c: [SIMD3<Double>]; var r: Double }
    var reach: [Int: Reach] = [:]
    for k in partRows {
        let p = parts[pp.rows[k]], kk = max(p.blend, 0)
        let zone = p.op == "paint" ? kk : kk * (styleZone[p.style] ?? 4)
        reach[k] = Reach(c: p.mirrorCentres.map { SIMD3($0[0], $0[1], $0[2]) }, r: p.boundRadius + zone)
    }
    // the box: every reach except the huge ones (over 4x the median), which would stretch the cells
    let radii = partRows.map { reach[$0]!.r }.sorted()
    let limit = max(radii[radii.count / 2] * 4, 1e-3)
    var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
    for k in partRows { let r = reach[k]!; if r.r <= limit { for c in r.c { lo = simd_min(lo, c - r.r); hi = simd_max(hi, c + r.r) } } }
    guard lo.x.isFinite else { return g }
    let ext = simd_max(hi - lo, SIMD3(repeating: 1e-3))
    let cell = max(cbrt(ext.x * ext.y * ext.z / targetCells), 1e-3)
    var dims = SIMD3<Int32>(1, 1, 1)
    for a in 0..<3 { dims[a] = Int32(min(128, max(1, Int((ext[a] / cell).rounded(.up))))) }
    // the margin keeps the cap well above what contact shading and soft shadows probe (0.15-0.25 out from a surface)
    let margin = wanted.map { max(cell, $0) } ?? max(cell, partRows.count > 8192 ? 0.03 : 0.3)
    let n = Int(dims.x) * Int(dims.y) * Int(dims.z)
    var listed = [[Int]](repeating: [], count: n)
    func idx(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * Int(dims.y) + y) * Int(dims.x) + x }
    for k in partRows where parts[pp.rows[k]].op != "intersect" {
        let r = reach[k]!, rr = r.r + margin
        var seen = Set<Int>()
        for c in r.c {
            var a = SIMD3<Int>.zero, b = SIMD3<Int>.zero
            for ax in 0..<3 {
                a[ax] = max(0, Int(((c[ax] - rr - lo[ax]) / cell).rounded(.down)))
                b[ax] = min(Int(dims[ax]) - 1, Int(((c[ax] + rr - lo[ax]) / cell).rounded(.down)))
            }
            if a.x > b.x || a.y > b.y || a.z > b.z { continue }
            for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x {
                let cmin = lo + SIMD3(Double(x), Double(y), Double(z)) * cell, cmax = cmin + cell
                if simd_length(c - simd_clamp(c, cmin, cmax)) <= rr { seen.insert(idx(x, y, z)) }
            } } }
        }
        for ci in seen { listed[ci].append(k) }
    }
    g.cells.reserveCapacity(n)
    for ci in 0..<n {
        var rows = Set(listed[ci])
        if !rows.isEmpty {
            var present = Set<Int>()
            func mark(_ gi: Int) { var j = gi; while j >= 0 && !present.contains(j) { present.insert(j); j = t.parentOfGroup[j] } }
            for k in listed[ci] { mark(t.parentOfPart[pp.rows[k]]) }
            // intersecting children of every present group (and of the top level), until nothing new comes in
            var queue = [-1] + Array(present)
            var done = Set<Int>()
            while let gi = queue.popLast() {
                if done.contains(gi) { continue }
                done.insert(gi)
                for k in interParts[gi + 1] { rows.insert(k) }
                for cg in interGroups[gi + 1] where !present.contains(cg) { present.insert(cg); queue.append(cg) }
            }
            for gi in present { if let b = beginRow[gi], let e = endRow[gi] { rows.insert(b); rows.insert(e) } }
        }
        let sorted = rows.sorted()
        g.cells.append(SIMD2(UInt32(g.list.count), UInt32(sorted.count)))
        g.list += sorted.map { UInt32($0) }
    }
    g.origin = SIMD3<Float>(lo); g.cell = Float(cell); g.margin = Float(margin); g.dims = dims
    return g
}

// The GPU material table: 6 float4 per material (Shaders.metal `materialAt`), and 2 per layer (`applyLayers`):
//  0 colour, roughness   1 metal, glass, IOR, coat   2 glow, waves, wave size, pattern   3 second colour, pattern scale
//  4 contrast, bump, sheen, subsurface   5 first layer, layer count
// Library materials come first (in library order), then one entry per part that keeps its own material.
struct MaterialTable { var mats: [SIMD4<Float>] = []; var layers: [SIMD4<Float>] = []; var index: [String: Int] = [:]
    var fabric: [SIMD4<Float>] = []        // the fabric parts' blocks (fabricRows + one per extra dent), after the layers
}
func gpuMaterial(_ color: String, _ m: Mat, pattern: String = "none", color2: String = "#808080", scale: Double = 0.25, contrast: Double = 1,
                 bump: Double = 0, sheen: Double = 0, subsurface: Double = 0, layerStart: Int = 0, layerCount: Int = 0) -> [SIMD4<Float>] {
    let c = hexToLinear(color), c2 = hexToLinear(color2), f = { (v: Double) in Float(v) }
    return [SIMD4(c, f(m.rough)), SIMD4(f(m.metal), f(m.glass), f(m.ior), f(m.coat)),
            SIMD4(f(m.glow), f(m.waves), f(m.waveSize), Float(materialPatterns.firstIndex(of: pattern) ?? 0)),
            SIMD4(c2, f(max(scale, 1e-4))), SIMD4(f(contrast), f(bump), f(sheen), f(subsurface)),
            SIMD4(Float(layerStart), Float(layerCount), 0, 0)]
}
func buildMaterialTable(_ library: [MaterialDef]) -> MaterialTable {
    var t = MaterialTable()
    for (i, m) in library.enumerated() { t.index[m.id] = i }
    for m in library {
        let start = t.layers.count / 2
        var count = 0
        for l in m.layers.prefix(4) {
            guard let li = t.index[l.material] else { continue }
            t.layers += [SIMD4(Float(li), Float(layerMasks.firstIndex(of: l.mask) ?? 0), Float(l.threshold), Float(l.softness)),
                         SIMD4(Float(l.scale), l.invert ? 1 : 0, Float(l.amount), 0)]
            count += 1
        }
        t.mats += gpuMaterial(m.color, m.mat, pattern: m.pattern, color2: m.color2, scale: m.patternScale, contrast: m.contrast,
                              bump: m.bump, sheen: m.sheen, subsurface: m.subsurface, layerStart: start, layerCount: count)
    }
    return t
}
func packParts(_ parts: [Part], groups: [CSGGroup] = [], meshSlots: [String: Int] = [:], into out: inout [SIMD4<Float>]) -> [Int] {
    packScene(parts, groups: groups, library: [], meshSlots: meshSlots, terrains: TerrainLibrary.headless.fields(for: parts), into: &out).rows
}
// Everything the GPU reads from the parts buffer: the program's rows (8 float4 each: a part, or a group opening or closing),
// then the material table, then the layers, then the fabric blocks, with every reference turned into an absolute row
// (Shaders.metal matAt / surfaceDetail / fabricDist).
@discardableResult
func packScene(_ parts: [Part], groups: [CSGGroup] = [], library: [MaterialDef], meshSlots: [String: Int] = [:],
               terrains: [String: TerrainField] = [:], waterLevel: Double? = nil, into out: inout [SIMD4<Float>]) -> PackedProgram {
    var t = buildMaterialTable(library)
    let pp = packParts(parts, groups: groups, meshSlots: meshSlots, terrains: terrains, waterLevel: waterLevel, table: &t, into: &out)
    let rows = pp.rows
    let base = out.count, layerBase = base + t.mats.count, fabricBase = layerBase + t.layers.count
    for k in rows.indices where rows[k] >= 0 { out[k * 8 + 6].x = Float(base) + out[k * 8 + 6].x * 6 }
    for k in rows.indices where rows[k] >= 0 && ["fabric", "extrude", "revolve", "terrain", "forest", "sweep", "loft"].contains(parts[rows[k]].type) { out[k * 8 + 7].x = Float(fabricBase) + out[k * 8 + 7].x }
    for j in stride(from: 5, to: t.mats.count, by: 6) { t.mats[j].x = Float(layerBase) + t.mats[j].x * 2 }
    for j in stride(from: 0, to: t.layers.count, by: 2) { t.layers[j].x = Float(base) + t.layers[j].x * 6 }
    out += t.mats
    out += t.layers
    out += t.fabric
    return pp
}
// A group's rows. Opening (type 15): its bounding sphere (centre; radius in row 1 .z) around everything inside it, grown
// by every inside blend, so a ray far from it can skip it whole; row 2 .x = the row that closes it. Closing (type 14): how
// the group joins its parent (op, style, blend k and its zone), as a part would.
private func groupRows(_ g: CSGGroup, sphere: SIMD4<Double>, closeRow: Int) -> [SIMD4<Float>] {
    let op = groupOps.firstIndex(of: g.op) ?? 0, st = blendStyles.firstIndex(of: g.style) ?? 0, k = max(g.blend, 0)
    let zone = k * (styleZone[g.style] ?? 4)
    var r = [SIMD4<Float>](repeating: .zero, count: 8)
    r[0] = SIMD4(Float(sphere.x), Float(sphere.y), Float(sphere.z), 0)
    r[1] = SIMD4(Float(15 | (op << 4) | (st << 7)), Float(zone), Float(sphere.w), Float(k))
    r[2] = SIMD4(Float(closeRow), 0, 0, 0)
    return r
}
private func closeRows(_ g: CSGGroup) -> [SIMD4<Float>] {
    let op = groupOps.firstIndex(of: g.op) ?? 0, st = blendStyles.firstIndex(of: g.style) ?? 0, k = max(g.blend, 0)
    var r = [SIMD4<Float>](repeating: .zero, count: 8)
    r[1] = SIMD4(Float(14 | (op << 4) | (st << 7)), Float(k * (styleZone[g.style] ?? 4)), 0, Float(k))
    return r
}
// a sphere around several (centre, radius): the box's middle, then the farthest reach from it
private func sphereAround(_ s: [(SIMD3<Double>, Double)]) -> SIMD4<Double> {
    guard !s.isEmpty else { return .zero }
    var lo = SIMD3<Double>(repeating: .infinity), hi = SIMD3<Double>(repeating: -.infinity)
    for (c, r) in s { lo = simd_min(lo, c - r); hi = simd_max(hi, c + r) }
    let ctr = (lo + hi) / 2
    return SIMD4(ctr, s.reduce(0) { max($0, simd_length($1.0 - ctr) + $1.1) })
}
// table: the scene's library materials (built with buildMaterialTable); a part with its own material gets an entry appended
func packParts(_ parts: [Part], groups: [CSGGroup] = [], meshSlots: [String: Int] = [:], terrains: [String: TerrainField] = [:],
               waterLevel: Double? = nil, table: inout MaterialTable, into out: inout [SIMD4<Float>]) -> PackedProgram {
    var pp = PackedProgram()
    out.removeAll(keepingCapacity: true)
    pp.tree = csgTree(parts, groups)
    pp.steps = csgProgram(parts, pp.tree) { i in parts[i].type != "mesh" || meshSlots[parts[i].mesh] != nil }
    if pp.steps.count > maxProgramRows {               // whole top-level groups off the end, never half of one
        var depth = 0, cut = 0
        for (k, s) in pp.steps.enumerated() where k < maxProgramRows {
            if case .begin = s { depth += 1 }
            if case .end = s { depth -= 1; if depth == 0 { cut = k + 1 } }
        }
        pp.dropped = pp.steps.count - cut
        pp.steps = Array(pp.steps.prefix(cut))
    }
    // each group's sphere, from its parts and inner groups (a grow of 1.5 blends, 3 for goop, as sceneBound)
    var spheres: [Int: [(SIMD3<Double>, Double)]] = [:]
    var stack: [Int] = []
    for s in pp.steps {
        switch s {
        case .begin(let gi): stack.append(gi)
        case .part(let i):
            let p = parts[i], grow = (p.style == "goop" ? 3 : 1.5) * max(p.blend, 0)
            if let gi = stack.last { spheres[gi, default: []] += p.mirrorCentres.map { (SIMD3($0[0], $0[1], $0[2]), p.boundRadius + grow) } }
        case .end(let gi):
            stack.removeLast()
            let g = pp.tree.groups[gi], sp = sphereAround(spheres[gi] ?? [])
            if let up = stack.last { spheres[up, default: []].append((SIMD3(sp.x, sp.y, sp.z), sp.w + (g.style == "goop" ? 3 : 1.5) * max(g.blend, 0))) }
        }
    }
    var closeAt: [Int: Int] = [:]
    for (k, s) in pp.steps.enumerated() { if case .end(let gi) = s { closeAt[gi] = k } }
    for (k, s) in pp.steps.enumerated() {
        switch s {
        case .begin(let gi):
            out += groupRows(pp.tree.groups[gi], sphere: sphereAround(spheres[gi] ?? []) + SIMD4(0, 0, 0, 0.01), closeRow: closeAt[gi] ?? k)
            pp.rows.append(-1)
        case .end(let gi):
            out += closeRows(pp.tree.groups[gi]); pp.rows.append(-1)
        case .part(let i):
            let p = parts[i]
            let slot = p.type == "mesh" ? (meshSlots[p.mesh] ?? 0) : 0
            let type = gpuTypeCode(p.type), op = partOps.firstIndex(of: p.op) ?? 0, st = blendStyles.firstIndex(of: p.style) ?? 0
            let kk = max(p.blend, 0)
            let zone = p.op == "paint" ? kk : kk * (styleZone[p.style] ?? 4)
            let mirror = (p.mirror[0] ? 1 : 0) | (p.mirror[1] ? 2 : 0) | (p.mirror[2] ? 4 : 0)
            let R = rotationXYZ(p.rot)
            // the shader needs world -> local, q = R^T (p - pos): its rows are the columns of R
            let col = { (j: Int) -> SIMD3<Float> in SIMD3(Float(R[0][j]), Float(R[1][j]), Float(R[2][j])) }
            let c = hexToLinear(p.color)
            let f = { (v: Double) -> Float in Float(v) }
            out.append(SIMD4(f(p.pos[0]), f(p.pos[1]), f(p.pos[2]), Float(mirror | (p.hardEdge ? 8 : 0))))
            // the code: type (4 bits; 14 and 15 are a group's closing and opening rows) | op << 4 | style << 7 | mesh slot << 11
            out.append(SIMD4(Float(type | (op << 4) | (st << 7) | (slot << 11)), f(zone), f(p.boundRadius), f(kk)))
            out.append(SIMD4(col(0), f(p.round)))
            out.append(SIMD4(col(1), f(p.mat.waves)))
            out.append(SIMD4(col(2), f(p.mat.waveSize)))
            out.append(SIMD4(f(p.size[0]), f(p.size[1]), f(p.size[2]), f(p.mat.coat)))
            var mi = table.index[p.material] ?? -1
            if p.material.isEmpty || mi < 0 { mi = table.mats.count / 6; table.mats += gpuMaterial(p.color, p.mat) }
            out.append(SIMD4(Float(mi), c.x, c.y, c.z))         // the material's number in the table (packScene makes it a row)
            if p.type == "fabric" {                              // a fabric: row 7 .x is its block (packScene makes it a row)
                out.append(SIMD4(Float(table.fabric.count), 0, 0, 0))   // its first row, counted from the start of the blocks
                table.fabric += fabricGPU(p.fabric ?? FabricSpec(), halfThick: p.size[1])
            } else if p.type == "extrude" || p.type == "revolve" || p.type == "sweep" || p.type == "loft" {   // row 7 .x: its block
                out.append(SIMD4(Float(table.fabric.count), 0, 0, 0))
                table.fabric += profileBlock(p)
            } else if p.type == "terrain" {                       // a terrain: row 7 .x is its block (Terrain.swift gpu)
                out.append(SIMD4(Float(table.fabric.count), 0, 0, 0))
                table.fabric += terrains[p.id]?.gpuBlock ?? TerrainField.flatGPU()
            } else if p.type == "forest" {                        // a forest: row 7 .x is its block (Forest.swift)
                out.append(SIMD4(Float(table.fabric.count), 0, 0, 0))
                let fs = p.forest ?? ForestSpec()
                let ground = parts.first { $0.id == fs.on && $0.type == "terrain" }.flatMap { t in terrains[t.id].map { (part: t, field: $0) } }
                table.fabric += ForestBuilder.gpu(fs, forest: p, ground: ground, waterLevel: waterLevel)
            } else {
                out.append(SIMD4(f(p.mat.metal), f(p.mat.glass), f(p.mat.ior), f(p.mat.glow)))
            }
            pp.rows.append(i)
        }
    }
    if out.isEmpty { out.append(.zero) }   // Metal wants a non-empty buffer
    if table.mats.isEmpty { table.mats = gpuMaterial("#808080", Mat()) }
    if table.layers.isEmpty { table.layers = [.zero, .zero] }
    return pp
}
