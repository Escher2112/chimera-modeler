// Chimera Modeler (macOS): the sketcher's editing kit (Sketch.swift holds the model and solver): where curves cross,
// trim, extend, fillet, chamfer, offset, mirror, linear and circular patterns, and drawings brought in from DXF and SVG
// (plans and blueprints). Every operation edits the sketch's own points, curves and constraints, so the result stays
// live: dimensions still drive it and the solver still holds it.
import Foundation
import simd

// ------------------------------------------------------------------------------------------------ curve geometry
// A curve as plain geometry: a segment, or a circle with the arc's range (start angle, counter-clockwise sweep; a full
// circle sweeps 2 pi).
enum SKGeom {
    case seg(SIMD2<Double>, SIMD2<Double>)
    case circ(SIMD2<Double>, Double, Double, Double)
}
extension Sketch {
    func geom(_ c: SKCurve) -> SKGeom? {
        switch c.kind {
        case "line": return .seg(P(c.p[0]), P(c.p[1]))
        case "arc":
            let o = P(c.p[0]), s = P(c.p[1]), e = P(c.p[2])
            let a0 = atan2(s.y - o.y, s.x - o.x)
            var sw = atan2(e.y - o.y, e.x - o.x) - a0
            while sw <= 1e-12 { sw += 2 * .pi }
            return .circ(o, simd_length(s - o), a0, sw)
        case "circle": return .circ(P(c.p[0]), c.r, 0, 2 * .pi)
        default: return nil
        }
    }
    // where a curve passes nearest to q: (distance, its parameter: 0...1 along a segment, the angle round a circle)
    func nearest(_ c: SKCurve, to q: SIMD2<Double>) -> (Double, Double)? {
        guard let g = geom(c) else {
            if c.kind == "spline" {                          // the fit points' polyline, as a stand-in
                var best = (Double.infinity, 0.0)
                let pts = c.p.map { P($0) }
                for i in 0..<max(pts.count - 1, 0) {
                    let a = pts[i], e = pts[i + 1] - a, t = max(0, min(1, simd_dot(q - a, e) / max(simd_dot(e, e), 1e-18)))
                    let d = simd_length(q - (a + e * t)); if d < best.0 { best = (d, (Double(i) + t) / Double(pts.count - 1)) }
                }
                return best
            }
            return nil
        }
        switch g {
        case let .seg(a, b):
            let e = b - a, t = max(0, min(1, simd_dot(q - a, e) / max(simd_dot(e, e), 1e-18)))
            return (simd_length(q - (a + e * t)), t)
        case let .circ(o, r, a0, sw):
            let ang = atan2(q.y - o.y, q.x - o.x)
            if inSweep(ang, a0, sw) { return (abs(simd_length(q - o) - r), ang) }
            let ps = o + r * SIMD2(cos(a0), sin(a0)), pe = o + r * SIMD2(cos(a0 + sw), sin(a0 + sw))
            return simd_length(q - ps) < simd_length(q - pe) ? (simd_length(q - ps), a0) : (simd_length(q - pe), a0 + sw)
        }
    }
}
func inSweep(_ a: Double, _ a0: Double, _ sw: Double) -> Bool {
    if sw >= 2 * .pi - 1e-12 { return true }
    var d = a - a0
    while d < 0 { d += 2 * .pi }
    while d >= 2 * .pi { d -= 2 * .pi }
    return d <= sw + 1e-12
}
// where two curves cross (points), within both their extents
func intersections(_ g1: SKGeom, _ g2: SKGeom) -> [SIMD2<Double>] {
    func lineLine(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>, seg1: Bool, seg2: Bool) -> [SIMD2<Double>] {
        let r = b - a, s = d - c, den = r.x * s.y - r.y * s.x
        if abs(den) < 1e-18 { return [] }
        let t = ((c - a).x * s.y - (c - a).y * s.x) / den, u = ((c - a).x * r.y - (c - a).y * r.x) / den
        let eps = 1e-9
        if (seg1 && (t < -eps || t > 1 + eps)) || (seg2 && (u < -eps || u > 1 + eps)) { return [] }
        return [a + r * t]
    }
    func lineCircle(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ o: SIMD2<Double>, _ r: Double, _ a0: Double, _ sw: Double, seg: Bool) -> [SIMD2<Double>] {
        let d = b - a, f = a - o
        let A = simd_dot(d, d), B = 2 * simd_dot(f, d), C = simd_dot(f, f) - r * r
        let disc = B * B - 4 * A * C
        if disc < 0 || A < 1e-24 { return [] }
        let sq = disc.squareRoot()
        var out: [SIMD2<Double>] = []
        for t in Set([(-B - sq) / (2 * A), (-B + sq) / (2 * A)]) where !seg || (t >= -1e-9 && t <= 1 + 1e-9) {
            let p = a + d * t
            if inSweep(atan2(p.y - o.y, p.x - o.x), a0, sw) { out.append(p) }
        }
        return out
    }
    switch (g1, g2) {
    case let (.seg(a, b), .seg(c, d)): return lineLine(a, b, c, d, seg1: true, seg2: true)
    case let (.seg(a, b), .circ(o, r, a0, sw)): return lineCircle(a, b, o, r, a0, sw, seg: true)
    case let (.circ(o, r, a0, sw), .seg(a, b)): return lineCircle(a, b, o, r, a0, sw, seg: true)
    case let (.circ(o1, r1, s1, w1), .circ(o2, r2, s2, w2)):
        let d = simd_length(o2 - o1)
        if d < 1e-15 || d > r1 + r2 + 1e-12 || d < abs(r1 - r2) - 1e-12 { return [] }
        let a = (r1 * r1 - r2 * r2 + d * d) / (2 * d), h = max(r1 * r1 - a * a, 0).squareRoot()
        let m = o1 + (o2 - o1) * (a / d), perp = SIMD2(-(o2 - o1).y, (o2 - o1).x) / d
        return (h < 1e-15 ? [m] : [m + perp * h, m - perp * h]).filter { p in
            inSweep(atan2(p.y - o1.y, p.x - o1.x), s1, w1) && inSweep(atan2(p.y - o2.y, p.x - o2.x), s2, w2)
        }
    }
}

extension Sketch {
    // the point (existing, if one is already there) at p, tied to the curve it lies on
    mutating func pointAt(_ p: SIMD2<Double>, onCurve: String? = nil) -> String {
        let tol = 1e-9 * max(extent, 1)
        if let q = points.first(where: { simd_length(SIMD2($0.x, $0.y) - p) < tol }) { return q.id }
        let id = addPoint(p.x, p.y)
        if let c = onCurve { constrain("pointOnCurve", [id, c]) }
        return id
    }
    // ---------------------------------------------------------------- trim
    // Click a curve: the piece of it between the crossings either side of the click goes. A curve crossed by nothing
    // goes whole. Its cut ends are tied to the curves that cut them.
    mutating func trim(_ id: String, at q: SIMD2<Double>) {
        guard let c = curve(id), let g = geom(c), let (_, tq) = nearest(c, to: q) else { remove([id]); return }
        var cuts: [(Double, SIMD2<Double>, String)] = []     // parameter, point, the curve that cuts there
        for o in curves where o.id != id {                    // construction curves cut too, as in every CAD sketcher
            guard let og = geom(o) else { continue }
            for p in intersections(g, og) { if let (_, t) = nearest(c, to: p) { cuts.append((t, p, o.id)) } }
        }
        switch g {
        case let .seg(a, b):
            let ins = cuts.filter { $0.0 > 1e-7 && $0.0 < 1 - 1e-7 }.sorted { $0.0 < $1.0 }
            let lo = ins.last { $0.0 < tq }, hi = ins.first { $0.0 > tq }
            if lo == nil && hi == nil { remove([id]); return }
            let (s0, s1) = (c.p[0], c.p[1])
            if let lo, let hi {                                  // the middle goes: two lines remain
                let pl = pointAt(lo.1, onCurve: lo.2), ph = pointAt(hi.1, onCurve: hi.2)
                setEnd(id, 1, pl)
                addLine(ph, s1, construction: c.construction)
            } else if let lo { setEnd(id, 1, pointAt(lo.1, onCurve: lo.2)); dropIfLoose(s1) }
            else if let hi { setEnd(id, 0, pointAt(hi.1, onCurve: hi.2)); dropIfLoose(s0) }
            _ = (a, b)
            constraints.removeAll { $0.kind == "length" && $0.refs == [id] }
        case let .circ(o, r, a0, sw):
            func rel(_ t: Double) -> Double { var d = t - a0; while d < 0 { d += 2 * .pi }; while d >= 2 * .pi { d -= 2 * .pi }; return d }
            let full = c.kind == "circle"
            let ins = cuts.map { (rel($0.0), $0.1, $0.2) }.filter { full || ($0.0 > 1e-7 && $0.0 < sw - 1e-7) }.sorted { $0.0 < $1.0 }
            let rq = rel(tq)
            if full {
                if ins.count < 2 { remove([id]); return }
                // the circle becomes the arc that keeps everything but the clicked span
                let lo = ins.last { $0.0 < rq } ?? ins.last!, hi = ins.first { $0.0 > rq } ?? ins.first!
                let ph = pointAt(hi.1, onCurve: hi.2), pl = pointAt(lo.1, onCurve: lo.2)
                let cid = c.p[0]
                remove([id])
                addArc(centre: cid, start: ph, end: pl, construction: c.construction)
                _ = (o, r)
            } else {
                let lo = ins.last { $0.0 < rq }, hi = ins.first { $0.0 > rq }
                if lo == nil && hi == nil { remove([id]); return }
                let (cs, ce) = (c.p[1], c.p[2])
                if let lo, let hi {
                    let pl = pointAt(lo.1, onCurve: lo.2), ph = pointAt(hi.1, onCurve: hi.2)
                    setEnd(id, 2, pl)
                    addArc(centre: c.p[0], start: ph, end: ce, construction: c.construction)
                } else if let lo { setEnd(id, 2, pointAt(lo.1, onCurve: lo.2)); dropIfLoose(ce) }
                else if let hi { setEnd(id, 1, pointAt(hi.1, onCurve: hi.2)); dropIfLoose(cs) }
            }
        }
    }
    private mutating func setEnd(_ id: String, _ k: Int, _ p: String) {
        if let i = curves.firstIndex(where: { $0.id == id }) { curves[i].p[k] = p }
    }
    private mutating func dropIfLoose(_ p: String) {
        if !curves.contains(where: { $0.p.contains(p) }) { constraints.removeAll { $0.refs.contains(p) }; points.removeAll { $0.id == p } }
    }
    // ---------------------------------------------------------------- extend
    // a line's end nearest the click runs on to the first curve ahead of it
    mutating func extend(_ id: String, near q: SIMD2<Double>) {
        guard let c = curve(id), c.kind == "line" else { return }
        let a = P(c.p[0]), b = P(c.p[1])
        let endK = simd_length(q - a) < simd_length(q - b) ? 0 : 1
        let from = endK == 0 ? a : b, dir = simd_normalize(endK == 0 ? a - b : b - a)
        var best: (Double, SIMD2<Double>, String)? = nil
        let far = from + dir * extent * 100
        for o in curves where o.id != id {
            guard let og = geom(o) else { continue }
            for p in intersections(.seg(from, far), og) {
                let t = simd_dot(p - from, dir)
                if t > 1e-9 * extent, best == nil || t < best!.0 { best = (t, p, o.id) }
            }
        }
        guard let (_, p, other) = best else { return }
        let old = c.p[endK]
        let shared = curves.contains { $0.id != id && $0.p.contains(old) }
        if shared {                                           // the end is someone's corner: a new end, the corner left
            let np = pointAt(p, onCurve: other); setEnd(id, endK, np)
        } else if let i = points.firstIndex(where: { $0.id == old }) {
            points[i].x = p.x; points[i].y = p.y
            constrain("pointOnCurve", [old, other])
        }
        constraints.removeAll { $0.kind == "length" && $0.refs == [id] }
    }
    // ---------------------------------------------------------------- fillet and chamfer
    // the corner where two lines meet at point p, rounded to radius r: both lines cut back to where a circle of r
    // touches them, an arc between, tangent to both, its radius a dimension
    @discardableResult mutating func fillet(at p: String, radius r: Double) -> String? {
        let ls = curves.filter { $0.kind == "line" && $0.p.contains(p) }
        guard ls.count == 2, r > 0 else { return nil }
        let c = P(p)
        let ends = ls.map { $0.p[0] == p ? $0.p[1] : $0.p[0] }
        let u1 = simd_normalize(P(ends[0]) - c), u2 = simd_normalize(P(ends[1]) - c)
        let half = acos(max(-1, min(1, simd_dot(u1, u2)))) / 2
        guard half > 1e-4, half < .pi / 2 - 1e-4 else { return nil }
        let t = r / tan(half)
        guard t < simd_length(P(ends[0]) - c) && t < simd_length(P(ends[1]) - c) else { return nil }
        let t1 = c + u1 * t, t2 = c + u2 * t, o = c + simd_normalize(u1 + u2) * (r / sin(half))
        let i1 = addPoint(t1.x, t1.y), i2 = addPoint(t2.x, t2.y), oc = addPoint(o.x, o.y)
        for (k, l) in ls.enumerated() { setEnd(l.id, l.p[0] == p ? 0 : 1, k == 0 ? i1 : i2) }
        // counter-clockwise from the end where the turn runs that way
        let ccw = (t1 - o).x * (t2 - o).y - (t1 - o).y * (t2 - o).x > 0
        let arc = ccw ? addArc(centre: oc, start: i1, end: i2) : addArc(centre: oc, start: i2, end: i1)
        constrain("tangent", [ls[0].id, arc]); constrain("tangent", [ls[1].id, arc]); constrain("radius", [arc], value: r)
        keepVirtualSharp(p, ls)
        return arc
    }
    // The corner rounded or cut away stays as a "virtual sharp", as CAD sketchers keep it: a point on both lines' runs,
    // still holding whatever was tied to it, and a length given to either line becomes the distance from its far end to
    // that corner, so rounding a corner never moves the part's own sizes.
    private mutating func keepVirtualSharp(_ p: String, _ ls: [SKCurve]) {
        for l in ls {
            constrain("pointOnCurve", [p, l.id])
            let far = l.p[0] == p ? l.p[1] : l.p[0]
            for i in constraints.indices where constraints[i].kind == "length" && constraints[i].refs == [l.id] {
                constraints[i].kind = "distance"; constraints[i].refs = [far, p]
            }
        }
    }
    @discardableResult mutating func chamfer(at p: String, distance d: Double) -> String? {
        let ls = curves.filter { $0.kind == "line" && $0.p.contains(p) }
        guard ls.count == 2, d > 0 else { return nil }
        let c = P(p)
        let ends = ls.map { $0.p[0] == p ? $0.p[1] : $0.p[0] }
        guard d < simd_length(P(ends[0]) - c), d < simd_length(P(ends[1]) - c) else { return nil }
        let t1 = c + simd_normalize(P(ends[0]) - c) * d, t2 = c + simd_normalize(P(ends[1]) - c) * d
        let i1 = addPoint(t1.x, t1.y), i2 = addPoint(t2.x, t2.y)
        for (k, l) in ls.enumerated() { setEnd(l.id, l.p[0] == p ? 0 : 1, k == 0 ? i1 : i2) }
        let ln = addLine(i1, i2)
        constrain("distance", [p, i1], value: d); constrain("distance", [p, i2], value: d)
        keepVirtualSharp(p, ls)
        return ln
    }
    // ---------------------------------------------------------------- offset
    // A chain of lines and arcs (or one circle) copied d to one side: lines shifted along their normals, arcs and circles
    // grown or shrunk, the new pieces meeting where the shifted ones cross. + goes outward from a closed loop (or to the
    // chain's left), - inward. Each new line is held parallel to its source at that distance.
    mutating func offset(_ ids: [String], by d: Double) -> [String] {
        let chain = ids.compactMap { curve($0) }.filter { $0.kind == "line" || $0.kind == "arc" || $0.kind == "circle" }
        guard !chain.isEmpty else { return [] }
        if chain.count == 1, chain[0].kind == "circle" {
            let c = chain[0]
            let nc = addCircle(centre: c.p[0], r: max(c.r + d, 1e-6), construction: c.construction)
            return [nc]
        }
        // order the chain end to end: each piece as (start, end) in walking order
        var pieces: [(SKCurve, Bool)] = []                    // the curve, walked reversed?
        var left = chain
        func ends(_ c: SKCurve) -> (String, String) { c.kind == "line" ? (c.p[0], c.p[1]) : (c.p[1], c.p[2]) }
        pieces.append((left.removeFirst(), false))
        var grew = true
        while grew && !left.isEmpty {
            grew = false
            let (_, tailEnd) = pieces.last!.1 ? (ends(pieces.last!.0).1, ends(pieces.last!.0).0) : ends(pieces.last!.0)
            if let i = left.firstIndex(where: { ends($0).0 == tailEnd || ends($0).1 == tailEnd }) {
                let c = left.remove(at: i); pieces.append((c, ends(c).1 == tailEnd)); grew = true
            }
        }
        let firstStart = pieces[0].1 ? ends(pieces[0].0).1 : ends(pieces[0].0).0
        let lastEnd = pieces.last!.1 ? ends(pieces.last!.0).0 : ends(pieces.last!.0).1
        let closed = firstStart == lastEnd && pieces.count > 1
        // which side is out: a closed loop walked counter-clockwise has its outside on the right
        var area = 0.0
        for (c, rev) in pieces { let (s, e) = ends(c); let a = P(rev ? e : s), b = P(rev ? s : e); area += a.x * b.y - a.y * b.x }
        let side = closed ? (area > 0 ? -1.0 : 1.0) : 1.0     // +1: offset to the walking direction's left
        let off = d * side
        // each piece's offset geometry, walking order
        struct Off { var line: (SIMD2<Double>, SIMD2<Double>)?; var circle: (SIMD2<Double>, Double)?; var from: SKCurve; var rev: Bool }
        var offs: [Off] = []
        for (c, rev) in pieces {
            let (s0, e0) = ends(c); let a = P(rev ? e0 : s0), b = P(rev ? s0 : e0)
            if c.kind == "line" {
                let n = simd_normalize(SIMD2(-(b - a).y, (b - a).x))
                offs.append(Off(line: (a + n * off, b + n * off), circle: nil, from: c, rev: rev))
            } else {
                let o = P(c.p[0]), r = simd_length(P(c.p[1]) - o)
                // walking counter-clockwise round the centre (not reversed), left is toward the centre
                let ccw = !rev
                offs.append(Off(line: nil, circle: (o, max(r + (ccw ? -off : off), 1e-6)), from: c, rev: rev))
            }
        }
        // the joints: where neighbouring offsets cross (the solution nearest the shifted corner), or the shifted end
        func startOf(_ o: Off) -> SIMD2<Double> {
            if let l = o.line { return l.0 }
            let (s0, e0) = ends(o.from), p = P(o.rev ? e0 : s0), c = o.circle!.0
            return c + simd_normalize(p - c) * o.circle!.1
        }
        func endOf(_ o: Off) -> SIMD2<Double> {
            if let l = o.line { return l.1 }
            let (s0, e0) = ends(o.from), p = P(o.rev ? s0 : e0), c = o.circle!.0
            return c + simd_normalize(p - c) * o.circle!.1
        }
        func meet(_ x: Off, _ y: Off, near: SIMD2<Double>) -> SIMD2<Double> {
            func g(_ o: Off) -> SKGeom { o.line.map { .seg($0.0 - ($0.1 - $0.0) * 1e3, $0.1 + ($0.1 - $0.0) * 1e3) } ?? .circ(o.circle!.0, o.circle!.1, 0, 2 * .pi) }
            let pts = intersections(g(x), g(y))
            return pts.min { simd_length($0 - near) < simd_length($1 - near) } ?? near
        }
        var joints: [SIMD2<Double>] = []
        for k in 0..<offs.count {
            if k == 0 && !closed { joints.append(startOf(offs[0])); continue }
            let prev = offs[(k - 1 + offs.count) % offs.count]
            joints.append(meet(prev, offs[k], near: (endOf(prev) + startOf(offs[k])) / 2))
        }
        if !closed { joints.append(endOf(offs.last!)) }
        let jids = joints.map { addPoint($0.x, $0.y) }
        var made: [String] = []
        for k in 0..<offs.count {
            let a = jids[k], b = closed ? jids[(k + 1) % jids.count] : jids[k + 1]
            let o = offs[k]
            if o.line != nil {
                let l = addLine(a, b, construction: o.from.construction)
                constrain("parallel", [o.from.id, l]); constrain("distance", [o.from.id, l], value: abs(d))
                made.append(l)
            } else {
                let cid = o.from.p[0]
                let arc = o.rev ? addArc(centre: cid, start: b, end: a, construction: o.from.construction)
                               : addArc(centre: cid, start: a, end: b, construction: o.from.construction)
                made.append(arc)
            }
        }
        return made
    }
    // ---------------------------------------------------------------- mirror and patterns
    // copies of these curves mirrored in a line, each copied point held symmetric to its source (points on the line
    // stay themselves)
    mutating func mirror(_ ids: [String], in lineId: String) -> [String] {
        guard let ml = curve(lineId), ml.kind == "line" else { return [] }
        let a = P(ml.p[0]), dv = simd_normalize(P(ml.p[1]) - a)
        func refl(_ p: SIMD2<Double>) -> SIMD2<Double> { let v = p - a; return a + 2 * simd_dot(v, dv) * dv - v }
        var map: [String: String] = [:]
        func img(_ p: String) -> String {
            if let m = map[p] { return m }
            let q = P(p), r = refl(q)
            if simd_length(r - q) < 1e-9 * max(extent, 1) { map[p] = p; return p }
            let n = addPoint(r.x, r.y); map[p] = n
            constrain("symmetric", [p, n, lineId])
            return n
        }
        var made: [String] = []
        for id in ids where id != lineId {
            guard let c = curve(id) else { continue }
            switch c.kind {
            case "line": made.append(addLine(img(c.p[0]), img(c.p[1]), construction: c.construction))
            case "arc": made.append(addArc(centre: img(c.p[0]), start: img(c.p[2]), end: img(c.p[1]), construction: c.construction))   // mirroring turns it round
            case "circle":
                let n = addCircle(centre: img(c.p[0]), r: c.r, construction: c.construction); constrain("equal", [c.id, n]); made.append(n)
            case "spline": made.append(addSpline(c.p.map { img($0) }, construction: c.construction))
            default: break
            }
        }
        return made
    }
    // copies moved (dx, dy) each time, count in all (the first is the original)
    mutating func patternLinear(_ ids: [String], count: Int, step: SIMD2<Double>) -> [String] {
        transformCopies(ids, count: count) { p, k in p + step * Double(k) }
    }
    // copies turned round a centre, count in all spread over `total` radians (2 pi: evenly all round)
    mutating func patternCircular(_ ids: [String], count: Int, centre o: SIMD2<Double>, total: Double) -> [String] {
        let full = abs(total - 2 * .pi) < 1e-9
        let stepA = total / Double(full ? count : max(count - 1, 1))
        return transformCopies(ids, count: count) { p, k in
            let a = stepA * Double(k), v = p - o
            return o + SIMD2(v.x * cos(a) - v.y * sin(a), v.x * sin(a) + v.y * cos(a))
        }
    }
    private mutating func transformCopies(_ ids: [String], count: Int, _ f: (SIMD2<Double>, Int) -> SIMD2<Double>) -> [String] {
        var made: [String] = []
        let src = ids.compactMap { curve($0) }
        for k in 1..<max(count, 1) {
            var map: [String: String] = [:]
            func img(_ p: String) -> String {
                if let m = map[p] { return m }
                let q = f(P(p), k); let n = addPoint(q.x, q.y); map[p] = n; return n
            }
            for c in src {
                switch c.kind {
                case "line": made.append(addLine(img(c.p[0]), img(c.p[1]), construction: c.construction))
                case "arc": made.append(addArc(centre: img(c.p[0]), start: img(c.p[1]), end: img(c.p[2]), construction: c.construction))
                case "circle": let n = addCircle(centre: img(c.p[0]), r: c.r, construction: c.construction); constrain("equal", [c.id, n]); made.append(n)
                case "spline": made.append(addSpline(c.p.map { img($0) }, construction: c.construction))
                default: break
                }
            }
        }
        return made
    }
    // ---------------------------------------------------------------- shapes to start from
    // a rectangle (corners a, b): four lines, two horizontal, two vertical
    @discardableResult mutating func addRectangle(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> [String] {
        let p0 = addPoint(min(a.x, b.x), min(a.y, b.y)), p1 = addPoint(max(a.x, b.x), min(a.y, b.y))
        let p2 = addPoint(max(a.x, b.x), max(a.y, b.y)), p3 = addPoint(min(a.x, b.x), max(a.y, b.y))
        let l = [addLine(p0, p1), addLine(p1, p2), addLine(p2, p3), addLine(p3, p0)]
        constrain("horizontal", [l[0]]); constrain("horizontal", [l[2]]); constrain("vertical", [l[1]]); constrain("vertical", [l[3]])
        return l
    }
    // a slot: two centres, a half-width: two lines tangent to two half circles
    @discardableResult mutating func addSlot(_ c1: SIMD2<Double>, _ c2: SIMD2<Double>, halfWidth w: Double) -> [String] {
        let u = simd_normalize(c2 - c1), n = SIMD2(-u.y, u.x)
        let o1 = addPoint(c1.x, c1.y), o2 = addPoint(c2.x, c2.y)
        let a1 = addPoint((c1 - n * w).x, (c1 - n * w).y), a2 = addPoint((c2 - n * w).x, (c2 - n * w).y)
        let b2 = addPoint((c2 + n * w).x, (c2 + n * w).y), b1 = addPoint((c1 + n * w).x, (c1 + n * w).y)
        let l1 = addLine(a1, a2), l2 = addLine(b2, b1)
        let r2 = addArc(centre: o2, start: a2, end: b2), r1 = addArc(centre: o1, start: b1, end: a1)
        for (l, r) in [(l1, r2), (l1, r1), (l2, r2), (l2, r1)] { constrain("tangent", [l, r]) }
        constrain("equal", [r1, r2])
        let axis = addLine(o1, o2, construction: true)
        _ = axis
        return [l1, l2, r1, r2]
    }
    // a regular polygon: n sides round a centre, through one corner; equal sides on a construction circle
    @discardableResult mutating func addPolygon(centre c: SIMD2<Double>, corner p: SIMD2<Double>, sides n: Int) -> [String] {
        let o = addPoint(c.x, c.y), r = simd_length(p - c), a0 = atan2(p.y - c.y, p.x - c.x)
        let circle = addCircle(centre: o, r: r, construction: true)
        let pts = (0..<max(n, 3)).map { k -> String in let a = a0 + 2 * .pi * Double(k) / Double(max(n, 3)); return addPoint(c.x + r * cos(a), c.y + r * sin(a)) }
        var ls: [String] = []
        for k in pts.indices { ls.append(addLine(pts[k], pts[(k + 1) % pts.count])); constrain("pointOnCurve", [pts[k], circle]) }
        for k in 1..<ls.count { constrain("equal", [ls[0], ls[k]]) }
        return ls
    }
}

// ------------------------------------------------------------------------------------------------ drawings in
// DXF (AutoCAD's exchange format, ASCII): LINE, CIRCLE, ARC, LWPOLYLINE and POLYLINE (with bulges), SPLINE (through its
// fit points, or its control points when it has none), POINT; INSUNITS picks the units (else millimetres). Endpoints
// that meet are joined, so closed outlines close.
enum DrawingImport {
    static func dxf(_ text: String) -> Sketch? {
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        var pairs: [(Int, String)] = []
        var i = 0
        while i + 1 < lines.count { if let code = Int(lines[i]) { pairs.append((code, lines[i + 1])) }; i += 2 }
        var unit = 0.001
        if let k = pairs.firstIndex(where: { $0.1 == "$INSUNITS" }), k + 1 < pairs.count, let u = Int(pairs[k + 1].1) {
            unit = [1: 0.0254, 2: 0.3048, 4: 0.001, 5: 0.01, 6: 1.0][u] ?? 0.001
        }
        guard let start = pairs.firstIndex(where: { $0.0 == 2 && $0.1 == "ENTITIES" }) else { return nil }
        var sk = Sketch()
        sk.units = [0.0254: "in", 0.3048: "ft", 0.001: "mm", 0.01: "cm", 1.0: "m"][unit] ?? "mm"
        var j = start + 1
        var poly: [(SIMD2<Double>, Double)] = [], polyClosed = false, inPoly = false
        func flushPoly() {
            if inPoly && poly.count >= 2 { addPolyline(&sk, poly, closed: polyClosed) }
            poly = []; inPoly = false; polyClosed = false
        }
        while j < pairs.count {
            let (code, val) = pairs[j]
            guard code == 0 else { j += 1; continue }
            if val == "ENDSEC" { break }
            // gather this entity's codes
            var k = j + 1
            var f: [Int: [String]] = [:]
            while k < pairs.count && pairs[k].0 != 0 { f[pairs[k].0, default: []].append(pairs[k].1); k += 1 }
            func d(_ c: Int, _ n: Int = 0) -> Double { (f[c].flatMap { n < $0.count ? Double($0[n]) : nil } ?? 0) * unit }
            func raw(_ c: Int, _ n: Int = 0) -> Double { f[c].flatMap { n < $0.count ? Double($0[n]) : nil } ?? 0 }
            switch val {
            case "LINE":
                flushPoly()
                sk.addLine(sk.join(SIMD2(d(10), d(20))), sk.join(SIMD2(d(11), d(21))))
            case "CIRCLE":
                flushPoly()
                sk.addCircle(centre: sk.addPoint(d(10), d(20)), r: d(40))
            case "ARC":
                flushPoly()
                let o = SIMD2(d(10), d(20)), r = d(40), a0 = raw(50) * .pi / 180, a1 = raw(51) * .pi / 180
                sk.addArc(centre: sk.addPoint(o.x, o.y), start: sk.join(o + r * SIMD2(cos(a0), sin(a0))), end: sk.join(o + r * SIMD2(cos(a1), sin(a1))))
            case "LWPOLYLINE":
                flushPoly()
                let xs = f[10] ?? [], ys = f[20] ?? []
                // bulges follow their vertex in the stream: walk the raw pairs to pair them up
                var verts: [(SIMD2<Double>, Double)] = []
                var m = j + 1
                while m < k {
                    if pairs[m].0 == 10, m + 1 < k, pairs[m + 1].0 == 20 {
                        verts.append((SIMD2((Double(pairs[m].1) ?? 0) * unit, (Double(pairs[m + 1].1) ?? 0) * unit), 0)); m += 2; continue
                    }
                    if pairs[m].0 == 42, !verts.isEmpty { verts[verts.count - 1].1 = Double(pairs[m].1) ?? 0 }
                    m += 1
                }
                _ = (xs, ys)
                addPolyline(&sk, verts, closed: (Int(f[70]?.first ?? "0") ?? 0) & 1 == 1)
            case "POLYLINE":
                flushPoly(); inPoly = true; polyClosed = (Int(f[70]?.first ?? "0") ?? 0) & 1 == 1
            case "VERTEX":
                if inPoly { poly.append((SIMD2(d(10), d(20)), raw(42))) }
            case "SEQEND":
                flushPoly()
            case "SPLINE":
                flushPoly()
                let n11 = f[11]?.count ?? 0
                let pts = n11 >= 2 ? (0..<n11).map { SIMD2(d(11, $0), d(21, $0)) } : (0..<(f[10]?.count ?? 0)).map { SIMD2(d(10, $0), d(20, $0)) }
                if pts.count >= 2 { sk.addSpline(pts.map { sk.join($0) }) }
            case "POINT":
                flushPoly(); _ = sk.addPoint(d(10), d(20))
            default: flushPoly()
            }
            j = k
        }
        flushPoly()
        return sk.curves.isEmpty ? nil : sk
    }
    // a polyline with DXF bulges (+ = counter-clockwise from this vertex to the next) as lines and arcs
    static func addPolyline(_ sk: inout Sketch, _ v: [(SIMD2<Double>, Double)], closed: Bool) {
        let ids = v.map { sk.join($0.0) }
        let n = v.count
        for i in 0..<(closed ? n : n - 1) {
            let a = ids[i], b = ids[(i + 1) % n], bl = v[i].1
            if a == b { continue }
            if abs(bl) < 1e-9 { sk.addLine(a, b); continue }
            let pa = v[i].0, pb = v[(i + 1) % n].0
            let ours = -bl                                     // our bulge's sign is the other way round (Profiles.swift)
            let e = pb - pa, L = simd_length(e), nrm = SIMD2(-e.y, e.x) / L, sg = ours * L / 2, R = (L * L / 4 + sg * sg) / (2 * abs(sg))
            let c = (pa + pb) / 2 + nrm * sg - nrm * (sg > 0 ? 1 : -1) * R
            let cid = sk.addPoint(c.x, c.y)
            if bl > 0 { sk.addArc(centre: cid, start: a, end: b) } else { sk.addArc(centre: cid, start: b, end: a) }
        }
    }
    // SVG: path (M L H V C S Q T A Z, absolute and relative), rect (with rounded corners), circle, ellipse (as a spline),
    // line, polyline, polygon; transforms on elements and groups; y turned up; 96 px to the inch unless the root's
    // width has units and a viewBox. Curves (Beziers, elliptical arcs) come in as splines through points along them.
    static func svg(_ data: Data) -> Sketch? {
        let p = SVGReader()
        let parser = XMLParser(data: data)
        parser.delegate = p
        guard parser.parse() || !p.sketch.curves.isEmpty else { return nil }
        var sk = p.sketch
        sk.units = "mm"
        return sk.curves.isEmpty ? nil : sk
    }
}
extension Sketch {
    // the point already at p (endpoints that meet are one point), else a new one
    mutating func join(_ p: SIMD2<Double>, tol given: Double? = nil) -> String {
        let tol = given ?? 1e-7 * max(extent, 1e-3)
        if let q = points.last(where: { simd_length(SIMD2($0.x, $0.y) - p) < tol }) { return q.id }
        return addPoint(p.x, p.y)
    }
}

final class SVGReader: NSObject, XMLParserDelegate {
    var sketch = Sketch()
    private var stack: [simd_double3x3] = [matrix_identity_double3x3]
    private var unit = 0.0254 / 96                             // metres per user unit
    private func num(_ s: String?) -> Double? {
        guard let s else { return nil }
        let t = s.trimmingCharacters(in: .whitespaces)
        for (u, k) in [("mm", 0.001), ("cm", 0.01), ("in", 0.0254), ("pt", 0.0254 / 72), ("px", 0.0254 / 96)] where t.hasSuffix(u) {
            return Double(t.dropLast(u.count)).map { $0 * k / unit }
        }
        return Double(t)
    }
    private func transform(_ s: String?) -> simd_double3x3 {
        guard let s else { return matrix_identity_double3x3 }
        var m = matrix_identity_double3x3
        let re = try! NSRegularExpression(pattern: #"(matrix|translate|scale|rotate)\s*\(([^)]*)\)"#)
        for r in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
            let name = String(s[Range(r.range(at: 1), in: s)!]), args = String(s[Range(r.range(at: 2), in: s)!])
                .split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }
            var t = matrix_identity_double3x3
            switch name {
            case "matrix" where args.count == 6: t = simd_double3x3(SIMD3(args[0], args[1], 0), SIMD3(args[2], args[3], 0), SIMD3(args[4], args[5], 1))
            case "translate": t = simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(args.first ?? 0, args.count > 1 ? args[1] : 0, 1))
            case "scale": let sx = args.first ?? 1; t = simd_double3x3(SIMD3(sx, 0, 0), SIMD3(0, args.count > 1 ? args[1] : sx, 0), SIMD3(0, 0, 1))
            case "rotate":
                let a = (args.first ?? 0) * .pi / 180
                t = simd_double3x3(SIMD3(cos(a), sin(a), 0), SIMD3(-sin(a), cos(a), 0), SIMD3(0, 0, 1))
                if args.count == 3 {
                    let tr = simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(args[1], args[2], 1))
                    let back = simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(-args[1], -args[2], 1))
                    t = tr * t * back
                }
            default: break
            }
            m = m * t
        }
        return m
    }
    // user units -> metres, y up
    private func W(_ p: SIMD2<Double>) -> SIMD2<Double> { let q = stack.last! * SIMD3(p.x, p.y, 1); return SIMD2(q.x * unit, -q.y * unit) }
    private func line(_ a: SIMD2<Double>, _ b: SIMD2<Double>) { let pa = W(a), pb = W(b); if simd_length(pa - pb) > 1e-12 { sketch.addLine(sketch.join(pa), sketch.join(pb)) } }
    private func curve(_ pts: [SIMD2<Double>]) { let w = pts.map { W($0) }; if w.count >= 2 { sketch.addSpline(w.map { sketch.join($0) }) } }
    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        stack.append(stack.last! * transform(a["transform"]))
        switch el {
        case "svg":
            if let vb = a["viewBox"]?.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap({ Double($0) }), vb.count == 4, vb[2] > 0,
               let w = a["width"], let wm = DrawingLength.metres(w) { unit = wm / vb[2] }
        case "line":
            line(SIMD2(num(a["x1"]) ?? 0, num(a["y1"]) ?? 0), SIMD2(num(a["x2"]) ?? 0, num(a["y2"]) ?? 0))
        case "rect":
            let x = num(a["x"]) ?? 0, y = num(a["y"]) ?? 0, w = num(a["width"]) ?? 0, h = num(a["height"]) ?? 0
            let rx = min(num(a["rx"]) ?? num(a["ry"]) ?? 0, w / 2), ry = min(num(a["ry"]) ?? rx, h / 2)
            if rx <= 0 { line(SIMD2(x, y), SIMD2(x + w, y)); line(SIMD2(x + w, y), SIMD2(x + w, y + h)); line(SIMD2(x + w, y + h), SIMD2(x, y + h)); line(SIMD2(x, y + h), SIMD2(x, y)) }
            else {
                var d = "M\(x + rx),\(y) H\(x + w - rx) A\(rx),\(ry) 0 0 1 \(x + w),\(y + ry) V\(y + h - ry) A\(rx),\(ry) 0 0 1 \(x + w - rx),\(y + h)"
                d += " H\(x + rx) A\(rx),\(ry) 0 0 1 \(x),\(y + h - ry) V\(y + ry) A\(rx),\(ry) 0 0 1 \(x + rx),\(y) Z"
                path(d)
            }
        case "circle", "ellipse":
            let cx = num(a["cx"]) ?? 0, cy = num(a["cy"]) ?? 0, rx = num(a["r"]) ?? num(a["rx"]) ?? 0, ry = num(a["r"]) ?? num(a["ry"]) ?? rx
            let m = stack.last!
            let isRound = abs(rx - ry) < 1e-12 && abs(m[0][0] * m[1][1] - m[0][1] * m[1][0]) > 0 && abs(simd_length(SIMD2(m[0][0], m[0][1])) - simd_length(SIMD2(m[1][0], m[1][1]))) < 1e-9
            if isRound {
                let c = W(SIMD2(cx, cy)), e = W(SIMD2(cx + rx, cy))
                sketch.addCircle(centre: sketch.addPoint(c.x, c.y), r: simd_length(e - c))
            } else {
                let pts = (0...32).map { k -> SIMD2<Double> in let t = Double(k) / 32 * 2 * .pi; return SIMD2(cx + rx * cos(t), cy + ry * sin(t)) }
                curve(pts)
            }
        case "polyline", "polygon":
            let v = (a["points"] ?? "").split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).compactMap { Double($0) }
            var pts: [SIMD2<Double>] = []
            for k in stride(from: 0, to: v.count - 1, by: 2) { pts.append(SIMD2(v[k], v[k + 1])) }
            for k in 0..<max(pts.count - 1, 0) { line(pts[k], pts[k + 1]) }
            if el == "polygon", pts.count > 2 { line(pts.last!, pts[0]) }
        case "path": path(a["d"] ?? "")
        default: break
        }
    }
    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) { if stack.count > 1 { stack.removeLast() } }
    // the path language
    private func path(_ d: String) {
        var toks: [String] = []
        var cur = ""
        func flush() { if !cur.isEmpty { toks.append(cur); cur = "" } }
        var prev: Character = " "
        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" { flush(); toks.append(String(ch)) }
            else if ch == "," || ch == " " || ch == "\n" || ch == "\t" { flush() }
            else if ch == "-" && !cur.isEmpty && prev != "e" && prev != "E" { flush(); cur = "-" }
            else if ch == "." && cur.contains(".") { flush(); cur = "." }
            else { cur.append(ch) }
            prev = ch
        }
        flush()
        var i = 0, cmd: Character = "M"
        var p = SIMD2<Double>(0, 0), start = p, lastCtl: SIMD2<Double>? = nil
        func n() -> Double { defer { i += 1 }; return i < toks.count ? Double(toks[i]) ?? 0 : 0 }
        func hasNum() -> Bool { i < toks.count && Double(toks[i]) != nil }
        while i < toks.count {
            if let c = toks[i].first, toks[i].count == 1, c.isLetter { cmd = c; i += 1 }
            let rel = cmd.isLowercase
            let o = rel ? p : SIMD2<Double>(0, 0)
            switch cmd.uppercased().first! {
            case "M":
                p = o + SIMD2(n(), n()); start = p; lastCtl = nil
                cmd = rel ? "l" : "L"
                continue
            case "L": let q = o + SIMD2(n(), n()); line(p, q); p = q; lastCtl = nil
            case "H": let q = SIMD2(rel ? p.x + n() : n(), p.y); line(p, q); p = q; lastCtl = nil
            case "V": let q = SIMD2(p.x, rel ? p.y + n() : n()); line(p, q); p = q; lastCtl = nil
            case "C", "S", "Q", "T":
                let up = cmd.uppercased().first!
                var c1: SIMD2<Double>, c2: SIMD2<Double>, q: SIMD2<Double>
                if up == "C" { c1 = o + SIMD2(n(), n()); c2 = o + SIMD2(n(), n()); q = o + SIMD2(n(), n()) }
                else if up == "S" { c1 = lastCtl.map { 2 * p - $0 } ?? p; c2 = o + SIMD2(n(), n()); q = o + SIMD2(n(), n()) }
                else if up == "Q" { let k = o + SIMD2(n(), n()); q = o + SIMD2(n(), n()); c1 = p + (k - p) * (2.0 / 3); c2 = q + (k - q) * (2.0 / 3); lastCtl = k }
                else { let k = lastCtl.map { 2 * p - $0 } ?? p; q = o + SIMD2(n(), n()); c1 = p + (k - p) * (2.0 / 3); c2 = q + (k - q) * (2.0 / 3); lastCtl = k }
                let pts = (0...8).map { k -> SIMD2<Double> in
                    let t = Double(k) / 8, u = 1 - t
                    return u * u * u * p + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * q
                }
                curve(pts)
                if up == "C" || up == "S" { lastCtl = c2 }
                p = q
            case "A":
                var rx = abs(n()), ry = abs(n()); let rot = n() * .pi / 180; let large = n() != 0, sweep = n() != 0
                let q = o + SIMD2(n(), n())
                if rx < 1e-12 || ry < 1e-12 { line(p, q); p = q; lastCtl = nil; break }
                // endpoint to centre form (SVG 1.1, appendix F.6)
                let cs = cos(rot), sn = sin(rot), dx = (p.x - q.x) / 2, dy = (p.y - q.y) / 2
                let x1 = cs * dx + sn * dy, y1 = -sn * dx + cs * dy
                let lam = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry)
                if lam > 1 { rx *= lam.squareRoot(); ry *= lam.squareRoot() }
                let num = max(rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1, 0), den = rx * rx * y1 * y1 + ry * ry * x1 * x1
                let k = (large == sweep ? -1.0 : 1.0) * (num / max(den, 1e-300)).squareRoot()
                let cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx
                let cx = cs * cx1 - sn * cy1 + (p.x + q.x) / 2, cy = sn * cx1 + cs * cy1 + (p.y + q.y) / 2
                func ang(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double { atan2(ux * vy - uy * vx, ux * vx + uy * vy) }
                let t1 = ang(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
                var dt = ang((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
                if !sweep && dt > 0 { dt -= 2 * .pi } else if sweep && dt < 0 { dt += 2 * .pi }
                let steps = max(4, Int(abs(dt) / (.pi / 8)))
                let pts = (0...steps).map { j -> SIMD2<Double> in
                    let t = t1 + dt * Double(j) / Double(steps)
                    return SIMD2(cx + rx * cos(t) * cs - ry * sin(t) * sn, cy + rx * cos(t) * sn + ry * sin(t) * cs)
                }
                curve(pts)
                p = q; lastCtl = nil
            case "Z": if simd_length(p - start) > 1e-12 { line(p, start) }; p = start; lastCtl = nil
            default: i += 1
            }
            if !hasNum() && i < toks.count && toks[i].count == 1 && toks[i].first!.isLetter { continue }
            if !hasNum() { if i < toks.count, !(toks[i].first?.isLetter ?? false) { i += 1 } }
        }
    }
}
enum DrawingLength {
    static func metres(_ s: String) -> Double? {
        let t = s.trimmingCharacters(in: .whitespaces)
        for (u, k) in [("mm", 0.001), ("cm", 0.01), ("in", 0.0254), ("pt", 0.0254 / 72), ("px", 0.0254 / 96)] where t.hasSuffix(u) { return Double(t.dropLast(u.count)).map { $0 * k } }
        return Double(t).map { $0 * 0.0254 / 96 }
    }
}
