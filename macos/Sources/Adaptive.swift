// Chimera Modeler (macOS): ADAPTIVE BRICKS (2026-12-07, lever 3 of the memory work; his "pull every lever";
// docs/ADAPTIVE-RESOLUTION-PLAN.md stage A1). A stored field (a mesh bake, a group bake) keeps full detail only near the
// surface, in 8x8x8-cell bricks of 9x9x9 points. Most of those bricks do not need every point: on a smooth patch, or a few
// cells out from the surface, the field is gentle enough that every 2nd or every 4th point gives the same values back by
// interpolation. So after a bake each kept brick is stored as coarsely as its OWN values allow:
//   level 0: 9x9x9 points, every cell        729 values (1,458 bytes)
//   level 1: 5x5x5 points, every 2nd cell    125 values (stored in 135: 250 + 20 bytes)
//   level 2: 3x3x3 points, every 4th cell     27 values (54 bytes)
// A brick goes coarser only if ALL 729 of its fine values come back within the tolerance (in cells; 0.02 at the surface,
// + 0.01 per cell of distance from it, since far out the field only sets the march's step) when interpolated from
// the coarser points. So the field anywhere moves by at most the tolerance, and where a coarse brick meets a fine one the
// field jumps by at most the tolerance (both reproduce the same fine values within it): no cracks beyond that.
//
// The index (one UInt32 per brick of the grid): 0 = no brick (the coarse grid serves); else level << 30 | (offset + 1), the
// offset counted in units of 27 values (a level-0 brick is 27 units, level 1 is 5, level 2 is 1). meshDist in Shaders.metal
// reads it; `sample` below is the CPU's copy of that lookup, and the self-test holds the GPU to it.
import Foundation
import Metal
import simd

enum BrickCode {
    static let side = [9, 5, 3]                    // points per side, levels 0, 1, 2
    static let step = [1, 2, 4]                    // cells between points
    static let units = [27, 5, 1]                  // 27-value units each takes
    static var tolerance: Float = 0.02             // cells, at the surface: how far a fine value may move when a brick is stored coarser
    static var growth: Float = 0.01                // ... plus this much per cell of distance from the surface (a value of v cells may
                                                   // move tolerance + growth x |v|: far out the field only sets the step size)
    static func allowed(_ v: Float, _ tol: Float) -> Float { tol + growth * abs(v) }
    static func entry(level: Int, unit: Int) -> UInt32 { (UInt32(level) << 30) | UInt32(unit + 1) }
    static func level(_ e: UInt32) -> Int { Int(e >> 30) }
    static func unit(_ e: UInt32) -> Int { Int(e & 0x3FFF_FFFF) - 1 }
}

extension MeshVolume {
    // The CPU's copy of meshDist's lookup inside the grid (g in cells): the brick's own points if it has them, at its level,
    // else the coarse grid; trilinear either way. Must match Shaders.metal meshDist line for line.
    func sample(_ g: SIMD3<Float>) -> Float {
        let B = grid.bricks
        let gc = simd_clamp(g, .zero, SIMD3<Float>(grid.cells))
        let b = SIMD3<Int32>(min(Int32(gc.x * 0.125), B.x - 1), min(Int32(gc.y * 0.125), B.y - 1), min(Int32(gc.z * 0.125), B.z - 1))
        let ix = index.contents().bindMemory(to: UInt32.self, capacity: index.length / 4)
        let e = ix[Int((b.z * B.y + b.y) * B.x + b.x)]
        func tri(_ c: (Int) -> Float, _ o: Int, _ sx: Int, _ sy: Int, _ sz: Int, _ f: SIMD3<Float>) -> Float {
            let c00 = c(o) + (c(o + sx) - c(o)) * f.x, c10 = c(o + sy) + (c(o + sy + sx) - c(o + sy)) * f.x
            let c01 = c(o + sz) + (c(o + sz + sx) - c(o + sz)) * f.x, c11 = c(o + sz + sy) + (c(o + sz + sy + sx) - c(o + sz + sy)) * f.x
            let y0 = c00 + (c10 - c00) * f.y, y1 = c01 + (c11 - c01) * f.y
            return y0 + (y1 - y0) * f.z
        }
        if e != 0 {
            let lev = BrickCode.level(e), n = 8 >> lev, P = n + 1
            let br = bricks.contents().bindMemory(to: Float16.self, capacity: bricks.length / 2) + BrickCode.unit(e) * 27
            let l = (gc - SIMD3<Float>(b) * 8) / Float(1 << lev)
            let i0 = SIMD3<Int>(min(Int(l.x), n - 1), min(Int(l.y), n - 1), min(Int(l.z), n - 1))
            let f = l - SIMD3<Float>(i0)
            return tri({ Float(br[$0]) }, i0.z * P * P + i0.y * P + i0.x, 1, P, P * P, f)
        }
        let sy = Int(B.x) + 1, sz = (Int(B.x) + 1) * (Int(B.y) + 1)
        let l = gc * 0.125
        let i0 = SIMD3<Int>(min(Int(l.x), Int(B.x) - 1), min(Int(l.y), Int(B.y) - 1), min(Int(l.z), Int(B.z) - 1))
        let f = l - SIMD3<Float>(i0)
        let co = coarse.contents().bindMemory(to: Float16.self, capacity: coarse.length / 2)
        return tri({ Float(co[$0]) }, i0.z * sz + i0.y * sy + i0.x, 1, sy, sz, f)
    }

    // Every kept brick stored as coarsely as its own values allow (see the top of the file). The input is a bake as made
    // (every kept brick level 0, in order); the output is a new volume, the input untouched. levels: how many bricks at 0, 1, 2.
    func compacted(device: MTLDevice, tolerance: Float = BrickCode.tolerance) -> (volume: MeshVolume, levels: [Int])? {
        let nB = index.length / 4
        let ix = index.contents().bindMemory(to: UInt32.self, capacity: nB)
        var kept: [(brick: Int, unit: Int)] = []
        kept.reserveCapacity(brickCount)
        for b in 0..<nB where ix[b] != 0 { kept.append((b, BrickCode.unit(ix[b]))) }
        let src = bricks.contents().bindMemory(to: Float16.self, capacity: bricks.length / 2)
        // per axis, for each fine point 0...8 at each level: the coarse interval it falls in and how far along
        var axis: [[(Int, Float)]] = [[], [], []]
        for lev in 1...2 {
            let s = BrickCode.step[lev], n = 8 / s
            axis[lev] = (0...8).map { x in let i = min(x / s, n - 1); return (i, Float(x - i * s) / Float(s)) }
        }
        var levels = [Int](repeating: 0, count: kept.count)
        let chunk = 4096
        levels.withUnsafeMutableBufferPointer { lv in
        DispatchQueue.concurrentPerform(iterations: (kept.count + chunk - 1) / chunk) { c in
            var v = [Float](repeating: 0, count: 729)
            for k in (c * chunk)..<min(kept.count, (c + 1) * chunk) {
                let base = kept[k].unit * 27
                for i in 0..<729 { v[i] = Float(src[base + i]) }
                var best = 0
                for lev in [2, 1] {
                    let s = BrickCode.step[lev], ax = axis[lev]
                    func at(_ x: Int, _ y: Int, _ z: Int) -> Float { v[(z * s) * 81 + (y * s) * 9 + x * s] }
                    var fits = true
                    outer: for z in 0...8 { let (kz, fz) = ax[z]
                        for y in 0...8 { let (ky, fy) = ax[y]
                            for x in 0...8 { let (kx, fx) = ax[x]
                                let c00 = at(kx, ky, kz) + (at(kx + 1, ky, kz) - at(kx, ky, kz)) * fx
                                let c10 = at(kx, ky + 1, kz) + (at(kx + 1, ky + 1, kz) - at(kx, ky + 1, kz)) * fx
                                let c01 = at(kx, ky, kz + 1) + (at(kx + 1, ky, kz + 1) - at(kx, ky, kz + 1)) * fx
                                let c11 = at(kx, ky + 1, kz + 1) + (at(kx + 1, ky + 1, kz + 1) - at(kx, ky + 1, kz + 1)) * fx
                                let y0 = c00 + (c10 - c00) * fy, y1 = c01 + (c11 - c01) * fy
                                let fine = v[z * 81 + y * 9 + x]
                                if abs(y0 + (y1 - y0) * fz - fine) > BrickCode.allowed(fine, tolerance) { fits = false; break outer }
                            }
                        }
                    }
                    if fits { best = lev; break }
                }
                lv[k] = best
            }
        }
        }
        // offsets, then the new buffers
        var units = [Int](repeating: 0, count: kept.count)
        var total = 0
        for k in kept.indices { units[k] = total; total += BrickCode.units[levels[k]] }
        guard let nb = device.makeBuffer(length: max(total, 1) * 54, options: .storageModeShared),
              let ni = device.makeBuffer(length: index.length, options: .storageModeShared) else { return nil }
        memset(ni.contents(), 0, ni.length)
        let dst = nb.contents().bindMemory(to: Float16.self, capacity: max(total, 1) * 27)
        let nix = ni.contents().bindMemory(to: UInt32.self, capacity: nB)
        DispatchQueue.concurrentPerform(iterations: (kept.count + chunk - 1) / chunk) { c in
            for k in (c * chunk)..<min(kept.count, (c + 1) * chunk) {
                let base = kept[k].unit * 27, out = units[k] * 27, lev = levels[k], s = BrickCode.step[lev], P = BrickCode.side[lev]
                var j = 0
                for z in 0..<P { for y in 0..<P { for x in 0..<P { dst[out + j] = src[base + (z * s) * 81 + (y * s) * 9 + x * s]; j += 1 } } }
                nix[kept[k].brick] = BrickCode.entry(level: lev, unit: units[k])
            }
        }
        let v = MeshVolume(key: key, resolution: resolution, grid: grid, triangles: triangles, brickCount: brickCount, index: ni, coarse: coarse, bricks: nb)
        return (v, [0, 1, 2].map { l in levels.filter { $0 == l }.count })
    }
}
