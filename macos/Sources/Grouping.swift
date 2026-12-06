// Chimera Modeler (macOS): selecting and the CSG tree's editing (asked for 2026-12-05: "shift select multiple objects and
// group them together so that I can move them as a group"; 2026-12-06: "make sure everything is additive and subtractive
// and that things don't get messy... how many levels of depth... pull things out and move them up a level"). Shift-click
// (in the view or the list) adds to the selection or takes out; Group (⌘G) puts what is selected into a new one-piece group
// (Model.swift CSGGroup) where the first of it was: a click on any part inside then selects the group; Ungroup (⌥⌘G); Out a
// level; Into the group above; earlier / later among its siblings; drag and drop in the list. With more than one part
// selected the handles sit at their middle and move, turn and size them all together.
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
    private func setSelection(_ ids: [String]) { selLight = nil; selId = ids.first; extraSel = Array(ids.dropFirst()) }

    // ---------------------------------------------------------------- the tree's nodes
    // the outermost one-piece group a part sits in (a click on the part means that group), if any
    func closedAncestor(ofPart id: String) -> String? {
        guard let p = doc.parts.first(where: { $0.id == id }) else { return nil }
        var g = doc.groups.first { $0.id == p.parent }, found: String? = nil, n = 0
        while let x = g, n <= maxTreeDepth + 1 { if x.closed { found = x.id }; g = x.parent.isEmpty ? nil : doc.groups.first { $0.id == x.parent }; n += 1 }
        return found
    }
    // a click on a part: the part, or the one-piece group it sits in; with shift (extend) added to the selection or taken out
    func click(_ id: String, extend: Bool) {
        if let g = closedAncestor(ofPart: id) { selectGroup(g, extend: extend); return }
        let gs = selGroups
        if !extend { selGroups = []; setSelection([id]) }
        else if isSelected(id) { let rest = selection.filter { $0 != id }; setSelection(rest); selGroups = gs }
        else { setSelection(selection + [id]); selGroups = gs }
    }
    // select a group as a group (its parts come into the selection for the handles)
    func selectGroup(_ gid: String, extend: Bool) {
        let inside = doc.partsInside(gid).map { doc.parts[$0].id }
        if !extend { setSelection(inside); selGroups = [gid]; return }
        var gs = selGroups
        if gs.contains(gid) {
            gs.removeAll { $0 == gid }
            let keep = Set(gs.flatMap { g in doc.partsInside(g).map { doc.parts[$0].id } })
            setSelection(selection.filter { !inside.contains($0) || keep.contains($0) })
        } else {
            gs.append(gid)
            setSelection(selection + inside.filter { !selection.contains($0) })
        }
        selGroups = gs
    }
    // the list's way in: this very part, even inside a one-piece group
    func clickPartItself(_ id: String, extend: Bool) {
        if !extend { selGroups = []; setSelection([id]) }
        else if isSelected(id) { setSelection(selection.filter { $0 != id }) }
        else { setSelection(selection + [id]) }
    }
    func selectAllParts() { setSelection(doc.parts.filter { !$0.hidden }.map(\.id)); selGroups = [] }
    var selectedGroup: CSGGroup? { selGroups.first.flatMap { g in doc.groups.first { $0.id == g } } }
    // what is selected, as nodes of the tree: the selected groups (not inside another selected one), then the selected parts
    // not inside any of them
    var selectedNodes: [(group: Bool, id: String)] {
        let gs = selGroups.filter { g in !selGroups.contains { o in o != g && doc.groupsInside(o).contains(g) } }
        let covered = Set(gs.flatMap { g in doc.partsInside(g).map { doc.parts[$0].id } })
        return gs.map { (true, $0) } + selection.filter { !covered.contains($0) }.map { (false, $0) }
    }
    private func parentOf(_ n: (group: Bool, id: String)) -> String {
        n.group ? (doc.groups.first { $0.id == n.id }?.parent ?? "") : (doc.parts.first { $0.id == n.id }?.parent ?? "")
    }
    private func setParent(_ n: (group: Bool, id: String), _ parent: String) {
        if n.group { if let i = doc.groupIndex(n.id), n.id != parent { doc.groups[i].parent = parent } }
        else if let i = doc.parts.firstIndex(where: { $0.id == n.id }) { doc.parts[i].parent = parent }
    }
    private func uniqueGroupName(_ base: String) -> String {
        let names = Set(doc.groups.map(\.name))
        if !names.contains(base) { return base }
        var i = 2
        while names.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }
    // the first part (in the list) inside a node: where the node stands among its siblings
    private func firstIndex(_ n: (group: Bool, id: String)) -> Int {
        n.group ? (doc.partsInside(n.id).min() ?? Int.max) : (doc.parts.firstIndex { $0.id == n.id } ?? Int.max)
    }
    // a node's siblings in order (itself included)
    private func siblings(of n: (group: Bool, id: String)) -> [(group: Bool, id: String)] {
        let par = parentOf(n)
        let nodes: [(group: Bool, id: String)] = doc.groups.filter { $0.parent == par }.map { (true, $0.id) } + doc.parts.filter { $0.parent == par && !par.isEmpty }.map { (false, $0.id) }
        return nodes.filter { firstIndex($0) != Int.max }.sorted { firstIndex($0) < firstIndex($1) }
    }

    // ---------------------------------------------------------------- group, ungroup, and moving in the tree
    // Group (⌘G): a new one-piece group where the first selected thing is, holding everything selected. In CSG terms the
    // group then joins as one: a cut inside it cuts only what is inside it.
    func groupSelected() {
        let nodes = selectedNodes
        guard !nodes.isEmpty else { return }
        let par = parentOf(nodes[0])
        if !par.isEmpty && doc.depth(ofGroup: par) >= maxTreeDepth { return }
        let g = CSGGroup(name: uniqueGroupName("Group"), parent: par, closed: true)
        doc.groups.append(g)
        for n in nodes { setParent(n, g.id) }
        commit()
        selectGroup(g.id, extend: false)
    }
    // Ungroup (⌥⌘G): what was inside a group moves up into its parent and the group goes. A top-level group (an object)
    // keeps its parts (a part can't stand alone at the top) but lets its inner groups out and stops being one piece.
    func ungroupSelected() {
        var targets = selGroups
        if targets.isEmpty, let id = selId, let g = closedAncestor(ofPart: id) ?? doc.parts.first(where: { $0.id == id })?.parent { targets = [g] }
        for gid in targets {
            guard let gi = doc.groupIndex(gid) else { continue }
            let up = doc.groups[gi].parent
            if up.isEmpty {
                for k in doc.groups.indices where doc.groups[k].parent == gid { doc.groups[k].parent = "" }
                doc.groups[gi].closed = false
            } else {
                for k in doc.groups.indices where doc.groups[k].parent == gid { doc.groups[k].parent = up }
                for k in doc.parts.indices where doc.parts[k].parent == gid { doc.parts[k].parent = up }
                doc.groups.remove(at: gi)
            }
        }
        select(nil)
        commit()
    }
    // Out a level: into the parent's parent. A part taken out of a top-level group becomes an object of its own.
    func outOneLevel() {
        for n in selectedNodes {
            let par = parentOf(n)
            guard !par.isEmpty, let pg = doc.groups.first(where: { $0.id == par }) else { continue }
            if !pg.parent.isEmpty { setParent(n, pg.parent) }
            else if n.group { setParent(n, "") }
            else if let i = doc.parts.firstIndex(where: { $0.id == n.id }) {
                let g = CSGGroup(name: uniqueGroupName(doc.parts[i].name))
                doc.groups.append(g); doc.parts[i].parent = g.id
            }
        }
        commit()
    }
    // Into the group just above it (its previous sibling that is a group), as that group's last child
    func intoGroupAbove() {
        guard let n = selectedNodes.first else { return }
        let sib = siblings(of: n)
        guard let k = sib.firstIndex(where: { $0.id == n.id }), k > 0, let target = sib[..<k].last(where: { $0.group }) else { return }
        if doc.depth(ofGroup: target.id) >= maxTreeDepth { return }
        if n.group && doc.groupsInside(n.id).contains(target.id) { return }
        // its parts move to just after the target's last part, so it comes last inside the target
        let mine = n.group ? Set(doc.partsInside(n.id)) : Set(doc.parts.indices.filter { doc.parts[$0].id == n.id })
        let moving = doc.parts.indices.filter { mine.contains($0) }.map { doc.parts[$0] }
        doc.parts.removeAll { p in moving.contains { $0.id == p.id } }
        let last = doc.partsInside(target.id).max() ?? (doc.parts.count - 1)
        doc.parts.insert(contentsOf: moving, at: min(last + 1, doc.parts.count))
        setParent(n, target.id)
        commit()
    }
    // Earlier or later among its siblings (in a group the order is the CSG's order: a cut works on what comes before it)
    func moveNode(_ dir: Int) {
        guard let n = selectedNodes.first else { return }
        let sib = siblings(of: n)
        guard let k = sib.firstIndex(where: { $0.id == n.id }), k + dir >= 0, k + dir < sib.count else { return }
        let other = sib[k + dir]
        let mine = Set(n.group ? doc.partsInside(n.id) : doc.parts.indices.filter { doc.parts[$0].id == n.id })
        let moving = doc.parts.indices.filter { mine.contains($0) }.map { doc.parts[$0] }
        doc.parts.removeAll { p in moving.contains { $0.id == p.id } }
        let otherIdx = other.group ? doc.partsInside(other.id) : doc.parts.indices.filter { doc.parts[$0].id == other.id }
        let at = dir < 0 ? (otherIdx.min() ?? 0) : ((otherIdx.max() ?? (doc.parts.count - 1)) + 1)
        doc.parts.insert(contentsOf: moving, at: min(max(at, 0), doc.parts.count))
        commit()
    }
    // drag and drop in the list: a node dropped on a group goes in it (last); dropped on a part, it goes just before it
    func dropNode(_ id: String, onto target: String) {
        guard id != target else { return }
        let isGroup = doc.groups.contains { $0.id == id }
        let n = (group: isGroup, id: id)
        if let tg = doc.groups.first(where: { $0.id == target }) {
            if isGroup && (doc.groupsInside(id).contains(target)) { return }
            if doc.depth(ofGroup: tg.id) >= maxTreeDepth && isGroup { return }
            setParent(n, tg.id)
        } else if let tp = doc.parts.first(where: { $0.id == target }) {
            if isGroup && doc.groupsInside(id).contains(tp.parent) { return }
            let mine = Set(isGroup ? doc.partsInside(id) : doc.parts.indices.filter { doc.parts[$0].id == id })
            let moving = doc.parts.indices.filter { mine.contains($0) }.map { doc.parts[$0] }
            doc.parts.removeAll { p in moving.contains { $0.id == p.id } }
            let at = doc.parts.firstIndex { $0.id == target } ?? doc.parts.count
            doc.parts.insert(contentsOf: moving, at: at)
            setParent(n, tp.parent)
        }
        commit()
    }
    var selectionIsGroup: Bool { !selGroups.isEmpty }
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
    // Copies of the selected nodes: each selected group copied whole (inner groups too, new ids), each selected part copied
    // into its own group; lights on the parts come along. `asObjects`: parts copied alone become objects of their own.
    // Returns the copies' part ids and the copied top groups.
    private func copyNodes(suffix: String, asObjects: Bool) -> (parts: [Part], groups: [String]) {
        let nodes = selectedNodes
        var idMap: [String: String] = [:], newGroups: [CSGGroup] = [], tops: [String] = []
        for n in nodes where n.group {
            for gid in [n.id] + doc.groupsInside(n.id) {
                guard var g = doc.groups.first(where: { $0.id == gid }) else { continue }
                let old = g.id
                g.id = "G" + String(newId().dropFirst())
                if gid == n.id { g.name = uniqueGroupName(g.name.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression) + suffix); tops.append(g.id) }
                idMap[old] = g.id
                newGroups.append(g)
            }
        }
        for k in newGroups.indices { if let m = idMap[newGroups[k].parent] { newGroups[k].parent = m } }
        doc.groups += newGroups
        var loneGroup: String? = nil
        if asObjects && nodes.contains(where: { !$0.group }) {
            let g = CSGGroup(name: uniqueGroupName((selectedParts.first?.group ?? "Copy") + suffix))
            doc.groups.append(g); loneGroup = g.id; tops.append(g.id)
        }
        let inGroups = Set(nodes.filter { $0.group }.flatMap { n in doc.partsInside(n.id).map { doc.parts[$0].id } })
        let lone = Set(nodes.filter { !$0.group }.map(\.id))
        var copies: [Part] = []
        for p in doc.parts where inGroups.contains(p.id) || lone.contains(p.id) {
            var q = p
            q.id = newId()
            q.name = uniqueName(p.name.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression))
            if let m = idMap[p.parent] { q.parent = m } else if let lg = loneGroup, lone.contains(p.id) { q.parent = lg }
            copies.append(q)
            for lt in doc.lights where lt.part == p.id { var c = lt; c.id = newId(); c.part = q.id; doc.lights.append(c) }
        }
        doc.parts += copies
        return (copies, tops)
    }
    // duplicate everything selected: groups copied whole, beside the originals
    func duplicateSelection() {
        guard !selection.isEmpty else { return }
        let (copies, tops) = copyNodes(suffix: " copy", asObjects: false)
        applyToParts(copies, pivot: .zero, move: SIMD3(0.15, 0, 0))
        commit()
        if tops.count == 1 && selectedNodes.count == 1 && selectedNodes[0].group { selectGroup(tops[0], extend: false) }
        else { setSelection(copies.map(\.id)); selGroups = tops }
    }
}

// ------------------------------------------------------------ repetition (arrays): a grid, or a ring
// Copies of everything selected: a selected group is copied whole, parts selected on their own become an object of their
// own in each copy (so neighbours never melt into each other); lights on the parts come along. The originals stay where
// they are and count as one.
extension AppState {
    // copies of the selection moved and turned by `place(k)` for k = 1...count-1 (k = 0 is the original)
    private func repeatSelection(count: Int, place: (Int) -> (move: SIMD3<Double>, turn: simd_quatd?, pivot: SIMD3<Double>)) {
        guard !selection.isEmpty, count > 1, count * selection.count <= 2000 else { return }
        let keepGroups = selGroups, keepSel = selection
        var all = selection, groupsMade: [String] = []
        for k in 1..<count {
            let (copies, tops) = copyNodes(suffix: " \(k + 1)", asObjects: true)
            let t = place(k)
            applyToParts(copies, pivot: t.pivot, move: t.move, turn: t.turn)
            all += copies.map(\.id); groupsMade += tops
            selId = keepSel.first; extraSel = Array(keepSel.dropFirst()); selGroups = keepGroups   // copy the originals again
        }
        commit()
        setSelection(all); selGroups = keepGroups + groupsMade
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
