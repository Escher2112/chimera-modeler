// Chimera Modeler (macOS): the sketcher's model and solver (asked for 2026-12-06: "a sketcher view and you draw it in 2D
// and then you pop over to 3D and you can extrude it... a full 2D editing kit... surface of rotation or extrude... that
// also works for architectural designs... where you have a 2D drawing, you extrude it into 3D"; level: Full Sketcher).
//
// A sketch is what NX, CATIA, Fusion and Onshape call one: POINTS, CURVES between them (lines, arcs, circles, splines;
// any of them can be construction geometry, drawn but not part of the shape) and CONSTRAINTS (geometric: coincident,
// horizontal, vertical, parallel, perpendicular, tangent, equal, midpoint, symmetric, concentric, collinear, point on
// curve; and DIMENSIONS that drive it: distance, length, horizontal / vertical distance, radius, diameter, angle). The
// names follow Fusion 360's (its Gallery data imports straight in). Units: metres and radians inside; the sketch shows
// its own units (mm, cm, m, in, ft).
// The SOLVER (SketchSystem) is Levenberg-Marquardt on the constraints' residuals over every free coordinate and radius:
// damped Newton steps that move the sketch as little as they must, so an under-constrained sketch stays where it is and
// a dragged point pulls only what it has to. Degrees of freedom are counted from the residuals' Jacobian (its rank), and
// a point is shown fully defined when its own x and y lie in the constraints' span.
// The SHAPE for the GPU is every closed curve's segments (lines, and arcs as bulges, Profiles.swift), filled even-odd: a
// loop inside a loop is a hole (a wall with its doors and windows, a plate with its bolt holes); open strokes are left
// out (pruned back to the closed loops).
import Foundation
import simd

struct SKPoint: Codable, Equatable { var id: String; var x: Double; var y: Double; var fixed = false }
struct SKCurve: Codable, Equatable {
    var id: String
    var kind: String               // line | arc | circle | spline
    var p: [String]                // line [start, end] · arc [centre, start, end], counter-clockwise · circle [centre] · spline: its fit points
    var r = 0.0                    // a circle's radius
    var construction = false
}
struct SKConstraint: Codable, Equatable {
    var id: String
    var kind: String               // see SketchSystem.residuals
    var refs: [String]             // point and curve ids
    var value = 0.0                // a dimension (metres, radians); tangent: 0 outside, 1 inside
    var label: [Double] = [0, 0]   // a dimension's label, moved from where it sits by default (metres)
}
struct Sketch: Codable, Equatable {
    var points: [SKPoint] = []
    var curves: [SKCurve] = []
    var constraints: [SKConstraint] = []
    var units = "mm"
    var underlay: String? = nil    // an image file to trace over (shown under the sketch)
    var underlayFrame: [Double] = [-1, -1, 2, 2]   // its left, bottom, width, height (metres)
    var underlayOpacity = 0.5
    init() {}
    enum CodingKeys: String, CodingKey { case points, curves, constraints, units, underlay, underlayFrame, underlayOpacity }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        points = ((try? c.decodeIfPresent([SKPoint].self, forKey: .points)) ?? nil) ?? []
        points = points.filter { $0.x.isFinite && $0.y.isFinite }
        curves = ((try? c.decodeIfPresent([SKCurve].self, forKey: .curves)) ?? nil) ?? []
        constraints = ((try? c.decodeIfPresent([SKConstraint].self, forKey: .constraints)) ?? nil) ?? []
        units = ((try? c.decodeIfPresent(String.self, forKey: .units)) ?? nil).flatMap { sketchUnits[$0] == nil ? nil : $0 } ?? "mm"
        underlay = (try? c.decodeIfPresent(String.self, forKey: .underlay)) ?? nil
        underlayFrame = ((try? c.decodeIfPresent([Double].self, forKey: .underlayFrame)) ?? nil).flatMap { $0.count == 4 ? $0 : nil } ?? [-1, -1, 2, 2]
        underlayOpacity = ((try? c.decodeIfPresent(Double.self, forKey: .underlayOpacity)) ?? nil) ?? 0.5
        // nothing may point at what isn't there
        let ids = Set(points.map(\.id))
        curves = curves.filter { cv in !cv.p.isEmpty && cv.p.allSatisfy { ids.contains($0) } && (cv.kind != "line" || cv.p.count == 2) && (cv.kind != "arc" || cv.p.count == 3) }
        let all = ids.union(curves.map(\.id))
        constraints = constraints.filter { k in !k.refs.isEmpty && k.refs.allSatisfy { all.contains($0) } && k.value.isFinite }
    }
    func point(_ id: String) -> SKPoint? { points.first { $0.id == id } }
    func curve(_ id: String) -> SKCurve? { curves.first { $0.id == id } }
    mutating func newID(_ prefix: String) -> String {
        var n = points.count + curves.count + constraints.count + 1
        let used = Set(points.map(\.id) + curves.map(\.id) + constraints.map(\.id))
        while used.contains("\(prefix)\(n)") { n += 1 }
        return "\(prefix)\(n)"
    }
    // ---------------------------------------------------------------- building
    @discardableResult mutating func addPoint(_ x: Double, _ y: Double, fixed: Bool = false) -> String {
        let id = newID("p"); points.append(SKPoint(id: id, x: x, y: y, fixed: fixed)); return id
    }
    @discardableResult mutating func addLine(_ a: String, _ b: String, construction: Bool = false) -> String {
        let id = newID("l"); curves.append(SKCurve(id: id, kind: "line", p: [a, b], construction: construction)); return id
    }
    // an arc from start to end, counter-clockwise, round the centre (the end is put on the circle the start sets)
    @discardableResult mutating func addArc(centre c: String, start s: String, end e: String, construction: Bool = false) -> String {
        let id = newID("a"); curves.append(SKCurve(id: id, kind: "arc", p: [c, s, e], construction: construction)); return id
    }
    @discardableResult mutating func addCircle(centre c: String, r: Double, construction: Bool = false) -> String {
        let id = newID("c"); curves.append(SKCurve(id: id, kind: "circle", p: [c], r: r, construction: construction)); return id
    }
    @discardableResult mutating func addSpline(_ pts: [String], construction: Bool = false) -> String {
        let id = newID("s"); curves.append(SKCurve(id: id, kind: "spline", p: pts, construction: construction)); return id
    }
    @discardableResult mutating func constrain(_ kind: String, _ refs: [String], value: Double = 0) -> String {
        let id = newID("k"); constraints.append(SKConstraint(id: id, kind: kind, refs: refs, value: value)); return id
    }
    // remove these curves, points and constraints; a curve loses its life with any of its points, a constraint with
    // anything it names, and a curve's points go with it unless something else still uses them
    mutating func remove(_ ids: Set<String>) {
        let freed = Set(curves.filter { ids.contains($0.id) }.flatMap(\.p))
        curves.removeAll { ids.contains($0.id) || $0.p.contains { ids.contains($0) } }
        let used = Set(curves.flatMap(\.p))
        points.removeAll { ids.contains($0.id) || (freed.contains($0.id) && !used.contains($0.id)) }
        let all = Set(points.map(\.id) + curves.map(\.id))
        constraints.removeAll { ids.contains($0.id) || !$0.refs.allSatisfy { all.contains($0) } }
    }
    // ---------------------------------------------------------------- reading
    func P(_ id: String) -> SIMD2<Double> { let p = point(id)!; return SIMD2(p.x, p.y) }
    func radius(_ c: SKCurve) -> Double { c.kind == "circle" ? c.r : simd_length(P(c.p[1]) - P(c.p[0])) }
    var extent: Double {
        var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
        for p in points { lo = simd_min(lo, SIMD2(p.x, p.y)); hi = simd_max(hi, SIMD2(p.x, p.y)) }
        for c in curves where c.kind == "circle" { let o = P(c.p[0]); lo = simd_min(lo, o - c.r); hi = simd_max(hi, o + c.r) }
        return points.isEmpty ? 1 : max(simd_length(hi - lo), 1e-3)
    }
}
let sketchUnits: [String: (Double, String)] = ["mm": (0.001, "mm"), "cm": (0.01, "cm"), "m": (1, "m"), "in": (0.0254, "in"), "ft": (0.3048, "ft")]
func formatLength(_ v: Double, _ units: String) -> String {
    let (k, name) = sketchUnits[units] ?? (0.001, "mm")
    let x = v / k
    if units == "ft" {                                    // feet and inches, as an architect writes them
        let ft = (abs(x)).rounded(.down), inch = (abs(x) - ft) * 12
        return String(format: "%@%.0f' %.2f\"", x < 0 ? "-" : "", ft, inch)
    }
    // as written on a drawing: no trailing zeros (120 mm, 12.5 mm, 0.375 in)
    var t = String(format: "%.3f", x)
    while t.contains(".") && (t.hasSuffix("0") || t.hasSuffix(".")) { t.removeLast() }
    return t + " " + name
}
// what someone typed as a length, in the sketch's units unless they wrote their own (12 in, 3.5 cm, 4' 6", 0.3 m)
func parseLength(_ s: String, _ units: String) -> Double? {
    let t = s.trimmingCharacters(in: .whitespaces).lowercased()
    if let r = t.range(of: #"^(-?[0-9.]+)\s*'\s*(?:([0-9.]+)\s*(?:"|in)?)?$"#, options: .regularExpression), r.lowerBound == t.startIndex {
        let parts = t.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "in", with: "").split(separator: "'")
        let ft = Double(parts.first?.trimmingCharacters(in: .whitespaces) ?? "") ?? 0
        let inch = parts.count > 1 ? Double(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0 : 0
        return (ft * 12 + inch) * 0.0254
    }
    for (u, (k, _)) in sketchUnits.sorted(by: { $0.key.count > $1.key.count }) where t.hasSuffix(u) {
        if let v = Double(t.dropLast(u.count).trimmingCharacters(in: .whitespaces)) { return v * k }
    }
    if t.hasSuffix("\"") , let v = Double(t.dropLast()) { return v * 0.0254 }
    if let v = Double(t) { return v * (sketchUnits[units]?.0 ?? 0.001) }
    return nil
}

// ------------------------------------------------------------------------------------------------ the solver
struct SolveReport: Equatable {
    var converged = true
    var residual = 0.0           // the largest constraint error left (metres-like)
    var dof = 0                  // degrees of freedom left
    var defined: Set<String> = []        // points whose place is fully decided
    var failing: Set<String> = []        // constraints that couldn't be met
}

final class SketchSystem {
    var s: Sketch
    private var pIndex: [String: Int] = [:]          // point -> its x's index in x (y next); fixed points have none
    private var rIndex: [String: Int] = [:]          // circle -> its radius's index
    private(set) var x: [Double] = []
    let scale: Double
    private var fixedAt: [String: SIMD2<Double>] = [:]
    private var curveAt: [String: SKCurve] = [:]
    init(_ sketch: Sketch) {
        s = sketch
        scale = sketch.extent
        for p in s.points where p.fixed { fixedAt[p.id] = SIMD2(p.x, p.y) }
        for c in s.curves { curveAt[c.id] = c }
        for p in s.points where !p.fixed { pIndex[p.id] = x.count; x += [p.x, p.y] }
        for c in s.curves where c.kind == "circle" { rIndex[c.id] = x.count; x.append(c.r) }
    }
    private func P(_ id: String, _ v: [Double]) -> SIMD2<Double> {
        if let i = pIndex[id] { return SIMD2(v[i], v[i + 1]) }
        return fixedAt[id] ?? .zero
    }
    private func R(_ c: SKCurve, _ v: [Double]) -> Double {
        if c.kind == "circle" { return rIndex[c.id].map { v[$0] } ?? c.r }
        return simd_length(P(c.p[1], v) - P(c.p[0], v))
    }
    private func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }
    private func centre(_ c: SKCurve, _ v: [Double]) -> SIMD2<Double> { P(c.p[0], v) }
    private func dir(_ c: SKCurve, _ v: [Double]) -> SIMD2<Double> { P(c.p[1], v) - P(c.p[0], v) }
    // Every residual: what must come out zero, with the constraint it belongs to ("" = the curves' own: an arc's two
    // radii). Angles are measured as sines and cosines times the sketch's size, so every residual is a length.
    func residuals(_ v: [Double], drag: (String, SIMD2<Double>)? = nil) -> [(String, Double)] {
        var out: [(String, Double)] = []
        let S = scale
        for c in s.curves where c.kind == "arc" { out.append(("", simd_length(P(c.p[1], v) - P(c.p[0], v)) - simd_length(P(c.p[2], v) - P(c.p[0], v)))) }
        for k in s.constraints {
            let ids = k.refs
            func cv(_ i: Int) -> SKCurve? { i < ids.count ? curveAt[ids[i]] : nil }
            func isPt(_ i: Int) -> Bool { i < ids.count && (pIndex[ids[i]] != nil || fixedAt[ids[i]] != nil) }
            switch k.kind {
            case "coincident":
                if isPt(0) && isPt(1) { let d = P(ids[0], v) - P(ids[1], v); out += [(k.id, d.x), (k.id, d.y)] }
                else if isPt(0), let c = cv(1) { out.append((k.id, onCurve(P(ids[0], v), c, v))) }
            case "pointOnCurve":
                if isPt(0), let c = cv(1) { out.append((k.id, onCurve(P(ids[0], v), c, v))) }
            case "horizontal":
                if let c = cv(0), c.kind == "line" { out.append((k.id, P(c.p[0], v).y - P(c.p[1], v).y)) }
                else if isPt(0) && isPt(1) { out.append((k.id, P(ids[0], v).y - P(ids[1], v).y)) }
            case "vertical":
                if let c = cv(0), c.kind == "line" { out.append((k.id, P(c.p[0], v).x - P(c.p[1], v).x)) }
                else if isPt(0) && isPt(1) { out.append((k.id, P(ids[0], v).x - P(ids[1], v).x)) }
            case "parallel", "perpendicular":
                if let a = cv(0), let b = cv(1) {
                    let d1 = dir(a, v), d2 = dir(b, v), n = max(simd_length(d1) * simd_length(d2), 1e-18)
                    out.append((k.id, S * (k.kind == "parallel" ? cross(d1, d2) : simd_dot(d1, d2)) / n))
                }
            case "collinear":
                if let a = cv(0), let b = cv(1) {
                    out.append((k.id, onCurve(P(b.p[0], v), a, v))); out.append((k.id, onCurve(P(b.p[1], v), a, v)))
                }
            case "tangent":
                if let a = cv(0), let b = cv(1) {
                    // Touching at a shared end (fillets, slots, tangent arcs): the radius to that end square to the line,
                    // or both centres in line with it. Written this way because "the distance from the centre to the line
                    // equals the radius" meets the line at a double root: the end could slide along the line unseen, and
                    // the freedom count would wrongly call it free.
                    func arcEnds(_ c: SKCurve) -> [String] { c.kind == "arc" ? [c.p[1], c.p[2]] : [] }
                    let ln = a.kind == "line" ? a : (b.kind == "line" ? b : nil), rd = a.kind == "line" ? b : a
                    if let ln, rd.kind != "line", let t = ln.p.first(where: { arcEnds(rd).contains($0) }) {
                        let r = P(t, v) - centre(rd, v), d = dir(ln, v)
                        out.append((k.id, S * simd_dot(r, d) / max(simd_length(r) * simd_length(d), 1e-18)))
                        break
                    }
                    if a.kind != "line" && b.kind != "line", let t = arcEnds(a).first(where: { arcEnds(b).contains($0) }) {
                        let r1 = P(t, v) - centre(a, v), r2 = P(t, v) - centre(b, v)
                        out.append((k.id, S * cross(r1, r2) / max(simd_length(r1) * simd_length(r2), 1e-18)))
                        break
                    }
                    if a.kind == "line" && b.kind != "line" { out.append((k.id, lineDist(centre(b, v), a, v) - R(b, v))) }
                    else if b.kind == "line" && a.kind != "line" { out.append((k.id, lineDist(centre(a, v), b, v) - R(a, v))) }
                    else if a.kind != "line" && b.kind != "line" {
                        let d = simd_length(centre(a, v) - centre(b, v))
                        out.append((k.id, k.value < 0.5 ? d - (R(a, v) + R(b, v)) : d - abs(R(a, v) - R(b, v))))
                    }
                }
            case "equal":
                if let a = cv(0), let b = cv(1) {
                    if a.kind == "line" && b.kind == "line" { out.append((k.id, simd_length(dir(a, v)) - simd_length(dir(b, v)))) }
                    else if a.kind != "line" && b.kind != "line" { out.append((k.id, R(a, v) - R(b, v))) }
                }
            case "midpoint":
                if isPt(0), let c = cv(1), c.kind == "line" { let d = P(ids[0], v) - (P(c.p[0], v) + P(c.p[1], v)) / 2; out += [(k.id, d.x), (k.id, d.y)] }
            case "symmetric":                                  // two points mirrored in a line
                if isPt(0) && isPt(1), let c = cv(2), c.kind == "line" {
                    let a = P(ids[0], v), b = P(ids[1], v), m = (a + b) / 2
                    out.append((k.id, onCurve(m, c, v)))
                    let d = dir(c, v); out.append((k.id, simd_dot(b - a, d) / max(simd_length(d), 1e-18)))
                }
            case "concentric":
                if let a = cv(0), let b = cv(1) { let d = centre(a, v) - centre(b, v); out += [(k.id, d.x), (k.id, d.y)] }
            // ---- dimensions
            case "distance":
                if isPt(0) && isPt(1) { out.append((k.id, simd_length(P(ids[0], v) - P(ids[1], v)) - k.value)) }
                else if isPt(0), let c = cv(1), c.kind == "line" { out.append((k.id, lineDist(P(ids[0], v), c, v) - k.value)) }
                else if let a = cv(0), let b = cv(1), a.kind == "line", b.kind == "line" { out.append((k.id, lineDist(P(b.p[0], v), a, v) - k.value)) }
            case "length":
                if let c = cv(0), c.kind == "line" { out.append((k.id, simd_length(dir(c, v)) - k.value)) }
            case "dx":                                         // signed: as drawn
                if isPt(0) && isPt(1) { out.append((k.id, (P(ids[1], v).x - P(ids[0], v).x) - k.value)) }
            case "dy":
                if isPt(0) && isPt(1) { out.append((k.id, (P(ids[1], v).y - P(ids[0], v).y) - k.value)) }
            case "radius":
                if let c = cv(0), c.kind != "line" { out.append((k.id, R(c, v) - k.value)) }
            case "diameter":
                if let c = cv(0), c.kind != "line" { out.append((k.id, 2 * R(c, v) - k.value)) }
            case "angle":                                      // from the first line's direction to the second's, counter-clockwise
                if let a = cv(0), let b = cv(1) {
                    let d1 = simd_normalize(dir(a, v)), d2 = simd_normalize(dir(b, v))
                    let want = SIMD2(cos(k.value), sin(k.value)), got = SIMD2(simd_dot(d1, d2), cross(d1, d2))
                    out.append((k.id, S * cross(want, got)))
                    if simd_dot(want, got) < 0 { out.append((k.id, S * (1 - simd_dot(want, got)))) }
                }
            default: break
            }
        }
        if let (id, to) = drag, pIndex[id] != nil {          // a dragged point: wanted there, softly (the constraints win)
            let d = (P(id, v) - to) * 0.03; out += [("drag", d.x), ("drag", d.y)]
        }
        return out
    }
    private func lineDist(_ p: SIMD2<Double>, _ l: SKCurve, _ v: [Double]) -> Double {
        let a = P(l.p[0], v), d = P(l.p[1], v) - a
        return abs(cross(p - a, d)) / max(simd_length(d), 1e-18)
    }
    private func onCurve(_ p: SIMD2<Double>, _ c: SKCurve, _ v: [Double]) -> Double {
        if c.kind == "line" { let a = P(c.p[0], v), d = P(c.p[1], v) - a; return cross(p - a, d) / max(simd_length(d), 1e-18) }
        if c.kind == "spline" { return 0 }
        return simd_length(p - centre(c, v)) - R(c, v)
    }
    private func jacobian(_ v: [Double], _ r0: [(String, Double)], drag: (String, SIMD2<Double>)?) -> [[Double]] {
        let n = v.count, m = r0.count
        var J = [[Double]](repeating: [Double](repeating: 0, count: n), count: m)
        var w = v
        let h = 1e-7 * scale
        for j in 0..<n {
            w[j] = v[j] + h; let rp = residuals(w, drag: drag)
            w[j] = v[j] - h; let rm = residuals(w, drag: drag)
            w[j] = v[j]
            for i in 0..<m { J[i][j] = (rp[i].1 - rm[i].1) / (2 * h) }
        }
        // Rounding noise is not a slope. A residual that doesn't involve a coordinate still changes in its last bits when that
        // coordinate is nudged, and over 2h that read as a slope of ~6e-10; a coordinate nothing holds then stepped by
        // noise / damping (2026-12-07: a hole dimensioned from a plate's left edge was flung 22 mm down). Anything under 1e-7
        // of its row's largest slope is no slope at all (a real one that small moves nothing measurable).
        for i in 0..<m {
            let big = J[i].reduce(0) { max($0, abs($1)) }
            if big > 0 { for j in 0..<n where abs(J[i][j]) < 1e-7 * big { J[i][j] = 0 } }
        }
        return J
    }
    // solve (A + mu I) d = b, A symmetric; Gaussian elimination with partial pivoting
    private func solveLinear(_ A: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        var M = A, y = b
        for c in 0..<n {
            var piv = c
            for r in (c + 1)..<max(n, c + 1) where abs(M[r][c]) > abs(M[piv][c]) { piv = r }
            if abs(M[piv][c]) < 1e-300 { return nil }
            if piv != c { M.swapAt(piv, c); y.swapAt(piv, c) }
            for r in (c + 1)..<max(n, c + 1) {
                let f = M[r][c] / M[c][c]
                if f == 0 { continue }
                for k in c..<n { M[r][k] -= f * M[c][k] }
                y[r] -= f * y[c]
            }
        }
        var out = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var t = y[r]
            for k in (r + 1)..<max(n, r + 1) { t -= M[r][k] * out[k] }
            out[r] = t / M[r][r]
        }
        return out
    }
    @discardableResult func solve(drag: (String, SIMD2<Double>)? = nil, iterations: Int = 80) -> SolveReport {
        var v = x
        var r = residuals(v, drag: drag)
        func cost(_ r: [(String, Double)]) -> Double { r.reduce(0) { $0 + $1.1 * $1.1 } }
        var c0 = cost(r), lambda = 1e-3
        let tol = 1e-11 * scale
        if !v.isEmpty && !r.isEmpty {
            for _ in 0..<iterations {
                if r.allSatisfy({ abs($0.1) < tol }) { break }
                let J = jacobian(v, r, drag: drag)
                let n = v.count
                var A = [[Double]](repeating: [Double](repeating: 0, count: n), count: n), g = [Double](repeating: 0, count: n)
                for i in J.indices {
                    let row = J[i], ri = r[i].1
                    for a in 0..<n where row[a] != 0 {
                        g[a] += row[a] * ri
                        for b in a..<n where row[b] != 0 { A[a][b] += row[a] * row[b] }
                    }
                }
                for a in 0..<n { for b in 0..<a { A[a][b] = A[b][a] } }
                var improved = false
                // a floor on the damping, relative to the stiffest coordinate: a coordinate nothing holds (its column all zero)
                // takes no step, rather than one of whatever its gradient's last bits say over 1e-14
                let floorD = max(1e-14, 1e-9 * (0..<n).reduce(0.0) { max($0, A[$1][$1]) })
                for _ in 0..<12 {
                    var M = A
                    for a in 0..<n { M[a][a] += lambda * (A[a][a] + 1e-9 * scale * scale) + floorD }
                    guard let d = solveLinear(M, g.map { -$0 }) else { lambda *= 10; continue }
                    let vn = zip(v, d).map { $0 + $1 }
                    let rn = residuals(vn, drag: drag), cn = cost(rn)
                    if cn < c0 {
                        v = vn; r = rn; c0 = cn; lambda = max(lambda / 4, 1e-12); improved = true; break
                    }
                    lambda *= 6
                }
                if !improved { break }
            }
        }
        x = v
        // write back
        for i in s.points.indices { if let k = pIndex[s.points[i].id] { s.points[i].x = v[k]; s.points[i].y = v[k + 1] } }
        for i in s.curves.indices where s.curves[i].kind == "circle" { if let k = rIndex[s.curves[i].id] { s.curves[i].r = max(v[k], 1e-9) } }
        // the report: what is left unmet, and the freedom left (from the constraints alone)
        var rep = SolveReport()
        let hard = residuals(v)
        rep.residual = hard.map { abs($0.1) }.max() ?? 0
        rep.failing = Set(hard.filter { abs($0.1) > 1e-6 * scale && !$0.0.isEmpty }.map(\.0))
        rep.converged = rep.residual <= 1e-6 * scale
        let (rank, basis) = rowSpace(jacobian(v, hard, drag: nil))
        rep.dof = v.count - rank
        for p in s.points {
            guard let k = pIndex[p.id] else { rep.defined.insert(p.id); continue }
            // decided when moving its x or its y alone would break a constraint: both unit vectors lie in the row space
            func inSpan(_ j: Int) -> Bool {
                var e = [Double](repeating: 0, count: v.count); e[j] = 1
                for q in basis { let t = q[j]; for i in 0..<e.count { e[i] -= t * q[i] } }
                return e.reduce(0) { $0 + $1 * $1 } < 1e-8
            }
            if inSpan(k) && inSpan(k + 1) { rep.defined.insert(p.id) }
        }
        return rep
    }
    // an orthonormal basis of the Jacobian's rows (modified Gram-Schmidt) and its rank
    private func rowSpace(_ J: [[Double]]) -> (Int, [[Double]]) {
        var basis: [[Double]] = []
        for row in J {
            var w = row
            for q in basis { let t = zip(w, q).reduce(0) { $0 + $1.0 * $1.1 }; for i in w.indices { w[i] -= t * q[i] } }
            let n = w.reduce(0) { $0 + $1 * $1 }.squareRoot()
            let ref = max(row.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-300)
            if n > 1e-7 * ref && n > 1e-12 { basis.append(w.map { $0 / n }) }
        }
        return (basis.count, basis)
    }
}
extension Sketch {
    // solve in place; returns the report
    @discardableResult mutating func solve(drag: (String, SIMD2<Double>)? = nil) -> SolveReport {
        let sys = SketchSystem(self)
        let r = sys.solve(drag: drag)
        self = sys.s
        return r
    }
}

// ------------------------------------------------------------------------------------------------ the shape
extension Sketch {
    // the segments of every closed curve (construction left out, open strokes pruned back), in metres: (a, b, bulge),
    // arcs as bulges (Profiles.swift's sign: + bows left of a -> b), longer arcs split in two, circles as two halves,
    // splines laid down as arcs through their fit points
    var segments: [(SIMD2<Double>, SIMD2<Double>, Double)] { pruned(segmentsUnpruned) }
    var segmentsUnpruned: [(SIMD2<Double>, SIMD2<Double>, Double)] {
        var segs: [(SIMD2<Double>, SIMD2<Double>, Double)] = []
        func arc(_ c: SIMD2<Double>, _ s: SIMD2<Double>, _ e: SIMD2<Double>) {
            let r = simd_length(s - c)
            let a0 = atan2(s.y - c.y, s.x - c.x)
            var sweep = atan2(e.y - c.y, e.x - c.x) - a0
            while sweep <= 1e-9 { sweep += 2 * .pi }
            let pieces = sweep > .pi * 0.999 ? (sweep > 1.5 * .pi ? 3 : 2) : 1
            var prev = s
            for k in 1...pieces {
                let a = a0 + sweep * Double(k) / Double(pieces)
                let q = k == pieces ? e : c + r * SIMD2(cos(a), sin(a))
                segs.append((prev, q, -tan(sweep / Double(pieces) / 4)))   // counter-clockwise bows right of the chord
                prev = q
            }
        }
        for c in curves where !c.construction {
            switch c.kind {
            case "line": segs.append((P(c.p[0]), P(c.p[1]), 0))
            case "arc": arc(P(c.p[0]), P(c.p[1]), P(c.p[2]))
            case "circle":
                let o = P(c.p[0]), a = o + SIMD2(c.r, 0), b = o - SIMD2(c.r, 0)
                segs.append((a, b, -1)); segs.append((b, a, -1))
            case "spline":
                let pts = c.p.map { P($0) }
                guard pts.count >= 2 else { continue }
                let n = pts.count
                for i in 0..<(n - 1) {
                    let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, n - 1)]
                    func cr(_ t: Double) -> SIMD2<Double> {
                        let t2 = t * t, t3 = t2 * t
                        return 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
                    }
                    for k in 0..<4 { let t0 = Double(k) / 4, t1 = Double(k + 1) / 4; segs.append((cr(t0), cr(t1), bulgeThrough(cr(t0), cr((t0 + t1) / 2), cr(t1)))) }
                }
            default: break
            }
        }
        return segs
    }
    // open strokes pruned: segments with a loose end dropped until none is left
    func pruned(_ segs: [(SIMD2<Double>, SIMD2<Double>, Double)]) -> [(SIMD2<Double>, SIMD2<Double>, Double)] {
        func key(_ p: SIMD2<Double>) -> SIMD2<Int64> { SIMD2(Int64((p.x * 1e7).rounded()), Int64((p.y * 1e7).rounded())) }
        var alive = [Bool](repeating: true, count: segs.count)
        var changed = true
        while changed {
            changed = false
            var deg: [SIMD2<Int64>: Int] = [:]
            for (i, s) in segs.enumerated() where alive[i] { deg[key(s.0), default: 0] += 1; deg[key(s.1), default: 0] += 1 }
            for (i, s) in segs.enumerated() where alive[i] && (deg[key(s.0)] == 1 || deg[key(s.1)] == 1) { alive[i] = false; changed = true }
        }
        return segs.enumerated().filter { alive[$0.offset] && simd_length($0.element.1 - $0.element.0) > 1e-12 }.map(\.element)
    }
    // a sweep's path: every curve's segments, open strokes kept, each with whether its start and its end are an open end
    // of the path (a cap goes there)
    var pathSegments: [(SIMD2<Double>, SIMD2<Double>, Double, Bool, Bool)] {
        let segs = segmentsUnpruned
        func key(_ p: SIMD2<Double>) -> SIMD2<Int64> { SIMD2(Int64((p.x * 1e7).rounded()), Int64((p.y * 1e7).rounded())) }
        var deg: [SIMD2<Int64>: Int] = [:]
        for s in segs { deg[key(s.0), default: 0] += 1; deg[key(s.1), default: 0] += 1 }
        return segs.map { ($0.0, $0.1, $0.2, deg[key($0.0)] == 1, deg[key($0.1)] == 1) }
    }
    // the shape's reach from the origin (bounds), with arcs bowing past their ends
    var reach: (SIMD2<Double>, Double) {
        var m = SIMD2<Double>(0, 0), r = 0.0
        for s in segments {
            for k in 0...6 { let p = arcPoint(s.0, s.1, s.2, Double(k) / 6); m = simd_max(m, simd_abs(p)); r = max(r, simd_length(p)) }
        }
        return (m, r)
    }
}

// ------------------------------------------------------------------------------------------------ from the old profiles
extension Sketch {
    // a profile (points in -1...1 with bulges, scaled by size) as a sketch of lines and arcs, joined end to end
    static func from(profile pr: ProfileSpec, scale: SIMD2<Double>, revolve: Bool) -> Sketch {
        var s = Sketch()
        s.units = "mm"
        let corners = pr.corners(revolve: revolve, scale: scale)
        guard corners.count >= 2 else { return s }
        let ids = corners.map { s.addPoint($0.x, $0.y) }
        for i in corners.indices {
            let a = ids[i], b = ids[(i + 1) % ids.count], bl = corners[i].z
            if abs(bl) < 1e-6 { s.addLine(a, b) }
            else {
                // the arc's centre from its bulge; counter-clockwise from start to end if it bows right of a -> b
                let pa = SIMD2(corners[i].x, corners[i].y), pb = SIMD2(corners[(i + 1) % ids.count].x, corners[(i + 1) % ids.count].y)
                let e = pb - pa, L = simd_length(e), n = SIMD2(-e.y, e.x) / L, sg = bl * L / 2, R = (L * L / 4 + sg * sg) / (2 * abs(sg))
                let c = (pa + pb) / 2 + n * sg - n * (sg > 0 ? 1 : -1) * R
                let cid = s.addPoint(c.x, c.y)
                if bl < 0 { s.addArc(centre: cid, start: a, end: b) } else { s.addArc(centre: cid, start: b, end: a) }
            }
        }
        return s
    }
}

// ------------------------------------------------------------------------------------------------ a demonstration part
extension Sketch {
    // A bracket plate, built the way a person would in the sketcher: a 120 x 80 mm rectangle, two corners filleted 12 mm,
    // two bolt holes (10 mm, 15 mm in from the edges) and a slot, every size a dimension, the corner pinned: fully
    // defined. Used by the self-test, the scenarios and --sketch-demo.
    static func demoPlate() -> Sketch {
        var s = Sketch()
        s.units = "mm"
        let ls = s.addRectangle(SIMD2(0, 0), SIMD2(0.118, 0.083))
        let p0 = s.curve(ls[0])!.p[0]
        if let i = s.points.firstIndex(where: { $0.id == p0 }) { s.points[i].fixed = true }
        s.constrain("length", [ls[0]], value: 0.12)
        s.constrain("length", [ls[1]], value: 0.08)
        _ = s.solve()
        let tr = s.curve(ls[1])!.p[1], tl = s.curve(ls[2])!.p[1]
        if let a = s.fillet(at: tr, radius: 0.012), let b = s.fillet(at: tl, radius: 0.012) {
            s.constraints.removeAll { $0.kind == "radius" && $0.refs == [b] }
            s.constrain("equal", [a, b])
        }
        // two bolt holes
        let h1c = s.addPoint(0.016, 0.014), h2c = s.addPoint(0.103, 0.016)
        let h1 = s.addCircle(centre: h1c, r: 0.0052), h2 = s.addCircle(centre: h2c, r: 0.0049)
        s.constrain("diameter", [h1], value: 0.010); s.constrain("equal", [h1, h2])
        s.constrain("dx", [p0, h1c], value: 0.015); s.constrain("dy", [p0, h1c], value: 0.015)
        s.constrain("horizontal", [h1c, h2c]); s.constrain("distance", [h1c, h2c], value: 0.09)
        // a slot across the middle
        let sl = s.addSlot(SIMD2(0.042, 0.047), SIMD2(0.079, 0.048), halfWidth: 0.0058)
        let arcs = sl.compactMap { s.curve($0) }.filter { $0.kind == "arc" }
        if arcs.count == 2 {
            s.constrain("radius", [arcs[0].id], value: 0.006)
            s.constrain("horizontal", [arcs[0].p[0], arcs[1].p[0]])
            s.constrain("distance", [arcs[0].p[0], arcs[1].p[0]], value: 0.036)
            s.constrain("dx", [p0, arcs[1].p[0]], value: 0.042); s.constrain("dy", [p0, arcs[1].p[0]], value: 0.048)
        }
        // the labels where a person would put them (offsets from each dimension's own default place, metres)
        func place(_ kind: String, _ value: Double, _ at: [Double]) {
            if let i = s.constraints.firstIndex(where: { $0.kind == kind && abs(abs($0.value) - value) < 1e-9 }) { s.constraints[i].label = at }
        }
        place("length", 0.12, [0, -0.03]); place("length", 0.08, [-0.022, 0])
        place("dx", 0.015, [0, -0.026]); place("dy", 0.015, [0.026, 0])
        place("distance", 0.09, [0, -0.008]); place("diameter", 0.010, [-0.014, 0.012])
        place("dx", 0.042, [0, -0.047]); place("dy", 0.048, [0.064, 0])
        place("distance", 0.036, [0, 0.012]); place("radius", 0.006, [0.012, 0.010])
        _ = s.solve()
        return s
    }
}
