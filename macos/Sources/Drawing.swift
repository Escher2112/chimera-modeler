// Chimera Modeler (macOS): DRAWINGS FROM THE MODEL (docs/DRAWINGS-PLAN.md; asked for 2026-12-07: "could it create multi
// views of the drawing... populate the three standard views with those fillets and you could actually do them inside the
// drawing and modify it and it modifies the blobs accordingly"). Stage 0 and the core of stage 1: SECTIONS.
//
// A section is the model cut by a plane: the field (Renderer.sdfProbe, the renderer's own mapD, so it is what renders)
// measured on a grid over a rectangle of the plane, and its zero line traced by marching squares. It is exact up to the
// grid: the crossing on each grid edge is placed by linear interpolation, which on a smooth curve is off by about
// cell^2 x curvature / 8 (0.01 mm cells on a 3 mm fillet: 4 nanometres).
//
// Plane coordinates: a point (s, t) on the plane is origin + s u + t v; u and v are unit and at right angles. On the sheet
// u is to the right and v up, so the viewer looks along -(u x v).
//
//   "Chimera Modeler" --section scene.json out.svg [--plane xy|xz|zy] [--at metres] [--cell-mm 0.05] [--margin-mm 5]
//   "Chimera Modeler" --fillet-study        the blend styles' fillets measured on sections (stage 0 of the plan)
import Foundation
import simd

enum Drawing {
    struct Plane {
        var origin: SIMD3<Double>
        var u: SIMD3<Double>
        var v: SIMD3<Double>
        func at(_ p: SIMD2<Double>) -> SIMD3<Double> { origin + u * p.x + v * p.y }
        // the three standard planes through a point, as a drafter looks at them: front (x right, y up), top (x right, -z up:
        // seen from above, the front edge at the bottom), right side (-z right, y up: seen from the right)
        static func named(_ n: String, at o: SIMD3<Double> = .zero) -> Plane? {
            switch n {
            case "xy", "front": return Plane(origin: o, u: SIMD3(1, 0, 0), v: SIMD3(0, 1, 0))
            case "xz", "top": return Plane(origin: o, u: SIMD3(1, 0, 0), v: SIMD3(0, 0, -1))
            case "zy", "side", "right": return Plane(origin: o, u: SIMD3(0, 0, -1), v: SIMD3(0, 1, 0))
            default: return nil
            }
        }
    }

    // the field on a grid: point (i, j) at lo + (i, j) cell in plane coordinates, value values[j nx + i] (negative inside)
    struct Slice {
        var plane: Plane
        var lo: SIMD2<Double>
        var cell: Double
        var nx: Int, ny: Int
        var values: [Float]
        func point(_ i: Int, _ j: Int) -> SIMD2<Double> { lo + SIMD2(Double(i), Double(j)) * cell }
    }

    static func slice(_ plane: Plane, lo: SIMD2<Double>, hi: SIMD2<Double>, cell: Double, probe: ([SIMD3<Float>]) -> [Float]) -> Slice? {
        guard cell > 0, hi.x > lo.x, hi.y > lo.y else { return nil }
        let nx = Int(((hi.x - lo.x) / cell).rounded(.up)) + 1, ny = Int(((hi.y - lo.y) / cell).rounded(.up)) + 1
        guard nx >= 2, ny >= 2, nx * ny <= 64_000_000 else { return nil }
        var pts: [SIMD3<Float>] = []
        pts.reserveCapacity(nx * ny)
        for j in 0..<ny { for i in 0..<nx { pts.append(SIMD3<Float>(plane.at(lo + SIMD2(Double(i), Double(j)) * cell))) } }
        var v = probe(pts)
        guard v.count == pts.count else { return nil }
        // a value of exactly 0 (or within a thousandth of a cell of it) moved outside: a crossing then never sits on a grid
        // point, where the two edges through that point would each place one (as in PrintExport)
        let eps = Float(1e-3 * cell)
        for k in v.indices where abs(v[k]) < eps { v[k] = eps }
        return Slice(plane: plane, lo: lo, cell: cell, nx: nx, ny: ny, values: v)
    }

    // The zero line: marching squares, each crossing on a grid edge shared by the two cells on it (keyed by the edge), the
    // pieces joined into polylines; a polyline that comes back to its start is closed (its first point repeated at the end).
    static func contours(_ s: Slice) -> [[SIMD2<Double>]] {
        let nx = s.nx, ny = s.ny
        func val(_ i: Int, _ j: Int) -> Double { Double(s.values[j * nx + i]) }
        // edge keys: the horizontal edge from (i, j) to (i + 1, j) is 2 (j nx + i); the vertical one to (i, j + 1) is that + 1
        func hKey(_ i: Int, _ j: Int) -> Int { 2 * (j * nx + i) }
        func vKey(_ i: Int, _ j: Int) -> Int { 2 * (j * nx + i) + 1 }
        var point: [Int: SIMD2<Double>] = [:]
        func crossing(_ key: Int) -> SIMD2<Double> {
            if let p = point[key] { return p }
            let base = key / 2, i = base % nx, j = base / nx
            let (i2, j2) = key % 2 == 0 ? (i + 1, j) : (i, j + 1)
            let a = val(i, j), b = val(i2, j2)
            let t = a / (a - b)
            precondition(t >= 0 && t <= 1, "a crossing outside its edge")
            let p = s.point(i, j) + (s.point(i2, j2) - s.point(i, j)) * t
            point[key] = p
            return p
        }
        var segs: [(Int, Int)] = []
        for j in 0..<(ny - 1) {
            for i in 0..<(nx - 1) {
                let c0 = val(i, j) < 0, c1 = val(i + 1, j) < 0, c2 = val(i + 1, j + 1) < 0, c3 = val(i, j + 1) < 0
                let code = (c0 ? 1 : 0) | (c1 ? 2 : 0) | (c2 ? 4 : 0) | (c3 ? 8 : 0)
                if code == 0 || code == 15 { continue }
                let e0 = hKey(i, j), e1 = vKey(i + 1, j), e2 = hKey(i, j + 1), e3 = vKey(i, j)   // bottom, right, top, left
                let centreIn = (val(i, j) + val(i + 1, j) + val(i + 1, j + 1) + val(i, j + 1)) < 0
                switch code {
                case 1, 14: segs.append((e3, e0))
                case 2, 13: segs.append((e0, e1))
                case 3, 12: segs.append((e3, e1))
                case 4, 11: segs.append((e1, e2))
                case 6, 9: segs.append((e0, e2))
                case 7, 8: segs.append((e3, e2))
                case 5: if centreIn { segs.append((e0, e1)); segs.append((e2, e3)) } else { segs.append((e3, e0)); segs.append((e1, e2)) }
                case 10: if centreIn { segs.append((e3, e0)); segs.append((e1, e2)) } else { segs.append((e0, e1)); segs.append((e2, e3)) }
                default: break
                }
            }
        }
        // join: every edge key is used by at most two pieces (the two cells either side of it)
        var byKey: [Int: [Int]] = [:]
        for (n, sg) in segs.enumerated() { byKey[sg.0, default: []].append(n); byKey[sg.1, default: []].append(n) }
        var used = [Bool](repeating: false, count: segs.count)
        var out: [[SIMD2<Double>]] = []
        for start in segs.indices where !used[start] {
            used[start] = true
            var keys = [segs[start].0, segs[start].1]
            // walk forward from the last key, then backward from the first
            func extend(_ forward: Bool) {
                while true {
                    let end = forward ? keys.last! : keys.first!
                    guard let next = byKey[end]?.first(where: { !used[$0] }) else { return }
                    used[next] = true
                    let other = segs[next].0 == end ? segs[next].1 : segs[next].0
                    if forward { keys.append(other) } else { keys.insert(other, at: 0) }
                    if keys.first == keys.last { return }
                }
            }
            extend(true)
            if keys.first != keys.last { extend(false) }
            out.append(keys.map(crossing))
        }
        return out
    }

    // A circle through points by least squares: Kasa's algebraic fit (about the points' mean, in their own scale), then
    // Gauss-Newton on the true distances |p - c| - R. Returns the centre, the radius, the RMS and the largest distance off.
    static func fitCircle(_ pts: [SIMD2<Double>]) -> (centre: SIMD2<Double>, radius: Double, rms: Double, maxDev: Double)? {
        guard pts.count >= 3 else { return nil }
        let mean = pts.reduce(SIMD2<Double>.zero, +) / Double(pts.count)
        let scale = max(pts.map { simd_length($0 - mean) }.max() ?? 1, 1e-12)
        let q = pts.map { ($0 - mean) / scale }
        // x^2 + y^2 + D x + E y + F = 0: least squares in D, E, F
        var A = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3), b = [Double](repeating: 0, count: 3)
        for p in q {
            let row = [p.x, p.y, 1.0], rhs = -(p.x * p.x + p.y * p.y)
            for r in 0..<3 { b[r] += row[r] * rhs; for c in 0..<3 { A[r][c] += row[r] * row[c] } }
        }
        guard let x = solve3(A, b) else { return nil }
        var c = SIMD2(-x[0] / 2, -x[1] / 2)
        var R = (c.x * c.x + c.y * c.y - x[2]).squareRoot()
        guard R.isFinite, R > 0 else { return nil }
        for _ in 0..<20 {                                     // Gauss-Newton on (cx, cy, R)
            var JtJ = [[Double]](repeating: [Double](repeating: 0, count: 3), count: 3), Jtr = [Double](repeating: 0, count: 3)
            for p in q {
                let d = p - c, L = max(simd_length(d), 1e-15)
                let r = L - R, J = [-d.x / L, -d.y / L, -1.0]
                for a in 0..<3 { Jtr[a] += J[a] * r; for bb in 0..<3 { JtJ[a][bb] += J[a] * J[bb] } }
            }
            guard let step = solve3(JtJ, Jtr.map { -$0 }) else { break }
            c += SIMD2(step[0], step[1]); R += step[2]
            if abs(step[0]) + abs(step[1]) + abs(step[2]) < 1e-14 { break }
        }
        let devs = q.map { abs(simd_length($0 - c) - R) * scale }
        let rms = (devs.reduce(0) { $0 + $1 * $1 } / Double(devs.count)).squareRoot()
        return (c * scale + mean, R * scale, rms, devs.max() ?? 0)
    }
    private static func solve3(_ A0: [[Double]], _ b0: [Double]) -> [Double]? {
        var A = A0, b = b0
        for col in 0..<3 {
            guard let piv = (col..<3).max(by: { abs(A[$0][col]) < abs(A[$1][col]) }), abs(A[piv][col]) > 1e-300 else { return nil }
            A.swapAt(col, piv); b.swapAt(col, piv)
            for r in (col + 1)..<3 { let f = A[r][col] / A[col][col]; for c in col..<3 { A[r][c] -= f * A[col][c] }; b[r] -= f * b[col] }
        }
        var x = [Double](repeating: 0, count: 3)
        for r in stride(from: 2, through: 0, by: -1) { var s = b[r]; for c in (r + 1)..<3 { s -= A[r][c] * x[c] }; x[r] = s / A[r][r] }
        return x
    }

    // ------------------------------------------------------------ the fillet a blend makes, measured (stage 0)
    // A plate (80 x 10 x 50 mm, its top at y = 10 mm) with a cylinder boss (radius 15 mm, 60 mm long, its middle on the
    // plate's top: long enough that a leaning boss's side still rises well clear of the plate; at 24 mm long a 45-degree
    // lean ended the side below the plate's top and the study measured the wrong corner) in its middle,
    // joined with the given blend; sectioned through the boss's axis (the xy plane), where the boss's side (x = 15 mm) meets
    // the plate's top square. tilt: the boss leaned over by this many degrees about z (its side then meets the plate at
    // 90 - tilt degrees on the right).
    static let plateTop = 0.010, bossR = 0.015
    static func filletScene(style: String, k: Double, tilt: Double = 0) -> SceneDoc {
        var d = SceneDoc(); d.settings.floor = false; d.settings.water = false; d.lights = []
        var plate = Part(type: "box"); plate.name = "plate"; plate.size = [0.04, 0.005, 0.025]; plate.pos = [0, 0.005, 0]; plate.round = 0; plate.blend = 0
        var boss = Part(type: "cylinder"); boss.name = "boss"; boss.size = [bossR, 0.03, bossR]; boss.round = 0
        boss.pos = [0, plateTop, 0]; boss.rot = [0, 0, -tilt]; boss.style = style; boss.blend = k
        d.parts = [plate, boss]
        return d
    }
    // The fillet's outline on the right of the boss: the section's zero line in the corner zone (the corner at
    // (15 mm, 10 mm) when upright), the points strictly between where it leaves the boss's side and the plate's top.
    static func filletPoints(_ s: Slice, corner: SIMD2<Double>, reach: Double) -> [SIMD2<Double>] {
        contours(s).flatMap { $0 }.filter { p in
            let d = p - corner
            return d.x > 0.02 * reach && d.y > 0.02 * reach && d.x < 0.98 * reach && d.y < 0.98 * reach
        }
    }
}
