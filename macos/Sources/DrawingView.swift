// Chimera Modeler (macOS): THE DRAWING WORKSPACE, stage 1 of docs/DRAWINGS-PLAN.md (asked for 2026-12-07: "I want to do the
// drawing module first. That's huge"). His rules (08:33): US practice (third-angle), plain views first (a title block later,
// at output), radii always true, construction lines at fillets dotted and toggleable.
//
// Stage 1: SECTIONS, LIVE. The model cut through the middle three ways (or through the selected part's middle), laid out as
// a US drawing lays out its views: the front, the top above it, the right side to its right, each lined up with the front.
// The cut faces are hatched at 45 degrees. Every change to the model re-cuts them (a timer watches the scene's docVersion,
// which the camera never moves). The 3D view and the inspector stay beside the sheet, so a blend changed there shows here.
// The sections are measured by a renderer of the drawing's own (a measuring one: small grid margin, many cells), never the
// 3D view's, so drawing never disturbs what is on screen.
import AppKit
import SwiftUI
import simd

final class DrawingController: ObservableObject {
    unowned let state: AppState
    struct View { var title: String; var note: String; var plane: Drawing.Plane; var lines: [[SIMD2<Double>]]; var lo: SIMD2<Double>; var hi: SIMD2<Double>
                  var offset = SIMD2<Double>.zero }           // where its plane origin sits on the sheet (mm)
    @Published var views: [View] = []
    @Published var status = ""
    @Published var throughSelection = true { didSet { recut() } }
    @Published var hatch = true { didSet { canvas?.needsDisplay = true } }
    weak var canvas: DrawingCanvasNSView?
    private var probe: Renderer?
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

    // the cut point: the selected part's middle, or the middle of everything
    private func cutPoint(_ lo: SIMD3<Double>, _ hi: SIMD3<Double>) -> SIMD3<Double> {
        if throughSelection, let p = state.selectedPart { return SIMD3(p.pos[0], p.pos[1], p.pos[2]) }
        return (lo + hi) / 2
    }

    func recut() {
        seen = state.docVersion; seenSel = state.selId ?? ""
        guard let r = probe, let (blo, bhi) = GroupBaker.contentBox(state.doc) else { views = []; status = "Nothing to draw yet."; canvas?.needsDisplay = true; return }
        let lo3 = SIMD3<Double>(Double(blo.x), Double(blo.y), Double(blo.z)), hi3 = SIMD3<Double>(Double(bhi.x), Double(bhi.y), Double(bhi.z))
        let c = cutPoint(lo3, hi3)
        let t0 = CACurrentMediaTime()
        // cells: a thousandth of the model's size (finer than 0.01 mm never), coarser while something is being dragged
        let ext = max(hi3.x - lo3.x, hi3.y - lo3.y, hi3.z - lo3.z)
        let cell = max(ext / (state.interacting ? 400 : 1000), 1e-5)
        var out: [View] = []
        var points = 0
        let names: [(String, String, String)] = [("front", "SECTION A-A", "front"), ("top", "SECTION B-B", "top"), ("side", "SECTION C-C", "right side")]
        for (plane, title, word) in names {
            guard var pl = Drawing.Plane.named(plane) else { continue }
            let n = simd_cross(pl.u, pl.v)
            pl.origin = n * simd_dot(c, n)                    // the plane through the cut point, its in-plane origin at the world's
            var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
            for k in 0..<8 {
                let p = SIMD3<Double>(k & 1 == 0 ? lo3.x : hi3.x, k & 2 == 0 ? lo3.y : hi3.y, k & 4 == 0 ? lo3.z : hi3.z)
                let q = SIMD2(simd_dot(p - pl.origin, pl.u), simd_dot(p - pl.origin, pl.v))
                lo = simd_min(lo, q); hi = simd_max(hi, q)
            }
            lo -= 2 * cell; hi += 2 * cell
            guard let s = Drawing.slice(pl, lo: lo, hi: hi, cell: cell, probe: { r.sdfProbe($0) }) else { continue }
            points += s.nx * s.ny
            let depth = simd_dot(c, n) * 1000
            let lines = Drawing.contours(s)
            // the view's box: its outline's own (the parts' reach box is far bigger: a cutter reaches well past the part)
            var vlo = SIMD2<Double>(repeating: .infinity), vhi = -vlo
            for l in lines { for q in l { vlo = simd_min(vlo, q); vhi = simd_max(vhi, q) } }
            if vlo.x > vhi.x { vlo = lo; vhi = hi }
            out.append(View(title: title, note: String(format: "%@, cut at %.1f mm", word, depth), plane: pl, lines: lines, lo: vlo, hi: vhi))
        }
        layout(&out)
        views = out
        status = String(format: "%d sections · %.3f mm cells · %.1f M points · %.0f ms", out.count, cell * 1000, Double(points) / 1e6, (CACurrentMediaTime() - t0) * 1000)
        canvas?.needsDisplay = true
    }

    // Third-angle (US): the top view above the front, the right side to the front's right, each lined up with the front
    // (the top shares the front's x, the side shares its height). Sheet units are model millimetres; gaps 25 mm (a view's
    // title takes the first 13 under it).
    func layout(_ v: inout [View]) {
        guard v.count == 3 else { return }
        let gap = 25.0
        let f = v[0], t = v[1], s = v[2]
        v[0].offset = .zero
        // the top: the same x as the front; its lowest point 20 mm above the front's highest
        v[1].offset = SIMD2(0, (f.hi.y - t.lo.y) * 1000 + gap)
        // the side: the same height as the front; its left edge 20 mm right of the front's right edge
        v[2].offset = SIMD2((f.hi.x - s.lo.x) * 1000 + gap, 0)
        _ = s
    }
    // every view's box on the sheet (mm)
    var sheetBounds: CGRect {
        var r = CGRect.null
        for v in views {
            let a = v.lo * 1000 + v.offset, b = v.hi * 1000 + v.offset
            r = r.union(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y))
        }
        // 15 mm round the views, and 12 more under them for their titles (3.5 mm lettering, 6 and 11 mm under each view)
        guard !r.isNull else { return CGRect(x: 0, y: 0, width: 100, height: 100) }
        return CGRect(x: r.minX - 15, y: r.minY - 27, width: r.width + 30, height: r.height + 42)
    }
}

// ------------------------------------------------------------------------------------------------ the sheet
final class DrawingCanvasNSView: NSView {
    weak var ctl: DrawingController?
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

    override func draw(_ dirtyRect: NSRect) {
        guard let ctl, let g = NSGraphicsContext.current?.cgContext else { return }
        if !fitted && !ctl.views.isEmpty { fitted = true; fit() }
        NSColor(calibratedWhite: 0.80, alpha: 1).setFill(); bounds.fill()
        // the paper: the views' box
        let b = ctl.sheetBounds
        let pa = S(SIMD2(Double(b.minX), Double(b.minY))), pb = S(SIMD2(Double(b.maxX), Double(b.maxY)))
        let paper = CGRect(x: pa.x, y: pa.y, width: pb.x - pa.x, height: pb.y - pa.y)
        g.setShadow(offset: CGSize(width: 0, height: -2), blur: 8, color: NSColor(calibratedWhite: 0, alpha: 0.3).cgColor)
        NSColor.white.setFill(); paper.fill()
        g.setShadow(offset: .zero, blur: 0, color: nil)
        for v in ctl.views {
            func P(_ q: SIMD2<Double>) -> CGPoint { S(q * 1000 + v.offset) }
            let path = CGMutablePath()
            for l in v.lines where l.count > 2 {
                path.move(to: P(l[0])); for q in l.dropFirst() { path.addLine(to: P(q)) }
                if l.first == l.last { path.closeSubpath() }
            }
            // the cut faces hatched at 45 degrees, 3 mm apart on the sheet (ASME section lining)
            if ctl.hatch {
                g.saveGState()
                g.addPath(path); g.clip(using: .evenOdd)
                let box = path.boundingBoxOfPath
                g.setStrokeColor(NSColor(calibratedWhite: 0.25, alpha: 1).cgColor); g.setLineWidth(0.7)
                let step = max(3 * ppmm, 3)
                var x = box.minX - box.height
                var segs: [CGPoint] = []
                while x < box.maxX { segs += [CGPoint(x: x, y: box.minY), CGPoint(x: x + box.height, y: box.maxY)]; x += step }
                g.strokeLineSegments(between: segs)
                g.restoreGState()
            }
            g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(1.6); g.setLineJoin(.round)
            g.addPath(path); g.strokePath()
            // the title under the view, in sheet millimetres: 3.5 mm lettering (the drafting standard's usual height) 6 mm under
            // the view, the note in 2.5 mm under that
            let mid = (v.lo.x + v.hi.x) / 2
            label(v.title, at: P(SIMD2(mid, v.lo.y) + SIMD2(0, -0.006)), size: 3.5 * ppmm * 1.4, weight: .semibold)
            label(v.note, at: P(SIMD2(mid, v.lo.y) + SIMD2(0, -0.011)), size: 2.5 * ppmm * 1.4, weight: .regular)
        }
        // the scale bar: 10 mm of model
        let x0 = paper.minX + 14, y0 = paper.minY + 12
        g.setStrokeColor(NSColor.black.cgColor); g.setLineWidth(1.2)
        g.strokeLineSegments(between: [CGPoint(x: x0, y: y0), CGPoint(x: x0 + 10 * ppmm, y: y0), CGPoint(x: x0, y: y0 - 3), CGPoint(x: x0, y: y0 + 3),
                                        CGPoint(x: x0 + 10 * ppmm, y: y0 - 3), CGPoint(x: x0 + 10 * ppmm, y: y0 + 3)])
        label("10 mm", at: CGPoint(x: x0 + 5 * ppmm, y: y0 + 4 + 2.5 * ppmm), size: 2.5 * ppmm * 1.4, weight: .regular)
    }
    // size: the font's point size; a capital letter is about 0.7 of it tall, so 3.5 mm capitals take 3.5 / 0.7 = 1.4 x 3.5 mm
    private func label(_ s: String, at p: CGPoint, size: CGFloat, weight: NSFont.Weight) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: min(max(size, 6), 60), weight: weight), .foregroundColor: NSColor.black])
        let sz = a.size()
        a.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
    }
    // pan and zoom, as in the sketcher: two fingers pan, the wheel and a pinch zoom at the pointer, F fits
    override func scrollWheel(with e: NSEvent) {
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
            centre.x -= -e.scrollingDeltaX / ppmm; centre.y -= e.scrollingDeltaY / ppmm
        } else { zoom(by: pow(1.0015, e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 1 : 12)), at: convert(e.locationInWindow, from: nil)) }
        needsDisplay = true
    }
    override func magnify(with e: NSEvent) { zoom(by: 1 + e.magnification, at: convert(e.locationInWindow, from: nil)) }
    private func zoom(by f: CGFloat, at p: CGPoint) {
        let before = CGPoint(x: centre.x + (p.x - bounds.midX) / ppmm, y: centre.y + (p.y - bounds.midY) / ppmm)
        ppmm = min(max(ppmm * f, 0.05), 400)
        let after = CGPoint(x: centre.x + (p.x - bounds.midX) / ppmm, y: centre.y + (p.y - bounds.midY) / ppmm)
        centre.x += before.x - after.x; centre.y += before.y - after.y
        needsDisplay = true
    }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self) }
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
                Picker("Cut through", selection: $ctl.throughSelection) {
                    Text("the selected part's middle").tag(true); Text("the middle of everything").tag(false)
                }.fixedSize().help("where the three sections cut: through the middle of the part selected (a hole's axis, a boss), or of the whole model")
                Toggle("Hatching", isOn: $ctl.hatch).help("the cut faces drawn with 45-degree section lines")
                Spacer()
                Button { ctl.canvas?.fit() } label: { Label("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }.help("Fit the sheet in the view (F)")
                Button("Done") { ctl.close() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).help("back to the 3D view alone")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            DrawingCanvas(ctl: ctl)
            Divider()
            HStack {
                Text("Third-angle (US): the top view above the front, the right side to its right. Change the model and the sections follow.")
                    .foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(ctl.status).monospacedDigit().foregroundStyle(.secondary)
            }.font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
        }
    }
}
