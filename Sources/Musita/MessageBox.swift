import AppKit
import ApplicationServices

/// The box Claude's messages are written in: what it holds, and the two keys pressed in it. It is
/// always read first, because a Return pressed anywhere else could accept something that Claude
/// is asking permission for.
enum MessageBox {
    private static let returnKey: CGKeyCode = 36, deleteKey: CGKeyCode = 51

    /// How the Claude app labels the boxes messages are written in, whatever its language. There
    /// is one in each pane.
    private static let label = "Prompt"

    struct Field: @unchecked Sendable {
        fileprivate let element: AXUIElement
        let text: String
        /// It has the label of Claude's boxes, so Return in it sends what it holds and nothing else.
        let isLabelled: Bool
    }

    /// The focused text field; nil when there is none or it can't be read.
    static var focused: Field? {
        guard case .text = FocusInspector.target(), let element = FocusedElement.current(timeout: 0.25) else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.25)
        guard value(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole as String,
              let text = value(element, kAXValueAttribute) as? String else { return nil }
        return Field(element: element, text: text, isLabelled: value(element, kAXDescriptionAttribute) as? String == label)
    }

    /// What a field seen before holds now, focused or not; empty if it is gone, and nil if the app
    /// doesn't answer.
    static func text(now field: Field) -> String? {
        var now: CFTypeRef?
        switch AXUIElementCopyAttributeValue(field.element, kAXValueAttribute as CFString, &now) {
        case .success: return now as? String
        case .invalidUIElement: return ""
        default: return nil
        }
    }

    static func isBlank(_ text: String) -> Bool { !text.contains { !$0.isWhitespace } }

    /// Whether `text` has `phrase` in it, spaces and line breaks aside: a rich text field gives
    /// them back its own way.
    static func holds(_ phrase: String, in text: String) -> Bool { packed(text).contains(packed(phrase)) }

    private static func packed(_ text: String) -> String { text.filter { !$0.isWhitespace } }

    /// Deletes `phrase` if it is the last thing in the box and the cursor is right after it.
    /// - Returns: whether it was.
    static func erase(_ phrase: String) -> Bool {
        guard let field = focused else { return false }
        let element = field.element, text = field.text
        let written = text.trimmingCharacters(in: .whitespacesAndNewlines), phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty, written.hasSuffix(phrase) else { return false }
        if let range = value(element, kAXSelectedTextRangeAttribute), CFGetTypeID(range) == AXValueGetTypeID() {
            var cursor = CFRange()
            // Only the space written after the phrase, and a line break of the field's own.
            guard AXValueGetValue(range as! AXValue, .cfRange, &cursor), cursor.length == 0,
                  cursor.location >= written.utf16.count - 1 else { return false }
        }
        // The space after it too, which the field may not tell of.
        for _ in 0..<phrase.count + 1 { press(deleteKey) }
        return true
    }

    static func pressReturn() { press(returnKey) }

    private static func press(_ key: CGKeyCode) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown)
            // Whatever modifier the user is holding isn't part of it.
            event?.flags = []
            event?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }
}
