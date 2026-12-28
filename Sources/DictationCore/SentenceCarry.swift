import Foundation

/// Keeps a sentence whole when a long recording is cut into pieces.
///
/// An engine takes the end of its audio for the end of a sentence: given a piece that stops at
/// "quiero ver si es", it writes "Quiero ver si es." and starts the next with a capital. So the
/// words after the last sentence end of a piece aren't kept. Their audio goes in front of the
/// next piece, and the engine hears the sentence through. A sentence with no end in sight is
/// cut at the longest pause near the end instead, where the engine has already said how it goes
/// on. It works by what the engine writes and when, so it is the same in every language.
public struct SentenceCarry {
    /// How close to the end of a piece the words held back may start, and how far from it.
    static let shortest = 1.0
    static let longest = 12.0
    /// Cut in the middle of a sentence, at least this much is held back, so the engine has
    /// something to go by.
    static let shortestInside = 3.0

    /// The audio held back, to be heard again with the next piece.
    public private(set) var audio: [Float] = []
    /// What the engine made of it, until it is heard again.
    public private(set) var text = ""

    public init() {}

    public var seconds: Double { Audio.seconds(audio) }

    /// Splits what the engine heard in `samples` (whatever was held back before, and a new
    /// piece): the words to keep, with the audio they are in, and the rest held back. Give it
    /// the words' times unless `isLast`, when everything is kept.
    public mutating func settle(_ heard: Heard, in samples: [Float], isLast: Bool) -> (heard: Heard, samples: [Float]) {
        // Nothing heard the second time: what was heard the first still stands.
        let heard = heard.text.isEmpty ? Heard(text: text)
            : Heard(text: Self.matchingCase(of: text, in: heard.text), words: heard.words)
        audio = []
        text = ""
        guard !isLast, let index = Self.cut(heard.words, seconds: Audio.seconds(samples)),
              let place = Self.place(of: index, of: heard.words, in: heard.text) else { return (heard, samples) }
        let gap = (heard.words[index - 1].end + heard.words[index].start) / 2
        let sample = min(samples.count, max(0, Int(gap * Double(Audio.sampleRate))))
        audio = Array(samples[sample...])
        text = String(heard.text[place...])
        let kept = heard.text[..<place].trimmingCharacters(in: .whitespacesAndNewlines)
        return (Heard(text: kept, words: Array(heard.words[..<index])), Array(samples[..<sample]))
    }

    /// The first word to hold back, or nil to keep them all.
    static func cut(_ words: [TimedWord], seconds: Double) -> Int? {
        guard words.count > 1 else { return nil }
        let near = (1..<words.count).filter { (shortest...longest).contains(seconds - words[$0].start) }
        // A small letter after the full stop: "los .md, etc. que…" goes on.
        let end = near.last { endsSentence(words[$0 - 1].text) && words[$0].text.first(where: \.isLetter)?.isLowercase != true }
        if let end { return end }
        return near.filter { seconds - words[$0].start >= shortestInside }
            .max { words[$0].start - words[$0 - 1].end < words[$1].start - words[$1 - 1].end }
    }

    /// An ellipsis doesn't count: engines write it where the speaker trailed off.
    static func endsSentence(_ word: String) -> Bool {
        let word = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'»”’)]"))
        return !word.hasSuffix("..") && word.last.map { ".!?。？！".contains($0) } ?? false
    }

    /// Where word `index` starts in `text`: found word by word, since not every language has
    /// spaces between them.
    private static func place(of index: Int, of words: [TimedWord], in text: String) -> String.Index? {
        var from = text.startIndex
        for (number, word) in words[...index].enumerated() {
            guard let range = text.range(of: word.text, range: from..<text.endIndex) else { return nil }
            if number == index { return range.lowerBound }
            from = range.upperBound
        }
        return nil
    }

    /// `text` with its first letter as it was in `before`, if it starts with the same word: heard
    /// from the middle of a sentence, that word comes back with a capital.
    static func matchingCase(of before: String, in text: String) -> String {
        func first(_ text: String) -> Substring? {
            text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first
        }
        guard let was = first(before), let now = first(text), was.lowercased() == now.lowercased(),
              let letter = was.first, letter != now.first else { return text }
        return text.replacingCharacters(in: now.startIndex..<text.index(after: now.startIndex), with: String(letter))
    }
}
