// Chimera Modeler (macOS): selecting several parts and grouping them (asked for 2026-12-05: "shift select multiple objects
// and group them together so that I can move them as a group"). Shift-click (in the view or the list) adds a part to the
// selection or takes it out; Group (⌘G) gives the selected parts one `link`, so a click on any of them selects them all;
// Ungroup (⌥⌘G) takes it away. With more than one part selected the handles sit at their middle and move, turn and size
// them all together: positions about that middle, each part's own turn and size with them. A group is not an object:
// objects decide what blends with what; a group only decides what moves together.
import Foundation
import simd

private func m3(_ rows: [[Double]]) -> simd_double3x3 {
    simd_double3x3(rows: [SIMD3(rows[0][0], rows[0][1], rows[0][2]), SIMD3(rows[1][0], rows[1][1], rows[1][2]), SIMD3(rows[2][0], rows[2][1], rows[2][2])])
}
private func rowsOf3(_ m: simd_double3x3) -> [[Double]] { (0..<3).map { r in (0..<3).map { c in m[c][r] } } }

extension AppState {
    // everything selected: the main part first (the one the inspector would show), then the others
    var selection: [String] { (selId.map { [$0] } ?? []) + extraSel.filter { $0 != selId } }
    func isSelected(_ id: String) -> Bool { id == selId || extraSel.contains(id) }
    var selectedParts: [Part] { let ids = Set(selection); return doc.parts.filter { ids.contains($0.id) } }
    // the parts that move with this one: its group, or just itself
    func groupMembers(of id: String) -> [String] {
        guard let p = doc.parts.first(where: { $0.id == id }), let l = p.link else { return [id] }
        return doc.parts.filter { $0.link == l }.map(\.id)
    }
    // a click on a part selects it and its group; with shift (extend) they are added to the selection, or taken out of it
    func click(_ id: String, extend: Bool) {
        let members = groupMembers(of: id)
        var all: [String]
        if !extend { all = [id] + members.filter { $0 != id } }
        else if isSelected(id) { all = selection.filter { !members.contains($0) } }
        else { all = selection + [id] + members.filter { $0 != id && !selection.contains($0) } }
        selLight = nil
        selId = all.first
        extraSel = Array(all.dropFirst())
    }
    func selectAllParts() { let ids = doc.parts.filter { !$0.hidden }.map(\.id); selLight = nil; selId = ids.first; extraSel = Array(ids.dropFirst()) }
    func groupSelected() {
        let ids = Set(selection)
        guard ids.count > 1 else { return }
        let l = "g" + newId().dropFirst()
        for i in doc.parts.indices where ids.contains(doc.parts[i].id) { doc.parts[i].link = l }
        commit()
    }
    func ungroupSelected() {
        let ids = Set(selection)
        for i in doc.parts.indices where ids.contains(doc.parts[i].id) { doc.parts[i].link = nil }
        commit()
    }
    var selectionIsGroup: Bool { let ps = selectedParts; return ps.count > 1 && ps[0].link != nil && ps.allSatisfy { $0.link == ps[0].link } }
    // the middle of everything selected (the handles' place)
    var selectionPivot: SIMD3<Double> {
        let ps = selectedParts
        guard !ps.isEmpty else { return .zero }
        return ps.reduce(SIMD3<Double>.zero) { $0 + SIMD3($1.pos[0], $1.pos[1], $1.pos[2]) } / Double(ps.count)
    }
    // Move, turn and size the parts given (as they were when the drag began), about the pivot: each part's position is
    // turned and scaled about it and then moved; its own turn is turned with it; its size, rounding and blend scale with it.
    func applyToParts(_ start: [Part], pivot: SIMD3<Double>, move: SIMD3<Double> = .zero, turn: simd_quatd? = nil, scale: Double = 1) {
        let R = turn.map { simd_double3x3($0) }
        for p0 in start {
            guard let i = doc.parts.firstIndex(where: { $0.id == p0.id }) else { continue }
            var p = p0
            var rel = SIMD3(p0.pos[0], p0.pos[1], p0.pos[2]) - pivot
            if let R {
                rel = R * rel
                p.rot = eulerXYZ(rowsOf3(R * m3(rotationXYZ(p0.rot))))
            }
            if scale != 1 {
                rel *= scale
                p.size = p0.size.map { r4($0 * scale) }
                p.round = r4(p0.round * scale); p.blend = r4(p0.blend * scale)
            }
            let np = pivot + rel + move
            p.pos = [r4(np.x), r4(np.y), r4(np.z)]
            doc.parts[i] = p
        }
    }
    // duplicate everything selected: the copies keep their groups among themselves (a new link for each group copied)
    func duplicateSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        var newLinks: [String: String] = [:], copies: [String] = []
        for id in ids {
            guard let i = doc.parts.firstIndex(where: { $0.id == id }) else { continue }
            var q = doc.parts[i]
            q.id = newId()
            q.name = uniqueName(q.name.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression))
            q.pos[0] = r4(q.pos[0] + 0.15)
            if let l = q.link { if newLinks[l] == nil { newLinks[l] = "g" + newId().dropFirst() }; q.link = newLinks[l] }
            doc.parts.insert(q, at: i + 1)
            copies.append(q.id)
            for l in doc.lights where l.part == id {            // a fixture's lights come along, on the copy
                var c = l; c.id = newId(); c.part = q.id; doc.lights.append(c)
            }
        }
        selLight = nil; selId = copies.first; extraSel = Array(copies.dropFirst())
        commit()
    }
}

// ------------------------------------------------------------ repetition (arrays): a grid, or a ring
// Copies of everything selected, each copy its own object (so neighbours never melt into each other) and its own group
// (a click selects one copy whole); lights on the parts come along. The originals stay where they are and count as one.
extension AppState {
    // copies of the selection moved and turned by `place(k)` for k = 1...count-1 (k = 0 is the original)
    private func repeatSelection(count: Int, place: (Int) -> (move: SIMD3<Double>, turn: simd_quatd?, pivot: SIMD3<Double>)) {
        let src = selectedParts
        guard !src.isEmpty, count > 1, count * src.count <= 2000 else { return }
        var all = src.map(\.id)
        for k in 1..<count {
            var copies: [Part] = [], newLinks: [String: String] = [:], newGroups: [String: String] = [:]
            for p in src {
                var q = p
                q.id = newId()
                q.name = uniqueName(p.name.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression))
                if newGroups[p.group] == nil { newGroups[p.group] = "\(p.group.isEmpty ? "Copy" : p.group) \(k + 1)" }
                q.group = newGroups[p.group]!
                let l = p.link ?? "solo"
                if newLinks[l] == nil { newLinks[l] = "g" + newId().dropFirst() }
                q.link = src.count > 1 || p.link != nil ? newLinks[l] : nil
                copies.append(q)
                for lt in doc.lights where lt.part == p.id { var c = lt; c.id = newId(); c.part = q.id; doc.lights.append(c) }
            }
            doc.parts += copies
            let t = place(k)
            applyToParts(copies, pivot: t.pivot, move: t.move, turn: t.turn)
            all += copies.map(\.id)
        }
        selLight = nil; selId = all.first; extraSel = Array(all.dropFirst())
        commit()
    }
    // rows x cols, `dx` apart across (x) and `dz` along (z), starting from where the selection is
    func repeatGrid(rows: Int, cols: Int, dx: Double, dz: Double) {
        let c = max(1, cols)
        repeatSelection(count: max(1, rows) * c) { k in (SIMD3(Double(k % c) * dx, 0, Double(k / c) * dz), nil, .zero) }
    }
    // `count` copies in a ring around the upright line through `centre` (the view's centre), evenly round, each turned to face
    // the same way to the centre (a circle of columns, chairs round a table)
    func repeatRing(count: Int, centre: SIMD3<Double>) {
        let n = max(1, count)
        repeatSelection(count: n) { k in (.zero, simd_quatd(angle: 2 * .pi * Double(k) / Double(n), axis: SIMD3(0, 1, 0)), SIMD3(centre.x, 0, centre.z)) }
    }
}
