// Chimera Modeler (macOS): the SpaceMouse harness. A virtual SpacePilot is driven through exactly the code the real one
// uses (SpaceMouse.handle -> scaling and mapping -> calibration -> AppState.spaceMouseTick -> the camera or the part), on a
// clock the harness steps itself, 60 frames a second.
//
// The virtual device copies what his SpacePilot HP (USB 046d:c625) reports, read from the device on 2026-12-04: six
// RELATIVE axes, logical -500..500, X Y Z in report 1, Rx Ry Rz in report 2, buttons on the button page. What raw axis and
// sign each physical push gives is NOT documented anywhere we could read (spacenavd only says it swaps and inverts Y/Z for
// this model), and whether it sends a zero report when the cap comes back to rest is unknown too. So every check runs
// against several conventions, with and without that zero report, and each push leaks 15% into another axis, as real caps do.
import Foundation
import simd

struct VirtualPilot {
    let name: String
    let map: [Int]          // physical motion -> raw axis (0...5 = X Y Z Rx Ry Rz)
    let sign: [Double]
    let zeroOnRelease: Bool
    // physical motions: 0 push right, 1 lift, 2 pull toward you, 3 tilt the top toward you, 4 twist counter-clockwise (seen
    // from above), 5 roll the right side up; amounts -1...1
    func raw(_ motion: [Double]) -> [Double] {
        var r = [Double](repeating: 0, count: 6)
        for m in 0..<6 where motion[m] != 0 {
            r[map[m]] += 500 * motion[m] * sign[m]
            r[(map[m] + 1) % 6] += 75 * motion[m]
        }
        return r.map { max(-500, min(500, $0)) }
    }
}

final class SpaceMouseRig {
    var t = 0.0
    var active = true
    let sm = SpaceMouse(testing: true)
    let state = AppState(fresh: true)
    let dev: VirtualPilot
    static let zero = [Double](repeating: 0, count: 6)

    init(_ dev: VirtualPilot) {
        self.dev = dev
        sm.now = { [unowned self] in self.t }
        sm.appIsActive = { [unowned self] in self.active }
        sm.simulateDevice(known: true, logicalMax: 500)
        sm.buttonMap = [1: "Frame all", 2: "Toggle camera / part"]
        state.sm = sm
        sm.onButton = { [unowned self] in self.state.spaceMouseAction($0) }
        resetCamera()
        state.spaceMouseTick(now: t)
    }
    func resetCamera() { state.camera.set(pos: [0.4, 1.2, 5], target: [0, 0.5, 0]) }
    private func send(_ r: [Double]) {
        for k in 0..<6 { sm.inject(page: 1, usage: UInt32(0x30 + k), value: Int(r[k].rounded())) }
    }
    private func frame(_ r: [Double]?) {
        t += 1.0 / 60
        if let r { send(r) }
        state.spaceMouseTick(now: t)
    }
    func motion(_ m: Int, _ amount: Double = 0.8) -> [Double] { var x = Self.zero; x[m] = amount; return x }
    func hold(_ motion: [Double], _ seconds: Double) { let r = dev.raw(motion); for _ in 0..<Int(seconds * 60) { frame(r) } }
    func release(_ seconds: Double = 0.5) {
        if dev.zeroOnRelease { frame(Self.zero) }
        for _ in 0..<Int(seconds * 60) { frame(nil) }
    }
    func idle(_ seconds: Double) { for _ in 0..<Int(seconds * 60) { frame(nil) } }
    func button(_ n: Int, down: Bool) { sm.inject(page: 9, usage: UInt32(n), value: down ? 1 : 0); frame(nil) }
    // the six prompts, as a person would answer them
    func calibrate() -> Bool {
        sm.startCalibration()
        for m in 0..<6 { hold(motion(m), 0.8); release(0.4) }
        return sm.calStep == -1 && sm.calMap.count == 6
    }
    // which app axis a physical motion lands on, and its sign (+1 = the way the app expects)
    func reading(_ m: Int) -> (axis: Int, sign: Double, others: Double) {
        hold(motion(m), 0.15)
        let a = sm.axes
        let k = a.indices.max { abs(a[$0]) < abs(a[$1]) } ?? 0
        let others = a.indices.filter { $0 != k }.map { abs(a[$0]) }.max() ?? 0
        release()
        return (k, a[k] > 0 ? 1 : (a[k] < 0 ? -1 : 0), others)
    }
}

func runSpaceMouseHarness() -> (ok: Bool, lines: [String]) {
    var lines: [String] = [], allOK = true
    func check(_ ok: Bool, _ s: String) { allOK = allOK && ok; lines.append("\(ok ? "ok  " : "FAIL") spacemouse: \(s)") }
    let motions = ["push right", "lift", "pull toward you", "tilt top toward you", "twist counter-clockwise", "roll right side up"]

    // the conventions: A = the one the built-in mapping assumes; B = X reversed (his 23:59 report: "push right, the cursor
    // goes left") and no zero on release; C = everything scrambled; D = A with no zero on release
    let A = VirtualPilot(name: "A built-in guess", map: [0, 2, 1, 3, 5, 4], sign: [1, -1, 1, 1, -1, 1], zeroOnRelease: true)
    let B = VirtualPilot(name: "B x reversed, silent release", map: [0, 2, 1, 3, 5, 4], sign: [-1, -1, 1, 1, -1, 1], zeroOnRelease: false)
    let C = VirtualPilot(name: "C scrambled, silent release", map: [4, 0, 5, 2, 1, 3], sign: [-1, 1, 1, -1, -1, 1], zeroOnRelease: false)
    let D = VirtualPilot(name: "D built-in guess, silent release", map: [0, 2, 1, 3, 5, 4], sign: [1, -1, 1, 1, -1, 1], zeroOnRelease: false)

    // 1. the built-in mapping, uncalibrated, on the convention it assumes: every motion on its own axis, the right way
    do {
        let r = SpaceMouseRig(A)
        let bad = (0..<6).filter { m in let x = r.reading(m); return x.axis != m || x.sign != 1 }
        check(bad.isEmpty, "built-in mapping on convention A: all six motions land on their own axis" + (bad.isEmpty ? "" : "; wrong: \(bad.map { motions[$0] })"))
    }
    // 2. the symptom: with X reversed and no calibration, pushing right reads as left
    do {
        let r = SpaceMouseRig(B)
        let x = r.reading(0)
        check(x.axis == 0 && x.sign == -1, "convention B uncalibrated reproduces the report: push right reads as left")
    }
    // 3-6. calibration finishes and fixes every convention, with and without a zero report on release
    for dev in [A, B, C, D] {
        let r = SpaceMouseRig(dev)
        let done = r.calibrate()
        let bad = done ? (0..<6).filter { m in let x = r.reading(m); return x.axis != m || x.sign != 1 || x.others > 0.35 } : Array(0..<6)
        check(done && bad.isEmpty, "calibration on \(dev.name): \(done ? "finishes" : "DID NOT FINISH (stuck at step \(r.sm.calStep + 1))")"
              + (bad.isEmpty ? ", then all six motions read right" : "; wrong after: \(bad.map { motions[$0] })"))
    }
    // 7. a silent release: the cap is taken as at rest within the stale time, and the camera stops
    do {
        let r = SpaceMouseRig(D)
        r.hold(r.motion(0), 0.5)
        r.release(0.3)
        let c0 = r.state.camera
        let zeroed = r.sm.axes.allSatisfy { $0 == 0 }
        r.idle(0.5)
        let moved = simd_distance(r.state.camera.position, c0.position)
        check(zeroed && moved < 1e-9, String(format: "silent release: axes back to zero within 0.3 s and the camera stops (moved %.2g after)", moved))
    }
    // 8-13. the camera in object mode, after calibrating convention C (the hardest): the scene follows the cap
    do {
        let r = SpaceMouseRig(C)
        _ = r.calibrate()
        func run(_ m: Int) -> (OrbitCamera, OrbitCamera) {
            r.resetCamera(); r.idle(0.05)
            let c0 = r.state.camera
            r.hold(r.motion(m), 0.5); r.release()
            return (c0, r.state.camera)
        }
        var (c0, c1) = run(0)
        check(simd_dot(c1.target - c0.target, c0.basis.right) < -1e-3, "push right: the scene moves right (the view slides left)")
        (c0, c1) = run(1)
        check(simd_dot(c1.target - c0.target, c0.basis.up) < -1e-3, "lift: the scene moves up")
        (c0, c1) = run(2)
        check(c1.distance < c0.distance * 0.99, String(format: "pull toward you: the scene comes closer (distance %.2f -> %.2f)", c0.distance, c1.distance))
        (c0, c1) = run(3)
        check(c1.pitch > c0.pitch + 1e-3, "tilt top toward you: the scene tips its top toward you (the view rises)")
        (c0, c1) = run(4)
        let v0 = c0.position - c0.target, v1 = c1.position - c1.target
        check(simd_cross(v0, v1).y < -1e-4, "twist counter-clockwise: the scene turns counter-clockwise (the view orbits the other way)")
        (c0, c1) = run(5)
        let drift = max(simd_distance(c1.position, c0.position), simd_distance(c1.target, c0.target))
        check(drift < 0.01 * c0.distance, String(format: "roll: the camera hardly moves (no roll in orbit view; %.4f from the leak into other axes)", drift))
    }
    // 14. moving a part: it goes the way the cap goes, and the whole motion is one undo step
    do {
        let r = SpaceMouseRig(A)
        let id = r.state.doc.parts[0].id
        r.state.select(id)
        r.sm.movesPart = true
        let p0 = r.state.doc.parts[0].pos, right = r.state.camera.basis.right
        r.hold(r.motion(0), 0.5); r.release()
        let p1 = r.state.doc.parts[0].pos
        let d = SIMD3(p1[0] - p0[0], p1[1] - p0[1], p1[2] - p0[2])
        r.state.undo()
        let back = r.state.doc.parts.first { $0.id == id }?.pos ?? []
        check(simd_dot(d, right) > 1e-3 && back == p0, "part mode: push right moves the part right, and one undo puts it back")
    }
    // 15. buttons, dead zone, app in the background, dominant axis, invert, speed
    do {
        let r = SpaceMouseRig(A)
        r.state.camera.distance = 60
        r.button(1, down: true); let framed = r.state.camera.distance < 60
        r.button(1, down: false)
        r.button(2, down: true); r.button(2, down: false); let toggled = r.sm.movesPart
        r.sm.movesPart = false
        let cam0 = r.state.camera.position
        r.button(7, down: true); r.button(7, down: false)
        let unmapped = r.sm.lastButton == 7 && simd_distance(r.state.camera.position, cam0) < 1e-9
        check(framed && toggled && unmapped, "buttons: 1 frames all, 2 switches camera/part, an unmapped one only reports its number")

        r.resetCamera(); var c0 = r.state.camera
        r.hold(r.motion(0, 0.04), 0.5); r.release()
        let still = simd_distance(r.state.camera.position, c0.position) < 1e-9 && simd_distance(r.state.camera.target, c0.target) < 1e-9
        r.active = false; c0 = r.state.camera
        r.hold(r.motion(2), 0.5); r.release()
        let ignored = simd_distance(r.state.camera.position, c0.position) < 1e-9
        r.active = true
        check(still && ignored, "a 4% push stays in the dead zone; with another app in front the cap is ignored")

        r.sm.dominant = true
        var mo = r.motion(0); mo[1] = 0.3
        r.hold(mo, 0.15)
        let nonzero = r.sm.axes.filter { $0 != 0 }.count
        r.release(); r.sm.dominant = false
        r.sm.invert[0] = true
        let inv = r.reading(0)
        r.sm.invert[0] = false
        check(nonzero == 1 && inv.sign == -1, "dominant keeps only the strongest axis; Flip reverses an axis")

        func zoom(_ speed: Double) -> Double {
            r.sm.speed = speed; r.resetCamera(); r.idle(0.05)
            let d0 = r.state.camera.distance
            r.hold(r.motion(2), 0.5); r.release()
            return log(d0 / r.state.camera.distance)
        }
        let z1 = zoom(1), z2 = zoom(2)
        r.sm.speed = 1
        check(z1 > 0 && abs(z2 / z1 - 2) < 0.15, String(format: "speed 2 moves twice as far as speed 1 (ratio %.2f)", z2 / z1))
    }
    // 16. calibration ignores a weak push and keeps the camera still while it runs
    do {
        let r = SpaceMouseRig(B)
        r.sm.startCalibration()
        let c0 = r.state.camera
        r.hold(r.motion(0, 0.15), 1.0); r.release()
        let waiting = r.sm.calStep == 0
        r.hold(r.motion(0), 0.8); r.release(0.4)
        let still = simd_distance(r.state.camera.position, c0.position) < 1e-9
        r.sm.cancelCalibration()
        check(waiting && r.sm.calMap.isEmpty && still, "calibration waits through a 15% push, takes a firm one, and the camera stays put meanwhile")
    }
    // 17. why the stale guard exists: without it, a device that goes silent on release leaves calibration stuck waiting for
    // a "let go" it never hears (the likeliest reason his calibration never finished on 2026-12-04)
    do {
        let keep = SpaceMouse.staleAfter
        SpaceMouse.staleAfter = 1e9
        let r = SpaceMouseRig(D)
        let done = r.calibrate()
        let stuckAt = r.sm.calStep + 1
        r.sm.cancelCalibration()
        SpaceMouse.staleAfter = keep
        check(!done, "without the stale guard a silent release leaves calibration stuck (at step \(stuckAt) of 6): the guard is what finishes it")
    }
    // 18. a scene saved with a flown-away camera (his autosave on 2026-12-05: 4e74 m) opens framed, not onto a black void
    do {
        let r = SpaceMouseRig(A)
        var d = demoScene()
        d.camera = CameraState(pos: [-5.3e73, 1.7e73, 4.2e74], target: [2.0e53, -1.1e53, -6.8e52])
        r.state.load(d, url: nil)
        check(r.state.camera.isSane && r.state.camera.distance < 100, String(format: "a saved camera 4e74 m away opens framed on the scene (distance %.1f)", r.state.camera.distance))
    }
    // 19. even with a value stuck on (the guard off), holding zoom-out for 30 s cannot fly the camera out of reach
    do {
        let keep = SpaceMouse.staleAfter
        SpaceMouse.staleAfter = 1e9
        let r = SpaceMouseRig(D)
        r.hold(r.motion(2, -1), 0.3)
        r.idle(30)
        SpaceMouse.staleAfter = keep
        r.release()
        check(r.state.camera.isSane, String(format: "a value stuck on for 30 s leaves the camera usable (distance %.0f)", r.state.camera.distance))
    }
    return (allOK, lines)
}
