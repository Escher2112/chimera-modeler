// Chimera Modeler (macOS): composing a picture like a photographer. Two things for whoever is rendering (a person, or an
// AI agent driving the app from the command line):
//   "Chimera Modeler" --guide                                   the rendering guide: how to render, and the photographer's
//                                                               rules to check every picture against (renderingGuide below)
//   "Chimera Modeler" --frame scene.json --size 3456x2234 [--wallpaper]
//                                                               where every object lands in that picture: thirds, balance,
//                                                               edges, sizes, the horizon; warnings in plain words
// The rules were gathered on 2026-12-06 from photography teaching (sources at the end of the guide). They are guidelines,
// not laws: break one on purpose, never by accident.
import Foundation
import simd

let renderingGuide = """
CHIMERA MODELER: THE RENDERING GUIDE (for people and for AI agents)

You are the photographer. The person tells you what they want to see; you build it, frame it, light it and render it.
Check every picture against the rules below BEFORE the long render, with `--frame`, and look at a small preview first.

HOW TO RENDER (all from the command line; the app does not need to be open)
  "/Applications/Chimera Modeler.app/Contents/MacOS/Chimera Modeler" <command>
  --capture out.png --scene scene.json --size WxH [--path SAMPLES --denoise] [--gentle]
        a picture. Without --path it is the fast studio view; with it, the path tracer (light bouncing, glass, caustics).
        Preview at about 864x558 with 64-128 samples (seconds); final at the screen's exact size with 256-1024 samples.
        --gentle halves the GPU duty so the Mac stays usable (about twice as long).
  --frame scene.json --size WxH [--wallpaper]
        where every object lands in the picture, checked against the rules below.
  --settle scene.json --part NAME [--at X,Y] [--part NAME [--at X,Y] ...] --on FABRIC --size WxH
        drops balls (or any parts) onto a fabric sheet, each into its own dent. With --at, the part is first moved to where
        it will be seen at that spot of the picture: --at 0.333,0.667 puts it on the lower-left thirds point.
  --guide
        this text.
The scene is a JSON file (SCENE-FORMAT.md in the source): parts, materials, lights, camera, settings. Write it with a short
script, so a variation is one changed number. The camera is a position and a target; the lens is 40 degrees tall, so a
wider picture shows more at the sides, never more above and below.

1. WHERE THINGS GO
- Rule of thirds. Divide the frame into three by three. Put the main subject on one of the four crossing points, not in the
  middle; put a horizon on a third line, not across the middle. Dead centre reads as static; a little off centre reads as
  a mistake. Either commit to symmetry, or move it to a third.
- Rule of odds. One, three or five subjects read as a group; two compete, four pair off. Vary their sizes: one clear main
  subject, smaller ones supporting it.
- Triangles. Three subjects on a triangle (big low, others higher and further) give structure without feeling rigid.
- Lead the eye. Lines (waves, edges, a row of tiles, reflections) should run toward the subject, never out of the frame.
  The eye starts at the brightest, biggest, most saturated thing and should travel: give it a second and third stop.
- Visual weight and balance. Big, bright, saturated and sharp are heavy. Balance a heavy subject on one third with
  something lighter on the opposite side or diagonal, or with open space.
- Negative space. Empty, dark space around a subject gives it room and calm. Leave more space on the side it faces.
- Edges. Nothing important touching or cut by the frame's edge; leave breathing room. No mergers: a subject's outline
  should not just touch another's or a line behind it. Overlap clearly, or keep a clear gap.
- Depth. Foreground, middle, background. Things further away smaller and higher in the frame; overlapping shapes and lens
  blur (the "aperture" setting, focused on the main subject) make the picture deep.

2. LIGHT
- Three-point lighting: a key light (the main one), a fill opposite it at 30 to 45 degrees and about half to three
  quarters of its strength (or less, for drama), and a rim or back light that draws a bright edge and separates the
  subject from the background.
- Low key (dark pictures): light the subject, not the background; let the background fall to black so the subject glows.
- Glass and caustics: put a light behind or above glass, so its light comes through and focuses on the surface in front.
  Coloured glass throws coloured light.
- Shiny metal shows the lights it reflects, not its own colour: what it mirrors decides how it looks. Big soft lights
  make broad sheens; small lights make crisp highlights. Any roughness renders clean (the path tracer weighs light
  sampling against reflection); below about 0.045 a surface is a perfect mirror.
- Watch the colour of the light: one temperature for the key (6500 K neutral, 3000 K warm), maybe a cooler or warmer rim.

3. COLOUR
- A small palette reads as a design: one dominant colour, one accent. Complementary accents (blue with amber or orange)
  pull the eye; use different colours on different subjects to walk the eye around the picture.
- Contrast of brightness matters more than contrast of hue: a subject must stand out in black and white too. (Some
  viewers do not see red against green: never let a picture depend on that pair.)

4. DESKTOP BACKGROUNDS (wallpapers)
- Render at the screen's exact size (a 16:10 laptop and a 16:9 monitor frame differently: check both).
- Keep the main subject out of the menu bar (top strip), the Dock (bottom strip) and the desktop icons (right edge): use
  `--frame --wallpaper`. Dark backgrounds are easier on the eye and keep the icons readable.
- Every monitor gets its own picture, composed for its own shape: a vertical monitor is not a cropped landscape. In the
  app, Desktop Backgrounds (shift-command-B) lists each monitor's own pixels; "Compose for it in the 3D view" draws its
  frame over the view, and "Render the Open Scene" renders exactly that frame at that size. Headless: give the scene a
  camera "fov" and render at the monitor's pixels (tools/backgrounds/three_desks.py does three at once).

5. HOW TO WORK
- Preview small, look at it, change ONE thing, preview again. Name what is wrong before fixing it.
- Check the picture as a thumbnail (does it read at a glance?) and at full size (any specks, seams, cut-off edges).
- Run `--frame` before every final render; fix every warning or know why you are ignoring it.
- Say what you changed and why, in a sentence, when you show the picture.

Sources (gathered 2026-12-06): Adobe, composition techniques (adobe.com/creativecloud/photography/technique/composition);
Adorama, 10 composition techniques (adorama.com/alc/basic-photography-composition-techniques); Expert Photography, rule of
odds (expertphotography.com/rule-of-odds-photography); Glass, rule of odds (glass.photo/photography-terms/rule-of-odds);
Adobe, product photography lighting (adobe.com/creativecloud/photography/discover/product-photography).
"""

// where a point lands in a picture of this aspect: x 0 at the left, y 0 at the top; depth in front of the camera
func projectToFrame(_ cam: OrbitCamera, _ p: SIMD3<Double>, aspect: Double) -> (x: Double, y: Double, depth: Double) {
    let b = cam.basis, v = p - cam.position, z = -simd_dot(v, b.back), t = tan(cam.fov * .pi / 360)
    let nx = simd_dot(v, b.right) / (max(z, 1e-6) * t * aspect), ny = simd_dot(v, b.up) / (max(z, 1e-6) * t)
    return ((nx + 1) / 2, (1 - ny) / 2, z)
}

// The framing check. Subjects: what the picture is of (every visible added part except sheets and slabs, which are the
// ground). Sizes and distances are in frame heights (1 = the picture's height), so they read the same at any resolution.
func frameReport(_ doc: SceneDoc, width: Int, height: Int, wallpaper: Bool) -> [String] {
    var cam = OrbitCamera()
    if let c = doc.camera { cam.apply(c) }
    let aspect = Double(width) / Double(max(height, 1)), t = tan(cam.fov * .pi / 360)
    struct S { let name: String; let x, y, r, depth: Double }
    var subs: [S] = []
    for p in doc.parts where !p.hidden && p.op == "add" && p.type != "fabric" && p.boundRadius < 3 {
        let f = projectToFrame(cam, SIMD3(p.pos[0], p.pos[1], p.pos[2]), aspect: aspect)
        guard f.depth > 0 else { continue }
        subs.append(S(name: p.name, x: f.x, y: f.y, r: p.boundRadius / (f.depth * t) / 2, depth: f.depth))
    }
    var out = ["FRAME \(width)x\(height) (\(String(format: "%.3f", aspect)):1), camera \(doc.camera.map { "\($0.pos) -> \($0.target)" } ?? "default")"]
    var warn: [String] = []
    let a1 = 1.0 / 3, a2 = 2.0 / 3
    let thirds: [(Double, Double)] = [(a1, a1), (a2, a1), (a1, a2), (a2, a2)]
    let thirdName = ["upper-left", "upper-right", "lower-left", "lower-right"]
    func zone(_ v: Double) -> String {
        if abs(v - 1.0 / 3) < 0.04 { return "on the first third line" }
        if abs(v - 2.0 / 3) < 0.04 { return "on the second third line" }
        return v < 1.0 / 3 ? "first third" : (v > 2.0 / 3 ? "last third" : (abs(v - 0.5) < 0.06 ? "centre" : "middle third"))
    }
    let sorted = subs.sorted { $0.r > $1.r }
    for (k, s) in sorted.enumerated() {
        // distances measured in frame heights: x is stretched by the aspect
        var d: [Double] = []
        for p in thirds { let dx = (p.0 - s.x) * aspect, dy = p.1 - s.y; d.append((dx * dx + dy * dy).squareRoot()) }
        let best = d.indices.min { d[$0] < d[$1] }!
        out.append(String(format: "  %@%@: at x %.2f, y %.2f (across: %@, down: %@), size %.3f; nearest thirds point %@, %.3f away",
                          k == 0 ? "MAIN " : "", s.name, s.x, s.y, zone(s.x), zone(s.y), s.r, thirdName[best], d[best]))
        let left = s.x * aspect - s.r, right = (1 - s.x) * aspect - s.r, top = s.y - s.r, bottom = 1 - s.y - s.r
        if min(left, right, top, bottom) < 0 { warn.append("\(s.name) is cut by the frame's edge") }
        else if min(left, right, top, bottom) < 0.03 { warn.append("\(s.name) nearly touches the frame's edge: give it room") }
        if k == 0 {
            if abs(s.x - 0.5) * aspect < 0.08 && abs(s.y - 0.5) < 0.08 { warn.append("the main subject (\(s.name)) is in the middle: move it to a thirds point, or make the picture symmetric on purpose") }
            else if abs(s.x - 0.5) * aspect < 0.12 { warn.append("the main subject (\(s.name)) is just off centre across: commit to a third (x 0.33 or 0.67) or to the centre") }
            else if d[best] > 0.09 { out.append(String(format: "    (not on a thirds point: the %@ point is %.3f frame heights away)", thirdName[best], d[best])) }
            if wallpaper && (s.y - s.r < 0.04 || s.y + s.r > 0.9 || s.x + s.r / aspect > 0.88) {
                warn.append("wallpaper: the main subject runs into the menu bar, the Dock or the desktop icons' column")
            }
        }
    }
    if subs.isEmpty { warn.append("nothing to look at: no subjects in front of the camera") }
    if subs.count == 2 || subs.count == 4 { warn.append("\(subs.count) subjects: an even count tends to pair off or compete (rule of odds: 1, 3 or 5), unless grouped on purpose") }
    for i in 0..<sorted.count { for j in (i + 1)..<max(i + 1, sorted.count) {
        let a = sorted[i], b = sorted[j]
        if abs(a.r - b.r) / max(a.r, b.r) < 0.12 { warn.append("\(a.name) and \(b.name) look the same size: let one lead") }
        let gx = (a.x - b.x) * aspect, gy = a.y - b.y
        let gap = (gx * gx + gy * gy).squareRoot() - a.r - b.r
        if abs(gap) < 0.015 { warn.append("\(a.name) and \(b.name) just touch in the picture (a merger): overlap them clearly or part them") }
    } }
    if subs.count >= 2 {   // weight = apparent area
        let w = subs.map { $0.r * $0.r }, tw = w.reduce(0, +)
        var cx = 0.0, cy = 0.0
        for (k, sub) in subs.enumerated() { cx += sub.x * w[k] / tw; cy += sub.y * w[k] / tw }
        out.append(String(format: "  balance: the weight's centre is at x %.2f, y %.2f%@", cx, cy,
                          abs(cx - 0.5) > 0.22 ? " (heavy on one side: answer it with something on the other, or with open space on purpose)" : ""))
    }
    // the horizon: where a level ground would meet the sky, if it is in the picture
    var level = -cam.basis.back; level.y = 0
    let hy = simd_length(level) < 1e-6 ? -1 : projectToFrame(cam, cam.position + simd_normalize(level) * 1e5, aspect: aspect).y
    if hy > 0 && hy < 1 {
        out.append(String(format: "  horizon at y %.2f%@", hy, abs(hy - 0.5) < 0.06 ? " (across the middle: move it to a third)" : ""))
    } else { out.append("  horizon above the frame (looking down: the ground fills the picture)") }
    out.append(warn.isEmpty ? "NO WARNINGS" : "WARNINGS:")
    out += warn.map { "  - " + $0 }
    return out
}
