// Chimera Modeler (macOS): Fusion 360 Gallery designs read in, and the sketcher's test against them (asked for
// 2026-12-06: "is there a standard test set... we should probably use that as our test"; he OK'd the data the same day).
// The Fusion 360 Gallery reconstruction set (Willis et al., ACM TOG 2021; Autodesk AI Lab; licence: non-commercial research,
// no redistribution: the data stays local, outside the repo) is 8,625 real designs built only from sketches and extrudes.
// Each design's JSON (docs/reconstruction.md): a timeline of sketches and extrude features; a sketch has a transform
// (origin and axes) and PROFILES (closed regions: loops of Line3D, Arc3D, Circle3D, NurbsCurve3D, Ellipse3D, already
// trimmed, in the sketch's own plane); an extrude names profiles and has an operation (new body, join, cut, intersect), an
// extent (one side, symmetric with is_full_length, two sides; distance and taper in cm and radians). Units cm.
// The test (--fusion-test): each design rebuilt here as extrude parts in timeline order (the CSG tree folds them the way
// Fusion's booleans do), against Autodesk's own finished mesh of it (the design's .obj, baked by the app's mesh import);
// both measured by the GPU at 30,000 points in the design's box, and their overlap scored (IoU: 1 = the same solid).
import Foundation
import simd

enum FusionImport {
    struct Design { var parts: [Part]; var notes: [String] }
    private static func num(_ a: Any?) -> Double { (a as? NSNumber)?.doubleValue ?? 0 }
    private static func pt(_ a: Any?) -> SIMD3<Double> { let d = a as? [String: Any] ?? [:]; return SIMD3(num(d["x"]), num(d["y"]), num(d["z"])) }
    // a NURBS curve at parameter t (de Boor), rational if it has weights
    private static func nurbs(_ cp: [SIMD3<Double>], _ w: [Double], _ knots: [Double], _ p: Int, _ t: Double) -> SIMD3<Double> {
        let n = cp.count
        guard n > p, knots.count >= n + p + 1 else { return cp.first ?? .zero }
        var k = p
        while k < n - 1 && t >= knots[k + 1] { k += 1 }
        let ws = w.count == n ? w : [Double](repeating: 1, count: n)
        var d = (0...p).map { j -> SIMD4<Double> in let c = cp[j + k - p], ww = ws[j + k - p]; return SIMD4(c * ww, ww) }
        for r in 1...max(p, 1) where p >= 1 {
            for j in stride(from: p, through: r, by: -1) {
                let i = j + k - p, den = knots[i + p - r + 1] - knots[i]
                let a = den > 0 ? (t - knots[i]) / den : 0
                d[j] = (1 - a) * d[j - 1] + a * d[j]
            }
        }
        let h = d[p]
        return SIMD3(h.x, h.y, h.z) / max(h.w, 1e-12)
    }
    // one design's JSON into parts (metres), with notes on anything left out
    static func design(_ data: Data) -> Design {
        var notes: [String] = []
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let ents = root["entities"] as? [String: Any], let timeline = root["timeline"] as? [[String: Any]] else { return Design(parts: [], notes: ["not a design file"]) }
        let cm = 0.01
        var parts: [Part] = []
        let order = timeline.sorted { num($0["index"]) < num($1["index"]) }.compactMap { $0["entity"] as? String }
        for eid in order {
            guard let e = ents[eid] as? [String: Any], (e["type"] as? String) == "ExtrudeFeature" else { continue }
            // the profiles it extrudes, as one sketch (all in the same sketch's plane: Fusion extrudes one sketch's profiles)
            guard let refs = e["profiles"] as? [[String: Any]], let first = refs.first, let skId = first["sketch"] as? String,
                  let sk = ents[skId] as? [String: Any], let profs = sk["profiles"] as? [String: Any] else { notes.append("an extrude with no profile"); continue }
            var s = Sketch()
            s.units = "cm"
            for r in refs where (r["sketch"] as? String) == skId {
                guard let pid = r["profile"] as? String, let prof = profs[pid] as? [String: Any], let loops = prof["loops"] as? [[String: Any]] else { continue }
                for loop in loops {
                    for c in (loop["profile_curves"] as? [[String: Any]]) ?? [] {
                        let type = c["type"] as? String ?? ""
                        func P2(_ v: SIMD3<Double>) -> SIMD2<Double> { SIMD2(v.x, v.y) * cm }
                        switch type {
                        case "Line3D":
                            let a = s.join(P2(pt(c["start_point"])), tol: 2e-6), b = s.join(P2(pt(c["end_point"])), tol: 2e-6)
                            if a != b { s.addLine(a, b) }
                        case "Circle3D":
                            let o = P2(pt(c["center_point"])); s.addCircle(centre: s.addPoint(o.x, o.y), r: num(c["radius"]) * cm)
                        case "Arc3D":
                            // counter-clockwise about its normal: with the normal down the sketch's z, it runs the other way
                            let a = s.join(P2(pt(c["start_point"])), tol: 2e-6), b = s.join(P2(pt(c["end_point"])), tol: 2e-6), o = P2(pt(c["center_point"]))
                            let oc = s.addPoint(o.x, o.y)
                            if pt(c["normal"]).z >= 0 { s.addArc(centre: oc, start: a, end: b) } else { s.addArc(centre: oc, start: b, end: a) }
                        case "NurbsCurve3D", "Ellipse3D":
                            var pts: [SIMD2<Double>] = []
                            if type == "NurbsCurve3D" {
                                let cp = ((c["control_points"] as? [Any]) ?? []).map { pt($0) }, w = ((c["weights"] as? [Any]) ?? []).map(num)
                                let kn = ((c["knots"] as? [Any]) ?? []).map(num), deg = Int(num(c["degree"]))
                                guard let k0 = kn.first, let k1 = kn.last, cp.count > deg else { notes.append("a NURBS curve without its knots"); continue }
                                let n = max(24, cp.count * 6)
                                pts = (0...n).map { P2(nurbs(cp, w, kn, deg, k0 + (k1 - k0) * Double($0) / Double(n) * (1 - 1e-12))) }
                                pts[pts.count - 1] = P2(cp.last!)
                            } else {
                                let o = pt(c["center_point"]), ax = simd_normalize(pt(c["major_axis"])), ra = num(c["major_axis_radius"]), rb = num(c["minor_axis_radius"])
                                let ay = SIMD3(-ax.y, ax.x, 0)
                                pts = (0...48).map { k -> SIMD2<Double> in let t = 2 * Double.pi * Double(k) / 48; return P2(o + ax * ra * cos(t) + ay * rb * sin(t)) }
                            }
                            for k in 0..<(pts.count - 1) { let a = s.join(pts[k], tol: 2e-6), b = s.join(pts[k + 1], tol: 2e-6); if a != b { s.addLine(a, b) } }
                        default: notes.append("a \(type) left out")
                        }
                    }
                }
            }
            // where: the sketch's plane (origin, axes) in the design's frame
            let tr = sk["transform"] as? [String: Any] ?? [:]
            let o = pt(tr["origin"]) * cm, x = simd_normalize(pt(tr["x_axis"])), y = simd_normalize(pt(tr["y_axis"])), z = simd_normalize(pt(tr["z_axis"]))
            var p = Part(type: "extrude")
            p.profile = nil; p.sketch = s
            p.pos = [o.x, o.y, o.z]
            p.rot = eulerXYZ([[x.x, y.x, z.x], [x.y, y.y, z.y], [x.z, y.z, z.z]])
            p.blend = 0; p.round = 0
            p.op = ["CutFeatureOperation": "subtract", "IntersectFeatureOperation": "intersect"][e["operation"] as? String ?? ""] ?? "add"
            // how far: one side (negative: the other way), symmetric (is_full_length: the whole distance, else each way),
            // two sides; taper in radians, + narrowing as it goes out
            var ex = ExtrudeSpec()
            let e1 = e["extent_one"] as? [String: Any] ?? [:], d1 = num((e1["distance"] as? [String: Any])?["value"]) * cm
            let t1 = num((e1["taper_angle"] as? [String: Any])?["value"]) * 180 / .pi
            switch e["extent_type"] as? String ?? "" {
            case "SymmetricFeatureExtentType":
                ex.mode = "symmetric"; ex.d1 = max(abs(d1) * ((e1["is_full_length"] as? Bool ?? false) ? 1 : 2), 1e-5)
            case "TwoSidesFeatureExtentType":
                // side one ends at d1 along the normal, side two at d2 against it (a negative distance turns a side round)
                let e2 = e["extent_two"] as? [String: Any] ?? [:], d2 = num((e2["distance"] as? [String: Any])?["value"]) * cm
                let za = d1, zb = -d2
                ex.mode = "two"; ex.d1 = max(za, zb); ex.d2 = -min(za, zb)
            default:
                if d1 >= 0 { ex.mode = "one"; ex.d1 = max(d1, 1e-5) } else { ex.mode = "two"; ex.d1 = 0; ex.d2 = -d1 }
            }
            ex.taper = -t1   // Fusion's positive taper widens, ours narrows (settled on 200 designs: mean IoU 0.9939 this way, 0.9841 the other)
            if (e["start_extent"] as? [String: Any])?["type"] as? String == "OffsetStartDefinition" { notes.append("an offset start (not supported: taken from the sketch)") }
            p.extrude = ex
            p.name = (e["name"] as? String) ?? "Extrude"
            p.group = "Design"
            p.fitToSketch()
            parts.append(p)
        }
        return Design(parts: parts, notes: notes)
    }
}

// ------------------------------------------------------------------------------------------------ the reference solid
// Inside Autodesk's own mesh or not, exactly: rays from each point counted against the triangles (odd = inside), in three
// nearly axis-aligned directions, slightly tilted (so no ray runs along a shared edge), the majority deciding (the meshes
// are "not manifold": faces don't share vertices, so a ray through a seam could count oddly in one direction). Triangles
// are bucketed by where they lie across each ray direction, so a ray meets only its own neighbourhood. (The first version
// baked the mesh to a distance field at 256 cells: a 0.15 mm sliver 76 mm long fell between cells.)
enum ReferenceSolid {
    static func triangles(obj text: String, scale: Double) -> [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] {
        var v: [SIMD3<Double>] = [], tris: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = []
        for l in text.split(whereSeparator: { $0.isNewline }) {
            if l.hasPrefix("v ") {
                let c = l.split(separator: " ").dropFirst().compactMap { Double($0) }
                if c.count >= 3 { v.append(SIMD3(c[0], c[1], c[2]) * scale) }
            } else if l.hasPrefix("f ") {
                let idx = l.split(separator: " ").dropFirst().compactMap { Int($0.split(separator: "/").first ?? "") }.map { $0 < 0 ? v.count + $0 : $0 - 1 }
                guard idx.count >= 3, idx.allSatisfy({ $0 >= 0 && $0 < v.count }) else { continue }
                for k in 1..<(idx.count - 1) { tris.append((v[idx[0]], v[idx[k]], v[idx[k + 1]])) }
            }
        }
        return tris
    }
    static func inside(_ pts: [SIMD3<Double>], _ tris: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)]) -> [Bool] {
        guard !tris.isEmpty else { return pts.map { _ in false } }
        var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
        for t in tris { lo = simd_min(lo, simd_min(t.0, simd_min(t.1, t.2))); hi = simd_max(hi, simd_max(t.0, simd_max(t.1, t.2))) }
        let L = simd_length(hi - lo)
        let dirs = [SIMD3(1, 0.00131, 0.00077), SIMD3(0.00113, 1, 0.00191), SIMD3(0.00171, 0.00093, 1)].map { simd_normalize($0) }
        var votes = [Int](repeating: 0, count: pts.count)
        for (axis, d) in dirs.enumerated() {
            let (u, w) = axis == 0 ? (1, 2) : (axis == 1 ? (0, 2) : (0, 1))
            let G = 64, cu = max((hi[u] - lo[u]) / Double(G), 1e-12), cw = max((hi[w] - lo[w]) / Double(G), 1e-12), pad = 3e-3 * L
            var buckets = [[Int32]](repeating: [], count: G * G)
            for (k, t) in tris.enumerated() {
                let a0 = min(t.0[u], t.1[u], t.2[u]) - pad, a1 = max(t.0[u], t.1[u], t.2[u]) + pad
                let b0 = min(t.0[w], t.1[w], t.2[w]) - pad, b1 = max(t.0[w], t.1[w], t.2[w]) + pad
                let i0 = max(0, Int((a0 - lo[u]) / cu)), i1 = min(G - 1, Int((a1 - lo[u]) / cu))
                let j0 = max(0, Int((b0 - lo[w]) / cw)), j1 = min(G - 1, Int((b1 - lo[w]) / cw))
                if i0 > i1 || j0 > j1 { continue }
                for i in i0...i1 { for j in j0...j1 { buckets[i * G + j].append(Int32(k)) } }
            }
            votes.withUnsafeMutableBufferPointer { V in
                DispatchQueue.concurrentPerform(iterations: 8) { c in
                    for pi in stride(from: c, to: pts.count, by: 8) {
                        let o = pts[pi]
                        let i = Int((o[u] - lo[u]) / cu), j = Int((o[w] - lo[w]) / cw)
                        if i < 0 || j < 0 || i >= G || j >= G { continue }
                        var hits = 0
                        for k in buckets[i * G + j] {
                            let t = tris[Int(k)]
                            // Moller-Trumbore, the ray o + s d, s > 0
                            let e1 = t.1 - t.0, e2 = t.2 - t.0, pv = simd_cross(d, e2), det = simd_dot(e1, pv)
                            if abs(det) < 1e-18 { continue }
                            let inv = 1 / det, tv = o - t.0, a = simd_dot(tv, pv) * inv
                            if a < 0 || a > 1 { continue }
                            let qv = simd_cross(tv, e1), b = simd_dot(d, qv) * inv
                            if b < 0 || a + b > 1 { continue }
                            if simd_dot(e2, qv) * inv > 0 { hits += 1 }
                        }
                        if hits % 2 == 1 { V[pi] += 1 }
                    }
                }
            }
        }
        return votes.map { $0 >= 2 }
    }
}
