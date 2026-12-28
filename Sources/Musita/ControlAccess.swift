import AppKit
import ApplicationServices
import DictationCore

/// The permission to paste into other apps, and to read the text fields dictated into. It is
/// optional: without it the text is left on the clipboard.
///
/// Until macOS 27.2 it is Accessibility, one switch for everything. From 27.3 it is "System & App
/// Protection Override", and macOS asks whether the app may control all the others or only some,
/// with the button for only some in front. `AXIsProcessTrusted` says yes to both, so the app has
/// to ask for the difference.
enum ControlAccess {
    case none
    /// Only the apps the user picked.
    case someApps
    case allApps

    /// The two constants of macOS 27.3, looked up by name so that Musita still builds with an
    /// older SDK. Nil on earlier systems.
    private static let everyApp: (key: String, value: CFString)? = {
        func constant(_ name: String) -> CFString? {
            let anywhere = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
            return dlsym(anywhere, name)?.assumingMemoryBound(to: CFString.self).pointee
        }
        guard let key = constant("kAXTrustedCheckOptionTargetBundleIdentifier"),
              let value = constant("kAXTrustedCheckTargetAllApplications") else { return nil }
        return (key as String, value)
    }()

    /// Whether this macOS asks "all apps or only some".
    static var asksWhichApps: Bool { everyApp != nil }

    static var current: ControlAccess {
        guard AXIsProcessTrusted() else { return .none }
        guard let everyApp else { return .allApps }
        return AXIsProcessTrustedWithOptions([everyApp.key: everyApp.value] as CFDictionary) ? .allApps : .someApps
    }

    /// Whether Musita may paste into `app`.
    static func covers(_ app: NSRunningApplication?) -> Bool {
        switch current {
        case .none: return false
        case .allApps: return true
        case .someApps:
            guard let everyApp, let id = app?.bundleIdentifier else { return false }
            return AXIsProcessTrustedWithOptions([everyApp.key: id] as CFDictionary)
        }
    }

    /// Has macOS ask for all the apps, and opens the list in System Settings.
    static func request() {
        var options: [String: Any] = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if let everyApp { options[everyApp.key] = everyApp.value }
        guard !AXIsProcessTrustedWithOptions(options as CFDictionary),
              let list = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(list)
    }

    /// What this macOS calls it.
    static var name: String {
        asksWhichApps ? tr("Anular protecciones del sistema", "Override System Protections") : tr("Accesibilidad", "Accessibility")
    }
}
