import AppKit
import ApplicationServices
import DictationCore

/// Says whether the keyboard focus is somewhere text can go.
enum FocusInspector {
    enum Target {
        /// A text field: pasting will work.
        case text
        /// A button, a file list, a menu: pasting would do nothing.
        case notText
        /// The app doesn't say (many web and Electron apps): pasting may or may not work.
        case unknown
    }

    private static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    /// Tables and cells aren't here: spreadsheets take a paste on them.
    private static let otherRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXSlider", "AXImage",
        "AXList", "AXOutline", "AXBrowser", "AXMenuBar", "AXMenuBarItem", "AXMenu", "AXMenuItem", "AXToolbar",
        "AXTabGroup", "AXDisclosureTriangle", "AXLink",
    ]

    static func target() -> Target {
        guard AXIsProcessTrusted() else { return .unknown }
        // A busy app must not hold up the paste.
        guard let element = FocusedElement.current(timeout: 0.25) else { return .unknown }

        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleValue)
        let role = roleValue as? String ?? ""
        if textRoles.contains(role) { return .text }
        // Custom editors (code editors, rich text) have their own role but a movable text cursor.
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable) == .success,
           settable.boolValue {
            return .text
        }
        return otherRoles.contains(role) ? .notText : .unknown
    }
}

/// Puts dictated text where the cursor is, in whatever app is in front: it goes through the
/// clipboard and a synthetic ⌘V, the one way that works in every text field. When the text
/// surely landed, the clipboard gets its previous contents back once the app has read the text
/// (`LentClipboard`); when it may not have, the text stays on the clipboard so nothing dictated is lost.
enum Paster {
    enum Outcome: Equatable {
        /// Pasted into a text field; the clipboard is being restored.
        case pasted
        /// ⌘V was sent, but the app doesn't say whether a text field had the focus: the text
        /// also stays on the clipboard.
        case pastedAndKept
        /// Not pasted; the text is on the clipboard.
        case copied(Reason)
    }

    enum Reason: Equatable {
        case noTextField
        case noPermission
    }

    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let vKey: CGKeyCode = 9

    private static let lent: LentClipboard = {
        let lent = LentClipboard(.general, ownType: ClipboardWatcher.ownType)
        lent.onRead = { Log.write(String(format: "paste: the text was read after %.2f s", $0)) }
        return lent
    }()

    static func deliver(_ text: String) -> Outcome {
        let allowed = ControlAccess.covers(NSWorkspace.shared.frontmostApplication)
        // Musita's own windows need no permission, nor the clipboard.
        if !allowed, NSApp.isActive, let field = NSApp.keyWindow?.firstResponder as? NSTextView, field.isEditable {
            field.insertText(text, replacementRange: field.selectedRange())
            return .pasted
        }
        guard allowed else {
            leave(text)
            return .copied(.noPermission)
        }
        switch FocusInspector.target() {
        case .notText:
            leave(text)
            return .copied(.noTextField)
        case .unknown:
            leave(text)
            sendPaste()
            return .pastedAndKept
        case .text:
            // Clipboard managers skip entries with this marker, so dictations don't pile up in them.
            lent.lend(text, markers: [ClipboardWatcher.ownType, transient])
            sendPaste()
            return .pasted
        }
    }

    /// Puts a dictation on the clipboard to stay.
    private static func leave(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearForThisMac()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: ClipboardWatcher.ownType)
    }

    static func copy(_ text: String) {
        NSPasteboard.general.clearForThisMac()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// ⌘V into the app in front, with whatever is on the clipboard now.
    static func pasteClipboard() {
        guard ControlAccess.covers(NSWorkspace.shared.frontmostApplication) else { return }
        sendPaste()
    }

    private static func sendPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cgAnnotatedSessionEventTap)
        }
    }
}
