// Chimera Modeler (macOS): 3Dconnexion 6-degree-of-freedom controllers (SpaceMouse, SpacePilot Pro, SpaceNavigator,
// SpaceExplorer, SpaceMouse Pro / Wireless / Enterprise / Compact).
//
// Two ways in, used in this order:
//  1. 3Dconnexion's own driver (3DxWare), when its framework is installed: it owns the device and forwards its state.
//     Loaded at run time (dlopen), so the app still runs without it. API and the ConnexionDeviceState layout (packed to 2
//     bytes: axis[6] at byte 30, buttons at byte 44) from ConnexionClient.h / ConnexionClientAPI.h.
//  2. Plain USB HID through IOKit, no driver needed: the device reports six absolute axes (generic desktop X, Y, Z, Rx, Ry,
//     Rz) and its buttons (button page). Like spacenavd (FreeSpacenav, src/dev.c), every known 3Dconnexion 6dof model gets
//     its y and z swapped and y, z inverted so all models agree.
// The result: six values, about -1..1, in the app's convention: x right, y up, z toward you; rotations about those axes.
// Everything can be flipped per axis in the SpaceMouse panel, which also shows the live values, so a device that reads
// differently is fixed in seconds.
import AppKit
import Foundation
import IOKit.hid

final class SpaceMouse: ObservableObject {
    static let shared = SpaceMouse()

    @Published private(set) var connected = false
    @Published private(set) var deviceName = ""
    @Published private(set) var via = ""                       // "3Dconnexion driver" or "USB HID"
    @Published private(set) var axes = [Double](repeating: 0, count: 6)   // x, y, z, rx, ry, rz after mapping, ~ -1..1
    @Published private(set) var buttons: UInt32 = 0
    @Published private(set) var lastButton = 0                 // the last one pressed (1-based), to help assign them

    // settings, kept between launches
    @Published var speed: Double = UserDefaults.standard.object(forKey: "sm.speed") as? Double ?? 1.0 { didSet { save() } }
    @Published var invert: [Bool] = (UserDefaults.standard.array(forKey: "sm.invert") as? [Bool]) ?? [false, false, false, false, false, false] { didSet { save() } }
    @Published var movesPart = UserDefaults.standard.bool(forKey: "sm.movesPart") { didSet { save() } }   // false: the camera
    @Published var dominant = UserDefaults.standard.bool(forKey: "sm.dominant") { didSet { save() } }      // only the strongest axis
    @Published var buttonMap: [Int: String] = (UserDefaults.standard.dictionary(forKey: "sm.buttons") as? [String: String] ?? [:])
        .reduce(into: [:]) { if let k = Int($1.key) { $0[k] = $1.value } } { didSet { save() } }
    static let actions = ["", "Frame all", "Focus on selected", "Front view", "Top view", "Right view", "Back view", "Toggle camera / part",
                          "Toggle path-traced", "Move handles", "Rotate handles", "Size handles", "Undo", "Redo", "Deselect"]

    var onButton: ((String) -> Void)?
    private var raw = [Double](repeating: 0, count: 6)
    private var hid: IOHIDManager?
    private var driverClient: UInt16 = 0
    private var swapInvertYZ = false
    @Published private(set) var exclusive = false              // the app holds the device: macOS doesn't also move the cursor
    // opt-in (off by default): grab the device while the app is in front. The first try (2026-12-04) reopened without
    // closing after a refused grab and lost the device entirely; this one always closes first and re-scans after.
    @Published var grab = UserDefaults.standard.bool(forKey: "sm.grab") { didSet { if persist { UserDefaults.standard.set(grab, forKey: "sm.grab") }; reopen() } }
    @Published private(set) var lastOpen = ""
    @Published private(set) var needsPermission = false        // macOS wants Input Monitoring before it lets the app grab it
    @Published private(set) var calLive = ""                   // what calibration hears right now
    // macOS lists one physical device more than once (2026-12-04: the SpacePilot HP twice); only one copy is listened to
    private var dev6: IOHIDDevice?
    private var rawScale = 1.0                                 // device units -> about +-350 (the HP SpacePilot reports +-500)
    private var lastLog = 0.0
    // A relative-axis device (his SpacePilot HP declares its axes relative, as a mouse does) may never send a zero when the
    // cap comes back to rest; the last value would then be held forever (the camera keeps flying, calibration waits for a
    // release that never comes). No report for this long = the cap is at rest. Real caps stream ~60 reports a second.
    static var staleAfter = 0.25              // a var only so the harness can show what happens without it
    private var lastValueTime = 0.0
    // the harness (SpaceMouseTests.swift) sets these: its own clock, and whether the app is in front
    private var persist = true
    var now: () -> Double = { CACurrentMediaTime() }
    var appIsActive: () -> Bool = { NSApp?.isActive ?? true }
    init(testing: Bool = false) {
        guard testing else { return }
        persist = false          // a test device never touches the saved settings or the log
        speed = 1; invert = [Bool](repeating: false, count: 6); movesPart = false; dominant = false; buttonMap = [:]
        calMap = []; calSign = []; grab = false
    }
    func simulateDevice(known: Bool, logicalMax: Int) {
        swapInvertYZ = known; rawScale = 350 / Double(max(logicalMax, 1)); markConnected("virtual SpacePilot", via: "test")
    }
    func inject(page: UInt32, usage: UInt32, value: Int) { handle(page: page, usage: usage, value: value) }
    // every frame (AppState's 60 Hz tick): let go of stale values, and keep a calibration hold timing even between reports
    func tick() {
        if raw.contains(where: { $0 != 0 }) && now() - lastValueTime > Self.staleAfter {
            log("no report for \(Int(Self.staleAfter * 1000)) ms: the cap is taken as at rest")
            raw = [Double](repeating: 0, count: 6); publish()
        } else if calStep >= 0 { calibrationStep() }
    }
    // calibration: for each app axis (x right, y up, z toward you, then rotations about them, right-handed), which raw axis
    // it is and which way it runs. Recorded from the user's own hands (Calibrate in the panel); empty = the built-in guess.
    @Published var calMap: [Int] = (UserDefaults.standard.array(forKey: "sm.calMap") as? [Int]) ?? [] { didSet { if persist { UserDefaults.standard.set(calMap, forKey: "sm.calMap") } } }
    @Published var calSign: [Double] = (UserDefaults.standard.array(forKey: "sm.calSign") as? [Double]) ?? [] { didSet { if persist { UserDefaults.standard.set(calSign, forKey: "sm.calSign") } } }
    @Published private(set) var calStep = -1                   // -1 not calibrating; 0...5 the motion being asked for
    private var calHeld: (Int, Double, CFTimeInterval)?
    private var calNewMap: [Int] = [], calNewSign: [Double] = []
    private var waitRelease = false
    static let calPrompts = ["Push the cap to the RIGHT and hold it", "LIFT the cap up and hold it", "PULL the cap toward you and hold it",
                             "TILT the cap so its top comes toward you, and hold it", "TWIST the cap counter-clockwise (seen from above) and hold it",
                             "ROLL the cap so its right side goes up, and hold it"]
    func startCalibration() { calStep = 0; calNewMap = []; calNewSign = []; calHeld = nil; waitRelease = false }
    func cancelCalibration() { calStep = -1 }
    func clearCalibration() { calMap = []; calSign = [] }

    private func save() {
        guard persist else { return }
        let d = UserDefaults.standard
        d.set(speed, forKey: "sm.speed"); d.set(invert, forKey: "sm.invert"); d.set(movesPart, forKey: "sm.movesPart")
        d.set(dominant, forKey: "sm.dominant")
        d.set(Dictionary(uniqueKeysWithValues: buttonMap.map { (String($0.key), $0.value) }), forKey: "sm.buttons")
    }

    func start() {
        if startDriver() { return }
        startHID()
        // with the grab on: hold the device while the app is in front, share it again when you switch away
        // with another app in front the values are ignored (setRaw); the grab itself is held from launch while it is on:
        // releasing and re-taking it on every switch was refused by macOS (0xe00002c5, already open) on 2026-12-05
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            raw = [Double](repeating: 0, count: 6); publish()
        }
        // keep trying while we don't have it the way we want it: another program may be holding it (Mina Home's cap-helper takes
        // the SpacePilot for itself, by design, 2026-11-30); the moment it lets go, Chimera has it
        retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, hid != nil, !openOK || (grab && !exclusive) else { return }
            reopen()
        }
    }
    private var retry: Timer?
    private var registryName = ""        // the device's own product name ("SpacePilot HP"), as the I/O registry knows it
    private var openOK = false
    // A fresh connection every time. Reusing the old one after a failed open lost the device for good (0x10000003, and a
    // replug was never seen, 2026-12-05).
    func reopen() {
        if let m = hid {
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            hid = nil
        }
        connected = false; dev6 = nil
        raw = [Double](repeating: 0, count: 6); publish()
        startHID()
    }
    // the programs that have the device open, by its own entry in the I/O registry (WindowServer, the cursor, left out)
    private func holders() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        p.arguments = ["-l", "-w0", "-r", "-n", registryName.isEmpty ? "SpacePilot HP" : registryName]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return "" }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let me = ProcessInfo.processInfo.processIdentifier
        var names: [String] = []
        for line in out.split(separator: "\n") where line.contains("IOUserClientCreator") {
            guard let r = line.range(of: #"pid (\d+), ([^"]+)"#, options: .regularExpression) else { continue }
            let parts = line[r].dropFirst(4).split(separator: ",", maxSplits: 1)
            guard let pid = Int32(parts[0]), pid != me, parts.count == 2 else { continue }
            let name = parts[1].trimmingCharacters(in: .whitespaces)
            if name == "WindowServer" || names.contains(name) { continue }
            names.append(name)
        }
        return names.joined(separator: ", ")
    }
    private func openHID(seize: Bool) {
        guard let m = hid else { return }
        var r: IOReturn = kIOReturnSuccess
        if seize { r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) }
        exclusive = seize && r == kIOReturnSuccess
        let rs = r
        if !exclusive {
            if seize { IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone)) }
            r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        // don't rely on the matching callback firing again after a reopen: look at what is there now
        let devs = (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? []
        connected = false; dev6 = nil
        for d in devs { deviceArrived(d) }
        needsPermission = seize && rs == kIOReturnNotPermitted
        if needsPermission { _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent) }   // macOS shows its own prompt
        openOK = r == kIOReturnSuccess
        let was = lastOpen
        if !openOK || (seize && !exclusive) {
            let who = holders()
            lastOpen = who.isEmpty ? String(format: "%@ (0x%08x)", openOK ? "shared: macOS would not let it go" : "could not open it", UInt32(bitPattern: openOK ? rs : r))
                                   : "another program is holding it for itself (open in: \(who)). Quit it or have it let go (Mina Home: the Config key on the SpacePilot), and Chimera takes it within 3 seconds"
        } else {
            lastOpen = seize ? "held by Chimera" : "shared with macOS"
        }
        guard lastOpen != was else { return }               // retrying every 3 s: only a change goes in the log
        log(lastOpen)
        log("open seize=\(seize) grab=\(String(format: "0x%08x", UInt32(bitPattern: rs))) open=\(String(format: "0x%08x", UInt32(bitPattern: r))) devices=\(devs.count) connected=\(connected)")
    }
    private func log(_ s: String) {
        guard persist else { return }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Chimera Modeler")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("spacemouse.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.data(using: .utf8)!.write(to: url) }
    }

    // ---------------------------------------------------------------- 1. 3Dconnexion's driver
    private typealias MessageProc = @convention(c) (UInt32, UInt32, UnsafeMutableRawPointer?) -> Void
    private typealias DeviceProc = @convention(c) (UInt32) -> Void
    private typealias SetHandlers = @convention(c) (MessageProc?, DeviceProc?, DeviceProc?, Bool) -> Int16
    private typealias Register = @convention(c) (UInt32, UnsafeMutablePointer<UInt8>?, UInt16, UInt32) -> UInt16
    private typealias SetButtonMask = @convention(c) (UInt16, UInt32) -> Void

    private func startDriver() -> Bool {
        let path = "/Library/Frameworks/3DconnexionClient.framework/3DconnexionClient"
        guard FileManager.default.fileExists(atPath: path), let lib = dlopen(path, RTLD_NOW),
              let pSet = dlsym(lib, "SetConnexionHandlers"), let pReg = dlsym(lib, "RegisterConnexionClient") else { return false }
        let setHandlers = unsafeBitCast(pSet, to: SetHandlers.self)
        let register = unsafeBitCast(pReg, to: Register.self)
        let message: MessageProc = { _, type, arg in
            guard type == 0x3364_5352, let arg else { return }        // kConnexionMsgDeviceState '3dSR'
            let command = arg.loadUnaligned(fromByteOffset: 4, as: UInt16.self)
            if command == 3 {                                          // kConnexionCmdHandleAxis
                let a = (0..<6).map { Double(arg.loadUnaligned(fromByteOffset: 30 + 2 * $0, as: Int16.self)) }
                DispatchQueue.main.async { SpaceMouse.shared.setRaw(a, normalise: false) }
            } else if command == 2 {                                   // kConnexionCmdHandleButtons
                let b = arg.loadUnaligned(fromByteOffset: 44, as: UInt32.self)
                DispatchQueue.main.async { SpaceMouse.shared.setButtons(b) }
            }
        }
        let added: DeviceProc = { _ in DispatchQueue.main.async { SpaceMouse.shared.markConnected("3Dconnexion device", via: "3Dconnexion driver") } }
        let removed: DeviceProc = { _ in DispatchQueue.main.async { SpaceMouse.shared.connected = false } }
        guard setHandlers(message, added, removed, false) == 0 else { return false }
        var name: [UInt8] = Array("\u{0F}Chimera Modeler".utf8)          // a Pascal string: length, then the bytes
        driverClient = name.withUnsafeMutableBufferPointer { register(0x4348_494D, $0.baseAddress, 1, 0x3FFF) }   // 'CHIM', take over, all
        if let pMask = dlsym(lib, "SetConnexionClientButtonMask") {
            unsafeBitCast(pMask, to: SetButtonMask.self)(driverClient, 0xFFFF_FFFF)               // all 32 buttons (SpacePilot Pro)
        }
        via = "3Dconnexion driver"
        return driverClient != 0
    }

    // ---------------------------------------------------------------- 2. USB HID
    // Known 3Dconnexion 6dof models (from spacenavd's device table); all get spacenavd's y/z swap and inversion
    static let models: [UInt32: String] = [
        0x046D_C603: "SpaceMouse Plus XT", 0x046D_C605: "CadMan", 0x046D_C606: "SpaceMouse Classic", 0x046D_C621: "SpaceBall 5000",
        0x046D_C623: "SpaceTraveler", 0x046D_C625: "SpacePilot", 0x046D_C626: "SpaceNavigator", 0x046D_C627: "SpaceExplorer",
        0x046D_C628: "SpaceNavigator for Notebooks", 0x046D_C629: "SpacePilot Pro", 0x046D_C62B: "SpaceMouse Pro",
        0x256F_C62E: "SpaceMouse Wireless", 0x256F_C62F: "SpaceMouse Wireless", 0x256F_C631: "SpaceMouse Pro Wireless",
        0x256F_C632: "SpaceMouse Pro Wireless", 0x256F_C633: "SpaceMouse Enterprise", 0x256F_C635: "SpaceMouse Compact",
        0x256F_C636: "SpaceMouse Module", 0x256F_C638: "SpaceMouse Pro Wireless", 0x256F_C63A: "SpaceMouse Wireless"]

    private func startHID() {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // ONE rule. With the vendor ids as extra rules the same SpacePilot was listed twice and the grab then tried to take it
        // twice and was refused (0xe00002c5); with this rule alone: one listing, grab 0x0 (tested 2026-12-05 on his device)
        let match: [[String: Any]] = [[kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop, kIOHIDDeviceUsageKey: kHIDUsage_GD_MultiAxisController]]
        IOHIDManagerSetDeviceMatchingMultiple(m, match as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, dev in
            guard let ctx else { return }
            Unmanaged<SpaceMouse>.fromOpaque(ctx).takeUnretainedValue().deviceArrived(dev)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, _ in
            guard let ctx else { return }
            let s = Unmanaged<SpaceMouse>.fromOpaque(ctx).takeUnretainedValue()
            s.connected = false; s.dev6 = nil; s.raw = [Double](repeating: 0, count: 6); s.publish()
        }, ctx)
        IOHIDManagerRegisterInputValueCallback(m, { ctx, _, _, value in
            guard let ctx else { return }
            Unmanaged<SpaceMouse>.fromOpaque(ctx).takeUnretainedValue().hidValue(value)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        hid = m
        openHID(seize: grab)
        via = "USB HID"
    }
    private func deviceArrived(_ dev: IOHIDDevice) {
        let vid = (IOHIDDeviceGetProperty(dev, kIOHIDVendorIDKey as CFString) as? NSNumber)?.uint32Value ?? 0
        let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? NSNumber)?.uint32Value ?? 0
        let product = IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String ?? ""
        let known = Self.models[vid << 16 | pid]
        // a 3Dconnexion keyboard or mouse on the same vendor ids isn't a 6dof device: only known models, or anything that
        // says it is a multi-axis controller
        let page = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue ?? 0
        let usage = (IOHIDDeviceGetProperty(dev, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue ?? 0
        guard known != nil || (page == kHIDPage_GenericDesktop && usage == kHIDUsage_GD_MultiAxisController) else { return }
        swapInvertYZ = known != nil
        if !product.isEmpty { registryName = product }
        if dev6 == nil {
            dev6 = dev
            let xs = IOHIDDeviceCopyMatchingElements(dev, [kIOHIDElementUsagePageKey: kHIDPage_GenericDesktop, kIOHIDElementUsageKey: 0x30] as CFDictionary, 0) as? [IOHIDElement]
            let mx = xs?.map { IOHIDElementGetLogicalMax($0) }.max() ?? 350   // the device also has a *collection* with usage X (max 0)
            rawScale = mx > 0 ? 350 / Double(mx) : 1
            log("device \(known ?? product) logical max \(mx) scale \(rawScale)")
        }
        markConnected(known ?? (product.isEmpty ? "6dof controller" : product), via: "USB HID")
    }
    private func hidValue(_ value: IOHIDValue) {
        let el = IOHIDValueGetElement(value)
        // (2026-12-05: a filter here kept only the listing that arrived first; the motion came through the OTHER one, so
        // every value was dropped and the device did nothing. Both listings carry the same values: taking both is harmless.)
        handle(page: IOHIDElementGetUsagePage(el), usage: IOHIDElementGetUsage(el), value: IOHIDValueGetIntegerValue(value))
    }
    private func handle(page: UInt32, usage: UInt32, value v: Int) {
        if page == UInt32(kHIDPage_GenericDesktop), usage >= 0x30, usage <= 0x35 {
            var a = raw
            a[Int(usage - 0x30)] = Double(v) * rawScale
            setRaw(a, normalise: swapInvertYZ)
        } else if page == UInt32(kHIDPage_Button), usage >= 1, usage <= 32 {
            var b = buttons
            if v != 0 { b |= 1 << (usage - 1) } else { b &= ~(1 << (usage - 1)) }
            setButtons(b)
        }
    }

    // ---------------------------------------------------------------- the shared part
    private func markConnected(_ name: String, via: String) { connected = true; deviceName = name; self.via = via }
    // raw device values (about +-350 on current models, +-512 on some older ones)
    private func setRaw(_ a: [Double], normalise: Bool) {
        raw = appIsActive() ? a : [Double](repeating: 0, count: 6)   // another app is in front: it's theirs
        if calStep >= 0 { raw = a }
        let now = now()
        lastValueTime = now
        if now - lastLog > 0.2, a.contains(where: { abs($0) > 40 }) {
            lastLog = now
            log("raw " + a.map { String(format: "%.0f", $0) }.joined(separator: " ") + (calStep >= 0 ? " (calibrating step \(calStep + 1))" : ""))
        }
        connected = true
        publish(normalise: normalise)
    }
    private func publish(normalise: Bool = false) {
        calibrationStep()
        var a = raw
        if calMap.count == 6 && calSign.count == 6 {               // the user's own calibration wins
            a = (0..<6).map { raw[calMap[$0]] * calSign[$0] }
        } else if normalise {                                             // spacenavd's DF_SWAPYZ | DF_INVYZ
            a = [a[0], -a[2], -a[1], a[3], -a[5], -a[4]]
        }
        // to the app's frame: x right, y up, z toward you (the normalised device has y up after the swap, z forward = away)
        if !(calMap.count == 6 && calSign.count == 6) { a = [a[0], a[1], -a[2], a[3], a[4], -a[5]] }
        for i in 0..<6 {
            var x = a[i] / 350
            if abs(x) < 0.07 { x = 0 } else { x -= 0.07 * (x > 0 ? 1 : -1) }   // a dead zone (a resting cap never drifts), no jump past it
            a[i] = max(-1.5, min(1.5, invert[i] ? -x : x))
        }
        if dominant, let k = a.indices.max(by: { abs(a[$0]) < abs(a[$1]) }) {
            a = a.indices.map { $0 == k ? a[$0] : 0 }
        }
        axes = a
    }
    private func setButtons(_ b: UInt32) {
        let pressed = b & ~buttons
        buttons = b
        for i in 0..<32 where pressed & (1 << i) != 0 {
            lastButton = i + 1
            if let action = buttonMap[i + 1], !action.isEmpty { onButton?(action) }
        }
    }
    var active: Bool { calStep < 0 && axes.contains { $0 != 0 } }

    // one calibration motion: the strongest raw axis held past 40% for half a second is taken (with its sign), then the cap
    // must come back to rest before the next prompt. An axis already taken can't be taken twice.
    // (2026-12-05: now the strongest axis NOT already taken, past ~30%, for 0.4 s; a push also tilts the cap a little, and the
    // old rule could fasten on the wrong one or on a taken one and never advance)
    private func calibrationStep() {
        guard calStep >= 0 else { return }
        let now = now()
        if waitRelease {
            calLive = "got it: let go of the cap"
            if raw.allSatisfy({ abs($0) < 40 }) { waitRelease = false; calLive = "" }
            return
        }
        let free = raw.indices.filter { !calNewMap.contains($0) }
        guard let k = free.max(by: { abs(raw[$0]) < abs(raw[$1]) }), abs(raw[k]) > 100 else { calHeld = nil; calLive = ""; return }
        let s: Double = raw[k] > 0 ? 1 : -1
        calLive = "hearing device axis \(k + 1) (\(s > 0 ? "+" : "-")): hold it..."
        if let (hk, hs, t0) = calHeld, hk == k, hs == s {
            if now - t0 > 0.4 {
                log("calibration step \(calStep + 1) = device axis \(k + 1) sign \(s)")
                calNewMap.append(k); calNewSign.append(s)
                calHeld = nil; waitRelease = true
                calStep += 1
                if calStep == 6 { calMap = calNewMap; calSign = calNewSign; calStep = -1; calLive = "" }
            }
        } else { calHeld = (k, s, now) }
    }
}
