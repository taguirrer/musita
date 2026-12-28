import Foundation
import NaturalLanguage

/// Takes out small words said twice while thinking of the next one: "de de copyright", "send
/// the the invoice". Both engines write them down as they are said.
///
/// What tells a stumble from emphasis is the kind of word, not a list for each language: people
/// stumble on prepositions, articles and conjunctions, and repeat on purpose adverbs,
/// adjectives and exclamations ("muy muy", "very very", "no no"). The tagger built into macOS
/// says which kind a word is, in the languages whose data the Mac has (`WordTaggers`
/// asks for it); in any other, nothing is taken out.
public enum Stutter {
    private static let repeated = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}'’-])(\p{L}+)(?:[ \t]+\1)+(?![\p{L}\p{N}'’-])"#, options: [.caseInsensitive])
    private static let stumbles: Set<NLTag> = [.preposition, .determiner, .conjunction, .particle]
    /// Where grammar can ask for the same word twice as two kinds of word: "I think that that
    /// report…", "der Mann, der der Frau hilft".
    private static let doubling: Set<NLLanguage> = [.english, .german, .dutch]
    /// How much text around the words the tagger is shown.
    private static let context = 200

    public static func remove(from text: String) -> String {
        let whole = text as NSString
        let found = repeated.matches(in: text, range: NSRange(location: 0, length: whole.length))
        guard !found.isEmpty else { return text }
        let out = NSMutableString(string: text)
        // From the last one back, so the places of the others stay right.
        for match in found.reversed() where isStumble(match, in: whole) {
            out.replaceCharacters(in: match.range, with: whole.substring(with: match.range(at: 1)))
        }
        return out as String
    }

    private static func isStumble(_ match: NSTextCheckingResult, in text: NSString) -> Bool {
        let start = max(0, match.range.location - context), end = min(text.length, NSMaxRange(match.range) + context)
        let around = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: end - start))
        let word = text.substring(with: match.range(at: 1))
        let before = text.substring(with: NSRange(location: around.location, length: match.range.location - around.location))
        let after = text.substring(with: NSRange(location: NSMaxRange(match.range), length: NSMaxRange(around) - NSMaxRange(match.range)))

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text.substring(with: around))
        guard let language = recognizer.dominantLanguage else { return false }

        // Said once, the sentence is the one the speaker meant, and the tagger reads it best.
        guard let once = kinds(of: word, between: before, and: after, language).first else { return false }
        let said = text.substring(with: match.range)
        if once == .pronoun {
            // "se se", "I I"; but "vous vous" and "nous nous" are right, and "sí sí" is a yes.
            return word.count <= 2 && word.lowercased() != "sí"
                && kinds(of: said, between: before, and: after, language).allSatisfy { $0 == .pronoun }
        }
        guard stumbles.contains(once) else { return false }
        return !doubling.contains(language) || Set(kinds(of: said, between: before, and: after, language)).count == 1
    }

    /// The kind of each word of `words`, read in its sentence.
    private static func kinds(of words: String, between before: String, and after: String, _ language: NLLanguage) -> [NLTag] {
        let text = before + words + after
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(language, range: text.startIndex..<text.endIndex)
        guard let range = Range(NSRange(location: before.utf16.count, length: words.utf16.count), in: text) else { return [] }
        return tagger.tags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation])
            .map { $0.0 ?? .otherWord }
    }
}
