// Chimera Modeler (macOS): designed light fixtures (asked for 2026-12-05: "a softbox... pick the side and the number of
// cells... a box with a frosted pane with an actual grid... change the parameters just like you did with the columns...
// put soft lights every 3 feet in the ceiling... a general chandelier shape, maybe a wall sconce... lights that are easy
// to use"). Each fixture is built from the modeler's own shapes (so it stays live and cheap to draw) plus its lights,
// attached to its housing so they move with it; its parts share one object (they blend only with each other) and one
// group (a click selects the whole fixture). Repeat makes a grid of them, every so many feet or metres.
//
// Choices worth knowing:
// - A panel's glowing face IS its area light, set into the housing behind the egg-crate. A real frosted pane would block
//   the path tracer's aiming at the light (glass is solid to shadow rays), so the room would be lit only by chance: noise.
// - A sconce has an open metal shade (light up and down the wall), not frosted glass, for the same reason.
// Sizes are metres; a fixture's origin is where it mounts (the ceiling for panels, cans, pendants and chandeliers; the
// wall for a sconce, which faces +z).
import Foundation
import simd

let fixtureKinds = ["panel", "can", "pendant", "sconce", "chandelier"]
let fixtureLabel = ["panel": "Ceiling panel (softbox)", "can": "Recessed can", "pendant": "Pendant", "sconce": "Wall sconce", "chandelier": "Chandelier"]
let fixtureFinishes: [String: (String, Mat)] = [
    "White": ("#eeeeea", Mat(rough: 0.45)), "Black": ("#1c1c1e", Mat(rough: 0.4)),
    "Brass": ("#dcae58", Mat(rough: 0.24, metal: 1)), "Chrome": ("#e6e8ec", Mat(rough: 0.05, metal: 1)),
    "Bronze": ("#8a5a32", Mat(rough: 0.35, metal: 1)),
]

struct FixtureSpec: Equatable {
    var kind = "panel"
    var finish = "White"
    var power = 30.0                 // watts of light for the whole fixture
    var kelvin = 4000.0
    // panel: its face, depth, the bezel round the opening, the egg-crate cells and how deep they are
    var width = 0.6, depth = 0.6, height = 0.08, bezel = 0.025, cellsX = 4, cellsZ = 4, louver = 0.03
    // can: the opening's radius; pendant: the shade's radius and how far it hangs; chandelier: arms, its radius, the drop
    var radius = 0.09, drop = 0.6, arms = 6, armRadius = 0.35, tiers = 1
    var beam = 30.0                  // can: the beam's half angle (degrees)
}

enum FixtureBuilder {
    // the fixture's parts and lights, around its mounting point at the origin. Lights carry `part` = the housing's id and a
    // position and turn relative to it (lightWorld places them).
    static func build(_ s: FixtureSpec, name: String) -> (parts: [Part], lights: [Light]) {
        let (col, mat) = fixtureFinishes[s.finish] ?? fixtureFinishes["White"]!
        var parts: [Part] = []
        func part(_ type: String, _ nm: String, _ pos: [Double], _ size: [Double], op: String = "add", rot: [Double] = [0, 0, 0],
                  round: Double = 0, color: String? = nil, m: Mat? = nil) -> Part {
            var p = Part(type: type)
            p.name = "\(name) \(nm)"; p.op = op; p.pos = pos.map(r4); p.size = size.map(r4); p.rot = rot; p.round = round
            p.blend = 0; p.color = color ?? col; p.mat = m ?? mat
            parts.append(p)
            return p
        }
        func light(_ type: String, _ nm: String, on host: Part, at: [Double], power: Double) -> Light {
            var l = Light(type, name: "\(name) \(nm)", pos: [at[0] - host.pos[0], at[1] - host.pos[1], at[2] - host.pos[2]].map(r4), power: r4(power))
            l.kelvin = s.kelvin; l.part = host.id
            return l
        }
        var lights: [Light] = []
        switch s.kind {
        case "panel":
            let hy = -s.height / 2
            let housing = part("box", "housing", [0, hy, 0], [s.width / 2, s.height / 2, s.depth / 2], round: 0.006)
            let iw = s.width / 2 - s.bezel, id = s.depth / 2 - s.bezel, cav = s.louver + 0.006
            _ = part("box", "opening", [0, -s.height + cav / 2 - 0.01, 0], [iw, cav / 2 + 0.01, id], op: "subtract")
            // the egg-crate: thin slats across and along, as deep as the louver, flush with the bezel
            let slat = 0.0025, ly = -s.height + s.louver / 2
            for k in 1..<max(s.cellsX, 1) {
                let x = -iw + 2 * iw * Double(k) / Double(s.cellsX)
                _ = part("box", "slat x\(k)", [x, ly, 0], [slat, s.louver / 2, id])
            }
            for k in 1..<max(s.cellsZ, 1) {
                let z = -id + 2 * id * Double(k) / Double(s.cellsZ)
                _ = part("box", "slat z\(k)", [0, ly, z], [iw, s.louver / 2, slat])
            }
            var l = light("area", "panel", on: housing, at: [0, -s.height + cav - 0.001, 0], power: s.power)
            l.size = [r4(2 * iw * 0.995), r4(2 * id * 0.995)]; l.cells = [max(1, min(16, s.cellsX)), max(1, min(16, s.cellsZ))]
            lights.append(l)
        case "can":
            let trim = part("cylinder", "trim", [0, -0.006, 0], [s.radius + 0.018, 0.006, 0], round: 0.004)
            _ = part("cylinder", "hole", [0, -0.05, 0], [s.radius, 0.06, 0], op: "subtract")
            var l = light("spot", "beam", on: trim, at: [0, -0.006, 0], power: s.power)
            l.cone = s.beam; l.softEdge = min(12, s.beam / 2); l.radius = 0.005
            lights.append(l)
        case "pendant":
            let r = s.radius, h = r * 1.1
            let shadeY = -s.drop - h
            _ = part("capsule", "cord", [0, -s.drop / 2, 0], [0.004, s.drop / 2, 0.004], color: "#1c1c1e", m: Mat(rough: 0.5))
            let shade = part("cone", "shade", [0, shadeY, 0], [r, h, r * 0.28], round: 0)
            _ = part("cone", "shade inside", [0, shadeY - 0.012, 0], [r - 0.008, h, r * 0.28 - 0.008], op: "subtract")
            var l = light("point", "bulb", on: shade, at: [0, shadeY + h * 0.35, 0], power: s.power)
            l.radius = r4(min(0.04, r * 0.25))
            lights.append(l)
        case "sconce":
            _ = part("box", "plate", [0, 0, 0.008], [0.05, 0.1, 0.008], round: 0.004)
            _ = part("capsule", "arm", [0, 0, 0.07], [0.008, 0.06, 0.008], rot: [90, 0, 0])
            let r = s.radius
            let shade = part("cone", "shade", [0, 0, 0.13 + r], [r * 0.45, r * 0.9, r])          // a cup that opens upward
            _ = part("cone", "shade inside", [0, 0.012, 0.13 + r], [r * 0.45 - 0.008, r * 0.9, r - 0.008], op: "subtract")
            var l = light("point", "bulb", on: shade, at: [0, 0.02, 0.13 + r], power: s.power)
            l.radius = r4(min(0.03, r * 0.3))
            lights.append(l)
        default:                                                // chandelier
            let R = s.armRadius
            let stem = part("cylinder", "stem", [0, -s.drop / 2, 0], [0.012, s.drop / 2, 0])
            let bodyY = -s.drop - 0.06
            _ = part("sphere", "body", [0, bodyY, 0], [0.07, 0.07, 0.07])
            let n = max(2, s.arms), each = s.power / Double(n * max(1, s.tiers))
            for t in 0..<max(1, s.tiers) {
                let rr = R * (1 - 0.35 * Double(t)), y = bodyY - 0.02 + 0.14 * Double(t)
                _ = part("torus", "ring \(t + 1)", [0, y, 0], [rr, 0.008, 0])
                for k in 0..<n {
                    let a = 2 * Double.pi * (Double(k) + 0.5 * Double(t)) / Double(n), x = rr * cos(a), z = rr * sin(a)
                    _ = part("capsule", "arm \(t + 1)-\(k + 1)", [x / 2, y, z / 2], [0.006, rr / 2, 0.006], rot: [90, 0, r4(a * 180 / .pi - 90)])
                    _ = part("cylinder", "cup \(t + 1)-\(k + 1)", [x, y + 0.012, z], [0.022, 0.012, 0])
                    _ = part("cylinder", "candle \(t + 1)-\(k + 1)", [x, y + 0.06, z], [0.011, 0.04, 0], color: "#f3eee2", m: Mat(rough: 0.6))
                    var l = light("point", "flame \(t + 1)-\(k + 1)", on: stem, at: [x, y + 0.115, z], power: each)
                    l.radius = 0.012
                    lights.append(l)
                }
            }
        }
        return (parts, lights)
    }
}

extension AppState {
    // Add a fixture (or a rows x cols grid of them, `spacing` metres apart) centred under the view's centre: ceiling fixtures
    // at `mountY` (the ceiling's height), a sconce on the wall plane at the view's centre. Each copy is its own group.
    func addFixture(_ s: FixtureSpec, mountY: Double, rows: Int = 1, cols: Int = 1, spacing: Double = 0.9144) {
        let t = camera.target
        let label = fixtureLabel[s.kind].map { String($0.split(separator: " ").first ?? "Light") } ?? "Light"
        var firstIds: [String] = [], firstGroup = ""
        for r in 0..<max(1, rows) { for c in 0..<max(1, cols) {
            let off = SIMD3((Double(c) - Double(cols - 1) / 2) * spacing, 0, (Double(r) - Double(rows - 1) / 2) * spacing)
            let base = SIMD3(t.x, s.kind == "sconce" ? max(t.y, 1.7) : mountY, t.z) + off
            let name = uniqueName(rows * cols > 1 ? "\(label) \(r + 1)-\(c + 1)" : label)
            var (ps, ls) = FixtureBuilder.build(s, name: name)
            let g = CSGGroup(name: name, closed: true)        // each fixture: an object of its own, one piece
            doc.groups.append(g)
            if firstGroup.isEmpty { firstGroup = g.id }
            for k in ps.indices {
                ps[k].pos = [r4(ps[k].pos[0] + base.x), r4(ps[k].pos[1] + base.y), r4(ps[k].pos[2] + base.z)]
                ps[k].parent = g.id; ps[k].group = name
            }
            doc.parts += ps
            doc.lights += ls
            if firstIds.isEmpty { firstIds = ps.map(\.id) }
        } }
        commit()
        selectGroup(firstGroup, extend: false)
    }
}
