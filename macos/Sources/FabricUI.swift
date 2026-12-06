// Chimera Modeler (macOS): the fabric's inspector (the shape is Model.swift FabricSpec, drawn by Shaders.metal fabricDist).
// Its tiles (spacing, gap, rounded corners and edges, holes for a see-through mesh), its surface (swell, egg crate,
// ripples), a dent, and "Rest a part on it", which drops a part (a ball, say) onto the tiles' tops with the dent under it.
import SwiftUI
import simd

extension AppState {
    // a fabric part's spec, changed in place (the inspector's rows commit when you let go, as every row does)
    func editFabric(_ id: String, _ f: (inout FabricSpec) -> Void) {
        guard let i = doc.parts.firstIndex(where: { $0.id == id }), doc.parts[i].type == "fabric" else { return }
        var s = doc.parts[i].fabric ?? FabricSpec()
        f(&s)
        doc.parts[i].fabric = s
    }
    // Put a dent under another part (each part gets its own; the first dent is also where ripples spread from), then drop
    // that part onto the tiles: it comes to rest on their tops as a ball would (a sphere by its radius, anything else by
    // its half height). The sums are done in the sheet's own frame, so a moved or turned sheet works too. Resting several
    // parts: rest each once, then each again, so every ball also feels its neighbours' dents.
    func restOnFabric(_ partId: String, fabric fabricId: String) {
        guard let fi = doc.parts.firstIndex(where: { $0.id == fabricId }), let pi = doc.parts.firstIndex(where: { $0.id == partId }),
              fi != pi, doc.parts[fi].type == "fabric" else { return }
        let fab = doc.parts[fi], R = rotationXYZ(fab.rot)
        let rel = SIMD3(doc.parts[pi].pos[0] - fab.pos[0], doc.parts[pi].pos[1] - fab.pos[1], doc.parts[pi].pos[2] - fab.pos[2])
        let loc = SIMD3(R[0][0] * rel.x + R[1][0] * rel.y + R[2][0] * rel.z,          // R^T rel: into the sheet's frame
                        R[0][1] * rel.x + R[1][1] * rel.y + R[2][1] * rel.z,
                        R[0][2] * rel.x + R[1][2] * rel.y + R[2][2] * rel.z)
        var spec = fab.fabric ?? FabricSpec()
        let p = doc.parts[pi]
        let radius = p.type == "sphere" ? p.size[0] : restHeight(p.type, p.size)
        let at = [r4(loc.x), r4(loc.z)]
        // its own dent: the one it already has moves under it; else the first dent if no part has it yet; else a new one,
        // sized to the ball (a sixth of its radius deep, 1.3 radii wide)
        if spec.dentParts.count != spec.dents.count { spec.dentParts = spec.dents.indices.map { $0 < spec.dentParts.count ? spec.dentParts[$0] : "" } }
        if spec.sagPart == partId || spec.sagPart.isEmpty {
            spec.sagAt = at; spec.sagPart = partId
            if spec.sag == 0 { spec.sag = r4(radius / 6); spec.sagRadius = r4(radius * 1.3) }
        } else if let k = spec.dentParts.firstIndex(of: partId) {
            spec.dents[k][0] = at[0]; spec.dents[k][1] = at[1]
        } else if spec.dents.count < 8 {
            spec.dents.append([at[0], at[1], r4(radius / 6), r4(radius * 1.3)]); spec.dentParts.append(partId)
        }
        doc.parts[fi].fabric = spec
        let y = fabricRestHeight(spec, size: fab.size, x: at[0], z: at[1], radius: radius)
        let l = SIMD3(at[0], y, at[1])
        let w = SIMD3(R[0][0] * l.x + R[0][1] * l.y + R[0][2] * l.z, R[1][0] * l.x + R[1][1] * l.y + R[1][2] * l.z, R[2][0] * l.x + R[2][1] * l.y + R[2][2] * l.z)
        doc.parts[pi].pos = [r4(fab.pos[0] + w.x), r4(fab.pos[1] + w.y), r4(fab.pos[2] + w.z)]
        commit()
    }
}

struct FabricEditor: View {
    @ObservedObject var state: AppState
    let id: String
    private var spec: FabricSpec { state.doc.parts.first { $0.id == id }?.fabric ?? FabricSpec() }
    private func fb(_ kp: WritableKeyPath<FabricSpec, Double>) -> Binding<Double> {
        Binding(get: { spec[keyPath: kp] }, set: { v in state.editFabric(id) { $0[keyPath: kp] = v } })
    }
    private func at(_ j: Int) -> Binding<Double> {
        Binding(get: { spec.sagAt[j] }, set: { v in state.editFabric(id) { $0.sagAt[j] = v } })
    }
    private func section(_ t: String) -> some View { Text(t).font(.caption2).foregroundStyle(.secondary).padding(.top, 10) }

    var body: some View {
        let s = spec
        VStack(alignment: .leading, spacing: 6) {
            Picker("Made of", selection: Binding(get: { s.pattern }, set: { v in
                state.editFabric(id) { f in
                    f.pattern = v
                    // woven starts from the look chosen 2026-12-06: soft half-oval strands, two parts air to one part strand
                    if v == "weave" { f.bevel = max(f.bevel, 1.5); f.gap = max(f.gap, 0.667); f.lift = max(f.lift, 1.2) }
                }
                state.commit() })) {
                Text("Tiles").tag("tiles"); Text("Woven strands").tag("weave")
            }.pickerStyle(.segmented).padding(.top, 8)
            let weave = s.pattern == "weave"
            section(weave ? "STRANDS" : "TILES")
            NumberRow(label: weave ? "Strand spacing" : "Tile spacing", value: fb(\.pitch), range: 0.02...0.5, hard: 0.005...10, digits: 3,
                      tip: weave ? "from one strand to the next, in metres" : "from one tile's centre to the next, in metres", commit: state.commit)
            NumberRow(label: "Gap", value: fb(\.gap), range: 0.02...0.6, hard: 0.02...0.9, digits: 2,
                      tip: weave ? "the opening between strands, as a share of the spacing" : "the dark gap between tiles, as a share of the spacing", commit: state.commit)
            if weave {
                NumberRow(label: "Over and under", value: fb(\.lift), range: 0...3, hard: 0...6, digits: 2,
                          tip: "how far each strand rises and dips as it crosses the others, in half thicknesses: 1 and they just touch", commit: state.commit)
                NumberRow(label: "Round edges", value: fb(\.bevel), range: 0...2, hard: 0...2, digits: 2,
                          tip: "0 a flat ribbon with square edges, 1 rounded edges, 2 fully oval: curved all the way across, no edge anywhere", commit: state.commit)
            } else {
                NumberRow(label: "Round corners", value: fb(\.corner), range: 0...1, hard: 0...1, digits: 2,
                          tip: "the tiles seen from above: 0 square, 1 as round as they go", commit: state.commit)
                NumberRow(label: "Round edges", value: fb(\.bevel), range: 0...1, hard: 0...1, digits: 2,
                          tip: "0 sharp, 1 fully rounded like a pillow", commit: state.commit)
                NumberRow(label: "Holes", value: fb(\.hole), range: 0...0.85, hard: 0...0.85, digits: 2,
                          tip: "0 solid tiles; more turns each tile into a square ring: a see-through mesh", commit: state.commit)
            }
            section("SURFACE")
            Picker("Surface", selection: Binding(get: { s.wave }, set: { v in state.editFabric(id) { $0.wave = v }; state.commit() })) {
                ForEach(fabricWaves, id: \.self) { Text(fabricWaveLabel[$0] ?? $0).tag($0) }
            }
            if s.wave != "flat" {
                NumberRow(label: "Wave height", value: fb(\.amp), range: 0...0.5, hard: 0...10, digits: 3, tip: "metres, crest above the middle", commit: state.commit)
                NumberRow(label: "Wavelength", value: fb(\.length), range: 0.1...5, hard: 0.01...1000, digits: 2, tip: "metres from crest to crest", commit: state.commit)
                if s.wave != "ripples" {
                    NumberRow(label: "Direction°", value: fb(\.angle), range: 0...180, hard: -1e4...1e4, digits: 0, commit: state.commit)
                }
            }
            section("DENT (where something heavy sits)")
            NumberRow(label: "Depth", value: fb(\.sag), range: -0.3...0.3, hard: -10...10, digits: 3, tip: "metres; below 0 makes a bump", commit: state.commit)
            NumberRow(label: "Width", value: fb(\.sagRadius), range: 0.05...2, hard: 0.01...100, digits: 2, commit: state.commit)
            NumberRow(label: "At X", value: at(0), range: -3...3, hard: -1e4...1e4, digits: 3, tip: "the sheet's own X; the ripples spread from here too", commit: state.commit)
            NumberRow(label: "At Z", value: at(1), range: -3...3, hard: -1e4...1e4, digits: 3, commit: state.commit)
            Picker("Rest a part on it", selection: Binding(get: { "" }, set: { v in if !v.isEmpty { state.restOnFabric(v, fabric: id) } })) {
                Text("choose a part…").tag("")
                ForEach(state.doc.parts.filter { $0.id != id && !$0.hidden }) { Text($0.name).tag($0.id) }
            }.help("drops the part onto the tiles' tops and puts the dent and the ripples' centre under it")
            let n = (Int(((state.doc.parts.first { $0.id == id }?.size[0] ?? 1) / max(s.pitch, 1e-6)).rounded(.down)) * 2 + 1)
            let m = (Int(((state.doc.parts.first { $0.id == id }?.size[2] ?? 1) / max(s.pitch, 1e-6)).rounded(.down)) * 2 + 1)
            Text(weave ? "\(n + m) strands woven over and under, drawn as one part" : "\(n) x \(m) tiles (\((n * m).formatted())), drawn as one part")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
