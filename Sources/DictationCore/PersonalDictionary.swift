import Foundation

/// The user's words, kept in a Markdown file with one entry per list item:
///
///     - Chargebee                          a term to prefer (vocabulary)
///     - ChargeB; Charge B → Chargebee      misheard variants and their correction
///
/// Anything after " · " is a note. Corrections ignore case and match whole words only, so list
/// only variants that aren't ordinary words. The format is the one another
/// transcriber uses for its glossary and learned corrections, so those files load as they are.
public struct PersonalDictionary: Equatable {
    public struct Entry: Identifiable, Equatable {
        public var id = UUID()
        /// The right spelling.
        public var term: String
        /// What the model writes instead, separated by ";". Empty when the term is only a hint.
        public var misheard: String
        public var note: String

        public init(term: String = "", misheard: String = "", note: String = "") {
            self.term = term
            self.misheard = misheard
            self.note = note
        }

        public var variants: [String] {
            misheard.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    public struct Correction: Equatable {
        public let variants: [String]
        public let replacement: String
    }

    public var entries: [Entry] = []

    public init(entries: [Entry] = []) { self.entries = entries }

    public init(markdown: String) {
        for line in markdown.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { continue }
            var entry = String(trimmed.dropFirst(2))
            var note = ""
            if let separator = entry.range(of: " · ") {
                note = String(entry[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
                entry = String(entry[..<separator.lowerBound])
            }
            let sides = entry.components(separatedBy: "→")
            if sides.count == 2 {
                let parsed = Entry(term: sides[1].trimmingCharacters(in: .whitespaces),
                                   misheard: sides[0].trimmingCharacters(in: .whitespaces), note: note)
                if !parsed.term.isEmpty, !parsed.variants.isEmpty { entries.append(parsed) }
            } else {
                let term = entry.trimmingCharacters(in: .whitespaces)
                if !term.isEmpty { entries.append(Entry(term: term, note: note)) }
            }
        }
    }

    public init(contentsOf urls: [URL]) {
        // Read even if some of it isn't UTF-8 (another editor's encoding): a word may come out
        // wrong, but the rest isn't taken for an empty dictionary.
        self.init(markdown: urls.compactMap { try? Data(contentsOf: $0) }.map { String(decoding: $0, as: UTF8.self) }
            .joined(separator: "\n"))
    }

    /// Writes the dictionary, setting aside first a file that can't be read as it is.
    public func save(to url: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path), (try? String(contentsOf: url, encoding: .utf8)) == nil {
            Backups(beside: url).keepDamaged(url)
        }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try markdown.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Names and jargon to prefer, each once.
    public var vocabulary: [String] {
        var seen = Set<String>()
        return entries.map { $0.term.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    public var corrections: [Correction] {
        entries.compactMap { entry in
            let term = entry.term.trimmingCharacters(in: .whitespaces)
            return term.isEmpty || entry.variants.isEmpty ? nil : Correction(variants: entry.variants, replacement: term)
        }
    }

    public func apply(to text: String) -> String {
        var out = text
        for correction in corrections {
            // Longest variant first: "Charge B" must win over "Charge".
            for variant in correction.variants.sorted(by: { $0.count > $1.count }) {
                let pattern = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: variant) + #"(?![\p{L}\p{N}])"#
                out = out.replacingOccurrences(of: pattern,
                                               with: NSRegularExpression.escapedTemplate(for: correction.replacement),
                                               options: [.regularExpression, .caseInsensitive])
            }
        }
        return out
    }

    /// The file's contents for these entries. Entries without a term are left out.
    public var markdown: String {
        func line(_ entry: Entry) -> String {
            let term = entry.term.trimmingCharacters(in: .whitespaces)
            let variants = entry.variants.joined(separator: "; ")
            let note = entry.note.trimmingCharacters(in: .whitespaces)
            return "- " + (variants.isEmpty ? term : "\(variants) → \(term)") + (note.isEmpty ? "" : " · \(note)")
        }
        let kept = entries.filter { !$0.term.trimmingCharacters(in: .whitespaces).isEmpty }
        let terms = kept.filter { $0.variants.isEmpty }.map(line)
        let fixes = kept.filter { !$0.variants.isEmpty }.map(line)
        return """
        # Musita dictionary

        Musita reads this file again before each dictation. Every list item is an entry:

        > `Term` is a name or piece of jargon to prefer (Whisper only).
        > `wrong; also wrong → Right` fixes what the model mishears (every engine). Whole words,
        > any case. List only variants that aren't ordinary words.
        > Text after ` · ` is a note.

        ## Terms
        \(terms.joined(separator: "\n"))

        ## Corrections
        \(fixes.joined(separator: "\n"))

        """
    }
}
