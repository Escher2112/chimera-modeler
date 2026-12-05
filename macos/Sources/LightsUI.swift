// Chimera Modeler (macOS): the lights in the panels. Add a point, spot or area light from the toolbox; the Lights list sits
// under the parts; a selected light gets its own inspector (temperature presets, power in watts, size, cells, beam, and
// Repeat as a grid, in metres or feet, for a ceiling of panels). Physics and GPU layout: Model.swift Light / appendLights.
import SwiftUI

let kelvinPresets: [(Double, String)] = [(0, "Custom colour"), (1900, "1900 K candle"), (2700, "2700 K warm bulb"), (3000, "3000 K halogen"),
                                          (4000, "4000 K neutral"), (5000, "5000 K noon"), (6500, "6500 K daylight"), (9000, "9000 K blue sky")]

extension AppState {
    func addLight(_ type: String) {
        var l = Light()
        l.type = type
        let t = camera.target
        let n = doc.lights.filter { $0.type == type }.count + 1
        switch type {
        // light watts, not electrical watts: real fixtures turn most of theirs into heat (a ceiling panel gives ~30 W of light)
        case "spot": l.name = "Spot \(n)"; l.pos = [r4(t.x), r4(t.y + 2.5), r4(t.z)]; l.power = 40; l.kelvin = 3000
        case "area": l.name = "Panel \(n)"; l.pos = [r4(t.x), r4(t.y + 2.6), r4(t.z)]; l.power = 30; l.kelvin = 4000; l.radius = 0
        default: l.name = "Bulb \(n)"; l.pos = [r4(t.x), r4(t.y + 1.5), r4(t.z)]; l.power = 15; l.kelvin = 2700
        }
        doc.lights.append(l)
        selId = nil
        selLight = l.id
        commit()
    }
    func deleteLight(_ id: String) { doc.lights.removeAll { $0.id == id }; if selLight == id { selLight = nil }; commit() }
    func duplicateLight(_ id: String) {
        guard let l = doc.lights.first(where: { $0.id == id }) else { return }
        var c = l; c.id = newId(); c.name = l.name + " copy"; c.pos[0] = r4(c.pos[0] + 0.5)
        doc.lights.append(c); selLight = c.id; commit()
    }
    // the light becomes a rows x columns grid of copies, centred where it was (spacing in metres along X and Z)
    func repeatLight(_ id: String, rows: Int, cols: Int, spacingX: Double, spacingZ: Double) {
        guard let i = doc.lights.firstIndex(where: { $0.id == id }), rows >= 1, cols >= 1, rows * cols <= 400 else { return }
        let l = doc.lights[i]
        var made: [Light] = []
        for r in 0..<rows { for c in 0..<cols {
            var x = l
            x.id = (r == 0 && c == 0) ? l.id : newId()
            x.name = rows * cols == 1 ? l.name : "\(l.name) \(r + 1)-\(c + 1)"
            x.pos[0] = r4(l.pos[0] + (Double(c) - Double(cols - 1) / 2) * spacingX)
            x.pos[2] = r4(l.pos[2] + (Double(r) - Double(rows - 1) / 2) * spacingZ)
            made.append(x)
        } }
        doc.lights.replaceSubrange(i...i, with: made)
        commit()
    }
}

struct LightsList: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("LIGHTS \(state.doc.lights.count)").font(.caption.bold()).foregroundStyle(.secondary)
                Spacer()
                Menu("Add") {
                    Button("Point light (a bulb)") { state.addLight("point") }
                    Button("Spotlight") { state.addLight("spot") }
                    Button("Area light (a panel)") { state.addLight("area") }
                }.fixedSize()
            }
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(state.doc.lights) { l in
                        HStack {
                            Image(systemName: l.type == "spot" ? "flashlight.on.fill" : (l.type == "area" ? "light.panel" : "lightbulb.fill"))
                                .foregroundStyle(l.hidden ? Color.secondary : Color.yellow)
                            Text(l.name).lineLimit(1)
                            Spacer()
                            Text("\(Int(l.power)) W").font(.caption).foregroundStyle(.secondary)
                            Button { if let i = state.doc.lights.firstIndex(where: { $0.id == l.id }) { state.doc.lights[i].hidden.toggle(); state.commit() } }
                                label: { Image(systemName: l.hidden ? "lightbulb.slash" : "lightbulb") }.buttonStyle(.plain).help("on / off")
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(l.id == state.selLight ? Color.accentColor.opacity(0.25) : Color.clear)
                        .contentShape(Rectangle())
                        .onTapGesture { state.selId = nil; state.selLight = l.id }
                    }
                }
            }.frame(maxHeight: 130)
        }
    }
}

struct LightInspector: View {
    @ObservedObject var state: AppState
    let id: String
    @State private var rows = 3
    @State private var cols = 4
    @State private var spacing = 3.0
    @State private var feet = true
    @State private var colorWork: DispatchWorkItem?

    private var index: Int? { state.doc.lights.firstIndex { $0.id == id } }
    private func b<T>(_ kp: WritableKeyPath<Light, T>, _ fallback: T, commit: Bool = false) -> Binding<T> {
        Binding(get: { index.map { state.doc.lights[$0][keyPath: kp] } ?? fallback },
                set: { v in if let i = index { state.doc.lights[i][keyPath: kp] = v; if commit { state.commit() } } })
    }
    private func comp(_ kp: WritableKeyPath<Light, [Double]>, _ j: Int) -> Binding<Double> {
        Binding(get: { index.map { state.doc.lights[$0][keyPath: kp][j] } ?? 0 },
                set: { v in if let i = index { state.doc.lights[i][keyPath: kp][j] = v } })
    }
    private func cell(_ j: Int) -> Binding<Double> {
        Binding(get: { Double(index.map { state.doc.lights[$0].cells[j] } ?? 1) },
                set: { v in if let i = index { state.doc.lights[i].cells[j] = max(1, min(16, Int(v.rounded()))) } })
    }
    private func section(_ t: String) -> some View { Text(t).font(.callout.bold()).padding(.top, 6) }

    var body: some View {
        if let i = index {
            let l = state.doc.lights[i]
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                    TextField("name", text: b(\.name, "")).font(.headline).onSubmit { state.commit() }
                }
                Picker("", selection: b(\.type, "point", commit: true)) {
                    Text("Point").tag("point"); Text("Spot").tag("spot"); Text("Area").tag("area")
                }.pickerStyle(.segmented).labelsHidden()
                Toggle("On", isOn: Binding(get: { !l.hidden }, set: { v in state.doc.lights[i].hidden = !v; state.commit() }))
                Toggle(l.type == "area" ? "Show the glowing panel" : "Show the glowing bulb", isOn: b(\.visible, true, commit: true))
                    .help("off: it still lights the scene, but the camera doesn't see the light itself")

                section("Colour and power")
                Picker("Colour", selection: b(\.kelvin, 0, commit: true)) {
                    ForEach(kelvinPresets, id: \.0) { Text($0.1).tag($0.0) }
                    if !kelvinPresets.contains(where: { $0.0 == l.kelvin }) { Text("\(Int(l.kelvin)) K").tag(l.kelvin) }
                }
                if l.kelvin == 0 {
                    ColorPicker("Custom", selection: Binding(get: { Color(hex: l.color) }, set: { c in
                        state.doc.lights[i].color = c.hex
                        colorWork?.cancel()
                        let w = DispatchWorkItem { state.commit() }
                        colorWork = w
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
                    }), supportsOpacity: false)
                }
                NumberRow(label: "Light (W)", value: b(\.power, 100), range: 0...300, hard: 0...1e6, digits: 1,
                          tip: "watts of LIGHT, not of electricity: a household bulb gives about 10-15, a ceiling panel about 30", commit: state.commit)

                section("Where")
                ForEach(0..<3, id: \.self) { j in
                    NumberRow(label: ["X", "Height", "Z"][j], value: comp(\.pos, j), range: -10...10, hard: -1e4...1e4, commit: state.commit)
                }
                if l.type != "point" {
                    NumberRow(label: "Tilt X", value: comp(\.rot, 0), range: -180...180, hard: -360...360, digits: 0, tip: "0 = shining straight down", commit: state.commit)
                    NumberRow(label: "Tilt Z", value: comp(\.rot, 2), range: -180...180, hard: -360...360, digits: 0, commit: state.commit)
                    NumberRow(label: "Turn", value: comp(\.rot, 1), range: -180...180, hard: -360...360, digits: 0, commit: state.commit)
                }
                Button("Move it over the view's centre") {
                    let t = state.camera.target
                    state.doc.lights[i].pos[0] = r4(t.x); state.doc.lights[i].pos[2] = r4(t.z); state.commit()
                }

                section("Shape")
                switch l.type {
                case "area":
                    NumberRow(label: "Width (m)", value: comp(\.size, 0), range: 0.05...4, hard: 0.001...1000, commit: state.commit)
                    NumberRow(label: "Depth (m)", value: comp(\.size, 1), range: 0.05...4, hard: 0.001...1000, commit: state.commit)
                    NumberRow(label: "Cells across", value: cell(0), range: 1...16, hard: 1...16, digits: 0,
                              tip: "the light is sampled cell by cell (POV-Ray's area_light grid); a fixture shows them as its grid", commit: state.commit)
                    NumberRow(label: "Cells along", value: cell(1), range: 1...16, hard: 1...16, digits: 0, commit: state.commit)
                case "spot":
                    NumberRow(label: "Beam (deg)", value: b(\.cone, 30), range: 1...89, hard: 0.5...89, digits: 0, tip: "half the beam's angle", commit: state.commit)
                    NumberRow(label: "Soft edge", value: b(\.softEdge, 8), range: 0...45, hard: 0...89, digits: 0, commit: state.commit)
                    NumberRow(label: "Bulb (m)", value: b(\.radius, 0.04), range: 0...0.3, hard: 0...100, tip: "0 = razor-sharp shadows", commit: state.commit)
                default:
                    NumberRow(label: "Bulb (m)", value: b(\.radius, 0.04), range: 0...0.3, hard: 0...100, tip: "bigger = softer shadows; 0 = razor-sharp", commit: state.commit)
                }

                section("Repeat as a grid")
                HStack {
                    Stepper("Rows \(rows)", value: $rows, in: 1...20)
                    Stepper("Columns \(cols)", value: $cols, in: 1...20)
                }
                HStack {
                    Text("Every").foregroundStyle(.secondary)
                    TextField("", value: $spacing, format: .number).frame(width: 60)
                    Picker("", selection: $feet) { Text("feet").tag(true); Text("metres").tag(false) }.labelsHidden().frame(width: 90)
                }
                Button("Make \(rows * cols) lights") {
                    let s = feet ? spacing * 0.3048 : spacing
                    state.repeatLight(id, rows: rows, cols: cols, spacingX: s, spacingZ: s)
                }.disabled(rows * cols < 2 || spacing <= 0)

                HStack {
                    Button("Duplicate") { state.duplicateLight(id) }
                    Spacer()
                    Button("Delete", role: .destructive) { state.deleteLight(id) }
                }.padding(.top, 8)
            }
        }
    }
}
