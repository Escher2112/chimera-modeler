// Chimera Modeler (macOS): CARVING a blob model down to the scan (2026-12-06; asked for 19:39: "you're going to have to go
// way farther, much smaller blobs... like 10,000 blobs"; 19:51: "keep evaluating and keep subdividing and keep increasing
// blobs until you get there... unless we're at parity almost with... the actual original... this whole technology kind
// of shits the bed").
//
// On top of a body (BlobFit's few hundred blobs), rounds at a falling scale s. Each round adds two groups to the statue:
//   Detail r:  small blobs, a goop union with blend kd, joined to the statue by goop (where the model is too THIN: the
//              scan's surface lies outside it)
//   Carving r: small blobs, a goop union with blend kc, SUBTRACTED from the statue by goop (where it is too FAT: the
//              grooves between the curls, the eyes, between the fingers)
// The renderer folds them in order (Shaders.metal smin2 type 4 and joinGroup). With B the statue so far:
//   U = -kd log2(2^(-B/kd) + SD),  SD = sum over the detail blobs of 2^(-e/kd)
//   M =  kc log2(2^(U/kc) + SC),   SC = sum over the carving blobs of 2^(-e/kc)
// (inside a group the first blob meets d = 1e9, so the union is exactly that sum; the add join is smin2(B, D), the
// subtract join -smin2(-U, C), both with the group's blend; blobs and groups share one k per group, so it is exact).
// B is measured by the GPU on the scene as written, so it is what renders. The round's blobs are fitted on the CPU with
// exactly these formulas; after the round the GPU measures the new scene and the two are compared (the stage check).
//
// The samples: a skin of points on the scan's surface, stepped onto it along its gradient, spaced 1.5 mm (0.7 mm at the
// head, hands and base), each with its normal; and points along each normal at the offsets below, where the scan is
// measured too. Near the surface the model must equal the scan's distance; farther out only be on the right side of it.
//
// A round's blobs: surface points where the model is off by more than tau (thin: the model's value there is above +tau;
// fat: below -tau), bucketed in cubes of side s; a cube with 3 or more becomes one blob, set just inside the surface
// (detail) or just outside it (carving), then refined (Levenberg-Marquardt on its 9 numbers, as BlobFit) against the
// points it reaches. Refining runs in parallel: blobs whose cells have one colour of a 2x2x2 pattern, the cells wider than
// twice any blob's reach, touch disjoint points.
import Foundation
import simd

enum BlobCarve {
    struct Layer { var s: Double; var kd: Double; var kc: Double; var detail: [Blob] = []; var carve: [Blob] = [] }
    static let offsets: [Float] = [-0.006, -0.0025, -0.001, -0.0004, 0, 0.0004, 0.001, 0.0025, 0.006]

    // ---------------------------------------------------------------- a grid over many points (cell -> its points)
    struct PGrid {
        let lo: SIMD3<Float>, cell: Float, n: SIMD3<Int>
        let start: [Int32], order: [Int32]
        init(_ p: [SIMD3<Float>], cell: Float) {
            var mn = SIMD3<Float>(repeating: .infinity), mx = -mn
            for q in p { mn = simd_min(mn, q); mx = simd_max(mx, q) }
            let dims = SIMD3(Int((mx.x - mn.x) / cell) + 1, Int((mx.y - mn.y) / cell) + 1, Int((mx.z - mn.z) / cell) + 1)
            let N = dims.x * dims.y * dims.z
            func ix(_ q: SIMD3<Float>) -> Int {
                let c = simd_clamp(SIMD3<Int>(Int((q.x - mn.x) / cell), Int((q.y - mn.y) / cell), Int((q.z - mn.z) / cell)), .zero, dims &- 1)
                return (c.z * dims.y + c.y) * dims.x + c.x
            }
            var count = [Int32](repeating: 0, count: N + 1)
            var ci = [Int32](repeating: 0, count: p.count)
            for (i, q) in p.enumerated() { let c = ix(q); ci[i] = Int32(c); count[c + 1] += 1 }
            for k in 0..<N { count[k + 1] += count[k] }
            var fill = count, ord = [Int32](repeating: 0, count: p.count)
            for i in p.indices { let c = Int(ci[i]); ord[Int(fill[c])] = Int32(i); fill[c] += 1 }
            lo = mn; self.cell = cell; n = dims; start = count; order = ord
        }
        func near(_ c: SIMD3<Double>, _ r: Double) -> [Int32] {
            let a = simd_clamp(SIMD3<Int>(Int((Float(c.x - r) - lo.x) / cell), Int((Float(c.y - r) - lo.y) / cell), Int((Float(c.z - r) - lo.z) / cell)), .zero, n &- 1)
            let b = simd_clamp(SIMD3<Int>(Int((Float(c.x + r) - lo.x) / cell), Int((Float(c.y + r) - lo.y) / cell), Int((Float(c.z + r) - lo.z) / cell)), .zero, n &- 1)
            var out: [Int32] = []
            for z in a.z...b.z { for y in a.y...b.y {
                let row = (z * n.y + y) * n.x
                let s = Int(start[row + a.x]), e = Int(start[row + b.x + 1])
                if e > s { out += order[s..<e] }
            } }
            return out
        }
    }

// onto the surface: three Newton steps along the scan's gradient; kept within 0.05 mm, with the unit normal there
    static func project(_ q: [SIMD3<Float>], probe: ([SIMD3<Float>]) -> [Float]) -> [(SIMD3<Float>, SIMD3<Float>)] {
        var out: [(SIMD3<Float>, SIMD3<Float>)] = []
        let h: Float = 0.0004
        var k0 = 0
        while k0 < q.count {
            let k1 = min(q.count, k0 + 250_000)
            var x = Array(q[k0..<k1]), nn = [SIMD3<Float>](repeating: .zero, count: k1 - k0)
            for _ in 0..<3 {
                var b: [SIMD3<Float>] = []; b.reserveCapacity(x.count * 7)
                for p in x { b += [p, p + SIMD3(h, 0, 0), p - SIMD3(h, 0, 0), p + SIMD3(0, h, 0), p - SIMD3(0, h, 0), p + SIMD3(0, 0, h), p - SIMD3(0, 0, h)] }
                let v = probe(b)
                guard v.count == b.count else { return out }
                for i in x.indices {
                    let o = 7 * i
                    let g = SIMD3(v[o + 1] - v[o + 2], v[o + 3] - v[o + 4], v[o + 5] - v[o + 6]) / (2 * h)
                    let L = simd_length(g)
                    if L > 0.3 { nn[i] = g / L; x[i] -= nn[i] * v[o] } else { nn[i] = .zero }
                }
            }
            let f = probe(x)
            for i in x.indices where f.count == x.count && abs(f[i]) < 0.00005 && nn[i] != .zero { out.append((x[i], nn[i])) }
            k0 = k1
        }
        return out
    }

    // the turn that lays a blob's third axis (its short one, for a pad) along n: rows of R whose columns are (t1, t2, n),
    // det +1, as BlobFit.dist reads them (q = R^T v). The self-test checks it on 1,000 normals.
    static func padRotation(_ n: SIMD3<Double>) -> SIMD3<Double> {
        let t1 = simd_normalize(simd_cross(n, abs(n.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0))), t2 = simd_cross(n, t1)
        let e3 = eulerXYZ([[t1.x, t2.x, n.x], [t1.y, t2.y, n.y], [t1.z, t2.z, n.z]])
        return SIMD3(e3[0], e3[1], e3[2])
    }

    // ---------------------------------------------------------------- the skin and the band
    struct Band { var p: [SIMD3<Float>] = []; var d: [Float] = []; var surf: [Int] = []; var nrm: [SIMD3<Float>] = [] }

    static func skin(probe: ([SIMD3<Float>]) -> [Float], box: (SIMD3<Double>, SIMD3<Double>), spacing: Float, fine: Float,
                     focus: (SIMD3<Float>) -> Bool, cap: Int, log: (String) -> Void) -> Band {
        var rng = SplitMix(0x5C1F)
        let lo = SIMD3<Float>(box.0), span = SIMD3<Float>(box.1 - box.0)
        func project(_ q: [SIMD3<Float>]) -> [(SIMD3<Float>, SIMD3<Float>)] { BlobCarve.project(q, probe: probe) }
        // one point per cube of the spacing (finer where the eye goes)
        var taken = Set<Int64>(), takenFine = Set<Int64>()
        func key(_ p: SIMD3<Float>, _ h: Float) -> Int64 {
            let q = (p - lo) / h
            let x = Int64(q.x.rounded(.down)) & 0x1FFFFF, y = Int64(q.y.rounded(.down)) & 0x1FFFFF, z = Int64(q.z.rounded(.down)) & 0x1FFFFF
            return x | (y << 21) | (z << 42)
        }
        var S: [SIMD3<Float>] = [], N: [SIMD3<Float>] = []
        func take(_ list: [(SIMD3<Float>, SIMD3<Float>)]) -> [Int] {
            var added: [Int] = []
            for (p, n) in list where S.count < cap {
                let f = focus(p)
                let k = key(p, f ? fine : spacing)
                if f { if takenFine.contains(k) { continue }; takenFine.insert(k) } else { if taken.contains(k) { continue }; taken.insert(k) }
                S.append(p); N.append(n); added.append(S.count - 1)
            }
            return added
        }
        let U = (0..<500_000).map { _ in lo + span * SIMD3(Float(rng.uniform()), Float(rng.uniform()), Float(rng.uniform())) }
        let du = probe(U)
        var fresh = take(project(zip(U, du).filter { abs($0.1) < 0.012 }.map(\.0)))
        log("skin: \(S.count) points from the first pass")
        // spread over the surface: each new point throws a few others across its tangent plane, which are stepped back on
        for pass in 0..<10 where !fresh.isEmpty && S.count < cap {
            var q: [SIMD3<Float>] = []
            q.reserveCapacity(fresh.count * 6)
            for i in fresh {
                let n = N[i], h = focus(S[i]) ? fine : spacing
                let a = simd_normalize(simd_cross(n, abs(n.x) < 0.9 ? SIMD3<Float>(1, 0, 0) : SIMD3<Float>(0, 1, 0))), b = simd_cross(n, a)
                for j in 0..<6 {
                    let ang = Float(j) * Float.pi / 3 + Float(rng.uniform()) * 0.8, rad = h * (1.1 + 0.8 * Float(rng.uniform()))
                    q.append(S[i] + (a * cos(ang) + b * sin(ang)) * rad)
                }
            }
            fresh = take(project(q))
            log("skin pass \(pass + 1): \(fresh.count) more, \(S.count) in all")
            if Double(fresh.count) < 0.01 * Double(S.count) { break }
        }
        // the band: every skin point and its offsets along the normal, the scan measured at each
        var B = Band()
        B.p.reserveCapacity(S.count * offsets.count)
        for i in S.indices { for t in offsets { if t == 0 { B.surf.append(B.p.count) }; B.p.append(S[i] + N[i] * t) } }
        B.nrm = N
        B.d = probe(B.p)
        return B
    }

    // ---------------------------------------------------------------- the model at a point, and its residual
    @inline(__always) static func term(_ e: Double, _ k: Double) -> Double { exp2(max(min(-e / k, 200), -200)) }
    @inline(__always) static func model(_ b: Double, _ sd: Double, _ sc: Double, _ kd: Double, _ kc: Double) -> Double {
        let a = -b / kd, l = sd > 0 ? log2(sd) : -4000
        let m1 = max(a, l)
        let u = -kd * (m1 + log2(exp2(a - m1) + exp2(l - m1)))
        let c = u / kc, l2 = sc > 0 ? log2(sc) : -4000
        let m2 = max(c, l2)
        return kc * (m2 + log2(exp2(c - m2) + exp2(l2 - m2)))
    }
    // near the surface the model must equal the scan's distance; farther out only lie on the right side of half of it
    @inline(__always) static func res(_ m: Double, _ d: Double) -> Double {
        let a = abs(d)
        if a <= 0.0012 { return m - d }
        if a <= 0.003 { return 0.4 * (m - d) }
        return d > 0 ? 0.5 * max(0, 0.5 * d - m) : 0.5 * max(0, m - 0.5 * d)
    }

    // ---------------------------------------------------------------- one round
    // B: the statue so far at every band point (from the GPU). Returns the round's layer.
    // cap: the most blobs this round may place (the worst-off cubes first: the error times how much surface it covers)
    // tau: the error a surface point must have to get a blob (default 0.12 s); scanProbe: the scan, to throw out specks
    static func round(band: Band, grid: PGrid, B: [Double], s: Double, cap: Int, tau tauIn: Double? = nil,
                      scanProbe: (([SIMD3<Float>]) -> [Float])? = nil,
                      densify: (([(SIMD3<Double>, SIMD3<Double>)]) -> (p: [SIMD3<Float>], d: [Float], b: [Double]))? = nil,
                      log: (String) -> Void) -> Layer {
        var L = Layer(s: s, kd: s / 4, kc: s / 4)
        let kd = L.kd, kc = L.kc
        let tau = tauIn ?? max(0.0001, 0.12 * s)
        let cube = 2 * s                                   // one seed per cube of 2 s (one per s placed 47,000 at 4 mm: 2026-12-06)
        // candidates: the model at the scan's surface points, bucketed in cubes of side s
        struct Acc { var p = SIMD3<Double>.zero; var n = SIMD3<Double>.zero; var e = 0.0; var count = 0 }
        var thin: [Int64: Acc] = [:], fat: [Int64: Acc] = [:]
        for (k, j) in band.surf.enumerated() {
            let e = B[j]
            guard abs(e) > tau else { continue }
            let p = SIMD3<Double>(band.p[j]), c = SIMD3<Int64>(Int64((p.x / cube).rounded(.down)), Int64((p.y / cube).rounded(.down)), Int64((p.z / cube).rounded(.down)))
            let key = (c.x & 0x1FFFFF) | ((c.y & 0x1FFFFF) << 21) | ((c.z & 0x1FFFFF) << 42)
            let n = SIMD3<Double>(band.nrm[k])
            if e > 0 { thin[key, default: Acc()].p += p; thin[key]!.n += n; thin[key]!.e += e; thin[key]!.count += 1 }
            else { fat[key, default: Acc()].p += p; fat[key]!.n += n; fat[key]!.e += -e; fat[key]!.count += 1 }
        }
        // A seed is a flat pad lying along the surface, not a ball: where the model is off by a tenth of a millimetre
        // over a patch, the fix is a thin even layer; a ball added there is a bump and a ball carved out is a pit, and from
        // a ball the fit settles for the compromise (Athene's faceted face came out like cobblestones, 2026-12-06). Its
        // short axis (third radius) lies along the normal; its flat side sits where the surface should be.
        func seed(_ a: Acc, inward: Bool) -> Blob? {
            guard a.count >= 4, simd_length(a.n) > 1e-6 else { return nil }
            let p = a.p / Double(a.count), n = simd_normalize(a.n), e = a.e / Double(a.count)
            let wide = min(max(0.9 * s, 0.35 * s), 1.4 * s), thin = min(max(0.3 * s, e + 0.15 * s), 0.9 * s)
            // inward (adding): its outer face at the true surface; outward (carving): its inner face there
            let c = inward ? p - n * thin : p + n * thin
            return Blob(c: c, r: SIMD3(wide, wide, thin), rot: padRotation(n))
        }
        // the worst first: the cube's mean error times its surface points
        let ranked = (thin.values.map { ($0, true) } + fat.values.map { ($0, false) }).filter { $0.0.count >= 4 }.sorted { $0.0.e > $1.0.e }
        let kept = ranked.prefix(cap)
        if ranked.count > cap { log("  \(ranked.count) cubes are off; the worst \(cap) get blobs this round") }
        L.detail = kept.filter { $0.1 }.compactMap { seed($0.0, inward: true) }
        L.carve = kept.filter { !$0.1 }.compactMap { seed($0.0, inward: false) }
        let seeds0 = (L.detail.map(\.c), L.carve.map(\.c))
        log(String(format: "round s %.2f mm (blend %.2f mm, off by more than %.2f mm): %d detail blobs, %d carving blobs to place", s * 1000, kd * 1000, tau * 1000, L.detail.count, L.carve.count))
        if L.detail.isEmpty && L.carve.isEmpty { return L }
        // a fine skin where this round's blobs go: the global samples are 0.9-1.8 mm apart, and a blob smaller than that
        // can dig a pit or raise a bump no sample sees (Athene's face came out pocked, 2026-12-06). The hook samples the
        // scan afresh round each seed cube, about a third of s apart, with layers along the normal in proportion to s.
        var pts = band.p, dist = band.d, base = B, grd = grid
        if let dz = densify {
            let ex = dz(kept.map { ($0.0.p / Double($0.0.count), simd_normalize($0.0.n)) })
            if !ex.p.isEmpty {
                pts += ex.p; dist += ex.d; base += ex.b
                grd = PGrid(pts, cell: grid.cell)
                log("  \(ex.p.count) more points in a fine skin round this round's seeds")
            }
        }
        // this round's sums at every band point
        var SD = [Double](repeating: 0, count: pts.count), SC = SD
        let maxR = 1.5 * s
        // how far from its seed a blob can matter: it may move s, grow to maxR, and its goop term fades over 8 k (2^-8).
        // Every blob gathers its points round its SEED out to this, so wherever the fit moves it, its sum stays whole.
        func reach(_ k: Double) -> Double { s + maxR + 8 * k + 0.0005 }
        for b in L.detail { let R = BlobFit.rows(b.rot); for i in grd.near(b.c, reach(kd)) { SD[Int(i)] += term(BlobFit.dist(b, R, SIMD3<Double>(pts[Int(i)])), kd) } }
        for b in L.carve { let R = BlobFit.rows(b.rot); for i in grd.near(b.c, reach(kc)) { SC[Int(i)] += term(BlobFit.dist(b, R, SIMD3<Double>(pts[Int(i)])), kc) } }
        // bounds: a round's blob stays near where it was put and about the round's size
        func bound(_ x: inout [Double], _ c0: SIMD3<Double>) {
            for a in 0..<3 { x[a] = min(max(x[a], c0[a] - s), c0[a] + s) }
            for a in 3..<6 { x[a] = min(max(x[a], 0.25 * s), maxR) }
            let rmax = max(x[3], x[4], x[5])
            for a in 3..<6 { x[a] = max(x[a], rmax / 8) }
        }
        // refine blob m of one kind against the points it reaches (its sum moved in place)
        func refine(_ blobs: UnsafeMutablePointer<Blob>, _ m: Int, _ c0: SIMD3<Double>, carve: Bool, _ sd: UnsafeMutablePointer<Double>, _ sc: UnsafeMutablePointer<Double>) {
            let k = carve ? kc : kd
            var b = blobs[m]
            let R0 = BlobFit.rows(b.rot)
            let ids = grd.near(c0, reach(k)).map(Int.init)
            guard ids.count >= 12 else { return }
            let own = ids.map { term(BlobFit.dist(b, R0, SIMD3<Double>(pts[$0])), k) }
            let rest = ids.indices.map { j in max((carve ? sc[ids[j]] : sd[ids[j]]) - own[j], 0) }
            // the fit looks at up to 1,500 of them: those nearest the surface first (the -0.4, 0, +0.4 mm layers), then
            // an even share of the rest; every one of them is updated afterwards
            var fit: [Int] = ids.indices.filter { abs(dist[ids[$0]]) < 0.0005 }
            let others = ids.indices.filter { abs(dist[ids[$0]]) >= 0.0005 }
            if fit.count > 1000 { fit = stride(from: 0, to: fit.count, by: (fit.count + 999) / 1000).map { fit[$0] } }
            let room = 1500 - fit.count
            if room > 0 && !others.isEmpty { fit += stride(from: 0, to: others.count, by: max(1, (others.count + room - 1) / room)).map { others[$0] } }
            func residuals(_ x: [Double]) -> [Double] {
                let bb = Blob(c: SIMD3(x[0], x[1], x[2]), r: SIMD3(x[3], x[4], x[5]), rot: SIMD3(x[6], x[7], x[8]))
                let R = BlobFit.rows(bb.rot)
                var out = [Double](repeating: 0, count: fit.count)
                for (o, j) in fit.enumerated() {
                    let i = ids[j]
                    let t = term(BlobFit.dist(bb, R, SIMD3<Double>(pts[i])), k)
                    let m = carve ? model(base[i], sd[i], rest[j] + t, kd, kc) : model(base[i], rest[j] + t, sc[i], kd, kc)
                    out[o] = res(m, Double(dist[i]))
                }
                return out
            }
            var x = [b.c.x, b.c.y, b.c.z, b.r.x, b.r.y, b.r.z, b.rot.x, b.rot.y, b.rot.z]
            bound(&x, c0)
            let st = [2e-6, 2e-6, 2e-6, 2e-6, 2e-6, 2e-6, 0.05, 0.05, 0.05]
            var r0 = residuals(x), c0v = r0.reduce(0) { $0 + $1 * $1 }, lambda = 1e-3
            for _ in 0..<3 {
                var J = [[Double]](repeating: [Double](repeating: 0, count: 9), count: r0.count)
                for a in 0..<9 { var xa = x; xa[a] += st[a]; let ra = residuals(xa); for j in r0.indices { J[j][a] = (ra[j] - r0[j]) / st[a] } }
                var A = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 9), g = [Double](repeating: 0, count: 9)
                for j in r0.indices { let row = J[j]; for a in 0..<9 where row[a] != 0 { g[a] += row[a] * r0[j]; for c in a..<9 { A[a][c] += row[a] * row[c] } } }
                for a in 0..<9 { for c in 0..<a { A[a][c] = A[c][a] } }
                var improved = false
                for _ in 0..<6 {
                    var M = A
                    for a in 0..<9 { M[a][a] += lambda * (A[a][a] + 1e-12) + 1e-14 }
                    guard let dx = BlobFit.solve9(M, g.map { -$0 }) else { lambda *= 10; continue }
                    var xn = zip(x, dx).map { $0 + $1 }
                    bound(&xn, c0)
                    let rn = residuals(xn), cn = rn.reduce(0) { $0 + $1 * $1 }
                    if cn < c0v { x = xn; r0 = rn; c0v = cn; lambda = max(lambda / 3, 1e-9); improved = true; break }
                    lambda *= 8
                }
                if !improved { break }
            }
            b = Blob(c: SIMD3(x[0], x[1], x[2]), r: SIMD3(x[3], x[4], x[5]), rot: SIMD3(x[6], x[7], x[8]))
            let R1 = BlobFit.rows(b.rot)
            for (j, i) in ids.enumerated() {               // the reach did not change: the old term out, the new in
                let t = term(BlobFit.dist(b, R1, SIMD3<Double>(pts[i])), k)
                if carve { sc[i] = rest[j] + t } else { sd[i] = rest[j] + t }
            }
            blobs[m] = b
        }
        // parallel passes: cells wider than twice the reach, 8 colours
        let cw = 2 * reach(max(kd, kc)) + 1e-4
        func pass() {
            var cells: [Int64: [(Bool, Int)]] = [:]
            func cellKey(_ c: SIMD3<Double>) -> (Int64, Int) {
                let q = SIMD3<Int64>(Int64((c.x / cw).rounded(.down)), Int64((c.y / cw).rounded(.down)), Int64((c.z / cw).rounded(.down)))
                return ((q.x & 0x1FFFFF) | ((q.y & 0x1FFFFF) << 21) | ((q.z & 0x1FFFFF) << 42), Int((q.x & 1) | ((q.y & 1) << 1) | ((q.z & 1) << 2)))
            }
            var colour: [Int64: Int] = [:]
            for (i, b) in L.detail.enumerated() { let (k, c) = cellKey(seeds0.0[i]); cells[k, default: []].append((false, i)); colour[k] = c; _ = b }
            for (i, b) in L.carve.enumerated() { let (k, c) = cellKey(seeds0.1[i]); cells[k, default: []].append((true, i)); colour[k] = c; _ = b }
            var det = L.detail, car = L.carve
            defer { L.detail = det; L.carve = car }
            det.withUnsafeMutableBufferPointer { dp in car.withUnsafeMutableBufferPointer { cp in
                SD.withUnsafeMutableBufferPointer { sdp in SC.withUnsafeMutableBufferPointer { scp in
                    for col in 0..<8 {
                        let list = cells.filter { colour[$0.key] == col }.map(\.value)
                        DispatchQueue.concurrentPerform(iterations: list.count) { li in
                            for (isCarve, i) in list[li] {
                                if isCarve { refine(cp.baseAddress!, i, seeds0.1[i], carve: true, sdp.baseAddress!, scp.baseAddress!) }
                                else { refine(dp.baseAddress!, i, seeds0.0[i], carve: false, sdp.baseAddress!, scp.baseAddress!) }
                            }
                        }
                    }
                } }
            } }
        }
        // the error at the surface with this round folded in (the CPU's model; the GPU checks it after)
        func surfaceError() -> (Double, Double) {
            var e = band.surf.map { abs(model(base[$0], SD[$0], SC[$0], kd, kc)) }
            e.sort()
            return (e.reduce(0, +) / Double(max(e.count, 1)), e[min(Int(Double(e.count) * 0.95), e.count - 1)])
        }
        for p in 0..<3 {
            pass()
            let (m, p95) = surfaceError()
            log(String(format: "  pass %d: surface error mean %.3f mm, 95%% under %.3f mm", p + 1, m * 1000, p95 * 1000))
        }
        // specks: an adding blob that ended up outside the scan (its centre out and most of its six tips out by over
        // 0.3 mm, or any tip out by over 1.5 mm) is a loose bead at the silhouette, where no band point watched it
        if let sp = scanProbe, !L.detail.isEmpty {
            var q: [SIMD3<Float>] = []
            for b in L.detail {
                q.append(SIMD3<Float>(b.c))
                let R = BlobFit.rows(b.rot)
                for a in 0..<3 { let ax = SIMD3(R[0][a], R[1][a], R[2][a]) * b.r[a] * 0.9; q += [SIMD3<Float>(b.c + ax), SIMD3<Float>(b.c - ax)] }
            }
            let v = sp(q)
            if v.count == q.count {
                let keep = L.detail.indices.filter { j in
                    let c = v[7 * j], tips = (1...6).map { v[7 * j + $0] }
                    let out = tips.filter { $0 > 0.0003 }.count
                    return !((c > 0 && out >= 4) || tips.contains { $0 > 0.0015 })
                }
                if keep.count < L.detail.count {
                    log("  removed \(L.detail.count - keep.count) loose adding blobs (specks outside the scan)")
                    L.detail = keep.map { L.detail[$0] }
                }
            }
        }
        return L
    }

    // the CPU's value of the statue with a layer folded in, at every band point (for the stage check against the GPU)
    static func cpuModel(band: Band, grid: PGrid, B: [Double], layer L: Layer) -> [Double] {
        var SD = [Double](repeating: 0, count: band.p.count), SC = SD
        let reachD = 1.5 * L.s + 8 * L.kd + 0.0005, reachC = 1.5 * L.s + 8 * L.kc + 0.0005      // from the blob's own centre
        for b in L.detail { let R = BlobFit.rows(b.rot); for i in grid.near(b.c, reachD) { SD[Int(i)] += term(BlobFit.dist(b, R, SIMD3<Double>(band.p[Int(i)])), L.kd) } }
        for b in L.carve { let R = BlobFit.rows(b.rot); for i in grid.near(b.c, reachC) { SC[Int(i)] += term(BlobFit.dist(b, R, SIMD3<Double>(band.p[Int(i)])), L.kc) } }
        return band.p.indices.map { model(B[$0], SD[$0], SC[$0], L.kd, L.kc) }
    }
}
