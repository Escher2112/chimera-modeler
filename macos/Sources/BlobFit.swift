// Chimera Modeler (macOS): Blob David, carved part by part from the reference (asked for 2026-12-06: "carved part away
// from the reference, the blob David... as accurate as possible... go, try it").
//
// The statue rebuilt from the modeler's own shapes: hundreds of ellipsoids blended with the "goop" style, fitted to the
// real scan (Scan the World's David, a mesh part in the scene) and grouped by anatomy (head, neck, torso, pelvis, each arm,
// hand, leg, foot, the stump, the base). It stays a model: every blob can be moved, resized, recoloured or deleted.
//
// Why goop: its blend is base-2 log-sum-exp, d = -k log2(sum 2^(-e_i / k)), which is exactly associative, so however the
// blobs are grouped the shape is that one formula (Shaders.metal smin2, t = 4), and the fit below optimises exactly what
// the renderer draws. The ellipsoid is the renderer's own (Quilez's bound k0 (k0 - 1) / k1, rows from rotationXYZ).
//
// The fit:
// 1. The scan as a distance field: the GPU measures the scene (only the scan in it) at ~350,000 points round the
//    statue (Renderer.sdfProbe), denser near the surface; surface points come from stepping onto it along the gradient.
// 2. Seeds: the inside points clustered (k-means++); each cluster an ellipsoid from its covariance (a solid ellipsoid's
//    variance along an axis is r^2 / 5).
// 3. Refinement: each blob in turn, a damped Gauss-Newton (Levenberg-Marquardt) step on its 9 numbers (centre, radii, turn)
//    against the points it reaches, the others held (their sum cached per point, so the blend is exact): the model's
//    distance should equal the scan's inside a band round the surface, stay outside where the scan is outside, inside
//    where it is inside.
// 4. Growth: where the scan's surface still pokes out of the model, new blobs seeded from the inside points there; refine
//    again; until the count is reached.
// 5. Anatomy: each blob named by where its centre sits in the statue's frame (height bands, sides).
// 6. The error, both ways: the model's distance at the scan's surface points, and the scan's at the model's.
import Foundation
import simd

struct Blob { var c: SIMD3<Double>; var r: SIMD3<Double>; var rot: SIMD3<Double> }

enum BlobFit {
    // ---------------------------------------------------------------- the blob's distance (the renderer's, exactly)
    @inline(__always) static func rows(_ rot: SIMD3<Double>) -> [[Double]] { rotationXYZ([rot.x, rot.y, rot.z]) }
    @inline(__always) static func dist(_ b: Blob, _ R: [[Double]], _ x: SIMD3<Double>) -> Double {
        let v = x - b.c
        // q = R^T v: the shader's rows are the columns of R
        let q = SIMD3(R[0][0] * v.x + R[1][0] * v.y + R[2][0] * v.z, R[0][1] * v.x + R[1][1] * v.y + R[2][1] * v.z, R[0][2] * v.x + R[1][2] * v.y + R[2][2] * v.z)
        let r = simd_max(b.r, SIMD3(repeating: 1e-4))
        let k0 = simd_length(q / r), k1 = simd_length(q / (r * r))
        return k1 < 1e-9 ? -min(r.x, r.y, r.z) : k0 * (k0 - 1) / k1
    }
    // ---------------------------------------------------------------- a small spatial index for the sample points
    struct Grid {
        let lo: SIMD3<Double>, cell: Double, n: SIMD3<Int>
        var cells: [[Int32]]
        init(_ pts: [SIMD3<Double>], cell: Double) {
            var mn = SIMD3<Double>(repeating: .infinity), mx = -mn
            for p in pts { mn = simd_min(mn, p); mx = simd_max(mx, p) }
            lo = mn; self.cell = cell
            n = SIMD3(Int((mx.x - mn.x) / cell) + 1, Int((mx.y - mn.y) / cell) + 1, Int((mx.z - mn.z) / cell) + 1)
            cells = [[Int32]](repeating: [], count: n.x * n.y * n.z)
            for (i, p) in pts.enumerated() { cells[index(p)].append(Int32(i)) }
        }
        func index(_ p: SIMD3<Double>) -> Int {
            let c = simd_clamp(SIMD3<Int>(Int((p.x - lo.x) / cell), Int((p.y - lo.y) / cell), Int((p.z - lo.z) / cell)), .zero, n &- 1)
            return (c.z * n.y + c.y) * n.x + c.x
        }
        func near(_ c: SIMD3<Double>, _ rad: Double) -> [Int32] {
            let a = simd_clamp(SIMD3<Int>(Int((c.x - rad - lo.x) / cell), Int((c.y - rad - lo.y) / cell), Int((c.z - rad - lo.z) / cell)), .zero, n &- 1)
            let b = simd_clamp(SIMD3<Int>(Int((c.x + rad - lo.x) / cell), Int((c.y + rad - lo.y) / cell), Int((c.z + rad - lo.z) / cell)), .zero, n &- 1)
            var out: [Int32] = []
            for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x { out += cells[(z * n.y + y) * n.x + x] } } }
            return out
        }
    }

    struct Report { var blobs: [Blob]; var labels: [String]; var meanIn: Double; var p95In: Double; var meanOut: Double; var p95Out: Double; var maxIn: Double; var log: [String] }

    // ---------------------------------------------------------------- the fit
    // scan: a renderer whose scene holds only the scan. box: the region to sample (min, max). k: the blend.
    static func fit(probe: ([SIMD3<Float>]) -> [Float], box: (SIMD3<Double>, SIMD3<Double>), count: Int, k: Double, log say: (String) -> Void) -> Report {
        var log: [String] = []
        func note(_ s: String) { log.append(s); say(s) }
        let T = 0.03                                          // the band round the surface where distances are matched (m)
        var rng = SplitMix(0xDA71D)
        let (lo, hi) = box, span = hi - lo
        note(String(format: "blob fit: k %.4f m, band %.3f m, box %.3f x %.3f x %.3f m, target %d blobs", k, T, span.x, span.y, span.z, count))
        // 1. samples: uniform, then a second helping near the surface
        var P: [SIMD3<Double>] = (0..<300_000).map { _ in lo + span * SIMD3(rng.uniform(), rng.uniform(), rng.uniform()) }
        var D = probe(P.map { SIMD3<Float>($0) }).map(Double.init)
        var extra: [SIMD3<Double>] = []
        for (p, d) in zip(P, D) where abs(d) < 0.05 { for _ in 0..<2 { extra.append(p + SIMD3(rng.uniform() - 0.5, rng.uniform() - 0.5, rng.uniform() - 0.5) * 0.02) } }
        if extra.count > 250_000 { extra = Array(extra.prefix(250_000)) }
        P += extra; D += probe(extra.map { SIMD3<Float>($0) }).map(Double.init)
        // surface points: near ones stepped onto the surface along the scan's gradient (twice)
        var S = P.enumerated().filter { abs(D[$0.offset]) < 0.02 }.map(\.element)
        if S.count > 60_000 { S = (0..<60_000).map { _ in S[Int(rng.uniform() * Double(S.count)) % S.count] } }
        for _ in 0..<2 {
            let h: Float = 0.0015
            var q: [SIMD3<Float>] = []
            for s in S { let f = SIMD3<Float>(s); q += [f, f + SIMD3(h, 0, 0), f - SIMD3(h, 0, 0), f + SIMD3(0, h, 0), f - SIMD3(0, h, 0), f + SIMD3(0, 0, h), f - SIMD3(0, 0, h)] }
            let v = probe(q)
            for i in S.indices {
                let b = 7 * i, g = SIMD3(Double(v[b + 1] - v[b + 2]), Double(v[b + 3] - v[b + 4]), Double(v[b + 5] - v[b + 6])) / (2 * Double(h))
                if simd_length(g) > 0.2 { S[i] -= simd_normalize(g) * Double(v[b]) }
            }
        }
        let Sd = probe(S.map { SIMD3<Float>($0) }).map(Double.init)
        S = zip(S, Sd).filter { abs($0.1) < 0.002 }.map(\.0)
        let inside = P.indices.filter { D[$0] < -0.004 }
        note("samples: \(P.count) round the statue (\(inside.count) inside), \(S.count) on its surface")
        // 2. seeds: k-means++ on the inside points
        func kmeans(_ ids: [Int], _ K: Int) -> [[Int]] {
            guard !ids.isEmpty, K > 0 else { return [] }
            var centres: [SIMD3<Double>] = [P[ids[Int(rng.uniform() * Double(ids.count)) % ids.count]]]
            var dmin = ids.map { simd_length_squared(P[$0] - centres[0]) }
            while centres.count < min(K, ids.count) {
                let tot = dmin.reduce(0, +); var t = rng.uniform() * tot, pick = 0
                for (j, d) in dmin.enumerated() { t -= d; if t <= 0 { pick = j; break } }
                centres.append(P[ids[pick]])
                for (j, i) in ids.enumerated() { dmin[j] = min(dmin[j], simd_length_squared(P[i] - centres.last!)) }
            }
            var groups = [[Int]](repeating: [], count: centres.count)
            for _ in 0..<12 {
                groups = [[Int]](repeating: [], count: centres.count)
                for i in ids { var b = 0, bd = Double.infinity; for (c, ce) in centres.enumerated() { let d = simd_length_squared(P[i] - ce); if d < bd { bd = d; b = c } }; groups[b].append(i) }
                for c in centres.indices where !groups[c].isEmpty { centres[c] = groups[c].reduce(SIMD3<Double>.zero) { $0 + P[$1] } / Double(groups[c].count) }
            }
            return groups.filter { $0.count >= 4 }
        }
        func blobFrom(_ g: [Int]) -> Blob {
            let m = g.reduce(SIMD3<Double>.zero) { $0 + P[$1] } / Double(g.count)
            var C = simd_double3x3(0)
            for i in g { let v = P[i] - m; C += simd_double3x3(columns: (v * v.x, v * v.y, v * v.z)) }
            C = C * (1 / Double(g.count))
            let (vals, vecs) = eigenSym(C)
            var R = [[Double]](repeating: [0, 0, 0], count: 3)        // rows; the columns are the axes
            for a in 0..<3 { for j in 0..<3 { R[j][a] = vecs[a][j] } }
            if simd_determinant(simd_double3x3(rows: R.map { SIMD3($0[0], $0[1], $0[2]) })) < 0 { for j in 0..<3 { R[j][2] = -R[j][2] } }
            let e = eulerXYZ(R)
            let r = SIMD3(vals.map { max(($0 * 5).squareRoot(), 0.004) }[0], max((vals[1] * 5).squareRoot(), 0.004), max((vals[2] * 5).squareRoot(), 0.004))
            var x = [m.x, m.y, m.z, r.x, r.y, r.z, e[0], e[1], e[2]]
            bound(&x)
            return Blob(c: SIMD3(x[0], x[1], x[2]), r: SIMD3(x[3], x[4], x[5]), rot: SIMD3(x[6], x[7], x[8]))
        }
        var blobs = kmeans(inside, max(count * 2 / 3, 8)).map(blobFrom)
        note("seeds: \(blobs.count) ellipsoids from the inside, clustered")
        // the model's blend, cached: S_i = sum 2^(-e_j / k) per sample point
        let grid = Grid(P, cell: 0.03)
        var sum = [Double](repeating: 0, count: P.count)
        func term(_ e: Double) -> Double { exp2(max(min(-e / k, 60), -60)) }
        func reach(_ b: Blob) -> Double { b.r.max() + 8 * k + T }
        func rebuildSums() {
            sum = [Double](repeating: 0, count: P.count)
            for b in blobs { let R = rows(b.rot); for i in grid.near(b.c, reach(b)) { sum[Int(i)] += term(dist(b, R, P[Int(i)])) } }
        }
        rebuildSums()
        func model(_ i: Int) -> Double { -k * log2(max(sum[i], 1e-300)) }
        // the residual a point gives, the model at f
        @inline(__always) func res(_ f: Double, _ t: Double) -> Double {
            if abs(t) < T { return f - t }
            if t >= T { return 0.5 * max(0, T - f) }
            return 0.5 * max(0, f + T)
        }
        // A blob's shape is held to what a sculptor's lump could be: each radius 2 mm to 25 cm, no more than 12x longer
        // than thin, its centre inside the statue's box. (Without these the solver found a loophole: a sheet 2 mm thick
        // and hundreds of metres wide, or a needle through the neck, barely changes the error near the statue; one swallowed
        // the camera.)
        func bound(_ x: inout [Double]) {
            for a in 0..<3 { x[a] = min(max(x[a], box.0[a]), box.1[a]) }
            for a in 3..<6 { x[a] = min(max(x[a], 0.002), 0.25) }
            let rmax = max(x[3], x[4], x[5])
            for a in 3..<6 { x[a] = max(x[a], rmax / 12) }
        }
        // 3. one blob refined against the points it reaches, the others held
        func refine(_ m: Int) {
            var b = blobs[m]
            let R0 = rows(b.rot)
            let ids = grid.near(b.c, reach(b)).map(Int.init)
            guard ids.count >= 12 else { return }
            let rest = ids.map { i in max(sum[i] - term(dist(b, R0, P[i])), 0) }
            let tgt = ids.map { D[$0] }
            func residuals(_ x: [Double]) -> [Double] {
                let bb = Blob(c: SIMD3(x[0], x[1], x[2]), r: simd_max(SIMD3(x[3], x[4], x[5]), SIMD3(repeating: 0.002)), rot: SIMD3(x[6], x[7], x[8]))
                let R = rows(bb.rot)
                var out = [Double](repeating: 0, count: ids.count)
                let chunks = max(1, min(10, ids.count / 256))
                out.withUnsafeMutableBufferPointer { o in
                    DispatchQueue.concurrentPerform(iterations: chunks) { c in
                        let a = ids.count * c / chunks, b = ids.count * (c + 1) / chunks
                        for j in a..<b { o[j] = res(-k * log2(max(rest[j] + term(dist(bb, R, P[ids[j]])), 1e-300)), tgt[j]) }
                    }
                }
                return out
            }
            var x = [b.c.x, b.c.y, b.c.z, b.r.x, b.r.y, b.r.z, b.rot.x, b.rot.y, b.rot.z]
            bound(&x)
            let steps = [1e-5, 1e-5, 1e-5, 1e-5, 1e-5, 1e-5, 0.02, 0.02, 0.02]
            var r0 = residuals(x), c0 = r0.reduce(0) { $0 + $1 * $1 }, lambda = 1e-3
            for _ in 0..<4 {
                var J = [[Double]](repeating: [Double](repeating: 0, count: 9), count: r0.count)
                for a in 0..<9 { var xa = x; xa[a] += steps[a]; let ra = residuals(xa); for j in r0.indices { J[j][a] = (ra[j] - r0[j]) / steps[a] } }
                var A = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 9), g = [Double](repeating: 0, count: 9)
                for j in r0.indices { let row = J[j]; for a in 0..<9 where row[a] != 0 { g[a] += row[a] * r0[j]; for c in a..<9 { A[a][c] += row[a] * row[c] } } }
                for a in 0..<9 { for c in 0..<a { A[a][c] = A[c][a] } }
                var improved = false
                for _ in 0..<6 {
                    var M = A
                    for a in 0..<9 { M[a][a] += lambda * (A[a][a] + 1e-12) + 1e-12 }
                    guard let d = solve9(M, g.map { -$0 }) else { lambda *= 10; continue }
                    var xn = zip(x, d).map { $0 + $1 }
                    bound(&xn)
                    let rn = residuals(xn), cn = rn.reduce(0) { $0 + $1 * $1 }
                    if cn < c0 { x = xn; r0 = rn; c0 = cn; lambda = max(lambda / 3, 1e-9); improved = true; break }
                    lambda *= 8
                }
                if !improved { break }
            }
            b = Blob(c: SIMD3(x[0], x[1], x[2]), r: SIMD3(x[3], x[4], x[5]), rot: SIMD3(x[6], x[7], x[8]))
            // the cached sums: the old blob out, the new one in (wherever either reaches)
            let R1 = rows(b.rot)
            let all = Set(ids).union(grid.near(b.c, reach(b)).map(Int.init))
            for i in all { sum[i] = max(sum[i] - term(dist(blobs[m], R0, P[i])), 0) + term(dist(b, R1, P[i])) }
            blobs[m] = b
        }
        func error() -> (Double, Double, Double) {
            // the model's distance at the scan's surface points (0 would be perfect)
            var e: [Double] = []
            let Rs = blobs.map { rows($0.rot) }
            let g2 = Grid(S, cell: 0.03)
            var s2 = [Double](repeating: 0, count: S.count)
            for (j, b) in blobs.enumerated() { for i in g2.near(b.c, reach(b)) { s2[Int(i)] += term(dist(b, Rs[j], S[Int(i)])) } }
            for i in S.indices { e.append(abs(-k * log2(max(s2[i], 1e-300)))) }
            e.sort()
            return (e.reduce(0, +) / Double(max(e.count, 1)), e[min(Int(Double(e.count) * 0.95), e.count - 1)], e.last ?? 0)
        }
        func pass(_ n: Int) { for _ in 0..<n { for m in blobs.indices.shuffled(using: &rng) { refine(m) }; rebuildSums() } }
        pass(4)
        var (mean, p95, mx) = error()
        note(String(format: "refined: %d blobs, surface error mean %.2f mm, 95%% under %.2f mm, worst %.1f mm", blobs.count, mean * 1000, p95 * 1000, mx * 1000))
        // 4. growth: where the scan's surface still pokes out, more blobs from the inside points there
        var round = 0
        while blobs.count < count && round < 12 {
            round += 1
            var missing = inside.filter { model($0) > -0.0015 }          // inside the scan, outside the model
            if missing.count < 20 { break }
            // the head and the hands (the far reaches either side) matter most to the eye: their misses count four times
            let H = box.1.y - box.0.y, cx = (box.0.x + box.1.x) / 2
            missing += missing.filter { (P[$0].y - box.0.y) / H > 0.84 || abs(P[$0].x - cx) > 0.13 * H }.flatMap { [$0, $0, $0] }
            let add = kmeans(missing, min(count - blobs.count, max(missing.count / 50, 4), 90)).map(blobFrom)
            if add.isEmpty { break }
            blobs += add
            rebuildSums()
            pass(3)
            (mean, p95, mx) = error()
            note(String(format: "grew: %d blobs (%d inside points were missed), surface error mean %.2f mm, 95%% under %.2f mm, worst %.1f mm", blobs.count, missing.count, mean * 1000, p95 * 1000, mx * 1000))
        }
        // strays: a blob lying wholly outside the scan (its centre farther out than its size) or too small to see
        let centreD = probe(blobs.map { SIMD3<Float>($0.c) }).map(Double.init)
        let before = blobs.count
        blobs = zip(blobs, centreD).filter { $0.1 < $0.0.r.max() * 0.8 && $0.0.r.max() > 0.0025 }.map(\.0)
        if blobs.count != before { note("pruned \(before - blobs.count) strays (outside the scan, or under 2.5 mm)"); rebuildSums() }
        pass(3)
        // spikes: a slender blob whose tip pokes out of the scan (a needle covers too little to move the averages): its six
        // tips (0.9 of each radius along each axis) measured against the scan; any more than 4 mm outside goes, and the
        // blobs round it refit
        for _ in 0..<2 {
            var tips: [SIMD3<Float>] = []
            for b in blobs {
                let R = rows(b.rot)
                for a in 0..<3 { let ax = SIMD3(R[0][a], R[1][a], R[2][a]) * b.r[a] * 0.9; tips += [SIMD3<Float>(b.c + ax), SIMD3<Float>(b.c - ax)] }
            }
            let td = probe(tips)
            let keep = blobs.indices.filter { j in (0..<6).allSatisfy { td[6 * j + $0] < 0.004 } }
            if keep.count == blobs.count { break }
            note("removed \(blobs.count - keep.count) spikes (a tip more than 4 mm outside the scan)")
            blobs = keep.map { blobs[$0] }
            rebuildSums()
            pass(2)
        }
        (mean, p95, mx) = error()
        // the other way: points on the model's surface (the inside/outside boundary of the samples), the scan's distance there
        var out: [Double] = []
        for i in P.indices where abs(model(i)) < 0.0015 { out.append(abs(D[i])) }
        out.sort()
        let meanOut = out.reduce(0, +) / Double(max(out.count, 1)), p95Out = out.isEmpty ? 0 : out[min(Int(Double(out.count) * 0.95), out.count - 1)]
        note(String(format: "final: %d blobs; the scan's surface to the model: mean %.2f mm, 95%% under %.2f mm, worst %.1f mm; the model's to the scan: mean %.2f mm, 95%% under %.2f mm",
                    blobs.count, mean * 1000, p95 * 1000, mx * 1000, meanOut * 1000, p95Out * 1000))
        return Report(blobs: blobs, labels: anatomy(blobs, box: box), meanIn: mean, p95In: p95, meanOut: meanOut, p95Out: p95Out, maxIn: mx, log: log)
    }

    // ---------------------------------------------------------------- anatomy
    // Each blob named by where its centre sits: height as a share of the statue (from the base up), sideways from the
    // torso's own centre line at that height. Bands from the figure's proportions (head about an eighth of the height).
    static func anatomy(_ blobs: [Blob], box: (SIMD3<Double>, SIMD3<Double>)) -> [String] {
        let (lo, hi) = box, H = hi.y - lo.y
        // the body's centre line: the median x and z of the blobs in each tenth of the height
        func h01(_ b: Blob) -> Double { (b.c.y - lo.y) / H }
        var mid: [SIMD2<Double>] = []
        for k in 0..<10 {
            let inBand = blobs.filter { let h = h01($0); return h >= Double(k) / 10 && h < Double(k + 1) / 10 }
            let xs = inBand.map(\.c.x).sorted(), zs = inBand.map(\.c.z).sorted()
            mid.append(xs.isEmpty ? SIMD2((lo.x + hi.x) / 2, (lo.z + hi.z) / 2) : SIMD2(xs[xs.count / 2], zs[zs.count / 2]))
        }
        let torsoHalf = 0.11 * H                                // shoulder half-width about 0.11 of the height
        return blobs.map { b in
            let h = h01(b), k = min(max(Int(h * 10), 0), 9), dx = b.c.x - mid[k].x   // a centre just outside the box: the end band
            let side = dx < 0 ? "right" : "left"                  // the statue faces -z in the scan: its right is -x
            if h < 0.07 { return "Base" }
            if h > 0.875 { return "Head" }
            if h > 0.83 { return abs(dx) < 0.06 * H ? "Neck" : "\(side.capitalized) arm" }
            if abs(dx) > torsoHalf && h > 0.36 {
                return h < 0.47 ? "\(side.capitalized) hand" : "\(side.capitalized) arm"
            }
            if h > 0.58 { return "Torso" }
            if h > 0.47 { return "Pelvis" }
            if h < 0.13 { return "\(side.capitalized) foot" }
            return "\(side.capitalized) leg"
        }
    }

    // ---------------------------------------------------------------- small linear algebra
    static func solve9(_ A: [[Double]], _ b: [Double]) -> [Double]? {
        let n = b.count
        var M = A, y = b
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<max(n, c + 1) where abs(M[r][c]) > abs(M[p][c]) { p = r }
            if abs(M[p][c]) < 1e-300 { return nil }
            if p != c { M.swapAt(p, c); y.swapAt(p, c) }
            for r in (c + 1)..<max(n, c + 1) { let f = M[r][c] / M[c][c]; if f != 0 { for k in c..<n { M[r][k] -= f * M[c][k] }; y[r] -= f * y[c] } }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) { var t = y[r]; for k in (r + 1)..<max(n, r + 1) { t -= M[r][k] * x[k] }; x[r] = t / M[r][r] }
        return x
    }
    // eigenvalues (largest first) and unit eigenvectors of a symmetric 3x3, by Jacobi rotations
    static func eigenSym(_ C: simd_double3x3) -> ([Double], [SIMD3<Double>]) {
        var a = [[C[0][0], C[1][0], C[2][0]], [C[0][1], C[1][1], C[2][1]], [C[0][2], C[1][2], C[2][2]]]
        var v = [[1.0, 0, 0], [0, 1.0, 0], [0, 0, 1.0]]
        for _ in 0..<50 {
            var p = 0, q = 1
            if abs(a[0][2]) > abs(a[p][q]) { p = 0; q = 2 }
            if abs(a[1][2]) > abs(a[p][q]) { p = 1; q = 2 }
            if abs(a[p][q]) < 1e-18 { break }
            let th = 0.5 * atan2(2 * a[p][q], a[q][q] - a[p][p]), c = cos(th), s = sin(th)
            for k in 0..<3 { let akp = a[k][p], akq = a[k][q]; a[k][p] = c * akp - s * akq; a[k][q] = s * akp + c * akq }
            for k in 0..<3 { let apk = a[p][k], aqk = a[q][k]; a[p][k] = c * apk - s * aqk; a[q][k] = s * apk + c * aqk }
            for k in 0..<3 { let vkp = v[k][p], vkq = v[k][q]; v[k][p] = c * vkp - s * vkq; v[k][q] = s * vkp + c * vkq }
        }
        let order = [0, 1, 2].sorted { a[$0][$0] > a[$1][$1] }
        return (order.map { max(a[$0][$0], 0) }, order.map { j in SIMD3(v[0][j], v[1][j], v[2][j]) })
    }
}
