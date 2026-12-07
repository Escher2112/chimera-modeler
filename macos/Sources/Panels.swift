// Chimera Modeler (macOS): the panels. Tools on the left, the inspector and the parts list on the right, the status line.
import AppKit
import SwiftUI

extension Color {
    init(hex: String) {
        let n = Int(hex.dropFirst(), radix: 16) ?? 0x808080
        self.init(.sRGB, red: Double((n >> 16) & 255) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
    }
    var hex: String {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .gray
        let v = { (x: CGFloat) in Int((max(0, min(1, x)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", v(c.redComponent), v(c.greenComponent), v(c.blueComponent))
    }
}
private let axisTint: [Color] = [Color(hex: "#ff8c1a"), Color(hex: "#eeeeee"), Color(hex: "#3d8bff")]

struct ContentView: View {
    @ObservedObject var state: AppState
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let _ = Perf.shared.count("ui")
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                // while sketching, the sketcher takes the tools' and the inspector's place; the 3D view (kept alive, the
                // same view) shows beside it or folds away
                if let sk = state.sketcher { SketchEditorView(ctl: sk); Divider() }
                else if let dw = state.drawing { DrawingWorkspace(ctl: dw); Divider() }   // DrawingView.swift: the sheet, then the 3D view and the inspector
                else { Toolbox(state: state).frame(width: 82); Divider() }
                ZStack(alignment: .bottomLeading) {
                    ViewportView(state: state)
                    DeviationLegend(state: state).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    if state.sketcher == nil {
                        Text("drag a shape to move it · shift-click: select more · option-drag: along the floor · drag empty space or two fingers to orbit · shift: pan · pinch: zoom")
                            .font(.caption2).foregroundStyle(.secondary).padding(8).allowsHitTesting(false)
                    }
                }
                .frame(width: state.sketcher != nil ? (state.sketcher!.show3D ? 380 : 0) : (state.drawing != nil ? 380 : nil))
                if state.sketcher == nil { Divider(); Inspector(state: state).frame(width: 320) }
            }
            Divider()
            StatusLine(state: state)
        }
        .toolbar {
            ToolbarItemGroup {
                Picker("Handles", selection: $state.gizmoMode) {
                    Text("Move").tag(GizmoMode.move); Text("Rotate").tag(GizmoMode.rotate); Text("Size").tag(GizmoMode.size)
                }.pickerStyle(.segmented).help("W · E · R")
                Toggle("Local", isOn: $state.localAxes).help("handles along the part's own axes (Q)")
                Toggle("Snap", isOn: $state.snap).help("0.05 steps, 15° turns (S)")
                Button { state.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!state.canUndo).help("Undo ⌘Z")
                Button { state.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!state.canRedo).help("Redo ⇧⌘Z")
                Toggle(isOn: Binding(get: { state.renderMode == .path }, set: { state.renderMode = $0 ? .path : .studio })) {
                    Label("Render", systemImage: "sparkles")
                }.help("path-traced render: light bounces, soft shadows, reflections, glass, caustics; refines while nothing moves (P)")
                Button { state.exportPNG() } label: { Image(systemName: "camera") }.help("Export the picture as a PNG")
                Button { state.toggleDrawing() } label: { Label("Drawing", systemImage: "doc.plaintext") }
                    .help("The drawing: the model's sections laid out as a US drawing, live as you edit (⇧⌘D)")
                Menu {
                    Toggle("Rule of thirds (G)", isOn: $state.guides.thirds)
                    Toggle("Golden ratio", isOn: $state.guides.golden)
                    Toggle("Diagonals", isOn: $state.guides.diagonals)
                    Toggle("Centre", isOn: $state.guides.centre)
                    Divider()
                    Toggle("Horizon (eye level)", isOn: $state.guides.horizon)
                    Toggle("Vanishing points", isOn: $state.guides.vanishing)
                    Divider()
                    Toggle("Desktop: menu bar, Dock, icons", isOn: $state.guides.wallpaper)
                    Divider()
                    Button("All off") { state.guides = AppState.Guides() }
                } label: { Image(systemName: "squareshape.split.3x3") }
                    .help("Photographer's guides over the view: thirds, golden ratio, horizon, vanishing points (never in the picture you export)")
            }
        }
        .sheet(isPresented: $state.showArchitecture) { ArchitectureView(state: state) }
        .sheet(isPresented: $state.showFixtures) { FixtureView(state: state) }
        .sheet(isPresented: $state.showSpaceMouse) { SpaceMouseView(state: state, sm: SpaceMouse.shared) }
        .onAppear {                                       // for screenshots of the designer and the SpaceMouse panel
            if CommandLine.arguments.contains("--show-architecture") { state.showArchitecture = true }
            if CommandLine.arguments.contains("--show-spacemouse") { state.showSpaceMouse = true }
            if CommandLine.arguments.contains("--show-desktops") { openWindow(id: "desktops") }
            // Tour.swift. Every value follows its own flag: AppKit takes a loose word on the command line for a file to open,
            // and then SwiftUI opens no window at all (2026-12-06: "--tour a.json b.mp4" never got a window)
            if let i = CommandLine.arguments.firstIndex(of: "--tour"), i + 1 < CommandLine.arguments.count,
               let o = CommandLine.arguments.firstIndex(of: "--tour-out"), o + 1 < CommandLine.arguments.count {
                let a = CommandLine.arguments
                setvbuf(stdout, nil, _IOLBF, 0)              // a log file sees each line as it comes
                if let t = TourRecorder(state: state, script: URL(fileURLWithPath: a[i + 1]), out: URL(fileURLWithPath: a[o + 1])) { print("tour: starting"); t.start() }
                else { print("tour: couldn't read \(a[i + 1])"); NSApp.terminate(nil) }
            }
            let args = CommandLine.arguments            // the UI monkey (UIMonkey.swift): works N real controls at random
            if let i = args.firstIndex(of: "--ui-monkey") { UIMonkey.start(state: state, actions: i + 1 < args.count ? Int(args[i + 1]) ?? 300 : 300) }
            // --open scene.json (autosave off: the user's own scene is never touched), --select NAME (a group, or a part, by
            // name), --window-snapshot out.png (after 4 s the app draws its own window into a picture and quits): for checking
            // the panels by eye without touching anything else on screen
            if let i = args.firstIndex(of: "--open"), i + 1 < args.count, let d = try? Data(contentsOf: URL(fileURLWithPath: args[i + 1])),
               let doc = try? JSONDecoder().decode(SceneDoc.self, from: d) {
                state.autosaveOff = true
                state.load(doc, url: nil)
                if let j = args.firstIndex(of: "--sketch"), j + 1 < args.count, let p = state.doc.parts.first(where: { $0.name == args[j + 1] }) {
                    state.openSketch(p.id)
                }
                if let j = args.firstIndex(of: "--select"), j + 1 < args.count {
                    let n = args[j + 1]
                    if let g = state.doc.groups.first(where: { $0.name == n }) { state.selectGroup(g.id, extend: false) }
                    else if let p = state.doc.parts.first(where: { $0.name == n }) { state.clickPartItself(p.id, extend: false) }
                }
            }
            if let i = args.firstIndex(of: "--window-snapshot"), i + 1 < args.count {
                let out = args[i + 1]
                NSApp.appearance = NSAppearance(named: .aqua)   // drawn light: a picture of the views has a white ground
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    // the window's views drawn into a picture by the app itself: nothing else on screen is captured
                    // --snapshot-title T: that window (e.g. "Desktop Backgrounds"), else the first one showing
                    let want = args.firstIndex(of: "--snapshot-title").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
                    let shown = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }
                    if let w = shown.first(where: { want != nil && $0.title == want }) ?? shown.first, let v = w.contentView,
                       let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
        .navigationTitle((state.fileURL?.deletingPathExtension().lastPathComponent ?? (state.doc.name.isEmpty ? "untitled" : state.doc.name)) + (state.dirty ? " •" : ""))
    }
}

struct Toolbox: View {
    @ObservedObject var state: AppState
    private let icons: [String: String] = ["sphere": "circle", "box": "square", "cylinder": "cylinder", "capsule": "capsule.portrait",
                                           "torus": "circle.circle", "cone": "triangle", "ellipsoid": "oval"]
    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Text("ADD").font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
                ForEach(Array(primitiveTypes.enumerated()), id: \.offset) { i, t in
                    Button { state.addPart(t) } label: {
                        VStack(spacing: 2) {
                            Image(systemName: icons[t] ?? "questionmark").font(.system(size: 18))
                            Text(typeInfo[t]!.label).font(.caption2)
                        }.frame(width: 64, height: 44)
                    }.buttonStyle(.bordered).help("\(typeInfo[t]!.label) (\(i + 1))")
                }
                Button { state.importMesh() } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "figure.stand").font(.system(size: 18))
                        Text("Mesh…").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("Import a mesh: STL, OBJ, PLY or GLB (⌘I). It becomes a part you can cut, blend and paint.")
                Button { state.addPlantDialog() } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "leaf").font(.system(size: 18))
                        Text("Plant…").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("Grow a plant from an L-system: palm, flowering bush, fern, reeds (⇧⌘G)")
                Menu {
                    Button("Point light (a bulb)") { state.addLight("point") }
                    Button("Spotlight") { state.addLight("spot") }
                    Button("Area light (a panel)") { state.addLight("area") }
                    Divider()
                    Button("Light fixture… (panel, can, pendant, sconce, chandelier)") { state.showFixtures = true }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "lightbulb").font(.system(size: 18))
                        Text("Light").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 76, height: 52)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
                    .help("Add a light: a bulb, a spotlight or a glowing panel. They show in the Lights list under the parts.")
                Button { state.showArchitecture = true } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "building.columns").font(.system(size: 18))
                        Text("Column…").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("Design a column, a vase or a balustrade and add it (⇧⌘A)")
                Button { state.select(nil); state.addPart("terrain") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "mountain.2").font(.system(size: 18))
                        Text("Terrain").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("Mountains, hills or dunes: noise shaped, then eroded by rain and weathering, painted by slope and height")
                Button { state.select(nil); state.addPart("forest") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "tree").font(.system(size: 18))
                        Text("Forest").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("A field of trees (on the floor; on a terrain, use its Plant a forest button)")
                Menu {
                    Button("On the floor (extrude up)") { state.newSketch("extrude", plane: "floor") }
                    Button("Facing front") { state.newSketch("extrude", plane: "front") }
                    Button("From the side") { state.newSketch("extrude", plane: "side") }
                    Button("On a face… (click one)") { state.pickingFace = true; state.status = "Click the face to sketch on" }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "pencil.and.ruler").font(.system(size: 18))
                        Text("Sketch").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.menuStyle(.borderlessButton).frame(width: 70).help("Draw a 2D sketch and extrude it: on the floor, facing front, from the side, or on any face of a part")
                Button { state.newSketch("sweep") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 18))
                        Text("Sweep").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("A profile run along a path: pipes, rails, mouldings, frames, gaskets")
                Button { state.newSketch("loft") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "cone").font(.system(size: 18))
                        Text("Loft").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("A solid blending one shape into another: square to round, ducts, transitions")
                Button { state.newSketch("revolve") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "rotate.3d.fill").font(.system(size: 18))
                        Text("Sketch turn").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("Draw a half profile and spin it round: vases, shafts, knobs")
                Button { state.addPart("extrude") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "square.stack.3d.forward.dottedline").font(.system(size: 18))
                        Text("Extrude").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("A 2D profile you draw, pushed out to a depth, with rounded edges")
                Button { state.addPart("revolve") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "rotate.3d").font(.system(size: 18))
                        Text("Revolve").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("A 2D profile you draw, spun round its axis: vases, bowls, bases, beads")
                Button { state.select(nil); state.addPart("fabric") } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "square.grid.3x3.fill").font(.system(size: 18))
                        Text("Fabric").font(.caption2)
                    }.frame(width: 64, height: 44)
                }.buttonStyle(.bordered).help("A sheet of soft metal tiles on a wave surface: thousands of tiles, drawn as one part")
                Text("NEW PARTS").font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
                ForEach(partOps, id: \.self) { op in
                    Button { state.newOp = op } label: {
                        VStack(spacing: 0) { Text(opInfo[op]!.sym).font(.system(size: 15, weight: .bold)); Text(opInfo[op]!.label).font(.caption2) }
                            .frame(width: 64, height: 36)
                    }
                    .buttonStyle(.bordered).tint(state.newOp == op ? .accentColor : nil)
                    .help("new parts \(opInfo[op]!.tip)")
                }
            }.frame(maxWidth: .infinity)
        }
    }
}

// a label, a slider and a number box. Live while you drag; one undo step when you let go or press return.
struct NumberRow: View {
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var hard: ClosedRange<Double> = -1e6...1e6
    var digits = 3
    var tip = ""
    var commit: () -> Void
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading).help(tip)
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = $0 }), in: range,
                   onEditingChanged: { if !$0 { commit() } })
            TextField("", value: Binding(get: { value }, set: { value = min(max($0, hard.lowerBound), hard.upperBound) }),
                      format: .number.precision(.fractionLength(0...digits)))
                .frame(width: 60).multilineTextAlignment(.trailing).onSubmit(commit)
        }
    }
}

struct Inspector: View {
    @ObservedObject var state: AppState
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if let lid = state.selLight, state.doc.lights.contains(where: { $0.id == lid }) { LightInspector(state: state, id: lid) }
                    else if state.selGroups.count == 1, let g = state.selGroups.first { GroupInspector(state: state, id: g) }
                    else if state.selection.count > 1 { SelectionInspector(state: state) }
                    else if let p = state.selectedPart { PartInspector(state: state, id: p.id) } else { SceneInspector(state: state) }
                }.padding(10)
            }.frame(maxHeight: .infinity)
            Divider()
            Outliner(state: state).frame(height: 240)
            Divider()
            LightsList(state: state).padding(.horizontal, 8).padding(.vertical, 4)
        }
    }
}

struct PartInspector: View {
    @ObservedObject var state: AppState
    let id: String
    @State private var colorWork: DispatchWorkItem?

    private func pb<T>(_ kp: WritableKeyPath<Part, T>, _ fallback: T) -> Binding<T> {
        Binding(get: { state.doc.parts.first { $0.id == id }?[keyPath: kp] ?? fallback },
                set: { v in if let i = state.doc.parts.firstIndex(where: { $0.id == id }) { state.doc.parts[i][keyPath: kp] = v } })
    }
    private func comp(_ kp: WritableKeyPath<Part, [Double]>, _ j: Int, factor: Double = 1) -> Binding<Double> {
        Binding(get: { (state.doc.parts.first { $0.id == id }?[keyPath: kp][j] ?? 0) * factor },
                set: { v in
                    guard let i = state.doc.parts.firstIndex(where: { $0.id == id }) else { return }
                    state.doc.parts[i][keyPath: kp][j] = max(kp == \Part.size ? 0 : -1e6, v / factor)
                    if kp == \Part.size, state.doc.parts[i].type == "sphere" {
                        let r = state.doc.parts[i].size[0]; state.doc.parts[i].size = [r, r, r]
                    }
                })
    }
    private func matB(_ kp: WritableKeyPath<Mat, Double>) -> Binding<Double> {
        Binding(get: { state.doc.parts.first { $0.id == id }?.mat[keyPath: kp] ?? 0 },
                set: { v in if let i = state.doc.parts.firstIndex(where: { $0.id == id }) { state.doc.parts[i].mat[keyPath: kp] = v } })
    }

    var body: some View {
        if let p = state.doc.parts.first(where: { $0.id == id }) {
            HStack {
                Text(opInfo[p.op]!.sym).font(.title3.bold())
                TextField("name", text: pb(\.name, "")).font(.headline).onSubmit { state.commit() }
            }
            Picker("", selection: Binding(get: { p.op }, set: { v in pb(\.op, "add").wrappedValue = v; state.commit() })) {
                ForEach(partOps, id: \.self) { Text(opInfo[$0]!.label).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if p.type == "mesh" {
                MeshInfoView(state: state, part: p)
            } else if p.type == "fabric" {
                Text("Fabric: a sheet of tiles riding a wave surface").font(.callout)
            } else if p.type == "terrain" {
                Text("Terrain: noise shaped, then rained on and weathered").font(.callout)
                TerrainControls(state: state, id: p.id)
            } else if p.type == "forest" {
                Text("Forest: trees where the ground lets them grow").font(.callout)
                ForestControls(state: state, id: p.id)
            } else if p.type == "sweep" || p.type == "loft" {
                Text(p.type == "sweep" ? "Sweep: a profile run along a path" : "Loft: one shape blending into another").font(.callout)
                Button { state.openSketch(p.id) } label: { Label(p.type == "sweep" ? "Edit the profile and path" : "Edit the two shapes", systemImage: "pencil.and.ruler") }
                    .buttonStyle(.borderedProminent)
            } else if p.type == "extrude" || p.type == "revolve" {
                Text(p.type == "extrude" ? "Extrude: a 2D sketch pushed out to its depth" : "Revolve: a 2D sketch spun round its axis").font(.callout)
                Button { state.openSketch(p.id) } label: { Label("Edit the sketch", systemImage: "pencil.and.ruler") }
                    .buttonStyle(.borderedProminent).help("the sketcher: draw, constrain and dimension it in 2D (K)")
                if p.sketch == nil { ProfileEditor(state: state, id: p.id) }
            } else {
                Picker("Shape", selection: Binding(get: { p.type }, set: { state.setType($0) })) {
                    ForEach(primitiveTypes, id: \.self) { Text(typeInfo[$0]!.label).tag($0) }
                }
            }
            HStack {
                Picker("In group", selection: Binding(get: { p.parent }, set: { state.setParent($0) })) {
                    ForEach(state.groupChoices, id: \.id) { Text($0.path).tag($0.id) }
                }
                Button("Separate") { state.separateSelected() }
                    .help("make this its own object: it can touch others but never blends or melts into them")
            }.help("a part blends and cuts only within its group; groups join their parents as one (see the tree below)")
            NumberRow(label: p.op == "paint" ? "Softness" : "Blend", value: pb(\.blend, 0), range: 0...0.5, hard: 0...100,
                      tip: "how far the surface flows into what is above it", commit: state.commit)
            if p.op != "paint" {
                Picker("Blend style", selection: Binding(get: { p.style }, set: { v in pb(\.style, "smooth").wrappedValue = v; state.commit() })) {
                    ForEach(blendStyles, id: \.self) { Text(styleLabel[$0]!).tag($0) }
                }
            }
            ColorPicker("Colour", selection: Binding(get: { Color(hex: p.color) }, set: { c in
                pb(\.color, "#808080").wrappedValue = c.hex
                colorWork?.cancel()
                let w = DispatchWorkItem { state.commit() }
                colorWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: w)
            }), supportsOpacity: false)

            section("Material")
            MaterialSlot(state: state, part: p)
            if p.material.isEmpty {
            Picker("Preset", selection: Binding(get: { matPresets.first { $0.mat == p.mat && ($0.color == nil || $0.color == p.color) }?.key ?? "" },
                                                set: { if !$0.isEmpty { state.applyPreset($0) } })) {
                Text("Custom").tag("")
                ForEach(matPresets, id: \.key) { Text($0.label).tag($0.key) }
            }
            NumberRow(label: "Roughness", value: matB(\.rough), range: 0...1, hard: 0...1, digits: 2, tip: "0 = mirror-smooth, 1 = chalky", commit: state.commit)
            NumberRow(label: "Metal", value: matB(\.metal), range: 0...1, hard: 0...1, digits: 2, commit: state.commit)
            NumberRow(label: "Glass", value: matB(\.glass), range: 0...1, hard: 0...1, digits: 2, tip: "how much light goes through it", commit: state.commit)
            NumberRow(label: "Bend (IOR)", value: matB(\.ior), range: 1...2.5, hard: 1...3, digits: 2, tip: "water 1.33, glass 1.5, diamond 2.42", commit: state.commit)
            NumberRow(label: "Clear coat", value: matB(\.coat), range: 0...1, hard: 0...1, digits: 2, commit: state.commit)
            NumberRow(label: "Glow", value: matB(\.glow), range: 0...10, hard: 0...100, digits: 2, commit: state.commit)
            NumberRow(label: "Ripples", value: matB(\.waves), range: 0...2, hard: 0...3, digits: 2, commit: state.commit)
            NumberRow(label: "Ripple size", value: matB(\.waveSize), range: 0.1...4, hard: 0.05...20, digits: 2, commit: state.commit)
            }

            section("Size")
            if p.type == "mesh", let v = state.meshes.volumes[p.mesh] {
                let h = v.grid.half, m = Double(h.max())
                let a = Double(h.x) == m ? 0 : (Double(h.y) == m ? 1 : 2)
                NumberRow(label: "Scale", value: Binding(get: { p.size[a] * 2 }, set: { state.setMeshScale($0) }),
                          range: 0.05...4, hard: 0.001...1000, tip: "its longest side, keeping the mesh's own proportions", commit: state.commit)
            }
            if p.type == "fabric" {
                NumberRow(label: "Width", value: comp(\.size, 0, factor: 2), range: 0.2...20, hard: 0.01...1000, digits: 2, commit: state.commit)
                NumberRow(label: "Depth", value: comp(\.size, 2, factor: 2), range: 0.2...20, hard: 0.01...1000, digits: 2, commit: state.commit)
                NumberRow(label: "Thickness", value: comp(\.size, 1, factor: 2), range: 0.002...0.06, hard: 0.0005...10, digits: 4,
                          tip: "one tile's thickness, in metres", commit: state.commit)
                FabricEditor(state: state, id: p.id)
            } else {
                ForEach(Array(typeInfo[p.type]!.fields.enumerated()), id: \.offset) { _, f in
                    NumberRow(label: f.0, value: comp(\.size, f.1, factor: f.2), range: 0.01...(2 * f.2), hard: 0...1000, commit: state.commit)
                }
            }
            if typeInfo[p.type]!.round {
                NumberRow(label: "Rounding", value: pb(\.round, 0), range: 0...0.4, hard: 0...100, commit: state.commit)
            }
            if p.type == "mesh" {
                NumberRow(label: "Grow", value: pb(\.round, 0), range: -0.05...0.05, hard: -100...100, digits: 4,
                          tip: "push the surface out (or in, below 0) by this much: thicken or thin the whole mesh", commit: state.commit)
            }

            section("Place")
            vec("Position", \.pos, digits: 3)
            vec("Rotation°", \.rot, digits: 2)
            HStack {
                Text("Mirror").font(.callout).foregroundStyle(.secondary).frame(width: 96, alignment: .leading)
                ForEach(0..<3, id: \.self) { a in
                    Toggle(["X", "Y", "Z"][a], isOn: Binding(get: { p.mirror[a] }, set: { v in
                        if let i = state.doc.parts.firstIndex(where: { $0.id == id }) { state.doc.parts[i].mirror[a] = v; state.commit() }
                    })).toggleStyle(.button).tint(axisTint[a])
                }
            }
            RepeatControls(state: state)
            HStack {
                Button("Duplicate") { state.duplicate() }.help("⌘D")
                Button(p.hidden ? "Show" : "Hide") { state.toggleHidden(id) }
                Button("↑") { state.moveSelected(-1) }.help("earlier in the list ([)")
                Button("↓") { state.moveSelected(1) }.help("later in the list (])")
                Button("Delete", role: .destructive) { state.deleteSelected() }
            }.padding(.top, 8)
            let n = (state.doc.parts.firstIndex { $0.id == id } ?? 0) + 1
            Text("Part \(n) of \(state.doc.parts.count). \(opInfo[p.op]!.label) \(opInfo[p.op]!.tip).").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2).foregroundStyle(.secondary).padding(.top, 10)
    }
    private func vec(_ label: String, _ kp: WritableKeyPath<Part, [Double]>, digits: Int) -> some View {
        HStack(spacing: 4) {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            ForEach(0..<3, id: \.self) { j in
                TextField("", value: comp(kp, j), format: .number.precision(.fractionLength(0...digits)))
                    .multilineTextAlignment(.trailing).onSubmit { state.commit() }
                    .overlay(alignment: .bottom) { Rectangle().fill(axisTint[j]).frame(height: 2) }
            }
        }
    }
}

// several parts selected: what they are, and what can be done to all of them
struct SelectionInspector: View {
    @ObservedObject var state: AppState
    var body: some View {
        let ps = state.selectedParts
        Text("\(ps.count) parts selected").font(.headline)
        Text(state.selectionIsGroup ? "Groups selected: shift-click to add or take out." : "Shift-click a part (here or in the view) to add it or take it out.")
            .font(.caption).foregroundStyle(.secondary)
        Text("The handles move, turn and size them together, about their middle.").font(.caption).foregroundStyle(.secondary)
        HStack {
            Button("Group") { state.groupSelected() }.help("⌘G: into a new one-piece group, where the first of them was; it then joins as one")
            Button("Ungroup") { state.ungroupSelected() }.disabled(state.selGroups.isEmpty).help("⌥⌘G")
            Button("Out a level") { state.outOneLevel() }
        }.padding(.top, 6)
        HStack {
            Button("Duplicate") { state.duplicate() }.help("⌘D")
            Button("Focus") { state.focusSelected() }
            Button("Deselect") { state.select(nil) }
            Button("Delete", role: .destructive) { state.deleteSelected() }
        }
        RepeatControls(state: state)
        ForEach(ps) { p in
            Text("\(opInfo[p.op]!.sym) \(p.name)").font(.callout).foregroundStyle(.secondary)
        }.padding(.top, 4)
    }
}

// Repeat what is selected: a grid every N feet or metres, or a ring round the view's centre (Grouping.swift)
struct RepeatControls: View {
    @ObservedObject var state: AppState
    @State private var rows = 1
    @State private var cols = 4
    @State private var every = 3.0
    @State private var feet = true
    @State private var ring = 8
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("REPEAT").font(.caption2).foregroundStyle(.secondary).padding(.top, 10)
            HStack { Stepper("Rows \(rows)", value: $rows, in: 1...30); Stepper("Across \(cols)", value: $cols, in: 1...30) }
            HStack {
                Text("Every").foregroundStyle(.secondary)
                TextField("", value: $every, format: .number).frame(width: 60)
                Picker("", selection: $feet) { Text("feet").tag(true); Text("metres").tag(false) }.labelsHidden().frame(width: 90)
                Button("Make \(rows * cols)") {
                    let s = feet ? every * 0.3048 : every
                    state.repeatGrid(rows: rows, cols: cols, dx: s, dz: s)
                }.disabled(rows * cols < 2 || every <= 0)
            }.help("copies across (x) and along (z), starting from where it is; each copy its own object and group")
            HStack {
                Stepper("Ring of \(ring)", value: $ring, in: 2...60)
                Button("Make the ring") { state.repeatRing(count: ring, centre: state.camera.target) }
            }.help("copies evenly round the upright line through the view's centre (double-click a spot to centre the view there)")
        }
    }
}

struct SceneInspector: View {
    @ObservedObject var state: AppState
    private func sb<T>(_ kp: WritableKeyPath<Settings, T>) -> Binding<T> {
        Binding(get: { state.doc.settings[keyPath: kp] }, set: { state.doc.settings[keyPath: kp] = $0 })
    }
    private func toggle(_ t: String, _ kp: WritableKeyPath<Settings, Bool>) -> some View {
        Toggle(t, isOn: Binding(get: { state.doc.settings[keyPath: kp] }, set: { state.doc.settings[keyPath: kp] = $0; state.commit() }))
    }
    var body: some View {
        Text("Scene").font(.headline)
        Text("Click a shape to select it, then drag it. Add shapes from the left (or keys 1-7).").font(.caption).foregroundStyle(.secondary)
        toggle("Floor", \.floor)
        ColorPicker("Floor colour", selection: Binding(get: { Color(hex: state.doc.settings.floorColor) },
                                                       set: { state.doc.settings.floorColor = $0.hex }), supportsOpacity: false)
        toggle("Grid lines", \.grid)
        NumberRow(label: "Floor height", value: sb(\.floorY), range: -2...2, commit: state.commit)
        toggle("The floor is open water (an ocean to the horizon)", \.water)
        if state.doc.settings.water {
            ColorPicker("Water colour", selection: Binding(get: { Color(hex: state.doc.settings.waterColor) }, set: { state.doc.settings.waterColor = $0.hex; state.commit() }),
                        supportsOpacity: false).help("the deep water's own colour; the surface mirrors the sky over it")
            NumberRow(label: "Wind", value: sb(\.waterWind), range: 1...25, hard: 0.5...40, digits: 1, tip: "metres a second at 10 m; the sea it raises", commit: state.commit)
            Text(beaufort(state.doc.settings.waterWind)).font(.caption).foregroundStyle(.secondary)
            NumberRow(label: "Wind toward", value: sb(\.waterWindDir), range: 0...360, digits: 0, tip: "degrees: where the wind and the waves go", commit: state.commit)
            NumberRow(label: "Fetch", value: sb(\.waterFetch), range: 1...1000, hard: 0.2...5000, digits: 0, tip: "km of open water the wind has crossed: short = a young, choppy sea; long = long rollers", commit: state.commit)
            NumberRow(label: "Waves", value: sb(\.waterWaves), range: 0...2, hard: 0...3, digits: 2, tip: "0 = a calm mirror, 1 = as the wind makes them", commit: state.commit)
            NumberRow(label: "Choppiness", value: sb(\.waterChop), range: 0...2, digits: 2, tip: "sharp crests and wide troughs", commit: state.commit)
            NumberRow(label: "Foam", value: sb(\.waterFoam), range: 0...2, digits: 2, tip: "whitecaps where crests break", commit: state.commit)
            HStack {
                Text("Wave pattern \(Int(state.doc.settings.waterSeed))").font(.callout)
                Spacer()
                Button("Shuffle") { state.doc.settings.waterSeed += 1; state.commit() }.help("the same sea, a different pattern of waves")
            }
        }
        toggle("Shadows", \.shadows)
        toggle("Contact shading", \.ao)
        NumberRow(label: "Light angle", value: sb(\.lightAz), range: 0...360, digits: 0, commit: state.commit)
        NumberRow(label: "Light height", value: sb(\.lightEl), range: 5...89, hard: 1...89, digits: 0, commit: state.commit)
        Picker("World", selection: Binding(get: { state.doc.settings.env }, set: { state.doc.settings.env = $0; state.commit() })) {
            Text("Studio lights").tag("studio"); Text("Open sky").tag("sky"); Text("Dark").tag("dark")
        }
        NumberRow(label: "Exposure", value: sb(\.exposure), range: 0.1...4, hard: 0.01...100, digits: 2, commit: state.commit)
        NumberRow(label: "Sun strength", value: sb(\.sunPower), range: 0...5, hard: 0...100, digits: 2, commit: state.commit)
        NumberRow(label: "World light", value: sb(\.skyPower), range: 0...4, hard: 0...100, digits: 2, commit: state.commit)
        ColorPicker("Sun colour", selection: Binding(get: { Color(hex: state.doc.settings.sunColor) }, set: { state.doc.settings.sunColor = $0.hex }),
                    supportsOpacity: false).help("warm it toward orange for golden hour")
        if state.doc.settings.env == "sky" {
            NumberRow(label: "Clouds", value: sb(\.clouds), range: 0...1, hard: 0...1, digits: 2, tip: "how much of the sky is cloud", commit: state.commit)
            NumberRow(label: "Cloud size", value: sb(\.cloudSize), range: 0.2...4, hard: 0.05...20, digits: 2, commit: state.commit)
            NumberRow(label: "Cloud pattern", value: sb(\.cloudSeed), range: 0...20, hard: -1000...1000, digits: 0, tip: "a different sky", commit: state.commit)
        }
        NumberRow(label: "Background", value: sb(\.bg), range: 0.2...3, hard: 0...10, digits: 2, commit: state.commit)
        NumberRow(label: "Haze", value: sb(\.haze), range: 0...0.5, hard: 0...10, digits: 3,
                  tip: "aerial perspective: how thick the air is at the ground (0 = clear); far things fade into the haze's colour", commit: state.commit)
        if state.doc.settings.haze > 0 {
            NumberRow(label: "Haze height", value: sb(\.hazeHeight), range: 0.5...50, hard: 0.05...10000, digits: 1,
                      tip: "metres over which the haze thins with height (the sky overhead stays clear)", commit: state.commit)
            ColorPicker("Haze colour", selection: Binding(get: { Color(hex: state.doc.settings.hazeColor) }, set: { state.doc.settings.hazeColor = $0.hex; state.commit() }),
                        supportsOpacity: false)
        }
        Picker("Sharpness", selection: Binding(get: { state.doc.settings.res }, set: { state.doc.settings.res = $0; state.commit() })) {
            Text("Fast (0.75×)").tag(0.75); Text("Normal (1×)").tag(1.0); Text("Sharp (1.5×)").tag(1.5); Text("Retina (2×)").tag(2.0)
        }
        Text("RENDER").font(.caption2).foregroundStyle(.secondary).padding(.top, 10)
        Picker("", selection: $state.renderMode) {
            Text("Studio view").tag(RenderMode.studio); Text("Path traced").tag(RenderMode.path)
        }.pickerStyle(.segmented).labelsHidden()
        Toggle("Render flat out", isOn: $state.flatOut).help("let the path tracer use most of the GPU (the rest of the Mac gets slower)")
        Toggle("Denoise", isOn: $state.denoise).help("clean up the path-traced picture: smooths the noise in the light but keeps edges, normals and colours")
        NumberRow(label: "Samples", value: sb(\.maxSamples), range: 16...4096, hard: 1...100000, digits: 0, tip: "the render stops refining here", commit: state.commit)
        NumberRow(label: "Bounces", value: sb(\.bounces), range: 1...16, hard: 1...16, digits: 0, tip: "glass needs 8 or more", commit: state.commit)
        NumberRow(label: "Sun size°", value: sb(\.sunSize), range: 0.25...15, hard: 0.05...45, digits: 2, tip: "a bigger sun gives softer shadows", commit: state.commit)
        NumberRow(label: "Lens blur", value: sb(\.aperture), range: 0...0.2, hard: 0...10, digits: 3, tip: "depth of field; sharp at the orbit pivot", commit: state.commit)
        Toggle("Show cutter outlines", isOn: $state.showCutters)
        HStack {
            Button("Frame all") { state.frameAll() }.help("A")
            Button("Export image") { state.exportPNG() }
        }.padding(.top, 6)
    }
}

// The parts list as the CSG tree: groups (with their op, a lock when they are one piece) and the parts inside them,
// indented by depth, in the order the CSG works (a cut works on what comes before it in its group). Click a group's row to
// select it whole; click a part's row to select that part even inside a one-piece group; shift or command adds. Drag a row
// onto a group to put it inside; onto a part to put it just before that part.
struct Outliner: View {
    @ObservedObject var state: AppState
    @State private var toggled: Set<String> = []          // groups opened or closed against their default (one piece = closed)
    private struct Row: Identifiable { let id: String; let group: Bool; let depth: Int }
    private func rows() -> [Row] {
        let d = state.doc
        var firstOf: [String: Int] = [:]
        for (i, p) in d.parts.enumerated() {
            var g = p.parent, n = 0
            while !g.isEmpty, n <= maxTreeDepth + 1 { if (firstOf[g] ?? Int.max) > i { firstOf[g] = i }; g = d.groups.first { $0.id == g }?.parent ?? ""; n += 1 }
        }
        var out: [Row] = []
        func walk(_ parent: String, _ depth: Int) {
            var kids: [(Int, Row)] = d.groups.filter { $0.parent == parent }.map { ((firstOf[$0.id] ?? Int.max), Row(id: $0.id, group: true, depth: depth)) }
            if !parent.isEmpty { kids += d.parts.enumerated().filter { $0.element.parent == parent }.map { ($0.offset, Row(id: $0.element.id, group: false, depth: depth)) } }
            for (_, r) in kids.sorted(by: { $0.0 < $1.0 }) {
                out.append(r)
                if r.group, open(r.id) { walk(r.id, depth + 1) }
            }
        }
        walk("", 0)
        return out
    }
    private func open(_ gid: String) -> Bool {
        let closed = state.doc.groups.first { $0.id == gid }?.closed ?? false
        return closed ? toggled.contains(gid) : !toggled.contains(gid)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("PARTS \(state.doc.parts.count) · GROUPS \(state.doc.groups.count)").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Text("in a group, each works on what comes before it").font(.caption2).foregroundStyle(.tertiary)
            }.padding(.horizontal, 10).padding(.vertical, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(rows()) { r in
                            Group {
                                if r.group, let g = state.doc.groups.first(where: { $0.id == r.id }) { groupRow(g, r.depth) }
                                else if let p = state.doc.parts.first(where: { $0.id == r.id }) { partRow(p, r.depth) }
                            }
                            .onDrag { NSItemProvider(object: r.id as NSString) }
                            .onDrop(of: [.text], isTargeted: nil) { providers in
                                guard let pr = providers.first else { return false }
                                _ = pr.loadObject(ofClass: NSString.self) { obj, _ in
                                    if let s = obj as? String { DispatchQueue.main.async { state.dropNode(s, onto: r.id) } }
                                }
                                return true
                            }
                            .id(r.id)
                        }
                    }
                }
                .onChange(of: state.selId) { _, id in if let id { withAnimation { proxy.scrollTo(id) } } }
            }
        }
    }
    private func groupRow(_ g: CSGGroup, _ depth: Int) -> some View {
        let selected = state.selGroups.contains(g.id)
        return HStack(spacing: 5) {
            Button { if toggled.contains(g.id) { toggled.remove(g.id) } else { toggled.insert(g.id) } } label: {
                Image(systemName: open(g.id) ? "chevron.down" : "chevron.right").font(.caption2).frame(width: 12)
            }.buttonStyle(.plain)
            Image(systemName: depth == 0 ? "cube" : "folder").font(.caption).foregroundStyle(.secondary)
            Text(opInfo[g.op]?.sym ?? "+").font(.callout.bold()).frame(width: 14)
            Text(g.name.isEmpty ? "(shared)" : g.name).lineLimit(1).fontWeight(.medium).opacity(g.hidden ? 0.4 : 1)
            if g.closed { Image(systemName: "lock.fill").font(.caption2).foregroundStyle(.secondary).help("one piece: a click on any part selects the whole group") }
            if g.blend > 0 { Text(String(format: "~%.2f", g.blend)).font(.caption2).foregroundStyle(.secondary).help("blends into what comes before it") }
            Spacer()
            Button { if let i = state.doc.groupIndex(g.id) { state.doc.groups[i].hidden.toggle(); state.commit() } } label: {
                Image(systemName: g.hidden ? "eye.slash" : "eye")
            }.buttonStyle(.plain)
        }
        .padding(.leading, 6 + CGFloat(depth) * 14).padding(.trailing, 8).padding(.vertical, 4)
        .background(selected ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.06))
        .contentShape(Rectangle())
        .onTapGesture { let m = NSEvent.modifierFlags; state.selectGroup(g.id, extend: m.contains(.shift) || m.contains(.command)) }
    }
    private func partRow(_ p: Part, _ depth: Int) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color(hex: p.color)).frame(width: 12, height: 12)
            Text(opInfo[p.op]!.sym).font(.callout.bold()).frame(width: 14)
            Text(p.name).lineLimit(1).opacity(p.hidden ? 0.4 : 1)
            Spacer()
            Text(typeInfo[p.type]!.label.lowercased()).font(.caption).foregroundStyle(.secondary)
            Button { state.toggleHidden(p.id) } label: { Image(systemName: p.hidden ? "eye.slash" : "eye") }.buttonStyle(.plain)
        }
        .padding(.leading, 8 + CGFloat(depth) * 14).padding(.trailing, 8).padding(.vertical, 4)
        .background(p.id == state.selId && state.selGroups.isEmpty ? Color.accentColor.opacity(0.25) : (state.isSelected(p.id) ? Color.accentColor.opacity(0.14) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture {                                   // the list reaches inside one-piece groups: this part itself
            let m = NSEvent.modifierFlags
            state.clickPartItself(p.id, extend: m.contains(.shift) || m.contains(.command))
        }
    }
}

// a group selected as a group: how it joins its parent, whether it is one piece, and the tree's moves
struct GroupInspector: View {
    @ObservedObject var state: AppState
    let id: String
    private var index: Int? { state.doc.groupIndex(id) }
    private func gb<T>(_ kp: WritableKeyPath<CSGGroup, T>, _ fallback: T, commit: Bool = false) -> Binding<T> {
        Binding(get: { index.map { state.doc.groups[$0][keyPath: kp] } ?? fallback },
                set: { v in if let i = index { state.doc.groups[i][keyPath: kp] = v; if commit { state.commit() } } })
    }
    var body: some View {
        if let i = index {
            let g = state.doc.groups[i], depth = state.doc.depth(ofGroup: id)
            HStack {
                Image(systemName: g.parent.isEmpty ? "cube" : "folder").foregroundStyle(.secondary)
                TextField("name", text: gb(\.name, "")).font(.headline).onSubmit { state.commit() }
            }
            Text(state.doc.groupPath(id)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Picker("", selection: gb(\.op, "add", commit: true)) {
                Text("+ Add").tag("add"); Text("− Subtract").tag("subtract"); Text("∩ Intersect").tag("intersect")
            }.pickerStyle(.segmented).labelsHidden()
            .help("how this whole group joins what comes before it in its parent")
            NumberRow(label: "Blend", value: gb(\.blend, 0), range: 0...0.5, hard: 0...100, tip: "how far the group flows into what comes before it (0 = a clean edge)", commit: state.commit)
            Picker("Blend style", selection: gb(\.style, "smooth", commit: true)) { ForEach(blendStyles, id: \.self) { Text(styleLabel[$0]!).tag($0) } }
            Toggle("One piece (a click on any part selects the group)", isOn: gb(\.closed, false, commit: true))
            Toggle("Hidden", isOn: gb(\.hidden, false, commit: true))
            Picker("Bake", selection: gb(\.bake, 0, commit: true)) {
                Text("Off (live)").tag(0); Text("512").tag(512); Text("1024").tag(1024); Text("2048").tag(2048)
            }
            .help("Draw this group from a stored distance field this many cells across: it renders as fast as a scanned mesh. Edits show live at once and it bakes again after a pause. It takes the first part's colour and material.")
            if g.bake > 0 {
                Text(bakeStatus(g)).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(state.doc.partsInside(id).count) parts, \(state.doc.groupsInside(id).count) groups inside · level \(depth) of \(maxTreeDepth)")
                .font(.caption).foregroundStyle(.secondary)
            Text("TREE").font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
            HStack {
                Button("Ungroup") { state.ungroupSelected() }.help("⌥⌘G: what is inside moves up into its parent")
                Button("Out a level") { state.outOneLevel() }.disabled(g.parent.isEmpty)
                Button("Into the one above") { state.intoGroupAbove() }.help("into the group just above it in the list, as its last part")
            }
            HStack {
                Button("Earlier") { state.moveNode(-1) }.help("[  (in a group a cut works on what comes before it)")
                Button("Later") { state.moveNode(1) }.help("]")
                Button("Group it (⌘G)") { state.groupSelected() }
            }
            HStack {
                Button("Duplicate") { state.duplicate() }.help("⌘D")
                Button("Focus") { state.focusSelected() }
                Button("Delete", role: .destructive) { state.deleteSelected() }
            }
            RepeatControls(state: state)
        }
    }
}

extension GroupInspector {
    func bakeStatus(_ g: CSGGroup) -> String {
        if let f = state.bakes.progress[g.id] { return String(format: "Baking: %.0f%%", f * 100) }
        if let v = state.bakes.ready(g.id) {
            return String(format: "Baked: cells %.2f mm, %d surface bricks, %.0f MB. Drawn from the stored field.", Double(v.grid.cell) * 1000, v.brickCount, Double(v.bytes) / 1e6)
        }
        return "Live while you edit: it bakes after a pause."
    }
}

struct StatusLine: View {
    @ObservedObject var state: AppState
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            HStack {
                Text(statusText).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(state.meshes.statusText ?? state.status).font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 10).padding(.vertical, 4)
        }
    }
    private var statusText: String {
        let n = state.doc.parts.count, hidden = state.doc.parts.filter(\.hidden).count
        var s = "\(n) part\(n == 1 ? "" : "s")" + (hidden > 0 ? " (\(hidden) hidden)" : "")
        if SpaceMouse.shared.connected { s += " · " + SpaceMouse.shared.deviceName + (SpaceMouse.shared.movesPart ? " (moves the part)" : "") }
        if let r = state.renderer {
            if state.renderMode == .path {
                s += " · path traced \(r.ptPasses) / \(Int(state.doc.settings.maxSamples)) samples" + (r.ptPasses >= r.ptTarget ? " (done)" : "")
                if r.causticOn { s += String(format: " · caustics %.0f passes", r.causticPasses) }
            } else if r.movingFPS > 0 { s += String(format: " · moving %.0f fps", r.movingFPS) }
            s += String(format: " · GPU %.0f ms a frame", r.lastFrameMs)
        }
        return s
    }
}

// what a mesh part is made from, and how fine its grid is
struct MeshInfoView: View {
    @ObservedObject var state: AppState
    let part: Part
    var body: some View {
        if let ref = state.meshRef(part.mesh) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Mesh: \(ref.name)").font(.callout)
                if let v = state.meshes.volumes[part.mesh] {
                    Text("\(v.triangles.formatted()) triangles · \(v.brickCount.formatted()) surface bricks · \(Int((Double(v.bytes) / 1e6).rounded())) MB")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let e = state.meshes.errors[part.mesh] {
                    Text(e).font(.caption).foregroundStyle(.red)
                } else {
                    Text(state.meshes.statusText ?? "waiting to bake").font(.caption).foregroundStyle(.secondary)
                }
                Picker("Grid", selection: Binding(get: { ref.resolution }, set: { state.setMeshResolution(ref.id, $0) })) {
                    ForEach(meshResolutions, id: \.self) { Text("\($0) cells").tag($0) }
                }.help("cells along the mesh's longest side: finer keeps more detail and takes longer to bake (once)")
                Text(ref.file).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
            }
        } else {
            Text("This mesh part has lost its mesh file.").font(.caption).foregroundStyle(.red)
        }
    }
}

// The SpaceMouse panel: what's connected, the six axes live, the buttons, and the settings (flip any axis, speed, camera or
// part, dominant axis only, what each button does)
struct SpaceMouseView: View {
    @ObservedObject var state: AppState
    @ObservedObject var sm: SpaceMouse
    @Environment(\.dismiss) private var dismiss
    private let names = ["Left / right", "Up / down", "Toward / away", "Tilt (about x)", "Twist (about y)", "Roll (about z)"]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("SpaceMouse").font(.title2.bold())
            HStack {
                Circle().fill(sm.connected ? Color.green : Color.secondary).frame(width: 9, height: 9)
                Text(sm.connected ? "\(sm.deviceName) · \(sm.via)" : "No 3Dconnexion device found (plug it in; it is picked up straight away)")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if sm.via == "USB HID" {
                Toggle("Stop the cursor moving while Chimera is in front (experimental)", isOn: $sm.grab)
                if !sm.lastOpen.isEmpty { Text("Device: \(sm.lastOpen)").font(.caption).foregroundStyle(.secondary) }
                if sm.needsPermission {
                    Text("macOS wants your OK first: System Settings, Privacy & Security, Input Monitoring: turn on Chimera Modeler, then switch this off and on.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if sm.calStep >= 0 {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Calibrating \(sm.calStep + 1) of 6: ").bold() + Text(SpaceMouse.calPrompts[sm.calStep])
                        Text(sm.calLive.isEmpty ? "push firmly and hold" : sm.calLive).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel") { sm.cancelCalibration() }
                }.padding(8).background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.18)))
            } else {
                HStack {
                    Text(sm.calMap.count == 6 ? "Calibrated to your hands." : "Directions wrong? Calibrate: six motions, about 30 seconds.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Calibrate…") { sm.startCalibration() }.disabled(!sm.connected)
                    if sm.calMap.count == 6 { Button("Reset") { sm.clearCalibration() } }
                }
            }
            Text("Each bar should move the way its label says. Flip any that go the wrong way.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(0..<6, id: \.self) { i in
                HStack {
                    Text(names[i]).frame(width: 110, alignment: .leading).font(.callout)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.18))
                            let v = max(-1, min(1, sm.axes[i]))
                            Capsule().fill(Color.accentColor)
                                .frame(width: abs(v) * g.size.width / 2)
                                .offset(x: v < 0 ? g.size.width / 2 * (1 + v) : g.size.width / 2)
                            Rectangle().fill(Color.secondary).frame(width: 1).offset(x: g.size.width / 2)
                        }
                    }.frame(height: 10)
                    Toggle("Flip", isOn: Binding(get: { sm.invert[i] }, set: { v in sm.invert[i] = v })).toggleStyle(.checkbox)
                }
            }
            HStack {
                Text("Speed").frame(width: 110, alignment: .leading)
                Slider(value: $sm.speed, in: 0.1...4)
                Text(String(format: "%.1f", sm.speed)).monospacedDigit().frame(width: 30)
            }
            Picker("The cap moves", selection: $sm.movesPart) { Text("the camera").tag(false); Text("the selected part").tag(true) }
                .pickerStyle(.segmented)
            Toggle("Dominant axis only (one motion at a time)", isOn: $sm.dominant)
            Divider()
            HStack {
                Text("Buttons").font(.headline)
                Spacer()
                Text(sm.lastButton > 0 ? "last pressed: button \(sm.lastButton)" : "press a button to see its number").font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(1...max(12, sm.lastButton), id: \.self) { b in
                        HStack {
                            Text("Button \(b)").frame(width: 80, alignment: .leading)
                                .foregroundStyle(sm.buttons & (1 << UInt32(b - 1)) != 0 ? Color.accentColor : Color.primary)
                            Picker("", selection: Binding(get: { sm.buttonMap[b] ?? "" }, set: { sm.buttonMap[b] = $0 })) {
                                ForEach(SpaceMouse.actions, id: \.self) { Text($0.isEmpty ? "(nothing)" : $0).tag($0) }
                            }.labelsHidden()
                        }
                    }
                }
            }.frame(height: 200)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(16)
        .frame(width: 460)
    }
}

// the wind as sailors name it (Beaufort scale, m/s at 10 m)
func beaufort(_ v: Double) -> String {
    let names: [(Double, String)] = [(0.5, "calm"), (1.6, "light air"), (3.4, "light breeze"), (5.5, "gentle breeze"), (8.0, "moderate breeze"),
                                     (10.8, "fresh breeze"), (13.9, "strong breeze"), (17.2, "near gale"), (20.8, "gale"), (24.5, "strong gale"),
                                     (28.5, "storm"), (32.7, "violent storm")]
    for (i, (top, name)) in names.enumerated() where v < top { return "Force \(i): \(name)" }
    return "Force 12: hurricane"
}

// the terrain's controls (Terrain.swift): its shape, the weather that wore it, and its look
struct TerrainControls: View {
    @ObservedObject var state: AppState
    let id: String
    private var spec: TerrainSpec { state.doc.parts.first { $0.id == id }?.terrain ?? TerrainSpec() }
    private func set(commit: Bool = true, _ f: @escaping (inout TerrainSpec) -> Void) {
        guard let i = state.doc.parts.firstIndex(where: { $0.id == id }) else { return }
        var t = state.doc.parts[i].terrain ?? TerrainSpec()
        f(&t)
        state.doc.parts[i].terrain = t
        if commit { state.commit() } else { state.touch() }
    }
    // a slider: the terrain follows while it moves (only the shape it stops on is eroded), one undo step on release
    private func num(_ kp: WritableKeyPath<TerrainSpec, Double>) -> Binding<Double> {
        Binding(get: { spec[keyPath: kp] }, set: { v in set(commit: false) { $0[keyPath: kp] = v } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Menu("Kind") {
                    Button("Alpine range") { set { $0.features = 3; $0.ridges = 0.7; $0.warp = 0.35; $0.erosion = 0.65; $0.scree = 0.35; $0.look = "alpine"; $0.snow = 0.7; $0.edge = "island" } }
                    Button("Rolling hills") { set { $0.features = 4; $0.ridges = 0.1; $0.warp = 0.25; $0.erosion = 0.4; $0.scree = 0.6; $0.look = "alpine"; $0.snow = 1; $0.edge = "fade" } }
                    Button("Desert mesas") { set { $0.features = 2.5; $0.ridges = 0.45; $0.warp = 0.5; $0.erosion = 0.8; $0.scree = 0.15; $0.look = "desert"; $0.snow = 1; $0.edge = "fade" } }
                    Button("Volcanic island") { set { $0.features = 1.5; $0.ridges = 0.55; $0.warp = 0.2; $0.erosion = 0.75; $0.scree = 0.3; $0.look = "volcanic"; $0.snow = 0.9; $0.edge = "island" } }
                    Button("Arctic peaks") { set { $0.features = 3.5; $0.ridges = 0.85; $0.warp = 0.3; $0.erosion = 0.5; $0.scree = 0.25; $0.look = "arctic"; $0.snow = 0.35; $0.edge = "island" } }
                }.frame(width: 110)
                Spacer()
                Text("Pattern \(spec.seed)").font(.callout)
                Button("Shuffle") { set { $0.seed += 1 } }.help("the same kind of land, a different lie of it")
            }
            NumberRow(label: "Features", value: num(\.features), range: 0.5...10, hard: 0.5...16, digits: 1, tip: "big shapes across it: 1 = one massif, 8 = many hills", commit: state.commit)
            NumberRow(label: "Ridges", value: num(\.ridges), range: 0...1, digits: 2, tip: "0 = rounded hills, 1 = sharp ridges and peaks", commit: state.commit)
            NumberRow(label: "Roughness", value: num(\.roughness), range: 0.2...0.8, digits: 2, tip: "how much fine detail each smaller scale keeps", commit: state.commit)
            NumberRow(label: "Warp", value: num(\.warp), range: 0...1, digits: 2, tip: "bend and fold the ranges", commit: state.commit)
            NumberRow(label: "Erosion", value: num(\.erosion), range: 0...1, digits: 2, tip: "rain: up to 350,000 drops carve gullies and lay down fans", commit: state.commit)
            NumberRow(label: "Scree", value: num(\.scree), range: 0...1, digits: 2, tip: "weathering: steep faces slump into slopes of rubble", commit: state.commit)
            Picker("Edge", selection: Binding(get: { spec.edge }, set: { v in set { $0.edge = v } })) {
                Text("Island").tag("island"); Text("Fade to the floor").tag("fade"); Text("Cut block").tag("block")
            }
            Picker("Look", selection: Binding(get: { spec.look }, set: { v in set { $0.look = v } })) {
                Text("Alpine").tag("alpine"); Text("Desert").tag("desert"); Text("Volcanic").tag("volcanic"); Text("Arctic").tag("arctic"); Text("Its own colour").tag("plain")
            }
            NumberRow(label: "Snow line", value: num(\.snow), range: 0...1, digits: 2, tip: "how high the snow starts (1 = none)", commit: state.commit)
            if state.terrains.busy > 0 { Text("Eroding...").font(.caption).foregroundStyle(.secondary) }
            Button("Plant a forest on it") { state.plantForest(on: id) }.help("trees over this land: below the tree line, off the steep rock, thicker where water runs")
        }
    }
}

// the forest's controls (Forest.swift)
struct ForestControls: View {
    @ObservedObject var state: AppState
    let id: String
    private var spec: ForestSpec { state.doc.parts.first { $0.id == id }?.forest ?? ForestSpec() }
    private func set(commit: Bool = true, _ f: @escaping (inout ForestSpec) -> Void) {
        guard let i = state.doc.parts.firstIndex(where: { $0.id == id }) else { return }
        var t = state.doc.parts[i].forest ?? ForestSpec()
        f(&t)
        state.doc.parts[i].forest = t
        if commit { state.commit() } else { state.touch() }
    }
    private func num(_ kp: WritableKeyPath<ForestSpec, Double>) -> Binding<Double> {
        Binding(get: { spec[keyPath: kp] }, set: { v in set(commit: false) { $0[keyPath: kp] = v } })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Trees", selection: Binding(get: { spec.kind }, set: { v in set { $0.kind = v } })) {
                    Text("Conifers").tag("conifer"); Text("Broadleaf").tag("broadleaf"); Text("Mixed").tag("mixed")
                }
                Button("Shuffle") { set { $0.seed += 1 } }.help("the same forest, the trees stood differently")
            }
            Picker("Grows on", selection: Binding(get: { spec.on }, set: { v in set { $0.on = v } })) {
                Text("The floor").tag("")
                ForEach(state.doc.parts.filter { $0.type == "terrain" }, id: \.id) { t in Text(t.name).tag(t.id) }
            }
            NumberRow(label: "Spacing", value: num(\.spacing), range: 0.3...20, hard: 0.3...100, digits: 2, tip: "metres between trees", commit: state.commit)
            NumberRow(label: "Tree height", value: num(\.height), range: 0.5...40, hard: 0.2...120, digits: 1, tip: "metres, a grown tree", commit: state.commit)
            NumberRow(label: "Variation", value: num(\.variation), range: 0...1, digits: 2, tip: "how much trees differ in size", commit: state.commit)
            NumberRow(label: "Density", value: num(\.density), range: 0...1, digits: 2, tip: "the share of good ground that holds a tree", commit: state.commit)
            NumberRow(label: "Tree line", value: num(\.treeline), range: 0...1, digits: 2, tip: "the highest ground trees grow on (share of the land's height)", commit: state.commit)
            NumberRow(label: "Steepest", value: num(\.maxSlope), range: 0...60, hard: 0...90, digits: 0, tip: "degrees: steeper ground stays bare", commit: state.commit)
            NumberRow(label: "Likes water", value: num(\.moisture), range: 0...1, digits: 2, tip: "how much the trees crowd where water runs", commit: state.commit)
        }
    }
}
