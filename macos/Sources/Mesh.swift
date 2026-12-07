// Chimera Modeler (macOS): meshes as parts.
//
// A triangle mesh (STL, OBJ, PLY or GLB) becomes a distance field the renderer uses like any other shape, so a scanned
// statue can be cut by a slab, blended into another mesh, painted and given a material.
//
// How: a grid is laid over the mesh, `resolution` cells along its longest side. Every grid point stores its exact
// distance to the surface in cells, negative inside. Storing every point would not fit (4096 cells a side is 69 billion
// points), so the grid is split into 8x8x8-cell bricks and only the bricks near the surface keep all their points
// (9x9x9, the corners shared with the neighbours so each brick interpolates on its own). Everywhere else one value per
// brick corner is enough. Memory then grows with the surface (resolution squared), not the volume (resolution cubed).
//
// Distances come from a nearest-triangle search through a BVH. Inside or outside comes from the generalised winding
// number (Jacobson et al. 2013), with the fast far-field approximation of Barill et al. 2018: it is 1 inside a closed
// surface and 0 outside, and it degrades gracefully across holes, so scans that are not watertight still work. Both run
// on the GPU (meshBakeKernel in Shaders.metal) in short jobs. A baked mesh is kept on disk and loads in a moment.
//
// A file with several parts (OBJ objects or groups, GLB primitives) is baked part by part: each part is its own solid,
// and the field is the nearest of them (the minimum of their signed distances, which is the union). One winding number
// over every part at once goes wrong where an open part meets another: De Espona's Athene (2000) has a hole through her
// fist for the spear, and the summed winding number made the spear above her hand count as outside.
import CryptoKit
import Foundation
import Metal
import simd

// A mesh used by the scene: the file it comes from and how fine its grid is.
struct MeshRef: Codable, Equatable {
    var id: String
    var name: String
    var file: String
    var resolution: Int
    init(id: String, name: String, file: String, resolution: Int) { self.id = id; self.name = name; self.file = file; self.resolution = resolution }
    enum CodingKeys: String, CodingKey { case id, name, file, resolution }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = String(try c.decode(String.self, forKey: .id).prefix(32))
        name = String(((try? c.decodeIfPresent(String.self, forKey: .name)) ?? nil ?? "mesh").prefix(64))
        file = try c.decode(String.self, forKey: .file)
        let r = ((try? c.decodeIfPresent(Int.self, forKey: .resolution)) ?? nil) ?? 512
        resolution = meshResolutions.contains(r) ? r : 512
    }
}
let meshResolutions = [128, 256, 512, 1024, 2048, 4096]
let bakeFormatVersion = 3                 // bump when the baked layout or maths changes: old caches are then rebuilt

enum MeshError: LocalizedError {
    case unreadable(String), format(String), empty, gpu(String)
    var errorDescription: String? {
        switch self {
        case .unreadable(let s): return "Couldn't read \(s)"
        case .format(let s): return s
        case .empty: return "The file has no triangles"
        case .gpu(let s): return "GPU: \(s)"
        }
    }
}

// ============================================================================ reading mesh files
// Triangles come back as a flat list of corners: triangle t is tris[3t], tris[3t + 1], tris[3t + 2].
enum MeshFile {
    static let extensions = ["stl", "obj", "ply", "glb"]

    static func load(_ url: URL) throws -> [SIMD3<Float>] { try loadParts(url).flatMap { $0 } }

    // the file's parts: OBJ objects (or groups), GLB primitives; STL and PLY are one part
    static func loadParts(_ url: URL) throws -> [[SIMD3<Float>]] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw MeshError.unreadable(url.lastPathComponent) }
        let ext = url.pathExtension.lowercased()
        var parts: [[SIMD3<Float>]]
        switch ext {
        case "stl": parts = [try stl(data)]
        case "obj": parts = try objParts(data)
        case "ply": parts = [try ply(data)]
        case "glb": parts = try glbParts(data)
        default: throw MeshError.format("Chimera reads STL, OBJ, PLY and GLB meshes (not .\(ext))")
        }
        parts = parts.filter { $0.count >= 3 }
        guard !parts.isEmpty else { throw MeshError.empty }
        return parts
    }

    // Each line of a text file, as a pointer to its first non-blank character. The copy is null-terminated, and strtof and
    // strtol stop at the line's end by themselves.
    private static func eachLine(_ d: Data, _ body: (UnsafeMutablePointer<CChar>) throws -> Void) rethrows {
        var buf = [UInt8](d)
        buf.append(0)
        try buf.withUnsafeMutableBufferPointer { b in
            let base = UnsafeMutableRawPointer(b.baseAddress!).assumingMemoryBound(to: CChar.self)
            let n = d.count
            var i = 0
            while i < n {
                var s = i
                while s < n && (base[s] == 32 || base[s] == 9) { s += 1 }
                try body(base + s)
                while i < n && base[i] != 10 && base[i] != 13 { i += 1 }
                while i < n && (base[i] == 10 || base[i] == 13) { i += 1 }
            }
        }
    }
    private static func starts(_ p: UnsafeMutablePointer<CChar>, _ word: String) -> Bool {
        var k = 0
        for ch in word.utf8 { if UInt8(bitPattern: p[k]) != ch { return false }; k += 1 }
        return p[k] == 32 || p[k] == 9
    }

    // STL: binary (50 bytes a triangle after an 84-byte header) or text ("vertex x y z" three times a facet)
    static func stl(_ d: Data) throws -> [SIMD3<Float>] {
        if d.count >= 84 {
            let n = Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) })
            if d.count == 84 + 50 * n {                      // binary, even when the header starts with the word "solid"
                var out = [SIMD3<Float>](repeating: .zero, count: n * 3)
                d.withUnsafeBytes { raw in
                    for t in 0..<n {
                        for k in 0..<3 {
                            let o = 84 + 50 * t + 12 + 12 * k
                            out[3 * t + k] = SIMD3(raw.loadUnaligned(fromByteOffset: o, as: Float.self),
                                                   raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                                   raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self))
                        }
                    }
                }
                return out
            }
        }
        var out: [SIMD3<Float>] = []
        eachLine(d) { p in
            guard starts(p, "vertex") else { return }
            var e: UnsafeMutablePointer<CChar>? = nil
            let x = strtof(p + 6, &e), y = strtof(e!, &e), z = strtof(e!, &e)
            out.append(SIMD3(x, y, z))
        }
        guard out.count % 3 == 0, !out.isEmpty else { throw MeshError.format("This STL file isn't one Chimera can read") }
        return out
    }

    // OBJ: "v x y z" and "f a b c ..." (a/b/c forms and negative indices allowed); polygons are split into triangles.
    // Each "o" (or, in a file without any, each "g") starts a part.
    static func obj(_ d: Data) throws -> [SIMD3<Float>] { try objParts(d).flatMap { $0 } }
    static func objParts(_ d: Data) throws -> [[SIMD3<Float>]] {
        var v: [SIMD3<Float>] = []
        var partFaces: [[Int32]] = [[]]
        var face: [Int] = []
        var hasObjects = false
        eachLine(d) { p in
            if starts(p, "o") { hasObjects = true }
        }
        eachLine(d) { p in
            if (hasObjects ? starts(p, "o") : starts(p, "g")), !partFaces[partFaces.count - 1].isEmpty { partFaces.append([]) }
            if starts(p, "v") {
                var e: UnsafeMutablePointer<CChar>? = nil
                let x = strtof(p + 1, &e), y = strtof(e!, &e), z = strtof(e!, &e)
                v.append(SIMD3(x, y, z))
            } else if starts(p, "f") {
                face.removeAll(keepingCapacity: true)
                var q = p + 1
                while true {
                    while q[0] == 32 || q[0] == 9 { q += 1 }
                    if q[0] == 0 || q[0] == 10 || q[0] == 13 || q[0] == 35 { break }
                    var e: UnsafeMutablePointer<CChar>? = nil
                    let k = strtol(q, &e, 10)
                    if e == q { break }
                    face.append(k < 0 ? v.count + k : k - 1)
                    q = e!
                    while q[0] != 0 && q[0] != 32 && q[0] != 9 && q[0] != 10 && q[0] != 13 { q += 1 }   // skip /vt/vn
                }
                if face.count >= 3 { for j in 1..<(face.count - 1) { partFaces[partFaces.count - 1] += [Int32(face[0]), Int32(face[j]), Int32(face[j + 1])] } }
            }
        }
        return partFaces.map { fs in
            var out: [SIMD3<Float>] = []
            out.reserveCapacity(fs.count)
            for k in stride(from: 0, to: fs.count - 2, by: 3) {
                let a = Int(fs[k]), b = Int(fs[k + 1]), c = Int(fs[k + 2])
                guard a >= 0, b >= 0, c >= 0, a < v.count, b < v.count, c < v.count else { continue }
                out += [v[a], v[b], v[c]]
            }
            return out
        }
    }

    // PLY: text or binary little-endian; the vertex x, y, z and the face index lists, whatever else is in the file
    static func ply(_ d: Data) throws -> [SIMD3<Float>] {
        guard let headEnd = d.range(of: Data("end_header".utf8)) else { throw MeshError.format("This PLY file has no header") }
        var bodyStart = headEnd.upperBound
        while bodyStart < d.count && d[bodyStart] != 10 { bodyStart += 1 }
        bodyStart += 1
        let header = String(decoding: d[d.startIndex..<headEnd.lowerBound], as: UTF8.self)
        struct Prop { var name: String; var type: String; var listCount: String? }
        struct Elem { var name: String; var count: Int; var props: [Prop] }
        var elems: [Elem] = []
        var format = ""
        for line in header.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let w = line.split(separator: " ").map(String.init)
            guard let k = w.first else { continue }
            if k == "format", w.count > 1 { format = w[1] }
            if k == "element", w.count > 2 { elems.append(Elem(name: w[1], count: Int(w[2]) ?? 0, props: [])) }
            if k == "property", !elems.isEmpty {
                if w.count > 4, w[1] == "list" { elems[elems.count - 1].props.append(Prop(name: w[4], type: w[3], listCount: w[2])) }
                else if w.count > 2 { elems[elems.count - 1].props.append(Prop(name: w[2], type: w[1], listCount: nil)) }
            }
        }
        let sizes: [String: Int] = ["char": 1, "int8": 1, "uchar": 1, "uint8": 1, "short": 2, "int16": 2, "ushort": 2, "uint16": 2,
                                    "int": 4, "int32": 4, "uint": 4, "uint32": 4, "float": 4, "float32": 4, "double": 8, "float64": 8]
        var verts: [SIMD3<Float>] = []
        var out: [SIMD3<Float>] = []
        if format == "ascii" {
            let body = d.subdata(in: bodyStart..<d.count)
            var tris: [Int] = []
            var vlist: [SIMD3<Float>] = []
            var ei = 0, left = elems.first?.count ?? 0
            // walk the lines element by element
            eachLine(body) { p in
                while ei < elems.count && left == 0 { ei += 1; left = ei < elems.count ? elems[ei].count : 0 }
                guard ei < elems.count else { return }
                let el = elems[ei]
                left -= 1
                var q = p
                var vals: [Double] = []
                var list: [Int] = []
                for pr in el.props {
                    var e: UnsafeMutablePointer<CChar>? = nil
                    if pr.listCount != nil {
                        let n = Int(strtol(q, &e, 10)); q = e!
                        for _ in 0..<max(0, n) { list.append(Int(strtol(q, &e, 10))); q = e! }
                        vals.append(.nan)
                    } else { vals.append(strtod(q, &e)); q = e! }
                }
                if el.name == "vertex", let xi = el.props.firstIndex(where: { $0.name == "x" }), let yi = el.props.firstIndex(where: { $0.name == "y" }),
                   let zi = el.props.firstIndex(where: { $0.name == "z" }) {
                    vlist.append(SIMD3(Float(vals[xi]), Float(vals[yi]), Float(vals[zi])))
                } else if el.name == "face", list.count >= 3 {
                    for j in 1..<(list.count - 1) { tris += [list[0], list[j], list[j + 1]] }
                }
            }
            for k in stride(from: 0, to: tris.count - 2, by: 3) where [tris[k], tris[k + 1], tris[k + 2]].allSatisfy({ $0 >= 0 && $0 < vlist.count }) {
                out += [vlist[tris[k]], vlist[tris[k + 1]], vlist[tris[k + 2]]]
            }
            return out
        }
        guard format == "binary_little_endian" else { throw MeshError.format("Chimera reads text and little-endian PLY files (this one is \(format))") }
        try d.withUnsafeBytes { raw in
            var o = bodyStart
            func num(_ type: String) throws -> Double {
                guard let n = sizes[type], o + n <= raw.count else { throw MeshError.format("This PLY file ends early") }
                defer { o += n }
                switch type {
                case "char", "int8": return Double(raw.load(fromByteOffset: o, as: Int8.self))
                case "uchar", "uint8": return Double(raw.load(fromByteOffset: o, as: UInt8.self))
                case "short", "int16": return Double(raw.loadUnaligned(fromByteOffset: o, as: Int16.self))
                case "ushort", "uint16": return Double(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self))
                case "int", "int32": return Double(raw.loadUnaligned(fromByteOffset: o, as: Int32.self))
                case "uint", "uint32": return Double(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))
                case "float", "float32": return Double(raw.loadUnaligned(fromByteOffset: o, as: Float.self))
                default: return raw.loadUnaligned(fromByteOffset: o, as: Double.self)
                }
            }
            for el in elems {
                let isV = el.name == "vertex", isF = el.name == "face"
                // the common case, vertices that are all fixed-size: read x, y, z straight from their offsets
                if isV, el.props.allSatisfy({ $0.listCount == nil && sizes[$0.type] != nil }),
                   let xi = el.props.firstIndex(where: { $0.name == "x" }), let yi = el.props.firstIndex(where: { $0.name == "y" }),
                   let zi = el.props.firstIndex(where: { $0.name == "z" }), el.props[xi].type.hasPrefix("float"),
                   el.props[xi].type == el.props[yi].type, el.props[xi].type == el.props[zi].type, el.props[xi].type != "float64" {
                    var offs: [Int] = [], stride = 0
                    for pr in el.props { offs.append(stride); stride += sizes[pr.type]! }
                    guard o + stride * el.count <= raw.count else { throw MeshError.format("This PLY file ends early") }
                    verts.reserveCapacity(el.count)
                    for i in 0..<el.count {
                        let b = o + i * stride
                        verts.append(SIMD3(raw.loadUnaligned(fromByteOffset: b + offs[xi], as: Float.self),
                                           raw.loadUnaligned(fromByteOffset: b + offs[yi], as: Float.self),
                                           raw.loadUnaligned(fromByteOffset: b + offs[zi], as: Float.self)))
                    }
                    o += stride * el.count
                    continue
                }
                for _ in 0..<el.count {
                    var p = SIMD3<Float>.zero
                    for pr in el.props {
                        if let lc = pr.listCount {
                            let n = Int(try num(lc))
                            var list: [Int] = []
                            for _ in 0..<max(0, n) { list.append(Int(try num(pr.type))) }
                            if isF, pr.name.hasPrefix("vertex_ind"), list.count >= 3 {
                                for j in 1..<(list.count - 1) {
                                    let a = list[0], b = list[j], c = list[j + 1]
                                    if a >= 0, b >= 0, c >= 0, a < verts.count, b < verts.count, c < verts.count { out += [verts[a], verts[b], verts[c]] }
                                }
                            }
                        } else {
                            let v = try num(pr.type)
                            if isV { if pr.name == "x" { p.x = Float(v) } else if pr.name == "y" { p.y = Float(v) } else if pr.name == "z" { p.z = Float(v) } }
                        }
                    }
                    if isV { verts.append(p) }
                }
            }
        }
        return out
    }

    // GLB (binary glTF 2.0): every triangle primitive of the default scene, placed by its node transforms; each primitive
    // is a part
    static func glb(_ d: Data) throws -> [SIMD3<Float>] { try glbParts(d).flatMap { $0 } }
    static func glbParts(_ d: Data) throws -> [[SIMD3<Float>]] {
        func u32(_ o: Int) -> Int { Int(d.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: o, as: UInt32.self) }) }
        guard d.count >= 20, d.prefix(4) == Data("glTF".utf8) else { throw MeshError.format("This isn't a GLB file") }
        let jl = u32(12)
        guard u32(16) == 0x4E4F534A, 20 + jl <= d.count,
              let json = try? JSONSerialization.jsonObject(with: d.subdata(in: 20..<(20 + jl))) as? [String: Any] else {
            throw MeshError.format("This GLB file has no readable description")
        }
        var bin = Data()
        let bo = 20 + jl
        if bo + 8 <= d.count, u32(bo + 4) == 0x004E4942 { bin = d.subdata(in: (bo + 8)..<min(d.count, bo + 8 + u32(bo))) }
        let required = (json["extensionsRequired"] as? [String]) ?? []
        if let ext = required.first(where: { $0.contains("draco") || $0.contains("meshopt") || $0.contains("quantization") }) {
            throw MeshError.format("This GLB is compressed (\(ext)), which Chimera can't read yet. Export it uncompressed.")
        }
        let accessors = json["accessors"] as? [[String: Any]] ?? [], views = json["bufferViews"] as? [[String: Any]] ?? []
        let meshes = json["meshes"] as? [[String: Any]] ?? [], nodes = json["nodes"] as? [[String: Any]] ?? []
        func n(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }
        func accessor(_ i: Int) throws -> (base: Int, stride: Int, count: Int, comp: Int, type: String) {
            guard i >= 0, i < accessors.count else { throw MeshError.format("This GLB points at a missing accessor") }
            let a = accessors[i]
            guard let vi = a["bufferView"] as? NSNumber, vi.intValue < views.count else { throw MeshError.format("This GLB has an empty accessor") }
            let v = views[vi.intValue]
            guard n(v["buffer"]) == 0 else { throw MeshError.format("This GLB keeps data outside the file") }
            let comp = n(a["componentType"]), type = a["type"] as? String ?? ""
            let csize = comp == 5126 || comp == 5125 ? 4 : (comp == 5123 || comp == 5122 ? 2 : 1)
            let width = type == "VEC3" ? 3 : 1
            let stride = n(v["byteStride"]) > 0 ? n(v["byteStride"]) : csize * width
            return (n(v["byteOffset"]) + n(a["byteOffset"]), stride, n(a["count"]), comp, type)
        }
        var parts: [[SIMD3<Float>]] = []
        try bin.withUnsafeBytes { raw in
            func addMesh(_ mi: Int, _ M: simd_float4x4) throws {
                guard mi >= 0, mi < meshes.count else { return }
                for prim in meshes[mi]["primitives"] as? [[String: Any]] ?? [] {
                    let mode = (prim["mode"] as? NSNumber)?.intValue ?? 4
                    guard mode == 4, let attrs = prim["attributes"] as? [String: Any], let pi = attrs["POSITION"] as? NSNumber else { continue }
                    let pa = try accessor(pi.intValue)
                    guard pa.comp == 5126, pa.type == "VEC3", pa.base + pa.stride * max(pa.count - 1, 0) + 12 <= raw.count else {
                        throw MeshError.format("This GLB stores positions in a way Chimera can't read")
                    }
                    var pos = [SIMD3<Float>](repeating: .zero, count: pa.count)
                    for k in 0..<pa.count {
                        let o = pa.base + k * pa.stride
                        let p = SIMD4<Float>(raw.loadUnaligned(fromByteOffset: o, as: Float.self), raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
                                             raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self), 1)
                        let w = M * p
                        pos[k] = SIMD3(w.x, w.y, w.z)
                    }
                    var idx: [Int] = []
                    if let ii = prim["indices"] as? NSNumber {
                        let ia = try accessor(ii.intValue)
                        let cs = ia.comp == 5125 ? 4 : (ia.comp == 5123 ? 2 : 1)
                        guard ia.base + ia.stride * max(ia.count - 1, 0) + cs <= raw.count else { throw MeshError.format("This GLB's index list runs past its data") }
                        idx.reserveCapacity(ia.count)
                        for k in 0..<ia.count {
                            let o = ia.base + k * ia.stride
                            idx.append(cs == 4 ? Int(raw.loadUnaligned(fromByteOffset: o, as: UInt32.self))
                                       : cs == 2 ? Int(raw.loadUnaligned(fromByteOffset: o, as: UInt16.self)) : Int(raw.load(fromByteOffset: o, as: UInt8.self)))
                        }
                    } else { idx = Array(0..<pa.count) }
                    var out: [SIMD3<Float>] = []
                    for k in stride(from: 0, to: idx.count - 2, by: 3) where idx[k] < pos.count && idx[k + 1] < pos.count && idx[k + 2] < pos.count {
                        out += [pos[idx[k]], pos[idx[k + 1]], pos[idx[k + 2]]]
                    }
                    parts.append(out)
                }
            }
            func local(_ nd: [String: Any]) -> simd_float4x4 {
                if let m = nd["matrix"] as? [NSNumber], m.count == 16 {
                    let f = m.map { $0.floatValue }
                    return simd_float4x4(columns: (SIMD4(f[0], f[1], f[2], f[3]), SIMD4(f[4], f[5], f[6], f[7]), SIMD4(f[8], f[9], f[10], f[11]), SIMD4(f[12], f[13], f[14], f[15])))
                }
                let t = (nd["translation"] as? [NSNumber])?.map { $0.floatValue } ?? [0, 0, 0]
                let r = (nd["rotation"] as? [NSNumber])?.map { $0.floatValue } ?? [0, 0, 0, 1]
                let s = (nd["scale"] as? [NSNumber])?.map { $0.floatValue } ?? [1, 1, 1]
                guard t.count == 3, r.count == 4, s.count == 3 else { return matrix_identity_float4x4 }
                var T = matrix_identity_float4x4; T.columns.3 = SIMD4(t[0], t[1], t[2], 1)
                let R = simd_float4x4(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]))
                let S = simd_float4x4(diagonal: SIMD4(s[0], s[1], s[2], 1))
                return T * R * S
            }
            func visit(_ ni: Int, _ parent: simd_float4x4, _ depth: Int) throws {
                guard ni >= 0, ni < nodes.count, depth < 64 else { return }
                let M = parent * local(nodes[ni])
                if let mi = nodes[ni]["mesh"] as? NSNumber { try addMesh(mi.intValue, M) }
                for c in nodes[ni]["children"] as? [NSNumber] ?? [] { try visit(c.intValue, M, depth + 1) }
            }
            let scenes = json["scenes"] as? [[String: Any]] ?? []
            let si = (json["scene"] as? NSNumber)?.intValue ?? 0
            if si < scenes.count, let roots = scenes[si]["nodes"] as? [NSNumber] {
                for r in roots { try visit(r.intValue, matrix_identity_float4x4, 0) }
            } else if !nodes.isEmpty {
                var child = Set<Int>()
                for nd in nodes { for c in nd["children"] as? [NSNumber] ?? [] { child.insert(c.intValue) } }
                for i in nodes.indices where !child.contains(i) { try visit(i, matrix_identity_float4x4, 0) }
            } else {
                for i in meshes.indices { try addMesh(i, matrix_identity_float4x4) }
            }
        }
        return parts
    }

    // the box around the triangles
    static func bounds(_ t: [SIMD3<Float>]) -> (lo: SIMD3<Float>, hi: SIMD3<Float>) {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for v in t where v.x.isFinite && v.y.isFinite && v.z.isFinite { lo = simd_min(lo, v); hi = simd_max(hi, v) }
        return (lo, hi)
    }
}

// ============================================================================ the baked distance field
// Grid coordinates are in cells: point (i, j, k) of the grid sits at gridMin + (i, j, k) * cell in the mesh's own units.
struct MeshGrid: Equatable {
    var cells: SIMD3<Int32>              // grid size in cells (multiples of 8)
    var gridMin: SIMD3<Float>            // the grid's corner, in the mesh's units
    var cell: Float                      // one cell, in the mesh's units
    var centre: SIMD3<Float>             // the middle of the mesh's box
    var half: SIMD3<Float>               // half the mesh's box
    var bricks: SIMD3<Int32> { cells / 8 }

    // `resolution` cells along the longest side of the box, plus room around it for blends
    init(lo: SIMD3<Float>, hi: SIMD3<Float>, resolution: Int) {
        let ext = simd_max(hi - lo, SIMD3(repeating: 1e-6))
        let n = max(64, resolution / 8 * 8)
        let pad = max(8, n / 32)          // cells of empty space on every side
        cell = ext.max() / Float(n - 2 * pad)
        var c = SIMD3<Int32>.zero
        for a in 0..<3 { c[a] = Int32(((Int((ext[a] / cell).rounded(.up)) + 2 * pad) + 7) / 8 * 8) }
        cells = c
        centre = (lo + hi) / 2
        half = ext / 2
        gridMin = centre - SIMD3<Float>(c) * cell / 2
    }
}

final class MeshVolume {
    let key: String
    let resolution: Int
    let grid: MeshGrid
    let triangles: Int
    let brickCount: Int
    let index: MTLBuffer                 // per brick: 0 = far from the surface, else 1 + its number in `bricks`
    let coarse: MTLBuffer                // Float16 per brick corner, (bricks + 1) per axis, in cells
    let bricks: MTLBuffer                // Float16, the kept bricks at their levels (Adaptive.swift), in cells
    var bytes: Int { index.length + coarse.length + bricks.length }
    init(key: String, resolution: Int, grid: MeshGrid, triangles: Int, brickCount: Int, index: MTLBuffer, coarse: MTLBuffer, bricks: MTLBuffer) {
        self.key = key; self.resolution = resolution; self.grid = grid; self.triangles = triangles; self.brickCount = brickCount
        self.index = index; self.coarse = coarse; self.bricks = bricks
    }

    // ---------------------------------------------------------------- on disk
    static let magic = Array("CHIMSDF1".utf8)
    static func cacheFolder() -> URL {
        let u = AppState.folder.appendingPathComponent("mesh-cache")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    // Keeping the cache in bounds (2026-12-06: it had grown to 7.5 GB on a nearly full disk: 341 bakes of meshes the tests
    // write to temporary folders, each run a new file, and 8 in an old format that could never be read again):
    // a mesh in a temporary folder is never cached; at launch, files of another format version go; after every write the
    // folder is kept under `cap`, the least recently used files going first (never `keep`).
    static func cacheable(_ file: String) -> Bool {
        let tmp = [NSTemporaryDirectory(), "/tmp/", "/private/tmp/", "/private/var/folders/", "/var/folders/"]
        return !tmp.contains { !$0.isEmpty && file.hasPrefix($0) }
    }
    static func tidyCache(cap: Int64 = 4_000_000_000, keep: Set<String> = []) {
        let dir = cacheFolder()
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        var files: [(url: URL, size: Int64, used: Date)] = []
        for n in names where n.hasSuffix(".sdf") || n.hasSuffix(".sdf.part") {
            let u = dir.appendingPathComponent(n)
            if n.hasSuffix(".part") { try? fm.removeItem(at: u); continue }               // a write that never finished
            if let fh = try? FileHandle(forReadingFrom: u), let head = try? fh.read(upToCount: 12) {
                try? fh.close()
                let ok = head.count == 12 && Array(head.prefix(8)) == magic
                    && head.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: Int32.self) } == Int32(bakeFormatVersion)
                if !ok { try? fm.removeItem(at: u); continue }
            }
            let v = try? u.resourceValues(forKeys: [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey])
            files.append((u, Int64(v?.fileSize ?? 0), v?.contentAccessDate ?? v?.contentModificationDate ?? .distantPast))
        }
        var total = files.reduce(Int64(0)) { $0 + $1.size }
        for f in files.sorted(by: { $0.used < $1.used }) where total > cap {
            if keep.contains(f.url.deletingPathExtension().lastPathComponent) { continue }
            try? fm.removeItem(at: f.url)
            total -= f.size
        }
    }
    // the same file (path, size, date) at the same resolution and bake version gives the same key
    static func cacheKey(file: String, resolution: Int) -> String {
        let a = (try? FileManager.default.attributesOfItem(atPath: file)) ?? [:]
        let size = (a[.size] as? NSNumber)?.int64Value ?? 0
        let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        // a point cloud's field also depends on how it is made (PointCloud.swift): its formula's version and the smoothing
        let cloud = PointCloud.isCloud(URL(fileURLWithPath: file)) ? "|cloud\(CloudBaker.version)|h\(CloudBaker.smoothing)" : ""
        let s = "\(file)|\(size)|\(Int64(date))|\(resolution)|v\(bakeFormatVersion)" + cloud
        return SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined().prefix(24).lowercased()
    }
    func write(to url: URL) throws {
        var head = Data(Self.magic)
        func i32(_ v: Int32) { var x = v; head.append(Data(bytes: &x, count: 4)) }
        func f32(_ v: Float) { var x = v; head.append(Data(bytes: &x, count: 4)) }
        i32(Int32(bakeFormatVersion)); i32(Int32(resolution)); i32(Int32(triangles)); i32(Int32(brickCount))
        i32(Int32(bitPattern: UInt32(bricks.length / 54)))      // 27-value units of brick data (format 3: bricks at levels)
        for a in 0..<3 { i32(grid.cells[a]) }
        for a in 0..<3 { f32(grid.gridMin[a]) }
        f32(grid.cell)
        for a in 0..<3 { f32(grid.centre[a]) }
        for a in 0..<3 { f32(grid.half[a]) }
        let tmp = url.appendingPathExtension("part")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmp)
        try fh.write(contentsOf: head)
        for b in [index, coarse, bricks] {
            var o = 0
            while o < b.length {                              // in pieces: never a second full copy in memory
                let n = min(64 << 20, b.length - o)
                try fh.write(contentsOf: Data(bytesNoCopy: b.contents() + o, count: n, deallocator: .none))
                o += n
            }
        }
        try fh.close()
        _ = try? FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: tmp, to: url)
    }
    static func read(_ url: URL, key: String, device: MTLDevice) -> MeshVolume? {
        guard let fh = try? FileHandle(forReadingFrom: url), let head = try? fh.read(upToCount: 8 + 4 * 18), head.count == 8 + 4 * 18,
              Array(head.prefix(8)) == magic else { return nil }
        defer { try? fh.close() }
        let v0 = head.withUnsafeBytes { raw in (0..<18).map { raw.loadUnaligned(fromByteOffset: 8 + 4 * $0, as: UInt32.self) } }
        // header: version, resolution, triangles, bricks, the bricks' 27-value units, then the grid (fields 4-16 as before)
        let units = Int(v0[4])
        let v = Array(v0.prefix(4)) + Array(v0.dropFirst(5))
        let iv = { (k: Int) in Int32(bitPattern: v[k]) }, fv = { (k: Int) in Float(bitPattern: v[k]) }
        guard iv(0) == Int32(bakeFormatVersion) else { return nil }
        var g = MeshGrid(lo: .zero, hi: .one, resolution: 64)
        g.cells = SIMD3(iv(4), iv(5), iv(6)); g.gridMin = SIMD3(fv(7), fv(8), fv(9)); g.cell = fv(10)
        g.centre = SIMD3(fv(11), fv(12), fv(13)); g.half = SIMD3(fv(14), fv(15), fv(16))
        let B = g.bricks, brickCount = Int(iv(3))
        guard B.x > 0, B.y > 0, B.z > 0, brickCount >= 0, units >= 0, units <= brickCount * 27 else { return nil }
        let nIndex = Int(B.x) * Int(B.y) * Int(B.z) * 4, nCoarse = Int(B.x + 1) * Int(B.y + 1) * Int(B.z + 1) * 2, nBricks = max(units, 1) * 54
        func load(_ n: Int, _ real: Int) -> MTLBuffer? {
            guard let b = device.makeBuffer(length: n, options: .storageModeShared) else { return nil }
            var o = 0
            while o < real {
                guard let chunk = try? fh.read(upToCount: min(64 << 20, real - o)), !chunk.isEmpty else { return nil }
                chunk.withUnsafeBytes { b.contents().advanced(by: o).copyMemory(from: $0.baseAddress!, byteCount: chunk.count) }
                o += chunk.count
            }
            return b
        }
        guard let ib = load(nIndex, nIndex), let cb = load(nCoarse, nCoarse), let bb = load(nBricks, units * 54) else { return nil }
        return MeshVolume(key: key, resolution: Int(iv(1)), grid: g, triangles: Int(iv(2)), brickCount: brickCount, index: ib, coarse: cb, bricks: bb)
    }
}

// ============================================================================ baking
enum MeshBaker {
    static let band: Float = 4                  // every point within this many cells of the surface is stored exactly

    // A BVH over the triangles (median splits along the widest axis, up to 4 triangles a leaf), flattened depth first so a
    // node's left child is the next node. Each node also carries what the fast winding number needs: the sum of its
    // triangles' area vectors, their area-weighted centre, and the radius of a ball around that centre holding the node.
    // GPU layout, 4 float4 a node: (lo, first-or-right), (hi, count), (area vector, radius), (centre, 0).
    static func buildBVH(_ v: [SIMD3<Float>]) -> (nodes: [SIMD4<Float>], tris: [SIMD4<Float>]) {
        let nt = v.count / 3
        var tlo = [SIMD3<Float>](repeating: .zero, count: nt), thi = tlo, cen = tlo
        for t in 0..<nt {
            let a = v[3 * t], b = v[3 * t + 1], c = v[3 * t + 2]
            tlo[t] = simd_min(simd_min(a, b), c); thi[t] = simd_max(simd_max(a, b), c); cen[t] = (tlo[t] + thi[t]) * 0.5
        }
        var idx = (0..<nt).map { Int32($0) }
        var nlo: [SIMD3<Float>] = [], nhi: [SIMD3<Float>] = [], link: [UInt32] = [], count: [UInt32] = []
        let cap = max(1, 2 * nt / 3 + 8)
        nlo.reserveCapacity(cap); nhi.reserveCapacity(cap); link.reserveCapacity(cap); count.reserveCapacity(cap)
        struct Task { var s: Int; var e: Int; var parent: Int }       // parent >= 0: this is that node's right child
        var stack = [Task(s: 0, e: nt, parent: -1)]
        idx.withUnsafeMutableBufferPointer { ip in
            tlo.withUnsafeBufferPointer { lp in thi.withUnsafeBufferPointer { hp in cen.withUnsafeBufferPointer { cp in
                while let task = stack.popLast() {
                    let ni = nlo.count
                    if task.parent >= 0 { link[task.parent] = UInt32(ni) }
                    var lo = SIMD3<Float>(repeating: .infinity), hi = -lo, clo = lo, chi = hi
                    for k in task.s..<task.e {
                        let t = Int(ip[k])
                        lo = simd_min(lo, lp[t]); hi = simd_max(hi, hp[t]); clo = simd_min(clo, cp[t]); chi = simd_max(chi, cp[t])
                    }
                    nlo.append(lo); nhi.append(hi)
                    let n = task.e - task.s
                    if n <= 4 { link.append(UInt32(task.s)); count.append(UInt32(n)); continue }
                    link.append(0); count.append(0)
                    let ext = chi - clo
                    let axis = ext.x >= ext.y && ext.x >= ext.z ? 0 : (ext.y >= ext.z ? 1 : 2)
                    let mid = (task.s + task.e) / 2
                    if ext[axis] > 0 {                                   // nth_element: the median along the axis lands at mid
                        var l = task.s, r = task.e - 1
                        while l < r {
                            let pivot = cp[Int(ip[(l + r) / 2])][axis]
                            var i = l, j = r
                            while i <= j {
                                while cp[Int(ip[i])][axis] < pivot { i += 1 }
                                while cp[Int(ip[j])][axis] > pivot { j -= 1 }
                                if i <= j { ip.swapAt(i, j); i += 1; j -= 1 }
                            }
                            if mid <= j { r = j } else if mid >= i { l = i } else { break }
                        }
                    }
                    stack.append(Task(s: mid, e: task.e, parent: ni))   // right: popped after the whole left subtree
                    stack.append(Task(s: task.s, e: mid, parent: -1))   // left: the very next node
                }
            } } }
        }
        let nn = nlo.count
        var nvec = [SIMD3<Float>](repeating: .zero, count: nn), area = [Float](repeating: 0, count: nn), ctr = nvec
        for i in stride(from: nn - 1, through: 0, by: -1) {               // children come after parents: go backwards
            if count[i] > 0 {
                var N = SIMD3<Float>.zero, A: Float = 0, P = SIMD3<Float>.zero
                for k in Int(link[i])..<(Int(link[i]) + Int(count[i])) {
                    let t = Int(idx[k])
                    let a = v[3 * t], b = v[3 * t + 1], c = v[3 * t + 2]
                    let nv = 0.5 * simd_cross(b - a, c - a), ar = simd_length(nv)
                    N += nv; A += ar; P += ar * (a + b + c) / 3
                }
                nvec[i] = N; area[i] = A; ctr[i] = A > 0 ? P / A : (nlo[i] + nhi[i]) * 0.5
            } else {
                let l = i + 1, r = Int(link[i])
                nvec[i] = nvec[l] + nvec[r]; area[i] = area[l] + area[r]
                ctr[i] = area[i] > 0 ? (area[l] * ctr[l] + area[r] * ctr[r]) / area[i] : (nlo[i] + nhi[i]) * 0.5
            }
        }
        var nodes = [SIMD4<Float>](repeating: .zero, count: nn * 4)
        for i in 0..<nn {
            var r: Float = 0
            for k in 0..<8 {
                let corner = SIMD3(k & 1 == 0 ? nlo[i].x : nhi[i].x, k & 2 == 0 ? nlo[i].y : nhi[i].y, k & 4 == 0 ? nlo[i].z : nhi[i].z)
                r = max(r, simd_length(corner - ctr[i]))
            }
            nodes[4 * i] = SIMD4(nlo[i], Float(bitPattern: link[i]))
            nodes[4 * i + 1] = SIMD4(nhi[i], Float(bitPattern: count[i]))
            nodes[4 * i + 2] = SIMD4(nvec[i], r)
            nodes[4 * i + 3] = SIMD4(ctr[i], 0)
        }
        var tris = [SIMD4<Float>](repeating: .zero, count: nt * 3)
        for k in 0..<nt {
            let t = Int(idx[k])
            tris[3 * k] = SIMD4(v[3 * t], 0); tris[3 * k + 1] = SIMD4(v[3 * t + 1], 0); tris[3 * k + 2] = SIMD4(v[3 * t + 2], 0)
        }
        return (nodes, tris)
    }

    // Must match `struct BakeParams` in Shaders.metal.
    struct BakeParams { var a = SIMD4<Int32>.zero; var dims = SIMD4<Int32>.zero }

    static func bake(tris v: [SIMD3<Float>], resolution: Int, key: String, device: MTLDevice,
                     progress: (Double, String) -> Void) throws -> MeshVolume {
        try bake(parts: [v], resolution: resolution, key: key, device: device, progress: progress)
    }
    // parts: each a solid of its own, corners in the mesh's own units. progress(fraction, what) is called from this thread.
    static func bake(parts: [[SIMD3<Float>]], resolution: Int, key: String, device: MTLDevice,
                     progress: (Double, String) -> Void) throws -> MeshVolume {
        let parts = parts.filter { $0.count >= 3 }
        let v = parts.flatMap { $0 }
        let (lo, hi) = MeshFile.bounds(v)
        guard lo.x.isFinite, hi.x >= lo.x else { throw MeshError.empty }
        let grid = MeshGrid(lo: lo, hi: hi, resolution: resolution)
        let B = grid.bricks
        // corners in grid cells, so all the GPU maths (and every stored distance) is in cells
        let inv = 1 / grid.cell
        progress(0.01, "sorting \(v.count / 3) triangles in \(parts.count) part\(parts.count == 1 ? "" : "s")")
        // one BVH per part, all in one node list: child and triangle numbers are shifted to where each part lands. The part
        // table is two float4 per part: (box lo, root node), (box hi, 0).
        var allNodes: [SIMD4<Float>] = [], allTris: [SIMD4<Float>] = [], table: [SIMD4<Float>] = []
        for part in parts {
            let bvh = buildBVH(part.map { ($0 - grid.gridMin) * inv })
            let nodeOff = UInt32(allNodes.count / 4), triOff = UInt32(allTris.count / 3)
            var nodes = bvh.nodes
            for i in 0..<(nodes.count / 4) {
                let count = nodes[4 * i + 1].w.bitPattern, link = nodes[4 * i].w.bitPattern
                nodes[4 * i].w = Float(bitPattern: link + (count > 0 ? triOff : nodeOff))
            }
            table.append(SIMD4(nodes[0].x, nodes[0].y, nodes[0].z, Float(bitPattern: nodeOff)))
            table.append(SIMD4(nodes[1].x, nodes[1].y, nodes[1].z, 0))
            allNodes += nodes
            allTris += bvh.tris
        }
        guard let lib = device.makeDefaultLibrary(), let fn = lib.makeFunction(name: "meshBakeKernel"),
              let pipe = try? device.makeComputePipelineState(function: fn), let queue = device.makeCommandQueue(),
              let nodeBuf = device.makeBuffer(bytes: allNodes, length: allNodes.count * 16, options: .storageModeShared),
              let triBuf = device.makeBuffer(bytes: allTris, length: max(allTris.count, 1) * 16, options: .storageModeShared),
              let partBuf = device.makeBuffer(bytes: table, length: table.count * 16, options: .storageModeShared) else {
            throw MeshError.gpu("couldn't set up the bake")
        }
        // runs `count` points of one kind in short GPU jobs (about 40 ms each, a breath between) so the Mac stays usable
        func run(mode: Int32, count: Int, outF: MTLBuffer?, outH: MTLBuffer?, list: MTLBuffer?, from p0: Double, to p1: Double, what: String) throws {
            var first = 0, chunk = 8192
            while first < count {
                let n = min(chunk, count - first)
                guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { throw MeshError.gpu("no command buffer") }
                var p = BakeParams(a: SIMD4(mode, Int32(n), Int32(truncatingIfNeeded: first), Int32(parts.count)), dims: SIMD4(B.x, B.y, B.z, 0))
                enc.setComputePipelineState(pipe)
                enc.setBuffer(nodeBuf, offset: 0, index: 0)
                enc.setBuffer(triBuf, offset: 0, index: 1)
                enc.setBytes(&p, length: MemoryLayout<BakeParams>.stride, index: 2)
                enc.setBuffer(list ?? nodeBuf, offset: 0, index: 3)
                enc.setBuffer(outF ?? nodeBuf, offset: 0, index: 4)
                enc.setBuffer(outH ?? nodeBuf, offset: 0, index: 5)
                enc.setBuffer(partBuf, offset: 0, index: 6)
                enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
                enc.endEncoding()
                cmd.commit()
                cmd.waitUntilCompleted()
                if let e = cmd.error { throw MeshError.gpu(e.localizedDescription) }
                let ms = max((cmd.gpuEndTime - cmd.gpuStartTime) * 1000, 0.05)
                chunk = max(1024, min(4 << 20, Int(Double(n) * 40 / ms)))
                first += n
                progress(p0 + (p1 - p0) * Double(first) / Double(max(count, 1)), what)
                usleep(3000)
            }
        }
        // 1. the coarse grid: signed distance at every brick corner
        let cdim = SIMD3<Int>(Int(B.x) + 1, Int(B.y) + 1, Int(B.z) + 1)
        let nCoarse = cdim.x * cdim.y * cdim.z
        // the memory governor (Memory.swift): the coarse pass's own buffers first, the kept bricks below
        let budget = MemoryGovernor.jobBudget(), nBr0 = Int64(B.x) * Int64(B.y) * Int64(B.z)
        if Int64(nCoarse) * 6 + nBr0 * 8 > budget {
            throw MeshError.format("Too fine for the memory free now: its coarse grid alone needs \(MemoryGovernor.gb(Int64(nCoarse) * 6 + nBr0 * 8)), the budget is \(MemoryGovernor.gb(budget)). Pick a lower resolution.")
        }
        guard let coarseF = device.makeBuffer(length: nCoarse * 4, options: .storageModeShared) else { throw MeshError.gpu("out of memory") }
        try run(mode: 0, count: nCoarse, outF: coarseF, outH: nil, list: nil, from: 0.03, to: 0.12, what: "coarse grid")
        // 2. which bricks are near the surface: unsigned distance at each brick's centre
        let nB = Int(B.x) * Int(B.y) * Int(B.z)
        guard let centreF = device.makeBuffer(length: nB * 4, options: .storageModeShared) else { throw MeshError.gpu("out of memory") }
        try run(mode: 1, count: nB, outF: centreF, outH: nil, list: nil, from: 0.12, to: 0.2, what: "finding the surface")
        // a brick is kept when some point in it could be within `band` cells of the surface (its centre is within half
        // its diagonal, 4 * sqrt 3, plus the band)
        let reach: Float = 4 * Float(3).squareRoot() + band + 0.5
        let cd = centreF.contents().bindMemory(to: Float.self, capacity: nB)
        var list: [UInt32] = []
        for i in 0..<nB where cd[i] <= reach { list.append(UInt32(i)) }
        guard let indexBuf = device.makeBuffer(length: nB * 4, options: .storageModeShared) else { throw MeshError.gpu("out of memory") }
        let ix = indexBuf.contents().bindMemory(to: UInt32.self, capacity: nB)
        memset(indexBuf.contents(), 0, nB * 4)
        for (k, b) in list.enumerated() { ix[Int(b)] = BrickCode.entry(level: 0, unit: k * 27) }      // Adaptive.swift
        // 3. every point of every kept brick
        guard list.count * 729 < Int(Int32.max) else { throw MeshError.format("Too fine: \(list.count) bricks. Pick a lower resolution.") }
        let need = Int64(list.count) * (1458 * 2 + 4) + Int64(nCoarse) * 2 + Int64(nB) * 4      // x2 and the 2nd index: compaction (Adaptive.swift)
        if need > MemoryGovernor.jobBudget() {
            throw MeshError.format("Too fine for the memory free now: \(list.count) bricks need \(MemoryGovernor.gb(need)), the budget is \(MemoryGovernor.gb(MemoryGovernor.jobBudget())). Pick a lower resolution.")
        }
        guard let listBuf = device.makeBuffer(bytes: list.isEmpty ? [0] : list, length: max(list.count, 1) * 4, options: .storageModeShared),
              let brickBuf = device.makeBuffer(length: max(list.count, 1) * 729 * 2, options: .storageModeShared) else {
            throw MeshError.gpu("not enough memory for \(list.count) bricks")
        }
        try run(mode: 2, count: list.count * 729, outF: nil, outH: brickBuf, list: listBuf, from: 0.2, to: 0.99,
                what: "\(list.count) surface bricks")
        // the coarse grid as Float16
        guard let coarseH = device.makeBuffer(length: nCoarse * 2, options: .storageModeShared) else { throw MeshError.gpu("out of memory") }
        let cf = coarseF.contents().bindMemory(to: Float.self, capacity: nCoarse), ch = coarseH.contents().bindMemory(to: Float16.self, capacity: nCoarse)
        for i in 0..<nCoarse { ch[i] = Float16(max(-60000, min(60000, cf[i]))) }
        let full = MeshVolume(key: key, resolution: resolution, grid: grid, triangles: v.count / 3, brickCount: list.count,
                              index: indexBuf, coarse: coarseH, bricks: brickBuf)
        return full.compacted(device: device)?.volume ?? full                      // adaptive bricks (Adaptive.swift)
    }

    // A rough size for the import dialog: kept bricks are about the surface area in bricks times the shell's thickness.
    static func estimateBytes(tris v: [SIMD3<Float>], resolution: Int) -> Int {
        let (lo, hi) = MeshFile.bounds(v)
        let g = MeshGrid(lo: lo, hi: hi, resolution: resolution)
        var area: Double = 0
        for t in stride(from: 0, to: v.count - 2, by: 3) { area += Double(simd_length(simd_cross(v[t + 1] - v[t], v[t + 2] - v[t]))) / 2 }
        let cellsSq = area / Double(g.cell * g.cell)
        let bricks = min(cellsSq / 64 * 2.6, Double(g.bricks.x) * Double(g.bricks.y) * Double(g.bricks.z))
        let fixed = Double(g.bricks.x) * Double(g.bricks.y) * Double(g.bricks.z) * 6
        return Int(bricks * 1458 + fixed)
    }
}

// a scene's mesh file, baked: a point cloud through CloudBaker (PointCloud.swift), anything else through its triangles
extension MeshBaker {
    static func bakeFile(file: String, preread: [[SIMD3<Float>]]?, resolution: Int, key: String, device: MTLDevice,
                         log: ((String) -> Void)? = nil, progress: @escaping (Double, String) -> Void) throws -> MeshVolume {
        let url = URL(fileURLWithPath: file)
        if PointCloud.isCloud(url) {
            return try CloudBaker.bake(PointCloud.load(url), resolution: resolution, key: key, device: device, log: log ?? { print($0) }, progress: progress)
        }
        return try bake(parts: preread ?? MeshFile.loadParts(url), resolution: resolution, key: key, device: device, progress: progress)
    }
}

// ============================================================================ the meshes in use
// Keeps one baked volume per mesh in the scene; loads it from disk, or bakes it in the background. Called on the main
// thread; bakes run one at a time on their own queue.
final class MeshLibrary {
    let device: MTLDevice?
    private(set) var volumes: [String: MeshVolume] = [:]      // by MeshRef.id
    private(set) var version = 0                              // bumps whenever a volume arrives or goes
    private(set) var progress: [String: (Double, String)] = [:]
    private(set) var errors: [String: String] = [:]
    private var pending: [String: String] = [:]               // ref id -> cache key being baked
    private var preread: [String: [[SIMD3<Float>]]] = [:]     // parts already read at import, by file path
    private let work = DispatchQueue(label: "chimera.mesh-bake", qos: .userInitiated)
    var onChange: (() -> Void)?

    init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) { self.device = device }
    private static var tidied = false
    static func tidyOnce() { if !tidied { tidied = true; DispatchQueue.global(qos: .utility).async { MeshVolume.tidyCache() } } }   // once a launch

    func remember(_ parts: [[SIMD3<Float>]], for file: String) { preread[file] = parts }

    var statusText: String? {
        if let e = progress.first { return String(format: "Baking %@: %.0f%% (%@)", names[e.key] ?? "mesh", e.value.0 * 100, e.value.1) }
        if let e = errors.first { return "\(names[e.key] ?? "mesh"): \(e.value)" }
        return nil
    }
    private var names: [String: String] = [:]

    // make the library match the scene's meshes: drop what's gone, load or bake what's new
    func sync(_ refs: [MeshRef]) {
        guard let device else { return }
        let ids = Set(refs.map(\.id))
        var changed = false
        for id in volumes.keys where !ids.contains(id) && !id.hasPrefix(GroupBaker.prefix) { volumes[id] = nil; changed = true }   // baked groups are GroupBakes' own
        for r in refs {
            names[r.id] = r.name
            let key = MeshVolume.cacheKey(file: r.file, resolution: r.resolution)
            if volumes[r.id]?.key == key || pending[r.id] == key || errors[r.id] != nil { continue }
            if volumes[r.id] != nil { volumes[r.id] = nil; changed = true }
            let url = MeshVolume.cacheFolder().appendingPathComponent(key + ".sdf")
            if FileManager.default.fileExists(atPath: url.path), let v = MeshVolume.read(url, key: key, device: device) {
                volumes[r.id] = v; changed = true
                continue
            }
            pending[r.id] = key
            progress[r.id] = (0, "reading the file")
            let tris = preread[r.file]
            work.async { [weak self] in
                let result: Result<MeshVolume, Error> = Result {
                    var lastShown = 0.0
                    let v = try MeshBaker.bakeFile(file: r.file, preread: tris, resolution: r.resolution, key: key, device: device) { f, what in
                        guard f - lastShown > 0.005 || f >= 0.99 else { return }
                        lastShown = f
                        DispatchQueue.main.async { if self?.pending[r.id] == key { self?.progress[r.id] = (f, what); self?.onChange?() } }
                    }
                    if MeshVolume.cacheable(r.file) { try? v.write(to: url); MeshVolume.tidyCache(keep: [key]) }
                    return v
                }
                DispatchQueue.main.async {
                    guard let self, self.pending[r.id] == key else { return }
                    self.pending[r.id] = nil
                    self.progress[r.id] = nil
                    switch result {
                    case .success(let v): self.volumes[r.id] = v; self.preread[r.file] = nil
                    case .failure(let e): self.errors[r.id] = e.localizedDescription
                    }
                    self.version += 1
                    self.onChange?()
                }
            }
        }
        if changed { version += 1; onChange?() }
    }

    // headless: load or bake every mesh before returning
    func syncNow(_ refs: [MeshRef], log: ((String) -> Void)? = nil) {
        guard let device else { return }
        for r in refs {
            let key = MeshVolume.cacheKey(file: r.file, resolution: r.resolution)
            if volumes[r.id]?.key == key { continue }
            let url = MeshVolume.cacheFolder().appendingPathComponent(key + ".sdf")
            if let v = MeshVolume.read(url, key: key, device: device) { volumes[r.id] = v; continue }
            do {
                let t0 = Date()
                let v = try MeshBaker.bakeFile(file: r.file, preread: preread[r.file], resolution: r.resolution, key: key, device: device, log: log) { _, _ in }
                log?(String(format: "baked %@ at %d: %d triangles, %d of %d bricks kept, %.0f MB, %.1f s", r.name, r.resolution, v.triangles,
                            v.brickCount, Int(v.grid.bricks.x * v.grid.bricks.y * v.grid.bricks.z), Double(v.bytes) / 1e6, Date().timeIntervalSince(t0)))
                if MeshVolume.cacheable(r.file) { try? v.write(to: url); MeshVolume.tidyCache(keep: [key]) }
                volumes[r.id] = v
            } catch { errors[r.id] = error.localizedDescription; log?("\(r.name): \(error.localizedDescription)") }
        }
        version += 1
    }

    // put a volume in directly (the self-test bakes meshes made in memory)
    func insert(_ v: MeshVolume, for id: String) { volumes[id] = v; version += 1; onChange?() }
    func remove(_ id: String) { guard volumes[id] != nil else { return }; volumes[id] = nil; version += 1; onChange?() }
}

// Must match `struct MeshInfo` in Shaders.metal: 5 x 16 bytes, then the three GPU addresses and padding.
struct MeshInfoGPU {
    var a = SIMD4<Float>.zero          // grid corner (mesh units), cell size
    var b = SIMD4<Float>.zero          // mesh centre
    var c = SIMD4<Float>.zero          // mesh half size
    var d = SIMD4<UInt32>.zero         // grid cells
    var e = SIMD4<UInt32>.zero         // bricks
    var index: UInt64 = 0
    var coarse: UInt64 = 0
    var bricks: UInt64 = 0
    var pad: UInt64 = 0
    init() {}
    init(_ v: MeshVolume) {
        let g = v.grid
        a = SIMD4(g.gridMin, g.cell); b = SIMD4(g.centre, 0); c = SIMD4(g.half, 0)
        d = SIMD4(UInt32(g.cells.x), UInt32(g.cells.y), UInt32(g.cells.z), 0)
        e = SIMD4(UInt32(g.bricks.x), UInt32(g.bricks.y), UInt32(g.bricks.z), 0)
        index = v.index.gpuAddress; coarse = v.coarse.gpuAddress; bricks = v.bricks.gpuAddress
    }
}

// ============================================================================ test meshes, made in memory
enum TestMesh {
    // a sphere: an icosahedron split `levels` times, the corners pushed onto the sphere; outward-facing
    static func sphere(radius: Float, levels: Int) -> [SIMD3<Float>] {
        let t: Float = (1 + Float(5).squareRoot()) / 2
        var v: [SIMD3<Float>] = [[-1, t, 0], [1, t, 0], [-1, -t, 0], [1, -t, 0], [0, -1, t], [0, 1, t], [0, -1, -t], [0, 1, -t],
                                 [t, 0, -1], [t, 0, 1], [-t, 0, -1], [-t, 0, 1]].map { simd_normalize($0) }
        var f: [(Int, Int, Int)] = [(0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11), (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
                                    (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9), (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1)]
        for _ in 0..<levels {
            var mids: [Int64: Int] = [:]
            func mid(_ a: Int, _ b: Int) -> Int {
                let k = Int64(min(a, b)) << 32 | Int64(max(a, b))
                if let m = mids[k] { return m }
                v.append(simd_normalize(v[a] + v[b])); mids[k] = v.count - 1
                return v.count - 1
            }
            var g: [(Int, Int, Int)] = []
            for (a, b, c) in f {
                let ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
                g += [(a, ab, ca), (b, bc, ab), (c, ca, bc), (ab, bc, ca)]
            }
            f = g
        }
        return f.flatMap { [v[$0.0] * radius, v[$0.1] * radius, v[$0.2] * radius] }
    }
    // a box with half size h, outward-facing; drop one face (0..5) to make it open
    static func box(_ h: SIMD3<Float>, missing: Int? = nil) -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        for axis in 0..<3 { for s in [Float(-1), 1] {
            let face = axis * 2 + (s > 0 ? 1 : 0)
            if face == missing { continue }
            let u = (axis + 1) % 3, w = (axis + 2) % 3
            func p(_ a: Float, _ b: Float) -> SIMD3<Float> { var q = SIMD3<Float>.zero; q[axis] = s * h[axis]; q[u] = a * h[u]; q[w] = b * h[w]; return q }
            if s > 0 { out += [p(-1, -1), p(1, -1), p(1, 1), p(-1, -1), p(1, 1), p(-1, 1)] }
            else { out += [p(-1, -1), p(1, 1), p(1, -1), p(-1, -1), p(-1, 1), p(1, 1)] }
        } }
        return out
    }
}
