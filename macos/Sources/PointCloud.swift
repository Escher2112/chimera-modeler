// Chimera Modeler (macOS): POINT CLOUDS (2026-12-07; his "convert point clouds to blobby blobbies", Riven's proposal).
// A scan that is only points (no triangles) becomes a stored distance field exactly like a mesh bake (Mesh.swift layout,
// adaptive bricks), so everything downstream works on it unchanged: drawing it, the deviation overlay, cutting it, and
// fitting blobs to it (BlobFit reads any field), with no mesh in between.
//
// Reading: PLY with points only (text or binary little-endian; x y z, and nx ny nz when present), and text files of one
// point per line (.xyz .txt .csv .pts: x y z [nx ny nz], spaces or commas; a .pts count line is skipped).
// Cleaning: (1) stray points out: a point whose 8 nearest neighbours are on average farther than the median + 6 median
// deviations (robust: strays can't drag it), or 2.5 x the median, is dropped. (1b) A point floating off the surface its
// neighbours make (farther from the plane through its 12 nearest than 3x their own spread + half the spacing) is dropped. (2) Normals, when the file has none: the direction of least spread of the 12
// nearest points (PCA; 12 x (smoothing / 1.5)^2 of them, at most 64, when smoothing more). (3) Their sign: a minimum spanning tree over the 8-nearest graph, weighted 1 - |ni . nj| (Hoppe et
// al. 1992), so neighbours agree, each piece started from its point farthest from the middle, facing out.
// The field: near the surface, the implicit moving least squares distance (Kolluri 2005): f1(q) = sum w_i (q - p_i) . n_i /
// sum w_i, w_i = exp(-|q - p_i|^2 / h^2), over the points within 3h, averaged with the distance to the weighted mean plane
// (their curvature biases cancel: see near() below); h = 1.5 x the point spacing by default (it also irons
// out scanner noise smaller than h). Farther out, the distance to the nearest point, signed by its normal.
import Foundation
import Metal
import simd

enum PointCloud {
    static let extensions = ["xyz", "txt", "csv", "pts"]
    struct Cloud { var points: [SIMD3<Float>]; var normals: [SIMD3<Float>]? }

    // a points-only file: one of the text kinds, or a PLY whose faces are missing (or none)
    static func isCloud(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if extensions.contains(ext) { return true }
        guard ext == "ply", let fh = try? FileHandle(forReadingFrom: url), let head = try? fh.read(upToCount: 4096) else { return false }
        try? fh.close()
        let h = String(decoding: head, as: UTF8.self)
        guard let end = h.range(of: "end_header") else { return false }
        let lines = h[..<end.lowerBound].split(whereSeparator: { $0 == "\n" || $0 == "\r" })
        for l in lines { let w = l.split(separator: " "); if w.count > 2, w[0] == "element", w[1] == "face", (Int(w[2]) ?? 0) > 0 { return false } }
        return true
    }

    static func load(_ url: URL) throws -> Cloud {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw MeshError.unreadable(url.lastPathComponent) }
        let c = url.pathExtension.lowercased() == "ply" ? try ply(d) : text(d)
        guard c.points.count >= 50 else { throw MeshError.format("\(url.lastPathComponent) has \(c.points.count) points: too few to make a surface from") }
        return c
    }

    // one point per line; spaces, tabs or commas between the numbers
    static func text(_ d: Data) -> Cloud {
        var pts: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = []
        var withNormals = true
        d.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var vals = [Double](repeating: 0, count: 8)
            var i = 0
            let n = raw.count
            while i < n {
                var k = 0
                // the numbers on this line
                while i < n && raw[i] != 10 && raw[i] != 13 {
                    let c = raw[i]
                    if (c >= 48 && c <= 57) || c == 45 || c == 43 || c == 46 {
                        var j = i
                        while j < n, raw[j] != 32, raw[j] != 9, raw[j] != 44, raw[j] != 10, raw[j] != 13, raw[j] != 59 { j += 1 }
                        if k < 8, let v = Double(String(decoding: UnsafeRawBufferPointer(rebasing: raw[i..<j]), as: UTF8.self)) { vals[k] = v; k += 1 }
                        i = j
                    } else { i += 1 }
                }
                while i < n && (raw[i] == 10 || raw[i] == 13) { i += 1 }
                if k >= 3 {
                    pts.append(SIMD3(Float(vals[0]), Float(vals[1]), Float(vals[2])))
                    if k >= 6 { nrm.append(SIMD3(Float(vals[3]), Float(vals[4]), Float(vals[5]))) } else { withNormals = false }
                }
            }
        }
        // a .pts count line (one number) never reaches here (k < 3); a normal column that is all zero is no normal
        let usable = withNormals && nrm.count == pts.count && nrm.contains { simd_length_squared($0) > 0.25 }
        return Cloud(points: pts, normals: usable ? nrm.map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 } : nil)
    }

    static func ply(_ d: Data) throws -> Cloud {
        guard let headEnd = d.range(of: Data("end_header".utf8)) else { throw MeshError.format("This PLY file has no header") }
        var o = headEnd.upperBound
        while o < d.count && d[o] != 10 { o += 1 }
        o += 1
        let header = String(decoding: d[d.startIndex..<headEnd.lowerBound], as: UTF8.self)
        var format = "", count = 0, props: [(String, String)] = [], inVertex = false, vertexFirst = true, seenOther = false
        for line in header.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let w = line.split(separator: " ").map(String.init)
            guard let k = w.first else { continue }
            if k == "format", w.count > 1 { format = w[1] }
            if k == "element", w.count > 2 {
                inVertex = w[1] == "vertex"
                if inVertex { count = Int(w[2]) ?? 0; if seenOther { vertexFirst = false } } else { seenOther = true }
            }
            if k == "property", inVertex, w.count > 2, w[1] != "list" { props.append((w[1], w[2])) }
        }
        guard vertexFirst else { throw MeshError.format("This PLY file lists something before its points") }
        let sizes: [String: Int] = ["char": 1, "int8": 1, "uchar": 1, "uint8": 1, "short": 2, "int16": 2, "ushort": 2, "uint16": 2,
                                    "int": 4, "int32": 4, "uint": 4, "uint32": 4, "float": 4, "float32": 4, "double": 8, "float64": 8]
        func at(_ name: String) -> Int? { props.firstIndex { $0.1 == name } }
        guard let xi = at("x"), let yi = at("y"), let zi = at("z") else { throw MeshError.format("This PLY file's points have no x, y, z") }
        let ni = [at("nx"), at("ny"), at("nz")]
        let hasN = ni.allSatisfy { $0 != nil }
        var pts: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = []
        pts.reserveCapacity(count); if hasN { nrm.reserveCapacity(count) }
        if format == "ascii" {
            let body = String(decoding: d[o...], as: UTF8.self)
            var left = count
            for line in body.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
                guard left > 0 else { break }
                let v = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).compactMap { Double($0) }
                guard v.count >= props.count else { continue }
                pts.append(SIMD3(Float(v[xi]), Float(v[yi]), Float(v[zi])))
                if hasN { nrm.append(SIMD3(Float(v[ni[0]!]), Float(v[ni[1]!]), Float(v[ni[2]!]))) }
                left -= 1
            }
        } else {
            guard format == "binary_little_endian" else { throw MeshError.format("Chimera reads text and little-endian PLY files (this one is \(format))") }
            var offs: [Int] = [], stride = 0
            for (t, _) in props { guard let n = sizes[t] else { throw MeshError.format("Unknown PLY type \(t)") }; offs.append(stride); stride += n }
            guard o + stride * count <= d.count else { throw MeshError.format("This PLY file ends early") }
            d.withUnsafeBytes { raw in
                func val(_ b: Int, _ k: Int) -> Float {
                    let at = b + offs[k]
                    switch props[k].0 {
                    case "double", "float64": return Float(raw.loadUnaligned(fromByteOffset: at, as: Double.self))
                    case "float", "float32": return raw.loadUnaligned(fromByteOffset: at, as: Float.self)
                    case "int", "int32": return Float(raw.loadUnaligned(fromByteOffset: at, as: Int32.self))
                    case "uint", "uint32": return Float(raw.loadUnaligned(fromByteOffset: at, as: UInt32.self))
                    case "short", "int16": return Float(raw.loadUnaligned(fromByteOffset: at, as: Int16.self))
                    case "ushort", "uint16": return Float(raw.loadUnaligned(fromByteOffset: at, as: UInt16.self))
                    case "char", "int8": return Float(raw.load(fromByteOffset: at, as: Int8.self))
                    default: return Float(raw.load(fromByteOffset: at, as: UInt8.self))
                    }
                }
                for i in 0..<count {
                    let b = o + i * stride
                    pts.append(SIMD3(val(b, xi), val(b, yi), val(b, zi)))
                    if hasN { nrm.append(SIMD3(val(b, ni[0]!), val(b, ni[1]!), val(b, ni[2]!))) }
                }
            }
        }
        let usable = hasN && nrm.contains { simd_length_squared($0) > 0.25 }
        return Cloud(points: pts, normals: usable ? nrm.map { simd_length_squared($0) > 0 ? simd_normalize($0) : $0 } : nil)
    }
}

// ------------------------------------------------------------------------------------------------ a k-d tree
// Balanced, implicit: the points' indices ordered so each range [lo, hi) splits at its middle along the axis it spreads most.
final class KDTree {
    let p: [SIMD3<Float>]
    private(set) var idx: [Int32]
    private var axis: [UInt8]
    init(_ pts: [SIMD3<Float>]) {
        p = pts
        idx = (0..<Int32(pts.count)).map { $0 }
        axis = [UInt8](repeating: 0, count: pts.count)
        var stack: [(Int, Int)] = [(0, pts.count)]
        while let (lo, hi) = stack.popLast() {
            guard hi - lo > 1 else { continue }
            var a = SIMD3<Float>(repeating: .infinity), b = -a
            for i in lo..<hi { let q = p[Int(idx[i])]; a = simd_min(a, q); b = simd_max(b, q) }
            let e = b - a, ax = e.x >= e.y && e.x >= e.z ? 0 : (e.y >= e.z ? 1 : 2)
            let mid = (lo + hi) / 2
            select(lo, hi, mid, ax)
            axis[mid] = UInt8(ax)
            stack.append((lo, mid)); stack.append((mid + 1, hi))
        }
    }
    // quickselect: idx[k] becomes the point that sorts k-th along axis ax within [lo, hi)
    private func select(_ lo0: Int, _ hi0: Int, _ k: Int, _ ax: Int) {
        var lo = lo0, hi = hi0 - 1
        while lo < hi {
            let m = (lo + hi) / 2
            let pv = p[Int(idx[m])][ax]
            var i = lo, j = hi
            while i <= j {
                while p[Int(idx[i])][ax] < pv { i += 1 }
                while p[Int(idx[j])][ax] > pv { j -= 1 }
                if i <= j { idx.swapAt(i, j); i += 1; j -= 1 }
            }
            if k <= j { hi = j } else if k >= i { lo = i } else { return }
        }
    }
    // the nearest point: (index, squared distance). Each range on the stack carries how far q is from its region (rd, the
    // squared distance, and the offset along each axis), so a range wholly farther than the best so far is skipped when it
    // comes off the stack (Arya & Mount's incremental distance; 12-07). Before, only the one splitting plane was tested,
    // and a query far from the cloud (most of a coarse grid) walked nearly the whole tree: the bunny's coarse grid took 12 s.
    // Same answer as before, ties included: a range is skipped only when nothing in it can be strictly nearer.
    // hint: a point likely near q (the previous query's answer, walking a row of a grid): its distance bounds the search
    // from the start. The answer is the same with or without it, bar which of two equally near points is named.
    func nearest(_ q: SIMD3<Float>, hint: Int = -1) -> (Int, Float) {
        var best = -1, bd = Float.infinity
        if hint >= 0 && hint < p.count { best = hint; bd = simd_distance_squared(q, p[hint]) * (1 + 1e-6) + 1e-30 }
        var stack: [(Int, Int, Float, SIMD3<Float>)] = [(0, p.count, 0, .zero)]
        stack.reserveCapacity(64)
        while let (lo, hi, rd, off) = stack.popLast() {
            guard hi > lo, rd < bd else { continue }
            let mid = (lo + hi) / 2, i = Int(idx[mid]), d2 = simd_distance_squared(q, p[i])
            if d2 < bd { bd = d2; best = i }
            let ax = Int(axis[mid]), diff = q[ax] - p[i][ax]
            let (near, far) = diff < 0 ? ((lo, mid), (mid + 1, hi)) : ((mid + 1, hi), (lo, mid))
            // the far side's region begins at the splitting plane: along this axis q is |diff| from it (never less than
            // from the whole range, whose edge on that side is farther still)
            var o2 = off; o2[ax] = diff
            let rd2 = rd - off[ax] * off[ax] + diff * diff
            if rd2 < bd { stack.append((far.0, far.1, rd2, o2)) }
            stack.append((near.0, near.1, rd, off))
        }
        return (best, bd)
    }
    // every point within r: body(index, squared distance)
    func within(_ q: SIMD3<Float>, _ r: Float, _ body: (Int, Float) -> Void) {
        let r2 = r * r
        var stack: [(Int, Int)] = [(0, p.count)]
        stack.reserveCapacity(64)
        while let (lo, hi) = stack.popLast() {
            guard hi > lo else { continue }
            let mid = (lo + hi) / 2, i = Int(idx[mid]), d2 = simd_distance_squared(q, p[i])
            if d2 <= r2 { body(i, d2) }
            let ax = Int(axis[mid]), diff = q[ax] - p[i][ax]
            if diff <= r { stack.append((lo, mid)) }
            if diff >= -r { stack.append((mid + 1, hi)) }
        }
    }
    // the k nearest (not counting the point itself when q is one of them: pass its index as skip)
    func knn(_ q: SIMD3<Float>, _ k: Int, skip: Int = -1) -> [(Int, Float)] {
        var out: [(Int, Float)] = []
        out.reserveCapacity(k + 1)
        var worst = Float.infinity
        var stack: [(Int, Int)] = [(0, p.count)]
        stack.reserveCapacity(64)
        while let (lo, hi) = stack.popLast() {
            guard hi > lo else { continue }
            let mid = (lo + hi) / 2, i = Int(idx[mid]), d2 = simd_distance_squared(q, p[i])
            if i != skip && (out.count < k || d2 < worst) {
                let at = out.firstIndex { $0.1 > d2 } ?? out.count
                out.insert((i, d2), at: at)
                if out.count > k { out.removeLast() }
                if out.count == k { worst = out[k - 1].1 }
            }
            let ax = Int(axis[mid]), diff = q[ax] - p[i][ax]
            let (near, far) = diff < 0 ? ((lo, mid), (mid + 1, hi)) : ((mid + 1, hi), (lo, mid))
            if out.count < k || diff * diff < worst { stack.append(far) }
            stack.append(near)
        }
        return out
    }
}

// ------------------------------------------------------------------------------------------------ cleaning
enum CloudClean {
    struct Report { var kept = 0; var dropped = 0; var spacing: Float = 0; var normalsMade = false }

    // the typical distance from a point to its nearest neighbour (median over a sample)
    static func spacing(_ t: KDTree, sample: Int = 4000) -> Float {
        let n = t.p.count, step = max(1, n / sample)
        var d: [Float] = []
        for i in stride(from: 0, to: n, by: step) { if let f = t.knn(t.p[i], 1, skip: i).first { d.append(f.1.squareRoot()) } }
        d.sort()
        return d.isEmpty ? 0 : d[d.count / 2]
    }

    // strays out, normals made and turned the same way; the cloud comes back cleaned
    // normalK: how many neighbours a normal is fitted to (more when the surface is smoothed more: a normal tilted by noise,
    // carried over a wider smoothing reach, moved the surface; 12-07)
    static func clean(_ c: PointCloud.Cloud, normalK: Int = 12, log: ((String) -> Void)? = nil) -> (PointCloud.Cloud, Report) {
        var rep = Report()
        // 1. strays: mean distance to the 8 nearest, against the whole cloud's mean and spread
        let t0 = KDTree(c.points)
        let n0 = c.points.count
        var md = [Float](repeating: 0, count: n0)
        md.withUnsafeMutableBufferPointer { m in
            DispatchQueue.concurrentPerform(iterations: (n0 + 8191) / 8192) { ch in
                for i in (ch * 8192)..<min(n0, (ch + 1) * 8192) {
                    let nb = t0.knn(c.points[i], 8, skip: i)
                    m[i] = nb.isEmpty ? .infinity : nb.reduce(0) { $0 + $1.1.squareRoot() } / Float(nb.count)
                }
            }
        }
        // robust: the median and the median deviation (strays can't drag them, as they dragged a mean and spread: 81 of 1,200
        // strays got through that way in the self-test); a point is a stray past 6 deviations, or past 2.5 x the median
        let finite = md.filter { $0.isFinite }.sorted()
        let med = finite.isEmpty ? 0 : finite[finite.count / 2]
        let dev = finite.map { abs($0 - med) }.sorted()
        let mad = dev.isEmpty ? 0 : dev[dev.count / 2] * 1.4826
        let cut = max(med + 6 * mad, 2.5 * med)
        var p1: [SIMD3<Float>] = [], n1: [SIMD3<Float>] = []
        for i in 0..<n0 where md[i] <= cut { p1.append(c.points[i]); if let cn = c.normals { n1.append(cn[i]) } }
        // (1b) points floating off the surface ("flying pixels"): the plane through a point's 12 nearest (without it), and
        // its distance from that plane against how far the 12 themselves sit from it (3x their spread + half the spacing).
        // A stray hovering 5 mm over a scan has neighbours, so (1) keeps it, and the surface bulged up through it (12-07).
        // At an edge or a corner the plane fits loosely, so the allowance grows there by itself.
        let t1 = KDTree(p1)
        let sp1 = spacing(t1)
        var off = [Bool](repeating: false, count: p1.count)
        off.withUnsafeMutableBufferPointer { ob in
            DispatchQueue.concurrentPerform(iterations: (p1.count + 8191) / 8192) { ch in
                for i in (ch * 8192)..<min(p1.count, (ch + 1) * 8192) {
                    let k = t1.knn(p1[i], 12, skip: i)
                    guard k.count >= 6 else { ob[i] = true; continue }
                    var c = SIMD3<Float>.zero; for (j, _) in k { c += p1[j] }; c /= Float(k.count)
                    var cov = simd_float3x3(0)
                    for (j, _) in k { let d = p1[j] - c; cov += simd_float3x3(columns: (d * d.x, d * d.y, d * d.z)) }
                    let nAx = leastAxis(cov)
                    var ss: Float = 0; for (j, _) in k { let e = simd_dot(p1[j] - c, nAx); ss += e * e }
                    let spread = (ss / Float(k.count)).squareRoot()
                    ob[i] = abs(simd_dot(p1[i] - c, nAx)) > 3 * spread + 0.5 * sp1
                }
            }
        }
        var pts: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = []
        for i in p1.indices where !off[i] { pts.append(p1[i]); if c.normals != nil { nrm.append(n1[i]) } }
        rep.kept = pts.count; rep.dropped = n0 - pts.count
        let t = KDTree(pts)
        rep.spacing = spacing(t)
        log?("cloud: \(n0) points, \(rep.dropped) strays out, spacing \(String(format: "%.3f", rep.spacing * 1000)) mm (in the file's units x 1000)")
        if c.normals != nil { return (PointCloud.Cloud(points: pts, normals: nrm), rep) }
        // 2. normals: least spread of the 12 nearest
        let n = pts.count
        var nn = [SIMD3<Float>](repeating: .zero, count: n)
        var graph = [[Int32]](repeating: [], count: n)
        nn.withUnsafeMutableBufferPointer { nb in graph.withUnsafeMutableBufferPointer { gb in
            DispatchQueue.concurrentPerform(iterations: (n + 8191) / 8192) { ch in
                for i in (ch * 8192)..<min(n, (ch + 1) * 8192) {
                    let k = t.knn(pts[i], normalK, skip: i)
                    gb[i] = k.prefix(8).map { Int32($0.0) }
                    var c = pts[i]; for (j, _) in k { c += pts[j] }; c /= Float(k.count + 1)
                    var cov = simd_float3x3(0)
                    for q in [pts[i]] + k.map({ pts[$0.0] }) { let d = q - c; cov += simd_float3x3(columns: (d * d.x, d * d.y, d * d.z)) }
                    nb[i] = leastAxis(cov)
                }
            }
        } }
        rep.normalsMade = true
        // 3. their sign: a minimum spanning tree over the 8-nearest graph (weight 1 - |ni . nj|), each piece from its point
        // farthest from the middle, facing out
        let mid = pts.reduce(SIMD3<Float>.zero, +) / Float(n)
        var done = [Bool](repeating: false, count: n)
        let order = (0..<n).sorted { simd_distance_squared(pts[$0], mid) > simd_distance_squared(pts[$1], mid) }
        var heap = MinHeap()
        for s in order where !done[s] {
            if simd_dot(nn[s], pts[s] - mid) < 0 { nn[s] = -nn[s] }
            done[s] = true
            for j in graph[s] { heap.push(1 - abs(simd_dot(nn[s], nn[Int(j)])), Int32(s), j) }
            while let (_, from, to) = heap.pop() {
                let b = Int(to)
                if done[b] { continue }
                if simd_dot(nn[Int(from)], nn[b]) < 0 { nn[b] = -nn[b] }
                done[b] = true
                for j in graph[b] where !done[Int(j)] { heap.push(1 - abs(simd_dot(nn[b], nn[Int(j)])), to, j) }
                // the graph is one-way (each point's own nearest): reach back too, so nothing waits for its own seed
            }
        }
        return (PointCloud.Cloud(points: pts, normals: nn), rep)
    }

    // the eigenvector of the smallest eigenvalue of a symmetric 3x3 (Jacobi rotations)
    static func leastAxis(_ m0: simd_float3x3) -> SIMD3<Float> {
        var a = [[Double]](repeating: [0, 0, 0], count: 3)
        for r in 0..<3 { for c in 0..<3 { a[r][c] = Double(m0[c][r]) } }
        var v: [[Double]] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        for _ in 0..<12 {
            for (p, q) in [(0, 1), (0, 2), (1, 2)] where abs(a[p][q]) > 1e-20 {
                let th = (a[q][q] - a[p][p]) / (2 * a[p][q])
                let t = (th >= 0 ? 1 : -1) / (abs(th) + (th * th + 1).squareRoot())
                let c = 1 / (t * t + 1).squareRoot(), s = t * c
                for k in 0..<3 { let akp = a[k][p], akq = a[k][q]; a[k][p] = c * akp - s * akq; a[k][q] = s * akp + c * akq }
                for k in 0..<3 { let apk = a[p][k], aqk = a[q][k]; a[p][k] = c * apk - s * aqk; a[q][k] = s * apk + c * aqk }
                for k in 0..<3 { let vkp = v[k][p], vkq = v[k][q]; v[k][p] = c * vkp - s * vkq; v[k][q] = s * vkp + c * vkq }
            }
        }
        let i = (0..<3).min { a[$0][$0] < a[$1][$1] }!
        let e = SIMD3<Float>(Float(v[0][i]), Float(v[1][i]), Float(v[2][i]))
        return simd_length_squared(e) > 0 ? simd_normalize(e) : SIMD3(0, 1, 0)
    }

    struct MinHeap {
        private var h: [(Float, Int32, Int32)] = []
        mutating func push(_ w: Float, _ a: Int32, _ b: Int32) {
            h.append((w, a, b)); var i = h.count - 1
            while i > 0 { let p = (i - 1) / 2; if h[p].0 <= h[i].0 { break }; h.swapAt(p, i); i = p }
        }
        mutating func pop() -> (Float, Int32, Int32)? {
            guard !h.isEmpty else { return nil }
            let top = h[0]; let last = h.removeLast()
            if !h.isEmpty {
                h[0] = last; var i = 0
                while true {
                    let l = 2 * i + 1, r = l + 1; var m = i
                    if l < h.count && h[l].0 < h[m].0 { m = l }
                    if r < h.count && h[r].0 < h[m].0 { m = r }
                    if m == i { break }; h.swapAt(i, m); i = m
                }
            }
            return top
        }
    }
}

// ------------------------------------------------------------------------------------------------ the bake
enum CloudBaker {
    static var smoothing: Float = 1.5            // h = this x the point spacing
    static let version = 2                       // bump when the field's maths changes (2: the curvature bias averaged out)
    static var useGPU = true                     // the bricks on the GPU (cloudBakeKernel); false = the CPU path, the reference

    // gpu: nil = useGPU. compact: false hands back the bake as made (every kept brick full), for the self-test's comparison.
    static func bake(_ cloud0: PointCloud.Cloud, resolution: Int, key: String, device: MTLDevice, log: ((String) -> Void)? = nil,
                     gpu: Bool? = nil, compact: Bool = true,
                     progress: (Double, String) -> Void = { _, _ in }) throws -> MeshVolume {
        let t0 = Date()
        var times: [String] = []
        func lap(_ what: String) { times.append(String(format: "%@ %.1f s", what, Date().timeIntervalSince(t0))) }
        progress(0.01, "cleaning the points")
        let (c, rep) = CloudClean.clean(cloud0, normalK: min(64, max(12, Int(12 * (smoothing / 1.5) * (smoothing / 1.5)))), log: log)
        guard let nrm = c.normals, c.points.count >= 50 else { throw MeshError.empty }
        lap("cleaned")
        let pts = c.points, t = KDTree(pts)
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for q in pts { lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let grid = MeshGrid(lo: lo, hi: hi, resolution: resolution)
        let B = grid.bricks, cell = grid.cell
        let h = max(smoothing * rep.spacing, 0.5 * cell), r = 3 * h
        // the field at a point, in cells: IMLS within 3h, else the nearest point's distance signed by its normal
        func far(_ q: SIMD3<Float>) -> Float { far(q, hint: -1).0 }
        func far(_ q: SIMD3<Float>, hint: Int) -> (Float, Int) {
            let (i, d2) = t.nearest(q, hint: hint)
            let d = d2.squareRoot()
            return ((simd_dot(q - pts[i], nrm[i]) < 0 ? -d : d) / cell, i)
        }
        // Two estimates with opposite curvature bias, averaged (12-07): f1 = the weighted distances to each point's own plane,
        // which on a surface curving away by kappa reads -kappa <rho^2> / 2 at the true surface (the surface lands outside on
        // a bulge, inside in a crease: seen on the bunny as orange bulges, blue creases); f2 = the distance to the plane
        // through the weighted centroid with the weighted mean normal, which reads +kappa <rho^2> / 2. Their mean cancels
        // the curvature term (worked through for z = -kappa rho^2 / 2; the self-test's small sphere holds it).
        func near(_ q: SIMD3<Float>, _ cand: [Int32]) -> Float {
            var sw: Float = 0, sf: Float = 0, sp = SIMD3<Float>.zero, sn = SIMD3<Float>.zero
            let inv = 1 / (h * h), r2 = r * r
            for j in cand {
                let pj = pts[Int(j)], d = q - pj, d2 = simd_length_squared(d)
                if d2 > r2 { continue }
                let w = exp(-d2 * inv), nj = nrm[Int(j)]
                sw += w; sf += w * simd_dot(d, nj); sp += w * pj; sn += w * nj
            }
            guard sw > 1e-12 else { return far(q) }
            let f1 = sf / sw
            let ln = simd_length(sn)
            let f2 = ln > 1e-9 ? simd_dot(q - sp / sw, sn / ln) : f1
            return 0.5 * (f1 + f2) / cell
        }
        progress(0.15, "the coarse grid")
        let bx = Int(B.x), by = Int(B.y), bz = Int(B.z), nx = bx + 1, ny = by + 1, nz = bz + 1
        let nCo = nx * ny * nz, nB = bx * by * bz
        // the governor (Memory.swift): the coarse arrays first
        if Int64(nCo) * 6 + Int64(nB) * 8 > MemoryGovernor.jobBudget() {
            throw MeshError.format("Too fine for the memory free now (its coarse grid). Pick a lower resolution.")
        }
        var coarse = [Float](repeating: 0, count: nCo)
        coarse.withUnsafeMutableBufferPointer { cb in
            DispatchQueue.concurrentPerform(iterations: nz) { z in
                var hint = -1
                for y in 0..<ny { for x in 0..<nx {
                    let (v, i) = far(grid.gridMin + SIMD3(Float(x), Float(y), Float(z)) * 8 * cell, hint: hint)
                    cb[(z * ny + y) * nx + x] = v; hint = i
                } }
            }
        }
        progress(0.3, "finding the surface")
        let reach: Float = 4 * Float(3).squareRoot() + MeshBaker.band + 0.5 + r / cell
        var nearFlag = [Bool](repeating: false, count: nB)
        nearFlag.withUnsafeMutableBufferPointer { nf in
            DispatchQueue.concurrentPerform(iterations: bz) { z in
                var hint = -1
                for y in 0..<by { for x in 0..<bx {
                    let b = (z * by + y) * bx + x
                    let (cd, hi) = far(grid.gridMin + (SIMD3(Float(x), Float(y), Float(z)) + 0.5) * 8 * cell, hint: hint)
                    hint = hi
                    var isNear = abs(cd) <= reach
                    if !isNear {
                        var pos = false, neg = false
                        for k in 0..<8 { let v = coarse[((z + (k >> 2 & 1)) * ny + (y + (k >> 1 & 1))) * nx + (x + (k & 1))]; if v < 0 { neg = true } else { pos = true } }
                        isNear = pos && neg
                    }
                    nf[b] = isNear
                } }
            }
        }
        let list = (0..<nB).filter { nearFlag[$0] }
        lap("coarse grid")
        let onGPU = gpu ?? useGPU
        // the GPU's own copies: the points and normals (32 bytes each), the hash table (8 per bucket, 2+ buckets a point), the list
        let gpuBytes = onGPU ? Int64(pts.count) * 32 + Int64(hashSize(pts.count)) * 8 + Int64(list.count) * 4 : 0
        let need = Int64(list.count) * 1458 * 2 + Int64(nB) * 8 + Int64(nCo) * 2 + gpuBytes
        if need > MemoryGovernor.jobBudget() {
            throw MeshError.format("Too fine for the memory free now: \(list.count) bricks need \(MemoryGovernor.gb(need)), the budget is \(MemoryGovernor.gb(MemoryGovernor.jobBudget())). Pick a lower resolution.")
        }
        guard let indexBuf = device.makeBuffer(length: nB * 4, options: .storageModeShared),
              let coarseH = device.makeBuffer(length: nCo * 2, options: .storageModeShared),
              let brickBuf = device.makeBuffer(length: max(list.count, 1) * 729 * 2, options: .storageModeShared) else { throw MeshError.gpu("out of memory") }
        let ix = indexBuf.contents().bindMemory(to: UInt32.self, capacity: nB)
        memset(indexBuf.contents(), 0, nB * 4)
        for (k, b) in list.enumerated() { ix[b] = BrickCode.entry(level: 0, unit: k * 27) }
        let ch = coarseH.contents().bindMemory(to: Float16.self, capacity: nCo)
        for i in 0..<nCo { ch[i] = Float16(max(-60000, min(60000, coarse[i]))) }
        let bh = brickBuf.contents().bindMemory(to: Float16.self, capacity: max(list.count, 1) * 729)
        var gpuDone = false, filled = 0
        if onGPU {
            // the GPU's pass; the few points whose nearest lies past the rings it searched come back NaN and are done here
            let reachWorld = (reach + 4 * Float(3).squareRoot()) * cell
            gpuDone = try gpuBricks(pts: pts, nrm: nrm, grid: grid, h: h, r: r, reachWorld: reachWorld, list: list, out: brickBuf,
                                    device: device, progress: progress)
            if gpuDone {
                let fills = ManagedAtomicCounter()
                DispatchQueue.concurrentPerform(iterations: (list.count + 255) / 256) { c in
                    var n = 0
                    for k in (c * 256)..<min(list.count, (c + 1) * 256) {
                        let b = list[k]
                        let corner = SIMD3<Float>(Float(b % bx), Float((b / bx) % by), Float(b / (bx * by))) * 8
                        for l in 0..<729 where bh[k * 729 + l].isNaN {
                            let q = grid.gridMin + (corner + SIMD3(Float(l % 9), Float((l / 9) % 9), Float(l / 81))) * cell
                            bh[k * 729 + l] = Float16(max(-60000, min(60000, far(q))))
                            n += 1
                        }
                    }
                    if n > 0 { _ = fills.add(n) }
                }
                filled = fills.add(0)
            }
        }
        lap(gpuDone ? "bricks (GPU)" : "bricks (CPU)")
        // the CPU path: every point of every kept brick, the points within reach of the brick gathered once, then 729 sums
        let chunk = 256
        let nChunks = (list.count + chunk - 1) / chunk
        let doneCount = ManagedAtomicCounter()
        if !gpuDone { DispatchQueue.concurrentPerform(iterations: nChunks) { c in
            if MemoryGovernor.low { return }
            for k in (c * chunk)..<min(list.count, (c + 1) * chunk) {
                let b = list[k]
                let corner = SIMD3<Float>(Float(b % bx), Float((b / bx) % by), Float(b / (bx * by))) * 8
                let centre = grid.gridMin + (corner + 4) * cell
                var cand: [Int32] = []
                t.within(centre, 4 * Float(3).squareRoot() * cell + r) { j, _ in cand.append(Int32(j)) }
                for l in 0..<729 {
                    let q = grid.gridMin + (corner + SIMD3(Float(l % 9), Float((l / 9) % 9), Float(l / 81))) * cell
                    bh[k * 729 + l] = Float16(max(-60000, min(60000, near(q, cand))))
                }
            }
            let d = doneCount.add(1)
            if d % 64 == 0 { progress(0.35 + 0.6 * Double(d) / Double(max(nChunks, 1)), "\(list.count) surface bricks") }
        } }
        if MemoryGovernor.low { throw MeshError.format("Stopped: the Mac is low on memory") }
        let full = MeshVolume(key: key, resolution: resolution, grid: grid, triangles: pts.count, brickCount: list.count,
                              index: indexBuf, coarse: coarseH, bricks: brickBuf)
        progress(0.97, "storing it adaptively")
        let v = compact ? (full.compacted(device: device)?.volume ?? full) : full
        lap("stored")
        log?(String(format: "cloud baked at %d: %d points (%d strays out%@), spacing %.4f, h %.4f, %d of %d bricks kept, %@; %@%@",
                    resolution, pts.count, rep.dropped, rep.normalsMade ? ", normals made" : ", normals from the file", rep.spacing, h,
                    list.count, nB, MemoryGovernor.gb(Int64(v.bytes)), times.joined(separator: ", "),
                    gpuDone ? ", \(filled) far points finished on the CPU" : ""))
        return v
    }

    // ------------------------------------------------------------------------------------------ the GPU's pass
    // Must match `struct CloudParams` in Shaders.metal.
    struct CloudParams { var g = SIMD4<Float>.zero; var h = SIMD4<Float>.zero; var a = SIMD4<Int32>.zero; var dims = SIMD4<Int32>.zero }
    // the hash table's size: a power of two, at least twice the points
    static func hashSize(_ n: Int) -> Int { var t = 1024; while t < 2 * n { t <<= 1 }; return t }
    static func bucket(_ c: SIMD3<Int32>, _ mask: UInt32) -> UInt32 {
        ((UInt32(bitPattern: c.x) &* 73856093) ^ (UInt32(bitPattern: c.y) &* 19349663) ^ (UInt32(bitPattern: c.z) &* 83492791)) & mask
    }

    // Every point of every kept brick into `out` (half, in cells), as the CPU path would. False: no GPU (the CPU does it).
    static func gpuBricks(pts: [SIMD3<Float>], nrm: [SIMD3<Float>], grid: MeshGrid, h: Float, r: Float, reachWorld: Float,
                          list: [Int], out: MTLBuffer, device: MTLDevice, progress: (Double, String) -> Void) throws -> Bool {
        guard !list.isEmpty else { return true }
        guard list.count * 729 < Int(Int32.max),
              let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "cloudBakeKernel"),
              let pipe = try? device.makeComputePipelineState(function: fn), let queue = device.makeCommandQueue() else { return false }
        // the points sorted into buckets by their cell (1.02 r a side, from the grid's corner): a counting sort
        let hc = 1.02 * r, inv = 1 / hc
        let T = hashSize(pts.count), mask = UInt32(T - 1)
        let n = pts.count
        var key = [UInt32](repeating: 0, count: n)
        var count = [UInt32](repeating: 0, count: T + 1)
        for i in 0..<n {
            let rel = pts[i] - grid.gridMin
            let c = SIMD3<Int32>(Int32((rel.x * inv).rounded(.down)), Int32((rel.y * inv).rounded(.down)), Int32((rel.z * inv).rounded(.down)))
            key[i] = bucket(c, mask)
            count[Int(key[i]) + 1] += 1
        }
        for i in 0..<T { count[i + 1] += count[i] }
        guard let pBuf = device.makeBuffer(length: n * 16, options: .storageModeShared),
              let nBuf = device.makeBuffer(length: n * 16, options: .storageModeShared),
              let tBuf = device.makeBuffer(length: T * 8, options: .storageModeShared),
              let lBuf = device.makeBuffer(length: list.count * 4, options: .storageModeShared) else { return false }
        let pp = pBuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: n), np = nBuf.contents().bindMemory(to: SIMD4<Float>.self, capacity: n)
        let tp = tBuf.contents().bindMemory(to: SIMD2<UInt32>.self, capacity: T)
        for b in 0..<T { tp[b] = SIMD2(count[b], count[b + 1]) }
        var at = count
        for i in 0..<n {
            let s = Int(at[Int(key[i])]); at[Int(key[i])] += 1
            let rel = pts[i] - grid.gridMin
            pp[s] = SIMD4(rel.x, rel.y, rel.z, 0); np[s] = SIMD4(nrm[i].x, nrm[i].y, nrm[i].z, 0)
        }
        let lp = lBuf.contents().bindMemory(to: UInt32.self, capacity: list.count)
        for (k, b) in list.enumerated() { lp[k] = UInt32(b) }
        // rings of cells searched for a nearest point: enough to cover the kept zone, at most 6 (past that the CPU)
        let rings = min(6, Int((reachWorld / hc).rounded(.up)) + 1)
        let B = grid.bricks, total = list.count * 729
        var first = 0, chunk = 65536
        while first < total {
            if MemoryGovernor.low { throw MeshError.format("Stopped: the Mac is low on memory") }
            let m = min(chunk, total - first)
            guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { throw MeshError.gpu("no command buffer") }
            var p = CloudParams(g: SIMD4(grid.cell, 1 / (h * h), r * r, hc), h: SIMD4(inv, 0, 0, 0),
                                a: SIMD4(Int32(m), Int32(first), Int32(bitPattern: mask), Int32(rings)), dims: SIMD4(B.x, B.y, B.z, 0))
            enc.setComputePipelineState(pipe)
            enc.setBuffer(pBuf, offset: 0, index: 0)
            enc.setBuffer(nBuf, offset: 0, index: 1)
            enc.setBuffer(tBuf, offset: 0, index: 2)
            enc.setBytes(&p, length: MemoryLayout<CloudParams>.stride, index: 3)
            enc.setBuffer(lBuf, offset: 0, index: 4)
            enc.setBuffer(out, offset: 0, index: 5)
            enc.dispatchThreads(MTLSize(width: m, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            enc.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let e = cmd.error { throw MeshError.gpu(e.localizedDescription) }
            // short jobs (about 40 ms each, a breath between) so the Mac stays usable, as the mesh bake does
            let ms = max((cmd.gpuEndTime - cmd.gpuStartTime) * 1000, 0.05)
            chunk = max(4096, min(16 << 20, Int(Double(m) * 40 / ms)))
            first += m
            progress(0.35 + 0.6 * Double(first) / Double(total), "\(list.count) surface bricks (GPU)")
            usleep(2000)
        }
        return true
    }
}

// a counter shared by the bake's threads (progress only)
final class ManagedAtomicCounter {
    private var n = 0
    private let lock = NSLock()
    func add(_ k: Int) -> Int { lock.lock(); defer { lock.unlock() }; n += k; return n }
}
