// Chimera Modeler (macOS): the sketcher view, NX / CATIA style (asked for 2026-12-06: "a sketcher view and you draw it
// in 2D and then you pop over to 3D... I want that to be fucking clean"). It takes the window while you sketch; the 3D
// view stays beside it, showing the solid as the sketch changes.
// - Draw: line chains, rectangles (corner or centre), circles, 3-point arcs, tangent arcs, slots, polygons, splines,
//   points. Snaps as you go (endpoints, midpoints, centres, onto curves, level / plumb with the last point, in line with
//   other points), and each snap becomes a constraint (coincident, midpoint, point on curve, horizontal, vertical).
//   Type a number while drawing for an exact length (a circle's: its diameter).
// - Modify: trim, extend, fillet, chamfer, offset, mirror, patterns, construction on/off, delete.
// - Constrain the selection (a constraint that would break the sketch is refused, and says so); Dimension: click what to
//   measure, place the label, type the value (any units: 25, 1.5 in, 4' 6").
// - The sketch is coloured by how defined it is: blue still free, white fully decided, orange dashed construction, red
//   what can't be met. The bar below says how many degrees of freedom are left.
// Mouse wheel zooms at the pointer; two fingers pan; pinch zooms; right or middle drag pans; F fits.
import SwiftUI
import AppKit
import simd
import UniformTypeIdentifiers

enum SketchTool: String, CaseIterable {
    case select, line, rect, centreRect, circle, arc, tangentArc, slot, polygon, spline, point, trim, extend, fillet, chamfer, mirror, dimension
    var label: String {
        ["select": "Select", "line": "Line", "rect": "Rectangle", "centreRect": "Centre rect", "circle": "Circle", "arc": "Arc", "tangentArc": "Tangent arc",
         "slot": "Slot", "polygon": "Polygon", "spline": "Spline", "point": "Point", "trim": "Trim", "extend": "Extend", "fillet": "Fillet",
         "chamfer": "Chamfer", "mirror": "Mirror", "dimension": "Dimension"][rawValue]!
    }
    var icon: String {
        ["select": "cursorarrow", "line": "line.diagonal", "rect": "rectangle", "centreRect": "rectangle.center.inset.filled", "circle": "circle",
         "arc": "circle.bottomhalf.filled", "tangentArc": "arrow.turn.up.right", "slot": "capsule", "polygon": "hexagon", "spline": "scribble",
         "point": "smallcircle.filled.circle", "trim": "scissors", "extend": "arrow.right.to.line", "fillet": "rectangle.roundedtop",
         "chamfer": "square.on.square.dashed", "mirror": "arrow.left.and.right.righttriangle.left.righttriangle.right", "dimension": "ruler"][rawValue]!
    }
    var key: String {
        ["select": "Esc", "line": "L", "rect": "R", "centreRect": "⇧R", "circle": "C", "arc": "A", "tangentArc": "⇧A", "slot": "⇧S", "polygon": "⇧P",
         "spline": "S", "point": "P", "trim": "T", "extend": "⇧E", "fillet": "⇧F", "chamfer": "⇧C", "mirror": "M", "dimension": "D"][rawValue]!
    }
    var hint: String {
        switch self {
        case .select: return "Click to select (shift adds), drag to move, drag empty space to box-select. Delete removes; X makes construction."
        case .line: return "Click points; type a length for an exact one; click the first point to close; Esc or Return ends."
        case .rect: return "Click one corner, then the opposite one."
        case .centreRect: return "Click the centre, then a corner."
        case .circle: return "Click the centre, then the rim (or type a diameter)."
        case .arc: return "Click the start, the end, then a point the arc passes through."
        case .tangentArc: return "Start on the end of a line or arc, then click where the arc ends."
        case .slot: return "Click one end's centre, the other's, then how wide."
        case .polygon: return "Click the centre, then a corner (sides: in the panel)."
        case .spline: return "Click the points it passes through; Return or double-click ends."
        case .point: return "Click to place a point."
        case .trim: return "Click the piece of a curve to cut away (back to where it crosses others)."
        case .extend: return "Click near a line's end to run it on to the next curve."
        case .fillet: return "Click a corner where two lines meet to round it (radius: in the panel)."
        case .chamfer: return "Click a corner where two lines meet to cut it (distance: in the panel)."
        case .mirror: return "Select what to mirror, then click the line to mirror it in."
        case .dimension: return "Click a line, circle, two points, a point and a line, or two lines; click to place; type the value."
        }
    }
}

// ------------------------------------------------------------------------------------------------ the controller
final class SketchController: ObservableObject {
    unowned let state: AppState
    let partId: String
    @Published var sketch: Sketch
    @Published var tool: SketchTool = .line { didSet { canvas?.resetTool(); hint = tool.hint } }
    @Published var selection: Set<String> = [] { didSet { canvas?.needsDisplay = true } }
    @Published var report = SolveReport()
    @Published var hint = SketchTool.line.hint
    @Published var message = ""                         // a refusal or a warning, shown in red for a moment
    @Published var cursor: SIMD2<Double>? = nil
    @Published var showConstraints = true { didSet { canvas?.needsDisplay = true } }
    @Published var show3D = true
    @Published var gridSnap = false
    @Published var filletRadius = 0.005
    @Published var chamferDist = 0.003
    @Published var offsetDist = 0.005
    @Published var polygonSides = 6.0
    @Published var patternCount = 4.0
    @Published var patternStep = 0.02
    @Published var patternAngle = 360.0
    weak var canvas: SketchCanvasNSView?
    // which of the part's sketches is open: "sketch" (a profile; a loft's bottom) or "sketch2" (a sweep's path, a loft's top)
    @Published var which = "sketch" { didSet { if which != oldValue { loadWhich(); canvas?.resetTool(); canvas?.fit() } } }
    init(state: AppState, partId: String) {
        self.state = state; self.partId = partId
        sketch = Sketch()
        loadWhich()
    }
    private func loadWhich() {
        let p = state.doc.parts.first { $0.id == partId }
        var sk: Sketch
        if which == "sketch2" { sk = p?.sketch2 ?? (p?.type == "sweep" ? defaultSweepPath : defaultLoftTop) }
        else if p?.type == "sweep" { sk = p?.sketch ?? defaultSweepProfile }
        else if p?.type == "loft" { sk = p?.sketch ?? defaultLoftBottom }
        else { sk = p?.sketch ?? (p?.profile.map { Sketch.from(profile: $0, scale: SIMD2(p!.size[0], p!.size[1]), revolve: p!.type == "revolve") } ?? Sketch()) }
        report = sk.solve()
        sketch = sk
    }
    var whichNames: (String, String)? {
        switch part?.type { case "sweep": return ("Profile", "Path"); case "loft": return ("Bottom", "Top"); default: return nil }
    }
    var part: Part? { state.doc.parts.first { $0.id == partId } }
    var units: String { sketch.units }
    func L(_ v: Double) -> String { formatLength(v, units) }
    // change the sketch and solve; refused (and said why) if it leaves constraints unmet that were met before
    @discardableResult func apply(commit: Bool = true, guardConflicts: Bool = false, _ f: (inout Sketch) -> Void) -> Bool {
        var s = sketch
        f(&s)
        let r = s.solve()
        if guardConflicts && !r.converged && report.converged {
            message = "That would over-define the sketch: it conflicts with what's already there."
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.message = "" }
            return false
        }
        sketch = s; report = r
        push(commit)
        return true
    }
    // the sketch into its part (and the part's size from it): one undo step when committed
    func push(_ commit: Bool) {
        guard let i = state.doc.parts.firstIndex(where: { $0.id == partId }) else { return }
        if which == "sketch2" { state.doc.parts[i].sketch2 = sketch } else { state.doc.parts[i].sketch = sketch }
        if state.doc.parts[i].extrude == nil { state.doc.parts[i].extrude = ExtrudeSpec() }
        state.doc.parts[i].fitToSketch()
        if commit { state.commit() } else { state.touch() }
        canvas?.needsDisplay = true
    }
    func reload() {
        if let s = which == "sketch2" ? part?.sketch2 : part?.sketch { sketch = s; report = sketch.solve() }
        canvas?.needsDisplay = true
    }
    func undo() { state.undo(); reload() }
    func redo() { state.redo(); reload() }
    // ---------------------------------------------------------------- the selection's constraints
    private var selPoints: [String] { sketch.points.map(\.id).filter { selection.contains($0) } }
    private var selCurves: [SKCurve] { sketch.curves.filter { selection.contains($0.id) } }
    func can(_ kind: String) -> Bool {
        let p = selPoints.count, c = selCurves, lines = c.filter { $0.kind == "line" }.count, round = c.filter { $0.kind == "arc" || $0.kind == "circle" }.count
        switch kind {
        case "coincident": return (p == 2 && c.isEmpty) || (p == 1 && c.count == 1)
        case "horizontal", "vertical": return (lines >= 1 && c.count == lines && p == 0) || (p == 2 && c.isEmpty)
        case "parallel", "perpendicular", "collinear": return lines == 2 && c.count == 2 && p == 0
        case "equal": return c.count == 2 && p == 0 && (lines == 2 || round == 2)
        case "tangent": return c.count == 2 && p == 0 && round >= 1
        case "midpoint": return p == 1 && lines == 1 && c.count == 1
        case "symmetric": return p == 2 && lines == 1 && c.count == 1
        case "concentric": return round == 2 && c.count == 2 && p == 0
        case "fix": return p >= 1 && c.isEmpty
        default: return false
        }
    }
    func constrainSelection(_ kind: String) {
        guard can(kind) else { return }
        let pts = selPoints, cs = selCurves.map(\.id)
        apply(guardConflicts: true) { s in
            switch kind {
            case "horizontal", "vertical":
                if pts.count == 2 { s.constrain(kind, pts) } else { for c in cs { s.constrain(kind, [c]) } }
            case "coincident": s.constrain(cs.isEmpty ? "coincident" : "pointOnCurve", pts + cs)
            case "midpoint": s.constrain("midpoint", pts + cs)
            case "symmetric": s.constrain("symmetric", pts + cs)
            case "fix": for p in pts { if let i = s.points.firstIndex(where: { $0.id == p }) { s.points[i].fixed.toggle() } }
            case "tangent":
                let a = s.curve(cs[0])!, b = s.curve(cs[1])!
                var inside = 0.0
                if a.kind != "line" && b.kind != "line" {
                    let d = simd_length(s.P(a.p[0]) - s.P(b.p[0])); inside = d < max(s.radius(a), s.radius(b)) ? 1 : 0
                }
                s.constrain("tangent", a.kind == "line" ? [cs[0], cs[1]] : (b.kind == "line" ? [cs[1], cs[0]] : cs), value: inside)
            default: s.constrain(kind, cs)
            }
        }
    }
    func toggleConstruction() {
        let ids = selection
        apply { s in for i in s.curves.indices where ids.contains(s.curves[i].id) { s.curves[i].construction.toggle() } }
    }
    func deleteSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        apply { s in
            // a fixed point asked to go: unfix it first so it can
            for i in s.points.indices where ids.contains(s.points[i].id) { s.points[i].fixed = false }
            s.remove(ids)
        }
        selection = []
    }
    func offsetSelection() {
        let ids = selCurves.map(\.id), d = offsetDist
        guard !ids.isEmpty else { message = "Select the curves to offset first."; return }
        var made: [String] = []
        apply { s in made = s.offset(ids, by: d) }
        selection = Set(made)
    }
    func patternSelection(circular: Bool) {
        let ids = selCurves.map(\.id)
        guard !ids.isEmpty else { message = "Select what to repeat first."; return }
        let n = Int(patternCount), step = patternStep, ang = patternAngle * .pi / 180
        apply { s in
            if circular {
                // round the selection's first fixed point, else the origin
                let o = s.points.first { $0.fixed }.map { SIMD2($0.x, $0.y) } ?? .zero
                _ = s.patternCircular(ids, count: n, centre: o, total: ang)
            } else { _ = s.patternLinear(ids, count: n, step: SIMD2(step, 0)) }
        }
    }
    func importDrawing() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "dxf") ?? .data, .svg]
        panel.message = "A drawing to bring into the sketch (DXF or SVG)"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        let got = url.pathExtension.lowercased() == "svg" ? DrawingImport.svg(data) : DrawingImport.dxf(String(decoding: data, as: UTF8.self))
        guard let incoming = got else { message = "Nothing I could read in \(url.lastPathComponent)."; return }
        apply { s in
            if s.curves.isEmpty && s.points.isEmpty { s = incoming; return }
            s.merge(incoming)
        }
        canvas?.fit()
    }
    func chooseUnderlay() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "A picture to trace over (a plan, a scan, a photo)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let w = max(sketch.extent, units == "m" || units == "ft" ? 10 : 0.2)
        apply { s in s.underlay = url.path; s.underlayFrame = [-w / 2, -w / 2, w, w] }
        canvas?.loadUnderlay()
    }
    // a dimension's value typed in (in the sketch's units unless written otherwise)
    func setDimension(_ id: String, _ text: String) {
        guard let k = sketch.constraints.first(where: { $0.id == id }) else { return }
        var v: Double?
        if k.kind == "angle" { v = Double(text.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespaces)).map { $0 * .pi / 180 } }
        else { v = parseLength(text, units) }
        guard let val = v, val.isFinite, k.kind == "angle" || val > 0 || k.kind == "dx" || k.kind == "dy" else { message = "\"\(text)\" isn't a length I can read."; return }
        apply(guardConflicts: true) { s in
            if let i = s.constraints.firstIndex(where: { $0.id == id }) {
                // dx / dy keep their sign as drawn
                if (k.kind == "dx" || k.kind == "dy") && s.constraints[i].value < 0 && val > 0 { s.constraints[i].value = -val } else { s.constraints[i].value = val }
            }
        }
    }
    func finish() { state.sketcher = nil }
}
extension Sketch {
    // another sketch's points, curves and constraints added, renamed so nothing collides
    mutating func merge(_ o: Sketch) {
        var map: [String: String] = [:]
        for p in o.points { let n = newID("p"); map[p.id] = n; points.append(SKPoint(id: n, x: p.x, y: p.y, fixed: p.fixed)) }
        for c in o.curves { let n = newID(String(c.id.prefix(1))); map[c.id] = n; var cc = c; cc.id = n; cc.p = c.p.map { map[$0] ?? $0 }; curves.append(cc) }
        for k in o.constraints { let n = newID("k"); var kk = k; kk.id = n; kk.refs = k.refs.map { map[$0] ?? $0 }; constraints.append(kk) }
    }
    // what a dimension measures right now (to start it at the drawing's own size)
    func measure(_ kind: String, _ refs: [String]) -> Double {
        func pt(_ i: Int) -> SIMD2<Double>? { point(refs[i]).map { SIMD2($0.x, $0.y) } }
        func cv(_ i: Int) -> SKCurve? { i < refs.count ? curve(refs[i]) : nil }
        switch kind {
        case "length": if let c = cv(0) { return simd_length(P(c.p[1]) - P(c.p[0])) }
        case "radius": if let c = cv(0) { return radius(c) }
        case "diameter": if let c = cv(0) { return 2 * radius(c) }
        case "dx": if let a = pt(0), let b = pt(1) { return b.x - a.x }
        case "dy": if let a = pt(0), let b = pt(1) { return b.y - a.y }
        case "distance":
            if let a = pt(0), refs.count > 1, let b = pt(1) { return simd_length(a - b) }
            if let a = pt(0), let l = cv(1) { let p0 = P(l.p[0]), d = P(l.p[1]) - p0; return abs((a - p0).x * d.y - (a - p0).y * d.x) / max(simd_length(d), 1e-18) }
            if let l1 = cv(0), let l2 = cv(1) { let a = P(l2.p[0]), p0 = P(l1.p[0]), d = P(l1.p[1]) - p0; return abs((a - p0).x * d.y - (a - p0).y * d.x) / max(simd_length(d), 1e-18) }
        case "angle":
            if let a = cv(0), let b = cv(1) {
                let d1 = simd_normalize(P(a.p[1]) - P(a.p[0])), d2 = simd_normalize(P(b.p[1]) - P(b.p[0]))
                var ang = atan2(d1.x * d2.y - d1.y * d2.x, simd_dot(d1, d2)); if ang < 0 { ang += 2 * .pi }; return ang
            }
        default: break
        }
        return 0
    }
}

// ------------------------------------------------------------------------------------------------ the canvas
final class SketchCanvasNSView: NSView, NSTextFieldDelegate {
    weak var ctl: SketchController?
    var centre = SIMD2<Double>(0, 0)
    var ppm = 2500.0                                      // pixels per metre
    private var underlayImage: NSImage?
    // what a tool has gathered so far
    private var chainLast: String? = nil, chainFirst: String? = nil
    private var clicks: [SIMD2<Double>] = []
    private var clickSnaps: [Snap] = []
    private var splinePts: [String] = []
    private var dimPicks: [String] = []
    private var dimPlace: SIMD2<Double>? = nil
    private var mouse: SIMD2<Double>? = nil
    private var snap: Snap? = nil
    private var hover: String? = nil
    private var dragFrom: SIMD2<Double>? = nil, dragPoint: String? = nil, dragCurve: String? = nil, boxFrom: CGPoint? = nil, boxTo: CGPoint? = nil
    private var panFrom: CGPoint? = nil
    private var entry: NSTextField? = nil, entryAction: ((String) -> Void)? = nil
    private var dimRects: [String: CGRect] = [:], glyphRects: [(String, CGRect)] = []
    struct Snap { var pos: SIMD2<Double>; var point: String? = nil; var curve: String? = nil; var mid: Bool = false; var hv: Character? = nil; var guide: [SIMD2<Double>] = [] }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { false }
    override func viewDidMoveToWindow() {
        window?.acceptsMouseMovedEvents = true
        window?.makeFirstResponder(self)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect, .mouseEnteredAndExited], owner: self))
        loadUnderlay()
        if (ctl?.sketch.points.isEmpty ?? true) {
            ppm = (ctl?.units == "m" || ctl?.units == "ft") ? 60 : 2500
        } else { fit() }
    }
    func labelRect(_ id: String) -> CGRect? { dimRects[id] }   // where a dimension's value is drawn (Tour.swift aims at it)
    func loadUnderlay() { underlayImage = ctl?.sketch.underlay.flatMap { NSImage(contentsOfFile: $0) }; needsDisplay = true }
    func resetTool() { chainLast = nil; chainFirst = nil; clicks = []; clickSnaps = []; splinePts = []; dimPicks = []; dimPlace = nil; closeEntry(); needsDisplay = true }
    func fit() {
        guard let s = ctl?.sketch, !s.points.isEmpty, bounds.width > 10 else { return }
        var lo = SIMD2<Double>(repeating: .infinity), hi = -lo
        for p in s.points { lo = simd_min(lo, SIMD2(p.x, p.y)); hi = simd_max(hi, SIMD2(p.x, p.y)) }
        for c in s.curves where c.kind == "circle" { let o = s.P(c.p[0]); lo = simd_min(lo, o - c.r); hi = simd_max(hi, o + c.r) }
        centre = (lo + hi) / 2
        let span = max(hi - lo, SIMD2(1e-3, 1e-3))
        ppm = min(Double(bounds.width) / span.x, Double(bounds.height) / span.y) * 0.75
        needsDisplay = true
    }
    // world <-> screen
    func S(_ w: SIMD2<Double>) -> CGPoint { CGPoint(x: Double(bounds.midX) + (w.x - centre.x) * ppm, y: Double(bounds.midY) + (w.y - centre.y) * ppm) }
    func W(_ p: CGPoint) -> SIMD2<Double> { SIMD2(centre.x + (Double(p.x) - Double(bounds.midX)) / ppm, centre.y + (Double(p.y) - Double(bounds.midY)) / ppm) }

    // ---------------------------------------------------------------- drawing
    private let cBack = NSColor(calibratedRed: 0.105, green: 0.11, blue: 0.125, alpha: 1)
    private let cDefined = NSColor(calibratedWhite: 0.93, alpha: 1)
    private let cFree = NSColor(calibratedRed: 0.42, green: 0.68, blue: 1.0, alpha: 1)
    private let cCons = NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.26, alpha: 0.9)
    private let cSel = NSColor(calibratedRed: 1.0, green: 0.84, blue: 0.25, alpha: 1)
    private let cBad = NSColor(calibratedRed: 1.0, green: 0.33, blue: 0.33, alpha: 1)
    private let cDim = NSColor(calibratedRed: 0.62, green: 0.86, blue: 0.62, alpha: 1)
    override func draw(_ dirtyRect: NSRect) {
        guard let ctl, let g = NSGraphicsContext.current?.cgContext else { return }
        let s = ctl.sketch
        cBack.setFill(); bounds.fill()
        // the underlay (a plan to trace)
        if let img = underlayImage, s.underlayFrame.count == 4 {
            let f = s.underlayFrame, a = S(SIMD2(f[0], f[1])), b = S(SIMD2(f[0] + f[2], f[1] + f[3]))
            img.draw(in: CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y), from: .zero, operation: .sourceOver, fraction: CGFloat(s.underlayOpacity))
        }
        drawGrid(g)
        let defined = ctl.report.defined
        let failingRefs = Set(s.constraints.filter { ctl.report.failing.contains($0.id) }.flatMap(\.refs))
        // curves
        for c in s.curves {
            let sel = ctl.selection.contains(c.id), hov = hover == c.id
            let isDefined = c.p.allSatisfy { defined.contains($0) }
            var col = c.construction ? cCons : (isDefined ? cDefined : cFree)
            if failingRefs.contains(c.id) { col = cBad }
            if sel { col = cSel }
            g.setStrokeColor(col.cgColor)
            g.setLineWidth(hov || sel ? 2.6 : 1.6)
            g.setLineDash(phase: 0, lengths: c.construction ? [6, 4] : [])
            strokeCurve(g, s, c)
        }
        g.setLineDash(phase: 0, lengths: [])
        // dimensions and constraint glyphs
        dimRects = [:]; glyphRects = []
        if ctl.showConstraints { drawGlyphs(g, s) }
        for k in s.constraints where isDimension(k.kind) { drawDimension(g, s, k, bad: ctl.report.failing.contains(k.id)) }
        // points
        for p in s.points {
            let q = S(SIMD2(p.x, p.y)), sel = ctl.selection.contains(p.id), hov = hover == p.id
            let used = s.curves.contains { $0.p.contains(p.id) && ($0.kind == "line" || ($0.kind == "arc" && $0.p[0] != p.id) || $0.kind == "spline") }
            let isCentre = s.curves.contains { ($0.kind == "arc" || $0.kind == "circle") && $0.p[0] == p.id }
            let r: CGFloat = hov || sel ? 4.5 : (used ? 3 : 2.5)
            let col = sel ? cSel : (failingRefs.contains(p.id) ? cBad : (defined.contains(p.id) ? cDefined : cFree))
            if isCentre { g.setStrokeColor(col.cgColor); g.setLineWidth(1.2); g.strokeLineSegments(between: [CGPoint(x: q.x - 5, y: q.y), CGPoint(x: q.x + 5, y: q.y), CGPoint(x: q.x, y: q.y - 5), CGPoint(x: q.x, y: q.y + 5)]) }
            else { g.setFillColor(col.cgColor); g.fill(CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) }
            if p.fixed {                                   // a pin
                g.setStrokeColor(col.cgColor); g.setLineWidth(1.4)
                g.strokeLineSegments(between: [CGPoint(x: q.x, y: q.y), CGPoint(x: q.x + 7, y: q.y + 9), CGPoint(x: q.x + 3, y: q.y + 11), CGPoint(x: q.x + 11, y: q.y + 7)])
            }
        }
        drawPreview(g, s)
        // a box being dragged out
        if let a = boxFrom, let b = boxTo {
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            g.setFillColor(NSColor.systemBlue.withAlphaComponent(0.12).cgColor); g.fill(r)
            g.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.7).cgColor); g.setLineWidth(1); g.stroke(r)
        }
    }
    private func drawGrid(_ g: CGContext) {
        guard let ctl else { return }
        let unit = sketchUnits[ctl.units]?.0 ?? 0.001
        // the minor step: a power of ten of the sketch's unit (or 1/12 ft, an inch) no closer than 10 px
        var step = unit
        while step * ppm < 10 { step *= 10 }
        while step * ppm > 100 { step /= 10 }
        let lo = W(CGPoint(x: 0, y: 0)), hi = W(CGPoint(x: bounds.width, y: bounds.height))
        func lines(_ st: Double, _ col: NSColor, _ w: CGFloat) {
            g.setStrokeColor(col.cgColor); g.setLineWidth(w)
            var x = (lo.x / st).rounded(.down) * st
            var segs: [CGPoint] = []
            while x <= hi.x { let p = S(SIMD2(x, 0)); segs += [CGPoint(x: p.x, y: 0), CGPoint(x: p.x, y: bounds.height)]; x += st }
            var y = (lo.y / st).rounded(.down) * st
            while y <= hi.y { let p = S(SIMD2(0, y)); segs += [CGPoint(x: 0, y: p.y), CGPoint(x: bounds.width, y: p.y)]; y += st }
            if segs.count < 4000 { g.strokeLineSegments(between: segs) }
        }
        lines(step, NSColor(calibratedWhite: 1, alpha: 0.045), 1)
        lines(step * 10, NSColor(calibratedWhite: 1, alpha: 0.09), 1)
        let o = S(.zero)
        g.setLineWidth(1.2)
        g.setStrokeColor(NSColor(calibratedRed: 0.85, green: 0.3, blue: 0.3, alpha: 0.55).cgColor)
        g.strokeLineSegments(between: [CGPoint(x: 0, y: o.y), CGPoint(x: bounds.width, y: o.y)])
        g.setStrokeColor(NSColor(calibratedRed: 0.35, green: 0.8, blue: 0.4, alpha: 0.55).cgColor)
        g.strokeLineSegments(between: [CGPoint(x: o.x, y: 0), CGPoint(x: o.x, y: bounds.height)])
    }
    private func strokeCurve(_ g: CGContext, _ s: Sketch, _ c: SKCurve) {
        switch c.kind {
        case "line": g.strokeLineSegments(between: [S(s.P(c.p[0])), S(s.P(c.p[1]))])
        case "circle": let o = S(s.P(c.p[0])), r = c.r * ppm; g.strokeEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r))
        case "arc":
            let o = s.P(c.p[0]), a = s.P(c.p[1]), e = s.P(c.p[2]), r = simd_length(a - o)
            let a0 = atan2(a.y - o.y, a.x - o.x), a1 = atan2(e.y - o.y, e.x - o.x)
            g.beginPath(); g.addArc(center: S(o), radius: r * ppm, startAngle: a0, endAngle: a1, clockwise: false); g.strokePath()
        case "spline":
            var sk = Sketch(); sk.points = s.points
            var cc = c; cc.construction = false
            sk.curves = [cc]
            let pts = c.p.map { s.P($0) }
            guard pts.count >= 2 else { return }
            g.beginPath(); g.move(to: S(pts[0]))
            let n = pts.count
            for i in 0..<(n - 1) {
                let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, n - 1)]
                for k in 1...12 {
                    let t = Double(k) / 12, t2 = t * t, t3 = t2 * t
                    let q = 0.5 * (2 * p1 + (p2 - p0) * t + (2 * p0 - 5 * p1 + 4 * p2 - p3) * t2 + (-p0 + 3 * p1 - 3 * p2 + p3) * t3)
                    g.addLine(to: S(q))
                }
            }
            g.strokePath()
        default: break
        }
    }
    private func isDimension(_ k: String) -> Bool { ["distance", "length", "dx", "dy", "radius", "diameter", "angle"].contains(k) }
    private func text(_ g: CGContext, _ str: String, at p: CGPoint, color: NSColor, id: String? = nil, bg: Bool = true) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium), .foregroundColor: color]
        let a = NSAttributedString(string: str, attributes: attrs), sz = a.size()
        let r = CGRect(x: p.x - sz.width / 2 - 4, y: p.y - sz.height / 2 - 2, width: sz.width + 8, height: sz.height + 4)
        if bg { g.setFillColor(cBack.withAlphaComponent(0.92).cgColor); g.addPath(CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)); g.fillPath() }
        if let id, hover == id || ctl?.selection.contains(id) == true { g.setStrokeColor(cSel.cgColor); g.setLineWidth(1); g.addPath(CGPath(roundedRect: r, cornerWidth: 4, cornerHeight: 4, transform: nil)); g.strokePath() }
        a.draw(at: CGPoint(x: r.minX + 4, y: r.minY + 2))
        if let id { dimRects[id] = r }
    }
    private func arrow(_ g: CGContext, _ tip: CGPoint, _ from: CGPoint) {
        let d = CGVector(dx: tip.x - from.x, dy: tip.y - from.y), L = max(hypot(d.dx, d.dy), 1e-6)
        let u = CGVector(dx: d.dx / L, dy: d.dy / L), n = CGVector(dx: -u.dy, dy: u.dx)
        g.beginPath(); g.move(to: tip)
        g.addLine(to: CGPoint(x: tip.x - u.dx * 8 + n.dx * 3, y: tip.y - u.dy * 8 + n.dy * 3))
        g.addLine(to: CGPoint(x: tip.x - u.dx * 8 - n.dx * 3, y: tip.y - u.dy * 8 - n.dy * 3))
        g.closePath(); g.fillPath()
    }
    // a dimension drawn the way drawings draw them: extension lines, a dimension line with arrows, the value
    private func drawDimension(_ g: CGContext, _ s: Sketch, _ k: SKConstraint, bad: Bool) {
        guard let ctl else { return }
        let col = bad ? cBad : (ctl.selection.contains(k.id) ? cSel : cDim)
        g.setStrokeColor(col.withAlphaComponent(0.85).cgColor); g.setFillColor(col.cgColor); g.setLineWidth(1)
        let lab = SIMD2(k.label.count == 2 ? k.label[0] : 0, k.label.count == 2 ? k.label[1] : 0)
        func linear(_ a: SIMD2<Double>, _ b: SIMD2<Double>, along dir: SIMD2<Double>?, value: String) {
            // the dimension line parallel to `dir` (or a -> b), pushed out to the label
            let d = simd_normalize(dir ?? (b - a)), n = SIMD2(-d.y, d.x)
            let mid = (a + b) / 2, base = mid + n * (18 / ppm)
            let at = base + lab
            let off = simd_dot(at - mid, n)
            let pa = a + n * (off + simd_dot(mid - a, n)) , pb = b + n * (off + simd_dot(mid - b, n))
            let qa = pa + d * simd_dot(a - pa, d), qb = pb + d * simd_dot(b - pb, d)
            let A = S(qa), B = S(qb)
            g.strokeLineSegments(between: [S(a), A, S(b), B, A, B])
            arrow(g, A, B); arrow(g, B, A)
            let t = S(qa + (qb - qa) * 0.5 + d * simd_dot(at - (qa + qb) / 2, d))
            text(g, value, at: t, color: col, id: k.id)
        }
        let refs = k.refs
        switch k.kind {
        case "length":
            if let c = s.curve(refs[0]) { linear(s.P(c.p[0]), s.P(c.p[1]), along: nil, value: ctl.L(k.value)) }
        case "distance":
            if let p = s.point(refs[0]), refs.count > 1, let q = s.point(refs[1]) { linear(SIMD2(p.x, p.y), SIMD2(q.x, q.y), along: nil, value: ctl.L(k.value)) }
            else if let p = s.point(refs[0]), let l = s.curve(refs[1]) {
                let a = s.P(l.p[0]), d = simd_normalize(s.P(l.p[1]) - a), pp = SIMD2(p.x, p.y), foot = a + d * simd_dot(pp - a, d)
                linear(pp, foot, along: nil, value: ctl.L(k.value))
            } else if let l1 = s.curve(refs[0]), let l2 = s.curve(refs[1]) {
                let a = s.P(l1.p[0]), d = simd_normalize(s.P(l1.p[1]) - a), m2 = (s.P(l2.p[0]) + s.P(l2.p[1])) / 2, foot = a + d * simd_dot(m2 - a, d)
                linear(foot, m2, along: nil, value: ctl.L(k.value))
            }
        case "dx":
            if let p = s.point(refs[0]), let q = s.point(refs[1]) { linear(SIMD2(p.x, p.y), SIMD2(q.x, q.y), along: SIMD2(1, 0), value: ctl.L(abs(k.value))) }
        case "dy":
            if let p = s.point(refs[0]), let q = s.point(refs[1]) { linear(SIMD2(p.x, p.y), SIMD2(q.x, q.y), along: SIMD2(0, 1), value: ctl.L(abs(k.value))) }
        case "radius", "diameter":
            if let c = s.curve(refs[0]) {
                let o = s.P(c.p[0]), r = s.radius(c)
                var dir = simd_length(lab) > 1e-12 ? simd_normalize(lab) : simd_normalize(SIMD2(1, 1))
                if c.kind == "arc", simd_length(lab) < 1e-12 { let m = s.geom(c); if case let .circ(_, _, a0, sw)? = m { dir = SIMD2(cos(a0 + sw / 2), sin(a0 + sw / 2)) } }
                let rim = o + dir * r, labelAt = o + dir * (r + max(simd_length(lab) - r, 22 / ppm))
                let from = k.kind == "diameter" ? o - dir * r : o
                g.strokeLineSegments(between: [S(from), S(labelAt)])
                arrow(g, S(rim), S(o)); if k.kind == "diameter" { arrow(g, S(o - dir * r), S(o)) }
                text(g, (k.kind == "radius" ? "R " : "Ø ") + ctl.L(k.value), at: S(labelAt + dir * (14 / ppm)), color: col, id: k.id)
            }
        case "angle":
            if let a = s.curve(refs[0]), let b = s.curve(refs[1]), a.kind == "line", b.kind == "line" {
                // round the lines' crossing (or the first line's start)
                let pa = s.P(a.p[0]), da = s.P(a.p[1]) - pa, pb = s.P(b.p[0]), db = s.P(b.p[1]) - pb
                let den = da.x * db.y - da.y * db.x
                let o = abs(den) > 1e-18 ? pa + da * (((pb - pa).x * db.y - (pb - pa).y * db.x) / den) : pa
                let r = max(simd_length(lab), 40 / ppm)
                let a0 = atan2(da.y, da.x)
                g.beginPath(); g.addArc(center: S(o), radius: r * ppm, startAngle: a0, endAngle: a0 + k.value, clockwise: false); g.strokePath()
                let mid = a0 + k.value / 2
                text(g, String(format: "%.2f°", k.value * 180 / .pi), at: S(o + SIMD2(cos(mid), sin(mid)) * (r + 14 / ppm)), color: col, id: k.id)
            }
        default: break
        }
    }
    // the small badges that say what holds each curve
    private func drawGlyphs(_ g: CGContext, _ s: Sketch) {
        let sym: [String: String] = ["horizontal": "H", "vertical": "V", "parallel": "∥", "perpendicular": "⊥", "tangent": "T", "equal": "=", "midpoint": "M",
                                     "symmetric": "⇔", "concentric": "◎", "collinear": "⋯", "pointOnCurve": "∘", "coincident": "•"]
        var count: [String: Int] = [:]
        for k in s.constraints {
            guard let ch = sym[k.kind], k.kind != "coincident" else { continue }
            // anchored on the first curve it names (its middle, pushed off the side), else its first point
            var at: SIMD2<Double>
            var key = k.refs.first ?? ""
            if let c = k.refs.compactMap({ s.curve($0) }).first {
                key = c.id
                switch c.kind {
                case "line": let a = s.P(c.p[0]), b = s.P(c.p[1]), d = simd_normalize(b - a); at = (a + b) / 2 + SIMD2(-d.y, d.x) * (12 / ppm)
                default: let o = s.P(c.p[0]); at = o + SIMD2(0.7, 0.7) * s.radius(c)
                }
            } else if let p = s.point(key) { at = SIMD2(p.x, p.y) + SIMD2(9, 9) / ppm } else { continue }
            let n = count[key, default: 0]; count[key] = n + 1
            let q = S(at)
            let r = CGRect(x: q.x - 7 + CGFloat(n) * 16, y: q.y - 7, width: 14, height: 14)
            let bad = ctl?.report.failing.contains(k.id) == true, sel = ctl?.selection.contains(k.id) == true || hover == k.id
            g.setFillColor((bad ? cBad : (sel ? cSel : NSColor(calibratedWhite: 0.32, alpha: 0.95))).cgColor)
            g.addPath(CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil)); g.fillPath()
            let a = NSAttributedString(string: ch, attributes: [.font: NSFont.systemFont(ofSize: 9.5, weight: .bold), .foregroundColor: NSColor.white])
            let sz = a.size(); a.draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2))
            glyphRects.append((k.id, r))
        }
    }
    // what the tool would make if clicked now
    private func drawPreview(_ g: CGContext, _ s: Sketch) {
        guard let ctl, let m = snap?.pos ?? mouse else { return }
        g.setStrokeColor(cSel.withAlphaComponent(0.8).cgColor); g.setLineWidth(1.4); g.setLineDash(phase: 0, lengths: [5, 3])
        let last = chainLast.map { s.P($0) }
        switch ctl.tool {
        case .line: if let a = last { g.strokeLineSegments(between: [S(a), S(m)]); text(g, ctl.L(simd_length(m - a)), at: S((a + m) / 2 + SIMD2(0, 14 / ppm)), color: cSel, bg: true) }
        case .rect: if let a = clicks.first { g.stroke(CGRect(x: min(S(a).x, S(m).x), y: min(S(a).y, S(m).y), width: abs(S(m).x - S(a).x), height: abs(S(m).y - S(a).y))) }
        case .centreRect: if let c = clicks.first { let d = simd_abs(m - c), a = S(c - d), b = S(c + d); g.stroke(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)) }
        case .circle: if let c = clicks.first { let r = simd_length(m - c) * ppm, o = S(c); g.strokeEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r)); text(g, "Ø " + ctl.L(2 * simd_length(m - c)), at: S(m + SIMD2(0, 14 / ppm)), color: cSel) }
        case .arc:
            if clicks.count == 1 { g.strokeLineSegments(between: [S(clicks[0]), S(m)]) }
            if clicks.count == 2, let (o, ccw) = circleThrough(clicks[0], clicks[1], m) {
                let a = ccw ? clicks[0] : clicks[1], e = ccw ? clicks[1] : clicks[0]
                g.beginPath(); g.addArc(center: S(o), radius: simd_length(a - o) * ppm, startAngle: atan2(a.y - o.y, a.x - o.x), endAngle: atan2(e.y - o.y, e.x - o.x), clockwise: false); g.strokePath()
            }
        case .slot:
            if clicks.count == 1 { g.strokeLineSegments(between: [S(clicks[0]), S(m)]) }
            if clicks.count == 2 {
                var t = Sketch(); _ = t.addSlot(clicks[0], clicks[1], halfWidth: max(lineDistance(m, clicks[0], clicks[1]), 1e-6))
                for c in t.curves where !c.construction { strokeCurve(g, t, c) }
            }
        case .polygon:
            if let c = clicks.first { var t = Sketch(); _ = t.addPolygon(centre: c, corner: m, sides: Int(ctl.polygonSides)); for cv in t.curves where !cv.construction { strokeCurve(g, t, cv) } }
        case .spline:
            if !splinePts.isEmpty { let pts = splinePts.map { s.P($0) } + [m]; for i in 0..<(pts.count - 1) { g.strokeLineSegments(between: [S(pts[i]), S(pts[i + 1])]) } }
        case .tangentArc:
            if let a = last, let (o, ccw) = tangentArcCentre(s, from: chainLast!, to: m) {
                let st = ccw ? a : m, en = ccw ? m : a
                g.beginPath(); g.addArc(center: S(o), radius: simd_length(a - o) * ppm, startAngle: atan2(st.y - o.y, st.x - o.x), endAngle: atan2(en.y - o.y, en.x - o.x), clockwise: false); g.strokePath()
            }
        default: break
        }
        g.setLineDash(phase: 0, lengths: [])
        // the snap: a marker, and guide lines for alignment
        if let sn = snap, ctl.tool != .select && ctl.tool != .dimension {
            let q = S(sn.pos)
            g.setStrokeColor(cSel.cgColor); g.setLineWidth(1.4)
            if sn.point != nil { g.stroke(CGRect(x: q.x - 6, y: q.y - 6, width: 12, height: 12)) }
            else if sn.mid { g.beginPath(); g.move(to: CGPoint(x: q.x, y: q.y + 7)); g.addLine(to: CGPoint(x: q.x - 6, y: q.y - 4)); g.addLine(to: CGPoint(x: q.x + 6, y: q.y - 4)); g.closePath(); g.strokePath() }
            else if sn.curve != nil { g.strokeEllipse(in: CGRect(x: q.x - 5, y: q.y - 5, width: 10, height: 10)) }
            if let hv = sn.hv { text(g, String(hv), at: CGPoint(x: q.x + 14, y: q.y + 14), color: cSel) }
            g.setStrokeColor(cSel.withAlphaComponent(0.45).cgColor); g.setLineWidth(1); g.setLineDash(phase: 0, lengths: [2, 4])
            for p in sn.guide { g.strokeLineSegments(between: [S(p), q]) }
            g.setLineDash(phase: 0, lengths: [])
        }
    }
    // ---------------------------------------------------------------- picking and snapping
    private func pick(_ p: CGPoint, curvesOnly: Bool = false, pointsOnly: Bool = false) -> String? {
        guard let s = ctl?.sketch else { return nil }
        if !curvesOnly && !pointsOnly {
            if let d = dimRects.first(where: { $0.value.insetBy(dx: -2, dy: -2).contains(p) }) { return d.key }
            if let gl = glyphRects.first(where: { $0.1.insetBy(dx: -1, dy: -1).contains(p) }) { return gl.0 }
        }
        if !curvesOnly {
            var best: (CGFloat, String)? = nil
            for q in s.points { let d = hypot(S(SIMD2(q.x, q.y)).x - p.x, S(SIMD2(q.x, q.y)).y - p.y); if d < 8, best == nil || d < best!.0 { best = (d, q.id) } }
            if let b = best { return b.1 }
        }
        if pointsOnly { return nil }
        let w = W(p)
        var best: (Double, String)? = nil
        for c in s.curves { if let (d, _) = s.nearest(c, to: w), d * ppm < 7, best == nil || d < best!.0 { best = (d, c.id) } }
        return best?.1
    }
    private func snapAt(_ p: CGPoint, from last: SIMD2<Double>?) -> Snap {
        guard let ctl else { return Snap(pos: W(p)) }
        let s = ctl.sketch, w = W(p)
        // a point
        var best: (CGFloat, String)? = nil
        for q in s.points { let d = hypot(S(SIMD2(q.x, q.y)).x - p.x, S(SIMD2(q.x, q.y)).y - p.y); if d < 10, best == nil || d < best!.0 { best = (d, q.id) } }
        if let b = best { return Snap(pos: s.P(b.1), point: b.1) }
        // a line's middle
        for c in s.curves where c.kind == "line" {
            let m = (s.P(c.p[0]) + s.P(c.p[1])) / 2
            if hypot(S(m).x - p.x, S(m).y - p.y) < 9 { return Snap(pos: m, curve: c.id, mid: true) }
        }
        // onto a curve
        var on: (Double, String)? = nil
        for c in s.curves where c.kind != "spline" { if let (d, _) = s.nearest(c, to: w), d * ppm < 7, on == nil || d < on!.0 { on = (d, c.id) } }
        if let (_, cid) = on, let c = s.curve(cid), let gm = s.geom(c) {
            switch gm {
            case let .seg(a, b): let e = b - a, t = max(0, min(1, simd_dot(w - a, e) / simd_dot(e, e))); return Snap(pos: a + e * t, curve: cid)
            case let .circ(o, r, _, _): return Snap(pos: o + simd_normalize(w - o) * r, curve: cid)
            }
        }
        // free: level or plumb with the last point, in line with other points, on the grid
        var pos = w
        var sn = Snap(pos: w)
        if ctl.gridSnap {
            var step = sketchUnits[ctl.units]?.0 ?? 0.001
            while step * ppm < 10 { step *= 10 }
            pos = (pos / step).rounded(.toNearestOrAwayFromZero) * step
        }
        if let a = last {
            if abs((pos.y - a.y) * ppm) < 7 { pos.y = a.y; sn.hv = "H" }
            else if abs((pos.x - a.x) * ppm) < 7 { pos.x = a.x; sn.hv = "V" }
        }
        if sn.hv != "V", let q = s.points.first(where: { abs(($0.x - pos.x) * ppm) < 6 && abs(($0.y - pos.y) * ppm) > 12 }) { pos.x = q.x; sn.guide.append(SIMD2(q.x, q.y)) }
        if sn.hv != "H", let q = s.points.first(where: { abs(($0.y - pos.y) * ppm) < 6 && abs(($0.x - pos.x) * ppm) > 12 }) { pos.y = q.y; sn.guide.append(SIMD2(q.x, q.y)) }
        sn.pos = pos
        return sn
    }
    // a snap made real in the sketch: the point it's on, or a new one tied to what it touched
    private func materialize(_ sn: Snap, _ s: inout Sketch) -> String {
        if let p = sn.point { return p }
        let id = s.addPoint(sn.pos.x, sn.pos.y)
        if let c = sn.curve { s.constrain(sn.mid ? "midpoint" : "pointOnCurve", [id, c]) }
        return id
    }
    private func circleThrough(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> (SIMD2<Double>, Bool)? {
        let d = 2 * (a.x * (b.y - c.y) + b.x * (c.y - a.y) + c.x * (a.y - b.y))
        if abs(d) < 1e-18 { return nil }
        let ux = ((a.x * a.x + a.y * a.y) * (b.y - c.y) + (b.x * b.x + b.y * b.y) * (c.y - a.y) + (c.x * c.x + c.y * c.y) * (a.y - b.y)) / d
        let uy = ((a.x * a.x + a.y * a.y) * (c.x - b.x) + (b.x * b.x + b.y * b.y) * (a.x - c.x) + (c.x * c.x + c.y * c.y) * (b.x - a.x)) / d
        let o = SIMD2(ux, uy)
        // counter-clockwise from a to b passes through c?
        let aa = atan2(a.y - o.y, a.x - o.x)
        var sb = atan2(b.y - o.y, b.x - o.x) - aa; while sb <= 0 { sb += 2 * .pi }
        var sc = atan2(c.y - o.y, c.x - o.x) - aa; while sc <= 0 { sc += 2 * .pi }
        return (o, sc < sb)
    }
    private func lineDistance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let d = simd_normalize(b - a); return abs((p - a).x * d.y - (p - a).y * d.x)
    }
    // a tangent arc leaving point `from` (the end of a line or arc) toward m: its centre, and whether it runs counter-clockwise from `from`
    private func tangentArcCentre(_ s: Sketch, from: String, to m: SIMD2<Double>) -> (SIMD2<Double>, Bool)? {
        guard let c = s.curves.first(where: { ($0.kind == "line" && $0.p.contains(from)) || ($0.kind == "arc" && ($0.p[1] == from || $0.p[2] == from)) }) else { return nil }
        let a = s.P(from)
        var t: SIMD2<Double>
        if c.kind == "line" { let other = c.p[0] == from ? c.p[1] : c.p[0]; t = simd_normalize(a - s.P(other)) }
        else { let o = s.P(c.p[0]), r = simd_normalize(a - o); t = c.p[2] == from ? SIMD2(-r.y, r.x) : SIMD2(r.y, -r.x) }
        let n = SIMD2(-t.y, t.x), chord = m - a
        let den = 2 * simd_dot(chord, n)
        if abs(den) < 1e-15 { return nil }
        let k = simd_dot(chord, chord) / den
        return (a + n * k, k > 0)
    }

    // ---------------------------------------------------------------- the mouse
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        mouse = W(p)
        ctl?.cursor = mouse
        if let ctl, ctl.tool == .select || ctl.tool == .dimension || ctl.tool == .trim || ctl.tool == .extend || ctl.tool == .fillet || ctl.tool == .chamfer || ctl.tool == .mirror {
            hover = pick(p, curvesOnly: [.trim, .extend, .mirror].contains(ctl.tool), pointsOnly: [.fillet, .chamfer].contains(ctl.tool))
            snap = nil
        } else {
            let last = chainLast.flatMap { ctl?.sketch.point($0) }.map { SIMD2($0.x, $0.y) } ?? clicks.last
            snap = snapAt(p, from: last)
            hover = nil
        }
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { mouse = nil; snap = nil; hover = nil; ctl?.cursor = nil; needsDisplay = true }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let ctl else { return }
        let p = convert(e.locationInWindow, from: nil), w = W(p)
        if e.clickCount == 2 {
            if ctl.tool == .spline { finishSpline(); return }
            if let h = pick(p), let k = ctl.sketch.constraints.first(where: { $0.id == h }), isDimension(k.kind) { editDimension(k.id); return }
            if ctl.tool == .line { resetTool(); return }
        }
        switch ctl.tool {
        case .select:
            let h = pick(p)
            if let h {
                if e.modifierFlags.contains(.shift) { if ctl.selection.contains(h) { ctl.selection.remove(h) } else { ctl.selection.insert(h) } }
                else if !ctl.selection.contains(h) { ctl.selection = [h] }
                if ctl.sketch.point(h) != nil { dragPoint = h } else if ctl.sketch.curve(h) != nil { dragCurve = h }
                dragFrom = w
            } else {
                if !e.modifierFlags.contains(.shift) { ctl.selection = [] }
                boxFrom = p; boxTo = p
            }
        case .line:
            let sn = snapAt(p, from: chainLast.map { ctl.sketch.P($0) })
            var closing = false
            ctl.apply { s in
                let id = materialize(sn, &s)
                if let a = chainLast, a != id {
                    let l = s.addLine(a, id)
                    if sn.hv == "H" { s.constrain("horizontal", [l]) } else if sn.hv == "V" { s.constrain("vertical", [l]) }
                    if id == chainFirst { closing = true }
                }
                chainLast = id
                if chainFirst == nil { chainFirst = id }
            }
            if closing { chainLast = nil; chainFirst = nil }
        case .rect, .centreRect, .circle, .polygon:
            let sn = snapAt(p, from: clicks.first)
            clicks.append(sn.pos); clickSnaps.append(sn)
            if clicks.count == 2 { finishTwoClick(ctl.tool) }
        case .arc:
            let sn = snapAt(p, from: nil)
            clicks.append(sn.pos); clickSnaps.append(sn)
            if clicks.count == 3 {
                let (a, b, c) = (clicks[0], clicks[1], clicks[2]), snaps = clickSnaps
                if let (o, ccw) = circleThrough(a, b, c) {
                    ctl.apply { s in
                        let ia = materialize(snaps[0], &s), ib = materialize(snaps[1], &s), io = s.addPoint(o.x, o.y)
                        if ccw { s.addArc(centre: io, start: ia, end: ib) } else { s.addArc(centre: io, start: ib, end: ia) }
                    }
                }
                clicks = []; clickSnaps = []
            }
        case .tangentArc:
            let sn = snapAt(p, from: nil)
            if chainLast == nil {
                guard let pid = sn.point, ctl.sketch.curves.contains(where: { $0.p.contains(pid) }) else { ctl.message = "Start a tangent arc on the end of a line or arc."; return }
                chainLast = pid
            } else if let from = chainLast, let (o, ccw) = tangentArcCentre(ctl.sketch, from: from, to: sn.pos) {
                var newEnd = ""
                ctl.apply { s in
                    let host = s.curves.first { ($0.kind == "line" && $0.p.contains(from)) || ($0.kind == "arc" && ($0.p[1] == from || $0.p[2] == from)) }
                    let ie = materialize(sn, &s), io = s.addPoint(o.x, o.y)
                    let arc = ccw ? s.addArc(centre: io, start: from, end: ie) : s.addArc(centre: io, start: ie, end: from)
                    if let h = host { s.constrain("tangent", h.kind == "line" ? [h.id, arc] : [arc, h.id], value: 0) }
                    newEnd = ie
                }
                chainLast = newEnd
            }
        case .slot:
            let sn = snapAt(p, from: clicks.first)
            clicks.append(sn.pos)
            if clicks.count == 3 {
                let (a, b) = (clicks[0], clicks[1]), w2 = max(lineDistance(clicks[2], a, b), 1e-6)
                ctl.apply { s in _ = s.addSlot(a, b, halfWidth: w2) }
                clicks = []
            }
        case .spline:
            let sn = snapAt(p, from: splinePts.last.map { ctl.sketch.P($0) })
            var id = ""
            ctl.apply(commit: false) { s in id = materialize(sn, &s) }
            splinePts.append(id)
        case .point:
            let sn = snapAt(p, from: nil)
            ctl.apply { s in _ = materialize(sn, &s) }
        case .trim:
            if let h = pick(p, curvesOnly: true) { ctl.apply { s in s.trim(h, at: w) } }
        case .extend:
            if let h = pick(p, curvesOnly: true) { ctl.apply { s in s.extend(h, near: w) } }
        case .fillet, .chamfer:
            if let h = pick(p, pointsOnly: true) {
                let r = ctl.tool == .fillet ? ctl.filletRadius : ctl.chamferDist
                var ok = false
                ctl.apply { s in ok = (ctl.tool == .fillet ? s.fillet(at: h, radius: r) : s.chamfer(at: h, distance: r)) != nil }
                if !ok { ctl.message = "That corner needs two lines meeting, long enough for \(ctl.L(r))." }
            }
        case .mirror:
            if let h = pick(p, curvesOnly: true), ctl.sketch.curve(h)?.kind == "line" {
                let ids = ctl.selection.filter { $0 != h && ctl.sketch.curve($0) != nil }
                if ids.isEmpty { ctl.message = "Select what to mirror first (Select tool), then pick the line." ; return }
                var made: [String] = []
                ctl.apply { s in made = s.mirror(Array(ids), in: h) }
                ctl.selection = Set(made)
            }
        case .dimension: dimensionClick(p)
        }
        needsDisplay = true
    }
    private func finishTwoClick(_ tool: SketchTool) {
        guard let ctl else { return }
        let (a, b) = (clicks[0], clicks[1]), snaps = clickSnaps
        clicks = []; clickSnaps = []
        ctl.apply { s in
            switch tool {
            case .rect:
                let ls = s.addRectangle(a, b)
                // the drawn corners keep what they snapped to
                for (k, sn) in snaps.enumerated() where sn.point != nil || sn.curve != nil {
                    let target = k == 0 ? a : b
                    if let corner = ls.compactMap({ s.curve($0) }).flatMap(\.p).min(by: { simd_length(s.P($0) - target) < simd_length(s.P($1) - target) }) {
                        if let pp = sn.point { s.constrain("coincident", [corner, pp]) } else if let c = sn.curve { s.constrain(sn.mid ? "midpoint" : "pointOnCurve", [corner, c]) }
                    }
                }
            case .centreRect:
                let d = simd_abs(b - a)
                let ls = s.addRectangle(a - d, a + d)
                // the centre: a construction diagonal's midpoint, held there
                let pts = ls.compactMap { s.curve($0) }.map { $0.p[0] }
                let diag = s.addLine(pts[0], pts[2], construction: true)
                let c = materialize(snaps[0], &s)
                s.constrain("midpoint", [c, diag])
            case .circle:
                let c = materialize(snaps[0], &s), r = simd_length(b - a)
                let ci = s.addCircle(centre: c, r: r)
                if let pp = snaps[1].point { s.constrain("pointOnCurve", [pp, ci]) }
            case .polygon:
                _ = s.addPolygon(centre: a, corner: b, sides: Int(ctl.polygonSides))
            default: break
            }
        }
    }
    private func finishSpline() {
        guard let ctl else { return }
        let pts = splinePts
        splinePts = []
        if pts.count >= 2 { ctl.apply { s in s.addSpline(pts) } } else { ctl.push(true) }
    }
    // the dimension tool: pick, pick, place
    private func dimensionClick(_ p: CGPoint) {
        guard let ctl else { return }
        let s = ctl.sketch
        if let h = pick(p), s.point(h) != nil || s.curve(h) != nil {
            if dimPicks.count < 2 && !dimPicks.contains(h) { dimPicks.append(h); dimPlace = nil; needsDisplay = true; return }
        }
        guard !dimPicks.isEmpty else { return }
        let w = W(p)
        // what kind, from what was picked (and, for two points, where the label goes)
        let picks = dimPicks
        dimPicks = []
        let pts = picks.filter { s.point($0) != nil }, cvs = picks.compactMap { s.curve($0) }
        var kind = "", refs: [String] = []
        if pts.count == 2 {
            let a = s.P(pts[0]), b = s.P(pts[1]), lo = simd_min(a, b), hi = simd_max(a, b)
            if w.x < lo.x || w.x > hi.x, w.y >= lo.y, w.y <= hi.y { kind = "dy" } else if w.y < lo.y || w.y > hi.y, w.x >= lo.x, w.x <= hi.x { kind = "dx" } else { kind = "distance" }
            refs = pts
        } else if pts.count == 1, cvs.count == 1, cvs[0].kind == "line" { kind = "distance"; refs = [pts[0], cvs[0].id] }
        else if cvs.count == 2, cvs.allSatisfy({ $0.kind == "line" }) {
            let d1 = simd_normalize(s.P(cvs[0].p[1]) - s.P(cvs[0].p[0])), d2 = simd_normalize(s.P(cvs[1].p[1]) - s.P(cvs[1].p[0]))
            kind = abs(d1.x * d2.y - d1.y * d2.x) < 1e-6 ? "distance" : "angle"; refs = cvs.map(\.id)
        } else if cvs.count == 1 {
            switch cvs[0].kind { case "line": kind = "length"; case "circle": kind = "diameter"; case "arc": kind = "radius"; default: return }
            refs = [cvs[0].id]
        } else { ctl.message = "I can't dimension that pair: try two points, a point and a line, two lines, or one curve."; return }
        let val = s.measure(kind, refs)
        // the label: where it was placed, from where it would sit by default
        var label = SIMD2<Double>(0, 0)
        switch kind {
        case "radius", "diameter": if let c = cvs.first { label = w - s.P(c.p[0]) }
        case "angle": label = SIMD2(simd_length(w - (s.P(cvs[0].p[0]))), 0)
        case "length": let a = s.P(cvs[0].p[0]), b = s.P(cvs[0].p[1]), d = simd_normalize(b - a), n = SIMD2(-d.y, d.x); label = w - ((a + b) / 2 + n * (18 / ppm))
        default:
            let a = s.P(refs[0]), b = refs.count > 1 && s.point(refs[1]) != nil ? s.P(refs[1]) : a
            let dir = kind == "dx" ? SIMD2<Double>(1, 0) : (kind == "dy" ? SIMD2(0, 1) : (simd_length(b - a) > 1e-12 ? simd_normalize(b - a) : SIMD2(1, 0)))
            let n = SIMD2(-dir.y, dir.x); label = w - ((a + b) / 2 + n * (18 / ppm))
        }
        var newId = ""
        ctl.apply(guardConflicts: true) { s in
            newId = s.constrain(kind, refs, value: val)
            if let i = s.constraints.firstIndex(where: { $0.id == newId }) { s.constraints[i].label = [label.x, label.y] }
        }
        // drawn first, so the value box opens on the new dimension's own label (it opened mid-canvas: its label had no
        // place yet; found recording the tutorial, 2026-12-07)
        if !newId.isEmpty { display(); editDimension(newId) }
    }
    // ---------------------------------------------------------------- typing a value
    func editDimension(_ id: String) {
        guard let ctl, let k = ctl.sketch.constraints.first(where: { $0.id == id }) else { return }
        let r = dimRects[id] ?? CGRect(x: bounds.midX, y: bounds.midY, width: 60, height: 18)
        let start = k.kind == "angle" ? String(format: "%.3g", k.value * 180 / .pi) : String(format: "%.5g", abs(k.value) / (sketchUnits[ctl.units]?.0 ?? 0.001))
        openEntry(start, at: CGPoint(x: r.midX, y: r.midY)) { [weak self] t in self?.ctl?.setDimension(id, t) }
    }
    private func openEntry(_ text: String, at p: CGPoint, _ done: @escaping (String) -> Void) {
        closeEntry()
        let f = NSTextField(frame: CGRect(x: p.x - 50, y: p.y - 11, width: 100, height: 22))
        f.stringValue = text
        f.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        f.alignment = .center
        f.focusRingType = .exterior
        f.delegate = self
        addSubview(f)
        window?.makeFirstResponder(f)
        f.currentEditor()?.selectAll(nil)
        entry = f; entryAction = done
    }
    private func closeEntry() { entry?.removeFromSuperview(); entry = nil; entryAction = nil; window?.makeFirstResponder(self) }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { let t = entry?.stringValue ?? ""; let a = entryAction; closeEntry(); a?(t); needsDisplay = true; return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { closeEntry(); return true }
        return false
    }
    // a length typed while drawing a line (along the rubber band) or a circle (its diameter)
    private func typedValue(_ first: String) {
        guard let ctl else { return }
        let at = mouse.map { S($0) } ?? CGPoint(x: bounds.midX, y: bounds.midY)
        openEntry(first, at: CGPoint(x: at.x + 60, y: at.y + 24)) { [weak self] t in
            guard let self, let ctl = self.ctl, let v = parseLength(t, ctl.units), v > 0 else { return }
            if ctl.tool == .line, let a = self.chainLast, let m = self.mouse {
                let pa = ctl.sketch.P(a), dir = simd_length(m - pa) > 1e-12 ? simd_normalize(m - pa) : SIMD2(1, 0)
                let hv: Character? = abs(dir.y) < 0.02 ? "H" : (abs(dir.x) < 0.02 ? "V" : nil)
                let q = pa + (hv == "H" ? SIMD2(dir.x > 0 ? 1 : -1, 0) : (hv == "V" ? SIMD2(0, dir.y > 0 ? 1 : -1) : dir)) * v
                var end = ""
                ctl.apply { s in
                    end = s.addPoint(q.x, q.y)
                    let l = s.addLine(a, end)
                    if hv == "H" { s.constrain("horizontal", [l]) } else if hv == "V" { s.constrain("vertical", [l]) }
                    s.constrain("length", [l], value: v)
                }
                self.chainLast = end
            } else if ctl.tool == .circle, let c = self.clicks.first {
                let snaps = self.clickSnaps
                ctl.apply { s in
                    let o = self.materialize(snaps[0], &s)
                    let ci = s.addCircle(centre: o, r: v / 2)
                    s.constrain("diameter", [ci], value: v)
                }
                _ = c
                self.clicks = []; self.clickSnaps = []
            }
        }
    }
    override func mouseDragged(with e: NSEvent) {
        guard let ctl else { return }
        let p = convert(e.locationInWindow, from: nil), w = W(p)
        mouse = w
        if boxFrom != nil { boxTo = p; needsDisplay = true; return }
        if let id = dragPoint {
            var s = ctl.sketch
            s.solve(drag: (id, w))
            ctl.sketch = s
            ctl.push(false)
        } else if let id = dragCurve, let from = dragFrom, let c = ctl.sketch.curve(id) {
            // a curve dragged: its points moved together, then the constraints settle them
            let d = w - from
            var s = ctl.sketch
            let ids = Set(c.p)
            for i in s.points.indices where ids.contains(s.points[i].id) && !s.points[i].fixed { s.points[i].x += d.x; s.points[i].y += d.y }
            ctl.report = s.solve()
            ctl.sketch = s
            dragFrom = w
            ctl.push(false)
        }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        guard let ctl else { return }
        if let a = boxFrom, let b = boxTo {
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            if r.width > 3 || r.height > 3 {
                let s = ctl.sketch
                var sel = ctl.selection
                for q in s.points where r.contains(S(SIMD2(q.x, q.y))) { sel.insert(q.id) }
                for c in s.curves where c.p.allSatisfy({ r.contains(S(s.P($0))) }) && (c.kind != "circle" || r.contains(CGRect(x: S(s.P(c.p[0])).x - c.r * ppm, y: S(s.P(c.p[0])).y - c.r * ppm, width: 2 * c.r * ppm, height: 2 * c.r * ppm))) { sel.insert(c.id) }
                ctl.selection = sel
            }
            boxFrom = nil; boxTo = nil
        }
        if dragPoint != nil || dragCurve != nil { ctl.report = ctl.sketch.solve(); ctl.push(true) }
        dragPoint = nil; dragCurve = nil; dragFrom = nil
        needsDisplay = true
    }
    // pan and zoom
    override func rightMouseDown(with e: NSEvent) {
        if ctl?.tool == .line || ctl?.tool == .spline || ctl?.tool == .tangentArc { if ctl?.tool == .spline { finishSpline() }; resetTool(); return }
        panFrom = convert(e.locationInWindow, from: nil)
    }
    override func rightMouseDragged(with e: NSEvent) { pan(e) }
    override func otherMouseDown(with e: NSEvent) { panFrom = convert(e.locationInWindow, from: nil) }
    override func otherMouseDragged(with e: NSEvent) { pan(e) }
    private func pan(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if let f = panFrom { centre -= SIMD2(Double(p.x - f.x), Double(p.y - f.y)) / ppm; panFrom = p; needsDisplay = true }
    }
    override func scrollWheel(with e: NSEvent) {
        if e.hasPreciseScrollingDeltas && e.momentumPhase.isEmpty == false || (e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command)) {
            centre -= SIMD2(Double(-e.scrollingDeltaX), Double(e.scrollingDeltaY)) / ppm
        } else {
            zoom(by: pow(1.0015, Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 1 : 12)), at: convert(e.locationInWindow, from: nil))
        }
        needsDisplay = true
    }
    override func magnify(with e: NSEvent) { zoom(by: 1 + Double(e.magnification), at: convert(e.locationInWindow, from: nil)) }
    private func zoom(by f: Double, at p: CGPoint) {
        let before = W(p)
        ppm = min(max(ppm * f, 0.5), 5e6)
        let after = W(p)
        centre += before - after
        needsDisplay = true
    }
    // ---------------------------------------------------------------- the keyboard
    override func keyDown(with e: NSEvent) {
        guard let ctl else { return }
        let ch = e.charactersIgnoringModifiers ?? "", shift = e.modifierFlags.contains(.shift), cmd = e.modifierFlags.contains(.command)
        if cmd && ch.lowercased() == "z" { shift ? ctl.redo() : ctl.undo(); return }
        if e.keyCode == 53 { if ctl.tool == .spline { finishSpline() }; resetTool(); if ctl.tool != .select && chainLast == nil && clicks.isEmpty { ctl.tool = .select }; return }   // Esc
        if e.keyCode == 36 || e.keyCode == 76 { if ctl.tool == .spline { finishSpline() }; resetTool(); return }   // Return
        if e.keyCode == 51 || e.keyCode == 117 { ctl.deleteSelection(); return }                                 // Delete
        if let c = ch.first, c.isNumber || c == "." , [.line, .circle].contains(ctl.tool), chainLast != nil || !clicks.isEmpty { typedValue(String(c)); return }
        switch (ch.lowercased(), shift) {
        case ("l", false): ctl.tool = .line
        case ("r", false): ctl.tool = .rect
        case ("r", true): ctl.tool = .centreRect
        case ("c", false): ctl.tool = .circle
        case ("c", true): ctl.tool = .chamfer
        case ("a", false): ctl.tool = .arc
        case ("a", true): ctl.tool = .tangentArc
        case ("s", false): ctl.tool = .spline
        case ("s", true): ctl.tool = .slot
        case ("p", false): ctl.tool = .point
        case ("p", true): ctl.tool = .polygon
        case ("t", false): ctl.tool = .trim
        case ("e", true): ctl.tool = .extend
        case ("f", true): ctl.tool = .fillet
        case ("f", false): fit()
        case ("m", false): ctl.tool = .mirror
        case ("d", false): ctl.tool = .dimension
        case ("x", false): ctl.toggleConstruction()
        case ("h", false): ctl.constrainSelection("horizontal")
        case ("v", false): ctl.constrainSelection("vertical")
        default: super.keyDown(with: e)
        }
    }
}

struct SketchCanvas: NSViewRepresentable {
    @ObservedObject var ctl: SketchController
    func makeNSView(context: Context) -> SketchCanvasNSView {
        let v = SketchCanvasNSView(); v.ctl = ctl; ctl.canvas = v; return v
    }
    func updateNSView(_ v: SketchCanvasNSView, context: Context) { v.needsDisplay = true }
}

// ------------------------------------------------------------------------------------------------ the sketcher's window
struct SketchEditorView: View {
    @ObservedObject var ctl: SketchController
    private let constraintsBar: [(String, String, String)] = [
        ("coincident", "Coincident", "smallcircle.filled.circle"), ("horizontal", "Horizontal (H)", "arrow.left.and.right"), ("vertical", "Vertical (V)", "arrow.up.and.down"),
        ("parallel", "Parallel", "equal"), ("perpendicular", "Perpendicular", "angle"), ("tangent", "Tangent", "circle.and.line.horizontal"),
        ("equal", "Equal", "equal.square"), ("midpoint", "Midpoint", "triangle"), ("symmetric", "Symmetric", "arrow.left.and.right.square"),
        ("concentric", "Concentric", "circle.circle"), ("collinear", "Collinear", "line.3.horizontal"), ("fix", "Fix", "pin")]
    var body: some View {
        VStack(spacing: 0) {
            // the top bar: what is being sketched, undo, insert, units, fit, finish
            HStack(spacing: 10) {
                Image(systemName: "pencil.and.ruler").foregroundStyle(.secondary)
                Text("Sketch: \(ctl.part?.name ?? "")").font(.headline)
                Button { ctl.undo() } label: { Image(systemName: "arrow.uturn.backward") }.help("Undo ⌘Z").buttonStyle(.borderless)
                Button { ctl.redo() } label: { Image(systemName: "arrow.uturn.forward") }.help("Redo ⇧⌘Z").buttonStyle(.borderless)
                Spacer()
                Menu {
                    Button("A drawing (DXF or SVG)…") { ctl.importDrawing() }
                    Button("A picture to trace…") { ctl.chooseUnderlay() }
                    if ctl.sketch.underlay != nil { Button("Remove the picture") { ctl.apply { $0.underlay = nil }; ctl.canvas?.loadUnderlay() } }
                } label: { Label("Insert", systemImage: "square.and.arrow.down") }.menuStyle(.borderlessButton).fixedSize()
                Picker("Units", selection: Binding(get: { ctl.sketch.units }, set: { u in ctl.apply { $0.units = u } })) {
                    ForEach(["mm", "cm", "m", "in", "ft"], id: \.self) { Text($0).tag($0) }
                }.fixedSize().help("the units shown and typed")
                Button { ctl.canvas?.fit() } label: { Label("Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }.help("Fit the sketch in the view (F)")
                Button("Finish") { ctl.finish() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).help("back to 3D")
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            HStack(spacing: 0) {
                // the palette, NX style: draw, modify, measure, constrain
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        paletteTitle("Draw")
                        toolGrid([.select, .line, .rect, .centreRect, .circle, .arc, .tangentArc, .slot, .polygon, .spline, .point])
                        paletteTitle("Modify")
                        toolGrid([.trim, .extend, .fillet, .chamfer, .mirror])
                        Menu {
                            Button("Offset the selection by \(ctl.L(ctl.offsetDist))") { ctl.offsetSelection() }
                            Button("Repeat in a row (\(Int(ctl.patternCount)), \(ctl.L(ctl.patternStep)) apart)") { ctl.patternSelection(circular: false) }
                            Button("Repeat round a circle (\(Int(ctl.patternCount)) over \(Int(ctl.patternAngle))°)") { ctl.patternSelection(circular: true) }
                            Divider()
                            Button("Construction on / off (X)") { ctl.toggleConstruction() }
                            Button("Delete (⌫)") { ctl.deleteSelection() }
                        } label: { Label("More", systemImage: "ellipsis.circle").font(.caption) }.menuStyle(.borderlessButton).frame(width: 100)
                        paletteTitle("Measure")
                        toolGrid([.dimension])
                        paletteTitle("Constrain")
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(30), spacing: 3), count: 3), spacing: 3) {
                            ForEach(constraintsBar, id: \.0) { k in
                                Button { ctl.constrainSelection(k.0) } label: {
                                    Image(systemName: k.2).frame(width: 28, height: 24)
                                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(ctl.can(k.0) ? 0.14 : 0.04)))
                                }.buttonStyle(.plain).disabled(!ctl.can(k.0)).opacity(ctl.can(k.0) ? 1 : 0.35).help(k.1 + ": select what it holds, then press")
                            }
                        }
                    }.padding(8)
                }.frame(width: 118)
                Divider()
                SketchCanvas(ctl: ctl)
                Divider()
                SketchSidePanel(ctl: ctl).frame(width: 270)
            }
            Divider()
            HStack(spacing: 14) {
                if !ctl.message.isEmpty { Text(ctl.message).foregroundStyle(.red) }
                else if !ctl.report.converged { Text("Can't meet \(ctl.report.failing.count) constraint\(ctl.report.failing.count == 1 ? "" : "s") (in red)").foregroundStyle(.red) }
                else if ctl.report.dof == 0 && !ctl.sketch.points.isEmpty { Label("Fully defined", systemImage: "checkmark.seal.fill").foregroundStyle(.green) }
                else { Text("\(ctl.report.dof) degree\(ctl.report.dof == 1 ? "" : "s") of freedom left (blue still moves; white is set)").foregroundStyle(.secondary) }
                Text(ctl.hint).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if let c = ctl.cursor { Text("\(ctl.L(c.x)), \(ctl.L(c.y))").monospacedDigit().foregroundStyle(.secondary) }
            }
            .font(.caption).padding(.horizontal, 10).padding(.vertical, 5)
        }
    }
    private func paletteTitle(_ t: String) -> some View { Text(t.uppercased()).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 4) }
    private func toolGrid(_ tools: [SketchTool]) -> some View {
        LazyVGrid(columns: [GridItem(.fixed(48), spacing: 4), GridItem(.fixed(48), spacing: 4)], spacing: 4) { toolGroup(tools) }
    }
    private func toolGroup(_ tools: [SketchTool]) -> some View {
        ForEach(tools, id: \.self) { t in
            Button { ctl.tool = t } label: {
                VStack(spacing: 1) {
                    Image(systemName: t.icon).font(.system(size: 14)).frame(height: 16)
                    Text(t.label).font(.system(size: 9))
                }.frame(width: 48, height: 38)
                .background(RoundedRectangle(cornerRadius: 6).fill(ctl.tool == t ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.07)))
            }.buttonStyle(.plain).help("\(t.label) (\(t.key)): \(t.hint)")
        }
    }
}

struct SketchSidePanel: View {
    @ObservedObject var ctl: SketchController
    private func len(_ kp: ReferenceWritableKeyPath<SketchController, Double>) -> Binding<Double> {
        Binding(get: { ctl[keyPath: kp] / (sketchUnits[ctl.units]?.0 ?? 0.001) }, set: { ctl[keyPath: kp] = $0 * (sketchUnits[ctl.units]?.0 ?? 0.001) })
    }
    private var ext: ExtrudeSpec { ctl.part?.extrude ?? ExtrudeSpec() }
    private func setExt(_ f: (inout ExtrudeSpec) -> Void) {
        guard let i = ctl.state.doc.parts.firstIndex(where: { $0.id == ctl.partId }) else { return }
        var e = ctl.state.doc.parts[i].extrude ?? ExtrudeSpec(); f(&e)
        ctl.state.doc.parts[i].extrude = e
        ctl.state.doc.parts[i].fitToSketch()
        ctl.state.commit()
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let p = ctl.part {
                    Text(["revolve": "Revolve", "sweep": "Sweep", "loft": "Loft"][p.type] ?? "Extrude").font(.headline)
                    if let (a, b) = ctl.whichNames {
                        Picker("", selection: $ctl.which) { Text(a).tag("sketch"); Text(b).tag("sketch2") }.pickerStyle(.segmented)
                        Text(p.type == "sweep" ? (ctl.which == "sketch" ? "The cross-section: across the path (x) and up (y); the origin rides the path." : "The path the profile runs along (open ends are capped; a closed path makes a ring or frame).")
                             : (ctl.which == "sketch" ? "The shape at the bottom." : "The shape at the top; the solid blends between them."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if p.type == "loft" { valueRow("Height", ext.d1) { v in setExt { $0.mode = "one"; $0.d1 = v } } }
                    if p.type == "extrude" {
                        Picker("", selection: Binding(get: { ext.mode }, set: { v in setExt { $0.mode = v } })) {
                            Text("One side").tag("one"); Text("Symmetric").tag("symmetric"); Text("Two sides").tag("two")
                        }.pickerStyle(.segmented)
                        valueRow(ext.mode == "symmetric" ? "Depth (all)" : "Distance", ext.d1) { v in setExt { $0.d1 = v } }
                        if ext.mode == "two" { valueRow("Other side", ext.d2) { v in setExt { $0.d2 = v } } }
                        HStack { Text("Taper"); Spacer(); TextField("", value: Binding(get: { ext.taper }, set: { v in setExt { $0.taper = min(max(v, -60), 60) } }), format: .number).frame(width: 70).multilineTextAlignment(.trailing); Text("°") }
                    } else if p.type == "revolve" {
                        HStack { Text("Angle"); Spacer(); TextField("", value: Binding(get: { ext.angle }, set: { v in setExt { $0.angle = min(max(v, 1), 360) } }), format: .number).frame(width: 70).multilineTextAlignment(.trailing); Text("°") }
                        Text("Spins round the vertical axis (the green line); draw to its right.").font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle("Cut it from what's before it", isOn: Binding(get: { p.op == "subtract" }, set: { v in
                        if let i = ctl.state.doc.parts.firstIndex(where: { $0.id == ctl.partId }) { ctl.state.doc.parts[i].op = v ? "subtract" : "add"; ctl.state.commit() } }))
                    Toggle("Show the 3D view beside", isOn: $ctl.show3D)
                }
                Divider()
                Text("Tools").font(.headline)
                valueSetting("Fillet radius", \.filletRadius)
                valueSetting("Chamfer", \.chamferDist)
                valueSetting("Offset", \.offsetDist)
                HStack { Text("Polygon sides"); Spacer(); Stepper("\(Int(ctl.polygonSides))", value: $ctl.polygonSides, in: 3...64) }
                HStack { Text("Pattern count"); Spacer(); Stepper("\(Int(ctl.patternCount))", value: $ctl.patternCount, in: 2...200) }
                valueSetting("Pattern step", \.patternStep)
                HStack { Text("Pattern angle"); Spacer(); TextField("", value: $ctl.patternAngle, format: .number).frame(width: 60).multilineTextAlignment(.trailing); Text("°") }
                Toggle("Snap to the grid", isOn: $ctl.gridSnap)
                Toggle("Show constraints", isOn: $ctl.showConstraints)
                if ctl.sketch.underlay != nil {
                    Divider()
                    Text("The picture").font(.headline)
                    valueRow("Width", ctl.sketch.underlayFrame[2]) { v in ctl.apply { s in let r = v / max(s.underlayFrame[2], 1e-9); s.underlayFrame[2] = v; s.underlayFrame[3] *= r } }
                    HStack { Text("Opacity"); Slider(value: Binding(get: { ctl.sketch.underlayOpacity }, set: { v in ctl.apply(commit: false) { $0.underlayOpacity = v } }), in: 0.05...1) }
                }
                Divider()
                Text("Dimensions").font(.headline)
                let dims = ctl.sketch.constraints.filter { ["distance", "length", "dx", "dy", "radius", "diameter", "angle"].contains($0.kind) }
                if dims.isEmpty { Text("None yet: the Dimension tool (D) adds them.").font(.caption).foregroundStyle(.secondary) }
                ForEach(dims, id: \.id) { k in
                    HStack {
                        Text(dimName(k)).foregroundStyle(ctl.report.failing.contains(k.id) ? .red : .primary)
                        Spacer()
                        Button(k.kind == "angle" ? String(format: "%.2f°", k.value * 180 / .pi) : ctl.L(abs(k.value))) { ctl.selection = [k.id]; ctl.canvas?.editDimension(k.id) }
                            .buttonStyle(.borderless).monospacedDigit()
                    }.font(.callout)
                }
                Divider()
                Text("\(ctl.sketch.points.count) points · \(ctl.sketch.curves.count) curves · \(ctl.sketch.constraints.count) constraints").font(.caption).foregroundStyle(.secondary)
            }.padding(12)
        }
    }
    private func dimName(_ k: SKConstraint) -> String {
        ["distance": "Distance", "length": "Length", "dx": "Across", "dy": "Up", "radius": "Radius", "diameter": "Diameter", "angle": "Angle"][k.kind] ?? k.kind
    }
    private func valueRow(_ label: String, _ v: Double, _ set: @escaping (Double) -> Void) -> some View {
        HStack {
            Text(label); Spacer()
            TextField("", text: Binding(get: { formatLength(v, ctl.units) }, set: { t in if let x = parseLength(t, ctl.units), x > 0 { set(x) } }))
                .frame(width: 110).multilineTextAlignment(.trailing)
        }
    }
    private func valueSetting(_ label: String, _ kp: ReferenceWritableKeyPath<SketchController, Double>) -> some View {
        valueRow(label, ctl[keyPath: kp]) { ctl[keyPath: kp] = $0 }
    }
}

extension AppState {
    // open the sketcher on an extrude or revolve part (its old profile becomes a sketch)
    func openSketch(_ partId: String) {
        guard let p = doc.parts.first(where: { $0.id == partId }), ["extrude", "revolve", "sweep", "loft"].contains(p.type) else { return }
        drawing?.close()                                   // the sketcher and the drawing take the same place
        sketcher = SketchController(state: self, partId: partId)
    }
    // A new sketched part at the view's centre, and straight into the sketcher. plane: "floor" (drawn on the floor,
    // extruded up), "front" (facing you along +z), "side" (along +x). Sweeps and lofts lie on the floor.
    func newSketch(_ type: String, plane: String = "floor") {
        var p = Part(type: type)
        p.profile = nil
        if type == "sweep" { p.sketch = defaultSweepProfile; p.sketch2 = defaultSweepPath }
        else if type == "loft" { p.sketch = defaultLoftBottom; p.sketch2 = defaultLoftTop }
        else { p.sketch = Sketch() }
        var e = ExtrudeSpec(); e.mode = "one"; e.d1 = type == "loft" ? 0.08 : 0.05; p.extrude = e
        p.group = newObjectName()
        p.name = uniqueName(["revolve": "Revolve", "sweep": "Sweep", "loft": "Loft"][type] ?? "Extrude")
        let t = camera.target
        p.pos = [r4(t.x), r4(max(t.y, doc.settings.floorY)), r4(t.z)]
        if type != "revolve" { p.rot = plane == "front" ? [0, 0, 0] : (plane == "side" ? [0, 90, 0] : [-90, 0, 0]) }
        // sketched parts start sharp, as CAD parts are: no blend (a smooth blend reaches 4x its value, and the room-scale
        // default would swallow a small part whole) and no rounding; both are a slider away
        p.blend = 0; p.round = 0
        p.fitToSketch()
        doc.parts.append(p)
        selId = p.id
        commit()
        openSketch(p.id)
    }
    // Sketch on a face: a new extrude standing on the clicked surface (its plane the face's, its depth along the face's
    // normal), in the same group as the part it's on, right after it, so "Cut it from what's before it" cuts into it.
    func sketchOnFace(part i: Int, point: SIMD3<Double>, normal n0: SIMD3<Double>) {
        let n = simd_normalize(n0)
        let x = abs(n.y) < 0.99 ? simd_normalize(simd_cross(SIMD3(0, 1, 0), n)) : SIMD3(1, 0, 0)
        let y = simd_cross(n, x)
        let R = [[x.x, y.x, n.x], [x.y, y.y, n.y], [x.z, y.z, n.z]]      // rows; columns are the part's own x, y, z
        var p = Part(type: "extrude")
        p.profile = nil; p.sketch = Sketch()
        var e = ExtrudeSpec(); e.mode = "one"; e.d1 = 0.01; p.extrude = e
        p.rot = eulerXYZ(R)
        p.pos = [r4(point.x), r4(point.y), r4(point.z)]
        let host = doc.parts[i]
        p.parent = host.parent; p.group = host.group
        p.color = host.color; p.mat = host.mat; p.material = host.material
        p.name = uniqueName("Sketch on \(host.name)")
        p.blend = 0; p.round = 0                                       // sharp, as CAD parts are (see newSketch)
        p.fitToSketch()
        doc.parts.insert(p, at: i + 1)
        selId = p.id
        commit()
        openSketch(p.id)
    }
}
