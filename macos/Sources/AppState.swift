// Chimera Modeler (macOS): the app's state. The scene, the selection, undo, files and the camera. The renderer and the
// panels both read this; every change bumps `version`, which is how the renderer knows to draw again.
import AppKit
import Foundation
import QuartzCore
import UniformTypeIdentifiers
import simd

enum GizmoMode: String { case move, rotate, size }
enum RenderMode: String { case studio, path }

// a camera that can still see the scene: finite, not absurdly near or far (2026-12-05: a held SpaceMouse value flew it to
// 1e74 m, autosave kept it, and every launch opened onto a black box with nothing to grab)
extension OrbitCamera {
    var isSane: Bool {
        let p = position
        return [p.x, p.y, p.z, target.x, target.y, target.z, distance, yaw, pitch].allSatisfy { $0.isFinite }
            && distance > 1e-3 && distance < 1e4 && simd_length(target) < 1e5
    }
}
struct OrbitCamera: Equatable {
    var target = SIMD3<Double>(0, 0.45, 0)
    var yaw = 0.65, pitch = 0.38, distance = 4.0
    var fov = 40.0                                     // vertical, degrees (same as the web version); a scene may save its own

    var position: SIMD3<Double> {
        target + distance * SIMD3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
    }
    mutating func set(pos: [Double], target t: [Double]) {
        target = SIMD3(t[0], t[1], t[2])
        let d = SIMD3(pos[0], pos[1], pos[2]) - target
        distance = max(simd_length(d), 0.05)
        pitch = asin(max(-0.999, min(0.999, d.y / distance)))
        yaw = atan2(d.x, d.z)
    }
    var state: CameraState {
        let p = position
        let r = { (v: Double) in (v * 10000).rounded() / 10000 }
        return CameraState(pos: [r(p.x), r(p.y), r(p.z)], target: [r(target.x), r(target.y), r(target.z)], fov: abs(fov - 40) > 1e-9 ? r(fov) : nil)
    }
    // a saved camera: where it stands, what it looks at, and its field of view (40 degrees when the file gives none)
    mutating func apply(_ c: CameraState) {
        set(pos: c.pos, target: c.target)
        fov = min(max(c.fov ?? 40, 1), 150)
    }
    // right-handed, Y up; the camera looks down its own -Z (as three.js does)
    var basis: (right: SIMD3<Double>, up: SIMD3<Double>, back: SIMD3<Double>) {
        let back = simd_normalize(position - target)
        var right = simd_cross(SIMD3(0, 1, 0), back)
        if simd_length(right) < 1e-6 { right = SIMD3(1, 0, 0) }
        right = simd_normalize(right)
        return (right, simd_cross(back, right), back)
    }
    var worldMatrix: simd_float4x4 {
        let b = basis, p = position
        let f = { (v: SIMD3<Double>, w: Float) in SIMD4<Float>(Float(v.x), Float(v.y), Float(v.z), w) }
        return simd_float4x4(columns: (f(b.right, 0), f(b.up, 0), f(b.back, 0), f(p, 1)))
    }
    var viewMatrix: simd_float4x4 { worldMatrix.inverse }
    // perspective with Metal's depth range (0 at near, 1 at far)
    func projection(aspect: Double) -> simd_float4x4 {
        let near: Float = 0.05, far: Float = 500
        let ys = Float(1 / tan(fov * .pi / 360)), xs = ys / Float(aspect), zs = far / (near - far)
        return simd_float4x4(columns: (SIMD4(xs, 0, 0, 0), SIMD4(0, ys, 0, 0), SIMD4(0, 0, zs, -1), SIMD4(0, 0, zs * near, 0)))
    }
}

// the material library is part of every undo step (it was left out until 2026-12-05: material edits could not be undone)
private struct Snap: Codable { var parts: [Part]; var settings: Settings; var meshes: [MeshRef]?; var materials: [MaterialDef]?; var lights: [Light]?; var groups: [CSGGroup]? }

final class AppState: ObservableObject {
    // Not @Published on purpose: during a drag the scene changes on every mouse event, and redrawing the whole panel each
    // time made dragging crawl. The 3D view reads `doc` directly at full speed; the panels refresh at most 10 times a
    // second while a drag is on, and straight away otherwise (publishPanels).
    var doc = demoScene() {
        didSet {
            docVersion &+= 1; touch(); docChanged()
            if autoBake && oldValue.meshes != doc.meshes { meshes.sync(doc.meshes) }
            if autoBake && (doc.groups.contains { $0.bake > 0 } || !bakes.keys.isEmpty) { bakes.request() }   // baked groups (Bake.swift)
        }
    }
    private(set) lazy var bakes = GroupBakes(self)
    let meshes = MeshLibrary()                         // the baked meshes the scene's mesh parts use (Mesh.swift)
    let terrains = TerrainLibrary()                    // the terrains' fields, made in the background (Terrain.swift)
    var autoBake = true                                // the headless runs load and bake meshes themselves, in order
    private(set) var docVersion = 0                    // the scene itself changed (not just the camera): caustics start again
    @Published var renderMode: RenderMode = .studio { didSet { touch() } }
    @Published var flatOut = false { didSet { touch() } }   // path tracing may use most of the GPU
    @Published var denoise = true { didSet { touch() } }    // show the path-traced view cleaned up (Renderer encodeDenoise)
    @Published var showArchitecture = false                // the architecture designer (ArchitectureView)
    @Published var showSpaceMouse = false                  // the SpaceMouse panel (SpaceMouseView)
    private var smTimer: Timer?
    private var smLast: CFTimeInterval = 0
    private var smWasActive = false
    @Published var selId: String? { didSet { touch() } }
    @Published var selLight: String? { didSet { touch() } }   // a selected light (LightsUI.swift); a part selection clears it
    @Published var gizmoMode: GizmoMode = .move { didSet { touch() } }
    @Published var localAxes = false { didSet { touch() } }
    @Published var snap = false
    @Published var newOp = "add"
    @Published var fileURL: URL?
    @Published var dirty = false
    @Published var showCutters = true { didSet { touch() } }
    // the photographer's guides drawn over the view (never into an exported or rendered picture); Composition.swift has the
    // same lines for agents (--frame)
    struct Guides: Equatable {
        var thirds = false, golden = false, diagonals = false, centre = false, horizon = false, vanishing = false, wallpaper = false
        // composing for a monitor (Desktops.swift): its frame's shape (0 = off), its menu bar and Dock as shares of its
        // height, and whether the desktop icons' column is on it (the main display)
        var frameAspect = 0.0, frameTop = 0.0, frameBottom = 0.0, frameIcons = false
    }
    @Published var guides = Guides() { didSet { touch() } }
    // more parts selected besides selId (shift-click, the list, a group): moved, turned and sized together (Grouping.swift)
    @Published var extraSel: [String] = [] { didSet { touch() } }
    // groups selected as groups (a click on a one-piece group, or its row in the list): the inspector shows the first; their
    // parts are in the selection above too, so the handles move them
    @Published var selGroups: [String] = [] { didSet { touch() } }
    @Published var showFixtures = false                 // the light fixture designer (FixtureView.swift)
    @Published var sketcher: SketchController? = nil     // the sketcher, open on a part (SketchEditor.swift)
    @Published var drawing: DrawingController? = nil     // the drawing workspace (DrawingView.swift); never open with the sketcher
    // the deviation overlay (Deviation.swift): the reference part's id and the legend's full scale; the renderer packs the
    // reference whenever this changes (touch)
    struct Deviation: Equatable { var ref: String; var rangeMM: Double = 1 }
    @Published var deviation: Deviation? = nil { didSet { if deviation != oldValue { touch(); if deviation?.ref != oldValue?.ref { deviationStats = nil } } } }
    @Published var deviationStats: DeviationStats? = nil
    // on: from the selected part (the reference: a scan, say); off when it is on
    func toggleDeviation() {
        if deviation != nil { deviation = nil; return }
        if let p = selectedPart { deviation = Deviation(ref: p.id) }
    }
    func measureDeviation() { deviationStats = renderer?.deviationStats() }
    func toggleDrawing() {
        if drawing != nil { drawing?.close(); return }
        sketcher = nil
        drawing = DrawingController(state: self)
    }
    @Published var pickingFace = false                   // the next click in the 3D view picks a face to sketch on
    @Published var status = ""
    @Published var canUndo = false
    @Published var canRedo = false
    var camera = OrbitCamera() { didSet { touch() } }

    private(set) var version = 0
    var lastTouch: CFTimeInterval = 0
    var interacting = false { didSet { if oldValue && !interacting { publishPanels() } } }   // a drag is in progress
    private var panelPending = false
    private var lastPanelPublish: CFTimeInterval = 0
    private func docChanged() {
        guard interacting else { publishPanels(); return }
        let now = CACurrentMediaTime()
        if now - lastPanelPublish > 0.1 { publishPanels() }
        else if !panelPending {
            panelPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.publishPanels() }
        }
    }
    func publishPanels() {
        panelPending = false
        lastPanelPublish = CACurrentMediaTime()
        Perf.shared.count("publish")
        objectWillChange.send()
    }
    private var undoStack: [Data] = [], redoStack: [Data] = []
    private var committed = Data()
    var exportImage: (() -> CGImage?)?                 // set by the viewport
    weak var renderer: Renderer?

    init(fresh: Bool = false) {
        meshes.onChange = { [weak self] in self?.touch(); self?.publishPanels() }
        terrains.onChange = { [weak self] in self?.touch(); self?.publishPanels() }
        terrains.synchronous = !autoBake || Headless.active
        // the headless checks never touch the autosave: off outright (it used to rely on the run exiting before the 1.5 s timer)
        if fresh { autoBake = false; autosaveOff = true; load(demoScene(), url: nil); return }
        // a tour (Tour.swift) never reads or writes the user's autosave: it opens its own scenes
        if CommandLine.arguments.contains("--tour") { autosaveOff = true; load(emptyScene(), url: nil); return }
        MeshLibrary.tidyOnce()                           // the bake cache kept in bounds (Mesh.swift tidyCache)
        startSpaceMouse()
        if let d = try? Data(contentsOf: Self.autosaveURL), let s = try? JSONDecoder().decode(SceneDoc.self, from: d) {
            load(s, url: nil, dirtyAfter: true)
        } else {
            load(demoScene(), url: nil)
        }
    }

    func touch() { version &+= 1; lastTouch = CACurrentMediaTime() }

    // ------------------------------------------------------------ undo
    // SORTED keys: macOS's JSONEncoder does not promise a key order, and two encodings of the same scene came out in
    // different orders (2026-12-05), so undo saw phantom edits and now and then seemed to do nothing
    private static let snapEncoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return e }()
    func snapshotIsStable() -> Bool { let a = snapshot(); return (0..<20).allSatisfy { _ in snapshot() == a } }
    private func snapshot() -> Data { (try? Self.snapEncoder.encode(Snap(parts: doc.parts, settings: doc.settings, meshes: doc.meshes, materials: doc.materials, lights: doc.lights, groups: doc.groups))) ?? Data() }
    func commit() {
        doc.normalizeTree()                              // the tree kept tidy after every edit (Model.swift)
        selGroups = selGroups.filter { id in doc.groups.contains { $0.id == id } }
        let s = snapshot()
        guard s != committed else { return }
        undoStack.append(committed)
        if undoStack.count > 300 { undoStack.removeFirst() }
        committed = s
        redoStack.removeAll()
        dirty = true
        updateUndoFlags()
        scheduleAutosave()
    }
    private func restore(_ data: Data) {
        let s: Snap
        do { s = try JSONDecoder().decode(Snap.self, from: data) }
        catch { FileHandle.standardError.write("undo: a snapshot would not decode: \(error)\n".data(using: .utf8)!); return }
        doc.parts = s.parts
        doc.settings = s.settings
        if let m = s.meshes { doc.meshes = m }
        if let m = s.materials { doc.materials = m }
        if let l = s.lights { doc.lights = l }
        doc.groups = s.groups ?? []
        selGroups = selGroups.filter { id in doc.groups.contains { $0.id == id } }
        committed = snapshot()               // the scene as it really is now, so only a real edit differs from it
        if let id = selId, !doc.parts.contains(where: { $0.id == id }) { selId = nil }
        extraSel = extraSel.filter { id in doc.parts.contains { $0.id == id } }
        dirty = true
        updateUndoFlags()
        scheduleAutosave()
    }
    func undo() {
        guard !interacting else { return }
        // an edit not yet committed (a value set without a slider release, a colour inside the picker's pause) is the step
        // to undo; without this, undo silently dropped it AND went one step further back (found by the scenario harness)
        if snapshot() != committed {
            if ProcessInfo.processInfo.environment["CHIMERA_DEBUG_UNDO"] != nil {
                let x = [UInt8](snapshot()), y = [UInt8](committed), n = min(x.count, y.count)
                let i = (0..<n).first { x[$0] != y[$0] } ?? n
                let near = { (b: [UInt8]) in String(decoding: b[max(0, i - 60)..<min(b.count, i + 60)], as: UTF8.self) }
                FileHandle.standardError.write("undo: pending edit found; now: \(near(x))\n   was: \(near(y))\n".data(using: .utf8)!)
            }
            commit()
        }
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(committed); committed = prev; restore(prev)
    }
    func redo() {
        guard !interacting, let next = redoStack.popLast() else { return }
        undoStack.append(committed); committed = next; restore(next)
    }
    private func updateUndoFlags() { canUndo = !undoStack.isEmpty; canRedo = !redoStack.isEmpty }

    // ------------------------------------------------------------ the document
    func load(_ s: SceneDoc, url: URL?, dirtyAfter: Bool = false) {
        doc = s
        doc.normalizeTree()
        selGroups = []
        fileURL = url
        selId = nil; extraSel = []
        undoStack.removeAll(); redoStack.removeAll()
        committed = snapshot()
        updateUndoFlags()
        dirty = dirtyAfter
        if let c = s.camera { camera.apply(c) }
        if !camera.isSane { frameAll() }                  // a broken saved camera: show the scene instead of the void
    }
    var selectedIndex: Int? { selId.flatMap { id in doc.parts.firstIndex { $0.id == id } } }
    var selectedPart: Part? { selectedIndex.map { doc.parts[$0] } }

    func select(_ id: String?) { selLight = nil; extraSel = []; selGroups = []; selId = id.flatMap { i in doc.parts.contains { $0.id == i } ? i : nil } }

    func uniqueName(_ base: String) -> String {
        let names = Set(doc.parts.map(\.name))
        if !names.contains(base) { return base }
        var i = 2
        while names.contains("\(base) \(i)") { i += 1 }
        return "\(base) \(i)"
    }

    // Objects: parts blend only with parts of the same object; different objects touch with a clean edge.
    var objectNames: [String] {
        var seen: [String] = []
        for p in doc.parts where !seen.contains(p.group) { seen.append(p.group) }
        return seen
    }
    // every group, by its path from the top, for the inspector's Group picker
    var groupChoices: [(id: String, path: String)] { doc.groups.map { ($0.id, doc.groupPath($0.id)) }.sorted { $0.path < $1.path } }
    func newObjectName() -> String {
        let names = Set(doc.parts.map(\.group))
        var i = 1
        while names.contains("Object \(i)") { i += 1 }
        return "Object \(i)"
    }
    // the old object picker's verbs, on the tree: into the top-level group of that name / into a new one of its own
    func setGroup(_ g: String) { guard let i = selectedIndex else { return }; doc.parts[i].group = g; doc.parts[i].parent = ""; commit() }
    func separateSelected() { guard let i = selectedIndex else { return }; doc.parts[i].group = newObjectName(); doc.parts[i].parent = ""; commit() }
    func setParent(_ gid: String) { guard let i = selectedIndex, doc.groups.contains(where: { $0.id == gid }) else { return }; doc.parts[i].parent = gid; commit() }

    func addPart(_ type: String) {
        var p = Part(type: type)
        p.op = newOp
        // build onto the selected part's object, or start a new one (a fabric is always its own: nothing should melt into it)
        if type != "fabric", let sp = selectedPart { p.parent = sp.parent; p.group = sp.group } else { p.group = newObjectName() }
        let t = camera.target
        p.pos = [r4(t.x), r4(max(t.y, restHeight(type, p.size) + doc.settings.floorY)), r4(t.z)]
        p.name = uniqueName(typeInfo[type]!.label)
        if let i = selectedIndex { doc.parts.insert(p, at: i + 1) } else { doc.parts.append(p) }
        selId = p.id
        commit()
    }
    func duplicate() {
        if selection.count > 1 { duplicateSelection(); return }
        guard let i = selectedIndex else { return }
        var q = doc.parts[i]
        q.id = newId()
        q.name = uniqueName(q.name.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression))
        q.pos[0] = r4(q.pos[0] + 0.15)
        doc.parts.insert(q, at: i + 1)
        selId = q.id
        commit()
    }
    func deleteSelected() {
        if selection.count > 1 {
            let ids = Set(selection)
            doc.parts.removeAll { ids.contains($0.id) }; doc.lights.removeAll { ids.contains($0.part) }   // and lights on them
            select(nil); commit(); return
        }
        guard let i = selectedIndex else { return }
        let gone = doc.parts[i].id
        doc.lights.removeAll { $0.part == gone }
        doc.parts.remove(at: i)
        selId = doc.parts.isEmpty ? nil : doc.parts[min(i, doc.parts.count - 1)].id
        commit()
    }
    func moveSelected(_ dir: Int) { moveNode(dir) }      // earlier / later among its siblings in the tree (Grouping.swift)
    func toggleHidden(_ id: String? = nil) {
        guard let i = (id.flatMap { x in doc.parts.firstIndex { $0.id == x } }) ?? selectedIndex else { return }
        doc.parts[i].hidden.toggle()
        commit()
    }
    func setType(_ type: String) {
        guard let i = selectedIndex, doc.parts[i].type != type, !["mesh", "fabric", "extrude", "revolve"].contains(type), !["mesh", "fabric", "extrude", "revolve"].contains(doc.parts[i].type),
              let info = typeInfo[type] else { return }
        let old = typeInfo[doc.parts[i].type]!.label
        let renamed = doc.parts[i].name.range(of: "^\(old)( \\d+)?$", options: .regularExpression) == nil
        doc.parts[i].type = type
        doc.parts[i].size = info.size
        doc.parts[i].round = info.round ? (doc.parts[i].round > 0 ? doc.parts[i].round : 0.04) : 0
        if !renamed { doc.parts[i].name = uniqueName(info.label) }
        commit()
    }
    // ------------------------------------------------------------ meshes
    func importMesh() {
        let p = NSOpenPanel()
        p.allowedContentTypes = (MeshFile.extensions + PointCloud.extensions).compactMap { UTType(filenameExtension: $0) }
        p.message = "Choose a mesh or a point cloud to bring in: STL, OBJ, PLY, GLB, or points (PLY, XYZ, TXT, CSV, PTS)"
        guard p.runModal() == .OK, let url = p.url else { return }
        if PointCloud.isCloud(url) { importCloud(url); return }
        let parts: [[SIMD3<Float>]]
        do { parts = try MeshFile.loadParts(url) } catch { alert("Couldn't import \(url.lastPathComponent)", error.localizedDescription); return }
        let tris = parts.flatMap { $0 }
        let nt = tris.count / 3
        let a = NSAlert()
        a.messageText = "Import \(url.lastPathComponent)"
        a.informativeText = "\(nt.formatted()) triangles. How fine should its grid be? Finer keeps more detail and takes longer to bake. " +
            "The bake happens once; it is kept on disk after that."
        let res = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 340, height: 26))
        for r in meshResolutions where r >= 256 {
            let mb = Double(MeshBaker.estimateBytes(tris: tris, resolution: r)) / 1e6
            res.addItem(withTitle: "\(r) cells along its longest side (about \(mb < 10 ? String(format: "%.1f", mb) : String(Int(mb.rounded()))) MB)")
            res.lastItem?.tag = r
        }
        res.selectItem(withTag: nt > 400_000 ? 2048 : (nt > 40_000 ? 1024 : 512))
        let up = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        up.addItems(withTitles: ["Y is up (most game and web models)", "Z is up (3D printing, most scans)"])
        up.selectItem(at: url.pathExtension.lowercased() == "stl" ? 1 : 0)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 58))
        box.addSubview(res); box.addSubview(up)
        a.accessoryView = box
        a.addButton(withTitle: "Import")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        addMesh(url: url, parts: parts, resolution: res.selectedItem?.tag ?? 1024, zUp: up.indexOfSelectedItem == 1)
    }
    // a point cloud (PointCloud.swift): its points cleaned and turned into a field like a mesh's when it is baked
    func importCloud(_ url: URL) {
        let c: PointCloud.Cloud
        do { c = try PointCloud.load(url) } catch { alert("Couldn't import \(url.lastPathComponent)", error.localizedDescription); return }
        let a = NSAlert()
        a.messageText = "Import \(url.lastPathComponent)"
        a.informativeText = "A point cloud: \(c.points.count.formatted()) points\(c.normals == nil ? "" : ", with normals"). Stray points are dropped and a " +
            "surface is made through the rest when it is baked. How fine should its grid be?"
        let res = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 340, height: 26))
        for r in meshResolutions where r >= 256 && r <= 2048 { res.addItem(withTitle: "\(r) cells along its longest side"); res.lastItem?.tag = r }
        res.selectItem(withTag: c.points.count > 1_000_000 ? 2048 : (c.points.count > 100_000 ? 1024 : 512))
        let up = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 340, height: 26))
        up.addItems(withTitles: ["Y is up", "Z is up (most scanners)"])
        up.selectItem(at: 1)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 58))
        box.addSubview(res); box.addSubview(up)
        a.accessoryView = box
        a.addButton(withTitle: "Import")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        addMesh(url: url, parts: [c.points], resolution: res.selectedItem?.tag ?? 1024, zUp: up.indexOfSelectedItem == 1)
    }
    // A new mesh part, its longest side 1 unit, standing on the floor, in an object of its own.
    func addMesh(url: URL, parts: [[SIMD3<Float>]]?, resolution: Int, zUp: Bool) {
        var half = SIMD3<Float>(0.5, 0.5, 0.5)
        if let p = parts {
            let (lo, hi) = MeshFile.bounds(p.flatMap { $0 })
            half = simd_max((hi - lo) / 2, SIMD3(repeating: 1e-9))
            if !PointCloud.isCloud(url) { meshes.remember(p, for: url.path) }     // a cloud's points are read again at its bake
        }
        let scale = 0.5 / Double(half.max())
        let ref = MeshRef(id: "m" + String(newId().dropFirst()), name: url.deletingPathExtension().lastPathComponent, file: url.path, resolution: resolution)
        var p = Part(type: "mesh")
        p.mesh = ref.id
        p.name = uniqueName(String(ref.name.prefix(40)))
        p.size = [r4(Double(half.x) * scale), r4(Double(half.y) * scale), r4(Double(half.z) * scale)]
        p.rot = zUp ? [-90, 0, 0] : [0, 0, 0]
        p.blend = 0; p.round = 0; p.color = "#d9d4cc"; p.mat = Mat(rough: 0.45)
        p.group = newObjectName()
        let t = camera.target
        p.pos = [r4(t.x), r4((zUp ? p.size[2] : p.size[1]) + doc.settings.floorY), r4(t.z)]
        var d = doc
        d.meshes.append(ref)
        d.parts.append(p)
        doc = d
        selId = p.id
        commit()
    }
    // ------------------------------------------------------------ SpaceMouse (SpaceMouse.swift)
    // 60 times a second: the cap's six axes move the camera (CAD "object mode": push right and the scene goes right, twist
    // and tilt to orbit, push and pull to zoom), or, with "moves the part" on, the selected part along and around the
    // camera's axes. A part's motion becomes one undo step when the cap comes back to rest.
    private func startSpaceMouse() {
        sm.onButton = { [weak self] in self?.spaceMouseAction($0) }
        if sm.buttonMap.isEmpty { sm.buttonMap = [1: "Frame all", 2: "Toggle camera / part"] }
        sm.start()
        smLast = CACurrentMediaTime()
        smTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.spaceMouseTick() }
    }
    var sm: SpaceMouse = .shared             // the harness swaps in a virtual one (SpaceMouseTests.swift)
    func spaceMouseTick(now tNow: Double? = nil) {
        let now = tNow ?? CACurrentMediaTime()
        let dt = min(now - smLast, 0.05)
        smLast = now
        sm.tick()
        let raw = sm.axes
        guard sm.active else {
            if smWasActive { smWasActive = false; interacting = false; if sm.movesPart && selectedIndex != nil { commit() } }
            return
        }
        if !smWasActive { smWasActive = true; interacting = true }
        // the usual 3Dconnexion feel: a curved response (gentle near the centre, quicker only at full push) and modest
        // speeds; at full deflection: pan 0.4 view-widths a second, zoom about 1.8x a second, turn about 60 degrees a second
        let a: [Double] = raw.map { $0 * abs($0) }
        let k = sm.speed * dt
        let b = camera.basis
        if sm.movesPart, let i = selectedIndex {
            let move = (b.right * a[0] + b.up * a[1] + b.back * a[2]) * (k * max(camera.distance, 0.3) * 0.25)
            for j in 0..<3 { doc.parts[i].pos[j] = r4(doc.parts[i].pos[j] + move[j]) }
            let rotv = (b.right * a[3] + b.up * a[4] + b.back * a[5]) * (k * 1.0)
            let ang = simd_length(rotv)
            if ang > 1e-6 {
                let q = simd_quatd(angle: ang, axis: rotv / ang)
                let R0 = rotationXYZ(doc.parts[i].rot)
                let M0 = simd_double3x3(rows: R0.map { SIMD3($0[0], $0[1], $0[2]) })
                let M1 = simd_double3x3(q) * M0
                let rows = (0..<3).map { r in [M1[0][r], M1[1][r], M1[2][r]] }
                doc.parts[i].rot = eulerXYZ(rows)
            }
        } else {
            var c = camera
            c.target -= (b.right * a[0] + b.up * a[1]) * (k * c.distance * 0.4)
            c.distance = max(0.05, c.distance * exp(-a[2] * k * 0.6))
            c.yaw -= a[4] * k * 1.0
            c.pitch = max(-1.55, min(1.55, c.pitch + a[3] * k * 0.8))
            camera = c.isSane ? c : camera            // never fly the camera somewhere it can't come back from
            if !camera.isSane { frameAll() }
        }
    }
    func spaceMouseAction(_ action: String) {
        switch action {
        case "Frame all": frameAll()
        case "Focus on selected": focusSelected()
        case "Front view": camera.yaw = 0; camera.pitch = 0.08
        case "Back view": camera.yaw = .pi; camera.pitch = 0.08
        case "Right view": camera.yaw = .pi / 2; camera.pitch = 0.08
        case "Top view": camera.pitch = 1.55
        case "Toggle camera / part": sm.movesPart.toggle()
        case "Toggle path-traced": renderMode = renderMode == .path ? .studio : .path
        case "Move handles": gizmoMode = .move
        case "Rotate handles": gizmoMode = .rotate
        case "Size handles": gizmoMode = .size
        case "Undo": undo()
        case "Redo": redo()
        case "Deselect": select(nil)
        default: break
        }
    }

    // ------------------------------------------------------------ plants (Plant.swift)
    static var plantsFolder: URL { folder.appendingPathComponent("plants") }
    func addPlantDialog() {
        let a = NSAlert()
        a.messageText = "Grow a plant"
        a.informativeText = "An L-system grows it; every seed is a different plant of the same kind."
        let kind = NSPopUpButton(frame: NSRect(x: 0, y: 60, width: 300, height: 26))
        for p in plantPresets { kind.addItem(withTitle: "\(p.label): \(p.note)") }
        let seed = NSTextField(frame: NSRect(x: 0, y: 30, width: 120, height: 24))
        seed.stringValue = String(Int.random(in: 1...9999))
        seed.placeholderString = "seed"
        let res = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26))
        for r in [512, 1024, 2048] { res.addItem(withTitle: "\(r) cells"); res.lastItem?.tag = r }
        res.selectItem(withTag: 1024)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 88))
        box.addSubview(kind); box.addSubview(seed); box.addSubview(res)
        a.accessoryView = box
        a.addButton(withTitle: "Grow")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        addPlant(plantPresets[kind.indexOfSelectedItem].key, seed: Int(seed.stringValue) ?? 1, resolution: res.selectedItem?.tag ?? 1024)
    }
    // Grows the plant, writes its meshes, and stands it on the floor where the camera looks: stems and leaves (green) and
    // blossoms (pink), one object. Units are metres, like the rest of a scene.
    func addPlant(_ key: String, seed: Int, resolution: Int) {
        guard let preset = plantPresets.first(where: { $0.key == key }) else { return }
        do {
            let (bodyURL, blossomURL, _) = try PlantGrower.write(preset, seed: seed, to: Self.plantsFolder)
            var d = doc
            let group = newObjectName()
            let t = camera.target
            var newSel: String?
            for (url, color, mat, name) in [(bodyURL, "#5f8a3a", Mat(rough: 0.55), preset.label), (blossomURL, "#e889b5", Mat(rough: 0.5), preset.label + " blossoms")] {
                guard let url, let parts = try? MeshFile.loadParts(url) else { continue }
                let (lo, hi) = MeshFile.bounds(parts.flatMap { $0 })
                let c = (lo + hi) / 2, h = simd_max((hi - lo) / 2, SIMD3(repeating: 1e-4))
                let ref = MeshRef(id: "m" + String(newId().dropFirst()), name: url.deletingPathExtension().lastPathComponent, file: url.path, resolution: resolution)
                meshes.remember(parts, for: url.path)
                var p = Part(type: "mesh")
                p.mesh = ref.id; p.name = uniqueName(name); p.group = group; p.blend = 0; p.color = color; p.mat = mat
                p.size = [r4(Double(h.x)), r4(Double(h.y)), r4(Double(h.z))]
                p.pos = [r4(t.x + Double(c.x)), r4(doc.settings.floorY + Double(c.y)), r4(t.z + Double(c.z))]
                d.meshes.append(ref)
                d.parts.append(p)
                if newSel == nil { newSel = p.id }
            }
            doc = d
            selId = newSel
            commit()
        } catch { alert("Couldn't grow the plant", error.localizedDescription) }
    }

    // ------------------------------------------------------------ architecture (Architecture.swift)
    static var architectureFolder: URL { folder.appendingPathComponent("architecture") }
    func addArchitecture(_ spec: ArchSpec, material: String, resolution: Int) {
        do {
            let url = try ArchBuilder.write(spec, to: Self.architectureFolder)
            let parts = try MeshFile.loadParts(url)
            let (lo, hi) = MeshFile.bounds(parts.flatMap { $0 })
            let c = (lo + hi) / 2, h = simd_max((hi - lo) / 2, SIMD3(repeating: 1e-4))
            let looks: [String: (String, Mat)] = ["Marble": ("#ece6dc", Mat(rough: 0.32, coat: 0.2)), "Stone": ("#e2d6bc", Mat(rough: 0.8)),
                                                  "Brass": ("#dcae58", Mat(rough: 0.24, metal: 1)), "Bronze": ("#a8743f", Mat(rough: 0.35, metal: 1)),
                                                  "Terracotta": ("#b8643c", Mat(rough: 0.85)), "Glass": ("#ffffff", Mat(rough: 0, glass: 1, ior: 1.5)),
                                                  "Gold": ("#ffe39e", Mat(rough: 0.15, metal: 1)), "Silver": ("#e6e8ec", Mat(rough: 0.08, metal: 1))]
            let (color, mat) = looks[material] ?? looks["Marble"]!
            let label: String
            switch ArchKind(rawValue: spec.kind) ?? .column {
            case .column: label = spec.order.capitalized + " column"
            case .vase: label = spec.shape.capitalized
            case .balustrade: label = "Balustrade"
            }
            let ref = MeshRef(id: "m" + String(newId().dropFirst()), name: url.deletingPathExtension().lastPathComponent, file: url.path, resolution: resolution)
            meshes.remember(parts, for: url.path)
            var p = Part(type: "mesh")
            p.mesh = ref.id; p.name = uniqueName(label); p.group = newObjectName(); p.blend = 0; p.color = color; p.mat = mat
            p.size = [r4(Double(h.x)), r4(Double(h.y)), r4(Double(h.z))]
            let t = camera.target
            p.pos = [r4(t.x + Double(c.x)), r4(doc.settings.floorY + Double(c.y)), r4(t.z + Double(c.z))]
            var d = doc
            d.meshes.append(ref)
            d.parts.append(p)
            doc = d
            selId = p.id
            commit()
        } catch { alert("Couldn't build it", error.localizedDescription) }
    }

    func meshRef(_ id: String) -> MeshRef? { doc.meshes.first { $0.id == id } }
    func setMeshResolution(_ id: String, _ r: Int) {
        guard let i = doc.meshes.firstIndex(where: { $0.id == id }), doc.meshes[i].resolution != r else { return }
        doc.meshes[i].resolution = r
        commit()
    }
    // the mesh's own proportions, its longest side `scale` units
    func setMeshScale(_ scale: Double) {
        guard let i = selectedIndex, doc.parts[i].type == "mesh", let v = meshes.volumes[doc.parts[i].mesh] else { return }
        let h = v.grid.half, m = Double(h.max())
        doc.parts[i].size = [Double(h.x), Double(h.y), Double(h.z)].map { r4($0 / m * scale / 2) }
    }

    func applyPreset(_ key: String) {
        guard let i = selectedIndex, let p = preset(key) else { return }
        doc.parts[i].mat = p.mat
        if let c = p.color { doc.parts[i].color = c }
        commit()
    }
    func focusSelected() { if selection.count > 1 { camera.target = selectionPivot } else if let p = selectedPart { camera.target = SIMD3(p.pos[0], p.pos[1], p.pos[2]) } }
    func frameAll() {
        let b = sceneBound(doc.parts)
        guard b.w > 0 else { return }
        camera.target = SIMD3(Double(b.x), Double(b.y), Double(b.z))
        camera.distance = Double(b.w) / sin(camera.fov * .pi / 360) * 1.05
    }

    // ------------------------------------------------------------ files
    static var folder: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Chimera Modeler")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var autosaveURL: URL { folder.appendingPathComponent("autosave.json") }
    static var scenesFolder: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Chimera Modeler")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private var autosaveWork: DispatchWorkItem?
    func scheduleAutosave() {
        autosaveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.autosaveNow() }
        autosaveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
    }
    var autosaveOff = false                  // the UI monkey works on a throwaway scene: the user's autosave is never written
    func autosaveNow() {
        guard !autosaveOff else { return }
        var d = doc
        d.camera = camera.state
        if let data = try? encoded(d) { try? data.write(to: Self.autosaveURL, options: .atomic) }
    }
    func encoded(_ d: SceneDoc) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(d)
    }

    func newScene() {
        guard confirmDiscard() else { return }
        load(emptyScene(), url: nil)
        camera = OrbitCamera()
    }
    func loadBuiltIn(_ s: SceneDoc) {
        guard confirmDiscard() else { return }
        load(s, url: nil)
    }
    func open() {
        guard confirmDiscard() else { return }
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        p.directoryURL = Self.scenesFolder
        guard p.runModal() == .OK, let url = p.url else { return }
        do {
            let s = try JSONDecoder().decode(SceneDoc.self, from: Data(contentsOf: url))
            load(s, url: url)
        } catch {
            alert("Couldn't open \(url.lastPathComponent)", "\(error.localizedDescription)")
        }
    }
    func save(as saveAs: Bool = false) {
        var url = fileURL
        if url == nil || saveAs {
            let p = NSSavePanel()
            p.allowedContentTypes = [.json]
            p.directoryURL = Self.scenesFolder
            p.nameFieldStringValue = (doc.name.isEmpty ? "my-model" : doc.name) + ".json"
            guard p.runModal() == .OK, let u = p.url else { return }
            url = u
        }
        guard let u = url else { return }
        var d = doc
        d.name = u.deletingPathExtension().lastPathComponent
        d.camera = camera.state
        do {
            try encoded(d).write(to: u, options: .atomic)
            doc.name = d.name
            fileURL = u
            dirty = false
            status = "Saved \(u.lastPathComponent)"
        } catch {
            alert("Couldn't save", error.localizedDescription)
        }
    }
    func exportPNG() {
        guard let img = exportImage?() else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.png]
        p.directoryURL = Self.scenesFolder
        p.nameFieldStringValue = (doc.name.isEmpty ? "chimera" : doc.name) + ".png"
        guard p.runModal() == .OK, let u = p.url else { return }
        let rep = NSBitmapImageRep(cgImage: img)
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: u) }
        status = "Saved \(u.lastPathComponent)"
    }
    private func confirmDiscard() -> Bool {
        guard dirty, fileURL != nil else { return true }
        let a = NSAlert()
        a.messageText = "\(doc.name.isEmpty ? "This model" : doc.name) has unsaved changes"
        a.informativeText = "Throw them away?"
        a.addButton(withTitle: "Throw away")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

func r4(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
