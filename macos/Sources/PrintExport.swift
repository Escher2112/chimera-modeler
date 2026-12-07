// Chimera Modeler (macOS): EXPORT FOR PRINTING (2026-12-06; asked for 22:46: "could this be a methodology we use to create
// 3D printed things that are very nice and accurate and organic looking instead of faceted?").
//
//   "Chimera Modeler" --export-print scene.json out.stl --height-mm 150 [--cell-mm 0.1] [--hollow-mm 2]
//
// Slicers want triangles. The scene is a distance field, so the triangles can be made as fine as wanted, and they come out
// sealed: the field is measured by the GPU (Renderer.sdfProbe, the renderer's own mapD, so it is what renders) on a grid in
// 8x8x8-cell bricks, only the bricks near the surface in full (a coarse pass at every 8th point first: a brick is kept when
// it straddles the surface or its corner values say the surface may be within reach); each grid cube is split into 6
// tetrahedra sharing its main diagonal (the same split in every cube, so neighbouring cubes agree on their shared faces),
// and the surface crosses each tetrahedron as one or two triangles. A crossing vertex lives on a grid edge and is shared by
// every triangle that uses that edge (keyed by the edge's grid address), so the mesh is closed: every edge belongs to
// exactly two triangles. The check counts edges that belong to one (open, a hole) or more than two, and reports the volume
// (the divergence theorem) and the area. A grid value of exactly 0 is nudged outside, so no vertex sits on a grid point.
// Units: millimetres at the print height asked for (the model's height, its y extent, scaled to it).
// Hollow: the field max(d, -(d + t)) keeps a wall of thickness t inside the surface (the field is near a true distance close
// to the surface; the wall is t to within that).
import Foundation
import simd

enum PrintExport {
    // euler: vertices - edges + triangles; 2 for one closed surface with no handles, 2 - 2g with g handles (a torus 0)
    struct Result { var triangles: Int; var open: Int; var nonManifold: Int; var volumeMM3: Double; var areaMM2: Double; var bytes: Int; var cellMM: Double; var euler: Int }

    // probeAt(margin): the scene's field from a renderer whose part grid caps no distance below `margin` (as the bake:
    // the coarse pass decides where the surface is and must not be capped; the fine pass only needs the surface true)
    static func export(doc: SceneDoc, probeAt: (Double) -> ([SIMD3<Float>]) -> [Float], to url: URL, heightMM: Double, cellMM: Double, hollowMM: Double?,
                       log: (String) -> Void) -> Result? {
        // the box: every adding part's reach (as the bake)
        guard let (lo0, hi0) = GroupBaker.contentBox(doc) else { log("nothing to export"); return nil }
        let lo = SIMD3<Double>(lo0), hi = SIMD3<Double>(hi0)
        let modelH = hi.y - lo.y
        guard modelH > 0 else { return nil }
        let mmPerM = heightMM / modelH                       // print millimetres per model metre
        let h = cellMM / mmPerM                              // one cell, in model metres
        let wallM = hollowMM.map { $0 / mmPerM }
        let pad = 2 * h
        let origin = lo - pad
        let n = SIMD3<Int>(Int(((hi.x - lo.x + 2 * pad) / h).rounded(.up)) + 1, Int(((hi.y - lo.y + 2 * pad) / h).rounded(.up)) + 1, Int(((hi.z - lo.z + 2 * pad) / h).rounded(.up)) + 1)
        let B = SIMD3<Int>((n.x + 7) / 8, (n.y + 7) / 8, (n.z + 7) / 8)
        log(String(format: "export: %.1f mm tall, cells %.3f mm (%.4f mm in the model), grid %d x %d x %d, %d bricks", heightMM, cellMM, h * 1000, n.x, n.y, n.z, B.x * B.y * B.z))
        func field(_ v: [Float]) -> [Float] {
            guard let t = wallM else { return v }
            let tf = Float(t)
            return v.map { max($0, -($0 + tf)) }
        }
        func pt(_ i: Int, _ j: Int, _ k: Int) -> SIMD3<Float> { SIMD3<Float>(origin + SIMD3(Double(i), Double(j), Double(k)) * h) }
        // 1. coarse: every 8th point
        var cq: [SIMD3<Float>] = []
        let cn = B &+ 1
        cq.reserveCapacity(cn.x * cn.y * cn.z)
        for k in 0..<cn.z { for j in 0..<cn.y { for i in 0..<cn.x { cq.append(pt(i * 8, j * 8, k * 8)) } } }
        let reachW = 8 * h * 3.0.squareRoot() * 1.5
        let coarseProbe = probeAt(2 * reachW + (wallM ?? 0) + 0.005)
        let cv = field(coarseProbe(cq))
        guard cv.count == cq.count else { return nil }
        // 2. bricks near the surface: a sign change at the corners, or a corner close enough that the surface may be inside
        let reach = Float(8 * h * 3.0.squareRoot() * 1.5)
        var bricks: [SIMD3<Int>] = []
        for bk in 0..<B.z { for bj in 0..<B.y { for bi in 0..<B.x {
            var pos = false, neg = false, near = false
            for c in 0..<8 {
                let v = cv[((bk + (c >> 2 & 1)) * cn.y + (bj + (c >> 1 & 1))) * cn.x + (bi + (c & 1))]
                if v < 0 { neg = true } else { pos = true }
                if abs(v) < reach { near = true }
            }
            if (pos && neg) || near { bricks.append(SIMD3(bi, bj, bk)) }
        } } }
        log("export: \(bricks.count) bricks near the surface")
        // 3. every point of those bricks: 9 x 9 x 9 each (the shared faces measured twice, so every cube's corners are in its
        // own brick), point l = i + 9 (j + 9 k), in one flat array; a value of exactly 0 nudged outside
        guard n.x < (1 << 20), n.y < (1 << 20), n.z < (1 << 20) else { log("grid too large"); return nil }
        var vals = [Float](repeating: 1, count: bricks.count * 729)
        let probe = probeAt(max(0.01, 2 * h + (wallM ?? 0)))
        var b0 = 0
        while b0 < bricks.count {
            let b1 = min(bricks.count, b0 + 2048)
            var q: [SIMD3<Float>] = []
            q.reserveCapacity((b1 - b0) * 729)
            for b in bricks[b0..<b1] { for l in 0..<729 { q.append(pt(b.x * 8 + l % 9, b.y * 8 + (l / 9) % 9, b.z * 8 + l / 81)) } }
            let v = field(probe(q))
            guard v.count == q.count else { return nil }
            // a value within a thousandth of a cell of zero is moved that far outside: a crossing vertex then never lands on
            // (or a float's width from) a grid point, where two vertices would weld into one and leave a zero-length edge
            // (14 of them in the first sealed Dragon, found by welding the written file)
            let eps = Float(1e-3 * h)
            for m in 0..<v.count { vals[b0 * 729 + m] = abs(v[m]) < eps ? eps : v[m] }
            b0 = b1
        }
        // 4. marching tetrahedra: 6 tets round the main diagonal (0 -> 7) of every cube
        let corner: [SIMD3<Int>] = (0..<8).map { SIMD3($0 & 1, $0 >> 1 & 1, $0 >> 2 & 1) }
        let tets: [[Int]] = [[0, 1, 3, 7], [0, 3, 2, 7], [0, 2, 6, 7], [0, 6, 4, 7], [0, 4, 5, 7], [0, 5, 1, 7]]
        var verts: [SIMD3<Float>] = [], vIndex: [Int64: Int32] = [:], tris: [SIMD3<Int32>] = []
        // A crossing vertex on the grid edge between two grid points, shared through the edge's key. In this split every tet
        // edge joins corners a and b with b - a in {0,1}^3 (the six tets are chains from corner 0 to corner 7), so the edge
        // is its lower end (20 bits an axis) and one of 7 directions (3 bits): exact, no overflow, no collisions.
        func vertex(_ a: SIMD3<Int>, _ va: Float, _ b: SIMD3<Int>, _ vb: Float) -> Int32 {
            let ab = b &- a
            let (p, q2, vp, vq) = (ab.x >= 0 && ab.y >= 0 && ab.z >= 0) ? (a, b, va, vb) : (b, a, vb, va)
            let d = q2 &- p
            precondition(d.x >= 0 && d.y >= 0 && d.z >= 0 && d.x <= 1 && d.y <= 1 && d.z <= 1, "a tet edge that is not a unit step")
            let ek = ((Int64(p.x) | (Int64(p.y) << 20) | (Int64(p.z) << 40)) << 3) | Int64(d.x | (d.y << 1) | (d.z << 2))
            if let v = vIndex[ek] { return v }
            let t = vp / (vp - vq)
            let w = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z)) * (1 - t) + SIMD3<Float>(Float(q2.x), Float(q2.y), Float(q2.z)) * t
            verts.append(w)
            vIndex[ek] = Int32(verts.count - 1)
            return Int32(verts.count - 1)
        }
        for (bIdx, b) in bricks.enumerated() {
            for k in 0..<8 { for j in 0..<8 { for i in 0..<8 {
                let g = SIMD3(b.x * 8 + i, b.y * 8 + j, b.z * 8 + k)
                guard g.x + 1 < n.x, g.y + 1 < n.y, g.z + 1 < n.z else { continue }
                var cvv = [Float](repeating: 0, count: 8)
                for c in 0..<8 { let l = (i + corner[c].x) + 9 * ((j + corner[c].y) + 9 * (k + corner[c].z)); cvv[c] = vals[bIdx * 729 + l] }
                guard cvv.contains(where: { $0 < 0 }), cvv.contains(where: { $0 >= 0 }) else { continue }
                for t in tets {
                    let P = t.map { g &+ corner[$0] }, V = t.map { cvv[$0] }
                    let inside = (0..<4).filter { V[$0] < 0 }
                    if inside.isEmpty || inside.count == 4 { continue }
                    // the triangle(s) with their normal pointing out (toward positive values), fixed by the tet's own
                    // orientation below
                    var faces: [[Int32]] = []
                    if inside.count == 1 || inside.count == 3 {
                        let lone = inside.count == 1 ? inside[0] : (0..<4).first { V[$0] >= 0 }!
                        let others = (0..<4).filter { $0 != lone }
                        faces.append(others.map { vertex(P[lone], V[lone], P[$0], V[$0]) })
                    } else {
                        let a = inside[0], b2 = inside[1]
                        let o = (0..<4).filter { V[$0] >= 0 }
                        let c = o[0], d = o[1]
                        let ac = vertex(P[a], V[a], P[c], V[c]), ad = vertex(P[a], V[a], P[d], V[d])
                        let bc = vertex(P[b2], V[b2], P[c], V[c]), bd = vertex(P[b2], V[b2], P[d], V[d])
                        faces.append([ac, ad, bd]); faces.append([ac, bd, bc])
                    }
                    // orient each face outward: its normal should point from the inside corners' centre to the outside's
                    let inC = inside.reduce(SIMD3<Float>.zero) { $0 + SIMD3<Float>(P[$1]) } / Float(inside.count)
                    let outIdx = (0..<4).filter { V[$0] >= 0 }
                    let outC = outIdx.reduce(SIMD3<Float>.zero) { $0 + SIMD3<Float>(P[$1]) } / Float(outIdx.count)
                    // never drop one, even a zero-area sliver (a corner almost on a grid point): its edges are shared with its
                    // neighbours, and dropping it left 20 holes in the first Dragon export (2026-12-06)
                    for f in faces {
                        let a = verts[Int(f[0])], bb = verts[Int(f[1])], c = verts[Int(f[2])]
                        let nrm = simd_cross(bb - a, c - a)
                        tris.append(simd_dot(nrm, outC - inC) >= 0 ? SIMD3(f[0], f[1], f[2]) : SIMD3(f[0], f[2], f[1]))
                    }
                }
            } } }
        }
        // 5. the check: every edge used by exactly two triangles; volume and area
        var edgeUse: [Int64: Int32] = [:]
        edgeUse.reserveCapacity(tris.count * 3 / 2)
        for t in tris { for (a, b) in [(t.x, t.y), (t.y, t.z), (t.z, t.x)] { edgeUse[Int64(min(a, b)) << 32 | Int64(max(a, b)), default: 0] += 1 } }
        let open = edgeUse.values.filter { $0 == 1 }.count, over = edgeUse.values.filter { $0 > 2 }.count
        // grid coordinates -> millimetres: scaled by the surface's own height (the box above is the parts' reach, larger
        // than the surface: the first Dragon asked for 60 mm came out 51), its lowest point at 0
        var vlo = SIMD3<Float>(repeating: .infinity), vhi = -vlo
        for v in verts { vlo = simd_min(vlo, v); vhi = simd_max(vhi, v) }
        let surfH = Double(vhi.y - vlo.y) * h
        guard surfH > 0 else { return nil }
        let k = heightMM / surfH
        let base = SIMD3<Double>(vlo) * h + origin
        func mm(_ v: SIMD3<Float>) -> SIMD3<Double> { (SIMD3<Double>(v) * h + origin - base) * k }
        var vol = 0.0, area = 0.0
        for t in tris {
            let a = mm(verts[Int(t.x)]), b = mm(verts[Int(t.y)]), c = mm(verts[Int(t.z)])
            vol += simd_dot(a, simd_cross(b, c)) / 6
            area += simd_length(simd_cross(b - a, c - a)) / 2
        }
        // 6. binary STL, Y up as modelled; slicers take Z up, so (x, y, z) -> (x, -z, y), which keeps the winding
        var data = Data(count: 84 + 50 * tris.count)
        data.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!
            let header = Array("Chimera Modeler print export, millimetres, Z up".utf8)
            for (i, c) in header.prefix(80).enumerated() { base.storeBytes(of: c, toByteOffset: i, as: UInt8.self) }
            base.storeBytes(of: UInt32(tris.count).littleEndian, toByteOffset: 80, as: UInt32.self)
            func zup(_ p: SIMD3<Double>) -> SIMD3<Float> { SIMD3<Float>(Float(p.x), Float(-p.z), Float(p.y)) }
            for (m, t) in tris.enumerated() {
                let a = zup(mm(verts[Int(t.x)])), b = zup(mm(verts[Int(t.y)])), c = zup(mm(verts[Int(t.z)]))
                let nn = simd_normalize(simd_cross(b - a, c - a))
                var o = 84 + 50 * m
                for v in [nn, a, b, c] { for comp in [v.x, v.y, v.z] { base.storeBytes(of: comp.bitPattern.littleEndian, toByteOffset: o, as: UInt32.self); o += 4 } }
                base.storeBytes(of: UInt16(0), toByteOffset: o, as: UInt16.self)
            }
        }
        do { try data.write(to: url) } catch { log("couldn't write \(url.path): \(error.localizedDescription)"); return nil }
        return Result(triangles: tris.count, open: open, nonManifold: over, volumeMM3: vol, areaMM2: area, bytes: data.count, cellMM: h * k,
                      euler: verts.count - edgeUse.count + tris.count)
    }
}
