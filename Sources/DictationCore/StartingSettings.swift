import Foundation

/// What this Mac has to spare right now, next to what it is (`MachineProfile`).
public struct SpareRoom: Equatable {
    /// Memory that could be used without closing anything or swapping.
    public var memoryGB: Double
    /// Nil if the disk didn't say.
    public var diskBytes: Int64?

    public init(memoryGB: Double, diskBytes: Int64?) {
        self.memoryGB = memoryGB
        self.diskBytes = diskBytes
    }

    /// - Parameter folder: any folder of the disk the models go to.
    public static func current(at folder: URL = FileManager.default.homeDirectoryForCurrentUser) -> SpareRoom {
        let disk = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return SpareRoom(memoryGB: spareMemory() / 1_073_741_824, diskBytes: disk)
    }

    /// In bytes: what is free, and what macOS holds only in case it is wanted again.
    private static func spareMemory() -> Double {
        var statistics = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &statistics) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return 0 }
        // `free_count` has the speculative pages in it, which `external_page_count` counts too.
        let free = Double(statistics.free_count) - Double(statistics.speculative_count)
        let pages = free + Double(statistics.external_page_count) + Double(statistics.purgeable_count)
        return max(0, pages) * Double(vm_kernel_page_size)
    }
}

/// The features that take a download, memory or disk. The first-run guide offers them switched
/// on where they fit; the rest of the settings just start as they should.
public enum StartingExtra: String, CaseIterable, Identifiable {
    /// Whisper hears again what may be a misheard name (`NameCheck`).
    case checkNames
    /// The people in a meeting told apart.
    case tellSpeakers
    /// Training on the user's voice while they are away.
    case learnVoice

    public var id: String { rawValue }

    /// What it may come to take on disk.
    var diskBytes: Int64 {
        switch self {
        case .checkNames: return 1_600_000_000
        case .tellSpeakers: return 110_000_000
        case .learnVoice: return 5_500_000_000  // the tools, the trained model and up to 2 GB of recordings
        }
    }

    /// What a disk is left with, at least, by something the app suggested.
    static let diskLeft: Int64 = 20_000_000_000

    /// Whether this Mac has room for it without the user noticing.
    public func fits(_ machine: MachineProfile, _ spare: SpareRoom) -> Bool {
        guard let disk = spare.diskBytes, disk >= diskBytes + Self.diskLeft else { return false }
        switch self {
        // Whisper takes 2 GB next to the engine's 2.3, and is waited for: a slow chip makes that long.
        case .checkNames: return machine.memoryGB >= 16 && machine.performanceCores >= 4 && spare.memoryGB >= 3
        // It works all through a meeting, next to the engine and the call's app.
        case .tellSpeakers: return machine.tier > .light && spare.memoryGB >= 1
        case .learnVoice: return machine.memoryGB >= 16 && machine.performanceCores >= 4
        }
    }

    /// Whether the guide shows it switched on. Never what keeps recordings of the user's voice:
    /// that one is theirs to turn on.
    public func startsOn(_ machine: MachineProfile, _ spare: SpareRoom) -> Bool {
        self != .learnVoice && fits(machine, spare)
    }
}
