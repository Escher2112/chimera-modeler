// Chimera Modeler (macOS): the UI monkey. `"Chimera Modeler" --ui-monkey N` opens the real app on a throwaway scene
// (autosave OFF, so the user's own scene is never touched), then works N real on-screen controls at random: it presses
// buttons, drags sliders to random values, picks from pop-ups and segments, now and then selects a part (so the inspector
// is there to be worked) or opens the Architecture designer. After every action, the scenario harness's checks: the
// scene survives save + open unchanged, undo + redo give it back, a small render has no error magenta.
// Never touched: anything that would open a file dialog, save, export, import or quit, the user's My Materials file, and
// the SpaceMouse panel (his calibration lives there). A watchdog closes any dialog that opens anyway.
// The log (every action, what it changed, every problem) goes to ~/Library/Logs/Chimera Modeler/ui-monkey.log, and live,
// line by line, to ui-monkey-live.log. LAUNCH IT THE NORMAL WAY: open -n -a "Chimera Modeler.app" --args --ui-monkey 400
// (started from a shell the app gets no window). EXPERIMENTAL (2026-12-05): runs of 80-220 real actions found no problems,
// then a run stalls after a SwiftUI pop-up item is chosen with performActionForItem (cause open; the watchdog writes a
// stack sample to ui-monkey-stuck.txt and quits). SwiftUI's own icon buttons are not AppKit controls and are not reached
// here: the scenario harness (Scenarios.swift) covers what they call.
import AppKit

final class UIMonkey {
    static var current: UIMonkey?
    let state: AppState
    var left: Int, total: Int
    var lines: [String] = [], problems: [String] = []
    var changedBy: [String: (tries: Int, changed: Int)] = [:]
    var rng = SystemRandomNumberGenerator()
    var timer: Timer?
    var lastStep = Date(), lastWhat = "starting"
    var logFile: FileHandle?
    var watchdog: DispatchSourceTimer?
    let deny = ["save", "open", "export", "import", "quit", "my materials", "reset", "calibrate", "spacemouse", "…", "..."]

    static func start(state: AppState, actions: Int) {
        let m = UIMonkey(state, actions)
        current = m
        m.begin()
    }
    init(_ s: AppState, _ n: Int) { state = s; left = n; total = n }

    func begin() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Chimera Modeler")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let live = dir.appendingPathComponent("ui-monkey-live.log")
        try? Data().write(to: live)
        logFile = try? FileHandle(forWritingTo: live)
        // if a step ever hangs (a menu or dialog the watchdog can't see), say on what, and stop
        let wd = DispatchSource.makeTimerSource(queue: .global())
        wd.schedule(deadline: .now() + 5, repeating: 2)
        wd.setEventHandler { [weak self] in
            guard let self, Date().timeIntervalSince(self.lastStep) > 60 else { return }
            self.logFile?.write("STUCK for 60 s after: \(self.lastWhat)\n".data(using: .utf8)!)
            // a picture of where the main thread is, for the diagnosis
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = [String(ProcessInfo.processInfo.processIdentifier), "2", "-file", dir.appendingPathComponent("ui-monkey-stuck.txt").path]
            try? p.run(); p.waitUntilExit()
            print("UI monkey STUCK after: \(self.lastWhat)"); fflush(stdout)
            exit(2)
        }
        wd.resume(); watchdog = wd
        state.autosaveOff = true
        state.load(demoScene(), url: nil)
        let t = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)          // .common: it keeps firing even if a modal dialog sneaks open
        timer = t
    }
    private func problem(_ s: String) { problems.append(s); logFile?.write(("PROBLEM: " + s + "\n").data(using: .utf8)!) }
    private func note(_ s: String) { lines.append(s); logFile?.write((s + "\n").data(using: .utf8)!) }

    func controls() -> [NSControl] {
        var out: [NSControl] = []
        func walk(_ v: NSView) {
            if let c = v as? NSControl, c.isEnabled, !c.isHiddenOrHasHiddenAncestor, c.visibleRect.width > 0 { out.append(c) }
            v.subviews.forEach(walk)
        }
        for w in NSApp.windows where w.isVisible && !(w is NSPanel) { if let v = w.contentView { walk(v) } }
        return out
    }
    func label(_ c: NSControl) -> String {
        var parts: [String] = []
        if let b = c as? NSButton, !b.title.isEmpty { parts.append(b.title) }
        if let t = c.toolTip, !t.isEmpty { parts.append(t) }
        if let a = c.accessibilityLabel(), !a.isEmpty { parts.append(a) }
        return parts.joined(separator: " / ")
    }

    func step() {
        if let w = NSApp.modalWindow { NSApp.abortModal(); w.close(); problem("a dialog opened (\(w.title)); closed it") }
        for w in NSApp.windows where w is NSSavePanel && w.isVisible { w.close(); problem("a file panel opened; closed it") }
        guard left > 0 else { finish(); return }
        left -= 1
        lastStep = Date()
        let before = try? state.encoded(state.doc)
        var what: String
        let r = Int.random(in: 0..<16, using: &rng)
        if r == 0, let p = state.doc.parts.randomElement(using: &rng) {
            state.select(p.id); what = "select \(p.name)"
        } else if r == 1, !state.showArchitecture {
            state.showArchitecture = true; what = "open Architecture"
        } else {
            // only controls that act (not text fields, colour wells, scrollers), and never a pull-down (it opens a menu)
            let cs = controls().filter { c in
                let l = label(c).lowercased()
                let acts = c is NSSlider || c is NSSegmentedControl || (c is NSPopUpButton && !(c as! NSPopUpButton).pullsDown)
                    || (type(of: c) == NSButton.self || c.isKind(of: NSButton.self) && !(c is NSPopUpButton))
                return acts && !deny.contains { l.contains($0) }
            }
            guard let c = cs.randomElement(using: &rng) else { what = "no control to work"; return }
            lastWhat = label(c) + " (\(type(of: c)))"
            what = poke(c)
        }
        let after = try? state.encoded(state.doc)
        let kind = String(what.prefix { $0 != " " })
        var e = changedBy[kind] ?? (0, 0); e.tries += 1; if before != after { e.changed += 1 }; changedBy[kind] = e
        note("\(total - left). \(what)\(before != after ? "  [changed the scene]" : "")")
        check(what)
    }

    func poke(_ c: NSControl) -> String {
        let l = label(c)
        switch c {
        case let s as NSSlider:
            let v = Double.random(in: s.minValue...max(s.minValue, s.maxValue), using: &rng)
            s.doubleValue = v
            s.sendAction(s.action, to: s.target)
            return String(format: "slider %@ = %.3f", l.isEmpty ? "(unlabelled)" : l, v)
        case let p as NSPopUpButton:
            guard p.numberOfItems > 0 else { return "popup (empty)" }
            let i = Int.random(in: 0..<p.numberOfItems, using: &rng)
            p.menu?.performActionForItem(at: i)            // what choosing the item with the mouse does (sendAction never reached SwiftUI)
            return "pick \(l.isEmpty ? "(popup)" : l): \(p.titleOfSelectedItem ?? "?")"
        case let g as NSSegmentedControl:
            guard g.segmentCount > 0 else { return "segment (empty)" }
            let i = Int.random(in: 0..<g.segmentCount, using: &rng)
            g.selectedSegment = i
            g.sendAction(g.action, to: g.target)
            return "segment \(g.label(forSegment: i) ?? "#\(i)")"
        case let b as NSButton:
            b.performClick(nil)
            return "press \(l.isEmpty ? "(icon button)" : l)"
        default:
            return "skip \(type(of: c))"
        }
    }

    func check(_ what: String) {
        guard let a = try? state.encoded(state.doc) else { problem("\(what): the scene would not encode"); return }
        if let d = try? JSONDecoder().decode(SceneDoc.self, from: a), let b = try? state.encoded(d) {
            if a != b { problem("\(what): the scene changed after save + open") }
        } else { problem("\(what): the saved scene would not open") }
        if state.canUndo && !state.interacting {
            let sel = state.selectedPart?.id
            state.undo(); state.redo(); state.select(sel)
            if (try? state.encoded(state.doc)) != a { problem("\(what): undo then redo did not give back the same scene") }
        }
        // the render check every tenth action: a still render first fills in the caustics (24 photon passes) whenever
        // something is glassy, which made single steps take 20 s (2026-12-05: looked like a hang; it was this)
        if (total - left) % 10 == 0, let img = state.renderer?.capture(width: 64, height: 48), let data = img.dataProvider?.data as Data? {
            let px = [UInt8](data), bpp = max(img.bitsPerPixel / 8, 4)
            var magenta = 0
            for i in stride(from: 0, to: px.count - 3, by: bpp) where px[i] > 250 && px[i + 1] < 5 && px[i + 2] > 250 { magenta += 1 }
            if magenta > 0 { problem("\(what): \(magenta) error-magenta pixels") }
        }
    }

    func finish() {
        timer?.invalidate()
        var out = ["UI monkey: \(total) actions, \(problems.count) problems", "", "what each kind of action did (tries / changed the scene):"]
        for (k, v) in changedBy.sorted(by: { $0.key < $1.key }) { out.append("  \(k): \(v.tries) / \(v.changed)") }
        out.append(""); out.append("problems:"); out += problems.map { "  - " + $0 }
        out.append(""); out.append("every action:"); out += lines
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Chimera Modeler")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? out.joined(separator: "\n").write(to: dir.appendingPathComponent("ui-monkey.log"), atomically: true, encoding: .utf8)
        print(out.prefix(40).joined(separator: "\n")); fflush(stdout)
        NSApp.terminate(nil)
    }
}
