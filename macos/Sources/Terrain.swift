// Chimera Modeler (macOS): terrain (asked for 2026-12-06: "a modeler that Ryan Bliss used that could do mountains and
// procedurally generated trees and forests... we should get all that baked into this"; his tools: Vue, Gaea, World
// Machine). A `terrain` part is a heightfield standing in its box, made the way those tools make one:
// 1. Shape: noise. Ridged multifractal (Musgrave: sharp crests, each octave weighted by the one before) blended with fBm,
//    the domain warped by fBm (bent, folded ranges instead of noise blobs); an edge mask (island, fade or a cut block).
// 2. Hydraulic erosion: hundreds of thousands of raindrops (H. T. Beyer, "Implementation of a method for hydraulic erosion",
//    2015, the droplet method Gaea-style tools build on): each runs downhill with inertia, picks up sediment while its
//    capacity (speed x water x slope) allows and drops it where it slows, carving gullies, ridges and fans. Two maps come
//    out of it: FLOW (how much water passed: the drainage channels) and DEPOSIT (where sediment settled: the fans).
// 3. Thermal erosion: material slides off slopes steeper than the talus angle (scree), softening cliffs into ramps.
// 4. Painting (Shaders.metal, when "Paint" is on): by slope, height, flow and deposit, as Gaea's selectors do: rock on
//    steep ground, grass or scrub on gentle ground, darker soil in the channels, pale sediment in the fans, snow above the
//    snow line on all but the steepest faces, sand near the water.
// The field is 512 x 512, heights 0...1 across the part's height; it depends only on the spec (never the part's size), so
// sizing a terrain is instant. Made on a background queue and cached (TerrainLibrary).
import Foundation
import simd

struct TerrainSpec: Codable, Equatable {
    var seed = 1
    var features = 3.0        // big features across the terrain (1 = one massif ... 8 = many small hills)
    var roughness = 0.5       // how much each finer octave keeps (fBm gain)
    var ridges = 0.65         // 0 = rounded hills, 1 = all ridges and peaks
    var warp = 0.35           // bend the ranges
    var erosion = 0.6         // raindrops: 0 none ... 1 = 350,000
    var scree = 0.4           // thermal erosion: 0 none ... 1 strong (gentler talus, more passes)
    var edge = "island"       // island | fade | block
    var look = "alpine"       // alpine | desert | volcanic | arctic | plain (the part's own colour, shaded only)
    var snow = 0.72           // the snow line, as a fraction of the height (1 = no snow)
    init() {}
    enum CodingKeys: String, CodingKey { case seed, features, roughness, ridges, warp, erosion, scree, edge, look, snow }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func n(_ k: CodingKeys, _ def: Double, _ lo: Double, _ hi: Double) -> Double { min(max(((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil) ?? def, lo), hi) }
        seed = Int(n(.seed, 1, -1e9, 1e9)); features = n(.features, 3, 0.5, 16); roughness = n(.roughness, 0.5, 0.2, 0.8)
        ridges = n(.ridges, 0.65, 0, 1); warp = n(.warp, 0.35, 0, 1); erosion = n(.erosion, 0.6, 0, 1); scree = n(.scree, 0.4, 0, 1)
        snow = n(.snow, 0.72, 0, 1)
        if let v = (try? c.decodeIfPresent(String.self, forKey: .edge)) ?? nil, terrainEdges.contains(v) { edge = v }
        if let v = (try? c.decodeIfPresent(String.self, forKey: .look)) ?? nil, terrainLooks.contains(v) { look = v }
    }
}
let terrainEdges = ["island", "fade", "block"]
let terrainLooks = ["alpine", "desert", "volcanic", "arctic", "plain"]

final class TerrainField {
    static let R = 512, tile = 16
    let spec: TerrainSpec
    let res: Int
    private(set) var height: [Float]          // 0...1
    private(set) var flow: [Float] = []       // 0...1 (log of the water that passed)
    private(set) var deposit: [Float] = []    // 0...1
    private(set) var tileGrad: [Float] = []   // per 16 x 16 tile: the steepest slope in it or its neighbours (height per texel)
    private(set) var droplets = 0, erodedVolume = 0.0, depositedVolume = 0.0
    private(set) var seconds = 0.0

    init(_ spec: TerrainSpec, res: Int = TerrainField.R, erode: Bool = true) {
        self.spec = spec; self.res = res
        let t0 = Date()
        height = TerrainField.shape(spec, res)
        flow = [Float](repeating: 0, count: res * res); deposit = flow
        if erode && spec.erosion > 0 { hydraulic() }
        if erode && spec.scree > 0 { thermal() }
        normalise()
        gradients()
        seconds = Date().timeIntervalSince(t0)
    }

    // ------------------------------------------------------------ 1. shape
    static func shape(_ s: TerrainSpec, _ R: Int) -> [Float] {
        let noise = Noise2(seed: UInt64(bitPattern: Int64(s.seed)))
        var h = [Float](repeating: 0, count: R * R)
        let octaves = 9, lac = 2.0, gain = s.roughness
        func fbm(_ x: Double, _ y: Double, _ oct: Int) -> Double {
            var sum = 0.0, f = 1.0, a = 0.5
            for _ in 0..<oct { sum += noise.at(x * f, y * f) * a; f *= lac; a *= gain }
            return sum
        }
        func ridged(_ x: Double, _ y: Double) -> Double {        // Musgrave's ridged multifractal
            var sum = 0.0, f = 1.0, a = 0.5, w = 1.0
            for _ in 0..<octaves {
                var sig = 1 - abs(noise.at(x * f + 31.7, y * f - 12.9))
                sig *= sig * w
                w = min(max(sig * 2, 0), 1)
                sum += sig * a; f *= lac; a *= gain
            }
            return sum
        }
        h.withUnsafeMutableBufferPointer { hp in
            DispatchQueue.concurrentPerform(iterations: R) { j in
                for i in 0..<R {
                    let u = Double(i) / Double(R - 1), v = Double(j) / Double(R - 1)
                    var x = u * s.features, y = v * s.features
                    if s.warp > 0 {                                // bend the ranges: the domain moved by two fBm fields
                        let wx = fbm(x + 5.2, y + 1.3, 5), wy = fbm(x - 8.3, y + 2.8, 5)
                        x += s.warp * 1.6 * wx; y += s.warp * 1.6 * wy
                    }
                    let hills = fbm(x, y, octaves) * 0.9 + 0.5
                    var z = (1 - s.ridges) * hills + s.ridges * ridged(x, y) * 1.1
                    let cu = u * 2 - 1, cv = v * 2 - 1
                    switch s.edge {                                // the edge: an island, a fade to the floor, or a cut block
                    case "island":
                        // a coast warped by noise (no circles), and the land kept rugged down to it: the mask lowers
                        // the ground toward the sea instead of flattening its shape into a cone
                        let r = (cu * cu + cv * cv).squareRoot() * (1 + 0.35 * fbm(u * 2.3 + 40, v * 2.3 - 17, 4))
                        let m = 1 - smooth(0.35, 0.95, r)
                        z = z * (0.35 + 0.65 * m) - 0.55 * (1 - m)
                    case "fade":
                        let e = max(abs(cu), abs(cv))
                        z *= 1 - smooth(0.7, 1.0, e)
                    default: break
                    }
                    hp[j * R + i] = Float(z)
                }
            }
        }
        // 0...1
        let lo = h.min() ?? 0, hi = h.max() ?? 1
        let span = max(hi - lo, 1e-6)
        for k in h.indices { h[k] = (h[k] - lo) / span }
        return h
    }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }

    // ------------------------------------------------------------ 2. hydraulic erosion (Beyer 2015, droplets)
    // Heights are scaled for the droplets as if the field were 512 texels wide and 0...1 spanned `relief` texels of
    // height (a mountain range: about a fifth of its width), so the same spec erodes the same at any resolution.
    private func hydraulic() {
        let R = res
        let relief = Float(R) * 0.18                         // heights in texels for the physics
        var map = height.map { $0 * relief }
        let inertia: Float = 0.05, capacityFactor: Float = 4, minCapacity: Float = 0.01
        let erodeSpeed: Float = 0.3, depositSpeed: Float = 0.3, evaporate: Float = 0.01, gravity: Float = 4
        let maxLife = 40, radius = 3
        // the erosion brush: weights over a disc of radius 3, summing to 1
        var brush: [(Int, Int, Float)] = []
        var wsum: Float = 0
        for dy in -radius...radius { for dx in -radius...radius {
            let d = Float(dx * dx + dy * dy).squareRoot()
            if d <= Float(radius) { let w = 1 - d / Float(radius); brush.append((dx, dy, w)); wsum += w }
        } }
        brush = brush.map { ($0.0, $0.1, $0.2 / wsum) }
        let n = Int(spec.erosion * 350_000 * Double(R * R) / 262_144)
        droplets = n
        var rng = SplitMix(UInt64(bitPattern: Int64(spec.seed)) &+ 0xE705)
        var eroded = 0.0, deposited = 0.0
        map.withUnsafeMutableBufferPointer { H in
        flow.withUnsafeMutableBufferPointer { FL in
        deposit.withUnsafeMutableBufferPointer { DP in
            func sample(_ x: Float, _ y: Float) -> (Float, Float, Float) {   // height and gradient, bilinear in the cell
                let ix = Int(x), iy = Int(y), fx = x - Float(ix), fy = y - Float(iy), k = iy * R + ix
                let a = H[k], b = H[k + 1], c = H[k + R], d = H[k + R + 1]
                let gx = (b - a) * (1 - fy) + (d - c) * fy, gy = (c - a) * (1 - fx) + (d - b) * fx
                return (a * (1 - fx) * (1 - fy) + b * fx * (1 - fy) + c * (1 - fx) * fy + d * fx * fy, gx, gy)
            }
            for _ in 0..<n {
                var x = Float(rng.uniform()) * Float(R - 2), y = Float(rng.uniform()) * Float(R - 2)
                var dx: Float = 0, dy: Float = 0, speed: Float = 1, water: Float = 1, sed: Float = 0
                for _ in 0..<maxLife {
                    let ix = Int(x), iy = Int(y), fx = x - Float(ix), fy = y - Float(iy), cell = iy * R + ix
                    let (h0, gx, gy) = sample(x, y)
                    dx = dx * inertia - gx * (1 - inertia); dy = dy * inertia - gy * (1 - inertia)
                    let len = (dx * dx + dy * dy).squareRoot()
                    if len < 1e-9 { break }
                    dx /= len; dy /= len
                    x += dx; y += dy
                    FL[cell] += water
                    if x < 1 || y < 1 || x >= Float(R - 2) || y >= Float(R - 2) { break }
                    let dh = sample(x, y).0 - h0
                    let cap = max(-dh * speed * water * capacityFactor, minCapacity)
                    if sed > cap || dh > 0 {
                        // drop sediment: all it can into a pit it climbed into, else a share of the excess
                        let amt = dh > 0 ? min(dh, sed) : (sed - cap) * depositSpeed
                        sed -= amt
                        H[cell] += amt * (1 - fx) * (1 - fy); H[cell + 1] += amt * fx * (1 - fy)
                        H[cell + R] += amt * (1 - fx) * fy; H[cell + R + 1] += amt * fx * fy
                        DP[cell] += amt
                        deposited += Double(amt)
                    } else {
                        // take sediment from the brush round the cell, never more than the drop fell
                        let amt = min((cap - sed) * erodeSpeed, -dh)
                        for (bx, by, w) in brush {
                            let cx = ix + bx, cy = iy + by
                            if cx < 0 || cy < 0 || cx >= R || cy >= R { continue }
                            let k = cy * R + cx, take = min(H[k], amt * w)
                            H[k] -= take; sed += take
                            eroded += Double(take)
                        }
                    }
                    speed = max(speed * speed - dh * gravity, 0).squareRoot()   // faster downhill (dh < 0)
                    water *= 1 - evaporate
                }
            }
        } } }
        erodedVolume = eroded / Double(relief); depositedVolume = deposited / Double(relief)
        height = map.map { $0 / relief }
        // the droplet method leaves pockmarks a texel or two wide where drops start and stop (they read as rows of dark
        // dots on slopes): one light 3x3 smoothing, half strength, takes them out and leaves the gullies (much wider)
        var sm = height
        for y in 1..<(R - 1) { for x in 1..<(R - 1) {
            let k = y * R + x
            var a: Float = 0
            for dy in -1...1 { for dx in -1...1 { a += height[k + dy * R + dx] } }
            sm[k] = 0.5 * height[k] + 0.5 * a / 9
        } }
        height = sm
    }

    // ------------------------------------------------------------ 3. thermal erosion (talus)
    // the steepest slope that holds, in height (0...1) per texel: about 42 degrees with no scree down to 19 at full
    // (heights are read as spanning 0.18 of the width, as for the raindrops)
    static func talus(_ scree: Double, _ R: Int) -> Float { Float(0.9 - 0.55 * scree) / Float(R) * 5.5 }
    private func thermal() {
        let R = res
        let talus = Self.talus(spec.scree, R)
        let passes = Int(10 + 40 * spec.scree)
        var h = height
        var next = h
        for _ in 0..<passes {
            next = h
            h.withUnsafeBufferPointer { H in next.withUnsafeMutableBufferPointer { N in
                for y in 1..<(R - 1) { for x in 1..<(R - 1) {
                    let k = y * R + x, hk = H[k]
                    let d0 = hk - H[k - 1], d1 = hk - H[k + 1], d2 = hk - H[k - R], d3 = hk - H[k + R]
                    let e0 = max(d0 - talus, 0) > 0 ? d0 : 0, e1 = max(d1 - talus, 0) > 0 ? d1 : 0
                    let e2 = max(d2 - talus, 0) > 0 ? d2 : 0, e3 = max(d3 - talus, 0) > 0 ? d3 : 0
                    let total = e0 + e1 + e2 + e3
                    if total <= 0 { continue }
                    let move = 0.5 * (max(max(e0, e1), max(e2, e3)) - talus) / total
                    N[k] -= move * total
                    N[k - 1] += move * e0; N[k + 1] += move * e1; N[k - R] += move * e2; N[k + R] += move * e3
                } }
            } }
            h = next
        }
        height = h
    }

    // the shape was made 0...1; erosion keeps its relief (re-stretching it would undo the weathering), only held in the box
    private func normalise() {
        for k in height.indices { height[k] = min(max(height[k], 0), 1) }
        let fm = log(1 + (flow.max() ?? 1))
        for k in flow.indices { flow[k] = log(1 + flow[k]) / max(fm, 1e-6) }
        let dm = deposit.max() ?? 1
        for k in deposit.indices { deposit[k] = min(deposit[k] / max(dm * 0.6, 1e-9), 1) }
    }
    // per tile, the steepest slope of the bilinear surface in it or its 8 neighbours (so a step that leaves the tile is
    // still bounded), in height (0...1) per texel
    private func gradients() {
        let R = res, T = max(R / Self.tile, 1)
        var g = [Float](repeating: 0, count: T * T)
        for y in 0..<(R - 1) { for x in 0..<(R - 1) {
            let k = y * R + x
            let gx = max(abs(height[k + 1] - height[k]), abs(height[k + R + 1] - height[k + R]))
            let gy = max(abs(height[k + R] - height[k]), abs(height[k + R + 1] - height[k + 1]))
            let t = min(y / Self.tile, T - 1) * T + min(x / Self.tile, T - 1)
            g[t] = max(g[t], (gx * gx + gy * gy).squareRoot())
        } }
        var out = g
        for ty in 0..<T { for tx in 0..<T {
            var m: Float = 0
            for dy in -1...1 { for dx in -1...1 { let a = tx + dx, b = ty + dy; if a >= 0 && b >= 0 && a < T && b < T { m = max(m, g[b * T + a]) } } }
            out[ty * T + tx] = m * 1.3 + 1e-4                 // + 30% for the smooth (Catmull-Rom) surface's overshoot
        } }
        tileGrad = out
    }

    private(set) lazy var gpuBlock: [SIMD4<Float>] = gpu()
    // the GPU block: [0] (res, tiles across, look, snow line); then the tiles' slopes, four to a row; then one row a texel:
    // (height, flow, deposit, 0), row-major from (-x, -z)
    func gpu() -> [SIMD4<Float>] {
        let T = max(res / Self.tile, 1)
        var out: [SIMD4<Float>] = [SIMD4(Float(res), Float(T), Float(terrainLooks.firstIndex(of: spec.look) ?? 0), Float(spec.snow))]
        for k in stride(from: 0, to: T * T, by: 4) {
            out.append(SIMD4(tileGrad[k], k + 1 < T * T ? tileGrad[k + 1] : 0, k + 2 < T * T ? tileGrad[k + 2] : 0, k + 3 < T * T ? tileGrad[k + 3] : 0))
        }
        out.reserveCapacity(out.count + res * res)
        for k in 0..<(res * res) { out.append(SIMD4(height[k], flow[k], deposit[k], 0)) }
        return out
    }
    // a flat stand-in while the real one is made
    static func flatGPU() -> [SIMD4<Float>] { [SIMD4(2, 1, 4, 1), SIMD4(1e-4, 0, 0, 0)] + [SIMD4<Float>](repeating: SIMD4(0.02, 0, 0, 0), count: 4) }
    // the CPU's own reading of the surface (Catmull-Rom, as the GPU): height 0...1 at (u, v) in 0...1
    func heightAt(u: Double, v: Double) -> Double {
        let R = res, x = min(max(u, 0), 1) * Double(R - 1), y = min(max(v, 0), 1) * Double(R - 1)
        let ix = Int(floor(x)), iy = Int(floor(y)), fx = x - Double(ix), fy = y - Double(iy)
        func at(_ i: Int, _ j: Int) -> Double { Double(height[min(max(j, 0), R - 1) * R + min(max(i, 0), R - 1)]) }
        func cr(_ p0: Double, _ p1: Double, _ p2: Double, _ p3: Double, _ t: Double) -> Double {
            0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t + (-p0 + 3 * p1 - 3 * p2 + p3) * t * t * t)
        }
        var rows = [Double]()
        for j in -1...2 { rows.append(cr(at(ix - 1, iy + j), at(ix, iy + j), at(ix + 1, iy + j), at(ix + 2, iy + j), fx)) }
        return cr(rows[0], rows[1], rows[2], rows[3], fy)
    }
}

// 2D gradient noise (Perlin's improved noise, quintic fade), seeded permutation; about -1...1
struct Noise2 {
    private var perm = [Int](repeating: 0, count: 512)
    init(seed: UInt64) {
        var p = Array(0..<256)
        var rng = SplitMix(seed &+ 0x5EED)
        for i in stride(from: 255, to: 0, by: -1) { let j = Int(rng.next() % UInt64(i + 1)); p.swapAt(i, j) }
        for i in 0..<512 { perm[i] = p[i & 255] }
    }
    func at(_ x: Double, _ y: Double) -> Double {
        let xf = floor(x), yf = floor(y)
        let xi = Int(xf) & 255, yi = Int(yf) & 255
        let u = x - xf, v = y - yf
        func fade(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        func grad(_ h: Int, _ x: Double, _ y: Double) -> Double {
            switch h & 7 { case 0: return x + y; case 1: return -x + y; case 2: return x - y; case 3: return -x - y
            case 4: return x; case 5: return -x; case 6: return y; default: return -y }
        }
        let a = perm[xi] + yi, b = perm[xi + 1] + yi
        let n00 = grad(perm[a], u, v), n10 = grad(perm[b], u - 1, v), n01 = grad(perm[a + 1], u, v - 1), n11 = grad(perm[b + 1], u - 1, v - 1)
        let fu = fade(u), fv = fade(v)
        return (n00 * (1 - fu) + n10 * fu) * (1 - fv) + (n01 * (1 - fu) + n11 * fu) * fv
    }
}

// The scene's terrains, made on a background queue and kept by spec. While one is being made, its part uses the last
// field it had (or a quick un-eroded one), and the renderer is told when the real one arrives. Headless runs make them
// on the spot, so a render or a check never sees a stand-in.
final class TerrainLibrary {
    private(set) var version = 0
    private var cache: [String: TerrainField] = [:]
    private var order: [String] = []
    private var lastFor: [String: TerrainField] = [:]        // part id -> what it showed last
    private let work = DispatchQueue(label: "chimera.terrain", qos: .userInitiated)
    var synchronous = false
    var onChange: (() -> Void)?
    static let headless: TerrainLibrary = { let l = TerrainLibrary(); l.synchronous = true; return l }()   // for packing outside the app
    private(set) var busy = 0
    static func key(_ s: TerrainSpec) -> String { (try? String(data: JSONEncoder().encode(s), encoding: .utf8) ?? "") ?? "" }
    private func keep(_ k: String, _ f: TerrainField) {
        cache[k] = f; order.removeAll { $0 == k }; order.append(k)
        while order.count > 8 { cache[order.removeFirst()] = nil }
    }
    // the fields for the scene's terrain parts (by part id), asking for any that are missing
    func fields(for parts: [Part]) -> [String: TerrainField] {
        var out: [String: TerrainField] = [:]
        for p in parts where p.type == "terrain" {
            let s = p.terrain ?? TerrainSpec(), k = Self.key(s)
            if let f = cache[k] { out[p.id] = f; lastFor[p.id] = f; wanted[p.id] = nil; continue }
            if synchronous { let f = TerrainField(s); keep(k, f); out[p.id] = f; lastFor[p.id] = f; continue }
            if let f = lastFor[p.id] { out[p.id] = f }
            else { let f = TerrainField(s, res: 256, erode: false); out[p.id] = f; lastFor[p.id] = f }
            wanted[p.id] = (k, s)
        }
        pump()
        return out
    }
    // One terrain is made at a time, and only the newest wish for each part: dragging a slider asks for many shapes, and
    // only the one it stops on gets made (the others are dropped, never queued).
    private var wanted: [String: (String, TerrainSpec)] = [:]
    private var running = false
    private func pump() {
        guard !running, let (id, w) = wanted.first(where: { cache[$0.value.0] == nil }) else { return }
        running = true; busy = 1
        let (k, s) = w
        work.async { [weak self] in
            let f = TerrainField(s)
            DispatchQueue.main.async {
                guard let self else { return }
                self.running = false; self.busy = 0
                self.keep(k, f); self.version += 1
                if self.wanted[id]?.0 == k { self.wanted[id] = nil }
                self.onChange?()
                self.pump()
            }
        }
    }
}
