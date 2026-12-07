// Chimera Modeler (macOS): THE MEMORY GOVERNOR (2026-12-07, after a demo render hung his 32 GB M32 at about 45 GB: "we got to
// have a RAM cap that it can't eat more than X amount of RAM... There's no reason we should ever have 45 gigabytes").
//
// What happened: freezing a blob group (Bake.swift) keeps every full-detail brick within the group's blend zone, and a
// goop blend's zone is 12 x the blend (36 mm for 3 mm). At 2048 cells a group's cells are 0.1-0.4 mm, so the zone was
// 120-360 cells deep: a thick shell of full bricks. Worked out per group on paper: 7-22 GB each (Neck, two blobs: up to
// 19 GB), every finished one kept in memory while the next was made. Nothing compared the need with what the Mac had.
//
// The rule now: before a job allocates its big buffers it knows how many bytes they take (the bake knows its kept bricks
// before it makes them). That is checked against the job budget: what the system can hand out now (free + inactive +
// purgeable pages) minus a floor of 25% of the machine (his 75% line), and never more than half the machine. A bake that would not fit
// is made at half the resolution, again until it fits (bakeWithin); a mesh bake that would not fit is refused with both
// numbers. During long jobs the free memory is looked at again and the job stops cleanly under the floor. A cache file is
// not written when it would leave the disk with less than 10 GB.
import Foundation
import Darwin

enum MemoryGovernor {
    static var physical: Int64 { Int64(ProcessInfo.processInfo.physicalMemory) }
    // what the system could hand out now without swapping: free + inactive + purgeable pages
    static func available() -> Int64 {
        var st = vm_statistics64()
        var n = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let r = withUnsafeMutablePointer(to: &st) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &n) } }
        guard r == KERN_SUCCESS else { return physical / 4 }
        let pages = Int64(st.free_count) + Int64(st.inactive_count) + Int64(st.purgeable_count)
        return pages * Int64(vm_kernel_page_size)
    }
    static var floor: Int64 { physical * 25 / 100 }          // never leave less than this: the house's 75% line on the M32
    static var testBudget: Int64? = nil                      // the self-test's own small budget
    // how much one job may take now
    static func jobBudget() -> Int64 { testBudget ?? max(0, min(available() - floor, physical / 2)) }
    static var low: Bool { testBudget == nil && available() < floor }
    static func gb(_ b: Int64) -> String { b >= 1_000_000_000 ? String(format: "%.2f GB", Double(b) / 1e9) : String(format: "%.0f MB", Double(b) / 1e6) }
    // the disk: what is free where a file would go; a write that would leave under 10 GB is not made
    static func diskFree(_ url: URL) -> Int64 {
        let dir = url.hasDirectoryPath ? url : url.deletingLastPathComponent()
        return (try? dir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0 ?? 0
    }
    static func canWrite(_ bytes: Int64, at url: URL) -> Bool { diskFree(url) - bytes > 10_000_000_000 }
}
