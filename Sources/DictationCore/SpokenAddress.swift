import Foundation
import NaturalLanguage

/// Writes the "@" of an e-mail address that was said and the engine left out.
///
/// An engine that hears ".com" coming expects a web address, and writes "marta arroba gmail
/// punto com" as "marta.gmail.com". The sound is there: given only the stretch around the join,
/// without the ending, the same engine writes "marta arroba". So each join of a web address
/// where an "@" could be is heard again on its own, and becomes one only if its name was heard
/// there, right after the word before it. "clientes.empresa.com" stays as it is.
public enum SpokenAddress {
    /// What "@" is called in the languages offered, as engines write it. A sign has one name in
    /// each, so this isn't a list that grows with what people say.
    static let names: Set<String> = ["arroba", "arrova", "arobase", "chiocciola", "at"]
    /// "at" is also an everyday word: written out by the engine, it may mean just that.
    static let clearNames = names.subtracting(["at"])

    /// How much the word heard before the "@" must sound like the one the engine wrote.
    static let likeness = 0.5
    /// Addresses have few joins; anything longer is something else.
    private static let mostJoins = 4

    /// - Parameters:
    ///   - heard: what the engine made of `samples`, with the words' times. Without them only an
    ///     "arroba" already written out is seen to.
    ///   - hear: hears a short stretch with the same engine.
    public static func settle(_ heard: Heard, in samples: [Float], hear: ([Float]) throws -> String) rethrows -> Heard {
        var heard = joined(heard)
        var from = heard.text.startIndex
        for (index, word) in heard.words.enumerated() {
            guard let place = heard.text.range(of: word.text, range: from..<heard.text.endIndex) else { break }
            from = place.upperBound
            guard let host = Host(word.text) else { continue }
            for join in host.joins.reversed() {
                guard try host.stretches(around: join, of: word).contains(where: { stretch in
                    let start = max(0, Int(stretch.lowerBound * Double(Audio.sampleRate)))
                    let end = min(samples.count, Int(stretch.upperBound * Double(Audio.sampleRate)))
                    guard start < end else { return false }
                    return saysAt(try hear(Array(samples[start..<end])), after: host.labels[join])
                }) else { continue }
                let address = host.address(at: join)
                let before = heard.text.distance(from: heard.text.startIndex, to: place.lowerBound)
                heard.text.replaceSubrange(place, with: address)
                from = heard.text.index(heard.text.startIndex, offsetBy: before + address.count)
                heard.words[index] = TimedWord(text: address, start: word.start, end: word.end)
                break
            }
        }
        return heard
    }

    /// Whether `text` may hold an address to look into, which takes the words' times.
    public static func mayBeIn(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).contains { Host(String($0)) != nil }
    }

    /// Whether `text`, heard in a stretch that starts with `label`, says "@" right after it.
    static func saysAt(_ text: String, after label: String) -> Bool {
        let words = text.replacingOccurrences(of: "@", with: " arroba ").lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.indices.contains { index in
            isAt(words[index]) && (0..<index).contains { start in
                SoundAlike.similarity(words[start..<index].joined(), label) >= likeness
            }
        }
    }

    /// Half heard, the sign comes back a letter off: "arrobas", "tarroba". Not as far off as "arriba".
    private static func isAt(_ word: String) -> Bool {
        names.contains(word) || clearNames.contains { SoundAlike.similarity(word, $0) > 0.8 }
    }

    // MARK: A web address

    /// A word that is a web address with something before the domain: "marta.gmail.com",
    /// "soporte-tecnomar.net".
    struct Host {
        /// The marks around it: "¿", a full stop.
        let before: String, after: String
        let labels: [String]
        /// What is written between them.
        let marks: [Character]

        init?(_ word: String) {
            let isInside = { (character: Character) in character.isLetter || character.isNumber }
            guard let first = word.firstIndex(where: isInside), let last = word.lastIndex(where: isInside) else { return nil }
            before = String(word[..<first])
            after = String(word[word.index(after: last)...])
            let core = word[first...last]
            guard core.allSatisfy({ isInside($0) || $0 == "." || $0 == "-" || $0 == "_" }) else { return nil }
            labels = core.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "-" }.map(String.init)
            marks = core.filter { $0 == "." || $0 == "-" }
            guard labels.count >= 3, !labels.contains(""), marks.last == ".", labels[0].lowercased() != "www",
                  let ending = labels.last, ending.count >= 2, ending.allSatisfy(\.isLetter) else { return nil }
        }

        /// The joins where an "@" could be, by the label before each: all but the one before ".com".
        var joins: Range<Int> { max(0, labels.count - 2 - SpokenAddress.mostJoins)..<(labels.count - 2) }

        /// The stretches of audio to hear for a join, in seconds: from the label before it to
        /// some way into the one after, never to the ending. The engine only says when the whole
        /// word was, so the places inside go by how long each part takes to say.
        func stretches(around join: Int, of word: TimedWord) -> [ClosedRange<Double>] {
            // In letters: a digit is a word of its own, and so is the mark.
            let lengths = labels.map { $0.reduce(0.0) { $0 + ($1.isNumber ? 6 : 1) } }, mark = 5.0
            let all = lengths.reduce(0, +) + mark * Double(marks.count)
            func at(_ letters: Double) -> Double { word.start + (word.end - word.start) * letters / all }
            let start = at(lengths[..<join].reduce(0, +) + mark * Double(join))
            let next = lengths[...join].reduce(0, +) + mark * Double(join + 1)
            return [(0.1, 0.6), (0.3, 0.9)].map { early, part in
                let from = max(0, start - early)
                return from...max(from, at(next + lengths[join + 1] * part))
            }
        }

        func address(at join: Int) -> String {
            var text = ""
            for (index, label) in labels.enumerated() {
                text += index <= join ? SpokenAddress.mailbox(label) : label
                if index < marks.count { text += index == join ? "@" : String(marks[index]) }
            }
            return before + text + after
        }
    }

    /// The part before the "@" as addresses are written: no accents, no capitals.
    private static func mailbox(_ text: String) -> String {
        text.folding(options: .diacriticInsensitive, locale: nil).lowercased()
    }

    // MARK: "info arroba empresa.com"

    private static let spelledOut = try! NSRegularExpression(
        pattern: #"(?<![\p{L}\p{N}._-])([\p{L}\p{N}][\p{L}\p{N}._-]*)[ \t]+("# + clearNames.sorted().joined(separator: "|")
            + #")[ \t]+(?=[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)*\.\p{L}{2,}(?![\p{L}\p{N}]))"#, options: .caseInsensitive)

    /// Joins an address written with the name of the sign: "info arroba empresa.com".
    static func joined(_ heard: Heard) -> Heard {
        var heard = heard
        while let match = spelledOut.matches(in: heard.text, range: NSRange(heard.text.startIndex..., in: heard.text))
            .first(where: { isMailbox($0.range(at: 1), in: heard.text) }),
            let all = Range(match.range, in: heard.text), let name = Range(match.range(at: 1), in: heard.text) {
            let mailbox = mailbox(String(heard.text[name]))
            // The same in the words: three become one.
            let number = heard.text[..<all.lowerBound].split(whereSeparator: \.isWhitespace).count
            let written = heard.text.split(whereSeparator: \.isWhitespace)
            if heard.words.count == written.count, number + 2 < heard.words.count {
                let last = heard.words[number + 2], first = heard.words[number]
                heard.words.replaceSubrange(number...(number + 2), with: [
                    TimedWord(text: first.text.replacingOccurrences(of: heard.text[name], with: mailbox) + "@" + last.text,
                              start: first.start, end: last.end),
                ])
            } else {
                heard.words = []  // They no longer match the text.
            }
            heard.text.replaceSubrange(all, with: mailbox + "@")
        }
        return heard
    }

    /// Whether the word before "arroba" can be a mailbox, and not part of the sentence: "el
    /// dominio es arroba empresa.com".
    private static func isMailbox(_ range: NSRange, in text: String) -> Bool {
        guard let place = Range(range, in: text) else { return false }
        // Written like one: "juan.perez", "marta94".
        guard text[place].allSatisfy(\.isLetter) else { return true }
        // Too short to tell from "de" or "en".
        guard text[place].count > 2 else { return false }
        let offset = text.distance(from: text.startIndex, to: place.lowerBound)
        // Also up to the word alone: what follows is no sentence, and may mislead the tagger.
        let kinds = [text, String(text[..<place.upperBound])].map { text -> NLTag? in
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = text
            return tagger.tag(at: text.index(text.startIndex, offsetBy: offset), unit: .word, scheme: .lexicalClass).0
        }
        if kinds.contains(where: { [.preposition, .determiner, .conjunction, .pronoun, .particle].contains($0) }) { return false }
        // Many mailboxes read as verbs too ("soporte", "compras"). The verbs that lead to an
        // address ("es", "is", "digo") are short in every language.
        return !kinds.contains(.verb) || text[place].count > 4
    }
}

extension Transcriber {
    /// `hear`, with the "@" of the addresses said in it.
    public func hearAddresses(_ samples: [Float], language: String?, vocabulary: [String], timings: Bool) throws -> Heard {
        var heard = try hear(samples, language: language, vocabulary: vocabulary, timings: timings)
        if heard.words.isEmpty, SpokenAddress.mayBeIn(heard.text) {
            heard = try hear(samples, language: language, vocabulary: vocabulary, timings: true)
        }
        // Without the vocabulary: told of a name, Whisper writes it instead of what is there.
        return try SpokenAddress.settle(heard, in: samples) {
            try hear($0, language: language, vocabulary: [], timings: false).text
        }
    }
}
