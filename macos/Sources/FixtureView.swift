// Chimera Modeler (macOS): the light fixture designer (Fixtures.swift builds them). Pick a fixture, shape it with sliders,
// choose its finish, light and colour, how high the ceiling is, and whether to repeat it as a grid (every 3 feet, say).
import SwiftUI

struct FixtureView: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var spec = FixtureSpec()
    @State private var ceiling = 2.7
    @State private var rows = 1
    @State private var cols = 1
    @State private var every = 3.0
    @State private var feet = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Light fixture").font(.title2.bold())
            Picker("", selection: Binding(get: { spec.kind }, set: { setKind($0) })) {
                ForEach(fixtureKinds, id: \.self) { Text(fixtureLabel[$0] ?? $0).tag($0) }
            }.labelsHidden()
            switch spec.kind {
            case "panel":
                row("Width (m)", $spec.width, 0.15...2.4); row("Length (m)", $spec.depth, 0.15...2.4); row("Depth (m)", $spec.height, 0.03...0.2, digits: 3)
                row("Bezel (m)", $spec.bezel, 0.005...0.08, digits: 3)
                intRow("Cells across", $spec.cellsX, 1...16); intRow("Cells along", $spec.cellsZ, 1...16)
                row("Cell depth (m)", $spec.louver, 0.005...0.08, digits: 3)
                Text("The face glows through an egg-crate grid; the cells are also how the light is sampled (soft shadows).")
                    .font(.caption).foregroundStyle(.secondary)
            case "can":
                row("Opening (m)", $spec.radius, 0.03...0.2, digits: 3); row("Beam (deg)", $spec.beam, 8...60, digits: 0)
            case "pendant":
                row("Shade radius (m)", $spec.radius, 0.06...0.5, digits: 3); row("Hangs down (m)", $spec.drop, 0.1...2.5)
            case "sconce":
                row("Cup radius (m)", $spec.radius, 0.04...0.2, digits: 3)
                Text("Goes on the wall at the view's centre, facing you (+z); light spills up and down the wall.").font(.caption).foregroundStyle(.secondary)
            default:
                intRow("Arms", $spec.arms, 2...16); intRow("Tiers", $spec.tiers, 1...3)
                row("Spread (m)", $spec.armRadius, 0.15...1.2); row("Hangs down (m)", $spec.drop, 0.1...2.5)
            }
            Divider()
            Picker("Finish", selection: $spec.finish) { ForEach(["White", "Black", "Brass", "Chrome", "Bronze"], id: \.self) { Text($0).tag($0) } }
            row("Light (W)", $spec.power, 1...200, digits: 0)
            Picker("Colour", selection: $spec.kelvin) {
                ForEach(kelvinPresets.filter { $0.0 > 0 }, id: \.0) { Text($0.1).tag($0.0) }
            }
            if spec.kind != "sconce" { row("Ceiling height (m)", $ceiling, 2...6) }
            Divider()
            Text("REPEAT AS A GRID").font(.caption2).foregroundStyle(.secondary)
            HStack { Stepper("Rows \(rows)", value: $rows, in: 1...20); Stepper("Columns \(cols)", value: $cols, in: 1...20) }
            HStack {
                Text("Every").foregroundStyle(.secondary)
                TextField("", value: $every, format: .number).frame(width: 60)
                Picker("", selection: $feet) { Text("feet").tag(true); Text("metres").tag(false) }.labelsHidden().frame(width: 90)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button(rows * cols > 1 ? "Add \(rows * cols)" : "Add to Scene") {
                    state.addFixture(spec, mountY: ceiling, rows: rows, cols: cols, spacing: feet ? every * 0.3048 : every)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }.padding(.top, 6)
        }
        .padding(16).frame(width: 400)
    }
    // each kind starts from sensible light: a panel 30 W at 4000 K, a can 12 W at 3000 K, a pendant 15 W, a sconce 8 W, a
    // chandelier 30 W of candle-coloured light (light watts: a household bulb gives about 10-15)
    private func setKind(_ k: String) {
        spec.kind = k
        switch k {
        case "panel": spec.power = 30; spec.kelvin = 4000; spec.finish = "White"
        case "can": spec.power = 12; spec.kelvin = 3000; spec.radius = 0.09; spec.finish = "White"
        case "pendant": spec.power = 15; spec.kelvin = 2700; spec.radius = 0.18; spec.drop = 0.7; spec.finish = "Black"
        case "sconce": spec.power = 8; spec.kelvin = 2700; spec.radius = 0.08; spec.finish = "Brass"
        default: spec.power = 30; spec.kelvin = 1900; spec.drop = 0.6; spec.finish = "Brass"
        }
    }
    private func row(_ label: String, _ v: Binding<Double>, _ r: ClosedRange<Double>, digits: Int = 2) -> some View {
        HStack {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            Slider(value: v, in: r)
            Text(String(format: "%.\(digits)f", v.wrappedValue)).font(.caption.monospacedDigit()).frame(width: 44, alignment: .trailing)
        }
    }
    private func intRow(_ label: String, _ v: Binding<Int>, _ r: ClosedRange<Int>) -> some View {
        row(label, Binding(get: { Double(v.wrappedValue) }, set: { v.wrappedValue = Int($0.rounded()) }), Double(r.lowerBound)...Double(r.upperBound), digits: 0)
    }
}
