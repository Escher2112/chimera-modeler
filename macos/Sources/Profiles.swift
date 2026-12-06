// Chimera Modeler (macOS): profiles, and the two parts made from them (asked for 2026-12-06: "you can design a profile in
// 2D and then rotate it around... can you do extruded? You need an extrude command").
// - extrude: a 2D profile in the part's own x-y plane, pushed out along its z to the part's depth, its edges rounded by
//   the part's Rounding.
// - revolve: a profile in the (radius, height) half-plane, spun round the part's own y axis (a surface of revolution).
// A profile is a closed chain of segments, each straight or a true circular ARC (its "bulge", as in CAD polylines: 0
// straight, 1 a half circle; + bows to the LEFT of the way the chain runs, the opposite of DXF's sign): no facets. The GPU
// measures the exact distance to it (lines and arcs; inside by crossings: Inigo Quilez's sdPolygon, iquilezles.org/
// articles/distfunctions2d, extended with arcs), then extrudes or revolves it: live and editable, nothing baked to a mesh.
// Points are kept in the part's own units, -1...1 (radius 0...1 for a revolve), stretched by the part's size; an arc stays
// a circle when the part is stretched (stretch an arch and its legs grow, its half circle stays a half circle). "Smooth"
// runs a Catmull-Rom curve through the points and lays it down as a chain of arcs (4 a span), after stretching.
import SwiftUI
import simd

struct ProfileSpec: Codable, Equatable {
    var points: [[Double]] = []      // [x, y] or [x, y, bulge of the segment to the next point]
    var smooth = false
    init() {}
    init(_ pts: [[Double]], smooth: Bool = false) { points = pts; self.smooth = smooth }
    enum CodingKeys: String, CodingKey { case points, smooth }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let raw = ((try? c.decodeIfPresent([[Double]].self, forKey: .points)) ?? nil) ?? []
        points = Array(raw.filter { ($0.count == 2 || $0.count == 3) && $0.allSatisfy(\.isFinite) }.map { v -> [Double] in
            let p = [min(max(v[0], -1), 1), min(max(v[1], -1), 1)]
            return v.count == 3 && abs(v[2]) > 1e-4 ? p + [min(max(v[2], -1), 1)] : p
        }.prefix(64))
        smooth = ((try? c.decodeIfPresent(Bool.self, forKey: .smooth)) ?? nil) ?? false
    }
    func bulge(_ k: Int) -> Double { k < points.count && points[k].count == 3 ? points[k][2] : 0 }

    // The chain the GPU measures, in metres (the points stretched by `scale`): (x, y, bulge to the next corner), at most
    // 128 corners. A revolve's points never cross the axis, and an arc that would bow across it is made straight.
    func corners(revolve: Bool, scale sc: SIMD2<Double>) -> [SIMD3<Double>] {
        let p = points.map { SIMD2(revolve ? max($0[0], 0) : $0[0], $0[1]) * sc }
        let n = p.count
        guard n >= 2 else { return [] }
        if !(smooth && n >= 3) {
            return (0..<n).map { k in
                var bl = bulge(k)
                if revolve && bl != 0 {
                    let a = p[k], b = p[(k + 1) % n], e = b - a, L = simd_length(e)
                    if L < 1e-12 || ((a + b) / 2 + SIMD2(-e.y, e.x) / L * (bl * L / 2)).x < -1e-9 { bl = 0 }
                }
                return SIMD3(p[k].x, p[k].y, bl)
            }
        }
        // smooth: Catmull-Rom through the points (a revolve's runs first to last, then straight down the axis), each span
        // laid down as `pieces` arcs, each through its piece's two ends and middle
        func cr(_ i: Int, _ t: Double) -> SIMD2<Double> {
            let p0 = revolve ? p[max(i - 1, 0)] : p[(i + n - 1) % n], p1 = p[i], p2 = p[(i + 1) % n]
            let p3 = revolve ? p[min(i + 2, n - 1)] : p[(i + 2) % n]
            let t2 = t * t, t3 = t2 * t
            let q = 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
            return revolve ? SIMD2(max(q.x, 0), q.y) : q
        }
        let spans = revolve ? n - 1 : n, pieces = max(1, min(4, 127 / spans))
        var out: [SIMD3<Double>] = []
        for i in 0..<spans {
            for k in 0..<pieces {
                let t0 = Double(k) / Double(pieces), t1 = Double(k + 1) / Double(pieces)
                let a = cr(i, t0), m = cr(i, (t0 + t1) / 2), b = cr(i, t1)
                out.append(SIMD3(a.x, a.y, bulgeThrough(a, m, b)))
            }
        }
        if revolve { out.append(SIMD3(p[n - 1].x, p[n - 1].y, 0)) }
        return out
    }
    // the chain as a dense line (each arc in short steps), in metres: for drawing it in the editor and the wireframe
    func outline(revolve: Bool, scale: SIMD2<Double>, arcSteps: Int = 10) -> [SIMD2<Double>] {
        let c = corners(revolve: revolve, scale: scale)
        var out: [SIMD2<Double>] = []
        for k in c.indices {
            let a = SIMD2(c[k].x, c[k].y), b = SIMD2(c[(k + 1) % c.count].x, c[(k + 1) % c.count].y)
            out.append(a)
            if abs(c[k].z) > 1e-4 { for s in 1..<arcSteps { out.append(arcPoint(a, b, c[k].z, Double(s) / Double(arcSteps))) } }
        }
        return out
    }
}

// The bulge of the arc from a through m to b: cot of half the angle at m (0 when the three are in line, 1 for a half
// circle), + when the arc bows to the left of a -> b. At most a half circle.
func bulgeThrough(_ a: SIMD2<Double>, _ m: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
    let u = a - m, v = b - m
    let cr = u.x * v.y - u.y * v.x, lu = simd_length(u), lv = simd_length(v)
    guard abs(cr) > 1e-12 * max(lu * lv, 1e-12) else { return 0 }
    let side = ((b - a).x * (m - a).y - (b - a).y * (m - a).x) > 0 ? 1.0 : -1.0
    let bl = (lu * lv + simd_dot(u, v)) / abs(cr)
    return bl < 1e-5 ? 0 : side * min(bl, 1)
}
// a point a fraction t of the way along the arc a -> b of bulge `bl` (its sweep is 4 atan(bulge); bowing left of a -> b
// means turning clockwise)
func arcPoint(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ bl: Double, _ t: Double) -> SIMD2<Double> {
    let e = b - a, L = simd_length(e)
    guard abs(bl) > 1e-4, L > 1e-12 else { return a + e * t }
    let n = SIMD2(-e.y, e.x) / L, s = bl * L / 2, R = (L * L / 4 + s * s) / (2 * abs(s))
    let c = (a + b) / 2 + n * s - n * (s > 0 ? 1 : -1) * R
    let ang = atan2(a.y - c.y, a.x - c.x) - 4 * atan(bl) * t
    return c + R * SIMD2(cos(ang), sin(ang))
}
// the bulge that bows the arc a -> b out to the point p's height off the chord (snaps straight near the line)
func bulgeToward(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ p: SIMD2<Double>) -> Double {
    let e = b - a, L = simd_length(e)
    guard L > 1e-9 else { return 0 }
    let n = SIMD2(-e.y, e.x) / L, h = simd_dot(p - (a + b) / 2, n)
    let bl = 2 * h / L
    return abs(bl) < 0.03 ? 0 : (min(max(bl, -1), 1) * 1000).rounded() / 1000
}

// starting shapes (all in -1...1; arcs where a shape is round)
let extrudePresets: [(String, ProfileSpec)] = [
    ("Square", ProfileSpec([[-1, -1], [1, -1], [1, 1], [-1, 1]])),
    ("Arch", ProfileSpec([[-1, -1], [-0.6, -1], [-0.6, 0, 1], [0.6, 0], [0.6, -1], [1, -1], [1, 0, -1], [-1, 0]])),
    ("Disk", ProfileSpec([[-1, 0, -1], [1, 0, -1]])),
    ("Rounded square", ProfileSpec([[-0.7, -1], [0.7, -1, -0.41421], [1, -0.7], [1, 0.7, -0.41421], [0.7, 1], [-0.7, 1, -0.41421], [-1, 0.7], [-1, -0.7, -0.41421]])),
    ("Star", ProfileSpec((0..<10).map { k -> [Double] in let a = Double.pi / 2 + Double(k) * .pi / 5, r = k % 2 == 0 ? 1.0 : 0.42; return [r * cos(a), r * sin(a)] })),
    ("L", ProfileSpec([[-1, -1], [1, -1], [1, -0.4], [-0.4, -0.4], [-0.4, 1], [-1, 1]])),
    ("Blob", ProfileSpec([[-0.8, -0.7], [0.3, -0.9], [0.95, -0.2], [0.6, 0.7], [-0.2, 0.95], [-0.9, 0.3]], smooth: true)),
]
let revolvePresets: [(String, ProfileSpec)] = [
    ("Vase", ProfileSpec([[0, -1], [0.55, -1], [0.62, -0.92], [0.45, -0.82], [0.62, -0.55], [0.95, -0.1], [0.9, 0.35], [0.5, 0.7], [0.4, 0.88], [0.55, 1], [0, 1]], smooth: true)),
    ("Bowl", ProfileSpec([[0, -1], [0.45, -1], [0.5, -0.88], [0.8, -0.5], [1, 0.2], [1, 1], [0.9, 1], [0.88, 0.3], [0.7, -0.38], [0.4, -0.72], [0, -0.75]], smooth: true)),
    ("Ball", ProfileSpec([[0, -1, -1], [0, 1]])),
    ("Bead", ProfileSpec([[0, -1], [0.6, -0.8], [1, 0], [0.6, 0.8], [0, 1]], smooth: true)),
    ("Column base", ProfileSpec([[0, -1], [1, -1], [1, -0.6], [0.8, -0.55, -0.4], [0.8, -0.2], [0.7, -0.1], [0.7, 0.2, -0.4], [0.6, 0.3], [0.6, 1], [0, 1]])),
    ("Cylinder", ProfileSpec([[0, -1], [1, -1], [1, 1], [0, 1]])),
]
// How an extrude runs along the part's own z, and how far a revolve turns (Fusion's extent types): one side (0 ... d1),
// symmetric (d1 in all, half each way), two sides (-d2 ... d1); taper in degrees (+ narrows as it goes out from the
// sketch); a revolve's angle in degrees (360 = all the way round).
struct ExtrudeSpec: Codable, Equatable {
    var mode = "symmetric"
    var d1 = 0.2
    var d2 = 0.1
    var taper = 0.0
    var angle = 360.0
    init() {}
    enum CodingKeys: String, CodingKey { case mode, d1, d2, taper, angle }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func n(_ k: CodingKeys, _ def: Double, _ lo: Double, _ hi: Double) -> Double { min(max(((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil) ?? def, lo), hi) }
        mode = ((try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil).flatMap { ["one", "symmetric", "two"].contains($0) ? $0 : nil } ?? "symmetric"
        d1 = n(.d1, 0.2, -1e5, 1e5); d2 = n(.d2, 0.1, -1e5, 1e5); taper = n(.taper, 0, -60, 60); angle = n(.angle, 360, 1, 360)
        if mode != "two" { d1 = max(d1, 1e-5) }
    }
    // the z range it fills
    var range: (Double, Double) {
        // two sides: from -d2 to d1 (either may be negative: both ends on one side of the sketch, as Fusion allows)
        switch mode { case "one": return (0, d1); case "two": return (min(-d2, d1), max(max(-d2, d1), min(-d2, d1) + 1e-5)); default: return (-d1 / 2, d1 / 2) }
    }
}
// The GPU block for an extrude or revolve part: [0] (segments, z centre, z half-length, tan of the taper), [1] (revolve
// angle, radians), then two rows a segment: (a.x, a.y, b.x, b.y), (bulge, 0, 0, 0), in metres in the part's own plane.
// From its sketch when it has one (metres as drawn), else from its profile (stretched by its size).
func profileSegments(_ p: Part) -> [(SIMD2<Double>, SIMD2<Double>, Double)] {
    if let sk = p.sketch { return sk.segments }
    let c = (p.profile ?? ProfileSpec(extrudePresets[0].1.points)).corners(revolve: p.type == "revolve", scale: SIMD2(p.size[0], p.size[1]))
    return c.indices.map { k in (SIMD2(c[k].x, c[k].y), SIMD2(c[(k + 1) % c.count].x, c[(k + 1) % c.count].y), c[k].z) }
}
func profileBlock(_ p: Part) -> [SIMD4<Float>] {
    func rows(_ ss: [(SIMD2<Double>, SIMD2<Double>, Double)]) -> [SIMD4<Float>] {
        ss.flatMap { [SIMD4(Float($0.0.x), Float($0.0.y), Float($0.1.x), Float($0.1.y)), SIMD4(Float($0.2), 0, 0, 0)] }
    }
    if p.type == "sweep" {
        // [0] (profile segments), [1] (2 pi, mode 1, path segments, 0); the profile's, then the path's (bulge, open start, open end)
        let prof = Array((p.sketch?.segments ?? defaultSweepProfile.segments).prefix(1024))
        let path = Array((p.sketch2?.pathSegments ?? defaultSweepPath.pathSegments).prefix(1024))
        var out: [SIMD4<Float>] = [SIMD4(Float(prof.count), 0, 0, 0), SIMD4(Float(2 * Double.pi), 1, Float(path.count), 0)]
        out += rows(prof)
        for s in path { out.append(SIMD4(Float(s.0.x), Float(s.0.y), Float(s.1.x), Float(s.1.y))); out.append(SIMD4(Float(s.2), s.3 ? 1 : 0, s.4 ? 1 : 0, 0)) }
        return out
    }
    if p.type == "loft" {
        // [0] (bottom's segments, z centre, z half, the step factor), [1] (2 pi, mode 2, top's segments, 0); bottom's, top's
        let a = Array((p.sketch?.segments ?? defaultLoftBottom.segments).prefix(1024)), b = Array((p.sketch2?.segments ?? defaultLoftTop.segments).prefix(1024))
        let (z0, z1) = (p.extrude ?? ExtrudeSpec()).range
        // the blend leans by at most (how far the two outlines differ) over the height: steps shrink by that slope
        func reach(_ ss: [(SIMD2<Double>, SIMD2<Double>, Double)]) -> Double { ss.flatMap { s in (0...8).map { simd_length(arcPoint(s.0, s.1, s.2, Double($0) / 8)) } }.max() ?? 0 }
        let lean = max(reach(a), reach(b)) / max(z1 - z0, 1e-6)
        var out: [SIMD4<Float>] = [SIMD4(Float(a.count), Float((z0 + z1) / 2), Float((z1 - z0) / 2), Float(1 / (1 + lean * lean).squareRoot())), SIMD4(Float(2 * Double.pi), 2, Float(b.count), 0)]
        out += rows(a) + rows(b)
        return out
    }
    let segs = Array(profileSegments(p).prefix(2048))
    let (z0, z1) = p.extrude.map { $0.range } ?? (-p.size[2], p.size[2])
    let taper = p.type == "extrude" ? tan((p.extrude?.taper ?? 0) * .pi / 180) : 0
    let ang = p.type == "revolve" ? (p.extrude?.angle ?? 360) * .pi / 180 : 2 * .pi
    var out: [SIMD4<Float>] = [SIMD4(Float(segs.count), Float((z0 + z1) / 2), Float((z1 - z0) / 2), Float(taper)), SIMD4(Float(ang), 0, 0, 0)]
    for s in segs { out.append(SIMD4(Float(s.0.x), Float(s.0.y), Float(s.1.x), Float(s.1.y))); out.append(SIMD4(Float(s.2), 0, 0, 0)) }
    return out
}
// how far the profile reaches from the part's centre in its own plane (arcs can bow past their ends)
func profileReach(_ p: Part) -> Double {
    var r = 0.0
    for s in profileSegments(p) { for k in 0...8 { r = max(r, simd_length(arcPoint(s.0, s.1, s.2, Double(k) / 8))) } }
    return (r > 0 ? r : (p.size[0] * p.size[0] + p.size[1] * p.size[1]).squareRoot()) * 1.01
}
extension Part {
    // a sketched part's size follows its sketch (half extents, from the sketch's origin) and its extent (z)
    mutating func fitToSketch() {
        if type == "sweep" {
            // the path's reach in the plane, widened by the profile's across (u), its height (v) from the profile
            let prof = sketch ?? defaultSweepProfile, path = sketch2 ?? defaultSweepPath
            var m = SIMD2<Double>(0, 0), pu = 0.0, pv = 0.0
            for s in path.pathSegments { for k in 0...8 { m = simd_max(m, simd_abs(arcPoint(s.0, s.1, s.2, Double(k) / 8))) } }
            for s in prof.segments { for k in 0...8 { let q = arcPoint(s.0, s.1, s.2, Double(k) / 8); pu = max(pu, abs(q.x)); pv = max(pv, abs(q.y)) } }
            size = [r4(max(m.x + pu, 1e-4)), r4(max(m.y + pu, 1e-4)), r4(max(pv, 1e-4))]
            return
        }
        if type == "loft" {
            var m = SIMD2<Double>(0, 0)
            for sk in [sketch ?? defaultLoftBottom, sketch2 ?? defaultLoftTop] { let (r, _) = sk.reach; m = simd_max(m, r) }
            let (z0, z1) = (extrude ?? ExtrudeSpec()).range
            size = [r4(max(m.x, 1e-4)), r4(max(m.y, 1e-4)), r4(max(abs(z0), abs(z1), 1e-4))]
            return
        }
        guard let sk = sketch else { return }
        let (m, _) = sk.reach
        size[0] = r4(max(m.x, 1e-4)); size[1] = r4(max(m.y, 1e-4))
        if type == "extrude" { let (z0, z1) = (extrude ?? ExtrudeSpec()).range; size[2] = r4(max(abs(z0), abs(z1), 1e-4)) }
        else { size[2] = size[0] }
    }
}

// ------------------------------------------------------------ the profile editor (in the inspector)
// The profile drawn at the part's true proportions on a grid: drag a point to move it; drag the small diamond on a
// segment to bend it into an arc (back onto the line to straighten it); double-click near a segment to put a point there;
// option-click a point to take it away (at least 2 stay). A revolve's left edge is its axis.
struct ProfileEditor: View {
    @ObservedObject var state: AppState
    let id: String
    @State private var dragging: Int? = nil
    private var part: Part? { state.doc.parts.first { $0.id == id } }
    private var spec: ProfileSpec { part?.profile ?? ProfileSpec() }
    private var revolve: Bool { part?.type == "revolve" }
    private var size: SIMD2<Double> { let s = part?.size ?? [1, 1, 1]; return SIMD2(max(s[0], 1e-3), max(s[1], 1e-3)) }
    private func edit(_ f: (inout ProfileSpec) -> Void) {
        guard let i = state.doc.parts.firstIndex(where: { $0.id == id }) else { return }
        var s = state.doc.parts[i].profile ?? ProfileSpec()
        f(&s)
        state.doc.parts[i].profile = s
        state.touch()
    }
    // the drawing area: the part's profile box (metres) fitted into the view at one scale, y up
    private struct Frame { var origin: CGPoint; var k: Double; var lo: SIMD2<Double>; var ext: SIMD2<Double> }
    private func frame(_ sz: CGSize) -> Frame {
        let lo = SIMD2(revolve ? 0 : -size.x, -size.y), ext = SIMD2(revolve ? size.x : 2 * size.x, 2 * size.y)
        let w = Double(sz.width) - 24, h = Double(sz.height) - 24
        let k = min(w / ext.x, h / ext.y)
        return Frame(origin: CGPoint(x: 12 + (w - ext.x * k) / 2, y: 12 + (h - ext.y * k) / 2), k: k, lo: lo, ext: ext)
    }
    private func toView(_ m: SIMD2<Double>, _ f: Frame) -> CGPoint {
        CGPoint(x: f.origin.x + (m.x - f.lo.x) * f.k, y: f.origin.y + (f.ext.y - (m.y - f.lo.y)) * f.k)
    }
    private func toMetres(_ v: CGPoint, _ f: Frame) -> SIMD2<Double> {
        SIMD2(f.lo.x + (Double(v.x) - f.origin.x) / f.k, f.lo.y + f.ext.y - (Double(v.y) - f.origin.y) / f.k)
    }
    private func toUnits(_ m: SIMD2<Double>) -> [Double] {
        let x = min(max(m.x / size.x, revolve ? 0 : -1), 1), y = min(max(m.y / size.y, -1), 1)
        return [(x * 1000).rounded() / 1000, (y * 1000).rounded() / 1000]
    }
    private func metres(_ k: Int) -> SIMD2<Double> { let p = spec.points[k]; return SIMD2(p[0], p[1]) * size }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Menu("Shape") {
                    ForEach(revolve ? revolvePresets : extrudePresets, id: \.0) { pr in Button(pr.0) { edit { $0 = pr.1 }; state.commit() } }
                }.frame(width: 110)
                Toggle("Smooth", isOn: Binding(get: { spec.smooth }, set: { v in edit { $0.smooth = v }; state.commit() }))
                    .help("a smooth curve through the points (laid down as arcs) instead of the segments as drawn")
                Spacer()
                Text("\(spec.points.count) points").font(.caption).foregroundStyle(.secondary)
            }
            GeometryReader { geo in
                let f = frame(geo.size)
                ZStack {
                    Canvas { ctx, _ in
                        // the grid: every tenth of the part's size, the centre lines stronger; a revolve's axis
                        for k in 0...(revolve ? 10 : 20) {
                            let x = (revolve ? 0 : -size.x) + size.x * Double(k) / 10
                            var gp = Path(); gp.move(to: toView(SIMD2(x, -size.y), f)); gp.addLine(to: toView(SIMD2(x, size.y), f))
                            ctx.stroke(gp, with: .color(.secondary.opacity(abs(x) < 1e-9 ? 0.45 : 0.13)), lineWidth: 1)
                        }
                        for k in 0...20 {
                            let y = -size.y + size.y * Double(k) / 10
                            var gp = Path(); gp.move(to: toView(SIMD2(revolve ? 0 : -size.x, y), f)); gp.addLine(to: toView(SIMD2(size.x, y), f))
                            ctx.stroke(gp, with: .color(.secondary.opacity(abs(y) < 1e-9 ? 0.45 : 0.13)), lineWidth: 1)
                        }
                        if revolve {
                            var ax = Path(); ax.move(to: toView(SIMD2(0, -size.y * 1.05), f)); ax.addLine(to: toView(SIMD2(0, size.y * 1.05), f))
                            ctx.stroke(ax, with: .color(.orange.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        }
                        let o = spec.outline(revolve: revolve, scale: size, arcSteps: 40)
                        if o.count >= 2 {
                            var path = Path()
                            path.move(to: toView(o[0], f))
                            for q in o.dropFirst() { path.addLine(to: toView(q, f)) }
                            path.closeSubpath()
                            ctx.fill(path, with: .color(.accentColor.opacity(0.22)), style: FillStyle(eoFill: true))
                            ctx.stroke(path, with: .color(.accentColor), lineWidth: 1.6)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { loc in                   // a new point on the nearest segment
                        let pts = spec.points
                        guard pts.count >= 2, pts.count < 64 else { return }
                        let q = toMetres(loc, f)
                        var best = 0, bestD = Double.infinity
                        for k in pts.indices {
                            let a = metres(k), b = metres((k + 1) % pts.count)
                            let mid = spec.smooth ? (a + b) / 2 : arcPoint(a, b, spec.bulge(k), 0.5)
                            let d = min(simd_length(q - mid), simd_length(q - (a + b) / 2))
                            if d < bestD { bestD = d; best = k }
                        }
                        let b0 = spec.bulge(best), half = abs(b0) > 1e-4 ? tan(atan(b0) / 2) : 0
                        edit {
                            var np = toUnits(q)
                            if abs(half) > 1e-4 { $0.points[best] = Array($0.points[best].prefix(2)) + [half]; np.append(half) }
                            $0.points.insert(np, at: best + 1)
                        }
                        state.commit()
                    }
                    // the bend handles: a diamond at the middle of each segment (not while smooth)
                    if !spec.smooth && spec.points.count >= 2 {
                        ForEach(0..<spec.points.count, id: \.self) { k in
                            let n = spec.points.count, a = metres(k), b = metres((k + 1) % n)
                            if simd_length(b - a) > 1e-6 {
                                Rectangle().fill(abs(spec.bulge(k)) > 1e-4 ? Color.orange : Color.secondary.opacity(0.7))
                                    .frame(width: 7, height: 7).rotationEffect(.degrees(45))
                                    .position(toView(arcPoint(a, b, spec.bulge(k), 0.5), f))
                                    .gesture(DragGesture(minimumDistance: 0)
                                        .onChanged { g in
                                            let bl = bulgeToward(a, b, toMetres(g.location, f))
                                            edit { if k < $0.points.count { $0.points[k] = Array($0.points[k].prefix(2)) + (bl == 0 ? [] : [bl]) } }
                                            state.interacting = true
                                        }
                                        .onEnded { _ in state.interacting = false; state.commit() })
                                    .help("drag to bend this segment into an arc; back onto the line to straighten it")
                            }
                        }
                    }
                    ForEach(Array(spec.points.enumerated()), id: \.offset) { k, pt in
                        Circle().fill(dragging == k ? Color.orange : Color.white).overlay(Circle().stroke(Color.accentColor, lineWidth: 1.5))
                            .frame(width: 11, height: 11)
                            .position(toView(SIMD2(pt[0], pt[1]) * size, f))
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { g in
                                    dragging = k
                                    let q = toUnits(toMetres(g.location, f))
                                    edit { if k < $0.points.count { $0.points[k] = q + ($0.points[k].count == 3 ? [$0.points[k][2]] : []) } }
                                    state.interacting = true
                                }
                                .onEnded { _ in
                                    dragging = nil; state.interacting = false
                                    if NSEvent.modifierFlags.contains(.option), spec.points.count > 2 { edit { if k < $0.points.count { $0.points.remove(at: k) } } }
                                    state.commit()
                                })
                    }
                }
            }
            .frame(height: 240)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.06)))
            Text(revolve ? "Left edge = the axis it spins round. Drag points; drag a diamond to bend a segment into an arc; double-click to add a point; option-click to remove."
                         : "Pushed out along the part's depth. Drag points; drag a diamond to bend a segment into an arc; double-click to add a point; option-click to remove.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// starting shapes for sweeps and lofts: a 20 mm pipe along a bent path; a 100 mm square rising into a 60 mm circle
let defaultSweepProfile: Sketch = { var s = Sketch(); s.addCircle(centre: s.addPoint(0, 0), r: 0.01); return s }()
let defaultSweepPath: Sketch = {
    var s = Sketch()
    let a = s.addPoint(0, 0), b = s.addPoint(0.15, 0), c = s.addPoint(0.15, 0.12)
    s.addLine(a, b); s.addLine(b, c)
    _ = s.fillet(at: b, radius: 0.04)
    return s
}()
let defaultLoftBottom: Sketch = { var s = Sketch(); _ = s.addRectangle(SIMD2(-0.05, -0.05), SIMD2(0.05, 0.05)); return s }()
let defaultLoftTop: Sketch = { var s = Sketch(); s.addCircle(centre: s.addPoint(0, 0), r: 0.03); return s }()
