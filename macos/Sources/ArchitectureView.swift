// Chimera Modeler (macOS): the architecture designer. Pick a column order, a vase or a balustrade, shape it with sliders,
// watch it turn in a live preview (SceneKit), and add it to the scene as a mesh part.
import AppKit
import SceneKit
import SwiftUI

struct ArchitectureView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var spec = ArchSpec()
    @State private var tris: [SIMD3<Float>] = []
    @State private var material = "Marble"
    @State private var resolution = 1024
    private let materials = ["Marble", "Stone", "Brass", "Bronze", "Terracotta", "Glass", "Gold", "Silver"]

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Architecture").font(.title2.bold())
                    Picker("", selection: $spec.kind) {
                        Text("Column").tag(ArchKind.column.rawValue); Text("Vase").tag(ArchKind.vase.rawValue)
                        Text("Balustrade").tag(ArchKind.balustrade.rawValue)
                    }.pickerStyle(.segmented).labelsHidden()
                    switch ArchKind(rawValue: spec.kind) ?? .column {
                    case .column: columnControls
                    case .vase: vaseControls
                    case .balustrade: balustradeControls
                    }
                    Divider().padding(.vertical, 4)
                    Picker("Material", selection: $material) { ForEach(materials, id: \.self) { Text($0).tag($0) } }
                    Picker("Grid", selection: $resolution) {
                        Text("512 cells").tag(512); Text("1024 cells").tag(1024); Text("2048 cells").tag(2048)
                    }.help("finer keeps small details (flutes, volutes, leaves) crisper; it bakes once")
                    Text("\(tris.count / 3) triangles").font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("Cancel") { dismiss() }
                        Spacer()
                        Button("Add to Scene") { state.addArchitecture(spec, material: material, resolution: resolution); dismiss() }
                            .keyboardShortcut(.defaultAction)
                    }.padding(.top, 6)
                }.padding(14)
            }.frame(width: 330)
            Divider()
            ArchPreview(tris: tris).frame(minWidth: 420, minHeight: 520)
        }
        .frame(minWidth: 780, minHeight: 560)
        .onAppear { rebuild() }
        .onChange(of: spec) { _, _ in rebuild() }
    }

    private func rebuild() { tris = ArchBuilder.build(spec).flatMap { $0.1 } }

    private func row(_ label: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, digits: Int = 2) -> some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(width: 100, alignment: .leading)
            Slider(value: v, in: r)
            Text(String(format: "%.\(digits)f", v.wrappedValue)).font(.caption.monospacedDigit()).frame(width: 42, alignment: .trailing)
        }
    }
    private func intRow(_ label: String, _ v: Binding<Int>, _ r: ClosedRange<Int>) -> some View {
        row(label, Binding(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0.rounded()) }), Double(r.lowerBound)...Double(r.upperBound), digits: 0)
    }

    @ViewBuilder private var columnControls: some View {
        Picker("Order", selection: Binding(get: { spec.order }, set: { spec.setOrder($0) })) {
            Text("Tuscan").tag("tuscan"); Text("Doric").tag("doric"); Text("Ionic").tag("ionic"); Text("Corinthian").tag("corinthian")
        }.pickerStyle(.segmented)
        row("Height (m)", $spec.height, 1...10)
        row("Radius (m)", $spec.radius, 0.06...0.8)
        row("Taper", $spec.taper, 0...0.3)
        intRow("Flutes", $spec.flutes, 0...40)
        if spec.flutes > 0 { row("Flute depth", $spec.fluteDepth, 0.01...0.16) }
        Picker("Base", selection: $spec.base) { Text("None").tag("none"); Text("Tuscan").tag("tuscan"); Text("Attic").tag("attic") }
        Toggle("Square plinth", isOn: $spec.plinth)
        if spec.order == "ionic" || spec.order == "corinthian" { row("Volutes", $spec.voluteSize, 0.5...1.6) }
        if spec.order == "corinthian" { intRow("Leaf rows", $spec.leafRows, 1...3) }
    }
    @ViewBuilder private var vaseControls: some View {
        Picker("Shape", selection: Binding(get: { spec.shape }, set: { spec.setShape($0) })) { Text("Urn").tag("urn"); Text("Amphora").tag("amphora"); Text("Krater").tag("krater"); Text("Goblet").tag("goblet") }
            .pickerStyle(.segmented)
        row("Height (m)", $spec.vaseHeight, 0.15...2)
        row("Belly", $spec.belly, 0.05...0.8)
        row("Neck", $spec.neck, 0.03...0.6)
        row("Foot", $spec.foot, 0.03...0.5)
        Toggle("Handles", isOn: $spec.handles)
    }
    @ViewBuilder private var balustradeControls: some View {
        row("Length (m)", $spec.length, 0.5...12)
        intRow("Balusters", $spec.balusters, 2...60)
        row("Height (m)", $spec.railHeight, 0.4...1.6)
    }
}

// the preview: the triangles with flat shading, turning slowly; drag to look around
struct ArchPreview: NSViewRepresentable {
    let tris: [SIMD3<Float>]
    func makeNSView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = SCNScene()
        v.allowsCameraControl = true
        v.autoenablesDefaultLighting = true
        v.backgroundColor = NSColor(calibratedWhite: 0.13, alpha: 1)
        let cam = SCNNode(); cam.camera = SCNCamera(); cam.name = "camera"
        v.scene?.rootNode.addChildNode(cam)
        v.pointOfView = cam
        return v
    }
    func updateNSView(_ v: SCNView, context: Context) {
        guard let root = v.scene?.rootNode else { return }
        root.childNode(withName: "shape", recursively: false)?.removeFromParentNode()
        guard tris.count >= 3 else { return }
        var verts: [SCNVector3] = [], norms: [SCNVector3] = []
        verts.reserveCapacity(tris.count); norms.reserveCapacity(tris.count)
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for t in stride(from: 0, to: tris.count - 2, by: 3) {
            let a = tris[t], b = tris[t + 1], c = tris[t + 2]
            var n = simd_cross(b - a, c - a)
            let l = simd_length(n)
            n = l > 0 ? n / l : SIMD3(0, 1, 0)
            for p in [a, b, c] {
                verts.append(SCNVector3(CGFloat(p.x), CGFloat(p.y), CGFloat(p.z))); norms.append(SCNVector3(CGFloat(n.x), CGFloat(n.y), CGFloat(n.z)))
                lo = simd_min(lo, p); hi = simd_max(hi, p)
            }
        }
        let idx = (0..<Int32(verts.count)).map { $0 }
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: verts), SCNGeometrySource(normals: norms)],
                            elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor(calibratedRed: 0.9, green: 0.87, blue: 0.82, alpha: 1)
        m.roughness.contents = 0.55
        m.isDoubleSided = true                 // the solids are closed; this only hides any slivers seen edge-on
        g.materials = [m]
        let node = SCNNode(geometry: g)
        node.name = "shape"
        let ctr = (lo + hi) / 2
        node.pivot = SCNMatrix4MakeTranslation(CGFloat(ctr.x), CGFloat(ctr.y), CGFloat(ctr.z))
        node.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 24)))
        root.addChildNode(node)
        if let cam = root.childNode(withName: "camera", recursively: false) {
            let size = CGFloat(max(hi.x - lo.x, hi.y - lo.y, hi.z - lo.z))
            cam.position = SCNVector3(0, size * 0.12, size * 1.75)
            cam.camera?.zNear = Double(size) * 0.01
            cam.camera?.zFar = Double(size) * 20
            cam.look(at: SCNVector3(0, 0, 0))
        }
    }
}
