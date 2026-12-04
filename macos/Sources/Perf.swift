// Chimera Modeler (macOS): a small timing log, so "it feels slow" can be measured instead of guessed.
// While anything happens, one line a second goes to ~/Library/Application Support/Chimera Modeler/perf.log:
// frames drawn (draft/final), GPU and CPU time per frame, panel refreshes, input events.
import Foundation
import QuartzCore

final class Perf {
    static let shared = Perf()
    private var counts: [String: Int] = [:]
    private var sums: [String: Double] = [:]
    private var windowStart = CACurrentMediaTime()
    private let url = AppState.folder.appendingPathComponent("perf.log")
    private let lock = NSLock()

    func count(_ k: String, _ n: Int = 1) { lock.lock(); counts[k, default: 0] += n; lock.unlock(); flushIfDue() }
    func add(_ k: String, _ v: Double) { lock.lock(); sums[k, default: 0] += v; counts[k + "#", default: 0] += 1; lock.unlock() }

    private func flushIfDue() {
        let now = CACurrentMediaTime()
        guard now - windowStart >= 1 else { return }
        lock.lock()
        let c = counts, s = sums
        counts.removeAll(); sums.removeAll()
        let dt = now - windowStart
        windowStart = now
        lock.unlock()
        guard !c.isEmpty else { return }
        func avg(_ k: String) -> String { let n = c[k + "#"] ?? 0; return n > 0 ? String(format: "%.1f", s[k, default: 0] / Double(n)) : "-" }
        let line = String(format: "%@ %.1fs frames %d (draft %d final %d) gpu %@ms cpu %@ms | panels %d ui %d | events %d parts %d\n",
                          ISO8601DateFormatter().string(from: Date()), dt, (c["draft"] ?? 0) + (c["final"] ?? 0), c["draft"] ?? 0, c["final"] ?? 0,
                          avg("gpu"), avg("cpu"), c["publish"] ?? 0, c["ui"] ?? 0, c["event"] ?? 0, c["parts"] ?? 0)
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }
}
