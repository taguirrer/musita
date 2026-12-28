import Foundation

/// How long the user has to be quiet for their message to be sent by itself, in chat mode.
public enum ChatSilence {
    /// What a phrase that was left hanging gets on top: whoever ends in "pero" is thinking.
    public static let extra: TimeInterval = 2.5

    /// - Parameter usual: what the user chose for a phrase that sounds finished.
    public static func seconds(after phrase: String, usual: TimeInterval) -> TimeInterval {
        soundsUnfinished(phrase) ? usual + extra : usual
    }

    /// Words no sentence ends in, or hardly any. With their accents: "Creo que sí" is finished and
    /// "¿Por qué?" too. One missing only means less time to think, and one too many a longer wait.
    private static let hanging: Set<String> = [
        "y", "e", "o", "u", "ni", "pero", "porque", "que", "si", "aunque", "cuando", "como", "donde", "mientras", "entonces", "pues", "sino",
        "a", "al", "de", "del", "en", "con", "sin", "por", "para", "desde", "hasta", "entre", "sobre", "según",
        "el", "la", "los", "las", "lo", "un", "una", "unos", "unas", "mi", "tu", "su", "mis", "tus", "sus", "muy", "más",
        "and", "or", "but", "because", "that", "if", "when", "while", "of", "from", "with", "without", "to", "the", "an", "my", "your", "its",
    ]

    static func soundsUnfinished(_ phrase: String) -> Bool {
        let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if let end = phrase.last {
            if "?!".contains(end) { return false }
            // The engine puts a full stop after anything, but these only when it is heard.
            if ",…:;".contains(end) || phrase.hasSuffix("...") { return true }
        }
        guard let last = phrase.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).last else { return false }
        return hanging.contains(last.lowercased())
    }
}
