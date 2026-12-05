// Chimera Modeler (macOS): the material library in the inspector. A part either keeps its own flat material or points at
// a library material (shared: edit it once, every part using it changes). Library materials have a pattern (a solid
// procedural texture in the part's own frame) and up to four masked layers (another library material shown on the edges,
// in the crevices, on top, below a height, in noise patches...). Starters ship with the app; "My Materials" are the
// user's own, kept between scenes in ~/Documents/Chimera Modeler/materials.json.
import SwiftUI

// Starting points, chosen by eye (colours in sRGB): not measured values. Fixed ids, so layered ones can name their parts.
func starterMaterials() -> [MaterialDef] {
    func M(_ rough: Double, metal: Double = 0, coat: Double = 0) -> Mat { var m = Mat(); m.rough = rough; m.metal = metal; m.coat = coat; return m }
    return [
        MaterialDef("Carrara marble", "#ebe7e0", M(0.22, coat: 0.15), pattern: "marble", color2: "#5c5d63", scale: 0.4, id: "carrara"),
        MaterialDef("Nero marquina", "#1d1d20", M(0.15, coat: 0.3), pattern: "marble", color2: "#d8d4cc", scale: 0.35, id: "nero"),
        MaterialDef("Granite", "#8d8983", M(0.45), pattern: "granite", color2: "#2b2a2c", scale: 0.3, bump: 0.2, id: "granite"),
        MaterialDef("Concrete", "#9c9a95", M(0.85), pattern: "concrete", color2: "#6f6d69", scale: 0.6, bump: 0.5, id: "concrete"),
        MaterialDef("Terracotta", "#b5653f", M(0.8), pattern: "noise", color2: "#8e4a2c", scale: 0.15, contrast: 0.6, id: "terracotta"),
        MaterialDef("Oak", "#b0814f", M(0.55), pattern: "wood", color2: "#6e4627", scale: 0.6, bump: 0.4, id: "oak"),
        MaterialDef("Walnut", "#6b4a32", M(0.45, coat: 0.4), pattern: "wood", color2: "#3a2618", scale: 0.5, bump: 0.3, id: "walnut"),
        MaterialDef("Brushed steel", "#c4c5c9", M(0.3, metal: 1), pattern: "brushed", color2: "#9a9ca0", scale: 0.5, contrast: 0.6, id: "steel-brushed"),
        MaterialDef("Hammered copper", "#c8794a", M(0.22, metal: 1), pattern: "hammered", color2: "#8a4a2a", scale: 0.07, contrast: 0.35, bump: 1.2, id: "copper-hammered"),
        MaterialDef("Polished brass", "#e1c16e", M(0.12, metal: 1), id: "brass"),
        MaterialDef("Gold", "#f5c86a", M(0.15, metal: 1), id: "gold"),
        MaterialDef("Rusted iron", "#3d3b3a", M(0.4, metal: 0.85), pattern: "rust", color2: "#7d3612", scale: 0.25, bump: 0.6, id: "iron-rusted"),
        MaterialDef("Grime", "#2a2520", M(0.9), id: "grime"),
        MaterialDef("Moss", "#4f6b2a", M(0.95), pattern: "noise", color2: "#2f4518", scale: 0.05, id: "moss"),
        MaterialDef("Worn green paint", "#2c6a3c", M(0.45), layers: [
            MaterialLayer("steel-brushed", "edges", threshold: 0.25, softness: 0.1, scale: 0.03),
            MaterialLayer("grime", "cavity", threshold: 0.25, softness: 0.2, scale: 0.05)], id: "paint-worn"),
        MaterialDef("Mossy stone", "#7c7a74", M(0.8), pattern: "granite", color2: "#4a4844", scale: 0.4, contrast: 0.5, layers: [
            MaterialLayer("moss", "facing up", threshold: 0.55, softness: 0.25),
            MaterialLayer("grime", "cavity", threshold: 0.3, softness: 0.3, scale: 0.06)], id: "stone-mossy"),
        MaterialDef("Checker", "#e8e8e8", M(0.4), pattern: "checker", color2: "#222222", scale: 0.25, id: "checker"),
    ]
}

enum MyMaterials {
    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Chimera Modeler/materials.json")
    }
    static func load() -> [MaterialDef] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([MaterialDef].self, from: d)) ?? []
    }
    // keep m (and the library materials its layers use), replacing older copies with the same ids
    static func save(_ ms: [MaterialDef]) {
        var all = load()
        for m in ms { all.removeAll { $0.id == m.id }; all.append(m) }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(all).write(to: url)
    }
}

extension AppState {
    // m and every material its layers use (found in the scene, My Materials or the starters), in dependency order
    func withLayers(_ m: MaterialDef) -> [MaterialDef] {
        let pool = doc.materials + MyMaterials.load() + starterMaterials()
        var out: [MaterialDef] = [], seen = Set<String>()
        func visit(_ x: MaterialDef) {
            guard seen.insert(x.id).inserted else { return }
            for l in x.layers { if let y = pool.first(where: { $0.id == l.material }) { visit(y) } }
            out.append(x)
        }
        visit(m)
        return out
    }
    func addToLibrary(_ m: MaterialDef, assignTo partId: String?) {
        for x in withLayers(m) where !doc.materials.contains(where: { $0.id == x.id }) { doc.materials.append(x) }
        if let partId, let i = doc.parts.firstIndex(where: { $0.id == partId }) { doc.parts[i].material = m.id }
        commit()
    }
    // a new library material made from a part's own material, which the part then uses
    func shareMaterial(of partId: String) {
        guard let i = doc.parts.firstIndex(where: { $0.id == partId }) else { return }
        let p = doc.parts[i]
        let m = MaterialDef(p.name.isEmpty ? "Material" : p.name, p.color, p.mat)
        doc.materials.append(m)
        doc.parts[i].material = m.id
        commit()
    }
}

// the Material section's top: which material, where to get more, hard edge; then the editor for a library material
struct MaterialSlot: View {
    @ObservedObject var state: AppState
    let part: Part

    var body: some View {
        HStack {
            Picker("Uses", selection: Binding(get: { part.material }, set: { v in
                if let i = state.doc.parts.firstIndex(where: { $0.id == part.id }) { state.doc.parts[i].material = v; state.commit() }
            })) {
                Text("Its own").tag("")
                ForEach(state.doc.materials) { Text($0.name).tag($0.id) }
            }
            Menu("Add") {
                Section("Starters") { ForEach(starterMaterials()) { m in Button(m.name) { state.addToLibrary(m, assignTo: part.id) } } }
                let mine = MyMaterials.load()
                if !mine.isEmpty { Section("My Materials") { ForEach(mine) { m in Button(m.name) { state.addToLibrary(m, assignTo: part.id) } } } }
            }.fixedSize()
        }
        if part.material.isEmpty {
            Button("Make it a shared material") { state.shareMaterial(of: part.id) }
                .help("puts this part's material in the scene's library, so other parts can use it and get its patterns and layers")
        }
        Toggle("Hard material edge", isOn: Binding(get: { part.hardEdge }, set: { v in
            if let i = state.doc.parts.firstIndex(where: { $0.id == part.id }) { state.doc.parts[i].hardEdge = v; state.commit() }
        })).help("its material meets the others in its object in a crisp line, even where the shapes flow together")
        if !part.material.isEmpty, state.doc.materials.contains(where: { $0.id == part.material }) {
            MaterialEditor(state: state, id: part.material)
        }
    }
}

struct MaterialEditor: View {
    @ObservedObject var state: AppState
    let id: String
    @State private var colorWork: DispatchWorkItem?
    @State private var savedNote = ""

    private var index: Int? { state.doc.materials.firstIndex { $0.id == id } }
    private func mb<T>(_ kp: WritableKeyPath<MaterialDef, T>, _ fallback: T, commit: Bool = false) -> Binding<T> {
        Binding(get: { index.map { state.doc.materials[$0][keyPath: kp] } ?? fallback },
                set: { v in if let i = index { state.doc.materials[i][keyPath: kp] = v; if commit { state.commit() } } })
    }
    private func mm(_ kp: WritableKeyPath<Mat, Double>) -> Binding<Double> { mb((\MaterialDef.mat).appending(path: kp), 0) }
    private func lb<T>(_ j: Int, _ kp: WritableKeyPath<MaterialLayer, T>, _ fallback: T, commit: Bool = false) -> Binding<T> {
        Binding(get: { index.flatMap { j < state.doc.materials[$0].layers.count ? state.doc.materials[$0].layers[j][keyPath: kp] : nil } ?? fallback },
                set: { v in
                    guard let i = index, j < state.doc.materials[i].layers.count else { return }
                    state.doc.materials[i].layers[j][keyPath: kp] = v
                    if commit { state.commit() }
                })
    }
    private func color(_ kp: WritableKeyPath<MaterialDef, String>, _ label: String) -> some View {
        ColorPicker(label, selection: Binding(get: { Color(hex: mb(kp, "#808080").wrappedValue) }, set: { c in
            mb(kp, "#808080").wrappedValue = c.hex
            colorWork?.cancel()
            let w = DispatchWorkItem { state.commit() }
            colorWork = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
        }), supportsOpacity: false)
    }

    var body: some View {
        if let i = index {
            let m = state.doc.materials[i]
            let users = state.doc.parts.filter { $0.material == id }.count
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("name", text: mb(\.name, "")).onSubmit { state.commit() }
                    Text("\(users) part\(users == 1 ? "" : "s")").font(.caption).foregroundStyle(.secondary)
                        .help("every part using it changes when you edit it")
                }
                color(\.color, "Colour")
                NumberRow(label: "Roughness", value: mm(\.rough), range: 0...1, hard: 0...1, digits: 2, tip: "0 = mirror-smooth, 1 = chalky", commit: state.commit)
                NumberRow(label: "Metal", value: mm(\.metal), range: 0...1, hard: 0...1, digits: 2, commit: state.commit)
                NumberRow(label: "Glass", value: mm(\.glass), range: 0...1, hard: 0...1, digits: 2, commit: state.commit)
                if m.mat.glass > 0 { NumberRow(label: "Bend (IOR)", value: mm(\.ior), range: 1...2.5, hard: 1...3, digits: 2, commit: state.commit) }
                NumberRow(label: "Clear coat", value: mm(\.coat), range: 0...1, hard: 0...1, digits: 2, commit: state.commit)
                NumberRow(label: "Glow", value: mm(\.glow), range: 0...10, hard: 0...100, digits: 2, commit: state.commit)

                Picker("Pattern", selection: mb(\.pattern, "none", commit: true)) {
                    ForEach(materialPatterns, id: \.self) { Text($0.capitalized).tag($0) }
                }
                if m.pattern != "none" {
                    color(\.color2, "Second colour")
                    NumberRow(label: "Feature size", value: mb(\.patternScale, 0.25), range: 0.01...2, hard: 0.0001...1000, digits: 3,
                              tip: "metres: how big one vein, ring, speckle or dimple is", commit: state.commit)
                    NumberRow(label: "Contrast", value: mb(\.contrast, 1), range: 0...3, hard: 0...10, digits: 2, commit: state.commit)
                    NumberRow(label: "Bump", value: mb(\.bump, 0), range: -3...3, hard: -5...5, digits: 2, tip: "how much the pattern dents the surface", commit: state.commit)
                }

                Text("Layers").font(.callout.bold()).padding(.top, 4)
                    .help("other library materials shown where a mask says: worn edges, grime in crevices, moss on top...")
                ForEach(Array(m.layers.enumerated()), id: \.element.id) { j, l in layerRow(j, l) }
                if m.layers.count < 4 {
                    Button("Add a layer") {
                        if !state.doc.materials.contains(where: { $0.id != id }) { state.addToLibrary(starterMaterials().first { $0.id == "grime" }!, assignTo: nil) }
                        guard let i = index, let other = state.doc.materials.first(where: { $0.id != id }) else { return }
                        state.doc.materials[i].layers.append(MaterialLayer(other.id, "edges", threshold: 0.25, softness: 0.1))
                        state.commit()
                    }
                }
                HStack {
                    Button("Save to My Materials") {
                        MyMaterials.save(state.withLayers(m))
                        savedNote = "saved"
                    }.help("keeps it between scenes: it shows up under Add")
                    if !savedNote.isEmpty { Text(savedNote).font(.caption).foregroundStyle(.secondary) }
                }.padding(.top, 4)
            }
        }
    }

    @ViewBuilder private func layerRow(_ j: Int, _ l: MaterialLayer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Picker("", selection: lb(j, \.material, "", commit: true)) {
                    ForEach(state.doc.materials.filter { $0.id != id }) { Text($0.name).tag($0.id) }
                }.labelsHidden()
                Picker("", selection: lb(j, \.mask, "edges", commit: true)) {
                    ForEach(layerMasks, id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 104)
                Button {
                    guard let i = index, j < state.doc.materials[i].layers.count else { return }
                    state.doc.materials[i].layers.remove(at: j); state.commit()
                } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless).help("remove this layer")
            }
            switch l.mask {
            case "everywhere": EmptyView()
            case "facing up", "facing down":
                NumberRow(label: "Threshold", value: lb(j, \.threshold, 0.5), range: -1...1, hard: -1...1, digits: 2, tip: "1 = only surfaces facing straight that way", commit: state.commit)
            case "height":
                NumberRow(label: "Below / above", value: lb(j, \.threshold, 0.5), range: -1...5, hard: -1e4...1e4, digits: 2, tip: "the height (m) where it changes; Invert to show it below", commit: state.commit)
            default:
                NumberRow(label: "Threshold", value: lb(j, \.threshold, 0.5), range: 0...1.5, hard: -10...10, digits: 2, tip: "lower = more of the layer", commit: state.commit)
            }
            if l.mask != "everywhere" {
                NumberRow(label: "Softness", value: lb(j, \.softness, 0.1), range: 0...1, hard: 0...10, digits: 2, tip: "0 = a hard line", commit: state.commit)
            }
            if l.mask == "edges" || l.mask == "cavity" || l.mask == "noise" {
                NumberRow(label: l.mask == "noise" ? "Patch size" : "Reach", value: lb(j, \.scale, 0.02),
                          range: l.mask == "noise" ? 0.02...3 : 0.002...0.3, hard: 0.0001...100, digits: 3, tip: "metres", commit: state.commit)
            }
            HStack {
                Toggle("Invert", isOn: lb(j, \.invert, false, commit: true))
                NumberRow(label: "Amount", value: lb(j, \.amount, 1), range: 0...1, hard: 0...1, digits: 2, commit: state.commit)
            }
        }
        .padding(6).background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.08)))
    }
}
