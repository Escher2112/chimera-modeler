// Chimera Modeler (macOS): THE BLOB FIT ON THE GPU (2026-12-07; his "anything you can move to GPU and make it fast,
// let's go"). The bunny cloud's 327-blob fit took 1,009 s on the CPU, nearly all of it in BlobFit's refine: each blob's
// Levenberg-Marquardt step measured at every sample point it reaches (10 to 20 thousand), about 60 times per step, one
// blob at a time on about 2.5 cores.
//
// What runs here (Shaders.metal blobFitKernel, blobSumKernel), the maths BlobFit's own line for line, in float:
//   mode 2  the rest of the blend at each of a blob's points (everything but the blob itself)
//   mode 0  J^T J, J^T r and the cost at the blob's current numbers (J by the same finite steps as the CPU)
//   mode 1  the cost at a trial
//   mode 3  the sums updated: the old blob out, the new one in
//   sums    the whole blend's sum at every point, rebuilt
// BlobFit.fit decides the batches (blobs reaching no common point, so together = one after another), solves the 9 x 9
// steps and accepts or rejects them, exactly as its CPU path does. It checks its first batch against the CPU in double
// and falls back to the CPU if they disagree.
import Foundation
import Metal
import simd

final class BlobFitGPU {
    // Must match `struct FitParams` in Shaders.metal.
    struct Params { var a = SIMD4<Float>.zero; var b = SIMD4<Float>.zero; var m = SIMD4<Int32>.zero }
    static let perBlob = 19                           // float4s a blob takes (see the kernel)
    static let chunk = 1024                           // pairs a threadgroup takes

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let fitPipe: MTLComputePipelineState, sumPipe: MTLComputePipelineState
    let origin: SIMD3<Double>                         // the points and centres are sent relative to this (float keeps its digits)
    let n: Int
    private let pBuf: MTLBuffer
    let sumBuf: MTLBuffer
    private let cellOfBuf: MTLBuffer
    private let params: Params
    // grown as needed
    private var pairBuf: MTLBuffer?, restBuf: MTLBuffer?, chunkBuf: MTLBuffer?, blobBuf: MTLBuffer?, partBuf: MTLBuffer?
    private var cellRangeBuf: MTLBuffer?, cellBlobBuf: MTLBuffer?
    private(set) var dispatches = 0

    init?(device: MTLDevice?, P: [SIMD3<Double>], D: [Double], cellOf: [Int], origin: SIMD3<Double>, k: Double, T: Double, minR: Double) {
        guard let device, let lib = device.makeDefaultLibrary(),
              let f1 = lib.makeFunction(name: "blobFitKernel"), let f2 = lib.makeFunction(name: "blobSumKernel"),
              let p1 = try? device.makeComputePipelineState(function: f1), let p2 = try? device.makeComputePipelineState(function: f2),
              let q = device.makeCommandQueue(), !P.isEmpty,
              let pb = device.makeBuffer(length: P.count * 16, options: .storageModeShared),
              let sb = device.makeBuffer(length: P.count * 4, options: .storageModeShared),
              let cb = device.makeBuffer(length: P.count * 4, options: .storageModeShared) else { return nil }
        self.device = device; queue = q; fitPipe = p1; sumPipe = p2; self.origin = origin; n = P.count
        pBuf = pb; sumBuf = sb; cellOfBuf = cb
        let pp = pb.contents().bindMemory(to: SIMD4<Float>.self, capacity: n), cp = cb.contents().bindMemory(to: UInt32.self, capacity: n)
        for i in 0..<n { let v = SIMD3<Float>(P[i] - origin); pp[i] = SIMD4(v.x, v.y, v.z, Float(D[i])); cp[i] = UInt32(cellOf[i]) }
        params = Params(a: SIMD4(Float(k), Float(T), Float(minR), 1e-5), b: SIMD4(0.02, 0, 0, 0), m: .zero)
    }

    // ------------------------------------------------------------------ packing a blob
    // the trial numbers x (centre, radii, turn: BlobFit's 9) and the blob as it was before this step (for the rest and
    // the update)
    func pack(x: [Double], old: Blob) -> [SIMD4<Float>] {
        func cols(_ rot: SIMD3<Double>) -> [SIMD4<Float>] {
            let R = BlobFit.rows(rot)             // q = R^T v: the columns of R
            return (0..<3).map { a in SIMD4(Float(R[0][a]), Float(R[1][a]), Float(R[2][a]), 0) }
        }
        let c = SIMD3<Float>(SIMD3(x[0], x[1], x[2]) - origin), rot = SIMD3(x[6], x[7], x[8])
        var out: [SIMD4<Float>] = [SIMD4(c.x, c.y, c.z, 0), SIMD4(Float(x[3]), Float(x[4]), Float(x[5]), 0)]
        out += cols(rot)
        for a in 0..<3 { var r2 = rot; r2[a] += Double(params.b.x); out += cols(r2) }
        let oc = SIMD3<Float>(old.c - origin)
        out += [SIMD4(oc.x, oc.y, oc.z, 0), SIMD4(Float(old.r.x), Float(old.r.y), Float(old.r.z), 0)]
        out += cols(old.rot)
        return out
    }
    static func numbers(_ b: Blob) -> [Double] { [b.c.x, b.c.y, b.c.z, b.r.x, b.r.y, b.r.z, b.rot.x, b.rot.y, b.rot.z] }

    // ------------------------------------------------------------------ buffers
    private func ensure(_ buf: inout MTLBuffer?, _ bytes: Int) -> MTLBuffer? {
        if let b = buf, b.length >= bytes { return b }
        buf = device.makeBuffer(length: max(bytes, 256) * 3 / 2, options: .storageModeShared)
        return buf
    }
    private func write<T>(_ a: [T], into buf: inout MTLBuffer?) -> MTLBuffer? {
        let bytes = a.count * MemoryLayout<T>.stride
        guard let b = ensure(&buf, bytes) else { return nil }
        a.withUnsafeBytes { if let s = $0.baseAddress { memcpy(b.contents(), s, bytes) } }
        return b
    }

    // the pairs a batch works on: point numbers, and the chunks (slot, first, end) over them; rest is made for them
    func setPairs(_ pairs: [UInt32]) -> Bool {
        guard write(pairs.isEmpty ? [0] : pairs, into: &pairBuf) != nil, ensure(&restBuf, max(pairs.count, 1) * 4) != nil else { return false }
        return true
    }
    // the chunks of each slot's range of pairs
    static func chunks(_ ranges: [(slot: Int, start: Int, end: Int)]) -> [SIMD4<UInt32>] {
        var out: [SIMD4<UInt32>] = []
        for r in ranges {
            var s = r.start
            while s < r.end { let e = min(s + chunk, r.end); out.append(SIMD4(UInt32(r.slot), UInt32(s), UInt32(e), 0)); s = e }
        }
        return out
    }

    // one dispatch over the chunks: mode 0 gives 55 sums a chunk, mode 1 one; 2 and 3 none
    func run(mode: Int32, blobs: [SIMD4<Float>], chunks: [SIMD4<UInt32>]) -> [Float]? {
        guard !chunks.isEmpty else { return [] }
        let per = mode == 0 ? 55 : 1
        guard let pairs = pairBuf, let rest = restBuf,
              let cb = write(chunks, into: &chunkBuf), let bb = write(blobs, into: &blobBuf),
              let out = ensure(&partBuf, chunks.count * per * 4),
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return nil }
        var p = params; p.m = SIMD4(mode, Int32(chunks.count), 0, 0)
        enc.setComputePipelineState(fitPipe)
        enc.setBuffer(pBuf, offset: 0, index: 0)
        enc.setBuffer(sumBuf, offset: 0, index: 1)
        enc.setBuffer(pairs, offset: 0, index: 2)
        enc.setBuffer(rest, offset: 0, index: 3)
        enc.setBuffer(cb, offset: 0, index: 4)
        enc.setBuffer(bb, offset: 0, index: 5)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 6)
        enc.setBuffer(out, offset: 0, index: 7)
        enc.dispatchThreadgroups(MTLSize(width: chunks.count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        dispatches += 1
        if cmd.error != nil { return nil }
        guard mode <= 1 else { return [] }
        let o = out.contents().bindMemory(to: Float.self, capacity: chunks.count * per)
        return Array(UnsafeBufferPointer(start: o, count: chunks.count * per))
    }

    // the rest of the blend at each pair (mode 2): read back, for the check against the CPU
    func rest(count: Int) -> [Float] {
        guard let r = restBuf else { return [] }
        return Array(UnsafeBufferPointer(start: r.contents().bindMemory(to: Float.self, capacity: count), count: count))
    }

    // ------------------------------------------------------------------ the sums, rebuilt
    // cellBlobs: for each cell of the sample grid, the blobs (in order) whose reach covers it
    func rebuild(blobs: [Blob], cellBlobs: [[Int32]]) -> Bool {
        var ranges: [SIMD2<UInt32>] = [], flat: [UInt32] = []
        ranges.reserveCapacity(cellBlobs.count)
        for c in cellBlobs { let s = UInt32(flat.count); for b in c { flat.append(UInt32(b)) }; ranges.append(SIMD2(s, UInt32(flat.count))) }
        var packed: [SIMD4<Float>] = []
        packed.reserveCapacity(blobs.count * Self.perBlob)
        for b in blobs { packed += pack(x: Self.numbers(b), old: b) }
        guard let rb = write(ranges, into: &cellRangeBuf), let fb = write(flat.isEmpty ? [0] : flat, into: &cellBlobBuf),
              let bb = write(packed.isEmpty ? [SIMD4<Float>](repeating: .zero, count: Self.perBlob) : packed, into: &blobBuf),
              let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { return false }
        var p = params; p.m = SIMD4(0, Int32(n), 0, 0)
        enc.setComputePipelineState(sumPipe)
        enc.setBuffer(pBuf, offset: 0, index: 0)
        enc.setBuffer(sumBuf, offset: 0, index: 1)
        enc.setBuffer(cellOfBuf, offset: 0, index: 2)
        enc.setBuffer(rb, offset: 0, index: 3)
        enc.setBuffer(fb, offset: 0, index: 4)
        enc.setBuffer(bb, offset: 0, index: 5)
        enc.setBytes(&p, length: MemoryLayout<Params>.stride, index: 6)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
        enc.endEncoding()
        cmd.commit()
        cmd.waitUntilCompleted()
        dispatches += 1
        return cmd.error == nil
    }
    func sums() -> [Double] {
        let s = sumBuf.contents().bindMemory(to: Float.self, capacity: n)
        return (0..<n).map { Double(s[$0]) }
    }
}
