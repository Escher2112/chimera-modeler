// Chimera Modeler (macOS): DESKTOP BACKGROUNDS (2026-12-06). The monitors drawn the way macOS arranges them, a library of
// pictures (~/Documents/Chimera Modeler/Desktop Pictures), and one picture per monitor, set through NSWorkspace the way
// System Settings sets it (for the Space showing on that monitor now). Each monitor is known by its display UUID, so a
// name and a picture stay with the same physical monitor across replugs; "Put them all back" sets every remembered one
// again (macOS sometimes forgets an external monitor's picture when it is unplugged).
// A picture can be rendered from the open scene at a monitor's own size: the app runs itself headless (--capture) as a
// child process it owns and stops when it quits. "Compose for it" lays that monitor's frame over the 3D view: the largest
// rectangle of its shape that fits the view; the render's field of view is narrowed to match, so what is inside the frame
// is what the picture shows.
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct Monitor: Identifiable, Equatable {
    let id: String                    // the display's UUID: stays with the monitor
    let displayID: CGDirectDisplayID  // this session's number for it (changes on replug)
    let name: String                  // macOS's name, e.g. "SA243Y P1 (2)"
    let frame: CGRect                 // points, macOS's global layout (y up; the main display's corner at 0, 0)
    let visible: CGRect               // the frame less the menu bar and the Dock
    let pixelW: Int, pixelH: Int      // the panel's own pixels (its native mode), turned as the monitor is turned
    let builtin: Bool, main: Bool
    let rotation: Double
    let mm: CGSize
    var portrait: Bool { pixelH > pixelW }
    var aspect: Double { Double(pixelW) / Double(max(pixelH, 1)) }
    var inches: Double { hypot(mm.width, mm.height) / 25.4 }
    var menuShare: Double { frame.height > 0 ? Double(frame.maxY - visible.maxY) / Double(frame.height) : 0 }
    var dockShare: Double { frame.height > 0 ? Double(visible.minY - frame.minY) / Double(frame.height) : 0 }

    static func all() -> [Monitor] {
        NSScreen.screens.compactMap { s in
            guard let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            let d = CGDirectDisplayID(n.uint32Value)
            var uuid = "display-\(d)"
            if let u = CGDisplayCreateUUIDFromDisplayID(d) { uuid = CFUUIDCreateString(nil, u.takeRetainedValue()) as String }
            let portrait = s.frame.height > s.frame.width
            let (w, h) = nativePixels(d, portrait: portrait)
            return Monitor(id: uuid, displayID: d, name: s.localizedName, frame: s.frame, visible: s.visibleFrame, pixelW: w, pixelH: h,
                           builtin: CGDisplayIsBuiltin(d) != 0, main: CGDisplayIsMain(d) != 0, rotation: CGDisplayRotation(d),
                           mm: CGDisplayScreenSize(d))
        }
    }
    // the panel's own pixels: the largest mode macOS marks native (kDisplayModeNativeFlag); the mode in use if none is
    static func nativePixels(_ d: CGDirectDisplayID, portrait: Bool) -> (Int, Int) {
        let opts = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = (CGDisplayCopyAllDisplayModes(d, opts) as? [CGDisplayMode]) ?? []
        let best = modes.filter { $0.ioFlags & 0x0200_0000 != 0 }.max { $0.pixelWidth * $0.pixelHeight < $1.pixelWidth * $1.pixelHeight }
            ?? CGDisplayCopyDisplayMode(d)
        var w = best?.pixelWidth ?? CGDisplayPixelsWide(d), h = best?.pixelHeight ?? CGDisplayPixelsHigh(d)
        if (h > w) != portrait { swap(&w, &h) }
        return (w, h)
    }
}

struct DesktopPicture: Identifiable, Equatable {
    let url: URL, w: Int, h: Int, date: Date
    var id: URL { url }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var aspect: Double { Double(w) / Double(max(h, 1)) }
}

// The field of view that renders exactly the monitor's frame laid over the view (the largest rectangle of the monitor's
// shape inside a view of `viewAspect`): narrower than the view, the frame is the full height (same field); wider, it is
// the full width and only part of the height, so the field narrows by that share.
func monitorFov(viewFov: Double, viewAspect: Double, monitorAspect: Double) -> Double {
    let hs = monitorAspect <= viewAspect ? 1 : viewAspect / monitorAspect
    return 2 * atan(hs * tan(viewFov * .pi / 360)) * 180 / .pi
}
// that frame in shares of the view (0, 0 = top left)
func monitorFrameRect(viewAspect: Double, monitorAspect: Double) -> (x: Double, y: Double, w: Double, h: Double) {
    if monitorAspect <= viewAspect { let w = monitorAspect / viewAspect; return ((1 - w) / 2, 0, w, 1) }
    let h = viewAspect / monitorAspect
    return (0, (1 - h) / 2, 1, h)
}

final class DesktopStore: ObservableObject {
    static let shared = DesktopStore()
    @Published var monitors: [Monitor] = []
    @Published var current: [String: URL] = [:]           // each monitor's picture now (asked of macOS)
    @Published var pictures: [DesktopPicture] = []
    @Published var thumbs: [URL: NSImage] = [:]
    @Published var status = ""
    @Published var names: [String: String] = [:]           // mirrors UserDefaults so the tiles redraw on a rename
    private var observer: NSObjectProtocol?
    private let defaults = UserDefaults.standard

    static var folder: URL {
        let u = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Chimera Modeler/Desktop Pictures")
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    init() {
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshMonitors()
        }
        refreshMonitors()
        reloadLibrary()
    }

    func refreshMonitors() {
        monitors = Monitor.all()
        for m in monitors { names[m.id] = defaults.string(forKey: "desktops.nickname." + m.id) }
        refreshCurrent()
    }
    func refreshCurrent() {
        var c: [String: URL] = [:]
        for m in monitors { if let s = screen(m), let u = NSWorkspace.shared.desktopImageURL(for: s) { c[m.id] = u; thumb(u) } }
        current = c
    }
    func screen(_ m: Monitor) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == m.displayID }
    }

    // ------------------------------------------------------------ names, fill or fit
    func nickname(_ m: Monitor) -> String { names[m.id].flatMap { $0.isEmpty ? nil : $0 } ?? defaultName(m) }
    func defaultName(_ m: Monitor) -> String {
        if m.builtin { return "Mac" }
        let base = m.portrait ? "Vertical" : "Landscape"
        let same = monitors.filter { !$0.builtin && $0.portrait == m.portrait }
        if same.count > 1, let i = same.firstIndex(of: m) { return "\(base) \(i + 1)" }
        return base
    }
    func setNickname(_ m: Monitor, _ s: String) {
        let t = String(s.prefix(40))
        names[m.id] = t
        defaults.set(t, forKey: "desktops.nickname." + m.id)
    }
    func fit(_ m: Monitor) -> Bool { defaults.bool(forKey: "desktops.fit." + m.id) }   // false: fill the screen (the default)
    func setFit(_ m: Monitor, _ on: Bool) {
        defaults.set(on, forKey: "desktops.fit." + m.id)
        objectWillChange.send()
        if let u = current[m.id] { put(u, on: m) }
    }
    func remembered(_ m: Monitor) -> URL? { defaults.string(forKey: "desktops.picture." + m.id).map { URL(fileURLWithPath: $0) } }

    // ------------------------------------------------------------ putting a picture on a monitor
    func put(_ url: URL, on m: Monitor) {
        guard let s = screen(m) else { status = "\(nickname(m)) isn't connected."; return }
        var o: [NSWorkspace.DesktopImageOptionKey: Any] = [.imageScaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue,
                                                           .allowClipping: !fit(m)]
        if fit(m) { o[.fillColor] = NSColor.black }
        do {
            try NSWorkspace.shared.setDesktopImageURL(url, for: s, options: o)
            defaults.set(url.path, forKey: "desktops.picture." + m.id)
            status = "\(url.deletingPathExtension().lastPathComponent) is on \(nickname(m))."
        } catch {
            status = "macOS didn't take it: \(error.localizedDescription)"
        }
        refreshCurrent()
    }
    func putAllBack() {
        var n = 0
        for m in monitors { if let u = remembered(m), FileManager.default.fileExists(atPath: u.path) { put(u, on: m); n += 1 } }
        status = n == 0 ? "No pictures remembered yet: put one on a monitor first." : "Put back \(n) picture\(n == 1 ? "" : "s")."
    }

    // ------------------------------------------------------------ the library
    func reloadLibrary() {
        let dir = Self.folder
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let exts: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff"]
            let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])) ?? []
            var pics: [DesktopPicture] = []
            for u in urls where exts.contains(u.pathExtension.lowercased()) && !u.lastPathComponent.hasSuffix("-noisy.png") {
                guard let src = CGImageSourceCreateWithURL(u as CFURL, nil),
                      let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                      let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { continue }
                let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                pics.append(DesktopPicture(url: u, w: w, h: h, date: date))
            }
            pics.sort { $0.date > $1.date }
            DispatchQueue.main.async {
                guard let self else { return }
                self.pictures = pics
                for p in pics { self.thumb(p.url) }
            }
        }
    }
    func thumb(_ u: URL) {
        guard thumbs[u] == nil else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return }
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 520,
                                      kCGImageSourceCreateThumbnailWithTransform: true]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary) else { return }
            let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            DispatchQueue.main.async { self?.thumbs[u] = img }
        }
    }
    func addPictures() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image]
        p.message = "Pictures to copy into the library"
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            var dst = Self.folder.appendingPathComponent(u.lastPathComponent)
            var k = 2
            while FileManager.default.fileExists(atPath: dst.path) {
                dst = Self.folder.appendingPathComponent(u.deletingPathExtension().lastPathComponent + " \(k)." + u.pathExtension); k += 1
            }
            try? FileManager.default.copyItem(at: u, to: dst)
        }
        reloadLibrary()
    }
    func trash(_ p: DesktopPicture) {             // to the Trash, not gone: it can be put back from there
        NSWorkspace.shared.recycle([p.url]) { [weak self] _, _ in DispatchQueue.main.async { self?.reloadLibrary() } }
    }
    // which monitors a picture was made for (exactly their pixels), or has the shape of
    func fitNote(_ p: DesktopPicture) -> (text: String, exact: Bool)? {
        let exact = monitors.filter { $0.pixelW == p.w && $0.pixelH == p.h }
        if !exact.isEmpty { return ("made for " + exact.map(nickname).joined(separator: ", "), true) }
        let shape = monitors.filter { abs($0.aspect - p.aspect) / $0.aspect < 0.02 }
        if !shape.isEmpty { return ("the shape of " + shape.map(nickname).joined(separator: ", "), false) }
        return nil
    }
}

// ------------------------------------------------------------------------------------------------ rendering for a monitor
final class DesktopRender: ObservableObject {
    static let shared = DesktopRender()
    @Published var running: String? = nil          // the monitor's id
    @Published var done = 0
    @Published var total = 0
    @Published var message = ""
    @Published var finished: URL? = nil
    private var proc: Process?

    func start(state: AppState, monitor m: Monitor, nickname: String, samples: Int, viewAspect: Double) {
        guard proc == nil, let exe = Bundle.main.executableURL else { return }
        var d = state.doc
        var cam = state.camera
        cam.fov = monitorFov(viewFov: cam.fov, viewAspect: viewAspect, monitorAspect: m.aspect)
        d.camera = cam.state
        let jobs = AppState.folder.appendingPathComponent("render-jobs")
        try? FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        let scene = jobs.appendingPathComponent("desktop-\(m.pixelW)x\(m.pixelH).json")
        guard (try? state.encoded(d).write(to: scene, options: .atomic)) != nil else { message = "Couldn't write the scene for the render."; return }
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let raw = (state.doc.name.isEmpty ? "chimera" : state.doc.name) + " - " + nickname + " \(m.pixelW)x\(m.pixelH)"
        let base = raw.components(separatedBy: bad).joined(separator: "-")
        var out = DesktopStore.folder.appendingPathComponent(base + ".png")
        var k = 2
        while FileManager.default.fileExists(atPath: out.path) { out = DesktopStore.folder.appendingPathComponent(base + " \(k).png"); k += 1 }
        let noisy = out.deletingPathExtension().path + "-noisy.png"          // --capture --denoise also writes the picture as traced
        let p = Process()
        p.executableURL = exe
        p.arguments = ["--capture", out.path, "--scene", scene.path, "--size", "\(m.pixelW)x\(m.pixelH)", "--path", "\(samples)", "--denoise", "--gentle"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            for line in s.split(separator: "\n") {          // "  64 of 256 samples, 40 s"
                let w = line.split(separator: " ")
                if w.count >= 3, w[1] == "of", let n = Int(w[0]) { DispatchQueue.main.async { self?.done = n } }
            }
        }
        p.terminationHandler = { [weak self] pr in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                guard let self else { return }
                self.proc = nil
                self.running = nil
                try? FileManager.default.removeItem(atPath: noisy)
                try? FileManager.default.removeItem(at: scene)
                if pr.terminationReason == .exit, pr.terminationStatus == 0, FileManager.default.fileExists(atPath: out.path) {
                    self.finished = out
                    self.message = "Rendered \(out.lastPathComponent). Click it below to put it on \(nickname)."
                } else {
                    try? FileManager.default.removeItem(at: out)
                    self.message = "The render stopped."
                }
                DesktopStore.shared.reloadLibrary()
            }
        }
        do {
            try p.run()
            proc = p
            running = m.id
            done = 0
            total = samples
            finished = nil
            message = "Rendering \(m.pixelW) × \(m.pixelH) for \(nickname), gently (the Mac stays usable)…"
        } catch {
            message = "Couldn't start the render: \(error.localizedDescription)"
        }
    }
    func cancel() { proc?.terminate() }
}

// ------------------------------------------------------------------------------------------------ the window
struct OpenDesktopsButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Desktop Backgrounds…") { openWindow(id: "desktops") }.keyboardShortcut("b", modifiers: [.command, .shift])
    }
}

struct DesktopsView: View {
    @ObservedObject var state: AppState
    @ObservedObject var store = DesktopStore.shared
    @ObservedObject var render = DesktopRender.shared
    @State private var selected: String? = nil
    @State private var samples = 256
    private let grid = [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 12, alignment: .top)]

    private var sel: Monitor? { store.monitors.first { $0.id == selected } ?? store.monitors.first }
    private var viewAspect: Double {
        let s = state.renderer?.view?.drawableSize ?? .zero
        return s.width > 0 && s.height > 0 ? Double(s.width / s.height) : 1.6
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Your monitors").font(.title3.bold())
                Text("as macOS arranges them · click one, then click a picture (or drag a picture onto it)").foregroundStyle(.secondary)
                Spacer()
                Button("Put Them All Back") { store.putAllBack() }
                    .help("Sets every monitor's remembered picture again (macOS sometimes forgets after a monitor is unplugged)")
                Button { store.refreshMonitors() } label: { Image(systemName: "arrow.clockwise") }.help("Look at the monitors again")
            }
            ArrangementView(store: store, selected: Binding(get: { sel?.id }, set: { selected = $0 }))
                .frame(height: 300)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            if let m = sel { monitorBar(m) }
            Divider()
            HStack {
                Text("Pictures").font(.title3.bold())
                Text(DesktopStore.folder.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1)
                Spacer()
                Button("Add Pictures…") { store.addPictures() }
                Button("Open the Folder") { NSWorkspace.shared.open(DesktopStore.folder) }
                Button { store.reloadLibrary() } label: { Image(systemName: "arrow.clockwise") }.help("Look in the folder again")
            }
            ScrollView {
                if store.pictures.isEmpty {
                    Text("No pictures yet. Add some, or render the open scene for a monitor above.").foregroundStyle(.secondary).padding()
                }
                LazyVGrid(columns: grid, spacing: 12) {
                    ForEach(store.pictures) { p in pictureCell(p) }
                }.padding(.vertical, 4)
            }
            Text(store.status.isEmpty ? " " : store.status).font(.callout).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(minWidth: 820, minHeight: 700)
        .onAppear { store.refreshMonitors(); store.reloadLibrary() }
    }

    @ViewBuilder private func monitorBar(_ m: Monitor) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                TextField("Name", text: Binding(get: { store.nickname(m) }, set: { store.setNickname(m, $0) }))
                    .textFieldStyle(.roundedBorder).frame(width: 170)
                Text("\(m.name) · \(m.pixelW) × \(m.pixelH)\(m.portrait ? " · vertical" : "")").foregroundStyle(.secondary)
                Picker("", selection: Binding(get: { store.fit(m) }, set: { store.setFit(m, $0) })) {
                    Text("Fill").tag(false); Text("Fit").tag(true)
                }.pickerStyle(.segmented).frame(width: 110).help("Fill: covers the screen, trimming what overhangs. Fit: all of it, black bars")
                Toggle("Compose for it in the 3D view", isOn: Binding(
                    get: { state.guides.frameAspect > 0 && abs(state.guides.frameAspect - m.aspect) < 1e-6 },
                    set: { on in
                        if on {
                            state.guides.frameAspect = m.aspect; state.guides.frameTop = m.menuShare
                            state.guides.frameBottom = m.dockShare; state.guides.frameIcons = m.main
                        } else { state.guides.frameAspect = 0 }
                    }))
                    .help("Draws this monitor's frame over the 3D view: what's inside it is what a render for this monitor shows")
                Spacer()
            }
            HStack(spacing: 10) {
                Picker("Quality", selection: $samples) {
                    Text("Quick (64)").tag(64); Text("Good (256)").tag(256); Text("Best (1024)").tag(1024)
                }.frame(width: 200)
                Button("Render the Open Scene at \(m.pixelW) × \(m.pixelH)") {
                    render.start(state: state, monitor: m, nickname: store.nickname(m), samples: samples, viewAspect: viewAspect)
                }.disabled(render.running != nil)
                if render.running != nil {
                    ProgressView(value: Double(render.done), total: Double(max(render.total, 1))).frame(width: 160)
                    Button("Stop") { render.cancel() }
                }
                Text(render.message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    @ViewBuilder private func pictureCell(_ p: DesktopPicture) -> some View {
        let isNew = render.finished == p.url
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Color.black
                if let t = store.thumbs[p.url] { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit) }
            }
            .frame(height: 130)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(isNew ? Color.accentColor : Color.white.opacity(0.15), lineWidth: isNew ? 3 : 1))
            Text(p.name).font(.caption.bold()).lineLimit(2)
            HStack(spacing: 4) {
                Text("\(p.w) × \(p.h)").font(.caption2).foregroundStyle(.secondary)
                if let n = store.fitNote(p) {
                    Text(n.text).font(.caption2).foregroundStyle(n.exact ? Color.green : Color.blue).lineLimit(1)
                }
            }
            let on = store.monitors.filter { store.current[$0.id]?.standardizedFileURL == p.url.standardizedFileURL }
            if !on.isEmpty { Text("on " + on.map(store.nickname).joined(separator: ", ")).font(.caption2).foregroundStyle(.orange) }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let m = sel { store.put(p.url, on: m) } }
        .draggable(p.url)
        .contextMenu {
            ForEach(store.monitors) { m in Button("Put It on \(store.nickname(m))") { store.put(p.url, on: m) } }
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([p.url]) }
            Button("Move to the Trash") { store.trash(p) }
        }
        .help(sel.map { "Click: put it on \(store.nickname($0))" } ?? "")
    }
}

struct ArrangementView: View {
    @ObservedObject var store: DesktopStore
    @Binding var selected: String?
    var body: some View {
        GeometryReader { geo in
            let u = store.monitors.reduce(CGRect.null) { $0.union($1.frame) }
            let pad: CGFloat = 14
            let k = u.isNull ? 1 : min((geo.size.width - 2 * pad) / max(u.width, 1), (geo.size.height - 2 * pad) / max(u.height, 1))
            let ox = u.isNull ? 0 : (geo.size.width - u.width * k) / 2, oy = u.isNull ? 0 : (geo.size.height - u.height * k) / 2
            ZStack(alignment: .topLeading) {
                ForEach(store.monitors) { m in
                    // macOS's y runs up, the view's down
                    let r = CGRect(x: ox + (m.frame.minX - u.minX) * k, y: oy + (u.maxY - m.frame.maxY) * k,
                                   width: m.frame.width * k, height: m.frame.height * k)
                    MonitorTile(store: store, m: m, selected: selected == m.id)
                        .frame(width: max(r.width - 4, 10), height: max(r.height - 4, 10))
                        .position(x: r.midX, y: r.midY)
                        .onTapGesture { selected = m.id }
                        .dropDestination(for: URL.self) { urls, _ in
                            guard let url = urls.first else { return false }
                            selected = m.id
                            store.put(url, on: m)
                            return true
                        }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }
}

struct MonitorTile: View {
    @ObservedObject var store: DesktopStore
    let m: Monitor
    let selected: Bool
    var body: some View {
        // the picture is an overlay on a plain ground, so a filled picture can't push the tile past its size (it did: the
        // vertical monitor came out wide, on top of the others)
        Color.black
        .overlay {
            if let u = store.current[m.id], let img = store.thumbs[u] {
                Image(nsImage: img).resizable().aspectRatio(contentMode: store.fit(m) ? .fit : .fill)
            }
        }
        .clipped()
        .overlay(alignment: .bottomLeading) {
            VStack(alignment: .leading, spacing: 1) {
                Text(store.nickname(m)).font(.headline)
                Text("\(m.pixelW) × \(m.pixelH)").font(.caption)
                Text((m.portrait ? "vertical · " : "") + String(format: "%.0f in", m.inches)).font(.caption)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            .padding(6)
            .fixedSize()
        }
        .overlay(alignment: .top) {                        // the menu bar, as tall as it really is on that monitor
            GeometryReader { g in Rectangle().fill(Color.white.opacity(0.22)).frame(height: max(2, g.size.height * m.menuShare)) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(selected ? Color.accentColor : Color.white.opacity(0.3), lineWidth: selected ? 3 : 1))
        .contentShape(Rectangle())
    }
}
