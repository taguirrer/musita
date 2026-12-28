import AppKit
import ApplicationServices
import DictationCore
import NaturalLanguage

/// Where a dictation is going: the app in front, its window, and the names of people and
/// organisations written in that window (the recipient of an email, the title of a chat).
/// It is what tells "Matías" from "Mathieu". Read through Accessibility, used on this Mac
/// only; none of it is kept.
struct ScreenContext {
    var app = ""
    var window = ""
    var names: [String] = []

    /// Whether a word is one of the names on screen, or part of one.
    func shows(_ word: String) -> Bool {
        names.contains { name in
            name.compare(word, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                || name.split(separator: " ").contains { $0.compare(word, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        }
    }

    private static let textRoles: Set<String> = ["AXStaticText", "AXTextField", "AXHeading", "AXLink", "AXButton", "AXCell"]
    private static let budget: TimeInterval = 0.2
    private static let mostElements = 400
    private static let mostText = 6_000

    /// Reads the window in front. Bounded in time and size so it can run before a paste.
    static func read() -> ScreenContext {
        var context = ScreenContext()
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return context }
        context.app = app.localizedName ?? ""
        guard AXIsProcessTrusted() else { return context }

        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 0.1)
        guard let window = attribute(element, kAXFocusedWindowAttribute) else { return context }
        let root = window as! AXUIElement
        context.window = attribute(root, kAXTitleAttribute) as? String ?? ""

        // Breadth first, so headers and recipients come before the depths of a long thread.
        var queue = [root], text = [context.window], seen = 0, length = 0
        let deadline = Date().addingTimeInterval(budget)
        while !queue.isEmpty, seen < mostElements, length < mostText, Date() < deadline {
            let next = queue.removeFirst()
            seen += 1
            if let role = attribute(next, kAXRoleAttribute) as? String, textRoles.contains(role) {
                for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                    guard let string = attribute(next, key) as? String, !string.isEmpty, string.count <= 300 else { continue }
                    text.append(string)
                    length += string.count
                }
            }
            if let children = attribute(next, kAXChildrenAttribute) as? [AXUIElement] { queue.append(contentsOf: children.prefix(60)) }
        }
        context.names = names(in: text.joined(separator: "\n"))
        return context
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    /// People and organisations named in a text, each once, in order of appearance.
    static func names(in text: String, limit: Int = 12) -> [String] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: [String] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            if tag == .personalName || tag == .organizationName {
                let name = String(text[range])
                if !found.contains(name) { found.append(name) }
            }
            return found.count < limit
        }
        return found
    }

    /// The language a sentence is written in, in English ("French"), for the model that picks words.
    static func language(of text: String) -> String? {
        guard let code = NLLanguageRecognizer.dominantLanguage(for: text)?.rawValue else { return nil }
        return Locale(identifier: "en").localizedString(forLanguageCode: code)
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
