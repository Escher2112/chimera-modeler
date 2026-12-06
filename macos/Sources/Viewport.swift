// Chimera Modeler (macOS): the 3D view. Mouse and keys, the camera, picking, dragging parts, the move / rotate / size
// handles, and the wire outlines (the selected part's true shape, its mirror copies, and the cutters).
import MetalKit
import SwiftUI
import simd

private let axisColor: [SIMD4<Float>] = [SIMD4(1.0, 0.55, 0.1, 1), SIMD4(0.93, 0.93, 0.93, 1), SIMD4(0.24, 0.55, 1.0, 1)]   // X orange, Y white, Z blue: no red/green pair
private let hotColor = SIMD4<Float>(1.0, 0.88, 0.3, 1)
private let selColor = SIMD4<Float>(0.56, 0.77, 1.0, 0.9)
private let cutColor = SIMD4<Float>(1.0, 0.69, 0.29, 0.3)

// a part's own outline, in its local space (port of web/js/ghosts.js)
func ghostLines(_ p: Part) -> [(SIMD3<Double>, SIMD3<Double>)] {
    var out: [(SIMD3<Double>, SIMD3<Double>)] = []
    let s = p.size
    func curve(_ seg: Int, _ a0: Double, _ a1: Double, _ f: (Double) -> SIMD3<Double>) {
        for i in 0..<seg {
            let u0 = a0 + (a1 - a0) * Double(i) / Double(seg), u1 = a0 + (a1 - a0) * Double(i + 1) / Double(seg)
            out.append((f(u0), f(u1)))
        }
    }
    func ring(_ f: (Double) -> SIMD3<Double>) { curve(64, 0, 2 * .pi, f) }
    switch p.type {
    case "sphere", "ellipsoid":
        let (x, y, z) = p.type == "sphere" ? (s[0], s[0], s[0]) : (s[0], s[1], s[2])
        ring { SIMD3(x * cos($0), 0, z * sin($0)) }; ring { SIMD3(x * cos($0), y * sin($0), 0) }; ring { SIMD3(0, y * cos($0), z * sin($0)) }
    case "box":
        var v: [SIMD3<Double>] = []
        for i in [-1.0, 1] { for j in [-1.0, 1] { for k in [-1.0, 1] { v.append(SIMD3(i * s[0], j * s[1], k * s[2])) } } }
        for a in 0..<8 { for b in (a + 1)..<8 where (0..<3).filter({ v[a][$0] != v[b][$0] }).count == 1 { out.append((v[a], v[b])) } }
    case "cylinder", "capsule":
        let r = s[0], h = s[1]
        ring { SIMD3(r * cos($0), h, r * sin($0)) }; ring { SIMD3(r * cos($0), -h, r * sin($0)) }
        for q in 0..<4 { let a = Double(q) * .pi / 2; out.append((SIMD3(r * cos(a), -h, r * sin(a)), SIMD3(r * cos(a), h, r * sin(a)))) }
        if p.type == "capsule" {
            curve(24, 0, .pi) { SIMD3(r * cos($0), h + r * sin($0), 0) }; curve(24, 0, .pi) { SIMD3(r * cos($0), -h - r * sin($0), 0) }
            curve(24, 0, .pi) { SIMD3(0, h + r * sin($0), r * cos($0)) }; curve(24, 0, .pi) { SIMD3(0, -h - r * sin($0), r * cos($0)) }
        }
    case "torus":
        let R = s[0], r = s[1]
        ring { SIMD3((R + r) * cos($0), 0, (R + r) * sin($0)) }; ring { SIMD3(max(R - r, 0) * cos($0), 0, max(R - r, 0) * sin($0)) }
        ring { SIMD3(R * cos($0), r, R * sin($0)) }; ring { SIMD3(R * cos($0), -r, R * sin($0)) }
    case "cone":
        let r1 = s[0], h = s[1], r2 = s[2]
        ring { SIMD3(r1 * cos($0), -h, r1 * sin($0)) }
        if r2 > 1e-4 { ring { SIMD3(r2 * cos($0), h, r2 * sin($0)) } }
        for q in 0..<4 { let a = Double(q) * .pi / 2; out.append((SIMD3(r1 * cos(a), -h, r1 * sin(a)), SIMD3(r2 * cos(a), h, r2 * sin(a)))) }
    case "extrude":                                       // the profile at the front and back, and its corners joined
        let pr = p.profile ?? ProfileSpec(), poly = pr.outline(revolve: false, scale: SIMD2(s[0], s[1]), arcSteps: 8)
        for k in poly.indices {
            let a = poly[k], b = poly[(k + 1) % poly.count]
            out.append((SIMD3(a.x, a.y, s[2]), SIMD3(b.x, b.y, s[2]))); out.append((SIMD3(a.x, a.y, -s[2]), SIMD3(b.x, b.y, -s[2])))
        }
        for c in pr.corners(revolve: false, scale: SIMD2(s[0], s[1])).prefix(32) { out.append((SIMD3(c.x, c.y, s[2]), SIMD3(c.x, c.y, -s[2]))) }
    case "revolve":                                       // the profile turned to four sides, and a ring through each corner
        let pr = p.profile ?? ProfileSpec(), poly = pr.outline(revolve: true, scale: SIMD2(s[0], s[1]), arcSteps: 8)
        for q in 0..<4 {
            let a0 = Double(q) * .pi / 2
            for k in poly.indices {
                let a = poly[k], b = poly[(k + 1) % poly.count]
                out.append((SIMD3(a.x * cos(a0), a.y, a.x * sin(a0)), SIMD3(b.x * cos(a0), b.y, b.x * sin(a0))))
            }
        }
        for c in pr.corners(revolve: true, scale: SIMD2(s[0], s[1])).prefix(24) where c.x > 1e-4 { ring { SIMD3(c.x * cos($0), c.y, c.x * sin($0)) } }
    default: break
    }
    return out
}

private func mat3(_ rows: [[Double]]) -> simd_double3x3 {
    simd_double3x3(rows: [SIMD3(rows[0][0], rows[0][1], rows[0][2]), SIMD3(rows[1][0], rows[1][1], rows[1][2]), SIMD3(rows[2][0], rows[2][1], rows[2][2])])
}
private func rowsOf(_ m: simd_double3x3) -> [[Double]] {
    (0..<3).map { r in (0..<3).map { c in m[c][r] } }
}
private func f4(_ v: SIMD3<Double>, _ w: Float) -> SIMD4<Float> { SIMD4(Float(v.x), Float(v.y), Float(v.z), w) }

final class ModelerView: MTKView {
    var state: AppState!
    var renderer: Renderer!

    private enum Drag {
        case orbit(start: NSPoint, yaw: Double, pitch: Double, moved: Bool)
        case pan(start: NSPoint, target: SIMD3<Double>)
        case part(id: String, plane: (n: SIMD3<Double>, p: SIMD3<Double>), offset: SIMD3<Double>, start: NSPoint, moved: Bool, parts: [Part])
        case gizmo(axis: Int, start: NSPoint, part: Part, s0: Double, parts: [Part])
    }
    private var drag: Drag?
    private var hoverAxis: Int? { didSet { if hoverAxis != oldValue { renderer.overlayDirty = true } } }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // ------------------------------------------------------------ geometry helpers (points, origin bottom-left)
    private var aspect: Double { Double(bounds.width / max(bounds.height, 1)) }
    private func ndc(_ p: NSPoint) -> SIMD2<Double> { SIMD2(Double(p.x / bounds.width) * 2 - 1, Double(p.y / bounds.height) * 2 - 1) }
    private func ray(_ p: NSPoint) -> (o: SIMD3<Double>, d: SIMD3<Double>) {
        let n = ndc(p), cam = state.camera, b = cam.basis
        let t = tan(cam.fov * .pi / 360)
        let d = simd_normalize(-b.back + b.right * (n.x * t * aspect) + b.up * (n.y * t))
        return (cam.position, d)
    }
    private func project(_ w: SIMD3<Double>) -> NSPoint? {
        let cam = state.camera, b = cam.basis
        let v = w - cam.position
        let z = -simd_dot(v, b.back)
        guard z > 1e-4 else { return nil }
        let t = tan(cam.fov * .pi / 360)
        let x = simd_dot(v, b.right) / (z * t * aspect), y = simd_dot(v, b.up) / (z * t)
        return NSPoint(x: (x + 1) / 2 * bounds.width, y: (y + 1) / 2 * bounds.height)
    }
    private func hitPlane(_ r: (o: SIMD3<Double>, d: SIMD3<Double>), n: SIMD3<Double>, p: SIMD3<Double>) -> SIMD3<Double>? {
        let den = simd_dot(n, r.d)
        guard abs(den) > 1e-6 else { return nil }
        let t = simd_dot(p - r.o, n) / den
        return t > 0 ? r.o + r.d * t : nil
    }

    // ------------------------------------------------------------ the handles
    private func axes(for p: Part) -> [SIMD3<Double>] {
        if state.gizmoMode == .size || state.localAxes {
            let R = mat3(rotationXYZ(p.rot))
            return [R.columns.0, R.columns.1, R.columns.2]
        }
        return [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]
    }
    private func handleLength(_ c: SIMD3<Double>) -> Double {
        let cam = state.camera
        let z = max(0.1, -simd_dot(c - cam.position, cam.basis.back))
        return z * tan(cam.fov * .pi / 360) * 2 * 90 / Double(max(bounds.height, 1))   // about 90 points long
    }
    private func gizmoShapes(_ p: Part) -> [(axis: Int, a: SIMD3<Double>, b: SIMD3<Double>)] {
        let c = SIMD3(p.pos[0], p.pos[1], p.pos[2]), L = handleLength(c), ax = axes(for: p)
        var out: [(Int, SIMD3<Double>, SIMD3<Double>)] = []
        switch state.gizmoMode {
        case .move, .size:
            for i in 0..<3 {
                let tip = c + ax[i] * L
                out.append((i, c + ax[i] * L * 0.12, tip))
                // a small arrow head (move) or square (size)
                let o1 = ax[(i + 1) % 3] * L * 0.07, o2 = ax[(i + 2) % 3] * L * 0.07
                if state.gizmoMode == .move {
                    let base = c + ax[i] * L * 0.82
                    out.append((i, tip, base + o1)); out.append((i, tip, base - o1)); out.append((i, tip, base + o2)); out.append((i, tip, base - o2))
                } else {
                    out.append((i, tip + o1 + o2, tip + o1 - o2)); out.append((i, tip - o1 + o2, tip - o1 - o2))
                    out.append((i, tip + o1 + o2, tip - o1 + o2)); out.append((i, tip + o1 - o2, tip - o1 - o2))
                }
            }
            // centre: free move (move) or even size (size)
            let b = state.camera.basis, k = L * 0.08
            out.append((3, c - b.right * k - b.up * k, c + b.right * k - b.up * k)); out.append((3, c + b.right * k - b.up * k, c + b.right * k + b.up * k))
            out.append((3, c + b.right * k + b.up * k, c - b.right * k + b.up * k)); out.append((3, c - b.right * k + b.up * k, c - b.right * k - b.up * k))
        case .rotate:
            for i in 0..<3 {
                let u = ax[(i + 1) % 3], v = ax[(i + 2) % 3]
                for s in 0..<64 {
                    let a0 = Double(s) / 64 * 2 * .pi, a1 = Double(s + 1) / 64 * 2 * .pi
                    out.append((i, c + (u * cos(a0) + v * sin(a0)) * L * 0.85, c + (u * cos(a1) + v * sin(a1)) * L * 0.85))
                }
            }
        }
        return out
    }
    // what the handles belong to: the selected part, or with several selected a stand-in at their middle (world axes, or
    // the main part's own with Local on)
    private var gizmoTarget: Part? {
        guard var p = state.selectedPart else { return nil }
        if state.selection.count > 1 {
            let c = state.selectionPivot
            p.pos = [c.x, c.y, c.z]
            if !state.localAxes || state.gizmoMode == .size { p.rot = [0, 0, 0] }
        }
        return p
    }
    private func gizmoHit(_ pt: NSPoint) -> Int? {
        guard let p = gizmoTarget else { return nil }
        var best: (Int, CGFloat)? = nil
        for s in gizmoShapes(p) {
            guard let a = project(s.a), let b = project(s.b) else { continue }
            let d = distToSegment(pt, a, b)
            if d < 7, best == nil || d < best!.1 || (s.axis == 3 && d < 9) { best = (s.axis, d) }
        }
        return best?.0
    }
    private func distToSegment(_ p: NSPoint, _ a: NSPoint, _ b: NSPoint) -> CGFloat {
        let abx = b.x - a.x, aby = b.y - a.y, len2 = abx * abx + aby * aby
        let t = len2 > 0 ? max(0, min(1, ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2)) : 0
        let dx = p.x - (a.x + t * abx), dy = p.y - (a.y + t * aby)
        return (dx * dx + dy * dy).squareRoot()
    }
    // closest point on the line c + s * a to the mouse ray: returns s
    private func axisParam(_ r: (o: SIMD3<Double>, d: SIMD3<Double>), c: SIMD3<Double>, a: SIMD3<Double>) -> Double {
        let w0 = c - r.o, b = simd_dot(a, r.d), d = simd_dot(a, w0), e = simd_dot(r.d, w0)
        let den = 1 - b * b
        return abs(den) < 1e-6 ? 0 : (b * e - d) / den
    }

    // ------------------------------------------------------------ the overlay (handles + outlines)
    func overlaySegments() -> [Segment] {
        var segs: [Segment] = []
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ col: SIMD4<Float>, _ w: Float) { segs.append(Segment(a: f4(a, w), b: f4(b, 0), color: col)) }
        func placed(_ p: Part, flip: SIMD3<Double> = SIMD3(1, 1, 1)) -> (SIMD3<Double>) -> SIMD3<Double> {
            let R = mat3(rotationXYZ(p.rot)), c = SIMD3(p.pos[0], p.pos[1], p.pos[2])
            return { (R * $0 + c) * flip }
        }
        if state.showCutters {
            for p in state.doc.parts where (p.op == "subtract" || p.op == "intersect") && p.id != state.selId && !p.hidden {
                let tf = placed(p)
                for (a, b) in ghostLines(p) { add(tf(a), tf(b), cutColor, 1.2) }
            }
        }
        for p in state.selectedParts where p.id != state.selId {            // the others selected: their outlines, dimmer
            let tf = placed(p)
            for (a, b) in ghostLines(p) { add(tf(a), tf(b), SIMD4(selColor.x, selColor.y, selColor.z, 0.6), 1.2) }
        }
        if let p = state.selectedPart {
            let lines = ghostLines(p)
            var flips: [SIMD3<Double>] = [SIMD3(1, 1, 1)]
            for a in 0..<3 where p.mirror[a] { flips += flips.map { var f = $0; f[a] = -1; return f } }
            for (n, fl) in flips.enumerated() {
                let tf = placed(p, flip: fl)
                let col = n == 0 ? selColor : SIMD4(selColor.x, selColor.y, selColor.z, 0.35)
                for (a, b) in lines { add(tf(a), tf(b), col, 1.4) }
            }
        }
        if let g = gizmoTarget {
            for s in gizmoShapes(g) {
                let hot = s.axis == hoverAxis || (drag.map { if case .gizmo(let ax, _, _, _, _) = $0 { return ax == s.axis } else { return false } } ?? false)
                let col = hot ? hotColor : (s.axis < 3 ? axisColor[s.axis] : SIMD4(0.9, 0.9, 0.9, 0.9))
                add(s.a, s.b, col, hot ? 3.5 : 2.5)
            }
        }
        guideSegments(add)
        return segs
    }

    // The photographer's guides, laid on the picture itself: each line is drawn between two points one unit in front of the
    // camera, so it sits still on the screen while the scene moves behind it. x, y are shares of the view (0, 0 = top left).
    private func guideSegments(_ add: (SIMD3<Double>, SIMD3<Double>, SIMD4<Float>, Float) -> Void) {
        let g = state.guides
        guard g != AppState.Guides() else { return }
        let cam = state.camera, b = cam.basis, t = tan(cam.fov * .pi / 360), asp = aspect
        func viewAt(_ x: Double, _ y: Double) -> SIMD3<Double> { cam.position - b.back + b.right * ((x * 2 - 1) * t * asp) + b.up * ((1 - y * 2) * t) }
        // composing for a monitor: its frame (the largest of its shape inside the view) is drawn, the outside hatched, and
        // every guide below is laid inside the frame (x, y are then shares of the frame)
        let composing = g.frameAspect > 0
        let fr = composing ? monitorFrameRect(viewAspect: asp, monitorAspect: g.frameAspect) : (x: 0.0, y: 0.0, w: 1.0, h: 1.0)
        func at(_ x: Double, _ y: Double) -> SIMD3<Double> { viewAt(fr.x + x * fr.w, fr.y + y * fr.h) }
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ c: SIMD4<Float>, _ w: Float = 1) { add(at(x0, y0), at(x1, y1), c, w) }
        func toFrame(_ x: Double, _ y: Double) -> (Double, Double) { ((x - fr.x) / fr.w, (y - fr.y) / fr.h) }
        if composing {
            let edge = SIMD4<Float>(1, 0.85, 0.35, 0.9), hatch = SIMD4<Float>(0.6, 0.6, 0.6, 0.16)
            func vline(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ c: SIMD4<Float>, _ w: Float) { add(viewAt(x0, y0), viewAt(x1, y1), c, w) }
            vline(fr.x, fr.y, fr.x + fr.w, fr.y, edge, 2); vline(fr.x + fr.w, fr.y, fr.x + fr.w, fr.y + fr.h, edge, 2)
            vline(fr.x + fr.w, fr.y + fr.h, fr.x, fr.y + fr.h, edge, 2); vline(fr.x, fr.y + fr.h, fr.x, fr.y, edge, 2)
            if fr.w < 1 {                                   // outside a narrow (vertical) frame: upright hatching
                for x in stride(from: 0.0, to: fr.x, by: 0.02) { vline(x, 0, x, 1, hatch, 1); vline(1 - x, 0, 1 - x, 1, hatch, 1) }
            }
            if fr.h < 1 {                                   // above and below a wide frame
                for y in stride(from: 0.0, to: fr.y, by: 0.03) { vline(0, y, 1, y, hatch, 1); vline(0, 1 - y, 1, 1 - y, hatch, 1) }
            }
            let bar = SIMD4<Float>(0.8, 0.8, 0.8, 0.45)     // that monitor's own menu bar, Dock and icons' column
            if g.frameTop > 0 { line(0, g.frameTop, 1, g.frameTop, bar) }
            if g.frameBottom > 0 { line(0, 1 - g.frameBottom, 1, 1 - g.frameBottom, bar) }
            if g.frameIcons { line(0.9, g.frameTop, 0.9, 1 - g.frameBottom, bar) }
        }
        let fa = composing ? g.frameAspect : asp            // the guides' own picture shape
        let white = SIMD4<Float>(1, 1, 1, 0.45), amber = SIMD4<Float>(1, 0.75, 0.3, 0.55), blue = SIMD4<Float>(0.45, 0.7, 1, 0.75)
        let violet = SIMD4<Float>(0.78, 0.6, 1, 0.6), grey = SIMD4<Float>(0.8, 0.8, 0.8, 0.35)
        if g.thirds { for v in [1.0 / 3, 2.0 / 3] { line(v, 0, v, 1, white); line(0, v, 1, v, white) } }
        if g.golden { for v in [0.382, 0.618] { line(v, 0, v, 1, amber); line(0, v, 1, v, amber) } }
        if g.diagonals { line(0, 0, 1, 1, grey); line(1, 0, 0, 1, grey) }
        if g.centre { line(0.5 - 0.015 / fa, 0.5, 0.5 + 0.015 / fa, 0.5, white, 1.5); line(0.5, 0.485, 0.5, 0.515, white, 1.5) }
        var level = -b.back; level.y = 0
        if g.horizon, simd_length(level) > 1e-6 {               // eye level: where any level ground meets the sky
            let h = projectToFrame(cam, cam.position + simd_normalize(level) * 1e5, aspect: asp)
            let hy = toFrame(0, h.y).1
            if h.depth > 0 && hy > -0.5 && hy < 1.5 { line(-0.5, hy, 1.5, hy, blue, 1.5) }
        }
        if g.vanishing {                                        // where the world's x, z (and up / down) lines all meet
            for d in [SIMD3<Double>(1, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 0, -1), SIMD3(0, 1, 0), SIMD3(0, -1, 0)] {
                let pv = projectToFrame(cam, cam.position + d * 1e5, aspect: asp)
                let (vx, vy) = toFrame(pv.x, pv.y)
                let v = (x: vx, y: vy, depth: pv.depth)
                guard v.depth > 0, v.x > -2, v.x < 3, v.y > -2, v.y < 3 else { continue }
                let r = 0.012, asp = fa
                line(v.x - r / asp, v.y, v.x, v.y - r, violet, 2); line(v.x, v.y - r, v.x + r / asp, v.y, violet, 2)
                line(v.x + r / asp, v.y, v.x, v.y + r, violet, 2); line(v.x, v.y + r, v.x - r / asp, v.y, violet, 2)
                for k in 0..<9 {                                // a fan of perspective lines through the view
                    let e = Double(k) / 8
                    let target: (Double, Double) = abs(v.y - 0.5) > abs(v.x - 0.5) ? (e * 1.4 - 0.2, v.y < 0.5 ? 1.2 : -0.2) : (v.x < 0.5 ? 1.2 : -0.2, e * 1.4 - 0.2)
                    line(v.x, v.y, target.0, target.1, SIMD4(violet.x, violet.y, violet.z, 0.25))
                }
            }
        }
        if g.wallpaper && !composing {                          // a Mac desktop: the menu bar, the Dock, the icons' column
            line(0, 0.033, 1, 0.033, grey); line(0, 0.925, 1, 0.925, grey); line(0.9, 0.033, 0.9, 0.925, grey)
        }
    }

    // ------------------------------------------------------------ mouse
    override func mouseMoved(with event: NSEvent) {
        hoverAxis = gizmoHit(convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {                              // double-click: orbit around that point
            let h = renderer.pick(ndc: ndc(pt), aspect: aspect)
            if let p = h.point { state.camera.target = p }
            return
        }
        if state.pickingFace {                                  // sketch on the face clicked
            state.pickingFace = false
            let h = renderer.pick(ndc: ndc(pt), aspect: aspect)
            if h.kind == .part, let i = h.index, let hp = h.point, let n = h.normal { state.sketchOnFace(part: i, point: hp, normal: n) }
            else if h.kind == .floor, let hp = h.point { state.newSketch("extrude"); if let k = state.doc.parts.indices.last { state.doc.parts[k].pos = [r4(hp.x), r4(hp.y), r4(hp.z)]; state.commit() } }
            return
        }
        if let ax = gizmoHit(pt), let p = gizmoTarget {
            let c = SIMD3(p.pos[0], p.pos[1], p.pos[2])
            let s0 = ax < 3 ? axisParam(ray(pt), c: c, a: axes(for: p)[ax]) : 0
            drag = .gizmo(axis: ax, start: pt, part: p, s0: s0, parts: state.selectedParts)
            state.interacting = true
            return
        }
        let h = renderer.pick(ndc: ndc(pt), aspect: aspect)
        if h.kind == .part, let i = h.index, let hp = h.point {
            let p = state.doc.parts[i]
            if event.modifierFlags.contains(.shift) { state.click(p.id, extend: true); drag = nil; return }   // add it, or take it out
            if !state.isSelected(p.id) { state.click(p.id, extend: false) }   // (a part already selected: drag them all)
            let n = event.modifierFlags.contains(.option) ? SIMD3<Double>(0, 1, 0) : state.camera.basis.back   // option: along the floor
            drag = .part(id: p.id, plane: (n, hp), offset: SIMD3(p.pos[0], p.pos[1], p.pos[2]) - hp, start: pt, moved: false, parts: state.selectedParts)
        } else {
            drag = .orbit(start: pt, yaw: state.camera.yaw, pitch: state.camera.pitch, moved: false)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        Perf.shared.count("event")
        let pt = convert(event.locationInWindow, from: nil)
        guard let d = drag else { return }
        switch d {
        case .orbit(let start, let yaw, let pitch, _):
            state.camera.yaw = yaw - Double(pt.x - start.x) * 0.008
            state.camera.pitch = max(-1.45, min(1.45, pitch - Double(pt.y - start.y) * 0.008))
            drag = .orbit(start: start, yaw: yaw, pitch: pitch, moved: true)
            state.interacting = true
        case .pan:
            break
        case .part(let id, let plane, let offset, let start, let moved, let parts):
            if !moved && hypot(pt.x - start.x, pt.y - start.y) < 4 { return }
            drag = .part(id: id, plane: plane, offset: offset, start: start, moved: true, parts: parts)
            state.interacting = true
            guard let hit = hitPlane(ray(pt), n: plane.n, p: plane.p), let i = state.doc.parts.firstIndex(where: { $0.id == id }) else { return }
            var np = hit + offset
            if state.snap { np = (np / 0.05).rounded(.toNearestOrAwayFromZero) * 0.05 }
            if parts.count > 1, let p0 = parts.first(where: { $0.id == id }) {   // several selected: all move by the same step
                state.applyToParts(parts, pivot: .zero, move: np - SIMD3(p0.pos[0], p0.pos[1], p0.pos[2]))
            } else {
                state.doc.parts[i].pos = [r4(np.x), r4(np.y), r4(np.z)]
            }
        case .gizmo(let ax, let start, let p0, let s0, let parts):
            let c = SIMD3(p0.pos[0], p0.pos[1], p0.pos[2]), axs = axes(for: p0), r = ray(pt)
            if parts.count > 1 { dragSelection(ax: ax, start: start, pt: pt, c: c, axs: axs, s0: s0, parts: parts); return }
            guard let i = state.doc.parts.firstIndex(where: { $0.id == p0.id }) else { return }
            switch state.gizmoMode {
            case .move:
                var np: SIMD3<Double>
                if ax < 3 {
                    var ds = axisParam(r, c: c, a: axs[ax]) - s0
                    if state.snap { ds = (ds / 0.05).rounded() * 0.05 }
                    np = c + axs[ax] * ds
                } else {
                    let r0 = ray(start)
                    guard let h0 = hitPlane(r0, n: state.camera.basis.back, p: c), let h1 = hitPlane(r, n: state.camera.basis.back, p: c) else { return }
                    np = c + (h1 - h0)
                    if state.snap { np = (np / 0.05).rounded(.toNearestOrAwayFromZero) * 0.05 }
                }
                state.doc.parts[i].pos = [r4(np.x), r4(np.y), r4(np.z)]
            case .rotate:
                guard ax < 3, let cs = project(c) else { return }
                let a0 = atan2(Double(start.y - cs.y), Double(start.x - cs.x)), a1 = atan2(Double(pt.y - cs.y), Double(pt.x - cs.x))
                var ang = a1 - a0
                if simd_dot(axs[ax], state.camera.basis.back) < 0 { ang = -ang }    // turning anticlockwise on screen = positive about an axis that faces us
                if state.snap { let st = 15.0 * .pi / 180; ang = (ang / st).rounded() * st }
                let q = simd_quatd(angle: ang, axis: simd_normalize(axs[ax]))
                let Rn = simd_double3x3(q) * mat3(rotationXYZ(p0.rot))
                state.doc.parts[i].rot = eulerXYZ(rowsOf(Rn))
            case .size:
                let handlePx = max(20.0, Double(project(c + axs[min(ax, 2)] * handleLength(c)).map { hypot($0.x - (project(c)?.x ?? 0), $0.y - (project(c)?.y ?? 0)) } ?? 90))
                var f = SIMD3<Double>(1, 1, 1)
                if ax < 3, let cs = project(c), let tip = project(c + axs[ax] * handleLength(c)) {
                    let dir = SIMD2(Double(tip.x - cs.x), Double(tip.y - cs.y)), len = max(simd_length(dir), 1)
                    let along = simd_dot(SIMD2(Double(pt.x - start.x), Double(pt.y - start.y)), dir / len)
                    f[ax] = max(0.02, 1 + along / handlePx)
                } else {
                    let k = max(0.02, 1 + Double((pt.x - start.x) + (pt.y - start.y)) / (2 * handlePx))
                    f = SIMD3(k, k, k)
                }
                if state.snap { f = (f / 0.05).rounded(.toNearestOrAwayFromZero) * 0.05 }
                state.doc.parts[i].size = scaledSize(p0.type, p0.size, f, uniform: ax == 3)
            }
            state.interacting = true
        }
    }

    // the handles with several parts selected: move, turn or size them all about their middle c
    private func dragSelection(ax: Int, start: NSPoint, pt: NSPoint, c: SIMD3<Double>, axs: [SIMD3<Double>], s0: Double, parts: [Part]) {
        let r = ray(pt)
        switch state.gizmoMode {
        case .move:
            var np: SIMD3<Double>
            if ax < 3 {
                var ds = axisParam(r, c: c, a: axs[ax]) - s0
                if state.snap { ds = (ds / 0.05).rounded() * 0.05 }
                np = c + axs[ax] * ds
            } else {
                guard let h0 = hitPlane(ray(start), n: state.camera.basis.back, p: c), let h1 = hitPlane(r, n: state.camera.basis.back, p: c) else { return }
                np = c + (h1 - h0)
                if state.snap { np = (np / 0.05).rounded(.toNearestOrAwayFromZero) * 0.05 }
            }
            state.applyToParts(parts, pivot: c, move: np - c)
        case .rotate:
            guard ax < 3, let cs = project(c) else { return }
            var ang = atan2(Double(pt.y - cs.y), Double(pt.x - cs.x)) - atan2(Double(start.y - cs.y), Double(start.x - cs.x))
            if simd_dot(axs[ax], state.camera.basis.back) < 0 { ang = -ang }
            if state.snap { let st = 15.0 * .pi / 180; ang = (ang / st).rounded() * st }
            state.applyToParts(parts, pivot: c, turn: simd_quatd(angle: ang, axis: simd_normalize(axs[ax])))
        case .size:                                         // a group sizes evenly (any handle): its parts keep their shapes
            let handlePx = max(20.0, Double(project(c + axs[min(ax, 2)] * handleLength(c)).map { hypot($0.x - (project(c)?.x ?? 0), $0.y - (project(c)?.y ?? 0)) } ?? 90))
            var k = max(0.02, 1 + Double((pt.x - start.x) + (pt.y - start.y)) / (2 * handlePx))
            if ax < 3, let cs = project(c), let tip = project(c + axs[ax] * handleLength(c)) {
                let dir = SIMD2(Double(tip.x - cs.x), Double(tip.y - cs.y)), len = max(simd_length(dir), 1)
                k = max(0.02, 1 + simd_dot(SIMD2(Double(pt.x - start.x), Double(pt.y - start.y)), dir / len) / handlePx)
            }
            if state.snap { k = (k / 0.05).rounded() * 0.05 }
            state.applyToParts(parts, pivot: c, scale: k)
        }
        state.interacting = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { drag = nil; state.interacting = false; state.touch() }
        guard let d = drag else { return }
        switch d {
        case .orbit(_, _, _, let moved):
            if !moved {                                         // a click on empty space or the floor
                let pt = convert(event.locationInWindow, from: nil)
                if renderer.pick(ndc: ndc(pt), aspect: aspect).kind != .part { state.select(nil) }
            }
        case .part(_, _, _, _, let moved, _): if moved { state.commit() }
        case .gizmo: state.commit()
        case .pan: break
        }
    }

    override func rightMouseDown(with event: NSEvent) { drag = .pan(start: convert(event.locationInWindow, from: nil), target: state.camera.target) }
    override func rightMouseDragged(with event: NSEvent) { panDrag(event) }
    override func rightMouseUp(with event: NSEvent) { drag = nil; state.interacting = false; state.touch() }
    override func otherMouseDown(with event: NSEvent) { rightMouseDown(with: event) }
    override func otherMouseDragged(with event: NSEvent) { panDrag(event) }
    override func otherMouseUp(with event: NSEvent) { rightMouseUp(with: event) }
    private func panDrag(_ event: NSEvent) {
        guard case .pan(let start, let target) = drag else { return }
        let pt = convert(event.locationInWindow, from: nil), b = state.camera.basis
        let k = state.camera.distance * 2 * tan(state.camera.fov * .pi / 360) / Double(max(bounds.height, 1))
        state.camera.target = target - b.right * Double(pt.x - start.x) * k - b.up * Double(pt.y - start.y) * k
        state.interacting = true
    }

    // trackpad: two fingers orbit, shift + two fingers pan, pinch zooms. A mouse wheel zooms.
    override func scrollWheel(with event: NSEvent) {
        Perf.shared.count("event")
        if event.hasPreciseScrollingDeltas {
            if event.modifierFlags.contains(.shift) {
                let b = state.camera.basis, k = state.camera.distance * 0.0025
                state.camera.target -= b.right * Double(event.scrollingDeltaX) * k - b.up * Double(event.scrollingDeltaY) * k
            } else {
                state.camera.yaw -= Double(event.scrollingDeltaX) * 0.006
                state.camera.pitch = max(-1.45, min(1.45, state.camera.pitch - Double(event.scrollingDeltaY) * 0.006))
            }
        } else {
            state.camera.distance = max(0.1, state.camera.distance * exp(-Double(event.scrollingDeltaY) * 0.08))
        }
    }
    override func magnify(with event: NSEvent) {
        state.camera.distance = max(0.1, state.camera.distance * exp(-Double(event.magnification) * 1.5))
    }

    // ------------------------------------------------------------ keys (the ⌘ ones are in the menus)
    override func keyDown(with event: NSEvent) {
        guard let ch = event.charactersIgnoringModifiers?.lowercased(), !event.modifierFlags.contains(.command) else { return super.keyDown(with: event) }
        switch ch {
        case "w": state.gizmoMode = .move
        case "e": state.gizmoMode = .rotate
        case "r": state.gizmoMode = .size
        case "q": state.localAxes.toggle()
        case "s": state.snap.toggle()
        case "f": state.focusSelected()
        case "p": state.renderMode = state.renderMode == .path ? .studio : .path
        case "a": state.frameAll()
        case "g": state.guides.thirds.toggle()
        case "h": state.toggleHidden()
        case "[": state.moveSelected(-1)
        case "]": state.moveSelected(1)
        case "1", "2", "3", "4", "5", "6", "7": state.addPart(partTypes[Int(ch)! - 1])
        default:
            if event.keyCode == 53 { state.select(nil) }                      // escape
            else if event.keyCode == 51 || event.keyCode == 117 { state.deleteSelected() }   // delete keys
            else { super.keyDown(with: event) }
        }
    }
}

// the size handles stretch a part's own dimensions (same rules as the web version's scaledSize)
func scaledSize(_ type: String, _ s0: [Double], _ f: SIMD3<Double>, uniform: Bool) -> [Double] {
    let c = { (v: Double) in max(0.005, r4(v)) }
    let far = { (a: [Double]) in a.max { abs(log($0)) < abs(log($1)) } ?? 1 }
    switch type {
    case "sphere": let k = far([f.x, f.y, f.z]); return [c(s0[0] * k), c(s0[0] * k), c(s0[0] * k)]
    case "box", "ellipsoid", "extrude", "terrain", "forest": return [c(s0[0] * f.x), c(s0[1] * f.y), c(s0[2] * f.z)]
    case "revolve": let k = far([f.x, f.z]); return [c(s0[0] * k), c(s0[1] * f.y), c(s0[0] * k)]
    case "cylinder", "capsule": let k = far([f.x, f.z]); return [c(s0[0] * k), c(s0[1] * f.y), s0[2]]
    case "cone": let k = far([f.x, f.z]); return [c(s0[0] * k), c(s0[1] * f.y), max(0, r4(s0[2] * k))]
    case "torus": let k = far([f.x, f.z]); return [c(s0[0] * k), c(s0[1] * f.y), 0]
    default: return s0
    }
}

struct ViewportView: NSViewRepresentable {
    @ObservedObject var state: AppState
    func makeNSView(context: Context) -> ModelerView {
        let v = ModelerView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        v.state = state
        v.preferredFramesPerSecond = 60
        v.enableSetNeedsDisplay = false
        v.isPaused = false
        v.framebufferOnly = true
        guard let r = Renderer(view: v, state: state) else { fatalError("Metal isn't available on this Mac") }
        v.renderer = r
        v.delegate = r
        r.overlay = { [unowned v] in v.overlaySegments() }
        context.coordinator.renderer = r
        state.exportImage = { [unowned v, unowned r, unowned state] in
            if state.renderMode == .path, let img = r.capturePathNow() { return img }
            let s = v.drawableSize
            return r.capture(width: Int(s.width), height: Int(s.height))
        }
        state.renderer = r
        DispatchQueue.main.async { v.window?.makeFirstResponder(v) }
        return v
    }
    func updateNSView(_ nsView: ModelerView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var renderer: Renderer? }
}
