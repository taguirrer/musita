import AppKit
import ApplicationServices

/// The element that has the keyboard focus, in whatever app is in front.
enum FocusedElement {
    private static let queue = DispatchQueue(label: "musita.focus", qos: .userInitiated)

    /// - Parameter timeout: how long a busy app may hold up the answer.
    static func current(timeout: Float) -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        if let element = focus(of: AXUIElementCreateSystemWide(), timeout: timeout) { return element }
        // Some apps (Claude's) only answer when asked themselves.
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return focus(of: AXUIElementCreateApplication(app.processIdentifier), timeout: timeout)
    }

    /// Electron apps keep their text fields to themselves until an assistive app asks for them,
    /// and take a couple of seconds to comply. Called when a dictation starts, so the field can
    /// be read by the time the text is pasted. Other apps don't know the attribute and ignore it.
    static func wake() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        queue.async {
            guard AXIsProcessTrusted() else { return }
            let element = AXUIElementCreateApplication(app.processIdentifier)
            guard focus(of: element, timeout: 0.5) == nil else { return }
            let status = AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            if status == .success { Log.write("focus: asked the app in front to show its text fields") }
        }
    }

    private static func focus(of element: AXUIElement, timeout: Float) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(element, timeout)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        return (focused as! AXUIElement)
    }
}
