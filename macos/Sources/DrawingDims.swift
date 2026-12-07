// Chimera Modeler (macOS): "DIMENSIONS ON", stage 3 of docs/DRAWINGS-PLAN.md (asked for 2026-12-07 09:18: "an auto dimension
// mode where if you say dimensions on, it gives you every major criteria and thing you would need to build that as if... a
// machinist was trying to build it using good drawing standards... basic geometric dimensioning and tolerancing, all of that
// should be in there too"). The standards it follows: docs/DRAWINGS-PLAN.md 3b (ASME Y14.5 and Y14.2 as the teaching sources
// give them; the texts themselves are sold).
//
// Chimera knows how the part was BUILT, so it doesn't guess features from the picture:
//   - every cylinder the model was made with is a round feature with an exact axis and radius: subtracted, a hole (THRU when
//     its cutter passes clean through the material along its axis: probed); added, a boss;
//   - a Round blend's fillet is a true circle, R = k / (1 - sqrt(1/2)) (measured: stage 0), found on the view by probing
//     where the base under it is;
//   - a box's rounded edges are R (its own round), noted once as TYP.
// The overall sizes and the steps are measured off the views (rays 0.05 mm apart on a 100 mm part), rounded to 0.1 mm.
// The rules applied: each size shown once, in the view that shows it true; holes by diameter (n X when repeated) and located
// by their centres from the left and front edges (baseline: from the datum features, not chained, so tolerances don't
// stack); a general tolerance note. GD&T (when on): datum A the bottom face, B the left face, C the front face; the holes'
// locations become basic dimensions (boxed) and each hole callout gets a position frame to A B C at maximum material; a
// flatness frame on A.
// Placement: linear dimensions in rows outside the view (the first 10 mm out, then every 7 mm; the shortest nearest), text
// unidirectional (horizontal) in a break in the dimension line, extension lines starting 1.5 mm off the part and running
// 2 mm past the dimension line; callouts on leaders. Lettering 3.5 mm, arrows 3 mm.
import AppKit
import simd

extension DrawingController {
    struct Dim {
        enum Kind { case linear, callout }
        var kind: Kind
        var view: String                        // the view's note: "front", "top", "right side"
        var a: SIMD2<Double>                    // linear: the first point measured; callout: the leader's tip (on the feature)
        var b: SIMD2<Double> = .zero            // linear: the second point
        var gapA = 0.0015, gapB = 0.0015        // linear: where each extension line starts, off its point (metres)
        var axis = 0                            // linear: 0 measures along the sheet's x (a horizontal dimension), 1 along y
        var side = 1                            // linear: +1 above (or right of) the view, -1 below (or left)
        var row = 0
        var text: String
        var dir = SIMD2<Double>(0.7071, 0.7071) // callout: the leader's way out from the tip
        var basic = false                       // GD&T: a basic dimension (boxed)
        var frame: [String] = []                // GD&T: a feature control frame's cells, under a callout
        var elbow: SIMD2<Double>? = nil         // callout: where the leader bends (a column beside the view), else 8 mm along dir
        var driver: Driver? = nil               // stage 4: what typing a new value into it changes in the model (nil: a reference)
    }
    // Stage 4 (his "stage 4 for sure!!", 11:02): a dimension drives the model, the way a machinist reads the drawing: the
    // datums stay where they are. Widening the plate keeps its left face (B), deepening it its front face (C), thickening it
    // its bottom (A), and whatever stood on its top rides up with it; a hole's size, its place, a fillet's radius go to the
    // parts that made them. Every value in metres.
    enum Driver {
        case diameter([String])                       // these cylinders' radius = value / 2
        case fromLeft([String], edge: Double)         // these parts, together, so their centre is value right of x = edge
        case fromFront([String], edgeZ: Double)       // ... value behind the front face at z = edgeZ
        case filletR(String)                          // a Round blend: k = R (1 - sqrt(1/2))
        case round(String)                            // a box's round
        case boxWidth(String), boxDepth(String), boxHeight(String)
        case topOf(String, base: Double)              // the topmost part's top, value above y = base; its bottom stays
    }
    // stem: how far out the letter's box stands (sheet mm), past the view's dimensions on that side
    struct Datum { var view: String; var at: SIMD2<Double>; var out: SIMD2<Double>; var letter: String; var frame: [String] = []; var stem = 7.0 }

    static func mm(_ m: Double) -> String {
        let x = m * 1000
        if abs(x - x.rounded()) < 0.005 { return String(format: "%.0f", x) }
        if abs(x * 10 - (x * 10).rounded()) < 0.05 { return String(format: "%.1f", x) }
        return String(format: "%.2f", x)
    }
    private static func round01(_ m: Double) -> Double { (m * 10000).rounded() / 10000 }        // to 0.1 mm

    func autoDimension(_ views: [View]) {
        dims = []; datums = []; notes = []; margins = [:]
        guard let front = views.first(where: { $0.note == "front" }), let top = views.first(where: { $0.note == "top" }), let r = probe else { return }
        let doc = state.doc
        let gdt = gdtOn
        // ---- the base: the biggest unturned box added; where its faces are the part's own edges, its exact numbers are used
        let boxes = doc.parts.filter { !$0.hidden && $0.op == "add" && $0.type == "box" && $0.rot == [0, 0, 0] && !$0.mirror.contains(true) }
        let base = boxes.max { $0.size[0] * $0.size[1] * $0.size[2] < $1.size[0] * $1.size[1] * $1.size[2] }
        let near = 5e-4
        let bx0 = base.map { $0.pos[0] - $0.size[0] }, bx1 = base.map { $0.pos[0] + $0.size[0] }
        let bzF = base.map { $0.pos[2] + $0.size[2] }, bzB = base.map { $0.pos[2] - $0.size[2] }
        let by0 = base.map { $0.pos[1] - $0.size[1] }
        let leftExact = bx0.map { abs($0 - top.lo.x) < near } ?? false, rightExact = bx1.map { abs($0 - top.hi.x) < near } ?? false
        let frontExact = bzF.map { abs(-$0 - top.lo.y) < near } ?? false, backExact = bzB.map { abs(-$0 - top.hi.y) < near } ?? false
        let bottomExact = by0.map { abs($0 - front.lo.y) < near } ?? false
        let leftX = leftExact ? bx0! : Self.round01(top.lo.x)               // datum B's x
        let frontV = frontExact ? -bzF! : Self.round01(top.lo.y)            // datum C in the top view (v = -z)
        let bottomY = bottomExact ? by0! : Self.round01(front.lo.y)          // datum A's y
        // ---- overall sizes: the base's own when it is the whole width or depth, else measured (to 0.1 mm)
        let width = leftExact && rightExact ? bx1! - bx0! : Self.round01(top.hi.x - top.lo.x)
        let depth = frontExact && backExact ? bzF! - bzB! : Self.round01(top.hi.y - top.lo.y)
        dims.append(Dim(kind: .linear, view: "top", a: SIMD2(top.lo.x, top.hi.y), b: SIMD2(top.hi.x, top.hi.y), axis: 0, side: 1, row: 99,
                        text: Self.mm(width), driver: leftExact && rightExact ? .boxWidth(base!.id) : nil))
        dims.append(Dim(kind: .linear, view: "top", a: SIMD2(top.lo.x, top.lo.y), b: SIMD2(top.lo.x, top.hi.y), axis: 1, side: -1, row: 99,
                        text: Self.mm(depth), driver: frontExact && backExact ? .boxDepth(base!.id) : nil))
        // the overall height: the topmost part's top; it drives that part's top (the base's, if nothing stands on it)
        func topY(_ p: Part) -> Double? { (p.type == "box" || p.type == "cylinder") && p.rot == [0, 0, 0] ? p.pos[1] + p.size[1] : nil }
        let tallest = doc.parts.filter { !$0.hidden && $0.op == "add" }.first { topY($0).map { abs($0 - front.hi.y) < near } ?? false }
        let height = tallest.flatMap(topY).map { $0 - bottomY } ?? Self.round01(front.hi.y - front.lo.y)
        let hDriver: Driver? = tallest.map { t in t.id == base?.id ? .boxHeight(t.id) : .topOf(t.id, base: bottomY) }
        dims.append(Dim(kind: .linear, view: "front", a: SIMD2(front.lo.x, front.lo.y), b: SIMD2(front.lo.x, front.hi.y), axis: 1, side: -1, row: 99,
                        text: Self.mm(height), driver: hDriver))
        // ---- steps: the front view's long level edges between its bottom and top, each a height from the bottom (baseline)
        var levels: [Double] = []
        for l in front.lines {
            for (p, q) in zip(l, l.dropFirst()) where abs(p.y - q.y) < 2e-5 && abs(p.x - q.x) > 0.003 {
                let y = (p.y + q.y) / 2
                if y - front.lo.y > 5e-4 && front.hi.y - y > 5e-4 && !levels.contains(where: { abs($0 - y) < 2e-4 }) { levels.append(y) }
            }
        }
        for y in levels {
            // the base's top, when this level is it: its thickness, exact, and it drives it
            let isBaseTop = base.map { abs($0.pos[1] + $0.size[1] - y) < near } ?? false
            dims.append(Dim(kind: .linear, view: "front", a: SIMD2(front.lo.x, front.lo.y), b: SIMD2(front.lo.x, y), axis: 1, side: -1,
                            text: Self.mm(isBaseTop && bottomExact ? 2 * base!.size[1] : Self.round01(y - front.lo.y)),
                            driver: isBaseTop && bottomExact ? .boxHeight(base!.id) : nil))
        }
        // ---- round features standing up (axis along y: circles in the top view), located from the left and front edges
        let feats = Drawing.roundFeatures(doc).filter { abs($0.axis.y) > 0.999 }
        func T(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p - top.plane.origin, top.plane.u), simd_dot(p - top.plane.origin, top.plane.v)) }
        var centres: [SIMD2<Double>] = []
        for f in feats { let c = T(f.centre); if !centres.contains(where: { simd_length($0 - c) < 1e-5 }) { centres.append(c) } }
        var xs: [Double] = [], ys: [Double] = []
        for c in centres {
            if !xs.contains(where: { abs($0 - c.x) < 1e-5 }) { xs.append(c.x) }
            if !ys.contains(where: { abs($0 - c.y) < 1e-5 }) { ys.append(c.y) }
        }
        func radiusAt(_ c: SIMD2<Double>) -> Double { feats.filter { simd_length(T($0.centre) - c) < 1e-5 }.map(\.radius).max() ?? 0 }
        // the parts whose centres sit on this line (a boss and its bore move together); none if a mirrored copy is among them
        // (moving the part would move its mirror image the other way)
        func partsAt(_ match: (SIMD2<Double>) -> Bool) -> [String]? {
            let on = feats.filter { match(T($0.centre)) }
            return on.contains { $0.mirrored } ? nil : Array(Set(on.map(\.id)))
        }
        for x in xs {
            let c = centres.first { abs($0.x - x) < 1e-5 }!
            dims.append(Dim(kind: .linear, view: "top", a: SIMD2(top.lo.x, top.hi.y), b: c, gapB: radiusAt(c) + 0.0015, axis: 0, side: 1,
                            text: Self.mm(x - leftX), basic: gdt, driver: partsAt({ abs($0.x - x) < 1e-5 }).map { .fromLeft($0, edge: leftX) }))
        }
        for y in ys {
            let c = centres.first { abs($0.y - y) < 1e-5 }!
            dims.append(Dim(kind: .linear, view: "top", a: SIMD2(top.lo.x, top.lo.y), b: c, gapB: radiusAt(c) + 0.0015, axis: 1, side: -1,
                            text: Self.mm(y - frontV), basic: gdt, driver: partsAt({ abs($0.y - y) < 1e-5 }).map { .fromFront($0, edgeZ: -frontV) }))
        }
        // ---- callouts: alike features together (n X), a hole THRU when its cutter passes clean through the material
        struct Group { var hole: Bool; var radius: Double; var thru: Bool; var centres: [SIMD2<Double>]; var ids: [String] = [] }
        var groups: [Group] = []
        for f in feats {
            var thru = false
            if f.hole, let (a, b) = span(f, side: SIMD3(1, 0, 0)) { thru = a > -f.halfLength + 2e-4 && b < f.halfLength - 2e-4 }
            let c = T(f.centre)
            if let k = groups.firstIndex(where: { $0.hole == f.hole && abs($0.radius - f.radius) < 1e-6 && $0.thru == thru }) {
                if !groups[k].centres.contains(where: { simd_length($0 - c) < 1e-5 }) { groups[k].centres.append(c) }
                if !groups[k].ids.contains(f.id) { groups[k].ids.append(f.id) }
            } else { groups.append(Group(hole: f.hole, radius: f.radius, thru: thru, centres: [c], ids: [f.id])) }
        }
        // in a column 12 mm right of the top view, top to bottom in the order of the features they point at (a leader from each,
        // its arrow on the feature's edge, aimed at its centre), one row each: 7 mm, 13 with a position frame under it
        let colX = top.hi.x + 0.012
        var rowY = top.hi.y
        for g in groups.sorted(by: { ($0.centres.map(\.y).max() ?? 0) > ($1.centres.map(\.y).max() ?? 0) }) {
            // the member nearest the column
            let c = g.centres.max { $0.x < $1.x }!
            var text = (g.centres.count > 1 ? "\(g.centres.count)X " : "") + "Ø" + Self.mm(2 * g.radius)
            if g.hole { text += g.thru ? " THRU" : "" }
            let frame = (gdt && g.hole) ? ["⌖", "Ø0.2 Ⓜ", "A", "B", "C"] : []
            let elbow = SIMD2(colX, rowY)
            let toward = simd_normalize(elbow - c)
            dims.append(Dim(kind: .callout, view: "top", a: c + toward * g.radius, text: text, dir: toward, frame: frame, elbow: elbow, driver: .diameter(g.ids)))
            rowY -= frame.isEmpty ? 0.007 : 0.013
        }
        // ---- fillets: a Round-blended cylinder standing on a base: R = k / (1 - sqrt(1/2)), on its right in the front view
        func F(_ p: SIMD3<Double>) -> SIMD2<Double> { SIMD2(simd_dot(p - front.plane.origin, front.plane.u), simd_dot(p - front.plane.origin, front.plane.v)) }
        var smoothNoted = false
        for p in doc.parts where !p.hidden && p.op == "add" && p.blend > 0 {
            guard p.style == "round" else {
                if !smoothNoted { notes.append("BLENDS NOT SET TO ROUND ARE NOT TRUE RADII (SET THE BLEND STYLE TO ROUND FOR A MACHINABLE R)."); smoothNoted = true }
                continue
            }
            var one = SceneDoc(); one.parts = [p]
            guard p.type == "cylinder", let f = Drawing.roundFeatures(one).first, abs(f.axis.y) > 0.999 else { continue }
            let R = p.blend / (1 - 0.5.squareRoot())
            // the base's top under the fillet's foot: going down at the foot's radius, the first material
            let foot = f.centre + SIMD3(f.radius + R + 1e-4, 0, 0)
            let N = 600, y0 = f.centre.y + f.halfLength, y1 = f.centre.y - f.halfLength - 0.05
            let pts = (0..<N).map { SIMD3<Float>(SIMD3(foot.x, y0 + (y1 - y0) * Double($0) / Double(N - 1), foot.z)) }
            let dv = r.sdfProbe(pts)
            guard let k = dv.firstIndex(where: { $0 < 0 }) else { continue }
            let yb = Double(pts[k].y)
            let centre = F(SIMD3(f.centre.x + f.radius + R, yb + R, f.centre.z))
            let tip = centre + SIMD2(-0.7071, -0.7071) * R
            dims.append(Dim(kind: .callout, view: "front", a: tip, text: "R" + Self.mm(R), dir: SIMD2(0.7071, 0.7071), driver: .filletR(p.id)))
        }
        // ---- a rounded box's edges: R (its own round), once, TYP, on the top view's top-left corner
        if let b = doc.parts.first(where: { !$0.hidden && $0.op == "add" && $0.type == "box" && $0.round > 1e-6 && $0.rot == [0, 0, 0] }) {
            let x0 = b.pos[0] - b.size[0], z0 = b.pos[2] - b.size[2]
            let corner = T(SIMD3(x0 + b.round, 0, z0 + b.round))
            if abs(corner.x - b.round - top.lo.x) < 5e-4 {
                let tip = corner + SIMD2(-0.7071, 0.7071) * b.round
                dims.append(Dim(kind: .callout, view: "top", a: tip, text: "R" + Self.mm(b.round) + " TYP", dir: SIMD2(-0.7071, 0.7071), driver: .round(b.id)))
            }
        }
        // ---- GD&T datums: A the bottom face (the front view's bottom), B the left face (the front view's left), C the front
        // face (the top view's bottom); flatness on A
        if gdt {
            datums.append(Datum(view: "front", at: SIMD2(front.lo.x + (front.hi.x - front.lo.x) * 0.3, front.lo.y), out: SIMD2(0, -1), letter: "A", frame: ["⏥", "0.1"]))
            datums.append(Datum(view: "front", at: SIMD2(front.lo.x, front.lo.y + (front.hi.y - front.lo.y) * 0.25), out: SIMD2(-1, 0), letter: "B"))
            datums.append(Datum(view: "top", at: SIMD2(top.lo.x + (top.hi.x - top.lo.x) * 0.7, top.lo.y), out: SIMD2(0, -1), letter: "C"))
        }
        // ---- rows: per view and side, the shortest nearest; the overall size (row 99) outermost
        for vname in ["front", "top", "right side"] {
            for (axis, side) in [(0, 1), (0, -1), (1, 1), (1, -1)] {
                let idx = dims.indices.filter { dims[$0].kind == .linear && dims[$0].view == vname && dims[$0].axis == axis && dims[$0].side == side }
                let sorted = idx.sorted { a, b in
                    if dims[a].row != dims[b].row { return dims[a].row < dims[b].row }
                    return simd_length(dims[a].b - dims[a].a) < simd_length(dims[b].b - dims[b].a)
                }
                for (n, i) in sorted.enumerated() { dims[i].row = n }
            }
            // the view's margins: 10 mm to the first row, 7 more a row, 5 for the last row's text; datums 12
            let mine = dims.filter { $0.view == vname && $0.kind == .linear }
            func rows(_ axis: Int, _ side: Int) -> Int { (mine.filter { $0.axis == axis && $0.side == side }.map(\.row).max() ?? -1) + 1 }
            func m(_ n: Int) -> Double { n == 0 ? 0 : 10 + 7 * Double(n - 1) + 5 }
            let dB = datums.contains { $0.view == vname && $0.out.y < 0 } ? 14.0 : 0, dL = datums.contains { $0.view == vname && $0.out.x < 0 } ? m(rows(1, -1)) + 12 : 0
            // the callout column: 12 mm out, 4 of shoulder, the longest text and frame (about 3 mm a letter, 9 a frame cell)
            let column = dims.filter { $0.view == vname && $0.elbow != nil }
            let colW = column.isEmpty ? 0 : 12 + 4 + (column.map { Double(max($0.text.count * 3, $0.frame.count * 9)) }.max() ?? 0) + 4
            margins[vname] = (top: m(rows(0, 1)), bottom: max(m(rows(0, -1)), dB), left: max(m(rows(1, -1)), dL), right: max(m(rows(1, 1)), colW))
        }
        // a datum's letter stands past the dimensions on its side
        for i in datums.indices {
            let m = margin(datums[i].view)
            let past = datums[i].out.x < 0 ? m.left : (datums[i].out.x > 0 ? m.right : (datums[i].out.y < 0 ? 0 : m.top))
            datums[i].stem = max(7, past + 2)
        }
        notes.insert(contentsOf: ["NOTES:", "1. DIMENSIONS ARE IN MILLIMETRES. THIRD-ANGLE PROJECTION.",
                                  "2. UNLESS OTHERWISE SPECIFIED: X ±0.5   X.X ±0.2   X.XX ±0.05   ANGLES ±0.5°"], at: 0)
        if gdt { notes.append("3. DATUMS A, B, C: THE BOTTOM, LEFT AND FRONT FACES. HOLE LOCATIONS ARE BASIC (BOXED).") }
    }
}

extension DrawingController {
    // the number a dimension shows (a callout's count, "2X", and its words skipped)
    static func value(of text: String) -> Double? {
        var t = text
        if let r = t.range(of: #"^\d+X\s+"#, options: .regularExpression) { t.removeSubrange(r) }
        guard let r = t.range(of: #"\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(t[r])
    }
    // Type a new value (millimetres) into dimension i: the parts it measures change, as one undo step; the drawing re-makes
    // itself from the model (the timer sees the new docVersion). Returns false for a reference (it measures, it doesn't drive).
    @discardableResult func setDimension(_ i: Int, mm valueMM: Double) -> Bool {
        guard dims.indices.contains(i), let drv = dims[i].driver, valueMM > 0, valueMM.isFinite else { return false }
        let v = valueMM / 1000
        var doc = state.doc
        func at(_ id: String) -> Int? { doc.parts.firstIndex { $0.id == id } }
        switch drv {
        case .diameter(let ids):
            for id in ids { if let k = at(id) { doc.parts[k].size[0] = v / 2; doc.parts[k].size[2] = v / 2 } }
        case .fromLeft(let ids, let edge):
            guard let k0 = ids.compactMap(at).first else { return false }
            let dx = edge + v - doc.parts[k0].pos[0]
            for id in ids { if let k = at(id) { doc.parts[k].pos[0] += dx } }
        case .fromFront(let ids, let edgeZ):
            guard let k0 = ids.compactMap(at).first else { return false }
            let dz = (edgeZ - v) - doc.parts[k0].pos[2]
            for id in ids { if let k = at(id) { doc.parts[k].pos[2] += dz } }
        case .filletR(let id):
            guard let k = at(id) else { return false }
            doc.parts[k].blend = v * (1 - 0.5.squareRoot()); doc.parts[k].style = "round"
        case .round(let id):
            guard let k = at(id) else { return false }
            doc.parts[k].round = v
        case .boxWidth(let id):
            guard let k = at(id) else { return false }
            let left = doc.parts[k].pos[0] - doc.parts[k].size[0]            // datum B stays
            doc.parts[k].size[0] = v / 2; doc.parts[k].pos[0] = left + v / 2
        case .boxDepth(let id):
            guard let k = at(id) else { return false }
            let front = doc.parts[k].pos[2] + doc.parts[k].size[2]           // datum C stays
            doc.parts[k].size[2] = v / 2; doc.parts[k].pos[2] = front - v / 2
        case .boxHeight(let id):
            guard let k = at(id) else { return false }
            let bottom = doc.parts[k].pos[1] - doc.parts[k].size[1], oldTop = doc.parts[k].pos[1] + doc.parts[k].size[1]   // datum A stays
            doc.parts[k].size[1] = v / 2; doc.parts[k].pos[1] = bottom + v / 2
            // what stood on its top rides up (or down) with it: an unturned box or cylinder whose bottom was the old top
            let dy = bottom + v - oldTop
            for j in doc.parts.indices where j != k && (doc.parts[j].type == "box" || doc.parts[j].type == "cylinder") && doc.parts[j].rot == [0, 0, 0]
                && abs(doc.parts[j].pos[1] - doc.parts[j].size[1] - oldTop) < 1e-5 { doc.parts[j].pos[1] += dy }
        case .topOf(let id, let base):
            guard let k = at(id) else { return false }
            let bottom = doc.parts[k].pos[1] - doc.parts[k].size[1]
            let half = (base + v - bottom) / 2
            guard half > 0 else { return false }
            doc.parts[k].size[1] = half; doc.parts[k].pos[1] = bottom + half
        }
        state.doc = doc
        state.commit()
        recut()
        return true
    }
}

// ------------------------------------------------------------------------------------------------ drawing them
extension DrawingCanvasNSView {
    func drawDimensions(_ ctl: DrawingController, _ g: CGContext) {
        ctl.hits = []
        guard ctl.dimensionsOn else { return }
        let ink = NSColor.black.cgColor
        func view(_ n: String) -> DrawingController.View? { ctl.views.first { $0.note == n } }
        func arrow(_ tip: CGPoint, _ from: CGPoint) {
            let dx = tip.x - from.x, dy = tip.y - from.y, L = max(hypot(dx, dy), 1e-6)
            let u = CGVector(dx: dx / L, dy: dy / L), n = CGVector(dx: -u.dy, dy: u.dx)
            let len = 3 * ppmm, half = 0.5 * ppmm
            g.beginPath(); g.move(to: tip)
            g.addLine(to: CGPoint(x: tip.x - u.dx * len + n.dx * half, y: tip.y - u.dy * len + n.dy * half))
            g.addLine(to: CGPoint(x: tip.x - u.dx * len - n.dx * half, y: tip.y - u.dy * len - n.dy * half))
            g.closePath(); g.fillPath()
        }
        let font = 3.5 * ppmm * 1.4
        func textBox(_ s: String) -> CGSize {
            NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: min(max(font, 6), 60), weight: .regular)]).size()
        }
        // text centred at p on a white ground (the break in the dimension line); a box round it when basic; where it is
        @discardableResult func dimText(_ s: String, at p: CGPoint, boxed: Bool) -> CGRect {
            let sz = textBox(s), r = CGRect(x: p.x - sz.width / 2 - 2, y: p.y - sz.height / 2, width: sz.width + 4, height: sz.height)
            g.setFillColor(NSColor.white.cgColor); g.fill(r)
            label(s, at: p, size: font, weight: .regular)
            if boxed { g.setStrokeColor(ink); g.setLineWidth(thin); g.stroke(r.insetBy(dx: -1, dy: -1)) }
            return r
        }
        // a feature control frame: cells side by side, under (left-aligned at) p
        func fcf(_ cells: [String], at p: CGPoint) {
            var x = p.x
            let h = textBox("Ø").height + 4
            g.setStrokeColor(ink); g.setLineWidth(thin)
            for c in cells {
                let w = textBox(c).width + 8
                let r = CGRect(x: x, y: p.y - h, width: w, height: h)
                g.stroke(r)
                label(c, at: CGPoint(x: r.midX, y: r.midY), size: font, weight: .regular)
                x += w
            }
        }
        g.setFillColor(ink); g.setStrokeColor(ink); g.setLineDash(phase: 0, lengths: []); g.setLineCap(.butt)
        for (i, d) in ctl.dims.enumerated() {
            guard let v = view(d.view) else { continue }
            func P(_ q: SIMD2<Double>) -> CGPoint { S(q * 1000 + v.offset) }
            switch d.kind {
            case .linear:
                let off = (10 + 7 * Double(d.row)) / 1000              // metres out from the view's edge
                g.setLineWidth(thin)
                if d.axis == 0 {
                    let yLine = d.side > 0 ? v.hi.y + off : v.lo.y - off
                    let s = Double(d.side)
                    let a1 = SIMD2(d.a.x, d.a.y + s * d.gapA), b1 = SIMD2(d.b.x, d.b.y + s * d.gapB)
                    g.strokeLineSegments(between: [P(a1), P(SIMD2(d.a.x, yLine + s * 0.002)), P(b1), P(SIMD2(d.b.x, yLine + s * 0.002))])
                    let pa = P(SIMD2(d.a.x, yLine)), pb = P(SIMD2(d.b.x, yLine))
                    g.strokeLineSegments(between: [pa, pb]); arrow(pa, pb); arrow(pb, pa)
                    let r = dimText(d.text, at: CGPoint(x: (pa.x + pb.x) / 2, y: pa.y), boxed: d.basic)
                    if d.driver != nil { ctl.hits.append((i, r)) }
                } else {
                    let xLine = d.side > 0 ? v.hi.x + off : v.lo.x - off
                    let s = Double(d.side)
                    let a1 = SIMD2(d.a.x + s * d.gapA, d.a.y), b1 = SIMD2(d.b.x + s * d.gapB, d.b.y)
                    g.strokeLineSegments(between: [P(a1), P(SIMD2(xLine + s * 0.002, d.a.y)), P(b1), P(SIMD2(xLine + s * 0.002, d.b.y))])
                    let pa = P(SIMD2(xLine, d.a.y)), pb = P(SIMD2(xLine, d.b.y))
                    g.strokeLineSegments(between: [pa, pb]); arrow(pa, pb); arrow(pb, pa)
                    let r = dimText(d.text, at: CGPoint(x: pa.x, y: (pa.y + pb.y) / 2), boxed: d.basic)
                    if d.driver != nil { ctl.hits.append((i, r)) }
                }
            case .callout:
                // leader: from the tip to the elbow (its column, or 8 mm out along dir), then a 4 mm shoulder level, the text after it
                let tip = P(d.a), elbow = P(d.elbow ?? (d.a + d.dir * 0.008))
                let right = d.dir.x >= 0
                let shoulder = CGPoint(x: elbow.x + (right ? 4 : -4) * ppmm, y: elbow.y)
                g.setLineWidth(thin)
                g.strokeLineSegments(between: [tip, elbow, elbow, shoulder])
                arrow(tip, elbow)
                let sz = textBox(d.text)
                let tc = CGPoint(x: shoulder.x + (right ? 1 : -1) * (sz.width / 2 + 1 * ppmm), y: shoulder.y)
                let r = dimText(d.text, at: tc, boxed: false)
                if d.driver != nil { ctl.hits.append((i, r)) }
                if !d.frame.isEmpty { fcf(d.frame, at: CGPoint(x: tc.x - sz.width / 2, y: tc.y - sz.height / 2 - 1)) }
            }
        }
        // datum feature symbols: a filled triangle on the face, a short stem out, a box with the letter
        for dt in ctl.datums {
            guard let v = view(dt.view) else { continue }
            func P(_ q: SIMD2<Double>) -> CGPoint { S(q * 1000 + v.offset) }
            let base = P(dt.at), out = CGVector(dx: dt.out.x, dy: dt.out.y), nrm = CGVector(dx: -out.dy, dy: out.dx)
            let h = 2.5 * ppmm, w = 1.6 * ppmm
            g.setFillColor(ink)
            g.beginPath(); g.move(to: CGPoint(x: base.x + nrm.dx * w, y: base.y + nrm.dy * w)); g.addLine(to: CGPoint(x: base.x - nrm.dx * w, y: base.y - nrm.dy * w))
            g.addLine(to: CGPoint(x: base.x + out.dx * h, y: base.y + out.dy * h)); g.closePath(); g.fillPath()
            let stemEnd = CGPoint(x: base.x + out.dx * CGFloat(dt.stem) * ppmm, y: base.y + out.dy * CGFloat(dt.stem) * ppmm)
            g.setStrokeColor(ink); g.setLineWidth(thin); g.strokeLineSegments(between: [base, stemEnd])
            let sz = textBox(dt.letter), side = max(sz.width, sz.height) + 4
            let box = CGRect(x: stemEnd.x - side / 2 + out.dx * side / 2, y: stemEnd.y - side / 2 + out.dy * side / 2, width: side, height: side)
            g.setFillColor(NSColor.white.cgColor); g.fill(box); g.stroke(box)
            label(dt.letter, at: CGPoint(x: box.midX, y: box.midY), size: font, weight: .semibold)
            if !dt.frame.isEmpty { fcf(dt.frame, at: CGPoint(x: box.maxX + 3 * ppmm, y: box.maxY)) }
        }
        // the notes, bottom left, 2.5 mm lettering
        let b = ctl.sheetBounds
        var y = CGFloat(b.minY) + 12 + CGFloat(ctl.notes.count) * 4.5
        for (i, n) in ctl.notes.enumerated() {
            let p = S(SIMD2(Double(b.minX) + 14, Double(y)))
            let a = NSAttributedString(string: n, attributes: [.font: NSFont.systemFont(ofSize: min(max(2.5 * ppmm * 1.4, 6), 40), weight: i == 0 ? .semibold : .regular), .foregroundColor: NSColor.black])
            a.draw(at: CGPoint(x: p.x, y: p.y - a.size().height / 2))
            y -= 4.5
        }
    }
}
