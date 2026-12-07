// Chimera Modeler (macOS): THE DEVIATION OVERLAY (docs/ADAPTIVE-RESOLUTION-PLAN.md, stage A0; his "go, go, go", 2026-12-07
// 12:11). Pick a reference (a scan, an imported mesh, any part) and every other surface in the studio view is coloured by
// how far it stands from it, as a CAE contour plot: positive = outside the reference (too full), negative = inside (too
// thin). The colours: blue below, white within one band of zero, orange above, darker past the scale (no red against green,
// so it reads for red-green colour blindness too). It is the measuring tool every later stage uses: point clouds fitted to blobs (how close?),
// adaptive blob sizing (where is it still off?), adaptive bakes (what did the stored grid lose?).
//
// How: the reference is packed alone after the scene's rows (Renderer.repackIfNeeded), shown or not; the shader takes its
// signed distance at each hit point (devDist in Shaders.metal). Numbers (mean, 95th percentile, worst both ways) come from
// rays along +-x, +-y, +-z over the model's box: each first hit's distance to the reference (devProbeKernel).
import SwiftUI
import simd

// the legend's colours: MUST MATCH devColour in Shaders.metal (11 bands over -full..+full, band 5 white)
enum DeviationMap {
    static let bands = 11
    static let white = SIMD3<Double>(0.97, 0.97, 0.97), below = SIMD3<Double>(0.15, 0.42, 0.85), above = SIMD3<Double>(0.93, 0.50, 0.10)
    static let pastBelow = SIMD3<Double>(0.06, 0.12, 0.40), pastAbove = SIMD3<Double>(0.50, 0.20, 0.02)
    static func colour(band b: Int) -> SIMD3<Double> {
        let s = Double(b - 5) / 5
        return s < 0 ? white + (below - white) * -s : white + (above - white) * s
    }
    static func swatch(_ c: SIMD3<Double>) -> Color { Color(.sRGB, red: c.x, green: c.y, blue: c.z) }   // the shader writes sRGB
    // the band a deviation falls in (as the shader picks it); -1 below the scale, 11 above
    static func band(_ d: Double, full: Double) -> Int {
        let t = d / max(full, 1e-12)
        if t < -1 { return -1 }
        if t > 1 { return bands }
        return min(max(Int(((t + 1) * 5.5).rounded(.down)), 0), 10)
    }
}

struct DeviationStats: Equatable {
    var n = 0                       // surface points measured
    var mean = 0.0                  // signed, metres
    var meanAbs = 0.0
    var p95 = 0.0                   // of |d|
    var most = 0.0                  // the largest d (furthest outside)
    var least = 0.0                 // the smallest d (furthest inside)
}

extension Renderer {
    // perSide x perSide rays from each of the six sides of the model's box (the reference left out of the box and of the hits)
    func deviationStats(perSide: Int = 300) -> DeviationStats? {
        guard let dv = state.deviation else { return nil }
        var doc = state.doc
        doc.parts.removeAll { $0.id == dv.ref }
        guard let (lo, hi) = GroupBaker.contentBox(doc) else { return nil }
        let ext = simd_reduce_max(hi - lo), px = ext / Float(perSide)
        let refIndex = state.doc.parts.firstIndex { $0.id == dv.ref }
        var pts: [SIMD3<Float>] = [], nrm: [SIMD3<Float>] = []
        for a in 0..<3 {
            let (u, v) = ((a + 1) % 3, (a + 2) % 3)
            let nu = max(Int((hi[u] - lo[u]) / px), 1), nv = max(Int((hi[v] - lo[v]) / px), 1)
            for sgn in [Float(1), -1] {
                var dir = SIMD3<Float>.zero; dir[a] = sgn
                var origins: [SIMD3<Float>] = []
                origins.reserveCapacity(nu * nv)
                for j in 0..<nv { for i in 0..<nu {
                    var o = SIMD3<Float>.zero
                    o[u] = lo[u] + (Float(i) + 0.5) * (hi[u] - lo[u]) / Float(nu)
                    o[v] = lo[v] + (Float(j) + 0.5) * (hi[v] - lo[v]) / Float(nv)
                    o[a] = sgn > 0 ? lo[a] - ext * 0.1 : hi[a] + ext * 0.1
                    origins.append(o)
                } }
                // no minimum step: it lets a ray overshoot a glancing surface (0.13 mm in the test), which would read as deviation
                let (hits, owners, _) = viewProbe(origins, dir: dir, hitEps: px * 0.002, nrmEps: px * 0.02, minStep: 0)
                for k in hits.indices where hits[k].x > 0 {
                    let row = Int(owners[k])
                    if let refIndex, row >= 0, row < rows.count, rows[row] == refIndex { continue }   // a point on the reference itself
                    pts.append(origins[k] + dir * hits[k].x)
                    nrm.append(SIMD3(hits[k].y, hits[k].z, hits[k].w))
                }
            }
        }
        // onto the surface: two Newton steps along each point's normal (the march stops within its tolerance, not on it)
        for _ in 0..<2 {
            let f = sdfProbe(pts)
            guard f.count == pts.count else { return nil }
            for k in pts.indices { pts[k] -= nrm[k] * f[k] }
        }
        let d = deviationProbe(pts).map(Double.init).filter { $0 < 1e8 }
        guard !d.isEmpty else { return nil }
        let abs = d.map { Swift.abs($0) }.sorted()
        return DeviationStats(n: d.count, mean: d.reduce(0, +) / Double(d.count), meanAbs: abs.reduce(0, +) / Double(d.count),
                              p95: abs[min(abs.count - 1, Int(Double(abs.count) * 0.95))], most: d.max() ?? 0, least: d.min() ?? 0)
    }
}

// the legend, over the 3D view's top-right corner while the overlay is on
struct DeviationLegend: View {
    @ObservedObject var state: AppState
    static let scales: [Double] = [0.05, 0.1, 0.25, 0.5, 1, 2, 5, 10]
    var body: some View {
        if let dv = state.deviation {
            let full = dv.rangeMM
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Deviation from \(state.doc.parts.first { $0.id == dv.ref }?.name ?? "?")").font(.caption.bold())
                    Spacer()
                    Button { state.deviation = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain).help("Overlay off (⌥⌘D)")
                }
                Picker("Scale", selection: Binding(get: { full }, set: { state.deviation?.rangeMM = $0; state.deviationStats = nil })) {
                    ForEach(Self.scales, id: \.self) { Text("± " + Self.mm($0) + " mm").tag($0) }
                }.pickerStyle(.menu).controlSize(.small).frame(width: 150)
                // the bands, top (outside) to bottom (inside), each labelled at its edges as a contour plot's legend is
                VStack(alignment: .leading, spacing: 0) {
                    row(DeviationMap.pastAbove, "over + " + Self.mm(full))
                    ForEach((0..<DeviationMap.bands).reversed(), id: \.self) { b in
                        let lo = -full + Double(b) * 2 * full / 11, hi = lo + 2 * full / 11
                        row(DeviationMap.colour(band: b), Self.signed(lo) + " to " + Self.signed(hi))
                    }
                    row(DeviationMap.pastBelow, "under − " + Self.mm(full))
                }
                Text("+ outside the reference (too full) · − inside (too thin)").font(.caption2).foregroundStyle(.secondary)
                if let st = state.deviationStats {
                    Text(String(format: "mean %@ · mean |d| %@ · 95%% within %@ · worst %@ / %@ mm (%d points)",
                                Self.signed(st.mean * 1000), Self.mm(st.meanAbs * 1000), Self.mm(st.p95 * 1000),
                                Self.signed(st.most * 1000), Self.signed(st.least * 1000), st.n))
                        .font(.caption2.monospacedDigit()).fixedSize(horizontal: false, vertical: true)
                }
                Button("Measure") { state.measureDeviation() }.controlSize(.small)
            }
            .padding(10).frame(width: 250)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(10)
        }
    }
    private func row(_ c: SIMD3<Double>, _ label: String) -> some View {
        HStack(spacing: 6) {
            Rectangle().fill(DeviationMap.swatch(c)).frame(width: 22, height: 11).overlay(Rectangle().stroke(.black.opacity(0.25), lineWidth: 0.5))
            Text(label).font(.caption2.monospacedDigit())
        }
    }
    static func mm(_ v: Double) -> String {
        var s = String(format: "%.3f", v)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s
    }
    static func signed(_ v: Double) -> String { (v > 5e-7 ? "+" : v < -5e-7 ? "−" : "") + mm(Swift.abs(v)) }
}
