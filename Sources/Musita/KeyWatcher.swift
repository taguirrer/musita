import AppKit
import Carbon.HIToolbox

/// Notices the dictation key with no permission at all, for whoever hasn't let Musita control
/// other apps (`ControlAccess`). `HotkeyMonitor` uses it until its event tap is allowed.
///
/// macOS tells any app when a modifier goes down or up (`NSEvent` monitors), and lets it
/// register keys of its own (Carbon hot keys), which is how every other key is noticed here. It
/// doesn't say which other keys are pressed, only how many so far: enough to tell ⌘C from a
/// dictation. What it can't do is keep a modifier from the app in front or from the system.
///
/// Everything runs on the main thread.
final class KeyWatcher {
    var onDown: (TimeInterval) -> Void = { _ in }
    var onUp: (TimeInterval) -> Void = { _ in }
    var onOtherKey: (_ isEscape: Bool) -> Void = { _ in }
    var onPasteLast: () -> Void = {}
    var onChoice: (HotkeyMonitor.Choice) -> Void = { _ in }

    var hotkey = Hotkey.rightCommand { didSet { if hotkey != oldValue { register() } } }
    var isPaused = false { didSet { if isPaused != oldValue { register() } } }
    /// Escape cancels the dictation under way: only then is it taken from the other apps.
    var isDictating = false { didSet { if isDictating != oldValue { register() } } }
    /// The pill waits for Return, Escape or any other key.
    var isChoosing = false { didSet { if isChoosing != oldValue { choosingChanged() } } }

    private(set) var isRunning = false
    /// Whether the dictation key can be noticed: false if macOS or another app keeps it.
    private(set) var hearsKey = false

    private var monitors: [Any] = []
    private var handler: EventHandlerRef?
    private var registered: [EventHotKeyRef] = []
    private var isDown = false
    private var watch: Timer?
    /// Keys pressed in the session when the dictation key went down, or the choice was offered.
    private var keysBefore: UInt32 = 0

    private enum Key: UInt32 { case dictation = 1, pasteLast, escape, accept }
    private static let signature: OSType = 0x5355_5352  // "SUSR"

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    /// How many keys have been pressed, in any app. Not which: that takes a permission.
    private static var keysPressed: UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        // The global monitor hears the other apps; the local one, Musita's own windows.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] in self?.modifierChanged($0) }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] in
            self?.modifierChanged($0)
            return $0
        }) { monitors.append(local) }
        var kinds = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, info in
            guard let event, let info else { return OSStatus(eventNotHandledErr) }
            return Unmanaged<KeyWatcher>.fromOpaque(info).takeUnretainedValue().hotKeyEvent(event)
        }, kinds.count, &kinds, Unmanaged.passUnretained(self).toOpaque(), &handler)
        register()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        register()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
        release(at: Self.now)
    }

    // MARK: Modifiers

    private func modifierChanged(_ event: NSEvent) {
        guard !isPaused, hotkey.isModifier, Int64(event.keyCode) == hotkey.keyCode else { return }
        let down = hotkey.isHeld(in: UInt64(event.modifierFlags.rawValue))
        guard down != isDown else { return }
        guard down else {
            // Not for Fn: 🌐 sends a key press of its own as it comes back up.
            if hotkey.keyCode != Int64(kVK_Function) { lookForOtherKeys() }
            return release(at: event.timestamp)
        }
        isDown = true
        keysBefore = Self.keysPressed
        onDown(event.timestamp)
        poll { [weak self] in
            guard let self, self.isDown else { return }
            self.lookForOtherKeys()
            // Its release went by unseen (a password field had the keyboard): don't leave it held.
            if !self.hotkey.isHeld(in: CGEventSource.flagsState(.combinedSessionState).rawValue) { self.release(at: Self.now) }
        }
    }

    private func lookForOtherKeys() {
        let pressed = Self.keysPressed
        guard pressed != keysBefore else { return }
        keysBefore = pressed
        onOtherKey(false)
    }

    private func release(at time: TimeInterval) {
        guard isDown else { return }
        isDown = false
        if !isChoosing { poll(nil) }
        onUp(time)
    }

    private func poll(_ look: (() -> Void)?) {
        watch?.invalidate()
        watch = nil
        guard let look else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in look() }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    // MARK: Keys of its own

    /// Registers the keys wanted now, and only those: while one is registered, no other app gets it.
    private func register() {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
        hearsKey = isRunning && hotkey.isModifier
        guard isRunning, !isPaused else { return }
        if !hotkey.isModifier { hearsKey = add(.dictation, Int(hotkey.keyCode)) }
        add(.pasteLast, kVK_ANSI_V, controlKey | cmdKey)
        if isDictating || isChoosing {
            add(.escape, kVK_Escape)
            // With the dictation key still held.
            if hotkey.carbonModifier != 0 { add(.escape, kVK_Escape, hotkey.carbonModifier) }
        }
        if isChoosing {
            add(.accept, kVK_Return)
            add(.accept, kVK_ANSI_KeypadEnter)
        }
    }

    @discardableResult
    private func add(_ key: Key, _ code: Int, _ modifiers: Int = 0) -> Bool {
        var made: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(code), UInt32(modifiers), EventHotKeyID(signature: Self.signature, id: key.rawValue),
                                         GetApplicationEventTarget(), 0, &made)
        guard status == noErr, let made else {
            Log.write("hotkey: can't register \(key) (\(status))")
            return false
        }
        registered.append(made)
        return true
    }

    private func hotKeyEvent(_ event: EventRef) -> OSStatus {
        var id = EventHotKeyID()
        guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == Self.signature, let key = Key(rawValue: id.id) else { return OSStatus(eventNotHandledErr) }
        let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
        let time = GetEventTime(event)  // seconds since boot, as `systemUptime`
        switch key {
        case .dictation where pressed:
            guard !isDown else { break }
            isDown = true
            onDown(time)
        case .dictation: release(at: time)
        case .pasteLast where pressed:
            // ⌘ may be the dictation key, and have started one on its way down.
            onOtherKey(false)
            onPasteLast()
        case .escape where pressed: if isChoosing { choose(.original) } else { onOtherKey(true) }
        case .accept where pressed: choose(.rewrite)
        default: break
        }
        return noErr
    }

    // MARK: Choosing

    private func choosingChanged() {
        register()
        guard isRunning, isChoosing else { return poll(nil) }
        keysBefore = Self.keysPressed
        poll { [weak self] in
            guard let self, self.isChoosing, Self.keysPressed != self.keysBefore else { return }
            // Return and Escape count as keys too: their own event gets a moment to arrive.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.choose(.dismiss) }
        }
    }

    private func choose(_ choice: HotkeyMonitor.Choice) {
        guard isChoosing else { return }
        isChoosing = false
        onChoice(choice)
    }
}
