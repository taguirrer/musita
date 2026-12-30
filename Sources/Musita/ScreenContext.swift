import AppKit
import ApplicationServices
import DictationCore

/// What is written around the field a dictation goes to, for `ScreenNames`. Read through
/// Accessibility, used on this Mac only; none of it is kept.
enum ScreenContext {
    private static let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXHeading", "AXLink", "AXButton", "AXCell"]
    private static let budget: TimeInterval = 0.25
    private static let mostElements = 3_000
    private static let mostText = 30_000

    /// The texts around the focused field, nearest first: what shares the smallest part of the
    /// window with it, then what is beside that part, and so on up to the window. In an app with
    /// a list of chats, or several side by side, the first ones are the chat being written in.
    /// Without a field to start from, the whole window at once. Bounded in time and size so it
    /// can run before a paste.
    static func read() -> [String] {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return [] }
        var walk = Walk(deadline: Date().addingTimeInterval(budget))
        guard let field = FocusedElement.current(timeout: 0.1) else {
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.1)
            guard let window = Self.element(element, kAXFocusedWindowAttribute) else { return [] }
            return [walk.text(of: [window])].filter { !$0.isEmpty }
        }
        var texts: [String] = [], inner = field
        while !walk.isOver, let outer = element(inner, kAXParentAttribute), string(outer, kAXRoleAttribute) != kAXApplicationRole {
            let children = Self.children(of: outer)
            let place = children.firstIndex { CFEqual($0, inner) } ?? children.count
            // Upwards from the field first: the last messages of a chat are right above it.
            let around = children[..<place].reversed() + children[min(place + 1, children.count)...]
            var text = walk.text(of: Array(around))
            if let title = string(outer, kAXTitleAttribute) { text += "\n" + title }
            if text.contains(where: \.isLetter) { texts.append(text) }
            inner = outer
        }
        // Last, what the field already holds: an email's quoted thread, or an earlier dictation.
        if let own = string(field, kAXValueAttribute), !own.isEmpty { texts.append(String(own.prefix(mostText))) }
        return texts
    }

    /// Goes through elements for their text, until it runs out of time or has read enough.
    private struct Walk {
        let deadline: Date
        private var seen = 0, length = 0

        init(deadline: Date) { self.deadline = deadline }

        var isOver: Bool { seen >= mostElements || length >= mostText || Date() >= deadline }

        mutating func text(of elements: [AXUIElement]) -> String {
            var stack = Array(elements.reversed()), parts: [String] = []
            while !isOver, let next = stack.popLast() {
                seen += 1
                if let role = string(next, kAXRoleAttribute), textRoles.contains(role),
                   let text = [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute].lazy
                       .compactMap({ string(next, $0) }).first(where: { !$0.isEmpty }) {
                    parts.append(String(text.prefix(mostText - length)))
                    length += text.count
                }
                stack += children(of: next)  // the last one is the next out
            }
            return parts.joined(separator: "\n")
        }
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? { attribute(element, name) as? String }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

/// The system's spelling checker, asked about single words. Main thread only.
enum Speller {
    private static let checker = NSSpellChecker.shared
    private static let languages: [String] = ["es", "en", "fr", "ca", "de", "it", "pt"].filter { code in
        checker.availableLanguages.contains { $0 == code || $0.hasPrefix(code + "_") || $0.hasPrefix(code + "-") }
    }
    /// The first two of the languages the user reads and writes.
    private static let own: [String] = {
        let preferred = checker.userPreferredLanguages.map { String($0.prefix(2)) }
        let ordered = preferred.filter(languages.contains)
        return Array((ordered.isEmpty ? languages : ordered).prefix(2))
    }()

    private static func knows(_ word: String, in languages: [String]) -> Bool {
        languages.contains { language in
            checker.checkSpelling(of: word, startingAt: 0, language: language, wrap: false,
                                  inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
        }
    }

    /// Known as written, in any language: "Matías" and "bee" are, "Javespot" isn't.
    static func isWord(_ word: String) -> Bool { knows(word, in: languages) }

    /// An everyday word of the user's own languages: "cuentas" is, "Mathieu" and "HubSpot" aren't.
    static func isOrdinary(_ word: String) -> Bool { knows(word.lowercased(), in: own) }

    /// A word the engine made up, changed to a name or jargon: "Chatspeak" → "Chargebee".
    /// One real name changed to another ("Laura" → "Carla") may be a change of mind.
    static func isMisheardName(_ fix: Mishearing) -> Bool { !isWord(fix.heard) && !isOrdinary(fix.meant) }

    /// An everyday word typed without its accent: "sesion".
    static func isTypo(_ word: String) -> Bool { LearnedStore.lacksAccent(word, isOrdinary: isOrdinary, guesses: guesses) }

    /// What the spelling checker would write instead, in the user's own languages.
    static func guesses(_ word: String) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        return own.flatMap { checker.guesses(forWordRange: range, in: word, language: $0, inSpellDocumentWithTag: 0) ?? [] }
    }
}
