// Chimera Modeler (macOS): BAKED GROUPS (2026-12-06; asked for 19:15, "build the bake... so blob models render as fast
// as the scan"). A group (Blob David's 300 to 1,000 blended blobs, or any parts) can be drawn from a stored distance field
// instead of part by part. Measured that evening, 540x960 at 96 samples on the M1 Max: the scan as a baked field 5.7 s,
// the same statue as 309 live goop blobs 174 s (every step of every ray blends every blob near it).
//
// The bake: the group alone (its parts and inner groups; the group itself standing at the top level, joining nothing) is
// measured by the GPU (Renderer.sdfProbe: the renderer's own mapD, so the field IS what the live parts draw) at every point
// of the same layout a mesh bake fills (Mesh.swift: 8x8x8-cell bricks; the ones near the surface keep all 9x9x9 points,
// the rest one value per brick corner; distances in cells, Float16). A brick is kept when its centre is within 1.5x the
// mesh bake's reach of the surface, or the field changes sign among its corners (a blob field is not an exact distance, so
// the reach alone could miss a surface brick).
//
// Drawing: while a group's stored field matches its parts exactly (the key: every shape-making number of every part and
// inner group, the resolution and the bake format), the renderer swaps the group's parts for one stand-in mesh part inside
// the group (sized to the field's own box, so one unit is one metre), so the group keeps its own op, blend, style and place
// in the tree. Any edit changes the key: the group draws live at once, and bakes again after 0.8 s without edits. The
// stand-in takes the look (colour, material) of the group's first visible part; paint parts inside are not baked.
// The scene file keeps every part: the bake is only a cache (one file per baked group in mesh-cache; older ones go).
import Foundation
import Metal
import simd

enum GroupBaker {
    static let prefix = "bake:"
    static func meshId(_ gid: String) -> String { prefix + gid }

    // the group alone, standing at the top level and joining nothing (its own op, blend and style are applied by the tree
    // around the stand-in, as they were around its parts)
    static func subtree(_ doc: SceneDoc, _ gid: String) -> SceneDoc {
        var d = SceneDoc()
        d.settings = doc.settings
        d.settings.floor = false
        d.settings.water = false
        let gids = Set([gid] + doc.groupsInside(gid))
        d.groups = doc.groups.filter { gids.contains($0.id) }.map { g in
            var g = g
            if g.id == gid { g.parent = ""; g.op = "add"; g.blend = 0; g.hidden = false; g.bake = 0 }
            else { g.bake = 0 }
            return g
        }
        d.parts = doc.partsInside(gid).map { doc.parts[$0] }
        // only the meshes its parts use: every measuring scene used to load every mesh in the file (2026-12-07: the
        // bunny's 647 MB scan, once per blob group, none of which used it)
        let used = Set(d.parts.filter { $0.type == "mesh" }.map(\.mesh))
        d.meshes = doc.meshes.filter { used.contains($0.id) }
        d.materials = doc.materials
        return d
    }

    // FNV-1a over everything that shapes the group (not colours or materials): stable across launches, so the disk cache
    // is found again
    struct FNV {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        mutating func byte(_ b: UInt64) { h ^= b & 0xff; h &*= 0x0000_0100_0000_01b3 }
        mutating func add(_ d: Double) { var v = d.bitPattern; for _ in 0..<8 { byte(v); v >>= 8 } }
        mutating func add(_ s: String) { for b in s.utf8 { byte(UInt64(b)) }; byte(0xff) }
        mutating func add(_ b: Bool) { byte(b ? 1 : 0) }
        mutating func add(_ a: [Double]) { for x in a { add(x) } }
    }
    private static let enc: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()
    static func key(_ doc: SceneDoc, _ gid: String, resolution: Int) -> String {
        var f = FNV()
        f.add(Double(resolution)); f.add(Double(bakeFormatVersion)); f.add("group-bake-2")   // 2: the skin-only rule (12-07)
        for i in doc.partsInside(gid) {
            let p = doc.parts[i]
            f.add(p.id); f.add(p.type); f.add(p.op); f.add(p.style); f.add(p.parent)
            f.add(p.pos); f.add(p.rot); f.add(p.size); f.add(p.round); f.add(p.blend); f.add(p.hidden)
            for m in p.mirror { f.add(m) }
            if p.type == "mesh", let r = doc.meshes.first(where: { $0.id == p.mesh }) { f.add(MeshVolume.cacheKey(file: r.file, resolution: r.resolution)) }
            // the rarer shapes carry specs of their own: their JSON
            for spec in [p.fabric.flatMap { try? enc.encode($0) }, p.terrain.flatMap { try? enc.encode($0) }, p.forest.flatMap { try? enc.encode($0) },
                         p.profile.flatMap { try? enc.encode($0) }, p.sketch.flatMap { try? enc.encode($0) }, p.sketch2.flatMap { try? enc.encode($0) },
                         p.extrude.flatMap { try? enc.encode($0) }] {
                if let s = spec { f.add(String(decoding: s, as: UTF8.self)) } else { f.byte(0) }
            }
        }
        for g in doc.groupsInside(gid).compactMap({ id in doc.groups.first { $0.id == id } }) {
            f.add(g.id); f.add(g.parent); f.add(g.op); f.add(g.blend); f.add(g.style); f.add(g.hidden)
        }
        return String(format: "g%016llx-r%d", f.h, resolution)
    }
    // one file per baked group: the group's id in the name, so a new bake can take the old one's place
    static func cacheURL(_ gid: String, key: String) -> URL {
        let safe = gid.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? String($0) : "_" }.joined()
        return MeshVolume.cacheFolder().appendingPathComponent("group-\(safe)-\(key).sdf")
    }
    static func dropOlder(_ gid: String, keep: URL) {
        let dir = MeshVolume.cacheFolder()
        let stem = keep.lastPathComponent.components(separatedBy: "-g").first ?? ""
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasPrefix(stem + "-g") && f != keep.lastPathComponent {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
    }

    // how far out from its surface the group's field is read by its blend with what is around it (as the packer's zone)
    static func joinZone(_ g: CSGGroup) -> Double { max(g.blend, 0) * (styleZone[g.style] ?? 4) }

    // the box that holds every surface the group can have: each adding part's sphere grown by its blend zone (as
    // sceneBound), and by the largest blend of any inner group
    static func contentBox(_ sub: SceneDoc) -> (SIMD3<Float>, SIMD3<Float>)? {
        var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
        let groupGrow = sub.groups.reduce(0.0) { max($0, ($1.style == "goop" ? 3 : 1.5) * max($1.blend, 0)) }
        for p in sub.parts where !p.hidden && p.op == "add" {
            let r = p.boundRadius + (p.style == "goop" ? 3 : 1.5) * max(p.blend, 0) + groupGrow + 0.002
            for c in p.mirrorCentres { let v = SIMD3(c[0], c[1], c[2]); lo = simd_min(lo, v - r); hi = simd_max(hi, v + r) }
        }
        guard lo.x.isFinite else { return nil }
        return (SIMD3<Float>(lo), SIMD3<Float>(hi))
    }

    // probeAt(margin): a probe of the group alone whose part grid caps no distance below `margin` (a measuring renderer's
    // grid caps far distances at the way out of its cell + the margin, which is right for marching and wrong for a field
    // that is READ out there). joinZone: how far out the group's own field matters: its blend with what is around it
    // (blend x the style's zone; 0 for a top-level group). Two things went wrong on 2026-12-06 before this: a 1 cm cap
    // made every brick look near the surface (an 18,778-blob David baked to 1.7 GB), and the self-test's blob group,
    // blended 1 cm into a box (its field read 4 cm out), came out up to 6.7 mm wrong where the box meets it.
    // budget (bytes, Memory.swift): over it, nothing big is made: refused(why) and nil (bakeWithin then halves the resolution)
    static func bake(_ sub: SceneDoc, resolution: Int, key: String, device: MTLDevice, probeAt: (Double) -> ([SIMD3<Float>]) -> [Float],
                     joinZone: Double = 0, budget: Int64 = .max, refused: ((String) -> Void)? = nil, fullZone: Bool = false, adaptive: Bool = true,
                     progress: (Double) -> Void) -> MeshVolume? {
        guard let (lo, hi) = contentBox(sub) else { return nil }
        let grid = MeshGrid(lo: lo, hi: hi, resolution: resolution)
        let B = grid.bricks, cell = grid.cell
        // the coarse pass's own arrays: a point (16 bytes) and a distance per brick corner and per brick, the index, Float16s
        let nCo = Int64(B.x + 1) * Int64(B.y + 1) * Int64(B.z + 1), nBr = Int64(B.x) * Int64(B.y) * Int64(B.z)
        let coarseNeed = max(nCo, nBr) * 16 + nCo * 6 + nBr * 8
        if coarseNeed > budget { refused?("needs " + MemoryGovernor.gb(coarseNeed) + " for its coarse grid alone, over the " + MemoryGovernor.gb(budget) + " budget"); return nil }
        // bricks kept whole: within the mesh bake's reach of the surface (x1.5, the field is not an exact distance) and
        // anywhere the group's blend with its surroundings reads the field
        // Full detail only in the thin skin (2026-12-07, his "you only need the fine mesh on the very surface"): the field
        // a few cells out is smooth (a distance's interpolation error falls off with the distance), so the blend zone is
        // read from the coarse grid (8 cells apart), measured uncapped out to the whole zone (farProbe's margin). Before,
        // every brick within the blend zone was kept whole: goop's zone (12 x blend) is 120-360 cells deep at 2048, 7-22 GB
        // per group. fullZone: the old rule, kept for the self-test's comparison only.
        let skinCells = (4 * Float(3).squareRoot() + MeshBaker.band + 0.5) * 1.5
        let reachCells = skinCells + Float(joinZone) / cell                            // how far out the field must be right
        // the kept bricks' own values uncapped out to the farthest of their points (the skin + a brick's diagonal): capped
        // at 1 cm they stepped down against their coarse neighbours by several cells far from the surface (12-07)
        let probe = probeAt(max(0.01, joinZone + 2 * Double(cell), Double((skinCells + 14) * cell) * 1.2))
        let farProbe = probeAt(Double(reachCells * cell) * 1.5 + 0.005)
        let bx = Int(B.x), by = Int(B.y), bz = Int(B.z)
        let nx = bx + 1, ny = by + 1, nz = bz + 1
        // 1. the coarse grid: every brick corner, x fastest (Shaders.metal meshDist: o = z * sz + y * sy + x)
        var pts: [SIMD3<Float>] = []
        pts.reserveCapacity(nx * ny * nz)
        for z in 0..<nz { for y in 0..<ny { for x in 0..<nx { pts.append(grid.gridMin + SIMD3(Float(x), Float(y), Float(z)) * (8 * cell)) } } }
        let coarseD = farProbe(pts)
        guard coarseD.count == pts.count else { return nil }
        progress(0.08)
        // 2. which bricks are near the surface (brick b = x + bx * (y + by * z), as the index buffer is read)
        let nB = bx * by * bz
        pts.removeAll(keepingCapacity: true)
        for z in 0..<bz { for y in 0..<by { for x in 0..<bx { pts.append(grid.gridMin + (SIMD3(Float(x), Float(y), Float(z)) + 0.5) * (8 * cell)) } } }
        let centreD = farProbe(pts)
        guard centreD.count == nB else { return nil }
        let reach = fullZone ? reachCells : skinCells                                  // cells: bricks kept whole
        var list: [UInt32] = []
        for b in 0..<nB {
            let x = b % bx, y = (b / bx) % by, z = b / (bx * by)
            var near = abs(centreD[b]) / cell <= reach
            if !near {
                var pos = false, neg = false
                for k in 0..<8 {
                    let o = (x + (k & 1)) + nx * ((y + ((k >> 1) & 1)) + ny * (z + ((k >> 2) & 1)))
                    if coarseD[o] < 0 { neg = true } else { pos = true }
                }
                near = pos && neg
            }
            if near { list.append(UInt32(b)) }
        }
        progress(0.15)
        // the kept bricks are known now, before anything big is made: 729 Float16 each, plus a chunk of points in flight
        let need = Int64(list.count) * 1458 * 2 + nBr * 8 + nCo * 2 + 2048 * 729 * 20      // x2: compaction's second copy, at most
        if need > budget {
            refused?(String(format: "needs %@ (%d full bricks, kept %.0f cells deep at this resolution), over the %@ budget",
                            MemoryGovernor.gb(need), list.count, Float(fullZone ? joinZone : 0) / cell + skinCells, MemoryGovernor.gb(budget)))
            return nil
        }
        guard list.count * 729 < Int(Int32.max),
              let indexBuf = device.makeBuffer(length: nB * 4, options: .storageModeShared),
              let coarseH = device.makeBuffer(length: nx * ny * nz * 2, options: .storageModeShared),
              let brickBuf = device.makeBuffer(length: max(list.count, 1) * 729 * 2, options: .storageModeShared) else { return nil }
        let ix = indexBuf.contents().bindMemory(to: UInt32.self, capacity: nB)
        memset(indexBuf.contents(), 0, nB * 4)
        for (k, b) in list.enumerated() { ix[Int(b)] = BrickCode.entry(level: 0, unit: k * 27) }      // Adaptive.swift
        let ch = coarseH.contents().bindMemory(to: Float16.self, capacity: nx * ny * nz)
        for i in 0..<(nx * ny * nz) { ch[i] = Float16(max(-60000, min(60000, coarseD[i] / cell))) }
        // 3. every point of every kept brick: point l = x + 9 * (y + 9 * z) from the brick's corner, in chunks
        let bh = brickBuf.contents().bindMemory(to: Float16.self, capacity: max(list.count, 1) * 729)
        var k0 = 0
        while k0 < list.count {
            if MemoryGovernor.low { refused?("stopped: the Mac is low on memory (" + MemoryGovernor.gb(MemoryGovernor.available()) + " free)"); return nil }
            let k1 = min(list.count, k0 + 2048)
            pts.removeAll(keepingCapacity: true)
            for k in k0..<k1 {
                let b = Int(list[k])
                let corner = SIMD3<Float>(Float(b % bx), Float((b / bx) % by), Float(b / (bx * by))) * 8
                for l in 0..<729 { pts.append(grid.gridMin + (corner + SIMD3(Float(l % 9), Float((l / 9) % 9), Float(l / 81))) * cell) }
            }
            let d = probe(pts)
            guard d.count == pts.count else { return nil }
            for j in 0..<d.count { bh[k0 * 729 + j] = Float16(max(-60000, min(60000, d[j] / cell))) }
            k0 = k1
            progress(0.15 + 0.84 * Double(k0) / Double(max(list.count, 1)))
        }
        let full = MeshVolume(key: key, resolution: resolution, grid: grid, triangles: sub.parts.count, brickCount: list.count,
                              index: indexBuf, coarse: coarseH, bricks: brickBuf)
        guard adaptive else { return full }
        return full.compacted(device: device)?.volume ?? full                      // adaptive bricks (Adaptive.swift)
    }

    // The bake within the memory budget: the resolution asked for if it fits, else half of it, until it does (128 at the
    // least). The stored field keeps the key it was asked for (so it is not made again and again) and its true resolution.
    static func bakeWithin(_ sub: SceneDoc, resolution: Int, key: String, device: MTLDevice, probeAt: (Double) -> ([SIMD3<Float>]) -> [Float],
                           joinZone: Double = 0, name: String, log: ((String) -> Void)? = nil, progress: @escaping (Double) -> Void) -> MeshVolume? {
        var res = resolution
        while res >= 128 {
            var why: String? = nil
            let budget = MemoryGovernor.jobBudget()
            if let v = bake(sub, resolution: res, key: key, device: device, probeAt: probeAt, joinZone: joinZone, budget: budget, refused: { why = $0 }, progress: progress) {
                if res != resolution { log?("\(name): baked at \(res) instead of \(resolution), to fit the memory budget (\(MemoryGovernor.gb(Int64(v.bytes))))") }
                return v
            }
            guard let w = why else { return nil }
            log?("\(name) at \(res) " + w)
            if w.hasPrefix("stopped") { return nil }
            res /= 2
        }
        log?("\(name): not baked; it does not fit even at 128")
        return nil
    }
    // a bake's file, unless it would leave the disk nearly full (the field still draws, from memory)
    static func store(_ v: MeshVolume, gid: String, key: String, log: ((String) -> Void)? = nil) {
        let url = cacheURL(gid, key: key)
        guard MemoryGovernor.canWrite(Int64(v.bytes), at: url) else {
            log?("not cached on disk: " + MemoryGovernor.gb(Int64(v.bytes)) + " would leave less than 10 GB free"); return
        }
        try? v.write(to: url); dropOlder(gid, keep: url); MeshVolume.tidyCache(keep: [url.deletingPathExtension().lastPathComponent])
    }

    // The parts the renderer draws: each baked group whose stored field is current has its parts swapped for one stand-in
    // mesh part, where its first part was (the outermost such group wins). toDoc: per drawn part, the scene's part it
    // stands for (a stand-in: the group's first visible part, so a click still lands on the group).
    static func renderParts(_ doc: SceneDoc, volumes: [String: MeshVolume], keys: [String: String]) -> (parts: [Part], toDoc: [Int]) {
        let ready = doc.groups.filter { g in keys[g.id].map { volumes[meshId(g.id)]?.key == $0 } ?? false }
            .sorted { doc.depth(ofGroup: $0.id) < doc.depth(ofGroup: $1.id) }
        if ready.isEmpty { return (doc.parts, Array(doc.parts.indices)) }
        var owner: [Int: String] = [:]
        for g in ready { for i in doc.partsInside(g.id) where owner[i] == nil { owner[i] = g.id } }
        var placed = Set<String>()
        var out: [Part] = [], toDoc: [Int] = []
        for i in doc.parts.indices {
            guard let gid = owner[i] else { out.append(doc.parts[i]); toDoc.append(i); continue }
            if placed.contains(gid) { continue }
            placed.insert(gid)
            guard let v = volumes[meshId(gid)] else { continue }
            let inside = doc.partsInside(gid)
            let first = inside.first { !doc.parts[$0].hidden } ?? i
            var p = doc.parts[first]                       // its look; everything shape-making replaced
            p.id = "bake-" + gid
            p.name = (doc.groups.first { $0.id == gid }?.name ?? "group") + " (baked)"
            p.type = "mesh"; p.mesh = meshId(gid)
            p.pos = [Double(v.grid.centre.x), Double(v.grid.centre.y), Double(v.grid.centre.z)]
            p.size = [Double(v.grid.half.x), Double(v.grid.half.y), Double(v.grid.half.z)]
            p.rot = [0, 0, 0]; p.round = 0; p.blend = 0; p.style = "smooth"; p.op = "add"; p.hidden = false; p.hardEdge = false
            p.mirror = [false, false, false]; p.parent = gid
            p.fabric = nil; p.terrain = nil; p.forest = nil; p.profile = nil; p.sketch = nil; p.sketch2 = nil; p.extrude = nil; p.link = nil
            out.append(p); toDoc.append(first)
        }
        return (out, toDoc)
    }
}

// The app's baked groups: which key each should have now, bakes in the background after a pause in the editing.
final class GroupBakes {
    private unowned let state: AppState
    private(set) var keys: [String: String] = [:]         // group id -> the key its stored field must have to be drawn
    private(set) var progress: [String: Double] = [:]     // group id -> how far its bake is
    private var timers: [String: DispatchWorkItem] = [:]
    private var running: Set<String> = []                 // keys being baked
    private let queue = DispatchQueue(label: "chimera.group-bake", qos: .userInitiated)
    init(_ state: AppState) { self.state = state }

    // every group set to bake, except one inside a group that is itself baked: the outermost is what is drawn
    // (renderParts), so an inner bake is the same surface stored twice (2026-12-07: twenty groups of one statue, each set to
    // bake, would have stored its skin about seven times over)
    private func wanted(_ doc: SceneDoc) -> [String: String] {
        let baking = Set(doc.groups.filter { $0.bake > 0 && !$0.hidden }.map(\.id))
        func underBaked(_ g: CSGGroup) -> Bool {
            var p = g.parent, seen = 0
            while !p.isEmpty, seen < 64 {
                if baking.contains(p) { return true }
                p = doc.groups.first { $0.id == p }?.parent ?? ""; seen += 1
            }
            return false
        }
        var w: [String: String] = [:]
        for g in doc.groups where g.bake > 0 && !g.hidden && !doc.partsInside(g.id).isEmpty && !underBaked(g) { w[g.id] = GroupBaker.key(doc, g.id, resolution: g.bake) }
        return w
    }
    private func fromDisk(_ gid: String, _ key: String) -> Bool {
        guard let device = state.meshes.device else { return false }
        let url = GroupBaker.cacheURL(gid, key: key)
        guard FileManager.default.fileExists(atPath: url.path), let v = MeshVolume.read(url, key: key, device: device) else { return false }
        state.meshes.insert(v, for: GroupBaker.meshId(gid))
        return true
    }
    func ready(_ gid: String) -> MeshVolume? {
        guard let k = keys[gid], let v = state.meshes.volumes[GroupBaker.meshId(gid)], v.key == k else { return nil }
        return v
    }

    // on every change to the scene (main thread)
    func request() {
        let want = wanted(state.doc)
        for gid in keys.keys where want[gid] == nil {
            timers[gid]?.cancel(); timers[gid] = nil; progress[gid] = nil
            state.meshes.remove(GroupBaker.meshId(gid))
        }
        keys = want
        for (gid, key) in want {
            if state.meshes.volumes[GroupBaker.meshId(gid)]?.key == key || running.contains(key) { continue }
            if fromDisk(gid, key) { continue }
            timers[gid]?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.start(gid, key) }
            timers[gid] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: item)
        }
    }
    private func start(_ gid: String, _ key: String) {
        timers[gid] = nil
        guard keys[gid] == key, !running.contains(key) else { return }
        if state.interacting { request(); return }        // still dragging: wait for the next pause
        guard let device = state.meshes.device, let g = state.doc.groups.first(where: { $0.id == gid }) else { return }
        let sub = GroupBaker.subtree(state.doc, gid)
        let st = AppState(fresh: true)                     // the group alone, for the GPU to measure
        st.load(sub, url: nil)
        st.meshes.syncNow(st.doc.meshes)
        guard let r = Headless.makeRenderer(st) else { return }
        r.gridTargetCells = 262_144                                // small cells, short lists; the margin is the bake's to set
        let zone = GroupBaker.joinZone(g)
        running.insert(key)
        progress[gid] = 0
        let res = g.bake
        queue.async { [weak self] in
            var last = 0.0
            let v = GroupBaker.bakeWithin(sub, resolution: res, key: key, device: device, probeAt: { m in r.gridMargin = m; return { r.sdfProbe($0) } },
                                          joinZone: zone, name: g.name, log: { print("bake: " + $0) }) { f in
                guard f - last > 0.02 else { return }
                last = f
                DispatchQueue.main.async { if self?.running.contains(key) == true { self?.progress[gid] = f; self?.state.publishPanels() } }
            }
            if let v { GroupBaker.store(v, gid: gid, key: key, log: { print("bake: " + $0) }) }
            DispatchQueue.main.async {
                guard let self else { return }
                _ = st                                     // the measuring scene lives until the bake is done (the renderer holds it unowned)
                self.running.remove(key)
                self.progress[gid] = nil
                if let v, self.keys[gid] == key { self.state.meshes.insert(v, for: GroupBaker.meshId(gid)) } else { self.state.publishPanels() }
            }
        }
    }

    // headless (captures, the self-test): every baked group, now, in order
    func bakeAllNow(log: ((String) -> Void)? = nil) {
        guard let device = state.meshes.device else { return }
        keys = wanted(state.doc)
        for (gid, key) in keys.sorted(by: { $0.key < $1.key }) {
            if state.meshes.volumes[GroupBaker.meshId(gid)]?.key == key || fromDisk(gid, key) { continue }
            guard let g = state.doc.groups.first(where: { $0.id == gid }) else { continue }
            let t0 = Date()
            let sub = GroupBaker.subtree(state.doc, gid)
            let st = AppState(fresh: true)
            st.load(sub, url: nil)
            st.meshes.syncNow(st.doc.meshes)
            let r0 = Headless.makeRenderer(st)
            r0?.gridTargetCells = 262_144
            guard let r = r0,
                  let v = GroupBaker.bakeWithin(sub, resolution: g.bake, key: key, device: device, probeAt: { m in r.gridMargin = m; return { r.sdfProbe($0) } },
                                                joinZone: GroupBaker.joinZone(g), name: g.name, log: log, progress: { _ in }) else {
                log?("couldn't bake \(g.name)"); continue
            }
            GroupBaker.store(v, gid: gid, key: key, log: log)
            state.meshes.insert(v, for: GroupBaker.meshId(gid))
            log?(String(format: "baked group %@ at %d: %d parts, %d of %d bricks kept, cell %.2f mm, %.0f MB, %.1f s", g.name, g.bake, sub.parts.count,
                        v.brickCount, Int(v.grid.bricks.x * v.grid.bricks.y * v.grid.bricks.z), Double(v.grid.cell) * 1000, Double(v.bytes) / 1e6,
                        Date().timeIntervalSince(t0)))
        }
    }
}
