import Foundation

/// A phrase that stands for a longer text: say "my address" and the address is typed.
public struct Snippet: Codable, Identifiable, Equatable {
    public var id = UUID()
    /// What you say.
    public var trigger: String
    /// What gets typed instead.
    public var expansion: String

    public init(trigger: String = "", expansion: String = "") {
        self.trigger = trigger
        self.expansion = expansion
    }
}

public enum Snippets {
    public static func load(_ url: URL) -> [Snippet] {
        SavedList.load(url, JSONDecoder())
    }

    /// The same, for another program than the app that keeps them: the file isn't touched.
    public static func peek(_ url: URL) -> [Snippet] { (try? SavedList.peek(url, JSONDecoder())) ?? [] }

    public static func save(_ snippets: [Snippet], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(snippets).write(to: url, options: .atomic)
    }

    /// Replaces each trigger with its expansion: whole words, any case. A dictation that is
    /// only the trigger becomes exactly the expansion, without the full stop the model added.
    public static func apply(_ snippets: [Snippet], to text: String) -> String {
        let usable = snippets
            .map { (trigger: $0.trigger.trimmingCharacters(in: .whitespaces), expansion: $0.expansion) }
            .filter { !$0.trigger.isEmpty && !$0.expansion.isEmpty }
            .sorted { $0.trigger.count > $1.trigger.count }
        let bare = text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        if let whole = usable.first(where: { $0.trigger.compare(bare, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return whole.expansion
        }
        var out = text
        for snippet in usable {
            let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: snippet.trigger) + #"(?![\p{L}\p{N}])"#
            out = out.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: snippet.expansion),
                                           options: [.regularExpression, .caseInsensitive])
        }
        return out
    }
}
