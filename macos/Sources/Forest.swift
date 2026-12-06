// Chimera Modeler (macOS): forests (asked for 2026-12-06: "procedurally generated trees and forests... get all that
// baked into this"; Vue's EcoSystems and Plant Factory are the models). A `forest` part is a field of trees over its box,
// growing on a terrain part (or the floor):
// - Placement, as an ecosystem painter does it: one slot per cell of a grid `spacing` metres across, jittered (no rows);
//   a slot holds a tree only where the ground allows: not steeper than the slope limit, not above the tree line (and
//   trees shrink toward it), not at the water's edge, and more often where water runs (the terrain's flow map), all
//   seeded so a scene reopens the same. Made on the CPU when the scene is packed (cheap: one record per slot).
// - Drawing: instancing by the grid. At any point the GPU reads only the 3 x 3 slots round it and measures their trees
//   (a layered conifer or a round broadleaf, each scaled and slightly varied), so ten thousand trees cost what nine do.
//   A step never passes half a slot unseen, and above every crown it jumps straight down to the tallest one.
// - Colour: trunk and crown told apart by where the point sits in its tree; crowns vary tree to tree.
import Foundation
import simd

struct ForestSpec: Codable, Equatable {
    var kind = "conifer"      // conifer | broadleaf | mixed
    var on = ""               // the terrain part it grows on ("" = the floor at its box's bottom)
    var spacing = 4.0         // metres between tree slots
    var height = 9.0          // a grown tree (m)
    var variation = 0.35      // size spread, 0 ... 1
    var density = 0.75        // share of good slots that hold a tree
    var treeline = 0.62       // the highest ground trees grow on, as a share of the terrain's height
    var maxSlope = 32.0       // degrees: steeper ground stays bare
    var moisture = 0.5        // how much trees favour where water runs, 0 ... 1
    var seed = 1
    init() {}
    enum CodingKeys: String, CodingKey { case kind, on, spacing, height, variation, density, treeline, maxSlope, moisture, seed }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func n(_ k: CodingKeys, _ def: Double, _ lo: Double, _ hi: Double) -> Double { min(max(((try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil) ?? def, lo), hi) }
        if let v = (try? c.decodeIfPresent(String.self, forKey: .kind)) ?? nil, forestKinds.contains(v) { kind = v }
        on = String((((try? c.decodeIfPresent(String.self, forKey: .on)) ?? nil) ?? "").prefix(40))
        spacing = n(.spacing, 4, 0.3, 100); height = n(.height, 9, 0.2, 120); variation = n(.variation, 0.35, 0, 1)
        density = n(.density, 0.75, 0, 1); treeline = n(.treeline, 0.62, 0, 1); maxSlope = n(.maxSlope, 32, 0, 90)
        moisture = n(.moisture, 0.5, 0, 1); seed = Int(n(.seed, 1, -1e9, 1e9))
    }
}
let forestKinds = ["conifer", "broadleaf", "mixed"]

enum ForestBuilder {
    static let maxSlots = 250_000
    // The forest's GPU block: [0] (slots across, slots deep, spacing, tree height), [1] (the grid's corner x, z in the
    // part's own frame, the tallest crown's top (local y), trees), then one row a slot: (jitter x, jitter z, ground y
    // (local), scale: 0 none, + conifer, - broadleaf).
    static func gpu(_ s: ForestSpec, forest f: Part, ground: (part: Part, field: TerrainField)?, waterLevel: Double?) -> [SIMD4<Float>] {
        let sx = f.size[0], sz = f.size[2]
        var sp = s.spacing
        while (2 * sx / sp) * (2 * sz / sp) > Double(maxSlots) { sp *= 1.25 }
        let nx = max(1, Int(2 * sx / sp)), nz = max(1, Int(2 * sz / sp))
        let mn = SIMD2(-Double(nx) * sp / 2, -Double(nz) * sp / 2)
        var rows: [SIMD4<Float>] = []
        rows.reserveCapacity(nx * nz)
        var top = -1e9, count = 0
        for j in 0..<nz { for i in 0..<nx {
            var rng = SplitMix(UInt64(bitPattern: Int64(s.seed &* 73_856_093 ^ i &* 19_349_663 ^ j &* 83_492_791)))
            let jx = (rng.uniform() - 0.5) * 0.7 * sp, jz = (rng.uniform() - 0.5) * 0.7 * sp
            let lx = mn.x + (Double(i) + 0.5) * sp + jx, lz = mn.y + (Double(j) + 0.5) * sp + jz
            let wx = f.pos[0] + lx, wz = f.pos[2] + lz
            var groundY = f.pos[1] - f.size[1]              // world
            var scale = 1 + s.variation * (rng.uniform() - 0.5) * 1.6
            var chance = s.density
            let pick = rng.uniform(), mixPick = rng.uniform(), wobble = rng.uniform() - 0.5
            if let g = ground {
                let t = g.part, tf = g.field
                let u = (wx - t.pos[0]) / (2 * t.size[0]) + 0.5, v = (wz - t.pos[2]) / (2 * t.size[2]) + 0.5
                if u < 0.002 || v < 0.002 || u > 0.998 || v > 0.998 { rows.append(.zero); continue }
                let h01 = tf.heightAt(u: u, v: v)
                groundY = t.pos[1] - t.size[1] + 2 * t.size[1] * h01
                // the slope, from the ground a texel either side
                let du = 1.0 / Double(tf.res - 1)
                let gx = (tf.heightAt(u: u + du, v: v) - tf.heightAt(u: u - du, v: v)) * 2 * t.size[1] / (2 * du * 2 * t.size[0])
                let gz = (tf.heightAt(u: u, v: v + du) - tf.heightAt(u: u, v: v - du)) * 2 * t.size[1] / (2 * du * 2 * t.size[2])
                let slope = atan((gx * gx + gz * gz).squareRoot()) * 180 / .pi
                let line = s.treeline + 0.05 * wobble
                if slope > s.maxSlope + 6 * wobble || h01 > line || h01 < 0.01 { rows.append(.zero); continue }
                if let w = waterLevel, groundY < w + 0.15 * s.height { rows.append(.zero); continue }
                let fl = Double(tf.flowAt(u: u, v: v))
                chance *= (1 - s.moisture) + s.moisture * (0.35 + 1.3 * fl)
                scale *= 1 - 0.55 * smooth(line - 0.14, line, h01)    // stunted toward the tree line
            } else if let w = waterLevel, groundY < w { rows.append(.zero); continue }
            if pick > chance { rows.append(.zero); continue }
            let broad = s.kind == "broadleaf" || (s.kind == "mixed" && mixPick < 0.5)
            scale = max(scale, 0.25)
            top = max(top, groundY + s.height * scale)
            count += 1
            rows.append(SIMD4(Float(jx), Float(jz), Float(groundY - f.pos[1]), Float(broad ? -scale : scale)))
        } }
        let head: [SIMD4<Float>] = [SIMD4(Float(nx), Float(nz), Float(sp), Float(s.height)),
                                    SIMD4(Float(mn.x), Float(mn.y), Float(top - f.pos[1]), Float(count))]
        return head + rows
    }
    private static func smooth(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
}

extension TerrainField {
    // the flow map, bilinear, at (u, v) in 0...1
    func flowAt(u: Double, v: Double) -> Float {
        let R = res, x = min(max(u, 0), 1) * Double(R - 1), y = min(max(v, 0), 1) * Double(R - 1)
        let ix = min(Int(x), R - 2), iy = min(Int(y), R - 2), fx = Float(x - Double(ix)), fy = Float(y - Double(iy))
        let k = iy * R + ix
        return (flow[k] * (1 - fx) + flow[k + 1] * fx) * (1 - fy) + (flow[k + R] * (1 - fx) + flow[k + R + 1] * fx) * fy
    }
}

extension AppState {
    // a forest over a terrain: the terrain's box, raised by the trees' height, slots and trees sized to the land (about
    // 50 slots across), in the terrain's own group; selected
    func plantForest(on terrainId: String) {
        guard let t = doc.parts.first(where: { $0.id == terrainId && $0.type == "terrain" }) else { return }
        var f = Part(type: "forest")
        var spec = ForestSpec()
        spec.on = t.id
        spec.spacing = max(0.3, (2 * min(t.size[0], t.size[2]) / 50 * 100).rounded() / 100)
        spec.height = (spec.spacing * 2.2 * 100).rounded() / 100
        f.forest = spec
        f.pos = [t.pos[0], r4(t.pos[1] + spec.height / 2), t.pos[2]]
        f.size = [t.size[0], r4(t.size[1] + spec.height / 2), t.size[2]]
        f.parent = t.parent; f.group = t.group
        f.name = uniqueName("Forest")
        if let i = doc.parts.firstIndex(where: { $0.id == t.id }) { doc.parts.insert(f, at: i + 1) } else { doc.parts.append(f) }
        commit()
        clickPartItself(f.id, extend: false)
    }
}
