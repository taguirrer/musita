import Foundation
import NaturalLanguage

/// Takes out what the speaker took back: "a las cinco, no, a las seis" is "a las seis".
///
/// Three things have to be there, or nothing is touched: the words people correct themselves
/// with, set apart by pauses (the engines write them as commas); after them, a phrase that
/// starts like one just before ("a las…", "a las…"); and no verb between the two, as a new
/// sentence is no correction ("el jueves no puedo, no, el viernes tampoco"). It misses the
/// corrections said any other way, which are left as they were said.
///
/// Asked to do the same, Apple's on-device model spoiled 16 sentences of 24 that had no
/// correction. Asked only to point at the words it spoiled none, but found 13 corrections of 23,
/// where this finds 21, and took a second for each dictation.
public enum SelfCorrection {
    /// Words that take back what was just said, by themselves.
    private static let takesBack = [
        "perdón", "perdona", "digo", "quiero decir", "mejor dicho", "rectifico", "corrijo",
        "sorry", "i mean", "or rather", "scratch that",
        "perdó", "vull dir", "millor dit",
        "pardon", "je veux dire", "plutôt",
        "entschuldigung", "ich meine", "besser gesagt",
        "scusa", "scusate", "voglio dire", "anzi",
        "perdão", "desculpa", "quer dizer", "aliás", "ou melhor",
    ]
    /// Of those, the ones people also start a story or an explanation with, so more is asked of them.
    private static let explains = ["digo", "quiero decir", "i mean", "vull dir", "je veux dire", "ich meine", "voglio dire", "quer dizer"]
    /// These also only say no.
    private static let denies = ["no", "non", "nein", "não"]
    /// Said along with the others: "no, espera, mejor…".
    private static let hesitates = [
        "bueno", "espera", "mejor", "wait", "actually", "better", "make that", "bé", "millor", "enfin", "attends",
        "warte", "besser", "lieber", "aspetta", "meglio", "espera aí", "melhor", "bom",
    ]
    /// Enough with nothing else, for "vamos en coche, bueno, mejor en tren".
    private static let changesMind = try! NSRegularExpression(pattern: #"^(?:bueno|bé|bom)\W+(?:mejor|millor|melhor)$"#, options: .caseInsensitive)

    /// The furthest back the phrase taken back may start, in words.
    private static let reach = 6

    private static let cue: NSRegularExpression = {
        let word = "(?:" + (takesBack + denies + hesitates).sorted { $0.count > $1.count }.joined(separator: "|") + ")"
        return try! NSRegularExpression(
            pattern: #"([,;…]|\.+)\s+("# + word + #"(?:,?\s+"# + word + #"){0,3})(?![\p{L}\p{N}])(,?)\s+(?=[\p{L}\p{N}])"#,
            options: .caseInsensitive)
    }()

    public static func apply(to text: String) -> String {
        var text = text, from = 0
        // Again from the start of each: "a las cinco, no, a las seis, no, a las siete".
        while let match = cue.firstMatch(in: text, range: NSRange(location: from, length: (text as NSString).length - from)) {
            if let start = takenBack(before: match, in: text as NSString) {
                let whole = text as NSString, after = NSMaxRange(match.range)
                let first = whole.substring(with: whole.rangeOfComposedCharacterSequence(at: start))
                let next = whole.rangeOfComposedCharacterSequence(at: after)
                // At the start of a sentence the capital goes to what is there now.
                let kept = first == first.uppercased() && isSentenceStart(start, in: whole) ? whole.substring(with: next).uppercased() : whole.substring(with: next)
                text = whole.replacingCharacters(in: NSRange(location: start, length: NSMaxRange(next) - start), with: kept)
                from = start
            } else {
                from = match.range.location + 1
            }
        }
        return text
    }

    /// Where what the speaker took back starts; nil when it is no correction.
    private static func takenBack(before match: NSTextCheckingResult, in text: NSString) -> Int? {
        let separator = text.substring(with: match.range(at: 1)), said = text.substring(with: match.range(at: 2)).lowercased()
        let isSetApart = match.range(at: 3).length > 0
        func has(_ words: [String]) -> Bool {
            words.contains { said.range(of: #"(?<![\p{L}])"# + $0 + #"(?![\p{L}])"#, options: .regularExpression) != nil }
        }
        let takes = has(takesBack), denied = has(denies), explains = has(explains)
        // "Estos bonos, no, no, no, …" is a no.
        guard said.components(separatedBy: CharacterSet.letters.inverted).filter(denies.contains).count < 2 else { return nil }
        let changes = changesMind.firstMatch(in: said, range: NSRange(location: 0, length: (said as NSString).length)) != nil
        guard takes || changes || denied && (isSetApart || has(hesitates)) else { return nil }
        // After a full stop, "No, el jueves…" is an answer or a new sentence.
        if separator.hasPrefix("."), explains || !takes && !(denied && has(hesitates)) { return nil }

        // The sentence up to the cue, and what comes after it up to the next mark.
        let end = match.range.location
        let stop = text.rangeOfCharacter(from: CharacterSet(charactersIn: ".!?¿¡\n…"), options: .backwards, range: NSRange(location: 0, length: end))
        let start = stop.location == NSNotFound ? 0 : NSMaxRange(stop)
        let next = NSMaxRange(match.range)
        let close = text.rangeOfCharacter(from: CharacterSet(charactersIn: ",.;:!?\n…"), range: NSRange(location: next, length: text.length - next))
        let last = close.location == NSNotFound ? text.length : close.location
        let before = text.substring(with: NSRange(location: start, length: end - start))
        let after = text.substring(with: NSRange(location: next, length: last - next))

        let (left, right) = words(before, after)
        guard let first = right.first, !left.isEmpty else { return nil }
        let near = left.indices.suffix(reach)
        /// The place with most words in common with what comes after, the nearest if there are several:
        /// "el que la Unión Europea, perdón, el que en general…".
        func nearest(_ fits: (Word) -> Bool) -> Int? {
            near.filter { fits(left[$0]) }.max { common($0) <= common($1) }
        }
        func common(_ place: Int) -> Int { zip(left[place...], right).prefix { same($0.text, $1.text) }.count }
        var anchor: Int?
        switch first.kind {
        case .preposition, .particle:
            anchor = nearest { same($0.text, first.text) }
        case .otherWord where first.text.count <= 3 && !first.isNumber:
            // No tagger for the language: a word this short is an article or a preposition.
            anchor = nearest { same($0.text, first.text) }
        case .determiner:
            anchor = nearest { $0.kind == .determiner && !$0.isNumber && (!explains || same($0.text, first.text)) }
            // "I like the design, I mean, the colors are great": a sentence of its own.
            if let place = anchor, left[..<place].contains(where: { $0.kind == .verb }), right.dropFirst().prefix(3).contains(where: { $0.kind == .verb }) {
                return nil
            }
        default:
            break
        }
        if anchor == nil, first.isNumber, var place = near.last(where: { left[$0].isNumber }), left.count - place <= 3 {
            while place > 0, left[place - 1].isNumber { place -= 1 }
            anchor = place
        }
        // Alone after "no" it may be who is spoken to: "¿lo ves, no, Ana?".
        if anchor == nil, first.isName, right.count > 1 || takes && !explains, let place = near.last, left[place].isName { anchor = place }
        guard let anchor, !left[anchor...].contains(where: { $0.kind == .verb }) else { return nil }
        // The same said twice is no correction.
        guard left[anchor...].map({ $0.text.lowercased() }) != right.prefix(left.count - anchor).map({ $0.text.lowercased() }) else { return nil }
        return start + left[anchor].place
    }

    private struct Word {
        var text: String
        /// Where it starts in its own text, in UTF-16.
        var place: Int
        var kind: NLTag
        var isNumber: Bool { kind == .number || text.first?.isNumber == true }
        var isName: Bool { kind == .noun && !isNumber }
    }

    /// The words of both sides, read as the one sentence the speaker meant to say.
    private static func words(_ before: String, _ after: String) -> (left: [Word], right: [Word]) {
        let text = before + ", " + after, middle = before.utf16.count + 2
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        if let language = NLLanguageRecognizer.dominantLanguage(for: text) { tagger.setLanguage(language, range: text.startIndex..<text.endIndex) }
        var left: [Word] = [], right: [Word] = []
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            let place = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
            let word = Word(text: String(text[range]), place: place, kind: tag ?? .otherWord)
            if place < middle { left.append(word) } else { right.append(word) }
            return true
        }
        return (left, right)
    }

    /// "a" and "al", "de" and "del", "in" and "im": the article may be joined to the preposition.
    private static func same(_ a: String, _ b: String) -> Bool {
        let a = a.lowercased(), b = b.lowercased()
        if a == b { return true }
        let families: [Set<String>] = [["a", "al", "als", "alla", "allo", "ao", "à", "au", "aux", "às", "aos"], ["de", "del", "dels", "do", "da", "du", "des", "dos", "das"],
                                       ["in", "im", "ins", "nel", "nella"], ["em", "no", "na"], ["zu", "zum", "zur"]]
        return families.contains { $0.contains(a) && $0.contains(b) }
    }

    private static func isSentenceStart(_ place: Int, in text: NSString) -> Bool {
        let before = text.substring(to: place).trimmingCharacters(in: CharacterSet(charactersIn: " \t¿¡\"«("))
        return before.isEmpty || ".!?…\n".contains(before.last!)
    }
}
