import Foundation

/// Turns raw model output into the text that gets typed: no filler sounds or stutters, no invented
/// sign-offs, spoken layout commands applied and, if asked to, what the speaker took back left out.
public struct TextCleaner {
    public var removeFillers = true
    public var spokenCommands = true
    /// "A las cinco, no, a las seis" is "a las seis": see `SelfCorrection`.
    public var takesBack = false

    public init(removeFillers: Bool = true, spokenCommands: Bool = true, takesBack: Bool = false) {
        self.removeFillers = removeFillers
        self.spokenCommands = spokenCommands
        self.takesBack = takesBack
    }

    /// What speech models write when they hear noise instead of speech. Dropped only when it is
    /// the whole output. Short invented replies such as "Gracias." aren't listed: they are also
    /// things people dictate, and the silence check before transcribing already stops most.
    static let inventions: Set<String> = [
        "gracias por ver el vídeo", "gracias por ver el video", "subtítulos realizados por la comunidad de amara.org",
        "subtítulos por la comunidad de amara.org", "thanks for watching", "thank you for watching",
    ]

    static let fillers = #"(?<![\p{L}\p{N}])(?:e+h+|e+m+|m+h*m+|u+h+m*|u+m+|h+m+)(?![\p{L}\p{N}])[,.…]*"#

    /// Takes the fillers out with the marks that were only theirs: "¿Eh?" leaves no "¿?".
    static let fillerRemovals: [String] = [
        // A sentence of its own, with or without the opening mark ("Eh?").
        #"(?<=^|[.!?…\n])\s*[¿¡]*"# + fillers + "[?!]+",
        fillers,
        #"[¿¡]+\s*[?!]+"#,
        // At the end of a question: "Vienes, eh?".
        #"\s*,\s*(?=[?!])"#,
        // At its start: "¿Eh, vienes?".
        #"(?<=[¿¡])\s+"#,
    ]

    /// Longest first, so "nuevo párrafo" isn't read as something shorter.
    static let commands: [(String, String)] = [
        ("punto y aparte", "\n\n"), ("nuevo párrafo", "\n\n"), ("new paragraph", "\n\n"),
        ("nueva línea", "\n"), ("salto de línea", "\n"), ("new line", "\n"),
    ]

    /// Whether `text` is all something speech models write on noise ("Thanks for watching").
    public static func isInvention(_ text: String) -> Bool {
        inventions.contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)))
    }

    public func clean(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: "", options: .regularExpression)
        text = collapse(text)
        if Self.inventions.contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))) {
            return ""
        }
        if removeFillers {
            for pattern in Self.fillerRemovals {
                text = text.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
            }
            text = Stutter.remove(from: collapse(text))
        }
        if takesBack { text = SelfCorrection.apply(to: text) }
        if spokenCommands {
            for (spoken, layout) in Self.commands {
                // The model punctuates the command as if it were prose: "Nueva línea." or ", nueva línea,".
                let pattern = #"[,.;:]?\s*(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: spoken)
                    + #"(?![\p{L}\p{N}])[,.;:]?\s*"#
                text = text.replacingOccurrences(of: pattern, with: layout, options: [.regularExpression, .caseInsensitive])
            }
        }
        return capitalizeSentences(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func collapse(_ text: String) -> String {
        text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" +([,.;:!?])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"^[,.;: ]+"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Capital letter at the start and after each line break a command introduced.
    private func capitalizeSentences(_ text: String) -> String {
        var out = ""
        var atStart = true
        for character in text {
            if atStart, character.isLetter {
                out += character.uppercased()
                atStart = false
            } else {
                out.append(character)
                if character == "\n" { atStart = true } else if !character.isWhitespace, !"¿¡\"«(".contains(character) { atStart = false }
            }
        }
        return out
    }
}
