import AppKit
import DictationCore
import Engines
import IOKit.ps
import IOKit.pwr_mgt

/// Reads what `TrainingConditions` needs to know of the Mac. All of it is cheap to ask. Main
/// thread only.
enum MacState {
    /// Since when something has been seen keeping the screen on.
    private static var screenKeptOnSince: Date?

    /// - Parameters:
    ///   - busy: the app is being used.
    ///   - givesBack: bytes the app would let go of to train.
    static func conditions(busy: Bool, givesBack: Int64) -> TrainingConditions {
        var now = TrainingConditions()
        now.pluggedIn = isPluggedIn
        now.lidOpen = isLidOpen
        now.idle = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!)
        screenKeptOnSince = isScreenKeptOn ? screenKeptOnSince ?? Date() : nil
        now.screenKeptOn = screenKeptOnSince.map { Date().timeIntervalSince($0) }
        now.busy = busy
        now.memory = freeMemory + givesBack
        now.throttled = ProcessInfo.processInfo.isLowPowerModeEnabled
            || [.serious, .critical].contains(ProcessInfo.processInfo.thermalState)
        return now
    }

    private static var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return source as String == kIOPMACPowerKey
    }

    /// True on a Mac without a lid.
    private static var isLidOpen: Bool {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != 0 else { return true }
        defer { IOObjectRelease(root) }
        let closed = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
        return closed as? Bool != true
    }

    /// An app asks macOS not to turn the screen off: a film is playing, or there is a call.
    private static var isScreenKeptOn: Bool {
        var status: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
              let levels = status?.takeRetainedValue() as? [String: Int] else { return false }
        return [kIOPMAssertPreventUserIdleDisplaySleep, kIOPMAssertionTypeNoDisplaySleep].contains { levels[$0 as String] ?? 0 > 0 }
    }

    /// What macOS says is free, as the `memory_pressure` command does.
    private static var freeMemory: Int64 {
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 else { return 0 }
        return Int64(ProcessInfo.processInfo.physicalMemory) / 100 * Int64(level)
    }
}
