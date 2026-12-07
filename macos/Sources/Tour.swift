// Chimera Modeler (macOS): THE TOUR RECORDER (2026-12-06; asked for 19:22: "pick a scene that's complex... do a
// tutorial. Make a video, record it with subtitles... you could do audio... use one of my voices").
//
//   open -n -g -a "Chimera Modeler.app" --stdout log.txt --args --tour tour.json --tour-out out.mp4
// (each value after its own flag: AppKit takes a loose word for a file to open, and then no window opens)
// ⚠ Launched with `open` it is its own app to macOS privacy: a fresh build reading ~/Documents waits on a permission prompt
// (froze a recording at night, 2026-12-06). Keep its inputs out of Documents, or run the binary itself from a shell.
//
// The app plays a scripted tour of itself and writes every frame straight into an H.264 file (AVAssetWriter): the app's
// own window, drawn by the app itself (its views, plus the 3D view rendered at the viewport's size and laid in), with the
// subtitles drawn on. Nothing else on the screen is ever captured: the window is parked beyond the right edge of every
// display and the app runs with no Dock icon, never active, so it never takes the keyboard. Time is virtual: each frame
// advances the clock by 1/fps however long it took to make, so the video is smooth whatever the Mac is doing.
// Narration is muxed in afterwards (tools/tour/make.py: ffmpeg places each step's audio at the step's start).
//
// tour.json: { "size": [1920, 1080], "window": [1280, 720], "fps": 30, "steps": [ { "seconds": 6, "say": "subtitle text", "do": [ actions ] } ] }
// "size" is the video's; "window" the app window's (default: the video's). A smaller window drawn up to the video's size
// makes the panels and their text larger in the video (1280x720 into 1920x1080: one and a half times).
// actions: {"open": "scene.json"} · {"camera": {"pos": [...], "target": [...], "fov": 40}} (eased over the step) ·
//   {"orbit": degrees} (around the target over the step) · {"select": "part or group name"} · {"deselect": true} ·
//   {"mode": "studio" | "path"} · {"image": "still.png", "zoom": [1, 1.08]} (a full-frame still instead of the window) ·
//   {"title": "big line", "sub": "smaller lines"} (a title card) · {"guides": "thirds" | "off"} · {"panel": "desktops"} ·
//   {"full3d": true} (the 3D view alone, rendered at the video's full size: no window around it)
// ⚠ The window's own capture is not faithful (2026-12-06): drawing the views (cacheDisplay) laid old text over new; the
// layer tree (used now) is clean for AppKit views (the parts list) but every pure-SwiftUI view (tools, inspector) comes
// out black, since SwiftUI draws those on the GPU. Use full3d for live steps, and real screenshots as stills.
import AppKit
import AVFoundation
import SwiftUI

final class TourRecorder {
    struct Step { var seconds: Double; var say: String; var actions: [[String: Any]] }
    static var running: TourRecorder?
    let state: AppState
    let steps: [Step]
    let size: CGSize, windowSize: CGSize, fps: Double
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
    private var srt: [String] = []                           // the subtitle file's entries
    private var waits = 0

    init?(state: AppState, script: URL, out: URL) {
        guard let d = try? Data(contentsOf: script), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        self.state = state; self.out = out; base = script.deletingLastPathComponent()
        let s = (j["size"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? [1920, 1080]
        size = CGSize(width: s[0], height: s[1]); fps = (j["fps"] as? NSNumber)?.doubleValue ?? 30
        let ws = (j["window"] as? [NSNumber])?.map { CGFloat($0.doubleValue) } ?? s
        windowSize = CGSize(width: ws[0], height: ws[1])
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
        let far = NSScreen.screens.reduce(CGFloat(0)) { max($0, $1.frame.maxX) } + 4000
        w.setContentSize(windowSize)
        w.setFrameOrigin(NSPoint(x: far, y: 0))
        state.autosaveOff = true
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

    // ------------------------------------------------------------ the clock
    private var totalFrames: Int { Int((steps.reduce(0) { $0 + $1.seconds } * fps).rounded()) }
    private func stepAt(_ f: Int) -> (Int, Int) {        // the step a frame is in, and the frame that step started on
        var acc = 0
        for (i, s) in steps.enumerated() { let n = Int((s.seconds * fps).rounded()); if f < acc + n { return (i, acc) }; acc += n }
        return (steps.count - 1, acc)
    }
    private func tick() {
        if frame >= totalFrames { finish(); return }
        let (si, s0) = stepAt(frame)
        if si != stepIndex { stepIndex = si; stepStartFrame = s0; begin(steps[si], startFrame: s0) }
        let st = steps[si]
        let n = max(1.0, st.seconds * fps), t = Double(frame - stepStartFrame) / n
        let e = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2          // ease in and out
        if let a = camFrom, let b = camTo {
            var c = a
            c.target = a.target + (b.target - a.target) * e
            c.distance = a.distance + (b.distance - a.distance) * e
            var dy = b.yaw - a.yaw; while dy > .pi { dy -= 2 * .pi }; while dy < -.pi { dy += 2 * .pi }
            c.yaw = a.yaw + dy * e; c.pitch = a.pitch + (b.pitch - a.pitch) * e; c.fov = a.fov + (b.fov - a.fov) * e
            state.camera = c
        }
        if let o = orbitBase, orbitDeg != 0 { var c = o; c.yaw = o.yaw + orbitDeg * .pi / 180 * e; state.camera = c }
        // let SwiftUI lay the views out, then draw the frame
        DispatchQueue.main.async {
            self.writeFrame(t: t, step: st)
            self.frame += 1
            if self.frame % 150 == 0 { print("tour: frame \(self.frame) of \(self.totalFrames)") }
            DispatchQueue.main.async { self.tick() }
        }
    }

    private func begin(_ st: Step, startFrame: Int) {
        camFrom = nil; camTo = nil; orbitDeg = 0; orbitBase = nil; still = nil; card = nil; full3d = false
        for a in st.actions {
            if let p = a["open"] as? String, let d = try? Data(contentsOf: resolve(p)), let doc = try? JSONDecoder().decode(SceneDoc.self, from: d) {
                state.load(doc, url: nil); state.bakes.bakeAllNow()
            }
            if let c = a["camera"] as? [String: Any], let pos = c["pos"] as? [Double], let tg = c["target"] as? [Double] {
                var to = state.camera; to.set(pos: pos, target: tg); to.fov = (c["fov"] as? Double) ?? to.fov
                camFrom = state.camera; camTo = to
            }
            if let deg = a["orbit"] as? Double { orbitDeg = deg; orbitBase = state.camera }
            if let n = a["select"] as? String {
                if let g = state.doc.groups.first(where: { $0.name == n }) { state.selectGroup(g.id, extend: false) }
                else if let p = state.doc.parts.first(where: { $0.name == n }) { state.clickPartItself(p.id, extend: false) }
            }
            if a["deselect"] != nil { state.select(nil) }
            if let m = a["mode"] as? String { state.renderMode = m == "path" ? .path : .studio }
            if let g = a["guides"] as? String { state.guides = AppState.Guides(); if g == "thirds" { state.guides.thirds = true } }
            if let f = a["image"] as? String, let src = CGImageSourceCreateWithURL(resolve(f) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                let z = (a["zoom"] as? [Double]) ?? [1, 1]
                still = (img, z[0], z.count > 1 ? z[1] : z[0])
            }
            if let t = a["title"] as? String { card = (t, a["sub"] as? String ?? "") }
            if a["full3d"] as? Bool == true { full3d = true }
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

    // ------------------------------------------------------------ a frame
    private func writeFrame(t: Double, step: Step) {
        guard let w = NSApp.windows.first(where: { $0.isVisible && !($0 is NSPanel) }), let v = w.contentView else { return }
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
        } else if let (title, sub) = card {
            ctx.setFillColor(CGColor(red: 0.05, green: 0.055, blue: 0.07, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
            drawText(ctx, title, size: 84, weight: .semibold, rect: CGRect(x: 120, y: CGFloat(H) * 0.48, width: CGFloat(W) - 240, height: 200), centred: true)
            drawText(ctx, sub, size: 36, weight: .regular, rect: CGRect(x: 160, y: CGFloat(H) * 0.18, width: CGFloat(W) - 320, height: CGFloat(H) * 0.3), centred: true, alpha: 0.8)
        } else {
            if full3d, let r = state.renderer {                    // the 3D view alone, at the video's size
                let img = state.renderMode == .path ? (r.capturePathNow() ?? r.capture(width: W, height: H)) : r.capture(width: W, height: H)
                if let img { ctx.draw(img, in: CGRect(x: 0, y: 0, width: W, height: H)) }
                return finishFrame(ctx, t: t, step: step)
            }
            // the window through its layer tree (see the warning at the top: SwiftUI's own views come out black)
            v.layoutSubtreeIfNeeded()
            if let layer = v.layer {
                ctx.saveGState()
                ctx.setFillColor(CGColor(red: 0.08, green: 0.085, blue: 0.1, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
                ctx.scaleBy(x: CGFloat(W) / v.bounds.width, y: CGFloat(H) / v.bounds.height)
                if layer.isGeometryFlipped { ctx.translateBy(x: 0, y: v.bounds.height); ctx.scaleBy(x: 1, y: -1) }
                layer.render(in: ctx)
                ctx.restoreGState()
            }
            // the 3D view, rendered by the renderer at its own size and laid where it sits in the window
            if let r = state.renderer, let mv = r.view, mv.window === w, !mv.isHidden, mv.bounds.width > 10 {
                let rr = mv.convert(mv.bounds, to: nil)
                let sx = CGFloat(W) / v.bounds.width, sy = CGFloat(H) / v.bounds.height
                let px = Int((rr.width * sx).rounded()), py = Int((rr.height * sy).rounded())
                let img = state.renderMode == .path ? (r.capturePathNow() ?? r.capture(width: px, height: py)) : r.capture(width: px, height: py)
                if let img { ctx.draw(img, in: CGRect(x: rr.minX * sx, y: rr.minY * sy, width: rr.width * sx, height: rr.height * sy)) }
            }
        }
        finishFrame(ctx, t: t, step: step)
    }
    // the subtitle over the frame, then the frame into the video
    private func finishFrame(_ ctx: CGContext, t: Double, step: Step) {
        let W = Int(size.width), H = Int(size.height)
        // the subtitle: the current piece of the step's words, in a dark band
        let parts = chunks(step.say)
        if !parts.isEmpty {
            let line = parts[min(Int(t * Double(parts.count)), parts.count - 1)]
            let box = CGRect(x: CGFloat(W) * 0.12, y: 40, width: CGFloat(W) * 0.76, height: 118)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.62))
            ctx.addPath(CGPath(roundedRect: box, cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.fillPath()
            drawText(ctx, line, size: 36, weight: .medium, rect: box.insetBy(dx: 28, dy: 14), centred: true)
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
        let srtURL = out.deletingPathExtension().appendingPathExtension("srt")
        try? srt.joined(separator: "\n").write(to: srtURL, atomically: true, encoding: .utf8)
        writer.finishWriting {
            print("tour: wrote \(self.out.path) (\(self.frame) frames) and \(srtURL.lastPathComponent)")
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
