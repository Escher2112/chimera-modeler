// Chimera Modeler (macOS): THE DRAWING WORKSPACE (docs/DRAWINGS-PLAN.md; asked for 2026-12-07: "I want to do the drawing
// module first. That's huge"). His rules (08:33): US practice (third-angle), plain views first (a title block later, at
// output), radii always true, construction lines at fillets dotted and toggleable. His order (08:35): "you start with the
// three main views and then you do section views to detail anything that has detail in the section view. So the center of
// holes, anything internal detail".
//
// Stage 2 (this): the three principal views as outlines (Drawing.outlineView: every visible edge, from orthographic rays),
// laid out third-angle: the front, the top above it, the right side to its right, lined up. Centre lines on every round
// feature the model was built from (a cylinder added: a boss; subtracted: a hole): a centre mark where its axis points at you,
// a centre line where it lies across the view, 3 mm past the feature's ends. SECTION A-A, cut through the selected part's
// middle (or the model's), as the detail view in the free corner (right of the top view), hatched at 45 degrees, its
// cutting-plane line drawn across the top view with arrows the way it looks. Lines per ASME Y14.2 (as the teaching sources
// give it: docs/DRAWINGS-PLAN.md 3b): visible thick, centre lines thin long-short chains, cutting-plane lines thick chains.
// Everything is re-made whenever the model changes (a timer watches docVersion, which the camera never moves); the 3D view
// and the inspector stay beside the sheet. Measured by a renderer of the drawing's own (a measuring one), never the 3D view's.
import AppKit
import SwiftUI
import simd

final class DrawingController: ObservableObject {
    unowned let state: AppState
    enum Kind { case outline, section }
    struct View {
        var title: String; var note: String; var kind: Kind; var plane: Drawing.Plane
        var lines: [[SIMD2<Double>]]                          // plane coordinates, metres
        var lo: SIMD2<Double>; var hi: SIMD2<Double>          // the view's own box (its lines'), metres
        var offset = SIMD2<Double>.zero                       // where the plane's origin sits on the sheet, mm
        var centreLines: [(SIMD2<Double>, SIMD2<Double>)] = []
        var centreMarks: [(SIMD2<Double>, Double)] = []        // centre, the feature's radius (metres)
        var cut: (SIMD2<Double>, SIMD2<Double>, SIMD2<Double>, String)? = nil   // a cutting-plane line: ends, arrows' way, letter
    }
    @Published var views: [View] = []
    @Published var status = ""
    @Published var throughSelection = true { didSet { recut() } }
    @Published var hatch = true { didSet { canvas?.needsDisplay = true } }
    @Published var centreLines = true { didSet { canvas?.needsDisplay = true } }
    // "Dimensions on" (DrawingDims.swift; his 09:18: "if you say dimensions on, it gives you every major criteria and thing
    // you would need to build that as if... a machinist was trying to build it using good drawing standards") and GD&T
    @Published var dimensionsOn = false { didSet { recut() } }
    @Published var gdtOn = true { didSet { recut() } }
    var dims: [Dim] = []
    var datums: [Datum] = []
    var notes: [String] = []
    var margins: [String: (top: Double, bottom: Double, left: Double, right: Double)] = [:]   // per view, sheet mm, for the dimensions
    var hits: [(Int, CGRect)] = []                     // where each driving dimension's value was drawn (canvas points): click to change it
    weak var canvas: DrawingCanvasNSView?
    private(set) var probe: Renderer?
    private var seen = -1, seenSel = "", timer: Timer?

    init(state: AppState) {
        self.state = state
        probe = Headless.makeRenderer(state)
        probe?.gridMargin = 0.01; probe?.gridTargetCells = 262_144
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in self?.watch() }
        recut()
    }
    deinit { timer?.invalidate() }
    func close() { timer?.invalidate(); timer = nil; state.drawing = nil }

    private func watch() {
        let sel = state.selId ?? ""
        if state.docVersion != seen || (throughSelection && sel != seenSel) { recut() }
    }
    private func cutPoint(_ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> SIMD3<Double> {
        if throughSelection, let p = state.selectedPart { return SIMD3(p.pos[0], p.pos[1], p.pos[2]) }
        return (lo + hi) / 2
    }
    // a box's corners on a plane: the smallest rectangle holding them
    private func onPlane(_ pl: Drawing.Plane, _ lo3: SIMD3<Double>, _ hi3: SIMD3<Double>) -> (SIMD2<Double>, SIMD2<Double>) {
        var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
        for k in 0..<8 {
            let p = SIMD3<Double>(k & 1 == 0 ? lo3.x : hi3.x, k & 2 == 0 ? lo3.y : hi3.y, k & 4 == 0 ? lo3.z : hi3.z)
            let q = SIMD2(simd_dot(p - pl.origin, pl.u), simd_dot(p - pl.origin, pl.v))
            lo = simd_min(lo, q); hi = simd_max(hi, q)
        }
        return (lo, hi)
    }
    private func box(_ lines: [[SIMD2<Double>]], else lo: SIMD2<Double>, _ hi: SIMD2<Double>) -> (SIMD2<Double>, SIMD2<Double>) {
        var a = SIMD2<Double>(repeating: .infinity), b = -a
        for l in lines { for q in l { a = simd_min(a, q); b = simd_max(b, q) } }
        return a.x > b.x ? (lo, hi) : (a, b)
    }

    func recut() {
        seen = state.docVersion; seenSel = state.selId ?? ""
        guard let r = probe, let (blo, bhi) = GroupBaker.contentBox(state.doc) else { views = []; status = "Nothing to draw yet."; canvas?.needsDisplay = true; return }
        let lo3 = SIMD3<Double>(Double(blo.x), Double(blo.y), Double(blo.z)), hi3 = SIMD3<Double>(Double(bhi.x), Double(bhi.y), Double(bhi.z))
        let mid = (lo3 + hi3) / 2, c = cutPoint(lo3, hi3)
        let t0 = CACurrentMediaTime()
        let ext = max(hi3.x - lo3.x, hi3.y - lo3.y, hi3.z - lo3.z)
        let dragging = state.interacting
        let px = max(ext / (dragging ? 700 : 2000), 1e-5)               // the views' ray spacing
        let cell = max(ext / (dragging ? 400 : 1000), 1e-5)             // the section's grid
        var out: [View] = []
        var rays = 0
        // 1. the three principal views: planes through the model's middle; rays start in front of the whole box
        for (name, word) in [("front", "front"), ("top", "top"), ("side", "right side")] {
            guard var pl = Drawing.Plane.named(name) else { continue }
            let n = simd_cross(pl.u, pl.v)
            pl.origin = n * simd_dot(mid, n)
            var (lo, hi) = onPlane(pl, lo3, hi3)
            lo -= 3 * px; hi += 3 * px
            guard let e = Drawing.outlineView(pl, lo: lo, hi: hi, px: px, depthFrom: ext * 1.5 + 0.01, probe: { r.viewProbe($0, dir: $1, hitEps: $2, nrmEps: $3, minStep: $4) }) else { continue }
            rays += e.rays
            let (vlo, vhi) = box(e.lines, else: lo, hi)
            out.append(View(title: "", note: word, kind: .outline, plane: pl, lines: e.lines, lo: vlo, hi: vhi))
        }
        // 2. SECTION A-A: the front plane through the cut point, looked at along -z (from the front)
        if var pl = Drawing.Plane.named("front") {
            let n = simd_cross(pl.u, pl.v)
            pl.origin = n * simd_dot(c, n)
            var (lo, hi) = onPlane(pl, lo3, hi3)
            lo -= 2 * cell; hi += 2 * cell
            if let s = Drawing.slice(pl, lo: lo, hi: hi, cell: cell, probe: { r.sdfProbe($0) }) {
                rays += s.nx * s.ny
                let lines = Drawing.contours(s)
                let (vlo, vhi) = box(lines, else: lo, hi)
                out.append(View(title: "SECTION A-A", note: String(format: "cut at z = %.1f mm", simd_dot(c, n) * 1000), kind: .section, plane: pl, lines: lines, lo: vlo, hi: vhi))
            }
        }
        decorate(&out, cut: c)
        if dimensionsOn { autoDimension(out) } else { dims = []; datums = []; notes = []; margins = [:] }
        layout(&out)
        views = out
        status = String(format: "%d views · rays %.3f mm apart · %.1f M rays and points · %.0f ms", out.count, px * 1000, Double(rays) / 1e6, (CACurrentMediaTime() - t0) * 1000)
        canvas?.needsDisplay = true
    }

    // Centre lines from the model's round features, and the section's cutting-plane line on the top view.
    // where along its axis a feature really is: the material just outside a hole's wall (or inside a boss's), sampled along the
    // axis on both sides of it (side: a direction across the axis); a hole's cutter reaches far past the part it cuts, so its
    // own length would be wrong
    func span(_ f: Drawing.RoundFeature, side: SIMD3<Double>) -> (Double, Double)? {
        guard let r = probe else { return nil }
        let off = f.hole ? f.radius + 2e-4 : max(f.radius - 2e-4, f.radius * 0.5)
        let N = 400
        var pts: [SIMD3<Float>] = []
        for sgn in [-1.0, 1.0] { for i in 0..<N { let t = -f.halfLength + 2 * f.halfLength * Double(i) / Double(N - 1); pts.append(SIMD3<Float>(f.centre + f.axis * t + side * off * sgn)) } }
        let d = r.sdfProbe(pts)
        guard d.count == pts.count else { return nil }
        var lo = Double.infinity, hi = -Double.infinity
        for k in pts.indices where d[k] < 0 { let t = -f.halfLength + 2 * f.halfLength * Double(k % N) / Double(N - 1); lo = min(lo, t); hi = max(hi, t) }
        return lo <= hi ? (lo, hi) : nil
    }
    private func decorate(_ v: inout [View], cut c: SIMD3<Double>) {
        let feats = Drawing.roundFeatures(state.doc)
        for i in v.indices where v[i].kind == .outline {
            let pl = v[i].plane, n = simd_normalize(simd_cross(pl.u, pl.v))
            var marks: [(SIMD2<Double>, Double)] = [], cls: [(SIMD2<Double>, SIMD2<Double>)] = []
            func P(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p - pl.origin, pl.u), simd_dot(p - pl.origin, pl.v)) }
            for f in feats {
                if abs(simd_dot(f.axis, n)) > 0.999 {
                    let q = P(f.centre)
                    // one mark per centre (a boss and its bore share one); the larger radius sets its size
                    if let k = marks.firstIndex(where: { simd_length($0.0 - q) < 1e-5 }) { marks[k].1 = max(marks[k].1, f.radius) } else { marks.append((q, f.radius)) }
                } else if abs(simd_dot(f.axis, n)) < 0.001 {
                    let side = simd_normalize(simd_cross(f.axis, n))
                    guard let (a, b) = span(f, side: side) else { continue }
                    let e0 = P(f.centre + f.axis * (a - 0.003)), e1 = P(f.centre + f.axis * (b + 0.003))
                    // one line per axis: a boss and its bore, or the same axis twice, merge into the longest
                    if let k = cls.firstIndex(where: { l in
                        let d = simd_normalize(l.1 - l.0), w = e0 - l.0
                        return abs(w.x * d.y - w.y * d.x) < 1e-5 && abs(simd_dot(simd_normalize(e1 - e0), d)) > 0.999
                    }) {
                        let d = simd_normalize(cls[k].1 - cls[k].0)
                        let ts = [cls[k].0, cls[k].1, e0, e1].map { simd_dot($0 - cls[k].0, d) }
                        cls[k] = (cls[k].0 + d * ts.min()!, cls[k].0 + d * ts.max()!)
                    } else { cls.append((e0, e1)) }
                }
            }
            v[i].centreMarks = marks; v[i].centreLines = cls
            // the section's cutting plane, seen edge-on in the top view: a line across it at the cut, 6 mm past its sides;
            // the arrows point the way SECTION A-A looks (along -z: in the top view, up the sheet)
            if v[i].note == "top", v.contains(where: { $0.kind == .section }) {
                let q = P(c)
                v[i].cut = (SIMD2(v[i].lo.x - 0.006, q.y), SIMD2(v[i].hi.x + 0.006, q.y), SIMD2(0, 1), "A")
            }
        }
    }

    // Third-angle (US): the top above the front, the right side to its right, lined up with the front (the top shares its x,
    // the side its height); SECTION A-A right of the top view, level with it. Sheet units are model millimetres; gaps 25 mm
    // between the views' dimensions (a view's title takes the first 13 under it).
    func margin(_ n: String) -> (top: Double, bottom: Double, left: Double, right: Double) { margins[n] ?? (0, 0, 0, 0) }
    func layout(_ v: inout [View]) {
        let gap = 25.0
        guard let fi = v.firstIndex(where: { $0.note == "front" }) else { return }
        let f = v[fi], mf = margin("front"), mt = margin("top"), ms = margin("right side")
        v[fi].offset = .zero
        if let ti = v.firstIndex(where: { $0.note == "top" }) { v[ti].offset = SIMD2(0, f.hi.y * 1000 + mf.top + gap + mt.bottom - v[ti].lo.y * 1000) }
        if let si = v.firstIndex(where: { $0.note == "right side" }) { v[si].offset = SIMD2(f.hi.x * 1000 + mf.right + gap + ms.left - v[si].lo.x * 1000, 0) }
        if let ai = v.firstIndex(where: { $0.kind == .section }), let ti = v.firstIndex(where: { $0.note == "top" }) {
            let t = v[ti], a = v[ai]
            // its left edge at the right side's left edge (or, if that is further left, a gap right of the top view's dimensions)
            let sideLeft = v.first(where: { $0.note == "right side" }).map { $0.lo.x * 1000 + $0.offset.x } ?? -Double.infinity
            let x = max(t.hi.x * 1000 + t.offset.x + mt.right + gap, sideLeft)
            // level with the top view: their middles at one height
            let ty = (t.lo.y + t.hi.y) / 2 * 1000 + t.offset.y
            v[ai].offset = SIMD2(x - a.lo.x * 1000, ty - (a.lo.y + a.hi.y) / 2 * 1000)
        }
    }
    var sheetBounds: CGRect {
        var r = CGRect.null
        for v in views {
            let m = margin(v.note)
            let a = v.lo * 1000 + v.offset - SIMD2(m.left, m.bottom), b = v.hi * 1000 + v.offset + SIMD2(m.right, m.top)
            r = r.union(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
        }
        guard !r.isNull else { return CGRect(x: 0, y: 0, width: 100, height: 100) }
        let notesH = notes.isEmpty ? 0 : Double(notes.count) * 4.5 + 4
        return CGRect(x: r.minX - 15, y: r.minY - 27 - notesH, width: r.width + 30, height: r.height + 42 + notesH)
    }
}

// ------------------------------------------------------------------------------------------------ the sheet
final class DrawingCanvasNSView: NSView, NSTextFieldDelegate {
    weak var ctl: DrawingController?
    private var editor: NSTextField?, editing: Int?
    var centre = CGPoint(x: 0, y: 0)                      // sheet mm at the view's middle
    var ppmm: CGFloat = 4                                  // points per sheet millimetre
    private var fitted = false
    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    func fit() {
        guard let c = ctl, bounds.width > 10 else { return }
        let b = c.sheetBounds
        centre = CGPoint(x: b.midX, y: b.midY)
        ppmm = min(bounds.width / b.width, bounds.height / b.height) * 0.92
        needsDisplay = true
    }
    func S(_ p: SIMD2<Double>) -> CGPoint { CGPoint(x: bounds.midX + (CGFloat(p.x) - centre.x) * ppmm, y: bounds.midY + (CGFloat(p.y) - centre.y) * ppmm) }
    // line weights (ASME Y14.2 as taught: 0.6 mm thick, 0.3 mm thin) on screen, kept readable at any zoom
    var thick: CGFloat { min(max(0.6 * ppmm * 0.6, 1.3), 3.2) }
    var thin: CGFloat { min(max(0.3 * ppmm * 0.6, 0.7), 1.6) }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctl, let g = NSGraphicsContext.current?.cgContext else { return }
        if !fitted && !ctl.views.isEmpty { fitted = true; fit() }
        NSColor(calibratedWhite: 0.80, alpha: 1).setFill(); bounds.fill()
        let b = ctl.sheetBounds
        let pa = S(SIMD2(Double(b.minX), Double(b.minY))), pb = S(SIMD2(Double(b.maxX), Double(b.maxY)))
        let paper = CGRect(x: pa.x, y: pa.y, width: pb.x - pa.x, height: pb.y - pa.y)
        g.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor(calibratedWhite: 0, alpha: 0.3).cgColor)
        NSColor.white.setFill(); paper.fill()
        g.setShadow(offset: .zero, blur: 0, color: nil)
        g.setLineJoin(.round); g.setLineCap(.round)
        for v in ctl.views {
            func P(_ q: SIMD2<Double>) -> CGPoint { S(q * 1000 + v.offset) }
            let path = CGMutablePath()
            for l in v.lines where l.count >= 2 {
                path.move(to: P(l[0])); for q in l.dropFirst() { path.addLine(to: P(q)) }
                if l.first == l.last && l.count > 2 { path.closeSubpath() }
            }
            // a section's cut faces hatched at 45 degrees, 3 mm apart (ASME section lining)
            if v.kind == .section && ctl.hatch {
                g.saveGState()
                g.addPath(path); g.clip(using: .evenOdd)
                let box = path.boundingBoxOfPath
                g.setStrokeColor(NSColor(calibratedWhite: 0.2, alpha: 1).cgColor); g.setLineWidth(thin)
                let step = max(3 * ppmm, 3)
                var x = box.minX - box.height
                var segs: [CGPoint] = []
                while x < box.maxX { segs += [CGPoint(x: x, y: box.minY), CGPoint(x: x + box.height, y: box.maxY)]; x += step }
                g.strokeLineSegments(between: segs)
                g.restoreGState()
            }
            // centre lines: thin long-short chains (long 6 mm, gap 1.5, short 1.5, gap 1.5 on the sheet)
            if ctl.centreLines {
                g.saveGState()
                g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(thin); g.setLineCap(.butt)
                g.setLineDash(phase: 0, lengths: [6, 1.5, 1.5, 1.5].map { $0 * ppmm })
                for (a, bq) in v.centreLines { g.strokeLineSegments(between: [P(a), P(bq)]) }
                for (q, rad) in v.centreMarks {
                    let L = rad + 0.003
                    g.strokeLineSegments(between: [P(q - SIMD2(L, 0)), P(q + SIMD2(L, 0)), P(q - SIMD2(0, L)), P(q + SIMD2(0, L))])
                }
                g.restoreGState()
            }
            // the visible lines, thick
            g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(thick)
            g.addPath(path); g.strokePath()
            // a cutting-plane line: a thick chain (long 10, gap 1.5, short 3, gap 1.5), arrows at its ends, the letter by each
            if let (a, bq, way, letter) = v.cut {
                g.saveGState()
                g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(thick); g.setLineCap(.butt)
                g.setLineDash(phase: 0, lengths: [10, 1.5, 3, 1.5].map { $0 * ppmm })
                g.strokeLineSegments(between: [P(a), P(bq)])
                g.restoreGState()
                g.setFillColor(NSColor.black.cgColor); g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(thick)
                for end in [a, bq] {
                    let d = simd_normalize(way), nrm = SIMD2(-d.y, d.x)
                    let tip = end + d * 0.007
                    g.strokeLineSegments(between: [P(end), P(tip)])
                    let base = tip - d * 0.0035
                    g.beginPath(); g.move(to: P(tip)); g.addLine(to: P(base + nrm * 0.0012)); g.addLine(to: P(base - nrm * 0.0012)); g.closePath(); g.fillPath()
                    label(letter, at: P(tip + d * 0.004), size: 3.5 * ppmm * 1.4, weight: .semibold)
                }
            }
            // a section's title under it, in sheet millimetres: 3.5 mm lettering 6 mm under the view, the note 2.5 mm under that
            if !v.title.isEmpty {
                let mid = (v.lo.x + v.hi.x) / 2
                label(v.title, at: P(SIMD2(mid, v.lo.y) + SIMD2(0, -0.006)), size: 3.5 * ppmm * 1.4, weight: .semibold)
                label(v.note, at: P(SIMD2(mid, v.lo.y) + SIMD2(0, -0.011)), size: 2.5 * ppmm * 1.4, weight: .regular)
            }
        }
        drawDimensions(ctl, g)                                // DrawingDims.swift, when Dimensions is on
        window?.invalidateCursorRects(for: self)              // the hands follow the dimensions just drawn
        // the scale bar: 10 mm of model, bottom right (the notes take the bottom left)
        let x0 = paper.maxX - 14 - 10 * ppmm, y0 = paper.minY + 12
        g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(1.2); g.setLineDash(phase: 0, lengths: [])
        g.strokeLineSegments(between: [CGPoint(x: x0, y: y0), CGPoint(x: x0 + 10 * ppmm, y: y0), CGPoint(x: x0, y: y0 - 3), CGPoint(x: x0, y: y0 + 3),
                                        CGPoint(x: x0 + 10 * ppmm, y: y0 - 3), CGPoint(x: x0 + 10 * ppmm, y: y0 + 3)])
        label("10 mm", at: CGPoint(x: x0 + 5 * ppmm, y: y0 + 4 + 2.5 * ppmm), size: 2.5 * ppmm * 1.4, weight: .regular)
    }
    // size: the font's point size; a capital letter is about 0.7 of it tall, so 3.5 mm capitals take 3.5 / 0.7 = 1.4 x 3.5 mm
    func label(_ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: min(max(size, 6), 60), weight: weight), .foregroundColor: NSColor.black])
        let sz = a.size()
        a.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
    }
    // pan and zoom, as in the sketcher: two fingers pan, the wheel and a pinch zoom at the pointer, drag pans, F fits
    // the hand over a dimension that can be changed (the places were noted as they were drawn)
    override func resetCursorRects() {
        for (_, r) in ctl?.hits ?? [] { addCursorRect(r.insetBy(dx: -3, dy: -3), cursor: .pointingHand) }
    }
    override func scrollWheel(with e: NSEvent) {
        closeEditor()
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
            centre.x -= -e.scrollingDeltaX / ppmm; centre.y -= e.scrollingDeltaY / ppmm
        } else { zoom(by: pow(1.0015, e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 12)), at: convert(e.locationInWindow, from: nil)) }
        needsDisplay = true
    }
    override func magnify(with e: NSEvent) { closeEditor(); zoom(by: 1 + e.magnification, at: convert(e.locationInWindow, from: nil)) }
    private func zoom(by f: CGFloat, at p: CGPoint) {
        let before = CGPoint(x: centre.x + (p.x - bounds.midX) / ppmm, y: centre.y + (p.y - bounds.midY) / ppmm)
        ppmm = min(max(ppmm * f, 0.05), 400)
        let after = CGPoint(x: centre.x + (p.x - bounds.midX) / ppmm, y: centre.y + (p.y - bounds.midY) / ppmm)
        centre.x += before.x - after.x; centre.y += before.y - after.y
        needsDisplay = true
    }
    // a click on a driving dimension's value opens a box over it, the number selected; Return makes the model follow
    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let ctl, let (i, r) = ctl.hits.first(where: { $0.1.insetBy(dx: -3, dy: -3).contains(p) }) { openEditor(i, at: r); return }
        closeEditor()
        window?.makeFirstResponder(self)
    }
    func openEditor(_ i: Int, at r: CGRect) {
        guard let ctl, ctl.dims.indices.contains(i), let v = DrawingController.value(of: ctl.dims[i].text) else { return }
        closeEditor()
        let f = NSTextField(frame: CGRect(x: r.midX - 45, y: r.midY - 11, width: 90, height: 22))
        f.stringValue = DrawingController.mm(v / 1000)
        f.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        f.alignment = .center
        f.appearance = NSAppearance(named: .aqua)              // a white box with black figures, like the sheet, in dark mode too
        f.backgroundColor = .white; f.textColor = .black; f.drawsBackground = true
        f.delegate = self
        addSubview(f)
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
        editor = f; editing = i
    }
    func closeEditor() { editor?.removeFromSuperview(); editor = nil; editing = nil }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) {
            let t = editor?.stringValue ?? "", i = editing
            closeEditor(); window?.makeFirstResponder(self)
            if let i, let v = Double(t.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) { ctl?.setDimension(i, mm: v) }
            needsDisplay = true
            return true
        }
        if sel == #selector(NSResponder.cancelOperation(_:)) { closeEditor(); window?.makeFirstResponder(self); return true }
        return false
    }
    override func mouseDragged(with e: NSEvent) { centre.x -= e.deltaX / ppmm; centre.y += e.deltaY / ppmm; needsDisplay = true }
    override func keyDown(with e: NSEvent) { if e.charactersIgnoringModifiers?.lowercased() == "f" { fit() } else { super.keyDown(with: e) } }
}

struct DrawingCanvas: NSViewRepresentable {
    @ObservedObject var ctl: DrawingController
    func makeNSView(context: Context) -> DrawingCanvasNSView { let v = DrawingCanvasNSView(); v.ctl = ctl; ctl.canvas = v; return v }
    func updateNSView(_ v: DrawingCanvasNSView, context: Context) { v.needsDisplay = true }
}

struct DrawingWorkspace: View {
    @ObservedObject var ctl: DrawingController
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "doc.plaintext").foregroundStyle(.secondary)
                Text("Drawing").font(.headline)
                Picker("A-A through", selection: $ctl.throughSelection) {
                    Text("the selection").tag(true); Text("the middle").tag(false)
                }.fixedSize().help("where SECTION A-A cuts: through the middle of the part selected (a hole's axis, a boss), or of the whole model")
                Toggle("Dimensions", isOn: $ctl.dimensionsOn).help("dimension the part as a machinist needs it: overall sizes, steps, holes (n X, THRU) located from the left and front edges, true radii, a tolerance note")
                Menu("Show") {
                    Toggle("GD&T: datums, basic locations, position and flatness", isOn: $ctl.gdtOn).disabled(!ctl.dimensionsOn)
                    Toggle("Centre lines", isOn: $ctl.centreLines)
                    Toggle("Section hatching", isOn: $ctl.hatch)
                }.fixedSize().help("what the sheet shows besides the views")
                Spacer()
                Button { ctl.canvas?.fit() } label: { Label("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }.help("Fit the sheet in the view (F)")
                Button("Done") { ctl.close() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).help("back to the 3D view alone")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            DrawingCanvas(ctl: ctl)
            Divider()
            HStack {
                Text(ctl.dimensionsOn ? "Click a dimension to change it: the model follows (the datums stay put). Third-angle (US)."
                                      : "Third-angle (US): the top view above the front, the right side to its right; SECTION A-A beside the top. Change the model and the drawing follows.")
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(ctl.status).monospacedDigit().foregroundStyle(.secondary)
            }.font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
        }
    }
}
