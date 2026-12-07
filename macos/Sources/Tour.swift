// Chimera Modeler (macOS): THE TOUR RECORDER (2026-12-06; asked for 19:22: "pick a scene that's complex... do a
// tutorial. Make a video, record it with subtitles... you could do audio... use one of my voices"). Version 2, 2026-12-07
// (asked for 05:15: "show the actual modeler in action... you actually building some things... a 2D... with the dimensions
// ... then a quick 3D... and then rendering it. The big thing is we need to see the interface").
//
//   "/Applications/Chimera Modeler.app/Contents/MacOS/Chimera Modeler" --tour tour.json --tour-out out.mp4
// RUN THE BINARY FROM A SHELL, never with `open`: the window is photographed with macOS's own `screencapture`, which needs
// the screen-recording permission the shell's terminal already has; launched with `open` the app is its own app to macOS
// privacy and would sit on a permission prompt (and a fresh build reading ~/Documents waits on one too: 2026-12-06 23:30).
// (each value after its own flag: AppKit takes a loose word for a file to open, and then no window opens)
//
// The app plays a scripted tour of itself and writes every frame straight into an H.264 file (AVAssetWriter), subtitles
// drawn on. Time is virtual: each frame advances the clock by 1/fps however long it took to make, so the video is smooth
// whatever the Mac is doing (a path-traced render therefore runs faster in the video than in life: say so on screen).
//
// THE WINDOW, NOT SEEN: the app runs with no Dock icon, never active, never taking the keyboard or the mouse. Its window
// hangs off the bottom-right corner of the sharpest screen, touching it only with its rounded-off (transparent) corner, no
// shadow: nothing of it shows, yet macOS still draws it (a window wholly off every screen is not drawn and can't be
// photographed: tested 2026-12-07). AppKit pulls a titled window back until 40 pt of it is on a screen (it did, in v1 of
// this recorder, onto the edge of a monitor), so for the tour this window's class keeps whatever frame it is given.
// Each frame: the 3D view draws now (final quality), SwiftUI catches up, then `screencapture -l <this window>` photographs
// this one window and nothing else (memory: feedback_screencapture_only_my_rect).
//
// THE POINTER AND THE CLICKS: a pointer is drawn into the video and eased to what it clicks. A click on a button presses it
// through the app's own accessibility (the same as a real click, found by its label); a click in the sketcher sends the
// sketcher's canvas real mouse events at that spot (moves, so snapping shows, then down and up); typing sends real key
// events (into the dimension box when it's open). A few steps the scripted pointer can't do through a real control (a menu,
// a typed field in a SwiftUI form) are "call"s: the same change the control makes, while the pointer clicks the control.
//
// tour.json: { "size": [1920, 1080], "window": [1280, 720], "fps": 30, "captureEvery": 2,
//              "steps": [ { "seconds": 6, "say": "subtitle text", "do": [ actions ] } ] }
// "size" is the video's; "window" the app window's content (default: the video's). captureEvery N: the window photographed
// every Nth frame (the pointer still moves every frame).
// INSTANT actions (at the step's start): {"open": "scene.json"} · {"camera": {"pos": [...], "target": [...], "fov": 40}}
//   (eased over the step) · {"orbit": degrees} · {"select": "part or group name"} · {"deselect": true} ·
//   {"mode": "studio" | "path"} · {"image": "still.png", "zoom": [1, 1.08]} (a full-frame still) · {"title": "big line",
//   "sub": "smaller lines"} (a title card) · {"guides": "thirds" | "off"} · {"full3d": true} (the 3D view alone, full
//   frame) · {"call": "..."} · {"pointer": [x, y]} (place it) · {"pointer": false} (hide it) · {"badge": "text"} (a small
//   label in the top corner for the step, e.g. "sped up") · {"snap": "file.png"} (the window as it is now, saved: for
//   measuring where controls are; window points are half its pixels on a Retina screen) · {"snapSheet": "file.png"} (the
//   drawing sheet drawn by itself, any open box on it included: works with the screen locked) · {"dumpAX": true} (print what
//   accessibility sees; in-process it sees only the window, as SwiftUI builds its tree for assistive apps alone (tested
//   2026-12-07), so controls are clicked "at" measured points, with "call" doing their effect)
// TIMED actions (one after another through the step; "dur" seconds, default 0.7): {"wait": s} ·
//   {"click": "Label"} or {"click": true, "at": [x, y]} (window points from the top-left) or {"sk": [x, y]} (a point in the
//   sketch, in its units; with "near": "point", onto the sketch point nearest it): the pointer goes there and clicks; with "call": "..." the call is the click's effect ·
//   {"move": ...} the same without the click · "double": true on an "sk" click makes it a double-click · {"keys": "80\r", "per": 0.12} typed · {"dim": 40} the pointer to the dimension label showing 40 (with "double":
//   true, a double-click opens it to type) · {"viewTo": [x, y, w, h] | "all", "dur"}
//   the video's view eases onto that part of the window (doesn't hold up the next action) · {"tween": "blend" | "pos" |
//   "size" | "extrude" | a Scene slider (lightAz, lightEl, waterWind, waterFoam, waterChop, waterWaves, exposure), "to": value or [x, y, z], "dur", "from": [x, y], "drag": [x, y]} a value of the selected part eased,
//   the pointer dragging from "from" to "drag" while it does · {"scroll": [x, y], "by": points} a scrolling list scrolled (or "to": an exact position).
// calls: newSketch · tool <name> · fit · finish · extrude <metres> · add <type> · op <add|subtract|intersect|paint> ·
//   size <a b c> · pos <x y z> · blend <v> · round <v> · name <text> · preset <key> · matlike <part> · frame ·
//   render <on|off> · samples <n> · deselect · select <name> · show3D <on|off> · matgroup · constrain <kind> (the sketcher's
//   Constrain buttons: fix, horizontal, ...) · color <#hex> · onhole <y> (stood on the first sketched circle's middle) ·
//   drawing on|off · drawingFit · dimensions on|off · gdt on|off · clickDim <its text, no spaces> (a real click on a
//   dimension's value: its box opens to type in) · setDim <its text, no spaces> <mm> (the same change, without the box).
//   "call" may be a list of calls, made in order.
import AppKit
import AVFoundation
import SwiftUI
import ObjectiveC
import simd

final class TourRecorder {
    struct Step { var seconds: Double; var say: String; var actions: [[String: Any]] }
    static var running: TourRecorder?
    let state: AppState
    let steps: [Step]
    let size: CGSize, windowSize: CGSize, fps: Double
    let captureEvery: Int
    let base: URL
    let out: URL
    private var writer: AVAssetWriter!
    private var input: AVAssetWriterInput!
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor!
    private var frame = 0, stepIndex = -1, stepStartFrame = 0
    private var camFrom: OrbitCamera?, camTo: OrbitCamera?, orbitDeg = 0.0, orbitBase: OrbitCamera?
    private var still: (CGImage, Double, Double)?            // a full-frame still: the image, zoom from, zoom to
    private var card: (String, String)?                      // a title card
    private var full3d = false                               // the 3D view alone, full frame
    private var badge = ""
    private var srt: [String] = []                           // the subtitle file's entries
    private var waits = 0
    // the window, the pointer, the view
    private weak var window: NSWindow?
    private var shot: CGImage?                               // the window's last photograph
    private var shotFrame = -1000
    private let shotURL = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("chimera-tour-\(getpid()).png")
    private var pointer: CGPoint? = nil                      // window points, from the frame's bottom-left
    private var ripples: [(CGPoint, Int)] = []               // clicks: where, and the frame each began
    private var viewRect: CGRect? = nil                      // the part of the window shown (window points); nil = all of it
    private var viewAnim: (from: CGRect, to: CGRect, start: Int, frames: Int)?
    // the step's timed actions
    private var queue: [[String: Any]] = []
    private var active: Running?
    private struct Running { var a: [String: Any]; var start: Int; var frames: Int; var from: CGPoint?; var to: CGPoint?
                             var typed = 0; var tweenFrom: [Double] = []; var scrollFrom: CGFloat = 0; weak var scroll: NSScrollView? }

    init?(state: AppState, script: URL, out: URL) {
        guard let d = try? Data(contentsOf: script), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        self.state = state; self.out = out; base = script.deletingLastPathComponent()
        let s = (j["size"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? [1920, 1080]
        size = CGSize(width: s[0], height: s[1]); fps = (j["fps"] as? NSNumber)?.doubleValue ?? 30
        let ws = (j["window"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? s
        windowSize = CGSize(width: ws[0], height: ws[1])
        captureEvery = max(1, (j["captureEvery"] as? NSNumber)?.intValue ?? 1)
        steps = ((j["steps"] as? [[String: Any]]) ?? []).map {
            Step(seconds: ($0["seconds"] as? NSNumber)?.doubleValue ?? 4, say: $0["say"] as? String ?? "", actions: $0["do"] as? [[String: Any]] ?? [])
        }
    }

    // ------------------------------------------------------------ start: the window parked, the writer open
    func start() {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }) else {
            waits += 1
            if waits % 10 == 0 { print("tour: waiting for the window (\(NSApp.windows.count) windows)") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.start() }; return
        }
        // no Dock icon and not active from here on (set at launch, SwiftUI never opened the window: 2026-12-06)
        NSApp.setActivationPolicy(.accessory)
        NSApp.deactivate()
        window = w
        park(w)
        state.autosaveOff = true
        state.renderer?.forceActive = true                 // the path tracer works though the app is never in front
        try? FileManager.default.removeItem(at: out)
        guard let wr = try? AVAssetWriter(outputURL: out, fileType: .mp4) else { print("tour: can't write \(out.path)"); NSApp.terminate(nil); return }
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
                                       AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 14_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel]]
        let inp = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        inp.expectsMediaDataInRealTime = false
        let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: inp, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width),
            kCVPixelBufferHeightKey as String: Int(size.height)])
        wr.add(inp)
        writer = wr; input = inp; adaptor = ad
        wr.startWriting(); wr.startSession(atSourceTime: .zero)
        TourRecorder.running = self
        print("tour: \(steps.count) steps, \(String(format: "%.1f", steps.reduce(0) { $0 + $1.seconds })) s at \(Int(fps)) fps -> \(out.path)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.tick() }
    }

    // the window off the bottom-right corner of the sharpest screen, touching it only with its clear rounded corner
    private func park(_ w: NSWindow) {
        let sel = #selector(NSWindow.constrainFrameRect(_:to:))
        if let m = class_getInstanceMethod(NSWindow.self, sel), let cls = object_getClass(w) {
            let keep: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, r, _ in r }
            class_replaceMethod(cls, sel, imp_implementationWithBlock(keep), method_getTypeEncoding(m))
        }
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.setContentSize(windowSize)
        let screens = NSScreen.screens
        guard let s = screens.max(by: { $0.backingScaleFactor < $1.backingScaleFactor }) else { return }
        let f = s.frame, sz = w.frame.size, k: CGFloat = 3
        // a corner of the screen, the window outside it but for k points of its own opposite corner (rounded off: clear)
        let tries = [CGPoint(x: f.maxX - k, y: f.minY + k - sz.height), CGPoint(x: f.minX + k - sz.width, y: f.minY + k - sz.height),
                     CGPoint(x: f.maxX - k, y: f.maxY - k), CGPoint(x: f.minX + k - sz.width, y: f.maxY - k)]
        let o = tries.first { o in
            let r = CGRect(origin: o, size: sz)
            return !screens.contains { $0 !== s && $0.frame.intersects(r) }
        } ?? tries[0]
        w.setFrameOrigin(o)
        print("tour: window \(Int(sz.width))x\(Int(sz.height)) pt at \(Int(w.frame.minX)),\(Int(w.frame.minY)) (screen \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height)), scale \(w.backingScaleFactor))")
        if w.frame.origin != o { print("tour: ⚠ the window did not stay where it was put: \(w.frame)") }
    }

    // ------------------------------------------------------------ the clock
    private var totalFrames: Int { Int((steps.reduce(0) { $0 + $1.seconds } * fps).rounded()) }
    private func stepAt(_ f: Int) -> (Int, Int) {        // the step a frame is in, and the frame that step started on
        var acc = 0
        for (i, s) in steps.enumerated() { let n = Int((s.seconds * fps).rounded()); if f < acc + n { return (i, acc) }; acc += n }
        return (steps.count - 1, acc)
    }
    private func ease(_ t: Double) -> Double { let t = max(0, min(1, t)); return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    private func tick() {
        if frame >= totalFrames { finish(); return }
        let (si, s0) = stepAt(frame)
        if si != stepIndex { stepIndex = si; stepStartFrame = s0; begin(steps[si], startFrame: s0) }
        let st = steps[si]
        let n = max(1.0, st.seconds * fps), t = Double(frame - stepStartFrame) / n
        let e = ease(t)
        if let a = camFrom, let b = camTo {
            var c = a
            c.target = a.target + (b.target - a.target) * e
            c.distance = a.distance + (b.distance - a.distance) * e
            var dy = b.yaw - a.yaw; while dy > .pi { dy -= 2 * .pi }; while dy < -.pi { dy += 2 * .pi }
            c.yaw = a.yaw + dy * e; c.pitch = a.pitch + (b.pitch - a.pitch) * e; c.fov = a.fov + (b.fov - a.fov) * e
            state.camera = c
        }
        if let o = orbitBase, orbitDeg != 0 { var c = o; c.yaw = o.yaw + orbitDeg * .pi / 180 * e; state.camera = c }
        runTimed()
        // let SwiftUI lay the views out, then draw the frame
        DispatchQueue.main.async {
            self.writeFrame(t: t, step: st)
            self.frame += 1
            if self.frame % 150 == 0 { print("tour: frame \(self.frame) of \(self.totalFrames)") }
            DispatchQueue.main.async { self.tick() }
        }
    }

    private func begin(_ st: Step, startFrame: Int) {
        camFrom = nil; camTo = nil; orbitDeg = 0; orbitBase = nil; still = nil; card = nil; full3d = false; badge = ""
        if let a = active { complete(a); active = nil }          // a step's leftovers finish at once, never carried over
        for a in queue { if let r = startTimed(a) { complete(r) } }
        queue = []
        let timedKeys: Set<String> = ["wait", "click", "move", "sk", "dim", "keys", "viewTo", "tween", "scroll"]   // ("zoom" is a still's)
        for a in st.actions {
            if !timedKeys.isDisjoint(with: a.keys) { queue.append(a); continue }
            if let p = a["open"] as? String, let d = try? Data(contentsOf: resolve(p)), let doc = try? JSONDecoder().decode(SceneDoc.self, from: d) {
                state.sketcher = nil
                state.load(doc, url: nil); state.bakes.bakeAllNow()
            }
            if let c = a["camera"] as? [String: Any], let pos = c["pos"] as? [Double], let tg = c["target"] as? [Double] {
                var to = state.camera; to.set(pos: pos, target: tg); to.fov = (c["fov"] as? Double) ?? to.fov
                camFrom = state.camera; camTo = to
            }
            if let deg = a["orbit"] as? Double { orbitDeg = deg; orbitBase = state.camera }
            if let n = a["select"] as? String { selectNamed(n) }
            if a["deselect"] != nil { state.select(nil) }
            if let m = a["mode"] as? String { state.renderMode = m == "path" ? .path : .studio }
            if let g = a["guides"] as? String { state.guides = AppState.Guides(); if g == "thirds" { state.guides.thirds = true } }
            if let f = a["image"] as? String, let src = CGImageSourceCreateWithURL(resolve(f) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                let z = (a["zoom"] as? [Double]) ?? [1, 1]
                still = (img, z[0], z.count > 1 ? z[1] : z[0])
            }
            if let t = a["title"] as? String { card = (t, a["sub"] as? String ?? "") }
            if a["full3d"] as? Bool == true { full3d = true }
            calls(a["call"])
            if let p = a["pointer"] as? [Double], p.count == 2 { pointer = fromTop(p) } else if a["pointer"] as? Bool == false { pointer = nil }
            if let b = a["badge"] as? String { badge = b }
            if a["dumpAX"] != nil { dumpAX() }
            if let f = a["snap"] as? String, let img = grabWindow(), let d = CGImageDestinationCreateWithURL(resolve(f) as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)       // the window as it is now, for measuring
            }
            // the drawing sheet drawn by itself into a picture, the boxes open on it included: needs no screen (works with
            // the screen locked, where the window can't be photographed)
            if let f = a["snapSheet"] as? String, let cv = state.drawing?.canvas, let rep = cv.bitmapImageRepForCachingDisplay(in: cv.bounds) {
                cv.cacheDisplay(in: cv.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: resolve(f))
            }
        }
        // the subtitle file: this step's line, from its start to its end
        if !st.say.isEmpty {
            func ts(_ f: Int) -> String { let ms = Int(Double(f) / fps * 1000); return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000) }
            let endF = startFrame + Int((st.seconds * fps).rounded())
            let pieces = chunks(st.say)
            for (k, chunk) in pieces.enumerated() {
                let a = startFrame + (endF - startFrame) * k / pieces.count, b = startFrame + (endF - startFrame) * (k + 1) / pieces.count
                srt.append("\(srt.count + 1)\n\(ts(a)) --> \(ts(b))\n\(chunk)\n")
            }
        }
    }
    private func resolve(_ p: String) -> URL { p.hasPrefix("/") ? URL(fileURLWithPath: p) : base.appendingPathComponent(p) }
    // a step's words in pieces of two lines at most, shown one after another over the step
    private func chunks(_ s: String) -> [String] {
        let words = s.split(separator: " ").map(String.init)
        var out: [String] = [], cur = ""
        for w in words {
            if (cur + " " + w).count > 84 && !cur.isEmpty { out.append(cur); cur = w } else { cur = cur.isEmpty ? w : cur + " " + w }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }
    private func selectNamed(_ n: String) {
        if let g = state.doc.groups.first(where: { $0.name == n }) { state.selectGroup(g.id, extend: false) }
        else if let p = state.doc.parts.first(where: { $0.name == n }) { state.clickPartItself(p.id, extend: false) }
    }

    // ------------------------------------------------------------ the timed actions
    private func runTimed() {
        var guardCount = 0
        while guardCount < 50 {
            guardCount += 1
            if active == nil {
                guard !queue.isEmpty else { return }
                active = startTimed(queue.removeFirst())
                continue
            }
            guard var r = active else { return }
            let p = r.frames > 0 ? Double(frame - r.start) / Double(r.frames) : 1
            update(&r, min(1, p))
            active = r
            if frame >= r.start + r.frames { complete(r); active = nil; continue }
            return
        }
    }
    private func startTimed(_ a: [String: Any]) -> Running? {
        let dur = (a["dur"] as? Double) ?? (a["wait"] as? Double) ?? 0.7
        var r = Running(a: a, start: frame, frames: Int((dur * fps).rounded()), from: pointer, to: nil)
        if a["click"] != nil || a["move"] != nil || a["sk"] != nil || a["dim"] != nil {
            r.to = target(a)
            if r.to == nil { print("tour: ⚠ can't find \(a["click"] ?? a["move"] ?? "the target")"); r.frames = 0 }
            if r.from == nil, let to = r.to { r.from = CGPoint(x: to.x + 120, y: to.y - 90) }
        }
        if let k = a["keys"] as? String { r.frames = Int((Double(k.count) * ((a["per"] as? Double) ?? 0.12) * fps).rounded()) }
        if let z = a["viewTo"] {
            let to: CGRect? = (z as? String) == "all" ? nil : (z as? [Double]).flatMap { $0.count == 4 ? rectFromTop($0) : nil }
            viewAnim = (from: currentView(), to: to ?? fullView(), start: frame, frames: max(1, Int((dur * fps).rounded())))
            r.frames = 0                                        // the zoom runs on while the next action starts
        }
        if let tw = a["tween"] as? String {
            r.tweenFrom = tweenValue(tw)
            if let f = a["from"] as? [Double], f.count == 2 { r.from = fromTop(f); pointer = r.from; ripples.append((r.from!, frame)) }
            if let d = a["drag"] as? [Double], d.count == 2 { r.to = fromTop(d) }
        }
        if let sp = a["scroll"] as? [Double], sp.count == 2, let w = window {
            let p = fromTop(sp)
            if let sv = scrollView(at: p, in: w.contentView) { r.scroll = sv; r.scrollFrom = sv.contentView.bounds.origin.y }
        }
        return r
    }
    private func update(_ r: inout Running, _ p: Double) {
        let e = ease(p)
        if let a = r.from, let b = r.to {
            pointer = CGPoint(x: a.x + (b.x - a.x) * e, y: a.y + (b.y - a.y) * e)
            if r.a["sk"] != nil || r.a["dim"] != nil, let pt = pointer { canvasEvent(.mouseMoved, at: pt) }
        }
        if let k = r.a["keys"] as? String {
            let chars = Array(k), want = min(chars.count, Int((p * Double(chars.count)).rounded(.down)) + (p >= 1 ? 0 : 0))
            while r.typed < want { type(chars[r.typed]); r.typed += 1 }
        }
        if let tw = r.a["tween"] as? String { setTween(tw, from: r.tweenFrom, to: r.a["to"], e) }
        // "to": an exact scroll position (the panels keep theirs across selections, so a relative "by" drifts)
        // (measured from the list's top: under the toolbar a panel at rest sits at -contentInsets.top, not 0)
        if let sv = r.scroll, let by = (r.a["to"] as? Double).map({ $0 - Double(sv.contentInsets.top) - Double(r.scrollFrom) }) ?? (r.a["by"] as? Double) {
            let y = r.scrollFrom + CGFloat(by * e)
            sv.contentView.scroll(to: NSPoint(x: sv.contentView.bounds.origin.x, y: y)); sv.reflectScrolledClipView(sv.contentView)
        }
    }
    private func complete(_ r: Running) {
        var r = r
        update(&r, 1)
        if let k = r.a["keys"] as? String { let chars = Array(k); while r.typed < chars.count { type(chars[r.typed]); r.typed += 1 } }
        let onCanvas = r.a["sk"] != nil || r.a["dim"] != nil
        let isClick = r.a["click"] != nil || (onCanvas && r.a["move"] == nil)
        guard isClick, let at = r.to else { return }
        ripples.append((at, frame))
        if onCanvas {
            let n = r.a["double"] as? Bool == true ? 2 : 1          // "double": a double-click (a dimension's value opens to type)
            canvasEvent(.mouseMoved, at: at); canvasEvent(.leftMouseDown, at: at, clicks: n); canvasEvent(.leftMouseUp, at: at, clicks: n)
            calls(r.a["call"])
        } else if r.a["call"] != nil { calls(r.a["call"]) }
        else if let label = r.a["click"] as? String, let el = findAX(label)?.1 {
            if !el.accessibilityPerformPress() { print("tour: ⚠ \(label) didn't take the press") }
        }
    }
    // where an action points, in window points from the frame's bottom-left
    private func target(_ a: [String: Any]) -> CGPoint? {
        if let at = a["at"] as? [Double], at.count == 2 { return fromTop(at) }
        if let sk = a["sk"] as? [Double], sk.count == 2, let c = state.sketcher, let cv = c.canvas {
            let u = sketchUnits[c.units]?.0 ?? 0.001
            var w = SIMD2(sk[0] * u, sk[1] * u)
            // "near": "point": onto the sketch's nearest point (where the solver has put it), within 4 units
            if a["near"] as? String == "point", let q = c.sketch.points.min(by: { simd_length(SIMD2($0.x, $0.y) - w) < simd_length(SIMD2($1.x, $1.y) - w) }),
               simd_length(SIMD2(q.x, q.y) - w) < 4 * u { w = SIMD2(q.x, q.y) }
            return cv.convert(cv.S(w), to: nil)
        }
        // "dim": a dimension's value label, found by its value (in the sketch's units)
        if let v = a["dim"] as? Double, let c = state.sketcher, let cv = c.canvas {
            let u = sketchUnits[c.units]?.0 ?? 0.001
            if let k = c.sketch.constraints.first(where: { ["distance", "length", "dx", "dy", "radius", "diameter"].contains($0.kind) && abs(abs($0.value) / u - v) < 0.01 }),
               let r = cv.labelRect(k.id) { return cv.convert(CGPoint(x: r.midX, y: r.midY), to: nil) }
            return nil
        }
        if let label = (a["click"] ?? a["move"]) as? String, let (r, _) = findAX(label) {
            let off = (a["offset"] as? [Double]) ?? [0, 0]
            return CGPoint(x: r.midX + off[0], y: r.midY - off[1])
        }
        return nil
    }
    private func fromTop(_ p: [Double]) -> CGPoint { CGPoint(x: p[0], y: Double(window?.frame.height ?? windowSize.height) - p[1]) }
    private func rectFromTop(_ r: [Double]) -> CGRect { CGRect(x: r[0], y: Double(window?.frame.height ?? windowSize.height) - r[1] - r[3], width: r[2], height: r[3]) }

    // real events into the sketcher's canvas
    private func canvasEvent(_ type: NSEvent.EventType, at p: CGPoint, clicks: Int = 1) {
        guard let w = window, let cv = state.sketcher?.canvas,
              let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: type == .leftMouseDown ? 1 : 0) else { return }
        switch type {
        case .leftMouseDown: cv.mouseDown(with: e)
        case .leftMouseUp: cv.mouseUp(with: e)
        default: cv.mouseMoved(with: e)
        }
    }
    // a key: into the box being typed in, else the sketcher's canvas
    private func type(_ ch: Character) {
        guard let w = window else { return }
        let s = String(ch)
        if let tv = w.firstResponder as? NSTextView {
            if ch == "\r" { tv.doCommand(by: #selector(NSResponder.insertNewline(_:))) }
            else if ch == "\u{1b}" { tv.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
            else { tv.insertText(s, replacementRange: tv.selectedRange()) }
            return
        }
        guard let cv = state.sketcher?.canvas else { return }
        let code: UInt16 = ch == "\r" ? 36 : (ch == "\u{1b}" ? 53 : 0)
        let shift = ch.isUppercase
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: w.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s.lowercased(), isARepeat: false, keyCode: code) {
            cv.keyDown(with: e)
        }
    }

    // ------------------------------------------------------------ calls: what a control does, done directly
    private func calls(_ x: Any?) { if let c = x as? String { call(c) } else if let cs = x as? [String] { cs.forEach(call) } }
    private func call(_ c: String) {
        let w = c.split(separator: " ").map(String.init)
        guard let verb = w.first else { return }
        let nums = w.dropFirst().compactMap { Double($0) }
        let sel = state.selectedIndex
        switch verb {
        case "newSketch": state.newSketch("extrude", plane: w.count > 1 ? w[1] : "floor")
        case "tool": if w.count > 1, let t = SketchTool(rawValue: w[1]) { state.sketcher?.tool = t }
        case "fit": state.sketcher?.canvas?.fit()
        case "finish": state.sketcher?.finish()
        case "show3D": state.sketcher?.show3D = w.count > 1 && w[1] == "on"
        case "extrude":
            let id = state.sketcher?.partId ?? state.selId
            if let v = nums.first, let i = state.doc.parts.firstIndex(where: { $0.id == id }) {
                var e = state.doc.parts[i].extrude ?? ExtrudeSpec(); e.d1 = v; state.doc.parts[i].extrude = e
                state.doc.parts[i].fitToSketch(); state.commit()
            }
        case "add": if w.count > 1 { state.addPart(w[1]) }
        case "op": if let i = sel, w.count > 1 { state.doc.parts[i].op = w[1]; state.commit() }
        case "size": if let i = sel, nums.count == 3 { state.doc.parts[i].size = nums; state.commit() }
        case "pos": if let i = sel, nums.count == 3 { state.doc.parts[i].pos = nums; state.commit() }
        case "blend": if let i = sel, let v = nums.first { state.doc.parts[i].blend = v; state.commit() }
        case "round": if let i = sel, let v = nums.first { state.doc.parts[i].round = v; state.commit() }
        case "name": if let i = sel, w.count > 1 { state.doc.parts[i].name = w.dropFirst().joined(separator: " "); state.commit() }
        case "preset": if w.count > 1 { state.applyPreset(w[1]) }
        case "matlike":
            if let i = sel, w.count > 1, let src = state.doc.parts.first(where: { $0.name == w.dropFirst().joined(separator: " ") }) {
                state.doc.parts[i].mat = src.mat; state.doc.parts[i].color = src.color; state.doc.parts[i].material = src.material; state.commit()
            }
        case "frame": state.frameAll()
        case "render": state.renderMode = (w.count > 1 && w[1] == "off") ? .studio : .path
        case "samples": if let v = nums.first { state.doc.settings.maxSamples = v; state.commit() }
        case "deselect": state.select(nil)
        case "drawing": if (w.count > 1 && w[1] == "off") == (state.drawing != nil) { state.toggleDrawing() }   // drawing on / off
        case "drawingFit": state.drawing?.canvas?.fit()
        case "dimensions": state.drawing?.dimensionsOn = !(w.count > 1 && w[1] == "off")     // dimensions on / off
        case "gdt": state.drawing?.gdtOn = !(w.count > 1 && w[1] == "off")
        case "deviation":                                  // deviation <reference part's name> [full scale, mm] · deviation off · deviation measure
            if w.count > 1 && w[1] == "off" { state.deviation = nil }
            else if w.count > 1 && w[1] == "measure" { state.measureDeviation() }
            else if w.count > 1, let p = state.doc.parts.first(where: { $0.name == w[1] }) {
                state.deviation = AppState.Deviation(ref: p.id, rangeMM: w.count > 2 ? Double(w[2]) ?? 1 : 1)
            } else { print("tour: ⚠ no part \(w.dropFirst().joined(separator: " "))") }
        case "clickDim":                                   // clickDim <text it shows, no spaces>: a real click on its value
            if w.count > 1, let dc = state.drawing, let cv = dc.canvas, let win = window,
               let i = dc.dims.firstIndex(where: { $0.text.replacingOccurrences(of: " ", with: "") == w[1] }),
               let (_, r) = dc.hits.first(where: { $0.0 == i }),
               let e = NSEvent.mouseEvent(with: .leftMouseDown, location: cv.convert(CGPoint(x: r.midX, y: r.midY), to: nil), modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 1) {
                pointer = cv.convert(CGPoint(x: r.midX, y: r.midY), to: nil)
                cv.mouseDown(with: e)
            } else { print("tour: ⚠ no clickable dimension \(w.dropFirst().joined(separator: " "))") }
        case "setDim":                                     // setDim <text it shows, no spaces> <new value, mm>
            if w.count > 2, let dc = state.drawing, let v = Double(w[2]), let i = dc.dims.firstIndex(where: { $0.text.replacingOccurrences(of: " ", with: "") == w[1] }) {
                dc.setDimension(i, mm: v)
            } else { print("tour: ⚠ no dimension \(w.dropFirst().joined(separator: " "))") }
        case "constrain": if w.count > 1 { state.sketcher?.constrainSelection(w[1]) }
        case "dumpSketch":                                 // for writing tours: what the sketch holds now
            if let c = state.sketcher {
                let sk = c.sketch, u = sketchUnits[c.units]?.0 ?? 0.001
                print("tour: sketch dof \(c.report.dof) converged \(c.report.converged)")
                for q in sk.points { print(String(format: "tour:  %@ (%.2f, %.2f)%@", q.id, q.x / u, q.y / u, q.fixed ? " fixed" : "")) }
                for k in sk.curves { print("tour:  \(k.id) \(k.kind) \(k.p)") }
                for k in sk.constraints { print("tour:  \(k.id) \(k.kind) \(k.refs) \(k.value)") }
            }
        case "color": if let i = sel, w.count > 1 { state.doc.parts[i].color = w[1]; state.commit() }
        case "matgroup":                                   // the selected part's colour and material onto every part in its group
            if let i = sel {
                let src = state.doc.parts[i]
                for j in state.doc.parts.indices where state.doc.parts[j].parent == src.parent && state.doc.parts[j].group == src.group {
                    state.doc.parts[j].mat = src.mat; state.doc.parts[j].color = src.color; state.doc.parts[j].material = src.material
                }
                state.commit()
            }
        case "onhole":
            // the selected part stood on the middle of the first circle in the first sketched part (drawn on the floor:
            // the sketch's x is the world's x, its y the world's -z), at height y
            if let i = sel, let y = nums.first, let host = state.doc.parts.first(where: { $0.sketch?.curves.contains { $0.kind == "circle" } == true }),
               let sk = host.sketch, let c = sk.curves.first(where: { $0.kind == "circle" }) {
                let o = sk.P(c.p[0])
                state.doc.parts[i].pos = [host.pos[0] + o.x, y, host.pos[2] - o.y]; state.commit()
            }
        case "select": if w.count > 1 { selectNamed(w.dropFirst().joined(separator: " ")) }
        default: print("tour: ⚠ unknown call \(c)")
        }
    }
    // the scene's own sliders a tween can move (the Scene panel)
    private let sceneKeys: [String: WritableKeyPath<Settings, Double>] = ["lightAz": \.lightAz, "lightEl": \.lightEl, "waterWind": \.waterWind,
        "waterFoam": \.waterFoam, "waterChop": \.waterChop, "waterWaves": \.waterWaves, "exposure": \.exposure]
    private func tweenValue(_ k: String) -> [Double] {
        if let kp = sceneKeys[k] { return [state.doc.settings[keyPath: kp]] }
        guard let i = state.selectedIndex else { return [] }
        let p = state.doc.parts[i]
        switch k {
        case "blend": return [p.blend]
        case "pos": return p.pos
        case "size": return p.size
        case "extrude": return [p.extrude?.d1 ?? 0]
        default: return []
        }
    }
    private func setTween(_ k: String, from: [Double], to: Any?, _ e: Double) {
        let t: [Double] = (to as? [Double]) ?? ((to as? Double).map { [$0] } ?? [])
        guard t.count == from.count, !t.isEmpty else { return }
        let v = zip(from, t).map { $0 + ($1 - $0) * e }
        if let kp = sceneKeys[k] {                            // a Scene panel slider: the light, the sea
            state.doc.settings[keyPath: kp] = v[0]
            state.touch(); state.publishPanels(); if e >= 1 { state.commit() }
            return
        }
        guard let i = state.selectedIndex else { return }
        switch k {
        case "blend": state.doc.parts[i].blend = v[0]
        case "pos": state.doc.parts[i].pos = v
        case "size": state.doc.parts[i].size = v
        case "extrude": var x = state.doc.parts[i].extrude ?? ExtrudeSpec(); x.d1 = v[0]; state.doc.parts[i].extrude = x; state.doc.parts[i].fitToSketch()
        default: return
        }
        state.touch()
        if e >= 1 { state.commit() }
    }

    // ------------------------------------------------------------ accessibility: the app's own controls, found by label
    private func axNodes() -> [(String, CGRect, NSAccessibilityProtocol)] {
        guard let w = window else { return [] }
        var out: [(String, CGRect, NSAccessibilityProtocol)] = []
        func walk(_ x: Any, _ depth: Int) {
            guard depth < 40, let e = x as? NSAccessibilityProtocol else { return }
            let label = [e.accessibilityLabel(), e.accessibilityTitle(), e.accessibilityValue() as? String].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " | ")
            let r = e.accessibilityFrame()
            if !label.isEmpty, r.width > 0 { out.append((label, w.convertFromScreen(r), e)) }
            for c in e.accessibilityChildren() ?? [] { walk(c, depth + 1) }
        }
        walk(w, 0)
        return out
    }
    // exact label first, then one that starts with it, then one that contains it
    private func findAX(_ label: String) -> (CGRect, NSAccessibilityProtocol)? {
        let n = axNodes(), l = label.lowercased()
        let parts = { (s: String) in s.lowercased().components(separatedBy: " | ") }
        if let x = n.first(where: { parts($0.0).contains(l) }) { return (x.1, x.2) }
        if let x = n.first(where: { parts($0.0).contains { $0.hasPrefix(l) } }) { return (x.1, x.2) }
        if let x = n.first(where: { $0.0.lowercased().contains(l) }) { return (x.1, x.2) }
        return nil
    }
    private func dumpAX() {
        let h = window?.frame.height ?? 0
        for (l, r, e) in axNodes() { print(String(format: "tour: ax %@ [%.0f %.0f %.0f %.0f] %@", e.accessibilityRole()?.rawValue ?? "?", r.minX, h - r.maxY, r.width, r.height, l)) }
    }
    private func scrollView(at p: CGPoint, in v: NSView?) -> NSScrollView? {
        guard let v else { return nil }
        for s in v.subviews.reversed() {
            if let f = scrollView(at: p, in: s) { return f }
        }
        if let sv = v as? NSScrollView, sv.convert(sv.bounds, to: nil).contains(p) { return sv }
        return nil
    }

    // ------------------------------------------------------------ the view onto the window
    // where the window goes in the video: above a band kept for the subtitles
    private var contentRect: CGRect { CGRect(x: 0, y: 104, width: size.width, height: size.height - 104 - 8) }
    private func fullView() -> CGRect {
        let wf = window?.frame.size ?? windowSize
        return aspectFit(CGRect(origin: .zero, size: wf))
    }
    // a window region widened (never cut) to the content rect's shape, round its middle
    private func aspectFit(_ r: CGRect) -> CGRect {
        let cr = contentRect, want = cr.width / cr.height
        var o = r
        if r.width / r.height < want { let w = r.height * want; o = CGRect(x: r.midX - w / 2, y: r.minY, width: w, height: r.height) }
        else { let h = r.width / want; o = CGRect(x: r.minX, y: r.midY - h / 2, width: r.width, height: h) }
        return o
    }
    private func currentView() -> CGRect {
        if let a = viewAnim {
            let e = ease(Double(frame - a.start) / Double(a.frames))
            let f = aspectFit(a.from), t = aspectFit(a.to)
            return CGRect(x: f.minX + (t.minX - f.minX) * e, y: f.minY + (t.minY - f.minY) * e,
                          width: f.width + (t.width - f.width) * e, height: f.height + (t.height - f.height) * e)
        }
        return aspectFit(viewRect ?? fullView())
    }
    private func toFrame(_ p: CGPoint, view: CGRect) -> CGPoint {
        let cr = contentRect, k = cr.width / view.width
        return CGPoint(x: cr.minX + (p.x - view.minX) * k, y: cr.minY + (p.y - view.minY) * k)
    }

    // ------------------------------------------------------------ the window photographed
    private func grabWindow() -> CGImage? {
        guard let w = window else { return nil }
        // the 3D view drawn now, at final quality (not "moving"), and SwiftUI caught up
        state.lastTouch = 0
        if let r = state.renderer, let mv = r.view, mv.window === w { r.draw(in: mv) }
        CATransaction.flush()
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l\(w.windowNumber)", shotURL.path]
        do { try p.run() } catch { print("tour: ⚠ screencapture: \(error)"); return nil }
        p.waitUntilExit()
        guard p.terminationStatus == 0, let src = CGImageSourceCreateWithURL(shotURL as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            print("tour: ⚠ no picture of the window (status \(p.terminationStatus))"); return nil
        }
        return img
    }

    // ------------------------------------------------------------ a frame
    private func writeFrame(t: Double, step: Step) {
        let W = Int(size.width), H = Int(size.height)
        guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        ctx.interpolationQuality = .high
        if let (img, z0, z1) = still {                      // a full-frame still, slowly drawing in
            let z = z0 + (z1 - z0) * t
            let s = max(CGFloat(W) / CGFloat(img.width), CGFloat(H) / CGFloat(img.height)) * CGFloat(z)
            let dw = CGFloat(img.width) * s, dh = CGFloat(img.height) * s
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            ctx.draw(img, in: CGRect(x: (CGFloat(W) - dw) / 2, y: (CGFloat(H) - dh) / 2, width: dw, height: dh))
            return finishFrame(ctx, t: t, step: step, band: false)
        }
        if let (title, sub) = card {
            ctx.setFillColor(CGColor(red: 0.05, green: 0.055, blue: 0.07, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            drawText(ctx, title, size: 84, weight: .semibold, rect: CGRect(x: 120, y: CGFloat(H) * 0.48, width: CGFloat(W) - 240, height: 200), centred: true)
            drawText(ctx, sub, size: 36, weight: .regular, rect: CGRect(x: 160, y: CGFloat(H) * 0.18, width: CGFloat(W) - 320, height: CGFloat(H) * 0.3), centred: true, alpha: 0.8)
            return finishFrame(ctx, t: t, step: step, band: false)
        }
        if full3d, let r = state.renderer {                    // the 3D view alone, at the video's size
            let img = state.renderMode == .path ? (r.capturePathNow() ?? r.capture(width: W, height: H)) : r.capture(width: W, height: H)
            if let img { ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H)) }
            return finishFrame(ctx, t: t, step: step, band: false)
        }
        // the window, photographed every captureEvery frames, inside the view onto it; then the pointer
        if shot == nil || frame - shotFrame >= captureEvery { if let img = grabWindow() { shot = img; shotFrame = frame } }
        if let a = viewAnim, frame - a.start >= a.frames { viewRect = a.to == fullView() ? nil : a.to; viewAnim = nil }
        let view = currentView()
        ctx.setFillColor(CGColor(red: 0.05, green: 0.055, blue: 0.07, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        if let img = shot, let w = window {
            let cr = contentRect, k = cr.width / view.width
            let wf = w.frame.size
            let dst = CGRect(x: cr.minX - view.minX * k, y: cr.minY - view.minY * k, width: wf.width * k, height: wf.height * k)
            ctx.saveGState()
            ctx.clip(to: cr)
            ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 28, color: CGColor(gray: 0, alpha: 0.6))
            ctx.draw(img, in: dst)
            ctx.restoreGState()
        }
        // clicks ripple out from the pointer's tip
        ripples.removeAll { frame - $0.1 > 12 }
        for (p, f0) in ripples {
            let u = Double(frame - f0) / 12, q = toFrame(p, view: view), rad = CGFloat(10 + 26 * u)
            ctx.setStrokeColor(CGColor(red: 1, green: 0.85, blue: 0.3, alpha: CGFloat(0.85 * (1 - u)))); ctx.setLineWidth(3)
            ctx.strokeEllipse(in: CGRect(x: q.x - rad, y: q.y - rad, width: 2 * rad, height: 2 * rad))
        }
        if let p = pointer { drawPointer(ctx, at: toFrame(p, view: view)) }
        if !badge.isEmpty {                                  // over the 3D view's top-left corner
            let o = toFrame(CGPoint(x: 100, y: (window?.frame.height ?? windowSize.height) - 56), view: view)
            let box = CGRect(x: o.x, y: o.y - 50, width: 300, height: 50)
            ctx.setFillColor(CGColor(red: 0.85, green: 0.25, blue: 0.2, alpha: 0.9))
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 10, cornerHeight: 10, transform: nil)); ctx.fillPath()
            drawText(ctx, badge, size: 26, weight: .semibold, rect: box.insetBy(dx: 10, dy: 6), centred: true)
        }
        finishFrame(ctx, t: t, step: step, band: true)
    }
    // the system's arrow, white with a dark edge, its tip at p
    private func drawPointer(_ ctx: CGContext, at p: CGPoint) {
        let s: CGFloat = 1.7
        let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, -17), (4.2, -13.2), (7.2, -20), (10, -18.8), (7.1, -12.2), (12.4, -12.2)]
        let path = CGMutablePath()
        path.move(to: CGPoint(x: p.x + pts[0].0 * s, y: p.y + pts[0].1 * s))
        for q in pts.dropFirst() { path.addLine(to: CGPoint(x: p.x + q.0 * s, y: p.y + q.1 * s)) }
        path.closeSubpath()
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 1, height: -2), blur: 4, color: CGColor(gray: 0, alpha: 0.5))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.addPath(path); ctx.fillPath()
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 1)); ctx.setLineWidth(1.6); ctx.setLineJoin(.round)
        ctx.addPath(path); ctx.strokePath()
    }
    // the subtitle (in its own band under the window, or over a still), then the frame into the video
    private func finishFrame(_ ctx: CGContext, t: Double, step: Step, band: Bool) {
        let W = Int(size.width), H = Int(size.height)
        let parts = chunks(step.say)
        if !parts.isEmpty {
            let line = parts[min(Int(t * Double(parts.count)), parts.count - 1)]
            if band {
                drawText(ctx, line, size: 32, weight: .medium, rect: CGRect(x: CGFloat(W) * 0.08, y: 8, width: CGFloat(W) * 0.84, height: 92), centred: true)
            } else {
                let box = CGRect(x: CGFloat(W) * 0.12, y: 40, width: CGFloat(W) * 0.76, height: 118)
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.62))
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.fillPath()
                drawText(ctx, line, size: 36, weight: .medium, rect: box.insetBy(dx: 28, dy: 14), centred: true)
            }
        }
        guard let img = ctx.makeImage(), let pool = adaptor.pixelBufferPool else { return }
        var pb: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
        guard let buf = pb else { return }
        CVPixelBufferLockBaseAddress(buf, [])
        if let c2 = CGContext(data: CVPixelBufferGetBaseAddress(buf), width: W, height: H, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buf),
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) {
            c2.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H))
        }
        CVPixelBufferUnlockBaseAddress(buf, [])
        while !input.isReadyForMoreMediaData { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
        adaptor.append(buf, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)))
    }
    private func drawText(_ ctx: CGContext, _ s: String, size: CGFloat, weight: NSFont.Weight, rect: CGRect, centred: Bool, alpha: CGFloat = 1) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
        let p = NSMutableParagraphStyle(); p.alignment = centred ? .center : .left; p.lineBreakMode = .byWordWrapping
        let attr: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(white: 1, alpha: alpha), .paragraphStyle: p]
        let str = NSAttributedString(string: s, attributes: attr)
        let h = str.boundingRect(with: rect.size, options: [.usesLineFragmentOrigin]).height
        str.draw(with: CGRect(x: rect.minX, y: rect.minY + (rect.height - h) / 2, width: rect.width, height: h), options: [.usesLineFragmentOrigin])
        NSGraphicsContext.restoreGraphicsState()
    }

    private func finish() {
        input.markAsFinished()
        try? FileManager.default.removeItem(at: shotURL)
        let srtURL = out.deletingPathExtension().appendingPathExtension("srt")
        try? srt.joined(separator: "\n").write(to: srtURL, atomically: true, encoding: .utf8)
        writer.finishWriting {
            print("tour: wrote \(self.out.path) (\(self.frame) frames) and \(srtURL.lastPathComponent)")
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
