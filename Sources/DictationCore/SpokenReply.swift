import Foundation
import NaturalLanguage

/// An answer of Claude's made ready to be heard: Markdown is for reading, and most answers are
/// longer than anyone wants to listen to.
public enum SpokenReply {
    /// Up to this many characters (some 20 seconds) an answer is read as it is.
    public static let short = 320

    /// Said before an answer when there are several conversations; nothing when there is one.
    public static func heading(_ conversation: String?) -> String {
        conversation.map { tr("En «\($0)»:", "In “\($0)”:") + "\n" } ?? ""
    }
    /// What the model that picks sentences is given at most: its memory is 8,192 tokens.
    static let longest = 14_000
    /// The most of its start that is read, unless its first sentence is longer.
    static let longestLead = 320
    /// What the line starts with that Claude is asked to end its answer with.
    static let mark = "🔊"

    /// The words of a Markdown text, without what makes no sense aloud: code, tables, addresses.
    /// - Parameter prose: without headings and quotes either.
    public static func plain(_ markdown: String, prose: Bool = false) -> String {
        var lines: [String] = [], fence: String?
        for line in markdown.components(separatedBy: "\n") {
            var line = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if line.hasPrefix(open) { fence = nil }
                continue
            }
            if let open = ["```", "~~~"].first(where: line.hasPrefix) {
                fence = open
                continue
            }
            if line.hasPrefix("|") || line.range(of: #"^([-*_=]\s*){3,}$"#, options: .regularExpression) != nil { continue }
            if prose, line.range(of: #"^(#{1,6}\s|>|\*\*[^*]+\*\*:?$)"#, options: .regularExpression) != nil { continue }
            let isItem = line.range(of: #"^(#{1,6}|[-*+•]|>)\s+"#, options: .regularExpression) != nil
            for (pattern, with) in marks { line = line.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
            line = line.trimmingCharacters(in: .whitespaces)
            guard line.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
            // The voice only stops at marks.
            if isItem, let end = line.last, end.isLetter || end.isNumber || end == ")" { line += "." }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    private static let marks: [(String, String)] = [
        (#"^(#{1,6}|[-*+•]|>)\s+"#, ""), (#"^\[[ xX]\]\s+"#, ""),
        (#"!\[[^\]]*\]\([^)]*\)"#, ""), (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),
        (#"<?https?://\S+"#, tr("un enlace", "a link")), (#"</?[a-zA-Z][^>]*>"#, ""),
        (#"\*\*|__|~~|`"#, ""), (#"(?<![\p{L}\p{N}*])\*(\S[^*]*)\*(?![\p{L}\p{N}*])"#, "$1"),
        // The end of a path is enough to know which file it is.
        (#"(?<![\p{L}\p{N}])(?:~?/|[\w.-]+/)(?:[\w.-]+/)+([\w.-]+)"#, "$1"),
        (#"\s*(→|⇒|->|=>)\s*"#, ", "), (#"\p{Extended_Pictographic}\x{FE0F}?"#, ""),
    ]

    // MARK: The gist

    /// The gist of an answer in its own sentences: how it starts, which is where Claude puts what
    /// matters most, one or two more that a model picks, and what it ends by asking. The model only
    /// says which: a small one that writes a summary now and then says the opposite of the answer.
    public struct Gist: Equatable, Sendable {
        public let sentences: [String]
        /// How many of them, from the first, are always read.
        public let lead: Int

        /// - Parameter markdown: the answer. Headings and quotes (a draft, an e-mail) aren't in it.
        public init(_ markdown: String) {
            let lines = SpokenReply.plain(markdown, prose: true).split(separator: "\n").map(String.init)
            sentences = lines.flatMap(NLTokenizer.sentences(of:)).filter { $0.contains(where: \.isLetter) }
            var count = 0, length = 0
            // Two sentences, or more if they say as little as "Hecho.".
            while count < sentences.count, count < 2 || length < 60, count == 0 || length + sentences[count].count <= SpokenReply.longestLead {
                length += sentences[count].count
                count += 1
            }
            lead = count
        }

        /// The sentences to pick from, numbered as `spoken` takes them; nil when there are none
        /// left. Of an answer too long for the model, the last ones.
        public var choices: String? {
            var lines: [String] = [], length = 0
            for index in sentences.indices.dropFirst(lead).reversed() {
                length += sentences[index].count + 6
                guard length <= SpokenReply.longest else { break }
                lines.append("\(index + 1). \(sentences[index])")
            }
            return lines.isEmpty ? nil : lines.reversed().joined(separator: "\n")
        }

        /// What is read.
        /// - Parameter answer: the numbers the model gave, however it wrote them; nil if there is no
        ///   model, and then the last sentence is read.
        public func spoken(picking answer: String?) -> String {
            let picked = answer.map { $0.split { !$0.isNumber }.compactMap { Int($0) }.map { $0 - 1 } } ?? [sentences.count - 1]
            var chosen = Array(0..<lead)
            for index in picked where sentences.indices.contains(index) && !chosen.contains(index) && chosen.count < lead + 2 { chosen.append(index) }
            if let last = sentences.indices.last, sentences[last].hasSuffix("?"), !chosen.contains(last) { chosen.append(last) }
            return chosen.sorted().map { sentences[$0] }.joined(separator: " ")
        }
    }

    // MARK: The summary Claude writes

    /// Added to a message for Claude to end its answer with a summary.
    public static var request: String {
        tr("(Termina tu respuesta final con una línea que empiece por \(mark): una o dos frases que la resuman, para oírlas.)",
           "(End your final answer with a line starting with \(mark): one or two sentences that sum it up, to be heard.)")
    }

    /// The summary Claude ended its answer with, if it did, and the answer without it.
    public static func written(in markdown: String) -> (summary: String, rest: String)? {
        var lines = markdown.components(separatedBy: "\n")
        guard let index = lines.lastIndex(where: { $0.contains(mark) }), let range = lines[index].range(of: mark) else { return nil }
        let summary = plain(String(lines[index][range.upperBound...]).trimmingCharacters(in: CharacterSet(charactersIn: " :*_")))
        guard !summary.isEmpty else { return nil }
        lines.remove(at: index)
        return (summary, lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

private extension NLTokenizer {
    static func sentences(of text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).map { text[$0].trimmingCharacters(in: .whitespaces) }
    }
}
