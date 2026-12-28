import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Watches the dictation key system-wide and reports presses, releases and any other key typed
/// meanwhile. It only observes: every event continues to the app in front, except ⌃⌘V, which
/// is Musita's own shortcut for pasting the last dictation again, the dictation key itself
/// when it isn't a modifier (it would type or act in the app in front), and Return and Escape
/// while the pill offers a restyled dictation (they pick a version).
///
/// This takes the permission to control every app (`ControlAccess`), the one pasting needs too.
/// Without it, or with it for some apps only, `KeyWatcher` notices the key instead: enough to
/// dictate, not to browse the clipboard with the arrows or to keep the key from other apps.
///
/// The tap runs on a thread of its own and stamps each press and release with the time it
/// happened. On the main thread, a press would be timed only after the microphone had been
/// opened for the one before it (a fifth of a second or more), which turned every quick tap
/// into a hold and made the double tap impossible; and while the main thread was busy, every
/// key typed in any app would wait for it.
final class HotkeyMonitor {
    /// The key to watch. Read on the tap's thread, so it is kept behind a lock.
    var hotkey: Hotkey {
        get { lock.withLock { key } }
        set {
            lock.withLock { key = newValue }
            watcher.hotkey = newValue
        }
    }

    /// While Settings waits for a new key: every key goes to the window untouched and none
    /// is reported.
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set {
            lock.withLock { paused = newValue }
            watcher.isPaused = newValue
        }
    }

    /// While the pill offers a restyled dictation: Return and Escape are kept from the app in
    /// front and reported through `onChoice`.
    var isChoosing: Bool {
        get { lock.withLock { choosing } }
        set {
            lock.withLock { choosing = newValue }
            watcher.isChoosing = newValue
        }
    }

    /// While a dictation is recording: Escape cancels it.
    var isDictating: Bool {
        get { watcher.isDictating }
        set { watcher.isDictating = newValue }
    }

    enum Choice { case rewrite, original, dismiss }

    // All called on the main queue, in the order the keys were pressed.
    /// The dictation key went down, at this time (seconds since boot, as `systemUptime`).
    var onDown: (_ time: TimeInterval) -> Void = { _ in }
    var onUp: (_ time: TimeInterval) -> Void = { _ in }
    var onOtherKey: (_ isEscape: Bool) -> Void = { _ in }
    /// ⌃⌘V was pressed.
    var onPasteLast: () -> Void = {}
    /// An arrow was pressed while the dictation key (a modifier) is held: +1 for ← and ↑, an
    /// older clipboard; -1 for → and ↓, a newer one. The app in front doesn't see it.
    var onArrow: (_ step: Int) -> Void = { _ in }
    /// Return or Enter is on its way to the app in front, which hasn't seen it yet.
    var onReturn: () -> Void = {}
    /// A key answered the pill's offer: Return takes the rewrite, Escape the dictation as
    /// spoken, and any other key (the user went back to typing) leaves both unpasted.
    var onChoice: (Choice) -> Void = { _ in }
    /// The dictation key works, with the permission or without it.
    var isActive: Bool { tap != nil || watcher.hearsKey }

    private var tap: CFMachPort?
    private let watcher = KeyWatcher()
    private var accessTimer: Timer?
    private let lock = NSLock()
    private var key = Hotkey.rightCommand
    private var paused = false
    private var choosing = false
    /// Only touched on the tap's thread.
    private var isDown = false
    /// When the dictation key was last let go (`systemUptime`). Only touched on the tap's thread.
    private var releasedAt: TimeInterval = 0

    /// Key codes the 🌐 key also sends as a key press of its own (the press macOS opens the
    /// emoji picker with), right after Fn comes back up. They belong to the dictation key, not
    /// to typing: counted as another key, they cancelled every double tap.
    private static let globeKeys: Set<Int64> = [Int64(kVK_Function), 179]

    private static let escape: Int64 = 53
    private static let vKey: Int64 = 9
    private static let returnKeys: Set<Int64> = [36, 76]
    /// ←, ↑ go back in the clipboard; →, ↓ forward.
    private static let arrows: [Int64: Int] = [123: 1, 126: 1, 124: -1, 125: -1]
    /// How long Return is held back for `onReturn` when the main thread is busy.
    private static let returnPatience = 0.15

    /// Listens for the key, in the best way allowed now, and changes way when the permission is
    /// given or taken back. Never asks for it.
    func start(onChange: @escaping () -> Void) {
        watcher.onDown = { [weak self] in self?.onDown($0) }
        watcher.onUp = { [weak self] in self?.onUp($0) }
        watcher.onOtherKey = { [weak self] in self?.onOtherKey($0) }
        watcher.onPasteLast = { [weak self] in self?.onPasteLast() }
        watcher.onChoice = { [weak self] in self?.onChoice($0) }
        followAccess()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            if self?.followAccess() == true { onChange() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        accessTimer = timer
        onChange()
    }

    /// - Returns: whether the way of listening changed.
    @discardableResult
    private func followAccess() -> Bool {
        let allowed = ControlAccess.current == .allApps
        if allowed, tap == nil, install() {
            watcher.stop()
            return true
        }
        if !allowed, tap != nil {
            uninstall()
            watcher.start()
            Log.write("hotkey: the permission is gone, listening without it")
            return true
        }
        guard tap == nil, !watcher.isRunning else { return false }
        watcher.start()
        Log.write("hotkey: listening without permissions" + (watcher.hearsKey ? "" : ", but this key can't be"))
        return true
    }

    /// A tap that is no longer allowed holds up every key typed: it goes at once.
    private func uninstall() {
        guard let port = tap else { return }
        tap = nil
        CGEvent.tapEnable(tap: port, enable: false)
        CFMachPortInvalidate(port)  // its thread ends with it
        onUp(ProcessInfo.processInfo.systemUptime)
    }

    private func install() -> Bool {
        guard tap == nil else { return true }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue | 1 << CGEventType.keyDown.rawValue
                                | 1 << CGEventType.keyUp.rawValue)
        // At the HID level, where keys enter the window server: macOS acts on the 🌐 key (emoji
        // picker, dictation) before events reach the session, so a session tap can't keep Fn
        // from it. The session level stays as the fallback if the HID tap isn't allowed.
        let info = Unmanaged.passUnretained(self).toOpaque()
        var created: (port: CFMachPort, level: String)?
        for (location, level) in [(CGEventTapLocation.cghidEventTap, "HID"), (.cgSessionEventTap, "session")] {
            if let port = CGEvent.tapCreate(tap: location, place: .headInsertEventTap, options: .defaultTap,
                                            eventsOfInterest: mask, callback: HotkeyMonitor.callback, userInfo: info) {
                created = (port, level)
                break
            }
        }
        guard let (port, level) = created else { return false }
        tap = port
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.name = "musita.hotkey"
        thread.qualityOfService = .userInteractive
        thread.start()
        Log.write("hotkey: active (\(level) level)")
        return true
    }

    /// When an event happened, on the clock the rest of the app uses. Events carry their own
    /// time, which doesn't depend on how soon this thread got to them; if it ever disagrees
    /// with the app's clock, now is close enough.
    private static func time(of event: CGEvent) -> TimeInterval {
        let now = ProcessInfo.processInfo.systemUptime
        let stamp = TimeInterval(event.timestamp) / 1_000_000_000
        return abs(now - stamp) < 2 ? stamp : now
    }

    /// Whether `event` is the key press the 🌐 key sends besides its flag change, with Fn as
    /// the dictation key.
    private func isGlobe(_ event: CGEvent, for hotkey: Hotkey) -> Bool {
        hotkey.keyCode == Int64(kVK_Function) && Self.globeKeys.contains(event.getIntegerValueField(.keyboardEventKeycode))
    }

    // Runs on the tap's thread.
    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo!).takeUnretainedValue()
        let hotkey = monitor.hotkey
        if monitor.isPaused, type != .tapDisabledByTimeout, type != .tapDisabledByUserInput {
            return Unmanaged.passUnretained(event)
        }
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // A release may have gone by while the tap was off: don't leave the key held.
            let stillDown = hotkey.isModifier
                ? CGEventSource.flagsState(.combinedSessionState).rawValue & hotkey.flagMask != 0
                : CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(hotkey.keyCode))
            if monitor.isDown, !stillDown {
                monitor.isDown = false
                let now = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async { monitor.onUp(now) }
            }
        case .flagsChanged:
            guard hotkey.isModifier, event.getIntegerValueField(.keyboardEventKeycode) == hotkey.keyCode else { break }
            let down = event.flags.rawValue & hotkey.flagMask != 0
            if down != monitor.isDown {
                monitor.isDown = down
                let time = time(of: event)
                if !down { monitor.releasedAt = ProcessInfo.processInfo.systemUptime }
                DispatchQueue.main.async { if down { monitor.onDown(time) } else { monitor.onUp(time) } }
            }
            // Fn on its own opens the emoji picker (or starts macOS dictation) when it is let go,
            // and a double tap opens and closes it: keep it from the system while it is ours.
            if hotkey.keyCode == Int64(kVK_Function) { return nil }
        case .keyDown where monitor.isGlobe(event, for: hotkey), .keyUp where monitor.isGlobe(event, for: hotkey):
            // Part of pressing 🌐 as the dictation key: neither typing nor the system's to act on.
            return nil
        case .keyDown:
            let key = event.getIntegerValueField(.keyboardEventKeycode)
            if ProcessInfo.processInfo.systemUptime - monitor.releasedAt < 0.06 {
                // A key right on the heels of the dictation key's release is almost never
                // typing; its code (and only then) says what a keyboard sends along with it.
                Log.write("hotkey: key \(key) came with the dictation key's release")
            }
            if !hotkey.isModifier, key == hotkey.keyCode {
                // Held down, the key repeats: only the first press counts.
                if !monitor.isDown, event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                    monitor.isDown = true
                    let time = time(of: event)
                    DispatchQueue.main.async { monitor.onDown(time) }
                }
                return nil  // the dictation key: the app in front never sees it
            }
            if hotkey.isModifier, monitor.isDown, let step = arrows[key] {
                DispatchQueue.main.async { monitor.onArrow(step) }
                return nil
            }
            let modifiers = event.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
            if key == vKey, modifiers == [.maskCommand, .maskControl] {
                DispatchQueue.main.async { monitor.onPasteLast() }
                return nil  // ours: the app in front never sees it
            }
            if monitor.isChoosing {
                let choice: Choice = modifiers.isEmpty && returnKeys.contains(key) ? .rewrite
                    : modifiers.isEmpty && key == escape ? .original : .dismiss
                monitor.lock.withLock { monitor.choosing = false }
                DispatchQueue.main.async { monitor.onChoice(choice) }
                // Typing goes on to the app; Return and Escape were answers, not typing.
                if choice != .dismiss { return nil }
                return Unmanaged.passUnretained(event)
            }
            if returnKeys.contains(key) {
                // The field has to be read before the app sends the message and empties it, so
                // Return waits for that; but not for long if the main thread is busy.
                let read = DispatchSemaphore(value: 0)
                DispatchQueue.main.async {
                    monitor.onReturn()
                    read.signal()
                }
                _ = read.wait(timeout: .now() + returnPatience)
            }
            let isEscape = key == escape
            DispatchQueue.main.async { monitor.onOtherKey(isEscape) }
        case .keyUp:
            guard !hotkey.isModifier, event.getIntegerValueField(.keyboardEventKeycode) == hotkey.keyCode else { break }
            if monitor.isDown {
                monitor.isDown = false
                let time = time(of: event)
                DispatchQueue.main.async { monitor.onUp(time) }
            }
            return nil
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}
